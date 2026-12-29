$ErrorActionPreference = 'Stop'
$sourceRoot = Join-Path (Split-Path $PSScriptRoot -Parent) 'src'
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $sourceRoot 'CodexAccountSwitcher.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw '主程式語法錯誤' }
foreach ($statement in $ast.EndBlock.Statements) {
    if ($statement -is [Management.Automation.Language.FunctionDefinitionAst] -and $statement.Name -in @('Format-QuotaWindow','Get-QuotaColor','Format-QuotaStatus','Save-QuotaSnapshot')) {
        . ([scriptblock]::Create($statement.Extent.Text))
    }
}
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
. (Join-Path $sourceRoot 'AntigravityQuota.ps1')
# 在測試組件中使用合成 Client ID，由下方的 handler 模擬 OAuth 請求。
$legacyClientId = 'fixture-legacy'
$unifiedClientId = 'fixture-unified'
$initializer = (Get-Command Initialize-AGQuotaClient).ScriptBlock.ToString()
$initializer = $initializer -replace '(LegacyClientId = )"[^"]+";', ('$1"' + $legacyClientId + '";')
$initializer = $initializer -replace '(UnifiedClientId = )"[^"]+";', ('$1"' + $unifiedClientId + '";')
& ([scriptblock]::Create($initializer))
Add-Type -ReferencedAssemblies System.Net.Http -TypeDefinition @'
using System;
using System.Net;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;
public sealed class AGQuotaTestHandler : HttpMessageHandler {
    public string Quota = "{}";
    public string Plan = "{\"paidTier\":{\"id\":\"g1-pro-tier\"},\"cloudaicompanionProject\":\"synthetic-project\"}";
    public string RequireAccountTrack;
    public string LastAccountTrack;
    public string Models = "{}";
    public string HubQuota;
    public int ModelsCode = 200;
    public int ModelsCalls;
    public int ModelsDelay;
    public bool CorrectRequests = true;
    public bool ProjectIncluded;
    public string ExpectedUserAgent;
    public string RequireToken;
    public string ValidClientId;
    public string ValidSecret;
    public string UnauthorizedClientId;
    public string UnauthorizedSecret;
    public string InvalidGrantSecret;
    public int TokenErrorCode = 401;
    public string TokenErrorBody;
    public int TokenCalls;
    public string FirstClientId;
    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellation) {
        string route = request.RequestUri.AbsolutePath;
        string body = request.Content != null ? await request.Content.ReadAsStringAsync().ConfigureAwait(false) : "";
        if (request.RequestUri.Host == "oauth2.googleapis.com" && route == "/token") {
            TokenCalls++;
            string clientId = null;
            string secret = null;
            foreach (var pair in body.Split('&')) {
                var kv = pair.Split(new[] { '=' }, 2);
                if (kv.Length == 2) {
                    string k = kv[0];
                    string v = Uri.UnescapeDataString(kv[1].Replace('+', ' '));
                    if (k == "client_id") clientId = v;
                    else if (k == "client_secret") secret = v;
                }
            }
            if (FirstClientId == null) FirstClientId = clientId;
            bool clientMatches = string.IsNullOrEmpty(ValidClientId) || clientId == ValidClientId;
            if (!string.IsNullOrEmpty(ValidSecret) && clientMatches && secret == ValidSecret)
                return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("{\"access_token\":\"refreshed-token\"}") };
            if (!string.IsNullOrEmpty(InvalidGrantSecret) && secret == InvalidGrantSecret)
                return new HttpResponseMessage((HttpStatusCode)400) { Content = new StringContent("{\"error\":\"invalid_grant\"}") };
            if ((!string.IsNullOrEmpty(UnauthorizedClientId) && (UnauthorizedClientId == "*" || clientId == UnauthorizedClientId)) ||
                (!string.IsNullOrEmpty(UnauthorizedSecret) && secret == UnauthorizedSecret))
                return new HttpResponseMessage((HttpStatusCode)401) { Content = new StringContent("{\"error\":\"unauthorized_client\",\"error_description\":\"Unauthorized\"}") };
            string errBody = TokenErrorBody ?? "{\"error\":\"invalid_client\",\"error_description\":\"The provided client secret is invalid.\"}";
            return new HttpResponseMessage((HttpStatusCode)TokenErrorCode) { Content = new StringContent(errBody) };
        }
        string userAgent = string.Join(" ", request.Headers.GetValues("User-Agent"));
        bool hub = userAgent.StartsWith("antigravity/hub", StringComparison.Ordinal);
        string expectedToken = string.IsNullOrEmpty(RequireToken) ? "synthetic" : RequireToken;
        if (request.Headers.Authorization == null || request.Headers.Authorization.Parameter != expectedToken)
            return new HttpResponseMessage(HttpStatusCode.Unauthorized) { Content = new StringContent("{}") };
        if (request.RequestUri.Host == "daily-cloudcode-pa.googleapis.com") {
            System.Collections.Generic.IEnumerable<string> trackValues;
            LastAccountTrack = request.Headers.TryGetValues("X-Aicode-Account-Track", out trackValues)
                ? string.Join(",", trackValues)
                : null;
        }
        CorrectRequests &= hub && request.Method == HttpMethod.Post &&
            request.RequestUri.Host == "daily-cloudcode-pa.googleapis.com" &&
            (ExpectedUserAgent == null || userAgent == ExpectedUserAgent);
        if (route == "/v1internal:retrieveUserQuotaSummary") {
            if (!string.IsNullOrEmpty(RequireAccountTrack) && LastAccountTrack != RequireAccountTrack)
                return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("{\"groups\":[{\"buckets\":[{\"bucketId\":\"gemini-4-neon-high\",\"remainingFraction\":1}]}]}") };
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(hub && HubQuota != null ? HubQuota : Quota) };
        }
        if (route == "/v1internal:loadCodeAssist")
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(Plan) };
        if (route == "/v1internal:fetchAvailableModels") {
            ModelsCalls++;
            ProjectIncluded = body.Contains("\"project\":\"synthetic-project\"");
            if (ModelsDelay > 0) await Task.Delay(ModelsDelay, cancellation).ConfigureAwait(false);
            return new HttpResponseMessage((HttpStatusCode)ModelsCode) { Content = new StringContent(Models) };
        }
        throw new HttpRequestException("unexpected synthetic route");
    }
}
'@
function Check([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw ('Antigravity 額度測試失敗：' + $Message) }
}
function New-TestReply([string]$Summary, [string]$Models = '', [string]$ModelsStatus = '') {
    [pscustomobject]@{
        Status='OK'; Json=$Summary; ModelsJson=$Models; ModelsStatus=$ModelsStatus
        PlanJson='{"paidTier":{"id":"g1-pro-tier"}}'; ReceivedAt=[DateTimeOffset]::UtcNow
    }
}
function Fetch-Test($Handler, $Cancel, [string]$BinaryPath = '') {
    [AntigravitySwitcher.QuotaClient]::Fetch('synthetic', '', $BinaryPath, $Cancel.Token, $Handler).GetAwaiter().GetResult()
}
$now = [DateTimeOffset]::UtcNow
$soon = $now.AddHours(2).ToString('o')
$later = $now.AddHours(4).ToString('o')
$weekly = $now.AddDays(3).ToString('o')
$summary = @{ groups=@(@{ buckets=@(
    @{ bucketId='3p-5h'; remainingFraction=0.8; resetTime=$soon },
    @{ bucketId='3p-weekly'; remainingFraction=0.6; resetTime=$weekly }
) }) }
$summaryJson = $summary | ConvertTo-Json -Depth 6 -Compress
$models = @{
    models=@{
        'gemini-flash'=@{ displayName='Gemini Flash'; quotaInfo=@{ remainingFraction=0.9; resetTime=$soon } }
        'gemini-tiered'=@{ quotaInfo=@{ remainingFraction=0.3; resetTime=$later } }
        'gemini-image'=@{ displayName='Gemini Image'; quotaInfo=@{ remainingFraction=0.0 } }
        'gemini-4-argon-low'=@{ displayName='Gemini 4 Argon (Low)'; quotaInfo=@{ remainingFraction=0.2; resetTime=$later } }
        'gemini-4-argon-high'=@{ displayName='Gemini 4 Argon (High)'; quotaInfo=@{ remainingFraction=0.7; resetTime=$soon } }
        'claude-sonnet'=@{ displayName='Claude Sonnet'; quotaInfo=@{ remainingFraction=0.1; resetTime=$later } }
    }
    tieredModelIds=@{ flashLite=@('gemini-flash'); flash=@('gemini-tiered'); pro=@('gemini-tiered','gemini-4-argon-low') }
}
$modelsJson = $models | ConvertTo-Json -Depth 6 -Compress
$cancel = New-Object Threading.CancellationTokenSource
$versionSandbox = Join-Path ([IO.Path]::GetTempPath()) ('AGQuotaClientTest-' + [guid]::NewGuid().ToString('N'))
$form = New-Object Windows.Forms.Form
$agList = New-Object Windows.Forms.ListView
try {
    $handler = New-Object AGQuotaTestHandler
    $handler.Quota = $summaryJson; $handler.Models = $modelsJson
    $reply = Fetch-Test $handler $cancel
    $quota = ConvertFrom-AGQuotaReply $reply
    $laterLocal = ([DateTimeOffset]::Parse($later)).ToLocalTime()
    $soonLocal = ([DateTimeOffset]::Parse($soon)).ToLocalTime()
    $laterText = if ($laterLocal.Date -eq [DateTime]::Today) { $laterLocal.ToString('HH:mm') } else { $laterLocal.ToString('MM/dd HH:mm') }
    $soonText = if ($soonLocal.Date -eq [DateTime]::Today) { $soonLocal.ToString('HH:mm') } else { $soonLocal.ToString('MM/dd HH:mm') }
    Check ($handler.ModelsCalls -eq 1 -and $handler.CorrectRequests -and $handler.ProjectIncluded) 'Gemini 缺漏時以相同帳號與官方專案查詢模型額度'
    Check ($quota.FiveHour -match '^G\* 30% \(' -and $quota.FiveHour -match ' / C 80% \(' -and $quota.FiveHour -notmatch ' / A' -and $quota.FiveHourRemaining -eq 30) '僅顯示 Gemini 與 Claude/GPT，不納入 Argon 模型並忽略 Argon 額度'
    Check ($quota.FiveHour.Contains('G* 30% (' + $laterText + ')') -and $quota.FiveHour.Contains('C 80% (' + $soonText + ')')) '每種額度的重置時間對應自己的來源，採最低額度模型的時間'
    Check ($quota.Weekly -like 'G 未提供 / C 60% (*)' -and $quota.WeeklyRemaining -eq 60) '模型額度不推算每週額度'
    Check ($quota.Plan -eq 'Pro' -and $quota.Status -eq '已更新／部分額度') '方案與部分額度狀態'
    Check ($quota.Detail.Contains('回應未標示週期') -and $quota.Detail.Contains('Gemini Flash') -and $quota.Detail.Contains('gemini-tiered') -and !$quota.Detail.Contains('Argon')) '保留雙模型組的比例、來源與重置明細且不含 Argon'

    $models.models.'gemini-tiered'.quotaInfo.remainingFraction = 0.0
    $quota = ConvertFrom-AGQuotaReply (New-TestReply $summaryJson ($models | ConvertTo-Json -Depth 6 -Compress))
    Check ($quota.FiveHour -match '^G\* 0%' -and $quota.FiveHourRemaining -eq 0) '明確回傳零額度不可被當成缺漏'
    $models.models.'gemini-tiered'.quotaInfo.Remove('remainingFraction')
    $models.models.'gemini-flash'.quotaInfo.remainingFraction = 1.5
    $quota = ConvertFrom-AGQuotaReply (New-TestReply $summaryJson ($models | ConvertTo-Json -Depth 6 -Compress))
    Check ($quota.FiveHour -like 'G 未提供 / C 80%*' -and $quota.FiveHour -notmatch 'G\*') '無效 Gemini 比例不以 Argon 額度補值'

    $handler = New-Object AGQuotaTestHandler
    $handler.Quota = $summaryJson; $handler.ModelsCode = 429
    $quota = ConvertFrom-AGQuotaReply (Fetch-Test $handler $cancel)
    Check ($quota.FiveHour -like 'G 未提供 / C 80%*' -and $quota.Detail.Contains('HTTP 429')) '模型查詢失敗保留原摘要，缺漏不補值'
    $quota = ConvertFrom-AGQuotaReply (New-TestReply $summaryJson '{invalid')
    Check ($quota.Status -eq '已更新／部分額度' -and $quota.Weekly -like 'G 未提供 / C 60%*') '模型回應損壞不影響原摘要'

    $geminiOnlySummary = @{ groups=@(@{ buckets=@(
        @{ bucketId='gemini-5h'; remainingFraction=0.5; resetTime=$soon },
        @{ bucketId='gemini-weekly'; remainingFraction=0.4; resetTime=$weekly }
    ) }) } | ConvertTo-Json -Depth 6 -Compress
    $handler = New-Object AGQuotaTestHandler
    $handler.Quota = $geminiOnlySummary; $handler.Models = $modelsJson
    $quota = ConvertFrom-AGQuotaReply (Fetch-Test $handler $cancel)
    Check ($handler.ModelsCalls -eq 1 -and $quota.FiveHour -match '^G 50%.* / C\* 10% \(' -and $quota.FiveHourRemaining -eq 10) 'Claude/GPT 缺漏時仍以模型額度補充'

    $fullBuckets = @(
        @{ bucketId='gemini-5h'; remainingFraction=0.5; resetTime=$soon },
        @{ bucketId='gemini-weekly'; remainingFraction=0.4; resetTime=$weekly },
        @{ bucketId='3p-5h'; remainingFraction=0.8; resetTime=$soon },
        @{ bucketId='3p-weekly'; remainingFraction=0.6; resetTime=$weekly }
    )
    $full = @{ buckets=$fullBuckets } | ConvertTo-Json -Depth 5 -Compress
    $handler = New-Object AGQuotaTestHandler
    $handler.Quota = $full; $handler.Models = $modelsJson
    $quota = ConvertFrom-AGQuotaReply (Fetch-Test $handler $cancel)
    Check ($handler.ModelsCalls -eq 0 -and $quota.Status -eq '已更新' -and $quota.FiveHour -match '^G 50%.* / C 80%.*' -and $quota.FiveHour -notmatch ' / A' -and $quota.Weekly -match '^G 40%.* / C 60%.*') '完整摘要不再查詢模型清單，僅顯示 Gemini 與 Claude/GPT'

    [IO.Directory]::CreateDirectory((Join-Path $versionSandbox 'resources\bin')) | Out-Null
    $fixtureApp = Join-Path $versionSandbox 'Antigravity.exe'
    Add-Type -TypeDefinition '[assembly: System.Reflection.AssemblyFileVersion("9.8.7.6")] public sealed class AGQuotaVersionFixture { public static void Main() {} }' -OutputAssembly $fixtureApp -OutputType ConsoleApplication
    $handler = New-Object AGQuotaTestHandler
    $handler.Quota = $full; $handler.Models = $modelsJson
    $architecture = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } elseif ([Environment]::Is64BitOperatingSystem) { 'amd64' } else { '386' }
    $handler.ExpectedUserAgent = 'antigravity/hub/9.8.7.6 windows/' + $architecture
    $handler.HubQuota = @{ buckets=$fullBuckets + @(@{ bucketId='gemini-argon-wtu-weekly'; window='weekly'; remainingFraction=0.0; resetTime=$weekly }) } | ConvertTo-Json -Depth 5 -Compress
    $quota = ConvertFrom-AGQuotaReply (Fetch-Test $handler $cancel (Join-Path $versionSandbox 'resources\bin\language_server.exe'))
    Check ($handler.CorrectRequests -and $handler.ModelsCalls -eq 0) '摘要與方案請求使用已安裝版本及 Windows 平台，完整摘要不重複查詢模型'
    Check ($quota.Status -eq '已更新' -and $quota.FiveHour -notmatch 'A ' -and $quota.Weekly -notmatch 'A ' -and $quota.WeeklyRemaining -eq 40 -and !$quota.Detail.Contains('Argon')) '忽略服務回傳的 Argon bucket，不顯示亦不影響剩餘額度'

    $six = @{ buckets=$fullBuckets + @(
        @{ bucketId='argon-5h'; remainingFraction=0.0; resetTime=$later },
        @{ bucketId='argon-weekly'; remainingFraction=0.0; resetTime=$weekly }
    ) } | ConvertTo-Json -Depth 5 -Compress
    $quota = ConvertFrom-AGQuotaReply (New-TestReply $six $modelsJson)
    Check ($quota.Status -eq '已更新' -and $quota.FiveHourRemaining -eq 50 -and $quota.WeeklyRemaining -eq 40 -and $quota.FiveHour -notmatch 'A ' -and $quota.Weekly -notmatch 'A ') '忽略合成 argon-5h／argon-weekly bucket'

    $argonOnly = '{"models":{"gemini-4-argon":{"displayName":"Gemini 4 Argon","quotaInfo":{"remainingFraction":0}}}}'
    $quota = ConvertFrom-AGQuotaReply (New-TestReply '{}' $argonOnly)
    Check ($quota.Status -eq '格式不支援' -and $null -eq $quota.FiveHourRemaining) '只有 Argon 模型時不視為有效 Gemini／Claude 額度'

    $cancelModel = New-Object Threading.CancellationTokenSource
    try {
        $handler = New-Object AGQuotaTestHandler
        $handler.Quota = $summaryJson; $handler.ModelsDelay = 1000
        $cancelModel.CancelAfter(50)
        $reply = Fetch-Test $handler $cancelModel
        Check ($reply.Status -eq 'OK' -and $reply.ModelsStatus -eq 'Canceled') '模型查詢取消保留已取得摘要'
    } finally { $cancelModel.Dispose() }

    foreach ($key in @('B','A')) {
        $item = New-Object Windows.Forms.ListViewItem($key); $item.Name = $key
        1..6 | ForEach-Object { [void]$item.SubItems.Add('waiting') }
        [void]$agList.Items.Add($item)
    }
    $handler = New-Object AGQuotaTestHandler; $handler.Quota = $full; $handler.Models = $modelsJson
    $jobCancel = New-Object Threading.CancellationTokenSource
    $task = [AntigravitySwitcher.QuotaClient]::Fetch('synthetic','', '', $jobCancel.Token, $handler)
    $null = $task.GetAwaiter().GetResult()
    $script:AGQuotaJobs = @([pscustomobject]@{ Key='A'; Generation=0; Cancellation=$jobCancel; Task=$task })
    Update-AGQuotaResults
    $expectedStatus = '已更新 ' + $task.Result.ReceivedAt.ToLocalTime().ToString('HH:mm:ss')
    Check ($agList.Items['A'].SubItems[1].Text -eq 'Pro' -and $agList.Items['A'].SubItems[2].Text -match '^G 50%.* / C 80%.*' -and $agList.Items['A'].SubItems[5].Text -eq $expectedStatus -and $agList.Items['B'].SubItems[1].Text -eq 'waiting') '依帳號 Key 更新正確的方案、雙組額度及回應時間'
    $staleCancel = New-Object Threading.CancellationTokenSource
    $script:AGQuotaJobs = @([pscustomobject]@{ Key='B'; Generation=-1; Cancellation=$staleCancel; Task=$task })
    Update-AGQuotaResults
    Check ($agList.Items['B'].SubItems[1].Text -eq 'waiting') '忽略上一輪過期查詢結果'

    $quota = ConvertFrom-AGQuotaReply (New-TestReply '{}' '{}')
    Check ($quota.Status -eq '格式不支援' -and $null -eq $quota.FiveHourRemaining) '完全無額度時維持未知狀態'

    $secretPrefix = 'GOCSPX-'
    $secret1 = $secretPrefix + 'synthetic_first-'.PadRight(28, '0')
    $secret2 = $secretPrefix + 'synthetic-second_'.PadRight(28, '1')
    $secret3 = $secretPrefix + 'synthetic_third-'.PadRight(28, '2')
    $boundaryBin = Join-Path $versionSandbox 'resources\bin\language_server_multi.exe'
    $binBytes = New-Object byte[] (70000)
    for ($i = 0; $i -lt $binBytes.Length; $i++) { $binBytes[$i] = 0x20 }
    [Text.Encoding]::ASCII.GetBytes($secret1).CopyTo($binBytes, 1024)
    # 刻意跨越 65536-byte chunk 邊界
    [Text.Encoding]::ASCII.GetBytes($secret2).CopyTo($binBytes, 65520)
    [Text.Encoding]::ASCII.GetBytes($secret3).CopyTo($binBytes, 68000)
    [IO.File]::WriteAllBytes($boundaryBin, $binBytes)

    $handler = New-Object AGQuotaTestHandler
    $handler.Quota = $full; $handler.RequireToken = 'refreshed-token'; $handler.ValidSecret = $secret3
    $reply = [AntigravitySwitcher.QuotaClient]::Fetch('expired-token', 'synthetic-refresh', $boundaryBin, $cancel.Token, $handler).GetAwaiter().GetResult()
    $quota = ConvertFrom-AGQuotaReply $reply
    Check ($reply.Status -eq 'OK' -and $quota.Status -eq '已更新' -and $handler.TokenCalls -eq 3 -and $handler.CorrectRequests) '多組候選含跨 chunk 邊界與 _/- 字元可自動遞補至正確密鑰'

    $handler2 = New-Object AGQuotaTestHandler
    $handler2.Quota = $full; $handler2.RequireToken = 'refreshed-token'; $handler2.ValidSecret = $secret3
    $reply2 = [AntigravitySwitcher.QuotaClient]::Fetch('expired-token', 'synthetic-refresh', $boundaryBin, $cancel.Token, $handler2).GetAwaiter().GetResult()
    Check ($reply2.Status -eq 'OK' -and $handler2.TokenCalls -eq 1 -and $handler2.CorrectRequests) '已驗證密鑰命中進程內快取後優先使用，只需一次 refresh'

    $grantBin = Join-Path $versionSandbox 'resources\bin\language_server_grant.exe'
    $grantBytes = [Text.Encoding]::ASCII.GetBytes(($secret1 + ' ' + $secret2 + ' ' + $secret3))
    [IO.File]::WriteAllBytes($grantBin, $grantBytes)
    $handlerGrant = New-Object AGQuotaTestHandler
    $handlerGrant.Quota = $full; $handlerGrant.RequireToken = 'refreshed-token'; $handlerGrant.InvalidGrantSecret = $secret2
    $replyGrant = [AntigravitySwitcher.QuotaClient]::Fetch('expired-token', 'synthetic-refresh', $grantBin, $cancel.Token, $handlerGrant).GetAwaiter().GetResult()
    $quotaGrant = ConvertFrom-AGQuotaReply $replyGrant
    Check ($replyGrant.Status -eq 'Refresh HTTP 400' -and $handlerGrant.TokenCalls -eq 2 -and $quotaGrant.Status -eq '需重新授權') '遇到 invalid_grant 立即停止重試其他候選並提示需重新授權'

    $allBadBin = Join-Path $versionSandbox 'resources\bin\language_server_bad.exe'
    [IO.File]::WriteAllBytes($allBadBin, $grantBytes)
    $handlerBad = New-Object AGQuotaTestHandler
    $handlerBad.Quota = $full; $handlerBad.RequireToken = 'refreshed-token'
    $replyBad = [AntigravitySwitcher.QuotaClient]::Fetch('expired-token', 'synthetic-refresh', $allBadBin, $cancel.Token, $handlerBad).GetAwaiter().GetResult()
    $quotaBad = ConvertFrom-AGQuotaReply $replyBad
    Check ($replyBad.Status -eq 'ClientUnavailable' -and $handlerBad.TokenCalls -eq 3 -and $quotaBad.Status -eq '查詢設定不可用') '全部候選皆回傳 invalid_client 時回傳 ClientUnavailable'

    $altClientId = '0-fixture.apps.googleusercontent.com'
    $dualBin = Join-Path $versionSandbox 'resources\bin\language_server_dual.exe'
    $dualBytes = New-Object byte[] (70000)
    for ($i = 0; $i -lt $dualBytes.Length; $i++) { $dualBytes[$i] = 0x20 }
    [Text.Encoding]::ASCII.GetBytes($altClientId).CopyTo($dualBytes, 65500)
    [Text.Encoding]::ASCII.GetBytes($secret1).CopyTo($dualBytes, 1000)
    [Text.Encoding]::ASCII.GetBytes($secret2).CopyTo($dualBytes, 2000)
    [Text.Encoding]::ASCII.GetBytes($secret3).CopyTo($dualBytes, 3000)
    [IO.File]::WriteAllBytes($dualBin, $dualBytes)

    # 1. 統一槽優先使用 UnifiedClientId、帶 X-Aicode-Account-Track: consumer 呼叫 daily-cloudcode-pa
    $hUnified1 = New-Object AGQuotaTestHandler
    $hUnified1.Quota = $full; $hUnified1.RequireToken = 'refreshed-token'
    $hUnified1.RequireAccountTrack = 'consumer'
    $hUnified1.ValidClientId = $unifiedClientId; $hUnified1.ValidSecret = $secret2
    $rUnified1 = [AntigravitySwitcher.QuotaClient]::Fetch('expired-token', 'synthetic-refresh', $true, $dualBin, $cancel.Token, $hUnified1).GetAwaiter().GetResult()
    $qUnified1 = ConvertFrom-AGQuotaReply $rUnified1
    Check ($rUnified1.Status -eq 'OK' -and $hUnified1.FirstClientId -eq $unifiedClientId -and $hUnified1.TokenCalls -eq 2 -and $hUnified1.LastAccountTrack -eq 'consumer' -and $hUnified1.ModelsCalls -eq 0 -and $hUnified1.CorrectRequests) '統一槽帶 X-Aicode-Account-Track: consumer 呼叫 daily-cloudcode-pa 且不補查模型'
    Check ($qUnified1.Plan -eq 'Pro' -and $qUnified1.Status -eq '已更新' -and $qUnified1.FiveHour -match '^G 50%.* / C 80%' -and $qUnified1.Weekly -match '^G 40%.* / C 60%') '統一槽正確解析真實雙組額度與 Pro 方案'

    $hUnified2 = New-Object AGQuotaTestHandler
    $hUnified2.Quota = $full; $hUnified2.RequireToken = 'refreshed-token'
    $hUnified2.RequireAccountTrack = 'consumer'
    $hUnified2.ValidClientId = $unifiedClientId; $hUnified2.ValidSecret = $secret2
    $rUnified2 = [AntigravitySwitcher.QuotaClient]::Fetch('expired-token', 'synthetic-refresh', $true, $dualBin, $cancel.Token, $hUnified2).GetAwaiter().GetResult()
    Check ($rUnified2.Status -eq 'OK' -and $hUnified2.FirstClientId -eq $unifiedClientId -and $hUnified2.TokenCalls -eq 1 -and $hUnified2.LastAccountTrack -eq 'consumer') '統一槽第二次刷新命中獨立快取只需一次請求'

    # 2. 舊槽與統一槽快取互不覆蓋，且舊槽不帶 X-Aicode-Account-Track
    $hLegacy1 = New-Object AGQuotaTestHandler
    $hLegacy1.Quota = $full; $hLegacy1.RequireToken = 'refreshed-token'
    $hLegacy1.ValidClientId = $legacyClientId; $hLegacy1.ValidSecret = $secret3
    $rLegacy1 = [AntigravitySwitcher.QuotaClient]::Fetch('expired-token', 'synthetic-refresh', $false, $dualBin, $cancel.Token, $hLegacy1).GetAwaiter().GetResult()
    Check ($rLegacy1.Status -eq 'OK' -and $hLegacy1.FirstClientId -eq $legacyClientId -and $hLegacy1.TokenCalls -eq 3 -and $null -eq $hLegacy1.LastAccountTrack) '舊槽優先使用 LegacyClientId 且不帶 X-Aicode-Account-Track'

    $hLegacy2 = New-Object AGQuotaTestHandler
    $hLegacy2.Quota = $full; $hLegacy2.RequireToken = 'refreshed-token'
    $hLegacy2.ValidClientId = $legacyClientId; $hLegacy2.ValidSecret = $secret3
    $rLegacy2 = [AntigravitySwitcher.QuotaClient]::Fetch('expired-token', 'synthetic-refresh', $false, $dualBin, $cancel.Token, $hLegacy2).GetAwaiter().GetResult()
    Check ($rLegacy2.Status -eq 'OK' -and $hLegacy2.FirstClientId -eq $legacyClientId -and $hLegacy2.TokenCalls -eq 1 -and $null -eq $hLegacy2.LastAccountTrack) '舊槽命中自己的快取只需一次請求'

    $hUnified3 = New-Object AGQuotaTestHandler
    $hUnified3.Quota = $full; $hUnified3.RequireToken = 'refreshed-token'
    $hUnified3.RequireAccountTrack = 'consumer'
    $hUnified3.ValidClientId = $unifiedClientId; $hUnified3.ValidSecret = $secret2
    $rUnified3 = [AntigravitySwitcher.QuotaClient]::Fetch('expired-token', 'synthetic-refresh', $true, $dualBin, $cancel.Token, $hUnified3).GetAwaiter().GetResult()
    Check ($rUnified3.Status -eq 'OK' -and $hUnified3.FirstClientId -eq $unifiedClientId -and $hUnified3.TokenCalls -eq 1 -and $hUnified3.LastAccountTrack -eq 'consumer') '舊槽刷新不會覆蓋統一槽已驗證快取'

    # 3. 預設 ClientId 回傳 unauthorized_client 時自動遞補二進位掃描到的 ClientId (含跨 chunk 邊界)
    $altBin = Join-Path $versionSandbox 'resources\bin\language_server_alt.exe'
    [IO.File]::WriteAllBytes($altBin, $dualBytes)
    $hAlt = New-Object AGQuotaTestHandler
    $hAlt.Quota = $full; $hAlt.RequireToken = 'refreshed-token'
    $hAlt.UnauthorizedClientId = $legacyClientId
    $hAlt.ValidClientId = $altClientId; $hAlt.ValidSecret = $secret2
    $rAlt = [AntigravitySwitcher.QuotaClient]::Fetch('expired-token', 'synthetic-refresh', $false, $altBin, $cancel.Token, $hAlt).GetAwaiter().GetResult()
    Check ($rAlt.Status -eq 'OK' -and $hAlt.FirstClientId -eq $legacyClientId -and $hAlt.TokenCalls -eq 3) '遇到 unauthorized_client 自動遞補至跨邊界掃描的 ClientId'

    # 4. 所有候選 ClientId 皆回傳 unauthorized_client 時回傳 Refresh HTTP 401（需重新授權）
    $hAllUnauth = New-Object AGQuotaTestHandler
    $hAllUnauth.Quota = $full; $hAllUnauth.RequireToken = 'refreshed-token'
    $hAllUnauth.UnauthorizedClientId = '*'
    $rAllUnauth = [AntigravitySwitcher.QuotaClient]::Fetch('expired-token', 'synthetic-refresh', $false, $altBin, $cancel.Token, $hAllUnauth).GetAwaiter().GetResult()
    $qAllUnauth = ConvertFrom-AGQuotaReply $rAllUnauth
    Check ($rAllUnauth.Status -eq 'Refresh HTTP 401' -and $qAllUnauth.Status -eq '需重新授權') '全部候選皆回傳 unauthorized_client 時回傳 Refresh HTTP 401（需重新授權）'

    Invoke-AGQuotaSelfTest
    'PASS: Antigravity 雙組額度、Argon 停用與排除、重置時間、來源隔離、缺漏與零額度、非同步欄位更新、多組密鑰遞補快取及取消。全程合成資料與模擬 HTTP。'
} finally {
    $cancel.Dispose()
    $form.Dispose(); $agList.Dispose()
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if ((Test-Path -LiteralPath $versionSandbox) -and [IO.Path]::GetFullPath($versionSandbox).StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and (Split-Path $versionSandbox -Leaf) -like 'AGQuotaClientTest-*') {
        Remove-Item -LiteralPath $versionSandbox -Recurse -Force
    }
}
