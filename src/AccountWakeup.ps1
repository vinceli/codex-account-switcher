# AccountWakeup.ps1 - 發送 hi 啟動 5 小時額度倒數與模型設定模組（Codex / Antigravity）

$script:DefaultCodexWakeupModel = 'gpt-6-luna'
$script:DefaultAntigravityWakeupModel = 'gemini-helium-low'
$script:AutoAntigravityModelLabel = '自動（最低價 flashLite）'
$script:FallbackCodexModels = @('gpt-6-luna', 'gpt-5.6-luna', 'gpt-6.2-sol', 'gpt-6.3-astra')
$script:FallbackAntigravityModels = @('gemini-helium-low', 'gemini-4-carbon-low', 'gemini-3-flash', 'claude-sonnet-5-5-low')
$script:WakeupJobs = @()
$script:ListViewSendHoverState = @{}
$script:AccountFiveHourResetAt = @{}
$script:AutoWakeupSchedules = @{}
$script:AutoWakeupDelayMinutes = 1
$script:AutoWakeupQuotaRetryDelaySeconds = 15
$script:AutoWakeupQuotaFailureRetrySeconds = 30
$script:AutoWakeupTransientRetryDelaySeconds = 120
$script:AutoWakeupMaxRetries = 1

function Get-WakeupUtcNow {
    return [DateTimeOffset]::UtcNow
}

function Get-AccountScheduleKey([string]$Key, [switch]$Antigravity) {
    $product = if ($Antigravity) { 'Antigravity' } else { 'Codex' }
    return "${product}:${Key}"
}

function Parse-FiveHourResetFromDetail([string]$Detail, [switch]$Antigravity) {
    if ($Antigravity) {
        $gReset = $null
        $tpReset = $null
        if (![string]::IsNullOrWhiteSpace($Detail)) {
            $gMatch = [regex]::Match($Detail, 'Gemini\s+(?:五小時|模型額度)：[^\r\n]*?/\s*重置\s+([^\r\n]+)')
            if ($gMatch.Success) {
                $raw = $gMatch.Groups[1].Value.Trim()
                if ($raw -notmatch '重置時間未知|週額度已用盡') {
                    $parsed = [DateTimeOffset]::MinValue
                    if ([DateTimeOffset]::TryParse($raw, [ref]$parsed)) { $gReset = $parsed }
                }
            }
            $tpMatch = [regex]::Match($Detail, 'Claude/GPT\s+(?:五小時|模型額度)：[^\r\n]*?/\s*重置\s+([^\r\n]+)')
            if ($tpMatch.Success) {
                $raw = $tpMatch.Groups[1].Value.Trim()
                if ($raw -notmatch '重置時間未知|週額度已用盡') {
                    $parsed = [DateTimeOffset]::MinValue
                    if ([DateTimeOffset]::TryParse($raw, [ref]$parsed)) { $tpReset = $parsed }
                }
            }
        }
        return [pscustomobject]@{ GeminiResetAt = $gReset; ThirdPartyResetAt = $tpReset }
    }
    $pReset = $null
    if (![string]::IsNullOrWhiteSpace($Detail)) {
        $pMatch = [regex]::Match($Detail, '主要：[^\r\n]*?/\s*重置\s+([^\r\n]+)')
        if ($pMatch.Success) {
            $raw = $pMatch.Groups[1].Value.Trim()
            if ($raw -notmatch '重置時間未知|週額度已用盡') {
                $parsed = [DateTimeOffset]::MinValue
                if ([DateTimeOffset]::TryParse($raw, [ref]$parsed)) { $pReset = $parsed }
            }
        }
    }
    return [pscustomobject]@{ PrimaryResetAt = $pReset }
}

function Set-AccountFiveHourResetAt([string]$Key, [switch]$Antigravity, $PrimaryResetAt = $null, $GeminiResetAt = $null, $ThirdPartyResetAt = $null) {
    if ([string]::IsNullOrWhiteSpace($Key)) { return }
    $sk = Get-AccountScheduleKey $Key -Antigravity:$Antigravity
    if ($Antigravity) {
        $script:AccountFiveHourResetAt[$sk] = [pscustomobject]@{
            GeminiResetAt = $GeminiResetAt
            ThirdPartyResetAt = $ThirdPartyResetAt
        }
    } else {
        $script:AccountFiveHourResetAt[$sk] = [pscustomobject]@{
            PrimaryResetAt = $PrimaryResetAt
        }
    }
}

function Get-AccountFiveHourResetAt([string]$Key, [switch]$Antigravity) {
    if ([string]::IsNullOrWhiteSpace($Key)) { return $null }
    $sk = Get-AccountScheduleKey $Key -Antigravity:$Antigravity
    $entry = if ($script:AccountFiveHourResetAt.ContainsKey($sk)) { $script:AccountFiveHourResetAt[$sk] } else { $null }
    if ($null -eq $entry) {
        $targetList = if ($Antigravity) { $agList } else { $list }
        $item = if ($targetList -and $targetList.Items.ContainsKey($Key)) { $targetList.Items[$Key] } else { $null }
        if ($item -and ![string]::IsNullOrWhiteSpace([string]$item.ToolTipText)) {
            $entry = Parse-FiveHourResetFromDetail ([string]$item.ToolTipText) -Antigravity:$Antigravity
            $script:AccountFiveHourResetAt[$sk] = $entry
        }
    }
    if ($null -eq $entry) { return $null }
    if ($Antigravity) {
        $agModel = (Get-WakeupModelSettings).AntigravityModel
        if ($agModel -match '^(claude-|gpt-)') {
            if ($null -ne $entry.ThirdPartyResetAt) { return $entry.ThirdPartyResetAt }
            return $entry.GeminiResetAt
        }
        if ($null -ne $entry.GeminiResetAt) { return $entry.GeminiResetAt }
        return $entry.ThirdPartyResetAt
    }
    return $entry.PrimaryResetAt
}

function Get-AccountAutoWakeupSchedule([string]$Key, [switch]$Antigravity) {
    if ([string]::IsNullOrWhiteSpace($Key)) { return $null }
    $sk = Get-AccountScheduleKey $Key -Antigravity:$Antigravity
    if ($script:AutoWakeupSchedules.ContainsKey($sk)) { return $script:AutoWakeupSchedules[$sk] }
    return $null
}

function Test-AccountAutoWakeupEnabled([string]$Key, [switch]$Antigravity) {
    return ($null -ne (Get-AccountAutoWakeupSchedule $Key -Antigravity:$Antigravity))
}

function Format-AutoWakeupNextTime([DateTimeOffset]$NextSendAt) {
    $local = $NextSendAt.ToLocalTime()
    $nowLocal = (Get-WakeupUtcNow).ToLocalTime()
    if ($local.Date -eq $nowLocal.Date) {
        return $local.ToString('HH:mm')
    }
    return $local.ToString('MM/dd HH:mm')
}

function Format-AutoWakeupStatusText($Schedule) {
    if (!$Schedule) { return '' }
    switch ($Schedule.State) {
        'SendingHi' { '自動發送 hi 中…' }
        'WaitingQuota' { '自動查詢額度中…' }
        default { "自動 $(Format-AutoWakeupNextTime $Schedule.NextSendAt)" }
    }
}

function Format-AutoWakeupTooltipLine($Schedule) {
    if (!$Schedule) { return '' }
    return "自動發送 hi：已啟動，下次預計 $($Schedule.NextSendAt.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss'))（5h 重置後 1 分鐘；重啟或關閉即停止）"
}

function Sync-AccountAutoWakeupItemDisplay($Item, [switch]$Antigravity) {
    if (!$Item) { return }
    $baseLines = @()
    if (![string]::IsNullOrEmpty([string]$Item.ToolTipText)) {
        $baseLines = @(([string]$Item.ToolTipText -split "\r?\n") | Where-Object { $_ -notmatch '^自動發送 hi：' })
    }
    $schedule = Get-AccountAutoWakeupSchedule ([string]$Item.Name) -Antigravity:$Antigravity
    if ($schedule) {
        $Item.SubItems[5].Text = Format-AutoWakeupStatusText $schedule
        $baseLines += (Format-AutoWakeupTooltipLine $schedule)
        $Item.ToolTipText = $baseLines -join "`r`n"
    } else {
        $Item.ToolTipText = $baseLines -join "`r`n"
        if ($Item.SubItems[5].Text -match '^自動') {
            $Item.SubItems[5].Text = '已關閉自動排程'
        }
    }
    if ($Item.ListView -and !$Item.ListView.IsDisposed) {
        try { $Item.ListView.Invalidate($Item.Bounds) } catch { }
    }
}

function Enable-AccountAutoWakeup($Item, [switch]$Antigravity) {
    if (!$Item -or [string]::IsNullOrWhiteSpace([string]$Item.Name) -or [string]::IsNullOrWhiteSpace([string]$Item.Tag)) { return $false }
    if (!$Antigravity -and $IsolatedAntigravityTestPath) { return $false }
    $key = [string]$Item.Name
    if (!$Antigravity -and $apiList -and $apiList.Items.ContainsKey($key)) {
        Set-Status 'API key 帳號沒有 5 小時訂閱視窗，不提供自動發送排程。'
        return $false
    }
    $resetAt = Get-AccountFiveHourResetAt $key -Antigravity:$Antigravity
    if ($null -eq $resetAt) {
        Set-Status "「$($Item.Text)」尚未查詢額度或無 5 小時重置時間，請先雙擊帳號或按重新整理查詢額度後再啟用自動發送。"
        return $false
    }
    $now = Get-WakeupUtcNow
    $nextSendAt = $resetAt.AddMinutes($script:AutoWakeupDelayMinutes)
    if ($nextSendAt -le $now) {
        Set-Status "「$($Item.Text)」目前的 5 小時重置時間已過期，請先雙擊帳號或按重新整理取得最新重置時間後再啟用自動發送。"
        return $false
    }
    $product = if ($Antigravity) { 'Antigravity' } else { 'Codex' }
    $sk = Get-AccountScheduleKey $key -Antigravity:$Antigravity
    $script:AutoWakeupSchedules[$sk] = [pscustomobject]@{
        Product = $product
        Key = $key
        Email = [string]$Item.Text
        State = 'WaitingReset'
        ResetAt = $resetAt
        NextSendAt = $nextSendAt
        LastSentAt = $null
        LastSentResetAt = $null
        RetryCount = 0
        QuotaRetryCount = 0
        RetryAt = $null
    }
    Sync-AccountAutoWakeupItemDisplay $Item -Antigravity:$Antigravity
    $timeDisplay = Format-AutoWakeupNextTime $nextSendAt
    Set-Status "已啟動「$($Item.Text)」自動發送 hi 排程，預計 $timeDisplay 發送（5h 重置後 1 分鐘；重啟即關閉）。"
    Write-SwitcherLog 'INFO' '已啟動自動發送 hi 排程' "Product=$product, Key=$key, NextSendAt=$($nextSendAt.ToString('o'))"
    if ($script:CurrentViewMode -eq 'Guild' -and (Get-Command 'Update-GuildView' -ErrorAction SilentlyContinue)) {
        Update-GuildView
    }
    return $true
}

function Disable-AccountAutoWakeup([string]$Key, [switch]$Antigravity, [string]$Reason = '', [switch]$Silent) {
    if ([string]::IsNullOrWhiteSpace($Key)) { return }
    $product = if ($Antigravity) { 'Antigravity' } else { 'Codex' }
    $sk = Get-AccountScheduleKey $Key -Antigravity:$Antigravity
    $existing = if ($script:AutoWakeupSchedules.ContainsKey($sk)) { $script:AutoWakeupSchedules[$sk] } else { $null }
    $email = if ($existing) { $existing.Email } else { $Key }
    if ($script:AutoWakeupSchedules.ContainsKey($sk)) {
        $script:AutoWakeupSchedules.Remove($sk)
    }
    foreach ($job in @($script:WakeupJobs)) {
        $isAutoJob = [bool]($job.PSObject.Properties['IsAuto'] -and $job.IsAuto)
        if ($isAutoJob -and $job.Product -eq $product -and $job.Key -eq $Key) {
            try { $job.Cancellation.Cancel() } catch { }
        }
    }
    $targetList = if ($Antigravity) { $agList } else { $list }
    $item = if ($targetList -and $targetList.Items.ContainsKey($Key)) { $targetList.Items[$Key] } else { $null }
    if ($item) {
        Sync-AccountAutoWakeupItemDisplay $item -Antigravity:$Antigravity
    }
    if (!$Silent) {
        $msg = if ($Reason) { $Reason } else { "已關閉「$email」的自動發送 hi 排程。" }
        Set-Status $msg
        Write-SwitcherLog 'INFO' '已關閉自動發送 hi 排程' "Product=$product, Key=$Key"
    }
    if ($script:CurrentViewMode -eq 'Guild' -and (Get-Command 'Update-GuildView' -ErrorAction SilentlyContinue)) {
        Update-GuildView
    }
}

function Toggle-AccountAutoWakeup($Item, [switch]$Antigravity) {
    if (!$Item -or [string]::IsNullOrWhiteSpace([string]$Item.Name)) { return $false }
    $key = [string]$Item.Name
    if (Test-AccountAutoWakeupEnabled $key -Antigravity:$Antigravity) {
        Disable-AccountAutoWakeup $key -Antigravity:$Antigravity
        return $false
    }
    return (Enable-AccountAutoWakeup $Item -Antigravity:$Antigravity)
}

function Clear-AccountAutoWakeupState([string]$Key, [switch]$Antigravity) {
    if ([string]::IsNullOrWhiteSpace($Key)) { return }
    $sk = Get-AccountScheduleKey $Key -Antigravity:$Antigravity
    if ($script:AccountFiveHourResetAt.ContainsKey($sk)) {
        $script:AccountFiveHourResetAt.Remove($sk)
    }
    if ($script:AutoWakeupSchedules.ContainsKey($sk)) {
        Disable-AccountAutoWakeup $Key -Antigravity:$Antigravity -Silent
    }
}

function Sync-AutoWakeupSchedulesAfterModelChange {
    $now = Get-WakeupUtcNow
    $changed = $false
    foreach ($schedule in @($script:AutoWakeupSchedules.Values)) {
        if ($schedule.Product -ne 'Antigravity' -or $schedule.State -ne 'WaitingReset') { continue }
        $newReset = Get-AccountFiveHourResetAt $schedule.Key -Antigravity
        if ($null -ne $newReset) {
            $newNext = $newReset.AddMinutes($script:AutoWakeupDelayMinutes)
            if ($newNext -gt $now) {
                $schedule.ResetAt = $newReset
                $schedule.NextSendAt = $newNext
                $item = if ($agList -and $agList.Items.ContainsKey($schedule.Key)) { $agList.Items[$schedule.Key] } else { $null }
                if ($item) { Sync-AccountAutoWakeupItemDisplay $item -Antigravity }
                $changed = $true
            }
        }
    }
    if ($changed -and $script:CurrentViewMode -eq 'Guild' -and (Get-Command 'Update-GuildView' -ErrorAction SilentlyContinue)) {
        Update-GuildView
    }
}

function Stop-AutoWakeupSchedules {
    $script:AutoWakeupSchedules.Clear()
}

function Initialize-AccountWakeupClient {
    if ('CodexSwitcher.WakeupClient' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace CodexSwitcher {
    public sealed class WakeupReply {
        public string Status;
        public string Model;
        public int ExitCode;
        public byte[] UpdatedAuthBytes;
        public string Diagnostic;
        public DateTimeOffset ReceivedAt;
    }

    public static class WakeupClient {
        private static bool IsValidModelName(string model) {
            if (string.IsNullOrWhiteSpace(model) || model.Length > 128) return false;
            for (int i = 0; i < model.Length; i++) {
                char c = model[i];
                if (char.IsWhiteSpace(c) || char.IsControl(c) || c == '"' || c == '\'') return false;
            }
            return true;
        }

        public static string BuildExecArguments(string workDir, string model) {
            if (!IsValidModelName(model)) throw new ArgumentException("Invalid model name.");
            if (string.IsNullOrWhiteSpace(workDir)) throw new ArgumentException("Invalid work directory.");
            string cleanWork = workDir.TrimEnd('\\');
            return "exec --ephemeral --ignore-user-config --ignore-rules --no-read-memories --no-subagents " +
                "--web-search disabled --sandbox read-only --skip-git-repo-check " +
                "-C \"" + cleanWork + "\" -m \"" + model + "\" " +
                "--effort low --reasoning-summary none --verbosity low hi";
        }

        private static bool BytesEqual(byte[] a, byte[] b) {
            if (a == null || b == null || a.Length != b.Length) return false;
            for (int i = 0; i < a.Length; i++) {
                if (a[i] != b[i]) return false;
            }
            return true;
        }

        private static void ZeroAndDeleteDirectory(string authPath, string tempRoot) {
            try {
                if (!string.IsNullOrEmpty(authPath) && File.Exists(authPath)) {
                    var info = new FileInfo(authPath);
                    if (info.Length > 0 && info.Length <= 4 * 1024 * 1024) {
                        var zeros = new byte[info.Length];
                        File.WriteAllBytes(authPath, zeros);
                    }
                    File.Delete(authPath);
                }
            } catch { }
            try {
                if (!string.IsNullOrEmpty(tempRoot) && Directory.Exists(tempRoot)) {
                    Directory.Delete(tempRoot, true);
                }
            } catch { }
        }

        private static string ClassifyFailure(string stderr) {
            if (string.IsNullOrEmpty(stderr)) return "ExecFailed";
            string lower = stderr.ToLowerInvariant();
            if (lower.Contains("401") || lower.Contains("unauthorized") || lower.Contains("token_revoked") ||
                lower.Contains("refresh_token_invalidated") || lower.Contains("not_refreshable_auth") ||
                lower.Contains("not logged in")) {
                return "AuthFailed";
            }
            if (lower.Contains("403") || lower.Contains("forbidden")) {
                return "Forbidden";
            }
            if (lower.Contains("model_not_found") || lower.Contains("does not exist") ||
                lower.Contains("unsupported model") || lower.Contains("invalid model")) {
                return "ModelNotFound";
            }
            if (lower.Contains("429") || lower.Contains("rate limit") || lower.Contains("too many requests") ||
                lower.Contains("usage_limit") || lower.Contains("quota")) {
                return "RateLimited";
            }
            if (lower.Contains("400") || lower.Contains("bad request")) {
                return "BadRequest";
            }
            return "ExecFailed";
        }

        private static string SanitizeDiagnostic(string stderr) {
            if (string.IsNullOrWhiteSpace(stderr)) return "";
            string chosen = null;
            string fallback = null;
            string[] lines = stderr.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
            for (int i = 0; i < lines.Length; i++) {
                string line = lines[i].Trim();
                if (line.Length == 0) continue;
                if (line.StartsWith("WARNING:", StringComparison.OrdinalIgnoreCase)) continue;
                if (line.StartsWith("Reading additional input from stdin", StringComparison.OrdinalIgnoreCase)) continue;
                if (fallback == null) fallback = line;
                if (line.IndexOf("Error:", StringComparison.OrdinalIgnoreCase) >= 0 ||
                    line.IndexOf(" ERROR ", StringComparison.OrdinalIgnoreCase) >= 0 ||
                    line.StartsWith("ERROR", StringComparison.OrdinalIgnoreCase)) {
                    chosen = line;
                }
            }
            string clean = chosen ?? fallback ?? "";
            clean = Regex.Replace(clean, @"(?i)Bearer\s+\S+", "Bearer [redacted]");
            clean = Regex.Replace(clean, @"eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(?:\.[A-Za-z0-9_-]*)?", "[jwt]");
            clean = Regex.Replace(clean, @"\bsk-[A-Za-z0-9_-]{8,}", "[key]");
            clean = Regex.Replace(clean, @"\brt-[A-Za-z0-9_-]{6,}", "[rt]");
            clean = Regex.Replace(clean, @"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}", "[email]");
            clean = Regex.Replace(clean, @"(?i)\bcf-ray:\s*\S+", "");
            clean = Regex.Replace(clean, @"(?i)\breq_[A-Za-z0-9_-]+", "");
            clean = Regex.Replace(clean, @"\s+", " ").Trim();
            if (clean.Length > 160) clean = clean.Substring(0, 160);
            return clean;
        }

        public static Task<WakeupReply> SendHi(string cliPath, byte[] authBytes, string model,
            bool captureUpdatedAuth, CancellationToken cancellation) {
            string defaultBase = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "CodexAntigravitySwitcher",
                "wakeup-tmp"
            );
            return SendHi(cliPath, authBytes, model, captureUpdatedAuth, defaultBase, cancellation);
        }

        public static Task<WakeupReply> SendHi(string cliPath, byte[] authBytes, string model,
            bool captureUpdatedAuth, string workspaceParentDir, CancellationToken cancellation) {
            return Task.Run(async () => {
                string tempRoot = null;
                string authPath = null;
                Process process = null;
                try {
                    if (string.IsNullOrWhiteSpace(cliPath) || !File.Exists(cliPath)) {
                        return new WakeupReply { Status = "CliUnavailable", Model = model, ExitCode = -1 };
                    }
                    if (authBytes == null || authBytes.Length == 0) {
                        return new WakeupReply { Status = "AuthFailed", Model = model, ExitCode = -1 };
                    }
                    if (!IsValidModelName(model)) {
                        return new WakeupReply { Status = "ModelNotFound", Model = model, ExitCode = -1 };
                    }

                    string baseDir = string.IsNullOrWhiteSpace(workspaceParentDir)
                        ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "CodexAntigravitySwitcher", "wakeup-tmp")
                        : workspaceParentDir;
                    Directory.CreateDirectory(baseDir);
                    tempRoot = Path.Combine(baseDir, "CodexWakeup-" + Guid.NewGuid().ToString("N"));
                    string homeDir = Path.Combine(tempRoot, "home");
                    string workDir = Path.Combine(tempRoot, "work");
                    Directory.CreateDirectory(homeDir);
                    Directory.CreateDirectory(workDir);
                    authPath = Path.Combine(homeDir, "auth.json");
                    File.WriteAllBytes(authPath, authBytes);

                    var psi = new ProcessStartInfo {
                        FileName = cliPath,
                        Arguments = BuildExecArguments(workDir, model),
                        WorkingDirectory = workDir,
                        UseShellExecute = false,
                        CreateNoWindow = true,
                        RedirectStandardInput = true,
                        RedirectStandardOutput = true,
                        RedirectStandardError = true
                    };
                    psi.EnvironmentVariables["CODEX_HOME"] = homeDir;

                    process = Process.Start(psi);
                    if (process == null) {
                        return new WakeupReply { Status = "ExecFailed", Model = model, ExitCode = -1, Diagnostic = "ProcessStartReturnedNull" };
                    }
                    try { process.StandardInput.Close(); } catch { }

                    Task<string> stdoutTask = process.StandardOutput.ReadToEndAsync();
                    Task<string> stderrTask = process.StandardError.ReadToEndAsync();

                    using (var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellation)) {
                        timeoutCts.CancelAfter(TimeSpan.FromSeconds(30));
                        while (!process.HasExited) {
                            if (timeoutCts.Token.IsCancellationRequested) {
                                try { process.Kill(); } catch { }
                                return new WakeupReply {
                                    Status = cancellation.IsCancellationRequested ? "Canceled" : "Timeout",
                                    Model = model,
                                    ExitCode = -1
                                };
                            }
                            try {
                                await Task.Delay(100, timeoutCts.Token).ConfigureAwait(false);
                            } catch (OperationCanceledException) {
                                try { if (!process.HasExited) process.Kill(); } catch { }
                                return new WakeupReply {
                                    Status = cancellation.IsCancellationRequested ? "Canceled" : "Timeout",
                                    Model = model,
                                    ExitCode = -1
                                };
                            }
                        }
                    }

                    try { await Task.WhenAll(stdoutTask, stderrTask).ConfigureAwait(false); } catch { }
                    string stderr = stderrTask.Status == TaskStatus.RanToCompletion ? stderrTask.Result : "";
                    int exitCode = process.ExitCode;

                    if (exitCode == 0) {
                        byte[] updatedBytes = null;
                        if (captureUpdatedAuth && File.Exists(authPath)) {
                            try {
                                byte[] after = File.ReadAllBytes(authPath);
                                if (after.Length > 0 && !BytesEqual(authBytes, after)) {
                                    updatedBytes = after;
                                }
                            } catch { }
                        }
                        return new WakeupReply {
                            Status = "OK",
                            Model = model,
                            ExitCode = 0,
                            UpdatedAuthBytes = updatedBytes,
                            ReceivedAt = DateTimeOffset.UtcNow
                        };
                    }

                    return new WakeupReply {
                        Status = ClassifyFailure(stderr),
                        Model = model,
                        ExitCode = exitCode,
                        Diagnostic = SanitizeDiagnostic(stderr)
                    };
                } catch (OperationCanceledException) {
                    return new WakeupReply {
                        Status = cancellation.IsCancellationRequested ? "Canceled" : "Timeout",
                        Model = model,
                        ExitCode = -1
                    };
                } catch (Exception ex) {
                    return new WakeupReply { Status = "ExecFailed", Model = model, ExitCode = -1, Diagnostic = "Ex=" + ex.GetType().Name };
                } finally {
                    if (process != null) {
                        try { if (!process.HasExited) process.Kill(); } catch { }
                        process.Dispose();
                    }
                    ZeroAndDeleteDirectory(authPath, tempRoot);
                    try {
                        if (!string.IsNullOrEmpty(tempRoot)) {
                            string parent = Path.GetDirectoryName(tempRoot);
                            if (!string.IsNullOrEmpty(parent) && Directory.Exists(parent) && Directory.GetFileSystemEntries(parent).Length == 0) {
                                Directory.Delete(parent, false);
                            }
                        }
                    } catch { }
                }
            });
        }
    }
}
'@
}

function Test-ValidWakeupModelName([string]$Model) {
    if ([string]::IsNullOrWhiteSpace($Model) -or $Model.Length -gt 128) { return $false }
    if ($Model -match '[\s"''\x00-\x1F]') { return $false }
    return $true
}

function Get-WakeupModelSettings {
    $pref = if (Get-Command 'Get-UiPreference' -ErrorAction SilentlyContinue) {
        Get-UiPreference
    } else {
        [ordered]@{ ViewMode = 'Classic'; EnableSmartRotate = $true; GuildProduct = 'Codex'; CodexWakeupModel = $script:DefaultCodexWakeupModel; AntigravityWakeupModel = $script:DefaultAntigravityWakeupModel; AntigravityModelCache = @() }
    }
    $codexModel = if ($pref.Contains('CodexWakeupModel') -and (Test-ValidWakeupModelName ([string]$pref['CodexWakeupModel']))) {
        ([string]$pref['CodexWakeupModel']).Trim()
    } else {
        $script:DefaultCodexWakeupModel
    }
    $agModel = if ($pref.Contains('AntigravityWakeupModel') -and ![string]::IsNullOrWhiteSpace([string]$pref['AntigravityWakeupModel'])) {
        $rawAg = ([string]$pref['AntigravityWakeupModel']).Trim()
        if ($rawAg -eq $script:AutoAntigravityModelLabel -or $rawAg -ieq 'auto') { $script:DefaultAntigravityWakeupModel }
        elseif (Test-ValidWakeupModelName $rawAg) { $rawAg }
        else { $script:DefaultAntigravityWakeupModel }
    } else {
        $script:DefaultAntigravityWakeupModel
    }
    $agCache = @()
    if ($pref.Contains('AntigravityModelCache') -and $pref['AntigravityModelCache']) {
        $agCache = @($pref['AntigravityModelCache'] | Where-Object { Test-ValidWakeupModelName ([string]$_) } | ForEach-Object { ([string]$_).Trim() } | Select-Object -Unique)
    }
    [pscustomobject]@{
        CodexModel = $codexModel
        AntigravityModel = $agModel
        AntigravityModelCache = $agCache
    }
}

function Save-WakeupModelSettings([string]$CodexModel, [string]$AntigravityModel, [string[]]$AntigravityModelCache = $null) {
    $codexValue = if ([string]::IsNullOrWhiteSpace($CodexModel)) { $script:DefaultCodexWakeupModel } else { $CodexModel.Trim() }
    if (!(Test-ValidWakeupModelName $codexValue)) {
        throw 'Codex 模型名稱格式無效，不可包含空白或引號。'
    }
    $agRaw = if ($null -eq $AntigravityModel) { '' } else { $AntigravityModel.Trim() }
    $agValue = if (!$agRaw -or $agRaw -eq $script:AutoAntigravityModelLabel -or $agRaw -ieq 'auto') {
        $script:DefaultAntigravityWakeupModel
    } else {
        if (!(Test-ValidWakeupModelName $agRaw)) {
            throw 'Antigravity 模型名稱格式無效，不可包含空白或引號。'
        }
        $agRaw
    }
    $pref = if (Get-Command 'Get-UiPreference' -ErrorAction SilentlyContinue) {
        Get-UiPreference
    } else {
        [ordered]@{ ViewMode = 'Classic'; EnableSmartRotate = $true; GuildProduct = 'Codex' }
    }
    $pref['CodexWakeupModel'] = $codexValue
    $pref['AntigravityWakeupModel'] = $agValue
    if ($null -ne $AntigravityModelCache) {
        $cleanCache = @($AntigravityModelCache | Where-Object { Test-ValidWakeupModelName ([string]$_) } | ForEach-Object { ([string]$_).Trim() } | Select-Object -Unique)
        $pref['AntigravityModelCache'] = $cleanCache
    } elseif (!$pref.Contains('AntigravityModelCache')) {
        $pref['AntigravityModelCache'] = @()
    }
    if (Get-Command 'Set-UiPreference' -ErrorAction SilentlyContinue) {
        Set-UiPreference $pref
    }
    [pscustomobject]@{
        CodexModel = $codexValue
        AntigravityModel = $agValue
        AntigravityModelCache = @($pref['AntigravityModelCache'])
    }
}

function Get-CodexAvailableModels([string]$CodexDir = $script:CodexPath) {
    $ordered = New-Object 'Collections.Generic.List[string]'
    $seen = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $addUnique = {
        param([string]$Slug)
        if ((Test-ValidWakeupModelName $Slug) -and $seen.Add($Slug.Trim())) {
            [void]$ordered.Add($Slug.Trim())
        }
    }

    & $addUnique $script:DefaultCodexWakeupModel

    if ($CodexDir) {
        $cachePath = Join-Path $CodexDir 'models_cache.json'
        if (Test-Path -LiteralPath $cachePath -PathType Leaf) {
            try {
                Add-Type -AssemblyName System.Web.Extensions
                $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
                $serializer.MaxJsonLength = [int]::MaxValue
                $raw = [IO.File]::ReadAllText($cachePath, [Text.Encoding]::UTF8)
                $data = $serializer.DeserializeObject($raw)
                if ($data -and $data.ContainsKey('models') -and $data['models']) {
                    $parsed = @()
                    foreach ($entry in $data['models']) {
                        if ($null -eq $entry -or !$entry.ContainsKey('slug')) { continue }
                        $vis = if ($entry.ContainsKey('visibility')) { [string]$entry['visibility'] } else { '' }
                        if ($vis -ne 'list') { continue }
                        $prio = 999
                        if ($entry.ContainsKey('priority')) {
                            [void][int]::TryParse([string]$entry['priority'], [ref]$prio)
                        }
                        $parsed += [pscustomobject]@{ Slug = [string]$entry['slug']; Priority = $prio }
                    }
                    foreach ($item in ($parsed | Sort-Object Priority, Slug)) {
                        & $addUnique $item.Slug
                    }
                }
            } catch { }
        }
    }

    foreach ($fb in $script:FallbackCodexModels) {
        & $addUnique $fb
    }

    $current = (Get-WakeupModelSettings).CodexModel
    & $addUnique $current

    return $ordered.ToArray()
}

function Get-AntigravityAvailableModelsFromJson([string]$ModelsJson) {
    $ordered = New-Object 'Collections.Generic.List[string]'
    $seen = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $addUnique = {
        param([string]$ModelId)
        if ((Test-ValidWakeupModelName $ModelId) -and $seen.Add($ModelId.Trim())) {
            [void]$ordered.Add($ModelId.Trim())
        }
    }
    if ([string]::IsNullOrWhiteSpace($ModelsJson)) { return @() }
    try {
        Add-Type -AssemblyName System.Web.Extensions
        $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $serializer.MaxJsonLength = 4 * 1024 * 1024
        $root = $serializer.DeserializeObject($ModelsJson)
        if ($null -eq $root) { return @() }
        $modelsDict = if ($root.ContainsKey('models')) { $root['models'] } else { $null }
        $isValid = {
            param([string]$Id)
            if ([string]::IsNullOrWhiteSpace($Id)) { return $false }
            if ($Id -match '[-_]disabled$') { return $false }
            if ($Id -match '(^|-)argon($|-)') { return $false }
            if ($Id -match 'image') { return $false }
            if ($modelsDict -and $modelsDict.ContainsKey($Id)) {
                $info = $modelsDict[$Id]
                if ($info) {
                    if ($info.ContainsKey('disabled') -and $info['disabled'] -eq $true) { return $false }
                    if ($info.ContainsKey('displayName') -and ([string]$info['displayName']) -match '\bArgon\b') { return $false }
                }
            }
            return $true
        }
        if ($root.ContainsKey('tieredModelIds') -and $root['tieredModelIds']) {
            $tiered = $root['tieredModelIds']
            foreach ($tier in @('flashLite', 'flash', 'pro')) {
                if ($tiered.ContainsKey($tier) -and $tiered[$tier]) {
                    foreach ($id in $tiered[$tier]) {
                        $idStr = [string]$id
                        if (& $isValid $idStr) { & $addUnique $idStr }
                    }
                }
            }
        }
        if ($modelsDict) {
            $geminiIds = New-Object 'Collections.Generic.List[string]'
            $otherIds = New-Object 'Collections.Generic.List[string]'
            foreach ($id in $modelsDict.Keys) {
                $idStr = [string]$id
                if (!(& $isValid $idStr)) { continue }
                if ($idStr -match '^gemini-') { [void]$geminiIds.Add($idStr) }
                elseif ($idStr -match '^(claude-|gpt-)') { [void]$otherIds.Add($idStr) }
            }
            foreach ($id in ($geminiIds | Sort-Object)) { & $addUnique $id }
            foreach ($id in ($otherIds | Sort-Object)) { & $addUnique $id }
        }
    } catch { }
    return $ordered.ToArray()
}

function Get-AntigravityModelOptions {
    $settings = Get-WakeupModelSettings
    $ordered = New-Object 'Collections.Generic.List[string]'
    $seen = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    if ($seen.Add($script:DefaultAntigravityWakeupModel)) {
        [void]$ordered.Add($script:DefaultAntigravityWakeupModel)
    }
    if ($settings.AntigravityModel -and $seen.Add($settings.AntigravityModel)) {
        [void]$ordered.Add($settings.AntigravityModel)
    }
    foreach ($id in @($settings.AntigravityModelCache)) {
        if ((Test-ValidWakeupModelName $id) -and $seen.Add($id)) {
            [void]$ordered.Add($id)
        }
    }
    foreach ($id in $script:FallbackAntigravityModels) {
        if ($seen.Add($id)) { [void]$ordered.Add($id) }
    }
    return $ordered.ToArray()
}

function Get-WakeupModelDisplayText([switch]$Antigravity) {
    $settings = Get-WakeupModelSettings
    if ($Antigravity) {
        if ($settings.AntigravityModel) { return $settings.AntigravityModel }
        return $script:DefaultAntigravityWakeupModel
    }
    return $settings.CodexModel
}

function Test-WakeupInFlight([string]$Key, [switch]$Antigravity) {
    $product = if ($Antigravity) { 'Antigravity' } else { 'Codex' }
    foreach ($job in $script:WakeupJobs) {
        if ($job.Product -eq $product -and $job.Key -eq $Key) { return $true }
    }
    return $false
}

function Start-CodexWakeupRequest($Job) {
    $cliPath = Get-CodexCliPath
    $workspaceBase = Join-Path $script:StorePath 'wakeup-tmp'
    $Job.Task = [CodexSwitcher.WakeupClient]::SendHi($cliPath, $Job.Request.Bytes, $Job.Model, (!$Job.IsCurrent), $workspaceBase, $Job.Cancellation.Token)
}

function Start-AGWakeupRequest($Job) {
    $binary = Join-Path $env:LOCALAPPDATA 'Programs\Antigravity\resources\bin\language_server.exe'
    $Job.Task = [AntigravitySwitcher.QuotaClient]::SendHi(
        [string]$Job.Request.AccessToken,
        [string]$Job.Request.RefreshToken,
        [bool]$Job.Request.IsUnified,
        $binary,
        [string]$Job.Model,
        $Job.Cancellation.Token,
        $null
    )
}

function Start-AccountWakeup($Item, [switch]$Antigravity, [switch]$IsAuto) {
    if (!$Item -or [string]::IsNullOrWhiteSpace([string]$Item.Name) -or [string]::IsNullOrWhiteSpace([string]$Item.Tag)) { return }
    if (!$Antigravity -and $IsolatedAntigravityTestPath) { return }
    $key = [string]$Item.Name
    $path = [string]$Item.Tag
    if (!$Antigravity -and $apiList -and $apiList.Items.ContainsKey($key)) {
        Set-Status 'API key 帳號沒有 5 小時訂閱視窗，不提供發送 hi 倒數功能。'
        return
    }
    if (Test-WakeupInFlight $key -Antigravity:$Antigravity) {
        Set-Status "帳號「$($Item.Text)」正在發送 hi，請稍候。"
        return
    }
    $settings = Get-WakeupModelSettings
    try {
        $isCurrent = $false
        if ($Antigravity) {
            $blob = $null
            try {
                $current = Read-AGCurrent
                if ($current.Identity.Key -eq $key) {
                    $blob = $current.Entry.Blob
                    $isCurrent = $true
                }
            } catch { }
            if (!$blob) { $blob = (Read-AGBackup $path).Entry.Blob }
            $auth = $script:Utf8.GetString($blob) | ConvertFrom-Json
            $isUnified = [bool]($auth.PSObject.Properties['unified'] -and $auth.unified -is [bool] -and $auth.unified)
            $model = $settings.AntigravityModel
            $modelDisplay = if ($model) { $model } else { $script:AutoAntigravityModelLabel }
            $job = [pscustomobject]@{
                Product = 'Antigravity'; Key = $key; Email = [string]$Item.Text; BackupPath = $path
                IsCurrent = $isCurrent; IsAuto = [bool]$IsAuto; Model = $model
                Request = @{ AccessToken = [string]$auth.token.access_token; RefreshToken = [string]$auth.token.refresh_token; IsUnified = $isUnified }
                Cancellation = (New-Object Threading.CancellationTokenSource); Task = $null
            }
            $Item.SubItems[5].Text = if ($IsAuto) { '自動發送 hi 中…' } else { '發送 hi 中…' }
            $script:WakeupJobs += $job
            try {
                Start-AGWakeupRequest $job
            } catch {
                $job.Cancellation.Dispose()
                $script:WakeupJobs = @($script:WakeupJobs | Where-Object { $_ -ne $job })
                throw
            }
            $prefix = if ($IsAuto) { '自動對' } else { '正在對' }
            Set-Status "${prefix}「$($Item.Text)」發送 hi（模型：$modelDisplay）…"
        } else {
            $bytes = $null
            try {
                $current = Read-Current
                if ($current.Identity.Key -eq $key) {
                    $bytes = $current.Bytes
                    $isCurrent = $true
                }
            } catch { }
            if (!$bytes) { $bytes = (Read-Backup $path).Bytes }
            $identity = Get-Identity $bytes
            if ($identity.AuthMode -eq 'apikey') {
                Set-Status 'API key 帳號沒有 5 小時訂閱視窗，不提供發送 hi 倒數功能。'
                return
            }
            $model = $settings.CodexModel
            $job = [pscustomobject]@{
                Product = 'Codex'; Key = $key; Email = [string]$Item.Text; BackupPath = $path
                IsCurrent = $isCurrent; IsAuto = [bool]$IsAuto; Model = $model
                Request = @{ Bytes = $bytes }
                Cancellation = (New-Object Threading.CancellationTokenSource); Task = $null
            }
            $Item.SubItems[5].Text = if ($IsAuto) { '自動發送 hi 中…' } else { '發送 hi 中…' }
            $script:WakeupJobs += $job
            try {
                Start-CodexWakeupRequest $job
            } catch {
                $job.Cancellation.Dispose()
                $script:WakeupJobs = @($script:WakeupJobs | Where-Object { $_ -ne $job })
                throw
            }
            $prefix = if ($IsAuto) { '自動對' } else { '正在對' }
            Set-Status "${prefix}「$($Item.Text)」發送 hi（模型：$model）…"
        }
        if ($Item.ListView) { $Item.ListView.Invalidate($Item.Bounds) }
        if ($script:CurrentViewMode -eq 'Guild' -and (Get-Command 'Update-GuildView' -ErrorAction SilentlyContinue)) {
            Update-GuildView
        }
    } catch {
        Write-SwitcherLog 'ERROR' '發送 hi 啟動失敗' "Product=$(if ($Antigravity) { 'Antigravity' } else { 'Codex' }), Err=$($_.Exception.Message)"
        Set-Status $_.Exception.Message
        if ($Item.ListView) { $Item.ListView.Invalidate($Item.Bounds) }
    }
}

function ConvertFrom-WakeupStatus([string]$Status) {
    switch ($Status) {
        'OK' { '已發送 hi' }
        'AuthFailed' { '需重新授權' }
        'HTTP 401' { '需重新授權' }
        'Refresh HTTP 400' { '需重新授權' }
        'Refresh HTTP 401' { '需重新授權' }
        'Forbidden' { '存取受限' }
        'HTTP 403' { '存取受限' }
        'BadRequest' { '請求參數無效' }
        'HTTP 400' { '請求參數無效' }
        'ModelNotFound' { '模型不可用' }
        'HTTP 404' { '模型不可用' }
        'RateLimited' { '稍後重試' }
        'HTTP 429' { '稍後重試' }
        'Timeout' { '發送逾時' }
        'Canceled' { '已取消' }
        'CliUnavailable' { '找不到 codex.exe' }
        'ClientUnavailable' { '查詢設定不可用' }
        'NetworkError' { '連線失敗' }
        default { '發送失敗' }
    }
}

function Update-WakeupResults {
    if ($form -and ($form.IsDisposed -or $form.Disposing)) { Stop-WakeupJobs; return }
    $changed = $false
    foreach ($job in @($script:WakeupJobs)) {
        if (!$job.Task -or !$job.Task.IsCompleted) { continue }
        $isAg = ($job.Product -eq 'Antigravity')
        $isAutoJob = [bool]($job.PSObject.Properties['IsAuto'] -and $job.IsAuto)
        try {
            $reply = $job.Task.GetAwaiter().GetResult()
            $statusText = ConvertFrom-WakeupStatus ([string]$reply.Status)
            $usedModel = if ($reply.Model) { [string]$reply.Model } else { [string]$job.Model }
            $targetList = if ($isAg) { $agList } else { $list }
            $item = if ($targetList -and $targetList.Items.ContainsKey($job.Key)) { $targetList.Items[$job.Key] } else { $null }

            if ($reply.Status -eq 'OK') {
                if (!$isAg -and !$job.IsCurrent -and $reply.UpdatedAuthBytes -and $reply.UpdatedAuthBytes.Length -gt 0) {
                    try {
                        $newId = Get-Identity $reply.UpdatedAuthBytes
                        if ($newId.Key -eq $job.Key -and $newId.AuthMode -eq 'chatgpt') {
                            Save-Backup $reply.UpdatedAuthBytes $job.Email $job.BackupPath
                        }
                    } catch {
                        Write-SwitcherLog 'WARN' '發送 hi 後無法回寫更新憑證' "Key=$($job.Key)"
                    }
                }
                if ($isAg -and $reply.ModelsJson -and !$isPreviewMode) {
                    $parsedModels = Get-AntigravityAvailableModelsFromJson $reply.ModelsJson
                    if ($parsedModels.Count -gt 0) {
                        try {
                            $curSettings = Get-WakeupModelSettings
                            $null = Save-WakeupModelSettings $curSettings.CodexModel $curSettings.AntigravityModel $parsedModels
                        } catch { }
                    }
                }
                $timeText = if ($reply.ReceivedAt -and $reply.ReceivedAt -ne [DateTimeOffset]::MinValue) {
                    $reply.ReceivedAt.ToLocalTime().ToString('HH:mm:ss')
                } else {
                    (Get-Date).ToString('HH:mm:ss')
                }
                $msg = "已對「$($job.Email)」發送 hi（模型：$usedModel）。"
                if ($item) {
                    $item.SubItems[5].Text = "已發送 hi $timeText"
                    if ($item.ListView) { $item.ListView.Invalidate($item.Bounds) }
                }
                if ($isAg -and $agStatus) { $agStatus.Text = $msg }
                elseif (!$isAg -and $status) { $status.Text = $msg }
                Write-SwitcherLog 'INFO' '已發送 hi' "Product=$($job.Product), Key=$($job.Key), Model=$usedModel, Auto=$isAutoJob"

                if ($isAutoJob) {
                    $schedule = Get-AccountAutoWakeupSchedule $job.Key -Antigravity:$isAg
                    if ($null -ne $schedule) {
                        $schedule.State = 'WaitingQuota'
                        $schedule.LastSentAt = Get-WakeupUtcNow
                        $schedule.RetryCount = 0
                        $schedule.QuotaRetryCount = 0
                        $schedule.RetryAt = $null
                        if ($item) {
                            $queued = Request-AccountQuota $item -Antigravity:$isAg -SuppressDialog -AutoWakeup -PassThru
                            if ($queued) {
                                Sync-AccountAutoWakeupItemDisplay $item -Antigravity:$isAg
                                Set-Status "「$($job.Email)」自動發送 hi 完成（模型：$usedModel），正在自動查詢最新額度…"
                            } else {
                                Disable-AccountAutoWakeup $job.Key -Antigravity:$isAg -Reason "「$($job.Email)」自動發送後無法啟動額度查詢，已關閉自動排程。"
                            }
                        } else {
                            Disable-AccountAutoWakeup $job.Key -Antigravity:$isAg -Silent
                        }
                    }
                }
            } else {
                $msg = "「$($job.Email)」發送 hi 失敗：$statusText"
                if ($item) {
                    $item.SubItems[5].Text = "hi: $statusText"
                    if ($item.ListView) { $item.ListView.Invalidate($item.Bounds) }
                }
                if ($isAg -and $agStatus) { $agStatus.Text = $msg }
                elseif (!$isAg -and $status) { $status.Text = $msg }
                $logDetail = "Product=$($job.Product), Key=$($job.Key), Status=$($reply.Status), Auto=$isAutoJob"
                if ($null -ne $reply.PSObject.Properties['ExitCode']) { $logDetail += ", ExitCode=$($reply.ExitCode)" }
                if ($reply.PSObject.Properties['Detail'] -and $reply.Detail) { $logDetail += ", Detail=$($reply.Detail)" }
                if ($reply.PSObject.Properties['Diagnostic'] -and $reply.Diagnostic) { $logDetail += ", Diag=$($reply.Diagnostic)" }
                Write-SwitcherLog 'WARN' '發送 hi 失敗' $logDetail

                if ($isAutoJob) {
                    $schedule = Get-AccountAutoWakeupSchedule $job.Key -Antigravity:$isAg
                    if ($null -ne $schedule) {
                        if ($reply.Status -eq 'Canceled') {
                            Disable-AccountAutoWakeup $job.Key -Antigravity:$isAg -Silent
                        } elseif ($reply.Status -in @('Timeout','NetworkError','RateLimited','HTTP 429','ExecFailed') -and $schedule.RetryCount -lt $script:AutoWakeupMaxRetries) {
                            $schedule.RetryCount++
                            $schedule.State = 'WaitingReset'
                            $schedule.NextSendAt = (Get-WakeupUtcNow).AddSeconds($script:AutoWakeupTransientRetryDelaySeconds)
                            if ($item) { Sync-AccountAutoWakeupItemDisplay $item -Antigravity:$isAg }
                            $retryTime = Format-AutoWakeupNextTime $schedule.NextSendAt
                            Set-Status "「$($job.Email)」自動發送暫時失敗（$statusText），將於 $retryTime 重試 1 次。"
                            Write-SwitcherLog 'WARN' '自動發送 hi 將重試' "Product=$($job.Product), Key=$($job.Key), RetryAt=$($schedule.NextSendAt.ToString('o'))"
                        } else {
                            Disable-AccountAutoWakeup $job.Key -Antigravity:$isAg -Reason "「$($job.Email)」自動發送失敗（$statusText），已關閉自動排程。"
                        }
                    }
                }
            }
            $changed = $true
        } catch {
            Write-SwitcherLog 'ERROR' '處理發送 hi 結果失敗' "Product=$($job.Product), Key=$($job.Key)"
            if ($isAutoJob) {
                Disable-AccountAutoWakeup $job.Key -Antigravity:$isAg -Reason "「$($job.Email)」處理自動發送結果失敗，已關閉自動排程。"
            }
            $changed = $true
        } finally {
            $job.Cancellation.Dispose()
            $script:WakeupJobs = @($script:WakeupJobs | Where-Object { $_ -ne $job })
        }
    }
    if ($changed -and $script:CurrentViewMode -eq 'Guild' -and (Get-Command 'Update-GuildView' -ErrorAction SilentlyContinue)) {
        Update-GuildView
    }
}

function Update-AccountAutoWakeupAfterQuota([string]$Key, $Quota, [switch]$Antigravity) {
    $schedule = Get-AccountAutoWakeupSchedule $Key -Antigravity:$Antigravity
    if ($null -eq $schedule) { return }
    $targetList = if ($Antigravity) { $agList } else { $list }
    $item = if ($targetList -and $targetList.Items.ContainsKey($Key)) { $targetList.Items[$Key] } else { $null }
    if ($Quota.Status -in @('需重新授權','存取受限')) {
        Disable-AccountAutoWakeup $Key -Antigravity:$Antigravity -Reason "「$($schedule.Email)」額度查詢回傳「$($Quota.Status)」，已關閉自動排程。"
        return
    }
    if ($Quota.Status -in @('已更新','已更新／部分額度','已更新／多額度')) {
        $newResetAt = Get-AccountFiveHourResetAt $Key -Antigravity:$Antigravity
        $now = Get-WakeupUtcNow
        $newNextSendAt = if ($null -ne $newResetAt) { $newResetAt.AddMinutes($script:AutoWakeupDelayMinutes) } else { $null }
        $isFreshFuture = ($null -ne $newNextSendAt -and $newNextSendAt -gt $now -and ($schedule.State -ne 'WaitingQuota' -or $null -eq $schedule.LastSentResetAt -or $newResetAt -gt $schedule.LastSentResetAt))
        if ($isFreshFuture) {
            $schedule.ResetAt = $newResetAt
            $schedule.NextSendAt = $newNextSendAt
            $schedule.State = 'WaitingReset'
            $schedule.RetryCount = 0
            $schedule.QuotaRetryCount = 0
            $schedule.RetryAt = $null
            if ($item) { Sync-AccountAutoWakeupItemDisplay $item -Antigravity:$Antigravity }
            $nextText = Format-AutoWakeupNextTime $newNextSendAt
            Set-Status "「$($schedule.Email)」自動排程已更新下次發送時間：$nextText。"
            Write-SwitcherLog 'INFO' '自動排程已更新下次發送時間' "Product=$($schedule.Product), Key=$Key, NextSendAt=$($newNextSendAt.ToString('o'))"
        } elseif ($schedule.State -eq 'WaitingQuota') {
            if ($schedule.QuotaRetryCount -lt $script:AutoWakeupMaxRetries) {
                $schedule.QuotaRetryCount++
                $schedule.RetryAt = $now.AddSeconds($script:AutoWakeupQuotaRetryDelaySeconds)
                if ($item) { Sync-AccountAutoWakeupItemDisplay $item -Antigravity:$Antigravity }
                Write-SwitcherLog 'INFO' '自動查詢尚未取得新重置時間，稍後補查' "Product=$($schedule.Product), Key=$Key, RetryAt=$($schedule.RetryAt.ToString('o'))"
            } else {
                Disable-AccountAutoWakeup $Key -Antigravity:$Antigravity -Reason "「$($schedule.Email)」查詢後未取得新的未來 5 小時重置時間，已關閉自動排程。"
            }
        } else {
            Disable-AccountAutoWakeup $Key -Antigravity:$Antigravity -Reason "「$($schedule.Email)」目前無有效的未來 5 小時重置時間，已關閉自動排程。"
        }
    } elseif ($schedule.State -eq 'WaitingQuota') {
        if ($schedule.QuotaRetryCount -lt $script:AutoWakeupMaxRetries) {
            $schedule.QuotaRetryCount++
            $schedule.RetryAt = (Get-WakeupUtcNow).AddSeconds($script:AutoWakeupQuotaFailureRetrySeconds)
            if ($item) { Sync-AccountAutoWakeupItemDisplay $item -Antigravity:$Antigravity }
            Write-SwitcherLog 'WARN' '自動發送後查詢額度失敗，稍後補查' "Product=$($schedule.Product), Key=$Key, Status=$($Quota.Status)"
        } else {
            Disable-AccountAutoWakeup $Key -Antigravity:$Antigravity -Reason "「$($schedule.Email)」自動發送後查詢額度失敗（$($Quota.Status)），已關閉自動排程。"
        }
    }
    if ($script:CurrentViewMode -eq 'Guild' -and (Get-Command 'Update-GuildView' -ErrorAction SilentlyContinue)) {
        Update-GuildView
    }
}

function Update-AutoWakeupSchedules {
    if ($form -and ($form.IsDisposed -or $form.Disposing)) { Stop-AutoWakeupSchedules; return }
    if ($isPreviewMode -or $script:AutoWakeupSchedules.Count -eq 0) { return }
    $now = Get-WakeupUtcNow
    foreach ($schedule in @($script:AutoWakeupSchedules.Values)) {
        $isAg = ($schedule.Product -eq 'Antigravity')
        $targetList = if ($isAg) { $agList } else { $list }
        $item = if ($targetList -and $targetList.Items.ContainsKey($schedule.Key)) { $targetList.Items[$schedule.Key] } else { $null }
        if (!$item) {
            Disable-AccountAutoWakeup $schedule.Key -Antigravity:$isAg -Silent
            continue
        }
        if ($schedule.State -eq 'WaitingReset' -and $now -ge $schedule.NextSendAt) {
            if (Test-WakeupInFlight $schedule.Key -Antigravity:$isAg) { continue }
            $schedule.State = 'SendingHi'
            $schedule.LastSentResetAt = $schedule.ResetAt
            Start-AccountWakeup $item -Antigravity:$isAg -IsAuto
            if (!(Test-WakeupInFlight $schedule.Key -Antigravity:$isAg)) {
                Disable-AccountAutoWakeup $schedule.Key -Antigravity:$isAg -Reason "「$($schedule.Email)」無法啟動自動發送 hi，已關閉自動排程。"
            }
        } elseif ($schedule.State -eq 'WaitingQuota') {
            if ($null -ne $schedule.RetryAt -and $now -ge $schedule.RetryAt) {
                $schedule.RetryAt = $null
                $queued = Request-AccountQuota $item -Antigravity:$isAg -SuppressDialog -AutoWakeup -PassThru
                if (!$queued) {
                    Disable-AccountAutoWakeup $schedule.Key -Antigravity:$isAg -Reason "「$($schedule.Email)」重試查詢額度失敗，已關閉自動排程。"
                }
            } elseif ($null -eq $schedule.RetryAt) {
                $queue = if ($isAg) { $script:AGQuotaJobs } else { $script:QuotaJobs }
                $hasQuotaJob = [bool]($queue | Where-Object { $_.Key -eq $schedule.Key } | Select-Object -First 1)
                if (!$hasQuotaJob) {
                    if ($schedule.QuotaRetryCount -lt $script:AutoWakeupMaxRetries) {
                        $schedule.QuotaRetryCount++
                        $queued = Request-AccountQuota $item -Antigravity:$isAg -SuppressDialog -AutoWakeup -PassThru
                        if (!$queued) {
                            Disable-AccountAutoWakeup $schedule.Key -Antigravity:$isAg -Reason "「$($schedule.Email)」補查額度失敗，已關閉自動排程。"
                        }
                    } else {
                        Disable-AccountAutoWakeup $schedule.Key -Antigravity:$isAg -Reason "「$($schedule.Email)」額度查詢已中斷，已關閉自動排程。"
                    }
                }
            }
        }
    }
}

function Stop-WakeupJobs {
    foreach ($job in @($script:WakeupJobs)) {
        try { $job.Cancellation.Cancel() } catch { }
        try { $job.Cancellation.Dispose() } catch { }
    }
    $script:WakeupJobs = @()
}

function Draw-AutoScheduleIcon($Graphics, [Drawing.Rectangle]$Rect, [Drawing.Color]$Color, [bool]$Active = $false, [bool]$Hovered = $false, [bool]$Busy = $false) {
    if (!$Graphics) { return }
    $oldSmooth = $Graphics.SmoothingMode
    try {
        $Graphics.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
        if ($Active -or $Hovered -or $Busy) {
            $alpha = if ($Hovered) { 55 } elseif ($Busy) { 45 } else { 36 }
            $bgBrush = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb($alpha, $Color.R, $Color.G, $Color.B))
            try { $Graphics.FillRectangle($bgBrush, $Rect) } finally { $bgBrush.Dispose() }
        }
        $cx = $Rect.X + ($Rect.Width / 2.0)
        $cy = $Rect.Y + ($Rect.Height / 2.0)
        $r = [Math]::Min(6.2, ([Math]::Min($Rect.Width, $Rect.Height) - 3) / 2.0)
        $pen = New-Object Drawing.Pen($Color, 1.55)
        $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round
        $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
        try {
            $Graphics.DrawEllipse($pen, [float]($cx - $r), [float]($cy - $r), [float]($r * 2.0), [float]($r * 2.0))
            $Graphics.DrawLine($pen, [float]$cx, [float]$cy, [float]$cx, [float]($cy - $r * 0.56))
            $Graphics.DrawLine($pen, [float]$cx, [float]$cy, [float]($cx + $r * 0.45), [float]($cy + $r * 0.2))
            if ($Active -and !$Busy) {
                $dotBrush = New-Object Drawing.SolidBrush($Color)
                try {
                    $Graphics.FillEllipse($dotBrush, [float]($cx + $r - 1.5), [float]($cy - $r - 0.5), 3.6, 3.6)
                } finally { $dotBrush.Dispose() }
            }
        } finally {
            $pen.Dispose()
        }
    } finally {
        $Graphics.SmoothingMode = $oldSmooth
    }
}

function Draw-PaperPlaneIcon($Graphics, [Drawing.Rectangle]$Rect, [Drawing.Color]$Color, [bool]$Hovered = $false, [bool]$Disabled = $false) {
    if (!$Graphics) { return }
    $oldSmooth = $Graphics.SmoothingMode
    try {
        $Graphics.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
        if ($Hovered -and !$Disabled) {
            $hoverBrush = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(45, $Color.R, $Color.G, $Color.B))
            try { $Graphics.FillRectangle($hoverBrush, $Rect) } finally { $hoverBrush.Dispose() }
        }
        $drawColor = if ($Disabled) { [Drawing.Color]::FromArgb(148, 163, 184) } else { $Color }
        $cx = $Rect.X + ($Rect.Width / 2.0)
        $cy = $Rect.Y + ($Rect.Height / 2.0)
        $hw = [Math]::Min(7.0, ($Rect.Width - 6) / 2.0)
        $hh = [Math]::Min(6.0, ($Rect.Height - 4) / 2.0)

        $tip = New-Object Drawing.PointF(($cx + $hw), $cy)
        $topLeft = New-Object Drawing.PointF(($cx - $hw), ($cy - $hh))
        $bottomLeft = New-Object Drawing.PointF(($cx - $hw), ($cy + $hh))
        $midLeft = New-Object Drawing.PointF(($cx - $hw * 0.45), $cy)

        $pen = New-Object Drawing.Pen($drawColor, 1.6)
        $pen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
        $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round
        $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
        $brush = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(38, $drawColor.R, $drawColor.G, $drawColor.B))
        try {
            $poly = [Drawing.PointF[]]@($topLeft, $tip, $bottomLeft, $midLeft)
            $Graphics.FillPolygon($brush, $poly)
            $Graphics.DrawPolygon($pen, $poly)
            $Graphics.DrawLine($pen, $midLeft, $tip)
        } finally {
            $pen.Dispose()
            $brush.Dispose()
        }
    } finally {
        $Graphics.SmoothingMode = $oldSmooth
    }
}

function Get-ListViewColumn0Bounds($ListView, $Item) {
    $b = $Item.Bounds
    $colWidth = if ($ListView -and $ListView.Columns.Count -gt 0) { $ListView.Columns[0].Width } else { $b.Width }
    return (New-Object Drawing.Rectangle($b.X, $b.Y, $colWidth, $b.Height))
}

function Get-ListViewSendIconRect([Drawing.Rectangle]$SubItemBounds) {
    $sizeW = 22
    $sizeH = [Math]::Max(14, [Math]::Min(16, $SubItemBounds.Height - 2))
    $x = $SubItemBounds.Right - $sizeW - 4
    $y = $SubItemBounds.Y + [int](($SubItemBounds.Height - $sizeH) / 2)
    return (New-Object Drawing.Rectangle($x, $y, $sizeW, $sizeH))
}

function Get-ListViewSendHitRect([Drawing.Rectangle]$Col0Bounds) {
    $hitW = 28
    $x = $Col0Bounds.Right - 30
    return (New-Object Drawing.Rectangle($x, $Col0Bounds.Y, $hitW, $Col0Bounds.Height))
}

function Get-ListViewAutoIconRect([Drawing.Rectangle]$SubItemBounds) {
    $sizeW = 22
    $sizeH = [Math]::Max(14, [Math]::Min(16, $SubItemBounds.Height - 2))
    $x = $SubItemBounds.Right - $sizeW - 30
    $y = $SubItemBounds.Y + [int](($SubItemBounds.Height - $sizeH) / 2)
    return (New-Object Drawing.Rectangle($x, $y, $sizeW, $sizeH))
}

function Get-ListViewAutoHitRect([Drawing.Rectangle]$Col0Bounds) {
    $hitW = 28
    $x = $Col0Bounds.Right - 58
    return (New-Object Drawing.Rectangle($x, $Col0Bounds.Y, $hitW, $Col0Bounds.Height))
}

function Get-ListViewItemAt($ListView, [int]$X, [int]$Y) {
    if (!$ListView -or $ListView.IsDisposed -or !$ListView.IsHandleCreated -or $ListView.Items.Count -eq 0) {
        return $null
    }
    try {
        return $ListView.GetItemAt($X, $Y)
    } catch [ArgumentOutOfRangeException], [ObjectDisposedException] {
        return $null
    }
}

function Test-ListViewSendIconHit($ListView, [int]$X, [int]$Y) {
    $item = Get-ListViewItemAt $ListView $X $Y
    if (!$item) { return $false }
    $col0 = Get-ListViewColumn0Bounds $ListView $item
    if ($col0.Width -le 30) { return $false }
    return (Get-ListViewSendHitRect $col0).Contains($X, $Y)
}

function Test-ListViewAutoIconHit($ListView, [int]$X, [int]$Y) {
    $item = Get-ListViewItemAt $ListView $X $Y
    if (!$item) { return $false }
    $col0 = Get-ListViewColumn0Bounds $ListView $item
    if ($col0.Width -le 60) { return $false }
    return (Get-ListViewAutoHitRect $col0).Contains($X, $Y)
}

function Test-ListViewActionIconHit($ListView, [int]$X, [int]$Y) {
    return (Test-ListViewSendIconHit $ListView $X $Y) -or (Test-ListViewAutoIconHit $ListView $X $Y)
}

function Enable-ListViewSendIcon($ListView, [switch]$Antigravity) {
    if (!$ListView) { return }
    $ListView.OwnerDraw = $true
    if (Get-Command 'Enable-DoubleBuffering' -ErrorAction SilentlyContinue) {
        Enable-DoubleBuffering $ListView
    }
    $isAg = [bool]$Antigravity
    $listKey = if ($isAg) { 'Antigravity' } else { 'Codex' }
    $hoverState = @{ Index = -1; Kind = '' }
    $script:ListViewSendHoverState[$listKey] = $hoverState

    $ListView.Add_DrawColumnHeader({
        param($sender, $e)
        $e.DrawDefault = $true
    })

    $ListView.Add_DrawItem({
        param($sender, $e)
        # Details 檢視改由 DrawSubItem 負責全部繪製，避免重複疊畫。
    })

    $ListView.Add_DrawSubItem({
        param($sender, $e)
        if ($e.ColumnIndex -ne 0) {
            $e.DrawDefault = $true
            return
        }
        $rowSelected = $e.Item.Selected -and ($sender.Focused -or !$sender.HideSelection)
        $bgColor = if ($rowSelected) {
            [Drawing.SystemColors]::Highlight
        } else {
            $sender.BackColor
        }
        $fgColor = if ($rowSelected) {
            [Drawing.SystemColors]::HighlightText
        } elseif ($e.Item.ForeColor -ne [Drawing.Color]::Empty) {
            $e.Item.ForeColor
        } else {
            $sender.ForeColor
        }
        $bgBrush = New-Object Drawing.SolidBrush($bgColor)
        try {
            $e.Graphics.FillRectangle($bgBrush, $e.Bounds)
        } finally {
            $bgBrush.Dispose()
        }
        $textRect = New-Object Drawing.Rectangle(($e.Bounds.X + 4), $e.Bounds.Y, ([Math]::Max(10, $e.Bounds.Width - 62)), $e.Bounds.Height)
        $flags = [Windows.Forms.TextFormatFlags]::VerticalCenter -bor
                 [Windows.Forms.TextFormatFlags]::Left -bor
                 [Windows.Forms.TextFormatFlags]::EndEllipsis -bor
                 [Windows.Forms.TextFormatFlags]::NoPrefix
        [Windows.Forms.TextRenderer]::DrawText($e.Graphics, [string]$e.SubItem.Text, $sender.Font, $textRect, $fgColor, $flags)

        $col0 = Get-ListViewColumn0Bounds $sender $e.Item
        $schedule = Get-AccountAutoWakeupSchedule ([string]$e.Item.Name) -Antigravity:$isAg
        $autoActive = ($null -ne $schedule)
        $autoBusy = ($autoActive -and $schedule.State -in @('SendingHi','WaitingQuota'))
        $autoHovered = ($hoverState.Index -eq $e.ItemIndex -and $hoverState.Kind -eq 'Auto')
        $autoRect = Get-ListViewAutoIconRect $col0
        $autoColor = if ($rowSelected) {
            [Drawing.Color]::White
        } elseif ($autoBusy) {
            [Drawing.Color]::FromArgb(245, 158, 11)
        } elseif ($autoActive) {
            [Drawing.Color]::FromArgb(16, 185, 129)
        } elseif ($autoHovered) {
            [Drawing.Color]::FromArgb(71, 85, 105)
        } else {
            [Drawing.Color]::FromArgb(148, 163, 184)
        }
        Draw-AutoScheduleIcon $e.Graphics $autoRect $autoColor $autoActive $autoHovered $autoBusy

        $isHovered = ($hoverState.Index -eq $e.ItemIndex -and $hoverState.Kind -eq 'Send')
        $isBusy = Test-WakeupInFlight ([string]$e.Item.Name) -Antigravity:$isAg
        $iconRect = Get-ListViewSendIconRect $col0
        $iconColor = if ($rowSelected) {
            [Drawing.Color]::White
        } elseif ($isHovered) {
            [Drawing.Color]::FromArgb(2, 132, 199)
        } else {
            [Drawing.Color]::FromArgb(56, 130, 200)
        }
        Draw-PaperPlaneIcon $e.Graphics $iconRect $iconColor $isHovered $isBusy
    }.GetNewClosure())

    $ListView.Add_MouseMove({
        param($sender, $e)
        $prevIdx = [int]$hoverState.Index
        $prevKind = [string]$hoverState.Kind
        $newIdx = -1
        $newKind = ''
        $item = Get-ListViewItemAt $sender $e.X $e.Y
        if ($item) {
            $col0 = Get-ListViewColumn0Bounds $sender $item
            if ($col0.Width -gt 30 -and (Get-ListViewSendHitRect $col0).Contains($e.X, $e.Y)) {
                $newIdx = $item.Index
                $newKind = 'Send'
            } elseif ($col0.Width -gt 60 -and (Get-ListViewAutoHitRect $col0).Contains($e.X, $e.Y)) {
                $newIdx = $item.Index
                $newKind = 'Auto'
            }
        }
        if ($newIdx -ne $prevIdx -or $newKind -ne $prevKind) {
            $hoverState.Index = $newIdx
            $hoverState.Kind = $newKind
            if ($prevIdx -ge 0 -and $prevIdx -lt $sender.Items.Count) {
                $sender.Invalidate((Get-ListViewColumn0Bounds $sender $sender.Items[$prevIdx]))
            }
            if ($newIdx -ge 0 -and $newIdx -lt $sender.Items.Count) {
                $sender.Invalidate((Get-ListViewColumn0Bounds $sender $sender.Items[$newIdx]))
            }
        }
        $sender.Cursor = if ($newIdx -ge 0) { [Windows.Forms.Cursors]::Hand } else { [Windows.Forms.Cursors]::Default }
    }.GetNewClosure())

    $ListView.Add_MouseLeave({
        param($sender, $e)
        $prevIdx = [int]$hoverState.Index
        $hoverState.Index = -1
        $hoverState.Kind = ''
        if ($prevIdx -ge 0 -and $prevIdx -lt $sender.Items.Count) {
            $sender.Invalidate((Get-ListViewColumn0Bounds $sender $sender.Items[$prevIdx]))
        }
        $sender.Cursor = [Windows.Forms.Cursors]::Default
    }.GetNewClosure())

    $ListView.Add_MouseUp({
        param($sender, $e)
        if ($e.Button -ne [Windows.Forms.MouseButtons]::Left) { return }
        $item = Get-ListViewItemAt $sender $e.X $e.Y
        if (!$item) { return }
        $col0 = Get-ListViewColumn0Bounds $sender $item
        if ($col0.Width -gt 60 -and (Get-ListViewAutoHitRect $col0).Contains($e.X, $e.Y)) {
            $null = Toggle-AccountAutoWakeup $item -Antigravity:$isAg
        } elseif ($col0.Width -gt 30 -and (Get-ListViewSendHitRect $col0).Contains($e.X, $e.Y)) {
            Start-AccountWakeup $item -Antigravity:$isAg
        }
    }.GetNewClosure())
}

function Invoke-AGFetchAvailableModels([string]$AccessToken, [string]$RefreshToken, [bool]$IsUnified) {
    $binary = Join-Path $env:LOCALAPPDATA 'Programs\Antigravity\resources\bin\language_server.exe'
    $cts = New-Object Threading.CancellationTokenSource
    try {
        $cts.CancelAfter([TimeSpan]::FromSeconds(15))
        return [AntigravitySwitcher.QuotaClient]::FetchModels($AccessToken, $RefreshToken, $IsUnified, $binary, $cts.Token, $null).GetAwaiter().GetResult()
    } finally {
        $cts.Dispose()
    }
}

function Show-WakeupModelSettingsDialog {
    $settings = Get-WakeupModelSettings
    $dialog = New-Object Windows.Forms.Form
    if ($form -and $form.Icon) { $dialog.Icon = $form.Icon; $dialog.ShowIcon = $true }
    $dialog.Text = '發送 hi 模型設定'
    $dialog.ClientSize = New-Object Drawing.Size(560, 320)
    $dialog.StartPosition = 'CenterParent'
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 9.5)
    $dialog.BackColor = [Drawing.Color]::FromArgb(247, 248, 250)

    $lblCodex = New-Object Windows.Forms.Label
    $lblCodex.Text = 'Codex 發送模型（建議最低價模型）：'
    $lblCodex.SetBounds(22, 22, 510, 24)
    $dialog.Controls.Add($lblCodex)

    $cmbCodex = New-Object Windows.Forms.ComboBox
    $cmbCodex.Name = 'CodexModel'
    $cmbCodex.DropDownStyle = 'DropDown'
    $cmbCodex.SetBounds(22, 50, 512, 28)
    foreach ($m in @(Get-CodexAvailableModels)) { [void]$cmbCodex.Items.Add($m) }
    $cmbCodex.Text = $settings.CodexModel
    $dialog.Controls.Add($cmbCodex)

    $lblAG = New-Object Windows.Forms.Label
    $lblAG.Text = "Antigravity 發送模型（預設 $script:DefaultAntigravityWakeupModel）："
    $lblAG.SetBounds(22, 98, 510, 24)
    $dialog.Controls.Add($lblAG)

    $cmbAG = New-Object Windows.Forms.ComboBox
    $cmbAG.Name = 'AntigravityModel'
    $cmbAG.DropDownStyle = 'DropDown'
    $cmbAG.SetBounds(22, 126, 352, 28)
    foreach ($m in @(Get-AntigravityModelOptions)) { [void]$cmbAG.Items.Add($m) }
    $cmbAG.Text = if ($settings.AntigravityModel) { $settings.AntigravityModel } else { $script:DefaultAntigravityWakeupModel }
    $dialog.Controls.Add($cmbAG)

    $btnLoadAG = New-Object Windows.Forms.Button
    $btnLoadAG.Name = 'LoadAGModels'
    $btnLoadAG.Text = '載入帳號可用模型'
    $btnLoadAG.SetBounds(384, 124, 150, 32)
    $dialog.Controls.Add($btnLoadAG)

    $lblStatus = New-Object Windows.Forms.Label
    $lblStatus.Name = 'ModelDialogStatus'
    $lblStatus.SetBounds(22, 166, 512, 82)
    $lblStatus.ForeColor = [Drawing.Color]::FromArgb(71, 85, 105)
    $lblStatus.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 8.5)
    $lblStatus.Text = "紙飛機圖示：背景手動發送一次 hi（不自動查詢額度）。`r`n時鐘圖示：開關該帳號自動發送排程（5h 重置後 1 分鐘自動發送 hi 並自動查詢一次額度，需先查詢取得重置時間；關閉排程或重啟本應用即停止）。`r`nCodex 使用隔離暫存 CODEX_HOME，不變更主機登入；兩者皆可下拉選擇或直接輸入模型名稱。"
    $dialog.Controls.Add($lblStatus)

    $script:DialogLoadedAGCache = $null
    $btnLoadAG.Add_Click({
        $btnLoadAG.Enabled = $false
        $lblStatus.Text = '正在讀取 Antigravity 可用模型清單…'
        $dialog.Refresh()
        try {
            $blob = $null
            try {
                $cur = Read-AGCurrent
                if ($cur -and $cur.Entry) { $blob = $cur.Entry.Blob }
            } catch { }
            if (!$blob) {
                $first = Get-AccountBackups -Antigravity | Select-Object -First 1
                if ($first -and $first.Entry) { $blob = $first.Entry.Blob }
            }
            if (!$blob) {
                $lblStatus.Text = '找不到已登入或已儲存的 Antigravity 帳號，無法載入模型。'
                return
            }
            $auth = $script:Utf8.GetString($blob) | ConvertFrom-Json
            $isUnified = [bool]($auth.PSObject.Properties['unified'] -and $auth.unified -is [bool] -and $auth.unified)
            $reply = Invoke-AGFetchAvailableModels ([string]$auth.token.access_token) ([string]$auth.token.refresh_token) $isUnified
            if ($reply.Status -ne 'OK') {
                $lblStatus.Text = "載入失敗：$(ConvertFrom-WakeupStatus $reply.Status)"
                return
            }
            $models = @(Get-AntigravityAvailableModelsFromJson $reply.ModelsJson)
            if (!$models.Count) {
                $lblStatus.Text = '未在回應中取得可用的 Gemini / Claude 模型。'
                return
            }
            $script:DialogLoadedAGCache = $models
            $prevText = $cmbAG.Text
            $cmbAG.Items.Clear()
            $seenAg = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
            if ($seenAg.Add($script:DefaultAntigravityWakeupModel)) { [void]$cmbAG.Items.Add($script:DefaultAntigravityWakeupModel) }
            foreach ($m in $models) {
                if ($seenAg.Add($m)) { [void]$cmbAG.Items.Add($m) }
            }
            $cmbAG.Text = if ($prevText) { $prevText } else { $script:DefaultAntigravityWakeupModel }
            $lblStatus.Text = "已載入 $($models.Count) 個可用模型（預設 $script:DefaultAntigravityWakeupModel）。"
        } catch {
            $lblStatus.Text = "載入失敗：$($_.Exception.Message)"
        } finally {
            $btnLoadAG.Enabled = $true
        }
    })

    $btnReset = New-Object Windows.Forms.Button
    $btnReset.Name = 'ResetDefaults'
    $btnReset.Text = '重設預設'
    $btnReset.SetBounds(22, 266, 110, 34)
    $btnReset.Add_Click({
        $cmbCodex.Text = $script:DefaultCodexWakeupModel
        $cmbAG.Text = $script:DefaultAntigravityWakeupModel
        $lblStatus.Text = "已重設為預設：Codex=$script:DefaultCodexWakeupModel，Antigravity=$script:DefaultAntigravityWakeupModel"
    })
    $dialog.Controls.Add($btnReset)

    $btnOk = New-Object Windows.Forms.Button
    $btnOk.Name = 'Save'
    $btnOk.Text = '儲存'
    $btnOk.SetBounds(344, 266, 90, 34)
    $btnOk.Add_Click({
        try {
            $saved = Save-WakeupModelSettings $cmbCodex.Text $cmbAG.Text $script:DialogLoadedAGCache
            $dialog.Tag = $saved
            $dialog.DialogResult = [Windows.Forms.DialogResult]::OK
        } catch {
            [Windows.Forms.MessageBox]::Show($_.Exception.Message, '無法儲存', 'OK', 'Warning') | Out-Null
        }
    })
    $dialog.Controls.Add($btnOk)

    $btnCancel = New-Object Windows.Forms.Button
    $btnCancel.Name = 'Cancel'
    $btnCancel.Text = '取消'
    $btnCancel.SetBounds(444, 266, 90, 34)
    $btnCancel.DialogResult = [Windows.Forms.DialogResult]::Cancel
    $dialog.Controls.Add($btnCancel)

    $dialog.AcceptButton = $btnOk
    $dialog.CancelButton = $btnCancel

    try {
        if ($dialog.ShowDialog($form) -eq [Windows.Forms.DialogResult]::OK) {
            $saved = $dialog.Tag
            $agText = if ($saved.AntigravityModel) { $saved.AntigravityModel } else { $script:DefaultAntigravityWakeupModel }
            Sync-AutoWakeupSchedulesAfterModelChange
            if (Get-Command 'Set-Status' -ErrorAction SilentlyContinue) {
                Set-Status "已儲存發送模型設定（Codex：$($saved.CodexModel)｜Antigravity：$agText）。"
            }
            if ($script:CurrentViewMode -eq 'Guild' -and (Get-Command 'Update-GuildView' -ErrorAction SilentlyContinue)) {
                Update-GuildView
            }
        }
    } finally {
        $script:DialogLoadedAGCache = $null
        $dialog.Dispose()
    }
}
