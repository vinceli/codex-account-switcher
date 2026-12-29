# WebDashboard.ps1 - Codex / Antigravity 遠端 Web 儀表板與副機安全派送模組
$ErrorActionPreference = 'Stop'

if (-not ('CodexSwitcher.Web.DashboardServer' -as [type])) {
    Add-Type -ReferencedAssemblies System, System.Core, System.Web.Extensions -TypeDefinition @'
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Collections.Generic;
using System.Web.Script.Serialization;

namespace CodexSwitcher.Web {
    public class DashboardServer {
        private TcpListener _listener;
        private Thread _worker;
        private volatile bool _running;

        public int Port { get; private set; }
        public string Pin { get; set; }
        public string HostActiveKey { get; set; }
        public string AGHostActiveKey { get; set; }
        public string RemoteHost { get; set; }
        public string RemoteUser { get; set; }
        public int RemotePort { get; set; }
        public string RemoteCodexPath { get; set; }
        public string RemoteAGBin { get; set; }
        public string HtmlContent { get; set; }
        public string AccountsJson { get; set; }
        public string AGAccountsJson { get; set; }
        public string Url { get; set; }
        public string HostIp { get; set; }

        public string GenerateNewPin() {
            var rnd = new Random();
            Pin = rnd.Next(100000, 999999).ToString();
            return Pin;
        }

        public readonly Dictionary<string, byte[]> AccountCredentials = new Dictionary<string, byte[]>(StringComparer.OrdinalIgnoreCase);
        public readonly Dictionary<string, byte[]> AGAccountCredentials = new Dictionary<string, byte[]>(StringComparer.OrdinalIgnoreCase);

        public static bool MockPushForTesting = false;
        public static byte[] LastPushedBytes;
        public static string LastPushedHost;
        public static string LastPushedUser;
        public static int LastPushedPort;
        public static string LastPushedProduct;
        public static string LastPushedRemotePath;
        public static string LastPushedAGBin;

        private readonly HashSet<string> _tokens = new HashSet<string>(StringComparer.Ordinal);
        private readonly object _lock = new object();

        public bool IsRunning { get { return _running; } }

        public DashboardServer() {
            RemotePort = 22;
            RemoteHost = "192.168.1.195";
            RemoteUser = "vince";
            RemoteCodexPath = "~/.codex/auth.json";
            RemoteAGBin = "";
            AccountsJson = "[]";
            AGAccountsJson = "[]";
        }

        public void ReplaceCodexCredentials(IDictionary<string, byte[]> items) {
            lock (_lock) {
                AccountCredentials.Clear();
                if (items != null) {
                    foreach (var kv in items) {
                        if (!string.IsNullOrEmpty(kv.Key) && kv.Value != null) {
                            AccountCredentials[kv.Key] = kv.Value;
                        }
                    }
                }
            }
        }

        public void ReplaceAGCredentials(IDictionary<string, byte[]> items) {
            lock (_lock) {
                AGAccountCredentials.Clear();
                if (items != null) {
                    foreach (var kv in items) {
                        if (!string.IsNullOrEmpty(kv.Key) && kv.Value != null) {
                            AGAccountCredentials[kv.Key] = kv.Value;
                        }
                    }
                }
            }
        }

        public static bool IsValidRemoteHost(string s) {
            return !string.IsNullOrEmpty(s) && s.Length <= 253 && !s.StartsWith("-", StringComparison.Ordinal) && Regex.IsMatch(s, @"^[A-Za-z0-9._:\[\]-]+$");
        }

        public static bool IsValidRemoteUser(string s) {
            return !string.IsNullOrEmpty(s) && s.Length <= 64 && !s.StartsWith("-", StringComparison.Ordinal) && Regex.IsMatch(s, @"^[A-Za-z0-9._-]+$");
        }

        public static bool IsValidRemotePath(string s) {
            if (string.IsNullOrEmpty(s) || s.Length > 256 || s.StartsWith("-", StringComparison.Ordinal)) return false;
            if (s.Contains("..")) return false;
            return Regex.IsMatch(s, @"^[A-Za-z0-9_./~-]+$");
        }

        private static string GetQueryParam(string query, string key) {
            if (string.IsNullOrEmpty(query) || string.IsNullOrEmpty(key)) return "";
            var parts = query.Split(new[] { '&' }, StringSplitOptions.RemoveEmptyEntries);
            foreach (var part in parts) {
                int eq = part.IndexOf('=');
                string k = eq >= 0 ? part.Substring(0, eq) : part;
                string v = eq >= 0 ? part.Substring(eq + 1) : "";
                try {
                    if (string.Equals(Uri.UnescapeDataString(k.Replace("+", " ")), key, StringComparison.OrdinalIgnoreCase)) {
                        return Uri.UnescapeDataString(v.Replace("+", " "));
                    }
                } catch { }
            }
            return "";
        }

        public void Start(int port, string pin) {
            if (_running) Stop();
            Port = port;
            Pin = pin;
            _listener = new TcpListener(IPAddress.Any, port);
            _listener.Start();
            _running = true;
            _worker = new Thread(ListenLoop) { IsBackground = true };
            _worker.Start();
        }

        public void Stop() {
            _running = false;
            try {
                if (_listener != null) _listener.Stop();
            } catch { }
            if (_worker != null) {
                try { _worker.Join(500); } catch { }
                _worker = null;
            }
        }

        private void ListenLoop() {
            while (_running) {
                try {
                    var client = _listener.AcceptTcpClient();
                    ThreadPool.QueueUserWorkItem(_ => ProcessClient(client));
                } catch {
                    if (!_running) break;
                }
            }
        }

        private void ProcessClient(TcpClient client) {
            using (client)
            using (var stream = client.GetStream()) {
                stream.ReadTimeout = 8000;
                stream.WriteTimeout = 8000;

                string requestHeader = "";
                var headerBuffer = new byte[4096];
                int totalRead = 0;
                while (totalRead < headerBuffer.Length) {
                    int r = stream.Read(headerBuffer, totalRead, 1);
                    if (r <= 0) break;
                    totalRead += r;
                    if (totalRead >= 4 &&
                        headerBuffer[totalRead - 4] == '\r' && headerBuffer[totalRead - 3] == '\n' &&
                        headerBuffer[totalRead - 2] == '\r' && headerBuffer[totalRead - 1] == '\n') {
                        requestHeader = Encoding.UTF8.GetString(headerBuffer, 0, totalRead);
                        break;
                    }
                }

                if (string.IsNullOrEmpty(requestHeader)) return;

                var lines = requestHeader.Split(new[] { "\r\n" }, StringSplitOptions.None);
                if (lines.Length == 0) return;

                var reqParts = lines[0].Split(' ');
                if (reqParts.Length < 2) return;
                string method = reqParts[0].ToUpperInvariant();
                string rawTarget = reqParts[1];
                int qIdx = rawTarget.IndexOf('?');
                string path = qIdx >= 0 ? rawTarget.Substring(0, qIdx) : rawTarget;
                string query = qIdx >= 0 ? rawTarget.Substring(qIdx + 1) : "";

                var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                for (int i = 1; i < lines.Length; i++) {
                    int colon = lines[i].IndexOf(':');
                    if (colon > 0) {
                        string k = lines[i].Substring(0, colon).Trim();
                        string v = lines[i].Substring(colon + 1).Trim();
                        headers[k] = v;
                    }
                }

                int contentLength = 0;
                if (headers.ContainsKey("Content-Length")) {
                    int.TryParse(headers["Content-Length"], out contentLength);
                }

                string body = "";
                if (contentLength > 0 && contentLength < 1024 * 1024) {
                    var bodyBytes = new byte[contentLength];
                    int bodyRead = 0;
                    while (bodyRead < contentLength) {
                        int r = stream.Read(bodyBytes, bodyRead, contentLength - bodyRead);
                        if (r <= 0) break;
                        bodyRead += r;
                    }
                    body = Encoding.UTF8.GetString(bodyBytes, 0, bodyRead);
                }

                HandleRequest(stream, method, path, query, headers, body);
            }
        }

        private bool IsAuthorized(Dictionary<string, string> headers) {
            string token = "";
            if (headers.ContainsKey("X-Session-Token")) {
                token = headers["X-Session-Token"];
            } else if (headers.ContainsKey("Cookie")) {
                var m = Regex.Match(headers["Cookie"], @"session_token=([a-fA-F0-9]+)");
                if (m.Success) token = m.Groups[1].Value;
            } else if (headers.ContainsKey("X-Pin") && headers["X-Pin"] == Pin) {
                return true;
            }

            if (!string.IsNullOrEmpty(token)) {
                lock (_lock) {
                    if (_tokens.Contains(token)) return true;
                }
            }
            return false;
        }

        private void HandleRequest(NetworkStream stream, string method, string path, string query, Dictionary<string, string> headers, string body) {
            if (method == "GET" && (path == "/" || path == "/index.html")) {
                byte[] htmlBytes = Encoding.UTF8.GetBytes(HtmlContent ?? "<h1>Codex / Antigravity Dashboard</h1>");
                SendResponse(stream, 200, "OK", "text/html; charset=utf-8", htmlBytes, null);
                return;
            }

            if (method == "POST" && path == "/api/verify") {
                var match = Regex.Match(body, @"(?:""pin""|pin)\s*:\s*""?(\d{6})""?", RegexOptions.IgnoreCase);
                string inputPin = match.Success ? match.Groups[1].Value : "";
                if (inputPin == Pin) {
                    string newToken = Guid.NewGuid().ToString("N");
                    lock (_lock) { _tokens.Add(newToken); }
                    string resp = "{\"success\":true,\"token\":\"" + newToken + "\"}";
                    string cookie = "session_token=" + newToken + "; Path=/; HttpOnly";
                    SendResponse(stream, 200, "OK", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), cookie);
                } else {
                    string resp = "{\"success\":false,\"error\":\"\\u9a57\\u8b49\\u78bc\\u932f\\u8aa4\\uff0c\\u8acb\\u78ba\\u8a8d\\u4e3b\\u6a5f\\u756b\\u9762\\u3002\"}";
                    SendResponse(stream, 401, "Unauthorized", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), null);
                }
                return;
            }

            // All subsequent /api endpoints require authorization
            if (!IsAuthorized(headers)) {
                string resp = "{\"success\":false,\"error\":\"\\u672a\\u7d93\\u6388\\u6b0a\\uff0c\\u8acb\\u5148\\u8f38\\u5165\\u0020\\u0036\\u0020\\u78bc\\u9a57\\u8b49\\u78bc\\u3002\"}";
                SendResponse(stream, 401, "Unauthorized", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), null);
                return;
            }

            if (method == "GET" && path == "/api/status") {
                string codexActive = HostActiveKey ?? "";
                string agActive = AGHostActiveKey ?? "";
                string codexPath = string.IsNullOrEmpty(RemoteCodexPath) ? "~/.codex/auth.json" : RemoteCodexPath;
                string json = string.Format(
                    "{{\"running\":true,\"port\":{0},\"remote_host\":\"{1}\",\"remote_user\":\"{2}\",\"remote_port\":{3},\"remote_codex_path\":\"{4}\",\"remote_ag_bin\":\"{5}\",\"host_active_key\":\"{6}\",\"codex_host_active_key\":\"{6}\",\"antigravity_host_active_key\":\"{7}\",\"products\":[\"codex\",\"antigravity\"]}}",
                    Port,
                    EscapeJson(RemoteHost ?? ""),
                    EscapeJson(RemoteUser ?? ""),
                    RemotePort,
                    EscapeJson(codexPath),
                    EscapeJson(RemoteAGBin ?? ""),
                    EscapeJson(codexActive),
                    EscapeJson(agActive)
                );
                SendResponse(stream, 200, "OK", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(json), null);
                return;
            }

            if (method == "GET" && path == "/api/accounts") {
                string prod = GetQueryParam(query, "product").Trim().ToLowerInvariant();
                if (string.IsNullOrEmpty(prod) || prod == "codex") {
                    string json = AccountsJson ?? "[]";
                    SendResponse(stream, 200, "OK", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(json), null);
                    return;
                }
                if (prod == "antigravity") {
                    string json = AGAccountsJson ?? "[]";
                    SendResponse(stream, 200, "OK", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(json), null);
                    return;
                }
                string badProd = "{\"success\":false,\"error\":\"\\u4e0d\\u652f\\u63f4\\u7684\\u7522\\u54c1\\u985e\\u578b\"}";
                SendResponse(stream, 400, "Bad Request", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(badProd), null);
                return;
            }

            if (method == "POST" && path == "/api/switch-remote") {
                var mProd = Regex.Match(body, @"(?:""product""|product)\s*:\s*""([^""]*)""", RegexOptions.IgnoreCase);
                var mKey = Regex.Match(body, @"(?:""target_key""|target_key)\s*:\s*""([^""]*)""", RegexOptions.IgnoreCase);
                var mHost = Regex.Match(body, @"(?:""remote_host""|remote_host)\s*:\s*""([^""]*)""", RegexOptions.IgnoreCase);
                var mUser = Regex.Match(body, @"(?:""remote_user""|remote_user)\s*:\s*""([^""]*)""", RegexOptions.IgnoreCase);

                string product = mProd.Success ? mProd.Groups[1].Value.Trim().ToLowerInvariant() : "codex";
                string targetKey = mKey.Success ? mKey.Groups[1].Value.Trim() : "";
                string host = mHost.Success ? mHost.Groups[1].Value.Trim() : (RemoteHost ?? "192.168.1.195");
                string user = mUser.Success ? mUser.Groups[1].Value.Trim() : (RemoteUser ?? "vince");

                if (product != "codex" && product != "antigravity") {
                    string resp = "{\"success\":false,\"error\":\"\\u4e0d\\u652f\\u63f4\\u7684\\u7522\\u54c1\\u985e\\u578b\"}";
                    SendResponse(stream, 400, "Bad Request", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), null);
                    return;
                }

                if (string.IsNullOrEmpty(targetKey)) {
                    string resp = "{\"success\":false,\"error\":\"\\u7f3a\\u5c11\\u0020\\u0074\\u0061\\u0072\\u0067\\u0065\\u0074\\u005f\\u006b\\u0065\\u0079\\u0020\\u53c3\\u6578\"}";
                    SendResponse(stream, 400, "Bad Request", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), null);
                    return;
                }

                if (!IsValidRemoteHost(host) || !IsValidRemoteUser(user) || RemotePort < 1 || RemotePort > 65535) {
                    string resp = "{\"success\":false,\"error\":\"\\u9060\\u7aef\\u0020\\u0053\\u0053\\u0048\\u0020\\u53c3\\u6578\\u683c\\u5f0f\\u7121\\u6548\"}";
                    SendResponse(stream, 400, "Bad Request", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), null);
                    return;
                }

                if (product == "codex") {
                    if (!string.IsNullOrEmpty(HostActiveKey) && string.Equals(targetKey, HostActiveKey, StringComparison.OrdinalIgnoreCase)) {
                        string resp = "{\"success\":false,\"error\":\"\\u6b64\\u5e33\\u865f\\u76ee\\u524d\\u6b63\\u7531\\u4e3b\\u6a5f\\u57f7\\u52e4\\u4e2d\\uff0c\\u5df2\\u9396\\u5b9a\\u7981\\u6b62\\u526f\\u6a5f\\u5207\\u63db\\uff0c\\u4ee5\\u907f\\u514d\\u0020\\u0054\\u006f\\u006b\\u0065\\u006e\\u0020\\u7af6\\u614b\\u885d\\u7a81\\u3002\"}";
                        SendResponse(stream, 403, "Forbidden", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), null);
                        return;
                    }

                    byte[] credBytes = null;
                    lock (_lock) {
                        if (AccountCredentials.ContainsKey(targetKey)) {
                            credBytes = AccountCredentials[targetKey];
                        }
                    }

                    if (credBytes == null || credBytes.Length == 0) {
                        string resp = "{\"success\":false,\"error\":\"\\u627e\\u4e0d\\u5230\\u8a72\\u5e33\\u865f\\u4e4b\\u6191\\u8b49\\u8cc7\\u6599\\uff0c\\u8acb\\u5148\\u65bc\\u4e3b\\u6a5f\\u7aef\\u91cd\\u65b0\\u6574\\u7406\\u3002\"}";
                        SendResponse(stream, 404, "Not Found", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), null);
                        return;
                    }

                    string codexPath = IsValidRemotePath(RemoteCodexPath) ? RemoteCodexPath : "~/.codex/auth.json";
                    try {
                        if (MockPushForTesting) {
                            LastPushedProduct = "codex";
                            LastPushedBytes = credBytes;
                            LastPushedHost = host;
                            LastPushedUser = user;
                            LastPushedPort = RemotePort;
                            LastPushedRemotePath = codexPath;
                            LastPushedAGBin = null;
                        } else {
                            PushAuthToRemote(credBytes, host, user, RemotePort, codexPath);
                        }
                        string resp = "{\"success\":true,\"message\":\"\\u5df2\\u6210\\u529f\\u5c07\\u76ee\\u6a19\\u5e33\\u865f\\u63a8\\u9001\\u81f3\\u526f\\u6a5f (" + EscapeJson(host) + ":" + EscapeJson(codexPath) + ") \\u4e26\\u91cd\\u65b0\\u555f\\u52d5 Codex Desktop\\uff01\"}";
                        SendResponse(stream, 200, "OK", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), null);
                    } catch (Exception ex) {
                        string resp = "{\"success\":false,\"error\":\"" + EscapeJson(ex.Message) + "\"}";
                        SendResponse(stream, 500, "Internal Server Error", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), null);
                    }
                    return;
                } else {
                    if (!string.IsNullOrEmpty(AGHostActiveKey) && string.Equals(targetKey, AGHostActiveKey, StringComparison.OrdinalIgnoreCase)) {
                        string resp = "{\"success\":false,\"error\":\"\\u6b64 Antigravity \\u5e33\\u865f\\u76ee\\u524d\\u6b63\\u7531\\u4e3b\\u6a5f\\u57f7\\u52e4\\u4e2d\\uff0c\\u5df2\\u9396\\u5b9a\\u7981\\u6b62\\u526f\\u6a5f\\u5207\\u63db\\uff0c\\u4ee5\\u907f\\u514d\\u0020\\u0054\\u006f\\u006b\\u0065\\u006e\\u0020\\u7af6\\u614b\\u885d\\u7a81\\u3002\"}";
                        SendResponse(stream, 403, "Forbidden", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), null);
                        return;
                    }

                    byte[] credBytes = null;
                    lock (_lock) {
                        if (AGAccountCredentials.ContainsKey(targetKey)) {
                            credBytes = AGAccountCredentials[targetKey];
                        }
                    }

                    if (credBytes == null || credBytes.Length == 0) {
                        string resp = "{\"success\":false,\"error\":\"\\u627e\\u4e0d\\u5230\\u8a72 Antigravity \\u5e33\\u865f\\u4e4b\\u6191\\u8b49\\u8cc7\\u6599\\uff0c\\u8acb\\u5148\\u65bc\\u4e3b\\u6a5f\\u7aef\\u91cd\\u65b0\\u6574\\u7406\\u3002\"}";
                        SendResponse(stream, 404, "Not Found", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), null);
                        return;
                    }

                    string agBin = (!string.IsNullOrEmpty(RemoteAGBin) && IsValidRemotePath(RemoteAGBin)) ? RemoteAGBin : "";
                    try {
                        if (MockPushForTesting) {
                            LastPushedProduct = "antigravity";
                            LastPushedBytes = credBytes;
                            LastPushedHost = host;
                            LastPushedUser = user;
                            LastPushedPort = RemotePort;
                            LastPushedRemotePath = "gnome-keyring:gemini/antigravity";
                            LastPushedAGBin = agBin;
                        } else {
                            PushAntigravityToRemote(credBytes, host, user, RemotePort, agBin);
                        }
                        string resp = "{\"success\":true,\"message\":\"\\u5df2\\u6210\\u529f\\u5c07\\u76ee\\u6a19 Antigravity \\u5e33\\u865f\\u5beb\\u5165\\u526f\\u6a5f (" + EscapeJson(host) + ") GNOME Keyring (gemini:antigravity) \\u4e26\\u91cd\\u65b0\\u555f\\u52d5 Antigravity Desktop\\uff01\"}";
                        SendResponse(stream, 200, "OK", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), null);
                    } catch (Exception ex) {
                        string resp = "{\"success\":false,\"error\":\"" + EscapeJson(ex.Message) + "\"}";
                        SendResponse(stream, 500, "Internal Server Error", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(resp), null);
                    }
                    return;
                }
            }

            // 404
            string notFound = "{\"error\":\"Not Found\"}";
            SendResponse(stream, 404, "Not Found", "application/json; charset=utf-8", Encoding.UTF8.GetBytes(notFound), null);
        }

        private static string ExecuteCommand(string exe, string args) {
            return ExecuteCommand(exe, args, 15000);
        }

        private static string ExecuteCommand(string exe, string args, int timeoutMs) {
            var psi = new System.Diagnostics.ProcessStartInfo {
                FileName = exe,
                Arguments = args,
                CreateNoWindow = true,
                UseShellExecute = false,
                RedirectStandardError = true,
                RedirectStandardOutput = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };
            using (var p = System.Diagnostics.Process.Start(psi)) {
                var stdoutTask = Task.Run(() => p.StandardOutput.ReadToEnd());
                var stderrTask = Task.Run(() => p.StandardError.ReadToEnd());
                if (!p.WaitForExit(timeoutMs)) {
                    try { p.Kill(); } catch { }
                    try { Task.WaitAll(new Task[] { stdoutTask, stderrTask }, 1000); } catch { }
                    throw new TimeoutException("遠端連線或傳輸逾時。");
                }
                p.WaitForExit();
                Task.WaitAll(new Task[] { stdoutTask, stderrTask }, 2000);
                string stdout = stdoutTask.IsCompleted ? stdoutTask.Result : "";
                string stderr = stderrTask.IsCompleted ? stderrTask.Result : "";
                if (p.ExitCode != 0) {
                    string detail = !string.IsNullOrWhiteSpace(stderr) ? stderr.Trim() : stdout.Trim();
                    throw new InvalidOperationException("遠端操作失敗 (" + exe + " Code " + p.ExitCode + "): " + detail);
                }
                return stdout;
            }
        }

        public static void PushAuthToRemote(byte[] authBytes, string host, string user, int port) {
            PushAuthToRemote(authBytes, host, user, port, "~/.codex/auth.json");
        }

        public static void PushAuthToRemote(byte[] authBytes, string host, string user, int port, string remotePath) {
            if (authBytes == null || authBytes.Length == 0) {
                throw new ArgumentException("Codex 憑證內容為空。");
            }
            if (!IsValidRemoteHost(host) || !IsValidRemoteUser(user) || port < 1 || port > 65535 || !IsValidRemotePath(remotePath)) {
                throw new ArgumentException("遠端 SSH 參數格式無效。");
            }

            string tempFile = Path.GetTempFileName();
            try {
                File.WriteAllBytes(tempFile, authBytes);
                string sshOpts = string.Format("-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -p {0}", port);
                string scpOpts = string.Format("-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -P {0}", port);

                int slash = remotePath.LastIndexOf('/');
                string remoteDir = slash > 0 ? remotePath.Substring(0, slash) : (slash == 0 ? "/" : ".");
                string remoteTemp = (remoteDir == "/" ? "" : remoteDir) + "/auth.json.tmp." + Guid.NewGuid().ToString("N");

                // 1. 關閉副機既有 Codex Desktop 程序避免舊 Token 競爭
                try {
                    ExecuteCommand("ssh.exe", sshOpts + " " + user + "@" + host + " \"pkill -f chatgpt || true\"", 15000);
                } catch { }

                // 2. mkdir & chmod 700
                if (remoteDir != "~" && remoteDir != "/" && remoteDir != ".") {
                    ExecuteCommand("ssh.exe", sshOpts + " " + user + "@" + host + " \"mkdir -p " + remoteDir + " && chmod 700 " + remoteDir + "\"", 15000);
                }

                // 3. scp to tmp
                ExecuteCommand("scp.exe", scpOpts + " \"" + tempFile + "\" " + user + "@" + host + ":" + remoteTemp, 15000);

                // 4. atomic mv & chmod 600
                ExecuteCommand("ssh.exe", sshOpts + " " + user + "@" + host + " \"mv -f " + remoteTemp + " " + remotePath + " && chmod 600 " + remotePath + "\"", 15000);

                // 5. 自動偵測副機 X11 DISPLAY 並以背景喚起 Codex Desktop
                try {
                    string launchCmd = "DISP=\\$(ls -t /tmp/.X11-unix/ 2>/dev/null | grep -E '^X[0-9]+' | grep -v '^X0\\$' | head -n 1 | sed 's/^X/:/'); if [ -z \\\"\\$DISP\\\" ]; then DISP=\\\":0\\\"; fi; env DISPLAY=\\$DISP XDG_RUNTIME_DIR=/run/user/\\$(id -u) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\\$(id -u)/bus nohup /usr/bin/chatgpt </dev/null >/dev/null 2>&1 &";
                    ExecuteCommand("ssh.exe", sshOpts + " " + user + "@" + host + " \"" + launchCmd + "\"", 15000);
                } catch { }
            } finally {
                if (File.Exists(tempFile)) {
                    try {
                        File.WriteAllBytes(tempFile, new byte[Math.Max(64, authBytes.Length)]);
                        File.Delete(tempFile);
                    } catch { }
                }
            }
        }

        public static void PushAntigravityToRemote(byte[] credBytes, string host, string user, int port, string remoteAgBin) {
            if (credBytes == null || credBytes.Length == 0) {
                throw new ArgumentException("Antigravity 憑證內容為空。");
            }
            if (!IsValidRemoteHost(host) || !IsValidRemoteUser(user) || port < 1 || port > 65535) {
                throw new ArgumentException("遠端 SSH 參數格式無效。");
            }
            if (!string.IsNullOrEmpty(remoteAgBin) && !IsValidRemotePath(remoteAgBin)) {
                throw new ArgumentException("遠端 Antigravity 執行檔路徑格式無效。");
            }

            // Strip optional UTF-8 BOM before validating JSON and writing raw UTF-8 bytes
            byte[] payloadBytes = credBytes;
            if (payloadBytes.Length >= 3 && payloadBytes[0] == 0xEF && payloadBytes[1] == 0xBB && payloadBytes[2] == 0xBF) {
                payloadBytes = new byte[credBytes.Length - 3];
                Buffer.BlockCopy(credBytes, 3, payloadBytes, 0, payloadBytes.Length);
            }

            try {
                string jsonText = new UTF8Encoding(false, true).GetString(payloadBytes);
                var obj = new JavaScriptSerializer().DeserializeObject(jsonText);
                if (!(obj is Dictionary<string, object>)) {
                    throw new ArgumentException("Invalid JSON object.");
                }
            } catch {
                throw new ArgumentException("Antigravity 憑證不是有效的 UTF-8 JSON 格式。");
            }

            string guid = Guid.NewGuid().ToString("N");
            string tempFile = Path.GetTempFileName();
            try {
                File.WriteAllBytes(tempFile, payloadBytes);
                string sshOpts = string.Format("-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -p {0}", port);
                string scpOpts = string.Format("-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -P {0}", port);

                // Step A: create temp workspace on remote with 0700
                ExecuteCommand("ssh.exe", sshOpts + " " + user + "@" + host + " \"mkdir -p ~/.gemini/.switcher-tmp && chmod 700 ~/.gemini/.switcher-tmp\"", 15000);

                // Step B: upload raw UTF-8 credential file
                string remoteRelTmp = "~/.gemini/.switcher-tmp/ag-cred." + guid + ".tmp";
                ExecuteCommand("scp.exe", scpOpts + " \"" + tempFile + "\" " + user + "@" + host + ":" + remoteRelTmp, 15000);

                // Step C: run remote bash script via Base64 (LF-only)
                var sb = new StringBuilder();
                sb.Append("set -euo pipefail\n");
                sb.Append("TMP_FILE=\"$HOME/.gemini/.switcher-tmp/ag-cred.").Append(guid).Append(".tmp\"\n");
                sb.Append("ROLLBACK_FILE=\"$HOME/.gemini/.switcher-tmp/ag-rollback.").Append(guid).Append(".tmp\"\n");
                sb.Append("FALLBACK_TMP=\"$HOME/.gemini/.switcher-tmp/jetski.").Append(guid).Append(".tmp\"\n");
                sb.Append("REMOTE_AG_BIN='").Append(remoteAgBin ?? "").Append("'\n");
                sb.Append("cleanup() {\n");
                sb.Append("  for f in \"$TMP_FILE\" \"$ROLLBACK_FILE\" \"$FALLBACK_TMP\"; do\n");
                sb.Append("    if [ -n \"$f\" ] && [ -f \"$f\" ]; then\n");
                sb.Append("      sz=$(wc -c < \"$f\" 2>/dev/null || echo 0)\n");
                sb.Append("      if [ \"$sz\" -gt 0 ] 2>/dev/null; then\n");
                sb.Append("        dd if=/dev/zero of=\"$f\" bs=1 count=\"$sz\" conv=notrunc status=none 2>/dev/null || true\n");
                sb.Append("      fi\n");
                sb.Append("      rm -f \"$f\" 2>/dev/null || true\n");
                sb.Append("    fi\n");
                sb.Append("  done\n");
                sb.Append("}\n");
                sb.Append("trap cleanup EXIT\n");
                sb.Append("if [ ! -s \"$TMP_FILE\" ]; then\n");
                sb.Append("  echo \"副機未收到有效的 Antigravity 憑證暫存檔。\" >&2\n");
                sb.Append("  exit 1\n");
                sb.Append("fi\n");
                sb.Append("chmod 600 \"$TMP_FILE\"\n");
                sb.Append("if [ -n \"$REMOTE_AG_BIN\" ]; then\n");
                sb.Append("  case \"$REMOTE_AG_BIN\" in\n");
                sb.Append("    \"~/\"*) AG_BIN=\"$HOME/${REMOTE_AG_BIN#??}\" ;;\n");
                sb.Append("    \"~\")   AG_BIN=\"$HOME\" ;;\n");
                sb.Append("    *)     AG_BIN=\"$REMOTE_AG_BIN\" ;;\n");
                sb.Append("  esac\n");
                sb.Append("  if [ ! -x \"$AG_BIN\" ]; then\n");
                sb.Append("    echo \"找不到指定的副機 Antigravity 執行檔或無執行權限: $AG_BIN\" >&2\n");
                sb.Append("    exit 1\n");
                sb.Append("  fi\n");
                sb.Append("else\n");
                sb.Append("  AG_BIN=\"\"\n");
                sb.Append("  for cand in \"$HOME/.local/bin/antigravity\" \"$HOME/apps/antigravity/antigravity\" \"/usr/bin/antigravity\" \"/opt/antigravity/antigravity\"; do\n");
                sb.Append("    if [ -x \"$cand\" ]; then\n");
                sb.Append("      AG_BIN=\"$cand\"\n");
                sb.Append("      break\n");
                sb.Append("    fi\n");
                sb.Append("  done\n");
                sb.Append("  if [ -z \"$AG_BIN\" ]; then\n");
                sb.Append("    echo \"在副機找不到 Antigravity 2.0 桌面版執行檔。\" >&2\n");
                sb.Append("    exit 1\n");
                sb.Append("  fi\n");
                sb.Append("fi\n");
                sb.Append("AG_REAL=\"$(readlink -f \"$AG_BIN\")\"\n");
                sb.Append("case \"$AG_REAL\" in\n");
                sb.Append("  */antigravity-ide/*|*/antigravity-ide|*/agy) echo \"AG 執行檔請指定 Antigravity Desktop。\" >&2; exit 1 ;;\n");
                sb.Append("esac\n");
                sb.Append("LS_REAL=\"$(dirname \"$AG_REAL\")/resources/bin/language_server\"\n");
                sb.Append("UID_NUM=\"$(id -u)\"\n");
                sb.Append("export XDG_RUNTIME_DIR=\"/run/user/$UID_NUM\"\n");
                sb.Append("export DBUS_SESSION_BUS_ADDRESS=\"unix:path=/run/user/$UID_NUM/bus\"\n");
                sb.Append("if ! command -v secret-tool >/dev/null 2>&1; then\n");
                sb.Append("  echo \"副機未安裝 secret-tool，無法寫入 GNOME Keyring。\" >&2\n");
                sb.Append("  exit 1\n");
                sb.Append("fi\n");
                sb.Append("if [ ! -S \"/run/user/$UID_NUM/bus\" ]; then\n");
                sb.Append("  echo \"副機 GNOME Keyring 尚未解鎖或無法連線，已中止切換（尚未關閉副機 Antigravity）。請先登入副機桌面解鎖 Keyring 後重試。\" >&2\n");
                sb.Append("  exit 1\n");
                sb.Append("fi\n");
                sb.Append("if ! command -v python3 >/dev/null 2>&1; then\n");
                sb.Append("  echo \"副機未安裝 python3，無法執行憑證驗證與程序管理。\" >&2\n");
                sb.Append("  exit 1\n");
                sb.Append("fi\n");
                sb.Append("if command -v gdbus >/dev/null 2>&1; then\n");
                sb.Append("  LOCK_STATE=\"$(gdbus call --session --dest org.freedesktop.secrets --object-path /org/freedesktop/secrets/aliases/default --method org.freedesktop.DBus.Properties.Get org.freedesktop.Secret.Collection Locked 2>&1 || true)\"\n");
                sb.Append("  case \"$LOCK_STATE\" in\n");
                sb.Append("    *false*) ;;\n");
                sb.Append("    *)\n");
                sb.Append("      echo \"副機 GNOME Keyring 尚未解鎖或無法連線，已中止切換（尚未關閉副機 Antigravity）。請先登入副機桌面解鎖 Keyring 後重試。\" >&2\n");
                sb.Append("      exit 1\n");
                sb.Append("      ;;\n");
                sb.Append("  esac\n");
                sb.Append("fi\n");
                sb.Append("if timeout 8 secret-tool lookup service gemini username antigravity > \"$ROLLBACK_FILE\" 2>/dev/null; then\n");
                sb.Append("  if [ -s \"$ROLLBACK_FILE\" ]; then\n");
                sb.Append("    chmod 600 \"$ROLLBACK_FILE\"\n");
                sb.Append("  else\n");
                sb.Append("    rm -f \"$ROLLBACK_FILE\"\n");
                sb.Append("  fi\n");
                sb.Append("else\n");
                sb.Append("  rm -f \"$ROLLBACK_FILE\"\n");
                sb.Append("fi\n");
                sb.Append("python3 - \"$AG_REAL\" \"$LS_REAL\" <<'PY_STOP'\n");
                sb.Append("import os, signal, sys, time\n");
                sb.Append("ag_real = os.path.realpath(sys.argv[1])\n");
                sb.Append("ls_real = os.path.realpath(sys.argv[2])\n");
                sb.Append("uid = os.getuid()\n");
                sb.Append("def read_procs():\n");
                sb.Append("    procs = {}\n");
                sb.Append("    for name in os.listdir(\"/proc\"):\n");
                sb.Append("        if not name.isdigit():\n");
                sb.Append("            continue\n");
                sb.Append("        pid = int(name)\n");
                sb.Append("        try:\n");
                sb.Append("            if os.stat(f\"/proc/{pid}\").st_uid != uid:\n");
                sb.Append("                continue\n");
                sb.Append("            with open(f\"/proc/{pid}/stat\", \"r\", encoding=\"utf-8\", errors=\"replace\") as sf:\n");
                sb.Append("                stxt = sf.read()\n");
                sb.Append("            rest = stxt[stxt.rfind(\")\") + 2:].split()\n");
                sb.Append("            if rest[0] in (\"Z\", \"X\"):\n");
                sb.Append("                continue\n");
                sb.Append("            ppid = int(rest[1])\n");
                sb.Append("            stime = rest[19]\n");
                sb.Append("            exe = \"\"\n");
                sb.Append("            try:\n");
                sb.Append("                exe = os.path.realpath(f\"/proc/{pid}/exe\")\n");
                sb.Append("            except Exception:\n");
                sb.Append("                pass\n");
                sb.Append("            if exe.endswith(\" (deleted)\"):\n");
                sb.Append("                exe = exe[:-10]\n");
                sb.Append("            if os.path.basename(exe) in (\"node\", \"bash\", \"sh\", \"python3\"):\n");
                sb.Append("                with open(f\"/proc/{pid}/cmdline\", \"rb\") as cf:\n");
                sb.Append("                    args = cf.read(4096).split(b\"\\x00\")\n");
                sb.Append("                if len(args) > 1 and os.path.basename(args[1]) in (b\"agy\", b\"antigravity-ide\"):\n");
                sb.Append("                    exe = os.fsdecode(args[1])\n");
                sb.Append("            procs[pid] = (ppid, stime, exe)\n");
                sb.Append("        except Exception:\n");
                sb.Append("            continue\n");
                sb.Append("    return procs\n");
                sb.Append("protected = set()\n");
                sb.Append("cur = os.getpid()\n");
                sb.Append("procs0 = read_procs()\n");
                sb.Append("while cur > 1 and cur in procs0 and cur not in protected:\n");
                sb.Append("    protected.add(cur)\n");
                sb.Append("    cur = procs0[cur][0]\n");
                sb.Append("def clients(procs):\n");
                sb.Append("    return {pid: start for pid, (_, start, exe) in procs.items()\n");
                sb.Append("            if pid not in protected and exe not in (ag_real, ls_real) and\n");
                sb.Append("            (os.path.basename(exe) in (\"agy\", \"antigravity-ide\") or \"/antigravity-ide/\" in exe)}\n");
                sb.Append("def send(targets, sig):\n");
                sb.Append("    current = read_procs()\n");
                sb.Append("    for pid, start in targets.items():\n");
                sb.Append("        if pid in current and current[pid][1] == start:\n");
                sb.Append("            try:\n");
                sb.Append("                os.kill(pid, sig)\n");
                sb.Append("            except ProcessLookupError:\n");
                sb.Append("                pass\n");
                sb.Append("def check_clients(procs):\n");
                sb.Append("    if clients(procs):\n");
                sb.Append("        sys.exit(\"副機 Antigravity IDE 或 CLI 尚未關閉，憑證尚未替換。請確認是否有未完成的工作。\")\n");
                sb.Append("running = clients(procs0)\n");
                sb.Append("if running:\n");
                sb.Append("    roots = {pid: start for pid, start in running.items() if procs0[pid][0] not in running}\n");
                sb.Append("    send(roots, signal.SIGTERM)\n");
                sb.Append("    deadline = time.monotonic() + 8\n");
                sb.Append("    while True:\n");
                sb.Append("        procs0 = read_procs()\n");
                sb.Append("        if not clients(procs0):\n");
                sb.Append("            break\n");
                sb.Append("        if time.monotonic() >= deadline:\n");
                sb.Append("            check_clients(procs0)\n");
                sb.Append("        time.sleep(0.2)\n");
                sb.Append("def find_targets(procs):\n");
                sb.Append("    owned = {}\n");
                sb.Append("    for pid, (ppid, stime, exe) in procs.items():\n");
                sb.Append("        if pid in protected:\n");
                sb.Append("            continue\n");
                sb.Append("        if exe in (ag_real, ls_real):\n");
                sb.Append("            owned[pid] = stime\n");
                sb.Append("    changed = True\n");
                sb.Append("    while changed:\n");
                sb.Append("        changed = False\n");
                sb.Append("        for pid, (ppid, stime, exe) in procs.items():\n");
                sb.Append("            if pid in protected or pid in owned:\n");
                sb.Append("                continue\n");
                sb.Append("            if ppid in owned:\n");
                sb.Append("                owned[pid] = stime\n");
                sb.Append("                changed = True\n");
                sb.Append("    return owned\n");
                sb.Append("targets = find_targets(procs0)\n");
                sb.Append("send(targets, signal.SIGTERM)\n");
                sb.Append("deadline = time.monotonic() + 8.0\n");
                sb.Append("while time.monotonic() < deadline:\n");
                sb.Append("    procs = read_procs()\n");
                sb.Append("    check_clients(procs)\n");
                sb.Append("    alive = set(find_targets(procs).keys())\n");
                sb.Append("    for pid, stime in targets.items():\n");
                sb.Append("        if pid in procs and procs[pid][1] == stime:\n");
                sb.Append("            alive.add(pid)\n");
                sb.Append("    if not alive:\n");
                sb.Append("        sys.exit(0)\n");
                sb.Append("    time.sleep(0.2)\n");
                sb.Append("procs = read_procs()\n");
                sb.Append("check_clients(procs)\n");
                sb.Append("kill_list = dict(find_targets(procs))\n");
                sb.Append("for pid, stime in targets.items():\n");
                sb.Append("    if pid in procs and procs[pid][1] == stime:\n");
                sb.Append("        kill_list[pid] = stime\n");
                sb.Append("send(kill_list, signal.SIGKILL)\n");
                sb.Append("deadline = time.monotonic() + 4.0\n");
                sb.Append("while time.monotonic() < deadline:\n");
                sb.Append("    procs = read_procs()\n");
                sb.Append("    check_clients(procs)\n");
                sb.Append("    alive = set(find_targets(procs).keys())\n");
                sb.Append("    for pid, stime in kill_list.items():\n");
                sb.Append("        if pid in procs and procs[pid][1] == stime:\n");
                sb.Append("            alive.add(pid)\n");
                sb.Append("    if not alive:\n");
                sb.Append("        sys.exit(0)\n");
                sb.Append("    time.sleep(0.1)\n");
                sb.Append("sys.stderr.write(\"無法結束副機 Antigravity 或其背景服務，憑證尚未替換。\\n\")\n");
                sb.Append("sys.exit(1)\n");
                sb.Append("PY_STOP\n");
                sb.Append("python3 - \"$TMP_FILE\" \"$ROLLBACK_FILE\" <<'PY_STORE'\n");
                sb.Append("import json, os, re, subprocess, sys\n");
                sb.Append("tmp_file = sys.argv[1]\n");
                sb.Append("rollback_file = sys.argv[2]\n");
                sb.Append("with open(tmp_file, \"rb\") as f:\n");
                sb.Append("    expected = f.read()\n");
                sb.Append("json.loads(expected.decode(\"utf-8-sig\"))\n");
                sb.Append("def store_secret(data):\n");
                sb.Append("    p = subprocess.run([\"timeout\", \"8\", \"secret-tool\", \"store\", \"--label=Password for 'antigravity' on 'gemini'\", \"service\", \"gemini\", \"username\", \"antigravity\"], input=data, capture_output=True)\n");
                sb.Append("    if p.returncode != 0:\n");
                sb.Append("        err = p.stderr.decode(\"utf-8\", errors=\"replace\").strip()\n");
                sb.Append("        raise RuntimeError(f\"secret-tool store 失敗 (rc={p.returncode}): {err}\")\n");
                sb.Append("def lookup_secret():\n");
                sb.Append("    p = subprocess.run([\"timeout\", \"8\", \"secret-tool\", \"lookup\", \"service\", \"gemini\", \"username\", \"antigravity\"], capture_output=True)\n");
                sb.Append("    return p.stdout if p.returncode == 0 else None\n");
                sb.Append("def count_items():\n");
                sb.Append("    p = subprocess.run([\"timeout\", \"8\", \"secret-tool\", \"search\", \"--all\", \"service\", \"gemini\", \"username\", \"antigravity\"], capture_output=True)\n");
                sb.Append("    out = (p.stdout + b\"\\n\" + p.stderr).decode(\"utf-8\", errors=\"replace\")\n");
                sb.Append("    return len(re.findall(r\"^\\[/org/freedesktop/secrets/\", out, flags=re.M))\n");
                sb.Append("def verify_written():\n");
                sb.Append("    rb = lookup_secret()\n");
                sb.Append("    if rb is None or rb.rstrip(b\"\\r\\n\") != expected.rstrip(b\"\\r\\n\"):\n");
                sb.Append("        return False\n");
                sb.Append("    json.loads(rb.decode(\"utf-8\"))\n");
                sb.Append("    return True\n");
                sb.Append("try:\n");
                sb.Append("    store_secret(expected)\n");
                sb.Append("    if count_items() > 1 or not verify_written():\n");
                sb.Append("        subprocess.run([\"timeout\", \"8\", \"secret-tool\", \"clear\", \"service\", \"gemini\", \"username\", \"antigravity\"], capture_output=True)\n");
                sb.Append("        store_secret(expected)\n");
                sb.Append("        if not verify_written():\n");
                sb.Append("            raise RuntimeError(\"寫入 GNOME Keyring 後讀回驗證不相符。\")\n");
                sb.Append("except Exception as e:\n");
                sb.Append("    if os.path.exists(rollback_file) and os.path.getsize(rollback_file) > 0:\n");
                sb.Append("        try:\n");
                sb.Append("            with open(rollback_file, \"rb\") as rf:\n");
                sb.Append("                old_data = rf.read()\n");
                sb.Append("            subprocess.run([\"timeout\", \"8\", \"secret-tool\", \"clear\", \"service\", \"gemini\", \"username\", \"antigravity\"], capture_output=True)\n");
                sb.Append("            store_secret(old_data)\n");
                sb.Append("        except Exception:\n");
                sb.Append("            pass\n");
                sb.Append("    sys.stderr.write(f\"Antigravity GNOME Keyring 憑證寫入或驗證失敗：{e}\\n\")\n");
                sb.Append("    sys.exit(1)\n");
                sb.Append("PY_STORE\n");
                sb.Append("FALLBACK_FILE=\"$HOME/.gemini/jetski-standalone-oauth-token\"\n");
                sb.Append("if [ -f \"$FALLBACK_FILE\" ]; then\n");
                sb.Append("  FALLBACK_STAGE=\"$HOME/.gemini/.jetski-standalone-oauth-token.tmp.").Append(guid).Append("\"\n");
                sb.Append("  cp -f \"$TMP_FILE\" \"$FALLBACK_STAGE\"\n");
                sb.Append("  chmod 600 \"$FALLBACK_STAGE\"\n");
                sb.Append("  mv -f \"$FALLBACK_STAGE\" \"$FALLBACK_FILE\"\n");
                sb.Append("  chmod 600 \"$FALLBACK_FILE\"\n");
                sb.Append("fi\n");
                sb.Append("DISP=\"$(ls -t /tmp/.X11-unix/ 2>/dev/null | grep -E '^X[0-9]+' | grep -v '^X0$' | head -n 1 | sed 's/^X/:/' || true)\"\n");
                sb.Append("if [ -z \"$DISP\" ]; then\n");
                sb.Append("  DISP=\":0\"\n");
                sb.Append("fi\n");
                sb.Append("if command -v setsid >/dev/null 2>&1; then\n");
                sb.Append("  setsid env DISPLAY=\"$DISP\" XDG_RUNTIME_DIR=\"/run/user/$UID_NUM\" DBUS_SESSION_BUS_ADDRESS=\"unix:path=/run/user/$UID_NUM/bus\" GTK_IM_MODULE=ibus QT_IM_MODULE=ibus XMODIFIERS=@im=ibus \"$AG_BIN\" </dev/null >/dev/null 2>&1 &\n");
                sb.Append("else\n");
                sb.Append("  nohup env DISPLAY=\"$DISP\" XDG_RUNTIME_DIR=\"/run/user/$UID_NUM\" DBUS_SESSION_BUS_ADDRESS=\"unix:path=/run/user/$UID_NUM/bus\" GTK_IM_MODULE=ibus QT_IM_MODULE=ibus XMODIFIERS=@im=ibus \"$AG_BIN\" </dev/null >/dev/null 2>&1 &\n");
                sb.Append("fi\n");

                sb.Append("python3 - \"$AG_REAL\" <<'PY_STARTED'\n");
                sb.Append("import os, sys, time\n");
                sb.Append("def started():\n");
                sb.Append("    for name in os.listdir(\"/proc\"):\n");
                sb.Append("        if not name.isdigit():\n");
                sb.Append("            continue\n");
                sb.Append("        try:\n");
                sb.Append("            path = \"/proc/\" + name\n");
                sb.Append("            if os.stat(path).st_uid == os.getuid() and os.path.realpath(path + \"/exe\") == sys.argv[1]:\n");
                sb.Append("                return True\n");
                sb.Append("        except OSError:\n");
                sb.Append("            pass\n");
                sb.Append("    return False\n");
                sb.Append("for _ in range(25):\n");
                sb.Append("    time.sleep(0.2)\n");
                sb.Append("    if started():\n");
                sb.Append("        break\n");
                sb.Append("else:\n");
                sb.Append("    sys.exit(\"憑證已更新，但未偵測到副機 Antigravity Desktop 啟動，請確認桌面環境。\")\n");
                sb.Append("PY_STARTED\n");
                string b64Script = Convert.ToBase64String(new UTF8Encoding(false).GetBytes(sb.ToString()));
                ExecuteCommand("ssh.exe", sshOpts + " " + user + "@" + host + " \"echo " + b64Script + " | base64 -d | bash\"", 100000);
            } finally {
                if (File.Exists(tempFile)) {
                    try {
                        File.WriteAllBytes(tempFile, new byte[Math.Max(64, payloadBytes.Length)]);
                        File.Delete(tempFile);
                    } catch { }
                }
            }
        }

        private static string EscapeJson(string s) {
            if (s == null) return "";
            return s.Replace("\\", "\\\\").Replace("\"", "\\\"").Replace("\r", "").Replace("\n", " ");
        }

        private void SendResponse(NetworkStream stream, int statusCode, string statusDesc, string contentType, byte[] content, string setCookie) {
            var sb = new StringBuilder();
            sb.AppendFormat("HTTP/1.1 {0} {1}\r\n", statusCode, statusDesc);
            sb.AppendFormat("Content-Type: {0}\r\n", contentType);
            sb.AppendFormat("Content-Length: {0}\r\n", content.Length);
            sb.Append("Connection: close\r\n");
            if (!string.IsNullOrEmpty(setCookie)) {
                sb.AppendFormat("Set-Cookie: {0}\r\n", setCookie);
            }
            sb.Append("\r\n");

            byte[] headerBytes = Encoding.UTF8.GetBytes(sb.ToString());
            stream.Write(headerBytes, 0, headerBytes.Length);
            if (content.Length > 0) {
                stream.Write(content, 0, content.Length);
            }
            stream.Flush();
        }
    }
}
'@
}

$script:WebDashboardInstance = $null

function New-RandomPin {
    return ('{0:D6}' -f (Get-Random -Minimum 100000 -Maximum 999999))
}

function Get-HostIpAddress {
    try {
        $ips = [System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) | Where-Object {
            $_.AddressFamily -eq 'InterNetwork' -and !$_.IPAddressToString.StartsWith('127.')
        }
        $primary = $ips | Where-Object { $_.IPAddressToString -like '192.168.*' } | Select-Object -First 1
        if ($primary) { return $primary.IPAddressToString }
        if ($ips.Count -gt 0) { return $ips[0].IPAddressToString }
    } catch { }
    return '127.0.0.1'
}

function Start-WebDashboard {
    param(
        [int]$Port = 8998,
        [string]$Pin,
        [string]$HostActiveKey,
        [string]$RemoteHost = '192.168.1.195',
        [string]$RemoteUser = 'vince',
        [int]$RemotePort = 22,
        [string]$AGHostActiveKey = '',
        [string]$RemoteCodexPath = '~/.codex/auth.json',
        [string]$RemoteAGBin = ''
    )

    if ($script:WebDashboardInstance -and $script:WebDashboardInstance.IsRunning) {
        $script:WebDashboardInstance.Stop()
    }

    if (!$Pin) { $Pin = New-RandomPin }

    $htmlPath = Join-Path $PSScriptRoot 'assets\web\index.html'
    $htmlContent = if (Test-Path -LiteralPath $htmlPath) {
        [System.IO.File]::ReadAllText($htmlPath, [System.Text.Encoding]::UTF8)
    } else {
        '<!DOCTYPE html><html><body><h1>Codex / Antigravity Web Dashboard</h1></body></html>'
    }

    $server = New-Object CodexSwitcher.Web.DashboardServer
    $server.HostActiveKey = $HostActiveKey
    $server.AGHostActiveKey = $AGHostActiveKey
    $server.RemoteHost = $RemoteHost
    $server.RemoteUser = $RemoteUser
    $server.RemotePort = $RemotePort
    $server.RemoteCodexPath = if ($RemoteCodexPath) { $RemoteCodexPath } else { '~/.codex/auth.json' }
    $server.RemoteAGBin = if ($RemoteAGBin) { $RemoteAGBin } else { '' }
    $server.HtmlContent = $htmlContent

    $server.Start($Port, $Pin)
    $hostIp = Get-HostIpAddress
    $server.HostIp = $hostIp
    $server.Url = "http://$($hostIp):$Port"
    $script:WebDashboardInstance = $server
    return $server
}

function Stop-WebDashboard {
    if ($script:WebDashboardInstance) {
        $script:WebDashboardInstance.Stop()
        $script:WebDashboardInstance = $null
    }
}

function Update-WebDashboardState {
    param(
        [string]$HostActiveKey,
        [string]$RemoteHost,
        [string]$RemoteUser,
        [int]$RemotePort,
        [string]$RemoteCodexPath,
        [string]$RemoteAGBin,
        [object[]]$AccountsList,
        [string]$AGHostActiveKey,
        [object[]]$AGAccountsList
    )
    if ($script:WebDashboardInstance -and $script:WebDashboardInstance.IsRunning) {
        if ($PSBoundParameters.ContainsKey('HostActiveKey')) { $script:WebDashboardInstance.HostActiveKey = $HostActiveKey }
        if ($PSBoundParameters.ContainsKey('AGHostActiveKey')) { $script:WebDashboardInstance.AGHostActiveKey = $AGHostActiveKey }
        if ($RemoteHost) { $script:WebDashboardInstance.RemoteHost = $RemoteHost }
        if ($RemoteUser) { $script:WebDashboardInstance.RemoteUser = $RemoteUser }
        if ($PSBoundParameters.ContainsKey('RemotePort') -and $RemotePort -ge 1 -and $RemotePort -le 65535) {
            $script:WebDashboardInstance.RemotePort = $RemotePort
        }
        if ($RemoteCodexPath) { $script:WebDashboardInstance.RemoteCodexPath = $RemoteCodexPath }
        if ($PSBoundParameters.ContainsKey('RemoteAGBin')) {
            $script:WebDashboardInstance.RemoteAGBin = if ($RemoteAGBin) { $RemoteAGBin } else { '' }
        }

        if ($PSBoundParameters.ContainsKey('AccountsList')) {
            $codexCreds = New-Object 'System.Collections.Generic.Dictionary[string, byte[]]' ([System.StringComparer]::OrdinalIgnoreCase)
            $dtos = @()
            foreach ($acc in $AccountsList) {
                if ($acc.Key -and $acc.Bytes) {
                    $codexCreds[$acc.Key] = [byte[]]$acc.Bytes
                }
                $isHostActive = [bool]($acc.Key -and $script:WebDashboardInstance.HostActiveKey -and ($acc.Key -ieq $script:WebDashboardInstance.HostActiveKey))
                $dtos += [pscustomobject]@{
                    product = 'codex'
                    key = $acc.Key
                    name = $acc.Name
                    email = $acc.Email
                    plan = $acc.Plan
                    primary = $acc.Primary
                    secondary = $acc.Secondary
                    primary_remaining = $acc.PrimaryRemaining
                    secondary_remaining = $acc.SecondaryRemaining
                    status = if ($null -ne $acc.Status) { [string]$acc.Status } else { '' }
                    detail = if ($null -ne $acc.Detail) { [string]$acc.Detail } else { '' }
                    saved = $acc.Saved
                    is_host_active = $isHostActive
                    locked = $isHostActive
                    lock_reason = if ($isHostActive) { '此帳號目前正由主機執勤中，已鎖定禁止副機切換。' } else { '' }
                }
            }
            $script:WebDashboardInstance.ReplaceCodexCredentials($codexCreds)
            $script:WebDashboardInstance.AccountsJson = if ($dtos.Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject @($dtos) -Depth 5 -Compress }
        }

        if ($PSBoundParameters.ContainsKey('AGAccountsList')) {
            $agCreds = New-Object 'System.Collections.Generic.Dictionary[string, byte[]]' ([System.StringComparer]::OrdinalIgnoreCase)
            $agDtos = @()
            foreach ($acc in $AGAccountsList) {
                if ($acc.Key -and $acc.Bytes) {
                    $agCreds[$acc.Key] = [byte[]]$acc.Bytes
                }
                $isHostActive = [bool]($acc.Key -and $script:WebDashboardInstance.AGHostActiveKey -and ($acc.Key -ieq $script:WebDashboardInstance.AGHostActiveKey))
                $agDtos += [pscustomobject]@{
                    product = 'antigravity'
                    key = $acc.Key
                    name = $acc.Name
                    email = $acc.Email
                    plan = $acc.Plan
                    primary = $acc.Primary
                    secondary = $acc.Secondary
                    primary_remaining = $acc.PrimaryRemaining
                    secondary_remaining = $acc.SecondaryRemaining
                    status = if ($null -ne $acc.Status) { [string]$acc.Status } else { '' }
                    detail = if ($null -ne $acc.Detail) { [string]$acc.Detail } else { '' }
                    saved = $acc.Saved
                    is_host_active = $isHostActive
                    locked = $isHostActive
                    lock_reason = if ($isHostActive) { '此 Antigravity 帳號目前正由主機執勤中，已鎖定禁止副機切換。' } else { '' }
                }
            }
            $script:WebDashboardInstance.ReplaceAGCredentials($agCreds)
            $script:WebDashboardInstance.AGAccountsJson = if ($agDtos.Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject @($agDtos) -Depth 5 -Compress }
        }
    }
}
