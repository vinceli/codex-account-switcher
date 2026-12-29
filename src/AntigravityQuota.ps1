function Initialize-AGQuotaClient {
    if ('AntigravitySwitcher.QuotaClient' -as [type]) { return }
    Add-Type -ReferencedAssemblies System.Net.Http,System.Web.Extensions -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Diagnostics;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

namespace AntigravitySwitcher {
    public sealed class QuotaReply {
        public string Status;
        public string Json;
        public string PlanJson;
        public string ModelsJson;
        public string ModelsStatus;
        public DateTimeOffset ReceivedAt;
    }

    public sealed class WakeupReply {
        public string Status;
        public string Model;
        public string ModelsJson;
        public string Detail;
        public DateTimeOffset ReceivedAt;
    }

    public sealed class ModelsReply {
        public string Status;
        public string ModelsJson;
        public string Detail;
    }

    public static class QuotaClient {
        private sealed class TokenRefreshResult {
            public string Status;
            public string AccessToken;
        }

        private const string QuotaUrl = "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary";
        private const string PlanUrl = "https://daily-cloudcode-pa.googleapis.com/v1internal:loadCodeAssist";
        private const string ModelsUrl = "https://daily-cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels";
        private const string GenerateContentUrl = "https://daily-cloudcode-pa.googleapis.com/v1internal:generateContent";
        private const string DefaultWakeupModel = "gemini-helium-low";
        private const string TokenUrl = "https://oauth2.googleapis.com/token";
        private const string LegacyClientId = "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com";
        private const string UnifiedClientId = "884354919052-36trc1jjb3tguiac32ov6cod268c5blh.apps.googleusercontent.com";
        private const int MaxClientIds = 16;
        private const int MaxClientSecrets = 32;
        private static readonly object SecretCacheLock = new object();
        private static string _cachedBinaryFingerprint;
        private static string[] _cachedClientIds;
        private static string[] _cachedSecrets;
        private static string _verifiedLegacyClientId;
        private static string _verifiedLegacySecret;
        private static string _verifiedUnifiedClientId;
        private static string _verifiedUnifiedSecret;

        private static HttpRequestMessage Request(string url, string token, string body, string userAgent, bool isUnified) {
            var request = new HttpRequestMessage(HttpMethod.Post, url);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            request.Headers.TryAddWithoutValidation("User-Agent", userAgent);
            if (isUnified) request.Headers.TryAddWithoutValidation("X-Aicode-Account-Track", "consumer");
            request.Content = new StringContent(body, Encoding.UTF8, "application/json");
            return request;
        }

        private static string InstalledUserAgent(string binaryPath) {
            string architecture = Environment.GetEnvironmentVariable("PROCESSOR_ARCHITECTURE") == "ARM64" ? "arm64" :
                (Environment.Is64BitOperatingSystem ? "amd64" : "386");
            string platform = " windows/" + architecture;
            const string product = "antigravity/hub";
            try {
                if (string.IsNullOrEmpty(binaryPath)) return product + platform;
                string appPath = Path.GetFullPath(Path.Combine(Path.GetDirectoryName(binaryPath), "..", "..", "Antigravity.exe"));
                if (File.Exists(appPath)) {
                    var version = Regex.Match(FileVersionInfo.GetVersionInfo(appPath).FileVersion ?? "", @"^\s*(\d+\.\d+\.\d+(?:\.\d+)?)");
                    if (version.Success) return product + "/" + version.Groups[1].Value + platform;
                }
            } catch (IOException) { }
              catch (ArgumentException) { }
              catch (UnauthorizedAccessException) { }
            return product + platform;
        }

        private static bool HasPrimaryQuotas(string json) {
            try {
                var root = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(json);
                var buckets = new List<object>();
                object value;
                if (root.TryGetValue("buckets", out value) && value is System.Collections.IEnumerable)
                    foreach (var bucket in (System.Collections.IEnumerable)value) buckets.Add(bucket);
                if (root.TryGetValue("groups", out value) && value is System.Collections.IEnumerable) {
                    foreach (var entry in (System.Collections.IEnumerable)value) {
                        var group = entry as Dictionary<string, object>;
                        if (group != null && group.TryGetValue("buckets", out value) && value is System.Collections.IEnumerable)
                            foreach (var bucket in (System.Collections.IEnumerable)value) buckets.Add(bucket);
                    }
                }
                bool hasGemini = false, hasThirdParty = false;
                foreach (var entry in buckets) {
                    var bucket = entry as Dictionary<string, object>;
                    object id, fraction, disabled;
                    if (bucket == null || !bucket.TryGetValue("bucketId", out id) ||
                        !bucket.TryGetValue("remainingFraction", out fraction) || fraction == null ||
                        (bucket.TryGetValue("disabled", out disabled) && disabled is bool && (bool)disabled)) continue;
                    string bucketId = id as string;
                    if (bucketId != "gemini-5h" && bucketId != "3p-5h") continue;
                    double remaining = Convert.ToDouble(fraction, System.Globalization.CultureInfo.InvariantCulture);
                    if (remaining >= 0 && remaining <= 1) {
                        if (bucketId == "gemini-5h") hasGemini = true;
                        else hasThirdParty = true;
                    }
                }
                return hasGemini && hasThirdParty;
            } catch { }
            return false;
        }

        private static string[] BuildOrderedValues(string[] values, string preferred) {
            if (values == null || values.Length == 0) return new string[0];
            if (string.IsNullOrEmpty(preferred)) return (string[])values.Clone();
            var ordered = new List<string>(values.Length);
            bool hasPreferred = false;
            foreach (var value in values) {
                if (value == preferred) {
                    hasPreferred = true;
                    break;
                }
            }
            if (hasPreferred) ordered.Add(preferred);
            foreach (var value in values) {
                if (!hasPreferred || value != preferred) ordered.Add(value);
            }
            return ordered.ToArray();
        }

        private static List<string> BuildClientIdCandidates(string[] scannedClientIds, bool isUnified, string verifiedClientId) {
            var candidates = new List<string>();
            var seen = new HashSet<string>(StringComparer.Ordinal);
            if (!string.IsNullOrEmpty(verifiedClientId) && seen.Add(verifiedClientId)) candidates.Add(verifiedClientId);
            string defaultId = isUnified ? UnifiedClientId : LegacyClientId;
            if (seen.Add(defaultId)) candidates.Add(defaultId);
            if (scannedClientIds != null) {
                foreach (var cid in scannedClientIds) {
                    if (!string.IsNullOrEmpty(cid) && seen.Add(cid)) candidates.Add(cid);
                }
            }
            return candidates;
        }

        private static void InstalledClientCredentials(string binaryPath, out string fingerprint, out string[] clientIds, out string[] secrets) {
            fingerprint = null;
            clientIds = new string[0];
            secrets = new string[0];
            if (string.IsNullOrEmpty(binaryPath) || !File.Exists(binaryPath)) return;
            var info = new FileInfo(binaryPath);
            fingerprint = Path.GetFullPath(binaryPath) + "|" + info.Length + "|" + info.LastWriteTimeUtc.Ticks;
            lock (SecretCacheLock) {
                if (_cachedBinaryFingerprint == fingerprint && _cachedSecrets != null && _cachedClientIds != null) {
                    clientIds = (string[])_cachedClientIds.Clone();
                    secrets = (string[])_cachedSecrets.Clone();
                    return;
                }
            }
            var seenClientIds = new HashSet<string>(StringComparer.Ordinal);
            var foundClientIds = new List<string>();
            var seenSecrets = new HashSet<string>(StringComparer.Ordinal);
            var foundSecrets = new List<string>();
            const int carrySize = 128;
            var buffer = new byte[65536 + carrySize];
            int carry = 0;
            using (var stream = File.OpenRead(binaryPath)) {
                int read;
                while ((read = stream.Read(buffer, carry, 65536)) > 0) {
                    int length = carry + read;
                    string chunk = Encoding.ASCII.GetString(buffer, 0, length);
                    if (foundClientIds.Count < MaxClientIds) {
                        foreach (Match match in Regex.Matches(chunk, @"[0-9]+-[A-Za-z0-9_-]+\.apps\.googleusercontent\.com")) {
                            if (seenClientIds.Add(match.Value)) {
                                foundClientIds.Add(match.Value);
                                if (foundClientIds.Count >= MaxClientIds) break;
                            }
                        }
                    }
                    if (foundSecrets.Count < MaxClientSecrets) {
                        foreach (Match match in Regex.Matches(chunk, @"GOCSPX-[A-Za-z0-9_-]{28}")) {
                            if (seenSecrets.Add(match.Value)) {
                                foundSecrets.Add(match.Value);
                                if (foundSecrets.Count >= MaxClientSecrets) break;
                            }
                        }
                    }
                    if (foundClientIds.Count >= MaxClientIds && foundSecrets.Count >= MaxClientSecrets) break;
                    carry = Math.Min(carrySize, length);
                    Buffer.BlockCopy(buffer, length - carry, buffer, 0, carry);
                }
            }
            var idResult = foundClientIds.ToArray();
            var secretResult = foundSecrets.ToArray();
            lock (SecretCacheLock) {
                _cachedBinaryFingerprint = fingerprint;
                _cachedClientIds = idResult;
                _cachedSecrets = secretResult;
                _verifiedLegacyClientId = null;
                _verifiedLegacySecret = null;
                _verifiedUnifiedClientId = null;
                _verifiedUnifiedSecret = null;
                clientIds = (string[])idResult.Clone();
                secrets = (string[])secretResult.Clone();
            }
        }

        private static void GetVerifiedCredential(string fingerprint, bool isUnified, out string clientId, out string secret) {
            clientId = null;
            secret = null;
            if (string.IsNullOrEmpty(fingerprint)) return;
            lock (SecretCacheLock) {
                if (_cachedBinaryFingerprint != fingerprint) return;
                clientId = isUnified ? _verifiedUnifiedClientId : _verifiedLegacyClientId;
                secret = isUnified ? _verifiedUnifiedSecret : _verifiedLegacySecret;
            }
        }

        private static void RememberVerifiedCredential(string fingerprint, bool isUnified, string clientId, string secret) {
            if (string.IsNullOrEmpty(fingerprint) || string.IsNullOrEmpty(clientId) || string.IsNullOrEmpty(secret)) return;
            lock (SecretCacheLock) {
                if (_cachedBinaryFingerprint != fingerprint) return;
                if (isUnified) {
                    _verifiedUnifiedClientId = clientId;
                    _verifiedUnifiedSecret = secret;
                } else {
                    _verifiedLegacyClientId = clientId;
                    _verifiedLegacySecret = secret;
                }
            }
        }

        private static bool IsOAuthError(int statusCode, string responseBody, string expectedError) {
            if (statusCode != 400 && statusCode != 401) return false;
            try {
                var payload = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(responseBody);
                object error;
                if (payload != null && payload.TryGetValue("error", out error) && error is string) {
                    return string.Equals((string)error, expectedError, StringComparison.OrdinalIgnoreCase);
                }
            } catch { }
            return false;
        }

        private static async Task<TokenRefreshResult> RefreshAccessTokenAsync(HttpClient client, string refreshToken,
            bool isUnified, string binaryPath, CancellationToken cancellation) {
            if (string.IsNullOrEmpty(refreshToken)) return new TokenRefreshResult { Status = "HTTP 401" };
            string fingerprint;
            string[] scannedClientIds;
            string[] scannedSecrets;
            InstalledClientCredentials(binaryPath, out fingerprint, out scannedClientIds, out scannedSecrets);
            if (scannedSecrets.Length == 0) return new TokenRefreshResult { Status = "ClientUnavailable" };
            string verifiedClientId;
            string verifiedSecret;
            GetVerifiedCredential(fingerprint, isUnified, out verifiedClientId, out verifiedSecret);
            var candidateClientIds = BuildClientIdCandidates(scannedClientIds, isUnified, verifiedClientId);
            string otherDefaultClientId = isUnified ? LegacyClientId : UnifiedClientId;
            bool allInvalidClient = true;
            int lastRefreshStatus = 0;
            for (int ci = 0; ci < candidateClientIds.Count; ci++) {
                string candidateClientId = candidateClientIds[ci];
                string preferredSecret = candidateClientId == verifiedClientId ? verifiedSecret : null;
                string[] orderedSecrets = BuildOrderedValues(scannedSecrets, preferredSecret);
                foreach (var secret in orderedSecrets) {
                    var form = new Dictionary<string, string> {
                        { "client_id", candidateClientId }, { "client_secret", secret },
                        { "refresh_token", refreshToken }, { "grant_type", "refresh_token" }
                    };
                    using (var refresh = new HttpRequestMessage(HttpMethod.Post, TokenUrl)) {
                        refresh.Content = new FormUrlEncodedContent(form);
                        using (var response = await client.SendAsync(refresh, cancellation).ConfigureAwait(false)) {
                            int refreshCode = (int)response.StatusCode;
                            string body = await response.Content.ReadAsStringAsync().ConfigureAwait(false);
                            if (!response.IsSuccessStatusCode) {
                                lastRefreshStatus = refreshCode;
                                if (IsOAuthError(refreshCode, body, "invalid_client")) continue;
                                if (IsOAuthError(refreshCode, body, "unauthorized_client")) {
                                    allInvalidClient = false;
                                    if (!candidateClientIds.Contains(otherDefaultClientId)) {
                                        candidateClientIds.Add(otherDefaultClientId);
                                    }
                                    break;
                                }
                                allInvalidClient = false;
                                return new TokenRefreshResult { Status = "Refresh HTTP " + refreshCode };
                            }
                            var values = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(body);
                            object refreshed;
                            if (values == null || !values.TryGetValue("access_token", out refreshed) || !(refreshed is string) || string.IsNullOrEmpty((string)refreshed))
                                return new TokenRefreshResult { Status = "RefreshFormat" };
                            RememberVerifiedCredential(fingerprint, isUnified, candidateClientId, secret);
                            return new TokenRefreshResult { Status = "OK", AccessToken = (string)refreshed };
                        }
                    }
                }
            }
            return new TokenRefreshResult { Status = allInvalidClient ? "ClientUnavailable" : ("Refresh HTTP " + lastRefreshStatus) };
        }

        private static bool IsDisabledOrArgonModel(string modelId, Dictionary<string, object> info) {
            if (string.IsNullOrEmpty(modelId)) return true;
            if (modelId.EndsWith("-disabled", StringComparison.OrdinalIgnoreCase) ||
                modelId.EndsWith("_disabled", StringComparison.OrdinalIgnoreCase)) return true;
            if (Regex.IsMatch(modelId, @"(^|-)argon($|-)", RegexOptions.IgnoreCase)) return true;
            if (info != null) {
                object disabled;
                if (info.TryGetValue("disabled", out disabled) && disabled is bool && (bool)disabled) return true;
                object displayName;
                if (info.TryGetValue("displayName", out displayName) && displayName is string &&
                    Regex.IsMatch((string)displayName, @"\bArgon\b", RegexOptions.IgnoreCase)) return true;
            }
            return false;
        }

        public static string ResolveLowestPriceModel(string modelsJson) {
            if (string.IsNullOrWhiteSpace(modelsJson)) return DefaultWakeupModel;
            try {
                var root = new JavaScriptSerializer { MaxJsonLength = 4 * 1024 * 1024 }
                    .Deserialize<Dictionary<string, object>>(modelsJson);
                if (root == null) return DefaultWakeupModel;
                object modelsObj;
                var modelsDict = root.TryGetValue("models", out modelsObj) ? modelsObj as Dictionary<string, object> : null;
                if (modelsDict != null) {
                    object heliumInfoObj;
                    if (modelsDict.TryGetValue(DefaultWakeupModel, out heliumInfoObj) &&
                        !IsDisabledOrArgonModel(DefaultWakeupModel, heliumInfoObj as Dictionary<string, object>)) {
                        return DefaultWakeupModel;
                    }
                    string fallbackLow = null;
                    string fallbackFlash = null;
                    foreach (var kv in modelsDict) {
                        string id = kv.Key;
                        var info = kv.Value as Dictionary<string, object>;
                        if (IsDisabledOrArgonModel(id, info)) continue;
                        if (!id.StartsWith("gemini-", StringComparison.OrdinalIgnoreCase)) continue;
                        if (id.IndexOf("image", StringComparison.OrdinalIgnoreCase) >= 0) continue;
                        if (id.IndexOf("flash-lite", StringComparison.OrdinalIgnoreCase) >= 0) continue;
                        if (id.EndsWith("-low", StringComparison.OrdinalIgnoreCase)) {
                            if (fallbackLow == null || string.Compare(id, fallbackLow, StringComparison.OrdinalIgnoreCase) < 0)
                                fallbackLow = id;
                        } else if (id.IndexOf("flash", StringComparison.OrdinalIgnoreCase) >= 0) {
                            if (fallbackFlash == null || string.Compare(id, fallbackFlash, StringComparison.OrdinalIgnoreCase) < 0)
                                fallbackFlash = id;
                        }
                    }
                    if (!string.IsNullOrEmpty(fallbackLow)) return fallbackLow;
                    if (!string.IsNullOrEmpty(fallbackFlash)) return fallbackFlash;
                }
            } catch { }
            return DefaultWakeupModel;
        }

        private static string ExtractProjectId(string planJson) {
            if (string.IsNullOrEmpty(planJson)) return null;
            try {
                var plan = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(planJson);
                object project;
                if (plan != null && plan.TryGetValue("cloudaicompanionProject", out project) &&
                    project is string && !string.IsNullOrEmpty((string)project))
                    return (string)project;
            } catch { }
            return null;
        }

        private static string SanitizeText(string text) {
            if (string.IsNullOrEmpty(text)) return "";
            string clean = Regex.Replace(text, @"[\r\n\t]+", " ");
            clean = Regex.Replace(clean, @"(?i)Bearer\s+\S+", "Bearer [redacted]");
            clean = Regex.Replace(clean, @"eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(?:\.[A-Za-z0-9_-]*)?", "[jwt]");
            clean = Regex.Replace(clean, @"\bsk-[A-Za-z0-9_-]{8,}", "[key]");
            clean = Regex.Replace(clean, @"\bGOCSPX-[A-Za-z0-9_-]{8,}", "[secret]");
            clean = Regex.Replace(clean, @"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}", "[email]");
            clean = Regex.Replace(clean, @"\s+", " ").Trim();
            if (clean.Length > 160) clean = clean.Substring(0, 160);
            return clean;
        }

        private static string ExtractGoogleErrorSummary(string body) {
            if (string.IsNullOrWhiteSpace(body)) return "";
            try {
                var root = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(body);
                if (root == null) return "";
                object errObj;
                if (root.TryGetValue("error", out errObj)) {
                    var errDict = errObj as Dictionary<string, object>;
                    if (errDict != null) {
                        object statusObj, msgObj;
                        string status = errDict.TryGetValue("status", out statusObj) ? statusObj as string : null;
                        string msg = errDict.TryGetValue("message", out msgObj) ? SanitizeText(msgObj as string) : null;
                        if (!string.IsNullOrEmpty(status) && !string.IsNullOrEmpty(msg))
                            return "GoogleStatus=" + SanitizeText(status) + ", Msg=" + msg;
                        if (!string.IsNullOrEmpty(status)) return "GoogleStatus=" + SanitizeText(status);
                        if (!string.IsNullOrEmpty(msg)) return "Msg=" + msg;
                    } else if (errObj is string) {
                        return "Msg=" + SanitizeText((string)errObj);
                    }
                }
            } catch { }
            return "";
        }

        private static string FormatPhaseDetail(string phase, string extra) {
            if (string.IsNullOrEmpty(extra)) return "Phase=" + phase;
            return "Phase=" + phase + ", " + extra;
        }

        public static Task<QuotaReply> Fetch(string accessToken, string refreshToken,
            string binaryPath, CancellationToken cancellation, HttpMessageHandler handler) {
            return Fetch(accessToken, refreshToken, false, binaryPath, cancellation, handler);
        }

        public static async Task<QuotaReply> Fetch(string accessToken, string refreshToken, bool isUnified,
            string binaryPath, CancellationToken cancellation, HttpMessageHandler handler) {
            try {
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                using (var client = new HttpClient(handler ?? new HttpClientHandler {
                    AllowAutoRedirect = false, UseCookies = false
                })) {
                    client.Timeout = TimeSpan.FromSeconds(12);
                    client.MaxResponseContentBufferSize = 4 * 1024 * 1024;
                    string token = accessToken;
                    string userAgent = InstalledUserAgent(binaryPath);
                    for (int attempt = 0; attempt < 2; attempt++) {
                        using (var request = Request(QuotaUrl, token, "{}", userAgent, isUnified))
                        using (var response = await client.SendAsync(request, cancellation).ConfigureAwait(false)) {
                            int code = (int)response.StatusCode;
                            if (code == 200) {
                                var result = new QuotaReply {
                                    Status = "OK", ReceivedAt = DateTimeOffset.UtcNow,
                                    Json = await response.Content.ReadAsStringAsync().ConfigureAwait(false)
                                };
                                try {
                                    using (var planRequest = Request(PlanUrl, token, "{\"metadata\":{\"ideType\":\"ANTIGRAVITY\"}}", userAgent, isUnified))
                                    using (var planResponse = await client.SendAsync(planRequest, cancellation).ConfigureAwait(false)) {
                                        if (planResponse.IsSuccessStatusCode)
                                            result.PlanJson = await planResponse.Content.ReadAsStringAsync().ConfigureAwait(false);
                                    }
                                } catch (HttpRequestException) { }
                                  catch (OperationCanceledException) { }
                                if (!HasPrimaryQuotas(result.Json)) {
                                    try {
                                        string project = ExtractProjectId(result.PlanJson);
                                        var body = !string.IsNullOrEmpty(project)
                                            ? new JavaScriptSerializer().Serialize(new { project = project })
                                            : "{}";
                                        using (var modelRequest = Request(ModelsUrl, token, body, userAgent, isUnified))
                                        using (var modelResponse = await client.SendAsync(modelRequest, cancellation).ConfigureAwait(false)) {
                                            result.ModelsStatus = "HTTP " + (int)modelResponse.StatusCode;
                                            if (modelResponse.IsSuccessStatusCode)
                                                result.ModelsJson = await modelResponse.Content.ReadAsStringAsync().ConfigureAwait(false);
                                        }
                                    } catch (HttpRequestException) { result.ModelsStatus = "NetworkError"; }
                                      catch (OperationCanceledException) { result.ModelsStatus = cancellation.IsCancellationRequested ? "Canceled" : "Timeout"; }
                                }
                                return result;
                            }
                            if (code != 401 || attempt > 0) return new QuotaReply { Status = "HTTP " + code };
                        }
                        var refreshed = await RefreshAccessTokenAsync(client, refreshToken, isUnified, binaryPath, cancellation).ConfigureAwait(false);
                        if (refreshed.Status != "OK") return new QuotaReply { Status = refreshed.Status };
                        token = refreshed.AccessToken;
                    }
                    return new QuotaReply { Status = "HTTP 401" };
                }
            } catch (OperationCanceledException) {
                return new QuotaReply { Status = cancellation.IsCancellationRequested ? "Canceled" : "Timeout" };
            } catch (HttpRequestException) {
                return new QuotaReply { Status = "NetworkError" };
            } catch {
                return new QuotaReply { Status = "ClientUnavailable" };
            }
        }

        public static async Task<ModelsReply> FetchModels(string accessToken, string refreshToken, bool isUnified,
            string binaryPath, CancellationToken cancellation, HttpMessageHandler handler) {
            string phase = "LoadCodeAssist";
            try {
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                using (var client = new HttpClient(handler ?? new HttpClientHandler {
                    AllowAutoRedirect = false, UseCookies = false
                })) {
                    client.Timeout = TimeSpan.FromSeconds(15);
                    client.MaxResponseContentBufferSize = 4 * 1024 * 1024;
                    string token = accessToken;
                    string userAgent = InstalledUserAgent(binaryPath);
                    bool didRefresh = false;
                    string project = null;
                    for (int attempt = 0; attempt < 2; attempt++) {
                        using (var planRequest = Request(PlanUrl, token, "{\"metadata\":{\"ideType\":\"ANTIGRAVITY\"}}", userAgent, isUnified))
                        using (var planResponse = await client.SendAsync(planRequest, cancellation).ConfigureAwait(false)) {
                            int planCode = (int)planResponse.StatusCode;
                            if (planCode == 401 && !didRefresh) {
                                var refreshed = await RefreshAccessTokenAsync(client, refreshToken, isUnified, binaryPath, cancellation).ConfigureAwait(false);
                                if (refreshed.Status != "OK") return new ModelsReply { Status = refreshed.Status, Detail = FormatPhaseDetail(phase, refreshed.Status) };
                                token = refreshed.AccessToken;
                                didRefresh = true;
                                continue;
                            }
                            if (planResponse.IsSuccessStatusCode) {
                                project = ExtractProjectId(await planResponse.Content.ReadAsStringAsync().ConfigureAwait(false));
                            }
                            break;
                        }
                    }
                    phase = "FetchModels";
                    string modelBody = !string.IsNullOrEmpty(project)
                        ? new JavaScriptSerializer().Serialize(new { project = project })
                        : "{}";
                    for (int attempt = 0; attempt < 2; attempt++) {
                        using (var modelRequest = Request(ModelsUrl, token, modelBody, userAgent, isUnified))
                        using (var modelResponse = await client.SendAsync(modelRequest, cancellation).ConfigureAwait(false)) {
                            int code = (int)modelResponse.StatusCode;
                            if (code == 200) {
                                return new ModelsReply {
                                    Status = "OK",
                                    ModelsJson = await modelResponse.Content.ReadAsStringAsync().ConfigureAwait(false)
                                };
                            }
                            if (code == 401 && !didRefresh) {
                                var refreshed = await RefreshAccessTokenAsync(client, refreshToken, isUnified, binaryPath, cancellation).ConfigureAwait(false);
                                if (refreshed.Status != "OK") return new ModelsReply { Status = refreshed.Status, Detail = FormatPhaseDetail(phase, refreshed.Status) };
                                token = refreshed.AccessToken;
                                didRefresh = true;
                                continue;
                            }
                            string errBody = await modelResponse.Content.ReadAsStringAsync().ConfigureAwait(false);
                            return new ModelsReply { Status = "HTTP " + code, Detail = FormatPhaseDetail(phase, ExtractGoogleErrorSummary(errBody)) };
                        }
                    }
                    return new ModelsReply { Status = "HTTP 401", Detail = FormatPhaseDetail(phase, "HTTP 401") };
                }
            } catch (OperationCanceledException) {
                return new ModelsReply { Status = cancellation.IsCancellationRequested ? "Canceled" : "Timeout", Detail = FormatPhaseDetail(phase, cancellation.IsCancellationRequested ? "Canceled" : "Timeout") };
            } catch (HttpRequestException ex) {
                return new ModelsReply { Status = "NetworkError", Detail = FormatPhaseDetail(phase, "Ex=" + ex.GetType().Name) };
            } catch (Exception ex) {
                return new ModelsReply { Status = "ClientUnavailable", Detail = FormatPhaseDetail(phase, "Ex=" + ex.GetType().Name) };
            }
        }

        public static async Task<WakeupReply> SendHi(string accessToken, string refreshToken, bool isUnified,
            string binaryPath, string requestedModel, CancellationToken cancellation, HttpMessageHandler handler) {
            string phase = "LoadCodeAssist";
            try {
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                using (var client = new HttpClient(handler ?? new HttpClientHandler {
                    AllowAutoRedirect = false, UseCookies = false
                })) {
                    client.Timeout = TimeSpan.FromSeconds(20);
                    client.MaxResponseContentBufferSize = 4 * 1024 * 1024;
                    string token = accessToken;
                    string userAgent = InstalledUserAgent(binaryPath);
                    bool didRefresh = false;
                    string project = null;
                    for (int attempt = 0; attempt < 2; attempt++) {
                        using (var planRequest = Request(PlanUrl, token, "{\"metadata\":{\"ideType\":\"ANTIGRAVITY\"}}", userAgent, isUnified))
                        using (var planResponse = await client.SendAsync(planRequest, cancellation).ConfigureAwait(false)) {
                            int planCode = (int)planResponse.StatusCode;
                            if (planCode == 401 && !didRefresh) {
                                var refreshed = await RefreshAccessTokenAsync(client, refreshToken, isUnified, binaryPath, cancellation).ConfigureAwait(false);
                                if (refreshed.Status != "OK") return new WakeupReply { Status = refreshed.Status, Detail = FormatPhaseDetail(phase, refreshed.Status) };
                                token = refreshed.AccessToken;
                                didRefresh = true;
                                continue;
                            }
                            if (planResponse.IsSuccessStatusCode) {
                                project = ExtractProjectId(await planResponse.Content.ReadAsStringAsync().ConfigureAwait(false));
                            }
                            break;
                        }
                    }

                    string modelsJson = null;
                    string trimmedModel = string.IsNullOrWhiteSpace(requestedModel) ? "" : requestedModel.Trim();
                    string resolvedModel;
                    if (trimmedModel.Length == 0 || string.Equals(trimmedModel, "auto", StringComparison.OrdinalIgnoreCase)) {
                        phase = "FetchModels";
                        string modelBody = !string.IsNullOrEmpty(project)
                            ? new JavaScriptSerializer().Serialize(new { project = project })
                            : "{}";
                        for (int attempt = 0; attempt < 2; attempt++) {
                            using (var modelRequest = Request(ModelsUrl, token, modelBody, userAgent, isUnified))
                            using (var modelResponse = await client.SendAsync(modelRequest, cancellation).ConfigureAwait(false)) {
                                int modelCode = (int)modelResponse.StatusCode;
                                if (modelCode == 200) {
                                    modelsJson = await modelResponse.Content.ReadAsStringAsync().ConfigureAwait(false);
                                    break;
                                }
                                if (modelCode == 401 && !didRefresh) {
                                    var refreshed = await RefreshAccessTokenAsync(client, refreshToken, isUnified, binaryPath, cancellation).ConfigureAwait(false);
                                    if (refreshed.Status != "OK") return new WakeupReply { Status = refreshed.Status, Detail = FormatPhaseDetail(phase, refreshed.Status) };
                                    token = refreshed.AccessToken;
                                    didRefresh = true;
                                    continue;
                                }
                                break;
                            }
                        }
                        resolvedModel = ResolveLowestPriceModel(modelsJson);
                    } else {
                        resolvedModel = trimmedModel;
                    }

                    phase = "GenerateContent";
                    var payload = new Dictionary<string, object>();
                    payload["model"] = resolvedModel;
                    if (!string.IsNullOrEmpty(project)) payload["project"] = project;
                    payload["user_prompt_id"] = "wakeup-" + Guid.NewGuid().ToString("N");
                    payload["request"] = new Dictionary<string, object> {
                        { "contents", new object[] {
                            new Dictionary<string, object> {
                                { "role", "user" },
                                { "parts", new object[] {
                                    new Dictionary<string, object> { { "text", "hi" } }
                                } }
                            }
                        } },
                        { "generationConfig", new Dictionary<string, object> {
                            { "maxOutputTokens", 16 }
                        } }
                    };
                    string requestJson = new JavaScriptSerializer().Serialize(payload);

                    for (int attempt = 0; attempt < 2; attempt++) {
                        using (var genRequest = Request(GenerateContentUrl, token, requestJson, userAgent, isUnified))
                        using (var genResponse = await client.SendAsync(genRequest, cancellation).ConfigureAwait(false)) {
                            int code = (int)genResponse.StatusCode;
                            if (code == 200) {
                                return new WakeupReply {
                                    Status = "OK",
                                    Model = resolvedModel,
                                    ModelsJson = modelsJson,
                                    ReceivedAt = DateTimeOffset.UtcNow
                                };
                            }
                            if (code == 401 && !didRefresh) {
                                var refreshed = await RefreshAccessTokenAsync(client, refreshToken, isUnified, binaryPath, cancellation).ConfigureAwait(false);
                                if (refreshed.Status != "OK") return new WakeupReply { Status = refreshed.Status, Model = resolvedModel, Detail = FormatPhaseDetail(phase, refreshed.Status) };
                                token = refreshed.AccessToken;
                                didRefresh = true;
                                continue;
                            }
                            string errBody = await genResponse.Content.ReadAsStringAsync().ConfigureAwait(false);
                            return new WakeupReply {
                                Status = "HTTP " + code,
                                Model = resolvedModel,
                                ModelsJson = modelsJson,
                                Detail = FormatPhaseDetail(phase, ExtractGoogleErrorSummary(errBody))
                            };
                        }
                    }
                    return new WakeupReply { Status = "HTTP 401", Model = resolvedModel, ModelsJson = modelsJson, Detail = FormatPhaseDetail(phase, "HTTP 401") };
                }
            } catch (OperationCanceledException) {
                return new WakeupReply { Status = cancellation.IsCancellationRequested ? "Canceled" : "Timeout", Detail = FormatPhaseDetail(phase, cancellation.IsCancellationRequested ? "Canceled" : "Timeout") };
            } catch (HttpRequestException ex) {
                return new WakeupReply { Status = "NetworkError", Detail = FormatPhaseDetail(phase, "Ex=" + ex.GetType().Name) };
            } catch (Exception ex) {
                return new WakeupReply { Status = "ClientUnavailable", Detail = FormatPhaseDetail(phase, "Ex=" + ex.GetType().Name) };
            }
        }
    }
}
'@
}

function ConvertFrom-AGQuotaReply($Reply) {
    $result = [pscustomobject]@{ Plan='—'; FiveHour='未知'; Weekly='未知'; FiveHourRemaining=$null; WeeklyRemaining=$null; GeminiResetAt=$null; ThirdPartyResetAt=$null; Status='查詢失敗'; Detail=''; UpdatedAt=$null }
    if ($Reply.Status -ne 'OK') {
        $result.Status = switch ($Reply.Status) {
            { $_ -in @('HTTP 401','Refresh HTTP 400','Refresh HTTP 401') } { '需重新授權'; break }
            'HTTP 403' { '存取受限' }
            'HTTP 429' { '稍後重試' }
            'Timeout' { '查詢逾時' }
            'Canceled' { '已取消' }
            'NetworkError' { '連線失敗' }
            'ClientUnavailable' { '查詢設定不可用' }
            default { '服務無法使用' }
        }
        $result.Detail = $result.Status
        return $result
    }
    try {
        $data = $Reply.Json | ConvertFrom-Json
        $buckets = @{}
        foreach ($bucket in (@($data.buckets) + @(foreach ($group in @($data.groups)) { $group.buckets }))) {
            $bucketId = [string]$bucket.bucketId
            $fraction = 0.0
            if ($bucketId -in @('gemini-5h','gemini-weekly','3p-5h','3p-weekly') -and !$bucket.disabled -and
                $null -ne $bucket.remainingFraction -and
                [double]::TryParse([string]$bucket.remainingFraction, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$fraction) -and
                ![double]::IsNaN($fraction) -and $fraction -ge 0 -and $fraction -le 1) {
                $buckets[$bucketId] = [pscustomobject]@{ Fraction=$fraction; Reset=[string]$bucket.resetTime }
            }
        }
        $modelQuotas = @{ G=@(); C=@() }
        if ($Reply.ModelsJson) {
            try {
                $models = $Reply.ModelsJson | ConvertFrom-Json
                $modelIds = @($models.tieredModelIds.flashLite) + @($models.tieredModelIds.flash) + @($models.tieredModelIds.pro)
                $modelIds = @($modelIds | Where-Object { $_ } | Select-Object -Unique)
                foreach ($property in $models.models.PSObject.Properties) {
                    if ($property.Value.disabled -or $property.Name -match '[-_]disabled$') { continue }
                    if ($property.Name -match '(^|-)argon($|-)' -or $property.Value.displayName -match '\bArgon\b') { continue }
                    $code = if ($property.Name -match '^gemini-' -and $property.Name -notmatch 'image' -and
                                (($modelIds.Count -and $property.Name -in $modelIds) -or (!$modelIds.Count -and $property.Value.displayName))) { 'G' }
                            elseif ($property.Name -match '^(claude-|gpt-)') { 'C' }
                            else { continue }
                    $info = $property.Value.quotaInfo
                    $fraction = 0.0
                    if ($null -eq $info.remainingFraction -or
                        ![double]::TryParse([string]$info.remainingFraction, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$fraction) -or
                        [double]::IsNaN($fraction) -or $fraction -lt 0 -or $fraction -gt 1) { continue }
                    $modelQuotas[$code] += [pscustomobject]@{
                        Name=$(if ($property.Value.displayName) { $property.Value.displayName } else { $property.Name })
                        Fraction=$fraction; Reset=[string]$info.resetTime
                    }
                }
            } catch { $modelQuotas = @{ G=@(); C=@() } }
        }
        if (!$buckets.Count -and !($modelQuotas.G.Count + $modelQuotas.C.Count)) { throw 'schema' }
        $lines = @('查詢時間：' + $Reply.ReceivedAt.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss'))
        $primaryTexts = @(); $weeklyTexts = @(); $primaryRemaining = @(); $weeklyRemaining = @()
        foreach ($spec in @(@('G','Gemini','gemini'),@('C','Claude/GPT','3p'))) {
            $code = $spec[0]; $label = $spec[1]; $prefix = $spec[2]
            $primaryQuota = $buckets[$prefix + '-5h']
            $weeklyQuota = $buckets[$prefix + '-weekly']
            $fromModel = !$primaryQuota -and $modelQuotas[$code].Count -gt 0
            if ($fromModel) {
                $primaryQuota = $modelQuotas[$code] | Sort-Object Fraction, @{ Expression='Reset'; Descending=$true } | Select-Object -First 1
                $lines += "${code}*：${label} 模型額度，回應未標示週期；採最低剩餘比例，重置時間對應該模型。"
            }
            $formatted = @()
            foreach ($isWeekly in @($false,$true)) {
                $quota = if ($isWeekly) { $weeklyQuota } else { $primaryQuota }
                $window = $null
                if ($null -ne $quota) {
                    $window = [pscustomobject]@{
                        used_percent=(100 - $quota.Fraction * 100)
                        limit_window_seconds=$(if ($isWeekly) { 604800 } elseif ($fromModel) { $null } else { 18000 })
                        reset_at=$null
                    }
                    $reset = [DateTimeOffset]::MinValue
                    if ([DateTimeOffset]::TryParse($quota.Reset, [ref]$reset)) { $window.reset_at = $reset.ToUnixTimeSeconds() }
                }
                $display = Format-QuotaWindow $window $Reply.ReceivedAt -IsPrimary:(!$isWeekly)
                $formatted += $display
                $period = if ($isWeekly) { '每週' } elseif ($fromModel) { '模型額度' } else { '五小時' }
                $lines += "${label} ${period}：$($display.Detail)"
            }
            if ($weeklyQuota -and $weeklyQuota.Fraction -le 0) {
                $formatted[0].Remaining = 0
                $formatted[0].Text = '0% (週額度耗盡)'
            }
            $trackReset = if ($weeklyQuota -and $weeklyQuota.Fraction -le 0) { $null } else { $formatted[0].ResetAt }
            if ($code -eq 'G') { $result.GeminiResetAt = $trackReset }
            elseif ($code -eq 'C') { $result.ThirdPartyResetAt = $trackReset }
            $primaryTexts += $code + $(if ($fromModel) { '* ' } else { ' ' }) + $formatted[0].Text
            $weeklyTexts += $code + ' ' + $formatted[1].Text
            if ($null -ne $formatted[0].Remaining) { $primaryRemaining += $formatted[0].Remaining }
            if ($null -ne $formatted[1].Remaining) { $weeklyRemaining += $formatted[1].Remaining }
            foreach ($model in @($modelQuotas[$code] | Sort-Object Name)) {
                $reset = [DateTimeOffset]::MinValue
                $resetText = if ([DateTimeOffset]::TryParse($model.Reset, [ref]$reset)) { $reset.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss zzz') } else { '未提供' }
                $lines += $model.Name + '：' + [Math]::Round($model.Fraction * 100, 1).ToString() + '% / 重置 ' + $resetText
            }
        }
        if ($Reply.ModelsStatus -and $Reply.ModelsStatus -ne 'HTTP 200') { $lines += '模型額度查詢：' + $Reply.ModelsStatus }
        $result.FiveHour = $primaryTexts -join ' / '
        $result.Weekly = $weeklyTexts -join ' / '
        if ($primaryRemaining.Count) { $result.FiveHourRemaining = ($primaryRemaining | Measure-Object -Minimum).Minimum }
        if ($weeklyRemaining.Count) { $result.WeeklyRemaining = ($weeklyRemaining | Measure-Object -Minimum).Minimum }
        if ($Reply.PlanJson) {
            try {
                $plan = $Reply.PlanJson | ConvertFrom-Json
                $tier = if ($plan.paidTier.id) { [string]$plan.paidTier.id } else { [string]$plan.currentTier.id }
                $result.Plan = switch -Regex ($tier) {
                    'ultra' { 'Ultra'; break }
                    'pro' { 'Pro'; break }
                    'plus' { 'Plus'; break }
                    'free' { 'Free'; break }
                    default { '—' }
                }
            } catch { }
        }
        $complete = @('gemini-5h','gemini-weekly','3p-5h','3p-weekly' | Where-Object { !$buckets.ContainsKey($_) }).Count -eq 0
        $result.Status = if ($complete) { '已更新' } else { '已更新／部分額度' }
        $result.Detail = $lines -join "`r`n"
        $result.UpdatedAt = $Reply.ReceivedAt
    } catch { $result.Status='格式不支援'; $result.Detail='服務回傳格式無法辨識。' }
    return $result
}

$script:AGQuotaJobs = @()
$script:AGQuotaGeneration = 0

function Stop-AGQuotaQueries([switch]$KeepOutgoing) {
    $script:AGQuotaGeneration++
    $keep = @()
    foreach ($job in $script:AGQuotaJobs) {
        if ($KeepOutgoing -and ($job.Outgoing -or $job.AutoWakeup)) {
            $job.Generation = $script:AGQuotaGeneration
            $keep += $job
        } else {
            $job.Cancellation.Cancel()
            $job.Cancellation.Dispose()
        }
    }
    $script:AGQuotaJobs = $keep
}

function Start-AGQuotaQuery([byte[]]$Bytes, [string]$Key) {
    $auth = $script:Utf8.GetString($Bytes) | ConvertFrom-Json
    $isUnified = [bool]($auth.PSObject.Properties['unified'] -and $auth.unified -is [bool] -and $auth.unified)
    $script:AGQuotaJobs += [pscustomobject]@{
        Kind='Antigravity'; Key=$Key; Generation=$script:AGQuotaGeneration; Order=(++$script:QuotaOrder)
        Request=@{ AccessToken=$auth.token.access_token; RefreshToken=$auth.token.refresh_token; IsUnified=$isUnified }
        Cancellation=(New-Object Threading.CancellationTokenSource); Task=$null
    }
}

function Start-AGQuotaRequest($Job) {
    $binary = Join-Path $env:LOCALAPPDATA 'Programs\Antigravity\resources\bin\language_server.exe'
    $Job.Task = [AntigravitySwitcher.QuotaClient]::Fetch([string]$Job.Request.AccessToken, [string]$Job.Request.RefreshToken, [bool]$Job.Request.IsUnified, $binary, $Job.Cancellation.Token, $null)
}

function Update-AGQuotaResults {
    if ($form.IsDisposed -or $form.Disposing) { Stop-AGQuotaQueries; return }
    $hasUpdates = $false
    foreach ($job in @($script:AGQuotaJobs)) {
        if (!$job.Task.IsCompleted) { continue }
        try {
            if ($job.Generation -ne $script:AGQuotaGeneration -or !$agList.Items.ContainsKey($job.Key)) { continue }
            $quota = ConvertFrom-AGQuotaReply ($job.Task.GetAwaiter().GetResult())
            $item = $agList.Items[$job.Key]
            $item.SubItems[1].Text = $quota.Plan
            $item.SubItems[2].Text = $quota.FiveHour
            $item.SubItems[3].Text = $quota.Weekly
            $item.UseItemStyleForSubItems = $false
            $item.SubItems[2].ForeColor = Get-QuotaColor $quota.FiveHourRemaining
            $item.SubItems[3].ForeColor = Get-QuotaColor $quota.WeeklyRemaining
            $item.SubItems[5].Text = Format-QuotaStatus $quota
            $item.ToolTipText = $quota.Detail
            Save-QuotaSnapshot $script:AGStorePath $item $quota
            if (Get-Command 'Set-AccountFiveHourResetAt' -ErrorAction SilentlyContinue) {
                Set-AccountFiveHourResetAt $job.Key -Antigravity -GeminiResetAt $quota.GeminiResetAt -ThirdPartyResetAt $quota.ThirdPartyResetAt
            }
            if (Get-Command 'Update-AccountAutoWakeupAfterQuota' -ErrorAction SilentlyContinue) {
                Update-AccountAutoWakeupAfterQuota $job.Key $quota -Antigravity
            }
            $hasUpdates = $true
        } catch {
            if ($agList.Items.ContainsKey($job.Key)) { $agList.Items[$job.Key].SubItems[5].Text = '查詢失敗' }
            if (Get-Command 'Update-AccountAutoWakeupAfterQuota' -ErrorAction SilentlyContinue) {
                Update-AccountAutoWakeupAfterQuota $job.Key ([pscustomobject]@{ Status='查詢失敗' }) -Antigravity
            }
            $hasUpdates = $true
        } finally {
            $job.Cancellation.Dispose()
            $script:AGQuotaJobs = @($script:AGQuotaJobs | Where-Object { $_ -ne $job })
        }
    }
    if ($hasUpdates) {
        if (Get-Command 'Sync-WebDashboardAccounts' -ErrorAction SilentlyContinue) { Sync-WebDashboardAccounts }
        if (Get-Command 'Update-GuildView' -ErrorAction SilentlyContinue) { Update-GuildView }
    }
}

function Invoke-AGQuotaSelfTest {
    function Check-Quota([bool]$Condition, [string]$Message) { if (!$Condition) { throw ('Antigravity 額度測試失敗：' + $Message) } }
    $groups = @{ groups=@(
        @{ buckets=@(
            @{ bucketId='gemini-5h'; remainingFraction=0.8642442; resetTime='2026-09-24T15:00:00Z' },
            @{ bucketId='gemini-weekly'; remainingFraction=0.4825072; resetTime='2026-09-30T15:00:00Z' }
        ) },
        @{ buckets=@(
            @{ bucketId='3p-5h'; remainingFraction=1.0; resetTime='2026-09-24T15:00:00Z' },
            @{ bucketId='3p-weekly'; remainingFraction=0.0134956; resetTime='2026-09-30T15:00:00Z' }
        ) }
    ) } | ConvertTo-Json -Depth 6 -Compress
    $reply = [pscustomobject]@{ Status='OK'; Json=$groups; PlanJson='{"paidTier":{"id":"g1-pro-tier"}}'; ReceivedAt=[DateTimeOffset]::UtcNow }
    $quota = ConvertFrom-AGQuotaReply $reply
    Check-Quota ($quota.Plan -eq 'Pro' -and $quota.FiveHour -match '^G 86.4% \(' -and $quota.FiveHour -match ' / C 100% \(' -and $quota.FiveHour -notmatch ' / A' -and $quota.Weekly -match '^G 48.3% \(' -and $quota.Weekly -match ' / C 1.3% \(' -and $quota.Status -eq '已更新') '雙模型組顯示及雙視窗重置資訊'
    Check-Quota ($quota.Detail -match 'Gemini 五小時' -and $quota.Detail -match 'Claude/GPT 每週') '重置資訊提示'
    Check-Quota ((ConvertFrom-AGQuotaReply ([pscustomobject]@{ Status='Refresh HTTP 400' })).Status -eq '需重新授權') '過期憑證狀態'
    Check-Quota ((ConvertFrom-AGQuotaReply ([pscustomobject]@{ Status='OK'; Json='{}'; ReceivedAt=[DateTimeOffset]::UtcNow })).Status -eq '格式不支援') '拒絕缺少額度的回應'
    'PASS: Antigravity 雙模型組五小時與每週額度、方案、重置資訊及錯誤狀態。'
}
