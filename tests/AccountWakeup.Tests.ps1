$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, System.Security

$sourceRoot = Join-Path (Split-Path $PSScriptRoot -Parent) 'src'
$mainSource = [IO.File]::ReadAllText((Join-Path $sourceRoot 'CodexAccountSwitcher.ps1'))
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseInput($mainSource, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw '主程式語法錯誤' }
foreach ($statement in $ast.EndBlock.Statements) {
    if ($statement -is [Management.Automation.Language.FunctionDefinitionAst]) {
        . ([scriptblock]::Create($statement.Extent.Text))
    }
}

$sandbox = Join-Path ([IO.Path]::GetTempPath()) ('AccountWakeupTest-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($sandbox) | Out-Null
$script:Utf8 = New-Object Text.UTF8Encoding($true)
$script:StorePath = Join-Path $sandbox 'backups'
$script:CodexPath = Join-Path $sandbox 'codex'
$script:AuthPath = Join-Path $script:CodexPath 'auth.json'
$script:LogPath = Join-Path $script:StorePath 'switcher.log'
$script:QuotaJobs = @(); $script:AGQuotaJobs = @(); $script:WakeupJobs = @()
$script:QuotaGeneration = 0; $script:AGQuotaGeneration = 0
$PreviewPath = $null
$isPreviewMode = $false
$IsolatedAntigravityTestPath = $null

. (Join-Path $sourceRoot 'AntigravityCredential.ps1')
. (Join-Path $sourceRoot 'AntigravityQuota.ps1')
. (Join-Path $sourceRoot 'WebDashboard.ps1')
. (Join-Path $sourceRoot 'GuildView.ps1')
. (Join-Path $sourceRoot 'CodexBilling.ps1')
. (Join-Path $sourceRoot 'AccountWakeup.ps1')
function Get-ApplicationIcon { return $null }

Initialize-AGCredential
Initialize-AGQuotaClient
Initialize-AccountWakeupClient

Add-Type -ReferencedAssemblies System.Net.Http -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;

public sealed class AGWakeupTestHandler : HttpMessageHandler {
    public string Plan = "{\"paidTier\":{\"id\":\"g1-pro-tier\"},\"cloudaicompanionProject\":\"synth-proj\"}";
    public string Models = "{\"models\":{\"gemini-3.5-flash-lite\":{\"displayName\":\"Gemini Flash Lite\"},\"gemini-3.8-flash\":{\"displayName\":\"Gemini Flash\"},\"gemini-4-argon\":{\"displayName\":\"Gemini 4 Argon\"},\"gemini-disabled-test-disabled\":{\"displayName\":\"Disabled\"},\"claude-sonnet-5-5\":{\"displayName\":\"Claude Sonnet 5.5\"}},\"tieredModelIds\":{\"flashLite\":[\"gemini-3.5-flash-lite\"],\"flash\":[\"gemini-3.8-flash\"]}}";
    public int GenStatus = 200;
    public int ModelsCalls;
    public int GenCalls;
    public int TokenCalls;
    public string LastGenBody;
    public string LastAccountTrack;
    public string LastUserAgent;
    public string RequireToken;
    public string ValidSecret;
    public string GenErrorBody = "{\"error\":\"sensitive-wakeup-body\"}";

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct) {
        string route = request.RequestUri.AbsolutePath;
        string body = request.Content != null ? await request.Content.ReadAsStringAsync().ConfigureAwait(false) : "";
        if (request.RequestUri.Host == "oauth2.googleapis.com" && route == "/token") {
            TokenCalls++;
            if (!string.IsNullOrEmpty(ValidSecret) && body.Contains(Uri.EscapeDataString(ValidSecret))) {
                return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("{\"access_token\":\"fresh-ag-tok\"}") };
            }
            return new HttpResponseMessage(HttpStatusCode.Unauthorized) { Content = new StringContent("{\"error\":\"invalid_client\"}") };
        }
        IEnumerable<string> uaVals;
        if (request.Headers.TryGetValues("User-Agent", out uaVals)) LastUserAgent = string.Join(" ", uaVals);
        IEnumerable<string> trackVals;
        LastAccountTrack = request.Headers.TryGetValues("X-Aicode-Account-Track", out trackVals) ? string.Join(",", trackVals) : null;
        if (!string.IsNullOrEmpty(RequireToken) && (request.Headers.Authorization == null || request.Headers.Authorization.Parameter != RequireToken)) {
            return new HttpResponseMessage(HttpStatusCode.Unauthorized) { Content = new StringContent("{\"error\":\"expired\"}") };
        }
        if (route == "/v1internal:loadCodeAssist") {
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(Plan) };
        }
        if (route == "/v1internal:fetchAvailableModels") {
            ModelsCalls++;
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(Models) };
        }
        if (route == "/v1internal:generateContent") {
            GenCalls++;
            LastGenBody = body;
            return new HttpResponseMessage((HttpStatusCode)GenStatus) {
                Content = new StringContent(GenStatus == 200 ? "{\"candidates\":[]}" : GenErrorBody)
            };
        }
        throw new HttpRequestException("unexpected route: " + route);
    }
}
'@

function Check([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw ('AccountWakeup 測試失敗：' + $Message) }
}

function New-FakeCodexAuth([string]$Id, [string]$AccessToken) {
    $claims = @{ sub = $Id; email = ($Id + '@example.invalid') } | ConvertTo-Json -Compress
    $jwt = 'test.' + [Convert]::ToBase64String($script:Utf8.GetBytes($claims)).TrimEnd('=').Replace('+', '-').Replace('/', '_') + '.test'
    return ,$script:Utf8.GetBytes((@{
        auth_mode = 'chatgpt'
        tokens = @{
            id_token = $jwt
            account_id = ('ws-' + $Id)
            access_token = $AccessToken
            refresh_token = ('rt-' + $Id)
        }
    } | ConvertTo-Json -Depth 4 -Compress))
}

$form = $null
$quotaTimer = $null
$appIcon = $null
$script:AppIconBig = $null

try {
    # 1. Preference persistence & GuildView preservation
    $defaults = Get-WakeupModelSettings
    Check ($defaults.CodexModel -eq 'gpt-6-luna' -and $defaults.AntigravityModel -eq 'gemini-helium-low') '預設模型為 gpt-6-luna 與 gemini-helium-low'

    $null = Save-WakeupModelSettings 'gpt-5.6-luna' 'claude-sonnet-5-5' @('gemini-3.5-flash-lite', 'claude-sonnet-5-5')
    $savedPref = Get-WakeupModelSettings
    Check ($savedPref.CodexModel -eq 'gpt-5.6-luna' -and $savedPref.AntigravityModel -eq 'claude-sonnet-5-5' -and $savedPref.AntigravityModelCache.Count -eq 2) '模型設定正確持久化至 ui-pref.json'

    $guildPref = Get-UiPreference
    $guildPref.ViewMode = 'Guild'
    Set-UiPreference $guildPref
    $afterGuildSave = Get-WakeupModelSettings
    Check ($afterGuildSave.CodexModel -eq 'gpt-5.6-luna' -and $afterGuildSave.AntigravityModel -eq 'claude-sonnet-5-5') 'Guild 偏好寫回保留發送模型設定'

    $rejected = $false
    try { $null = Save-WakeupModelSettings 'bad model"name' '' } catch { $rejected = $true }
    Check $rejected '拒絕包含空白或引號的無效模型名稱'

    $null = Save-WakeupModelSettings '' $script:AutoAntigravityModelLabel
    $resetPref = Get-WakeupModelSettings
    Check ($resetPref.CodexModel -eq 'gpt-6-luna' -and $resetPref.AntigravityModel -eq 'gemini-helium-low') '空字串與舊自動標籤重設為預設值 gemini-helium-low'

    # Legacy empty AntigravityWakeupModel in ui-pref.json falls back to gemini-helium-low
    $legacyPrefPath = Join-Path $script:StorePath 'ui-pref.json'
    [IO.File]::WriteAllText($legacyPrefPath, '{"ViewMode":"Classic","AntigravityWakeupModel":""}', $script:Utf8)
    Check ((Get-WakeupModelSettings).AntigravityModel -eq 'gemini-helium-low') '舊版空白 AntigravityWakeupModel 自動轉為 gemini-helium-low'

    # 2. Codex models_cache.json parsing & fallback
    [IO.Directory]::CreateDirectory($script:CodexPath) | Out-Null
    $codexCache = @{
        models = @(
            @{ slug = 'gpt-6.3-astra'; visibility = 'list'; priority = 1 },
            @{ slug = 'gpt-reserve'; visibility = 'hide'; priority = 2 },
            @{ slug = 'gpt-6-luna'; visibility = 'list'; priority = 9 },
            @{ slug = 'gpt-5.6-luna'; visibility = 'list'; priority = 12 }
        )
    } | ConvertTo-Json -Depth 4
    [IO.File]::WriteAllText((Join-Path $script:CodexPath 'models_cache.json'), $codexCache, (New-Object Text.UTF8Encoding($false)))
    $codexModels = @(Get-CodexAvailableModels $script:CodexPath)
    Check ($codexModels[0] -eq 'gpt-6-luna' -and $codexModels -contains 'gpt-6.3-astra' -and $codexModels -notcontains 'gpt-reserve') '解析 models_cache.json 過濾 hide 並優先放置 gpt-6-luna'
    $missingModels = @(Get-CodexAvailableModels (Join-Path $sandbox 'nonexistent-codex'))
    Check ($missingModels -contains 'gpt-6-luna' -and $missingModels -contains 'gpt-5.6-luna') '缺少 models_cache.json 時回退預設清單'

    # 3. Antigravity model parsing
    $sampleAgModels = '{"models":{"gemini-3.5-flash-lite":{"displayName":"Gemini Flash Lite"},"gemini-3.8-flash":{"displayName":"Gemini Flash"},"gemini-4-argon":{"displayName":"Gemini 4 Argon"},"gemini-image":{"displayName":"Gemini Image"},"gemini-old-disabled":{"displayName":"Old"},"gemini-off":{"disabled":true},"claude-sonnet-5-5":{"displayName":"Claude Sonnet 5.5"}},"tieredModelIds":{"flashLite":["gemini-3.5-flash-lite"],"flash":["gemini-3.8-flash"]}}'
    $parsedAg = @(Get-AntigravityAvailableModelsFromJson $sampleAgModels)
    Check ($parsedAg[0] -eq 'gemini-3.5-flash-lite' -and $parsedAg -contains 'claude-sonnet-5-5' -and $parsedAg -notcontains 'gemini-4-argon' -and $parsedAg -notcontains 'gemini-image' -and $parsedAg -notcontains 'gemini-old-disabled' -and $parsedAg -notcontains 'gemini-off') 'Antigravity 模型解析優先 flashLite 並排除 disabled/argon/image'

    # 4. CodexSwitcher.WakeupClient args + isolated temp execution + cleanup
    $execArgs = [CodexSwitcher.WakeupClient]::BuildExecArguments('C:\Temp\Work\', 'gpt-6-luna')
    foreach ($flag in @('exec', '--ephemeral', '--ignore-user-config', '--ignore-rules', '--no-read-memories', '--no-subagents', '--web-search disabled', '--sandbox read-only', '--skip-git-repo-check', '-m "gpt-6-luna"', '--effort low', '--reasoning-summary none', '--verbosity low', 'hi')) {
        Check ($execArgs.Contains($flag)) "Codex exec 參數包含 $flag"
    }

    $argRejected = $false
    try { $null = [CodexSwitcher.WakeupClient]::BuildExecArguments('C:\Temp\Work', 'bad"model') } catch { $argRejected = $true }
    Check $argRejected 'BuildExecArguments 拒絕無效模型名稱'

    # Run against a synthetic cmd script verifying custom workspaceParentDir, auth writeback & cleanup
    $customWorkBase = Join-Path $sandbox 'custom-wakeup-tmp'
    $mockBat = Join-Path $sandbox 'mock-codex.cmd'
    $probeFile = Join-Path $sandbox 'observed-home.txt'
    $updatedJson = [Text.Encoding]::UTF8.GetString((New-FakeCodexAuth 'wakeup-b' 'rotated-token'))
    $updatedFile = Join-Path $sandbox 'rotated-auth.json'
    [IO.File]::WriteAllText($updatedFile, $updatedJson, (New-Object Text.UTF8Encoding($false)))
    $batContent = "@echo off`r`necho %CODEX_HOME%>`"$probeFile`"`r`ncopy /Y `"$updatedFile`" `"%CODEX_HOME%\auth.json`" >nul`r`nexit /b 0`r`n"
    [IO.File]::WriteAllText($mockBat, $batContent, [Text.Encoding]::ASCII)

    $origAuth = New-FakeCodexAuth 'wakeup-b' 'old-token'
    $cts = New-Object Threading.CancellationTokenSource
    try {
        $reply = [CodexSwitcher.WakeupClient]::SendHi($mockBat, $origAuth, 'gpt-6-luna', $true, $customWorkBase, $cts.Token).GetAwaiter().GetResult()
        Check ($reply.Status -eq 'OK' -and $reply.Model -eq 'gpt-6-luna' -and $null -ne $reply.UpdatedAuthBytes) '模擬 codex exec 成功並擷取更新後憑證'
        $usedHome = ([IO.File]::ReadAllText($probeFile)).Trim()
        Check ($usedHome.StartsWith($customWorkBase, [StringComparison]::OrdinalIgnoreCase) -and !(Test-Path -LiteralPath (Split-Path $usedHome -Parent)) -and !(Test-Path -LiteralPath $customWorkBase)) '隔離 CODEX_HOME 使用指定父目錄且執行後完整刪除'
    } finally { $cts.Dispose() }

    # Non-zero exit classifies safely and scrubs secrets from Diagnostic
    $failBat = Join-Path $sandbox 'mock-codex-fail.cmd'
    [IO.File]::WriteAllText($failBat, "@echo off`r`necho WARNING: skip temp dir 1>&2`r`necho Error: Not logged in Bearer abcdef123456 user@example.invalid 1>&2`r`nexit /b 1`r`n", [Text.Encoding]::ASCII)
    $cts = New-Object Threading.CancellationTokenSource
    try {
        $failReply = [CodexSwitcher.WakeupClient]::SendHi($failBat, $origAuth, 'gpt-6-luna', $false, $customWorkBase, $cts.Token).GetAwaiter().GetResult()
        Check ($failReply.Status -eq 'AuthFailed' -and $failReply.ExitCode -eq 1 -and !$failReply.Diagnostic.Contains('abcdef123456') -and !$failReply.Diagnostic.Contains('user@example.invalid') -and $failReply.Diagnostic.Contains('[redacted]') -and $failReply.Diagnostic.Contains('[email]')) 'Codex exec not logged in 分類為 AuthFailed 且診斷資訊已去識別化'
    } finally { $cts.Dispose() }

    # 5. AntigravitySwitcher.QuotaClient.SendHi & FetchModels
    $cts = New-Object Threading.CancellationTokenSource
    try {
        $h = New-Object AGWakeupTestHandler
        $h.Models = '{"models":{"gemini-3.5-flash-lite":{"displayName":"Gemini Flash Lite"},"gemini-helium-low":{"displayName":"Gemini Helium Low"},"gemini-3.8-flash":{"displayName":"Gemini Flash"}},"tieredModelIds":{"flashLite":["gemini-3.5-flash-lite"],"flash":["gemini-3.8-flash"]}}'
        $agReply = [AntigravitySwitcher.QuotaClient]::SendHi('tok', '', $true, '', '', $cts.Token, $h).GetAwaiter().GetResult()
        Check ($agReply.Status -eq 'OK' -and $agReply.Model -eq 'gemini-helium-low' -and $h.ModelsCalls -eq 1 -and $h.GenCalls -eq 1) 'AG 自動選擇 gemini-helium-low（避開 flash-lite）並呼叫 generateContent'
        Check ($h.LastGenBody.Contains('"model":"gemini-helium-low"') -and $h.LastGenBody.Contains('"project":"synth-proj"') -and $h.LastGenBody.Contains('"text":"hi"') -and $h.LastGenBody.Contains('"maxOutputTokens":16')) 'AG generateContent payload 正確'
        Check ($h.LastAccountTrack -eq 'consumer' -and $h.LastUserAgent.StartsWith('antigravity/hub')) 'AG Unified account track 與 User-Agent 標頭正確'

        $h2 = New-Object AGWakeupTestHandler
        $agReply2 = [AntigravitySwitcher.QuotaClient]::SendHi('tok', '', $false, '', 'claude-sonnet-5-5', $cts.Token, $h2).GetAwaiter().GetResult()
        Check ($agReply2.Status -eq 'OK' -and $agReply2.Model -eq 'claude-sonnet-5-5' -and $h2.ModelsCalls -eq 0 -and $h2.GenCalls -eq 1 -and $h2.LastGenBody.Contains('"model":"claude-sonnet-5-5"')) 'AG 指定模型跳過 fetchAvailableModels 並送出指定模型'

        $h3 = New-Object AGWakeupTestHandler
        $h3.GenStatus = 429
        $agReply3 = [AntigravitySwitcher.QuotaClient]::SendHi('tok', '', $false, '', 'gemini-3.5-flash-lite', $cts.Token, $h3).GetAwaiter().GetResult()
        Check ($agReply3.Status -eq 'HTTP 429' -and (ConvertFrom-WakeupStatus $agReply3.Status) -eq '稍後重試' -and $agReply3.Detail.Contains('Phase=GenerateContent')) 'AG HTTP 429 回傳安全狀態與階段資訊且不洩漏本文'

        # Google JSON error summary sanitization test
        $hErr = New-Object AGWakeupTestHandler
        $hErr.GenStatus = 400
        $hErr.GenErrorBody = '{"error":{"status":"INVALID_ARGUMENT","message":"Bad token Bearer leakedvalue123 for alice@example.invalid"}}'
        $agReplyErr = [AntigravitySwitcher.QuotaClient]::SendHi('tok', '', $false, '', 'gemini-3.5-flash-lite', $cts.Token, $hErr).GetAwaiter().GetResult()
        Check ($agReplyErr.Status -eq 'HTTP 400' -and $agReplyErr.Detail.Contains('GoogleStatus=INVALID_ARGUMENT') -and !$agReplyErr.Detail.Contains('leakedvalue123') -and !$agReplyErr.Detail.Contains('alice@example.invalid')) 'AG 錯誤摘要保留 GoogleStatus 並遮蔽機敏資訊'

        # Large fetchAvailableModels (> 300 KiB) regression test (previous 256 KiB buffer threw NetworkError)
        $hBig = New-Object AGWakeupTestHandler
        $padding = 'x' * (320 * 1024)
        $hBig.Models = '{"models":{"gemini-helium-low":{"displayName":"Gemini Helium Low","description":"' + $padding + '"}},"tieredModelIds":{"flashLite":["gemini-3.5-flash-lite"]}}'
        $agReplyBig = [AntigravitySwitcher.QuotaClient]::SendHi('tok', '', $false, '', '', $cts.Token, $hBig).GetAwaiter().GetResult()
        Check ($agReplyBig.Status -eq 'OK' -and $agReplyBig.Model -eq 'gemini-helium-low') 'AG 可處理超過 256 KiB 的 fetchAvailableModels 回應'

        # 401 refresh retry test
        $fakeBin = Join-Path $sandbox 'language_server.exe'
        $secret = 'GOCSPX-wakeup_synth_000000000000000'
        [IO.File]::WriteAllText($fakeBin, "prefix $secret suffix", [Text.Encoding]::ASCII)
        $h4 = New-Object AGWakeupTestHandler
        $h4.RequireToken = 'fresh-ag-tok'
        $h4.ValidSecret = $secret
        $agReply4 = [AntigravitySwitcher.QuotaClient]::SendHi('expired-tok', 'synth-rt', $false, $fakeBin, '', $cts.Token, $h4).GetAwaiter().GetResult()
        Check ($agReply4.Status -eq 'OK' -and $h4.TokenCalls -ge 1 -and $h4.GenCalls -eq 1) 'AG 401 自動 refresh token 後成功送出 hi'

        $modelsReply = [AntigravitySwitcher.QuotaClient]::FetchModels('tok', '', $false, '', $cts.Token, $h2).GetAwaiter().GetResult()
        Check ($modelsReply.Status -eq 'OK' -and $modelsReply.ModelsJson.Contains('gemini-3.5-flash-lite')) 'AG FetchModels 回傳可用模型 JSON'
    } finally { $cts.Dispose() }

    # 6. WinForms UI integration tests (ListView icon hit, settings dialog, auto quota refresh, Guild buttons)
    $start = $mainSource.IndexOf('$form = New-Object Windows.Forms.Form')
    $end = $mainSource.IndexOf('$form.Add_FormClosing({ $quotaTimer.Stop();')
    Check ($start -ge 0 -and $end -gt $start) '取得 UI 建構入口'
    . ([scriptblock]::Create($mainSource.Substring($start, $end - $start)))
    $form.Show()
    Set-ViewMode 'Classic'
    $tabs.SelectedTab = $codexTab
    [Windows.Forms.Application]::DoEvents()

    # Seed accounts (2 Codex subscription, 1 Codex API key, 1 AG)
    $subA = New-FakeCodexAuth 'wakeup-a' 'tok-a'
    $subB = New-FakeCodexAuth 'wakeup-b' 'tok-b'
    [IO.Directory]::CreateDirectory($script:CodexPath) | Out-Null
    Write-Atomic $script:AuthPath $subA
    Save-Backup $subA 'sub-a' ''
    Save-Backup $subB 'sub-b' ''
    Save-CodexApiKey 'synthetic-wakeup-api-key' 'API 測試'
    $agBytes = $script:Utf8.GetBytes('{"id_token_email":"ag-wakeup@example.invalid","auth_method":"oauth","token":{"access_token":"tok-ag"}}')
    Save-AGBackup @{ Entry = @{ Blob = $agBytes; Persist = 2 } } 'AG 測試' ''

    Refresh-Accounts
    Refresh-AGAccounts
    [Windows.Forms.Application]::DoEvents()

    # Mock wakeup & quota request launchers
    $script:QuotaRequestedKeys = @()
    $script:WakeupCalls = @()
    function Request-AccountQuota($Item, [switch]$Antigravity, [switch]$SuppressDialog, [switch]$AutoWakeup, [switch]$PassThru) {
        $script:QuotaRequestedKeys += ("$(if ($Antigravity) { 'AG' } else { 'CX' }):$($Item.Name)")
        if ($AutoWakeup) {
            $jobObj = [pscustomobject]@{ Key = [string]$Item.Name; Generation = $(if ($Antigravity) { $script:AGQuotaGeneration } else { $script:QuotaGeneration }); Kind = $(if ($Antigravity) { 'Antigravity' } else { 'Codex' }); AutoWakeup = $true; Cancellation = (New-Object Threading.CancellationTokenSource); Task = $null }
            if ($Antigravity) { $script:AGQuotaJobs += $jobObj } else { $script:QuotaJobs += $jobObj }
        }
        if ($PassThru) { return $true }
    }
    function Start-CodexWakeupRequest($Job) {
        $script:WakeupCalls += "CX:$($Job.Key):$($Job.Model)"
        $Job.Task = [Threading.Tasks.Task]::FromResult([pscustomobject]@{
            Status = 'OK'; Model = $Job.Model; ExitCode = 0; UpdatedAuthBytes = $subB; ReceivedAt = [DateTimeOffset]::UtcNow
        })
    }
    function Start-AGWakeupRequest($Job) {
        $script:WakeupCalls += "AG:$($Job.Key):$($Job.Model)"
        $Job.Task = [Threading.Tasks.Task]::FromResult([pscustomobject]@{
            Status = 'OK'; Model = 'gemini-3.5-flash-lite'; ModelsJson = $sampleAgModels; ReceivedAt = [DateTimeOffset]::UtcNow
        })
    }
    function Invoke-AGFetchAvailableModels([string]$AccessToken, [string]$RefreshToken, [bool]$IsUnified) {
        return [pscustomobject]@{ Status = 'OK'; ModelsJson = $sampleAgModels }
    }

    # Test settings dialog save & load AG models
    $script:DlgError = $null
    $script:DlgTimer = New-Object Windows.Forms.Timer
    $script:DlgTimer.Interval = 80
    $script:DlgTimer.Add_Tick({
        $d = @([Windows.Forms.Application]::OpenForms | Where-Object { $_.Text -eq '發送 hi 模型設定' }) | Select-Object -First 1
        if (!$d) { return }
        $script:DlgTimer.Stop()
        try {
            $loadBtn = $d.Controls.Find('LoadAGModels', $false)[0]
            $loadBtn.PerformClick()
            $cmbC = $d.Controls.Find('CodexModel', $false)[0]
            $cmbA = $d.Controls.Find('AntigravityModel', $false)[0]
            Check ($cmbA.Items.Contains('gemini-3.5-flash-lite') -and $cmbA.Items.Contains('claude-sonnet-5-5')) '設定對話框成功載入 AG 可用模型'
            $cmbC.Text = 'gpt-6-luna'
            $cmbA.Text = 'gemini-3.8-flash'
            $d.AcceptButton.PerformClick()
        } catch {
            $script:DlgError = $_
            $d.DialogResult = 'Cancel'
        }
    })
    try {
        $script:DlgTimer.Start()
        $codexModelSettings.PerformClick()
        if ($script:DlgError) { throw $script:DlgError }
    } finally { $script:DlgTimer.Stop(); $script:DlgTimer.Dispose() }
    $afterDlg = Get-WakeupModelSettings
    Check ($afterDlg.CodexModel -eq 'gpt-6-luna' -and $afterDlg.AntigravityModel -eq 'gemini-3.8-flash') '對話框儲存 Codex 與 AG 模型成功'

    # Test ListView send icon click (MouseUp) & duplicate guard
    $targetItem = $list.Items[(Get-Identity $subB).Key]
    $col0 = Get-ListViewColumn0Bounds $list $targetItem
    $iconRect = Get-ListViewSendIconRect $col0
    Check ($iconRect.Right -le $list.Columns[0].Width -and $iconRect.Left -ge ($list.Columns[0].Width - 36)) 'Codex 發送圖示座標對齊第 0 欄右側'
    Check (Test-ListViewSendIconHit $list ($iconRect.Left + 5) ($iconRect.Top + 5)) 'ListView 發送圖示命中判定正確'
    $farRightX = $targetItem.Bounds.Right - 10
    $rowMidY = $targetItem.Bounds.Top + [int]($targetItem.Bounds.Height / 2)
    Check (!(Test-ListViewSendIconHit $list $farRightX $rowMidY)) '點擊整列最右側（第 0 欄外）不誤判為發送圖示'
    # Verify Get-ListViewItemAt & MouseMove boundary safety (regression for ListView.HitTest subitem index -1)
    Check ($null -ne (Get-ListViewItemAt $list ($iconRect.Left + 5) $rowMidY) -and (Get-ListViewItemAt $list ($iconRect.Left + 5) $rowMidY).Name -eq $targetItem.Name) 'Get-ListViewItemAt 正確命中第 0 欄帳號列'
    Check ($null -ne (Get-ListViewItemAt $list $farRightX $rowMidY) -and (Get-ListViewItemAt $list $farRightX $rowMidY).Name -eq $targetItem.Name) 'Get-ListViewItemAt 正確命中其他欄位帳號列'
    Check ($null -eq (Get-ListViewItemAt $list 20 5)) 'Get-ListViewItemAt 在表頭座標安全回傳 null'
    Check ($null -eq (Get-ListViewItemAt $list -10 -10)) 'Get-ListViewItemAt 在負座標安全回傳 null'
    Check ($null -eq (Get-ListViewItemAt $list ($list.ClientSize.Width - 2) $rowMidY)) 'Get-ListViewItemAt 在超出欄寬區域安全回傳 null'
    Check ($null -eq (Get-ListViewItemAt $null 10 10)) 'Get-ListViewItemAt 對 null ListView 安全回傳 null'
    $mouseMoveMethod = [Windows.Forms.Control].GetMethod('OnMouseMove', [Reflection.BindingFlags]'Instance,NonPublic')
    $mouseMoveMethod.Invoke($list, [object[]]@([Windows.Forms.MouseEventArgs]::new([Windows.Forms.MouseButtons]::None, 0, ($iconRect.Left + 5), ($iconRect.Top + 5), 0)))
    Check ($list.Cursor -eq [Windows.Forms.Cursors]::Hand) '滑鼠移入發送圖示時游標切換為 Hand'
    foreach ($pt in @(
        @($farRightX, $rowMidY),
        @(($list.ClientSize.Width - 2), $rowMidY),
        @(-10, -10),
        @(20, 5)
    )) {
        $mouseMoveMethod.Invoke($list, [object[]]@([Windows.Forms.MouseEventArgs]::new([Windows.Forms.MouseButtons]::None, 0, $pt[0], $pt[1], 0)))
        Check ($list.Cursor -eq [Windows.Forms.Cursors]::Default) "滑鼠移至 ($($pt[0]),$($pt[1])) 不拋例外且游標恢復為 Default"
    }
    $mouseUpMethod = [Windows.Forms.Control].GetMethod('OnMouseUp', [Reflection.BindingFlags]'Instance,NonPublic')
    $farArgs = [Windows.Forms.MouseEventArgs]::new([Windows.Forms.MouseButtons]::Left, 1, $farRightX, $rowMidY, 0)
    $mouseUpMethod.Invoke($list, [object[]]@($farArgs))
    Check ($script:WakeupCalls.Count -eq 0) '點擊第 0 欄外不觸發背景發送'
    $mouseArgs = [Windows.Forms.MouseEventArgs]::new([Windows.Forms.MouseButtons]::Left, 1, ($iconRect.Left + 5), ($iconRect.Top + 5), 0)
    $mouseUpMethod.Invoke($list, [object[]]@($mouseArgs))
    Check ($script:WakeupCalls.Count -eq 1 -and $script:WakeupCalls[0] -eq "CX:$($targetItem.Name):gpt-6-luna") '點擊 Codex 發送圖示觸發背景發送'
    Update-WakeupResults
    Check ($script:QuotaRequestedKeys.Count -eq 0 -and $targetItem.SubItems[5].Text -match '^已發送 hi \d{2}:\d{2}:\d{2}$') 'Codex 發送成功顯示時間且不自動查詢額度'

    # Test Antigravity ListView send icon click
    $tabs.SelectedTab = $agTab
    [Windows.Forms.Application]::DoEvents()
    $agTarget = $agList.Items[0]
    $agCol0 = Get-ListViewColumn0Bounds $agList $agTarget
    $agIconRect = Get-ListViewSendIconRect $agCol0
    Check ($agIconRect.Right -le $agList.Columns[0].Width -and $agIconRect.Left -ge ($agList.Columns[0].Width - 36)) 'Antigravity 發送圖示座標對齊第 0 欄右側'
    $agMouseArgs = [Windows.Forms.MouseEventArgs]::new([Windows.Forms.MouseButtons]::Left, 1, ($agIconRect.Left + 5), ($agIconRect.Top + 5), 0)
    $mouseUpMethod.Invoke($agList, [object[]]@($agMouseArgs))
    Check ($script:WakeupCalls.Count -eq 2 -and $script:WakeupCalls[1] -eq "AG:$($agTarget.Name):gemini-3.8-flash") '點擊 Antigravity 發送圖示觸發背景發送'
    Update-WakeupResults
    Check ($script:QuotaRequestedKeys.Count -eq 0 -and $agTarget.SubItems[5].Text -match '^已發送 hi \d{2}:\d{2}:\d{2}$') 'Antigravity 發送成功顯示時間且不自動查詢額度'

    # Test Guild view send button visibility (hidden for API key, visible for subscription & AG)
    Set-ViewMode 'Guild'
    $script:CurrentGuildProduct = 'Codex'
    Update-GuildView
    Check ($script:BtnVanguardSendHi.Visible -eq $true) 'Codex 訂閱先鋒卡顯示發送圖示'
    $apiCard = $script:RosterCardControls | Where-Object { $_.Name.Text -like '*API*' } | Select-Object -First 1
    $subCard = $script:RosterCardControls | Where-Object { $_.Name.Text -like '*wakeup-b*' } | Select-Object -First 1
    Check ($null -ne $apiCard -and !$apiCard.SendButton.Visible) 'Codex API key 後備卡隱藏發送圖示'
    Check ($null -ne $subCard -and $subCard.SendButton.Visible) 'Codex 訂閱後備卡顯示發送圖示'

    $subCard.SendButton.PerformClick()
    Check ($script:WakeupCalls.Count -eq 3) '公會後備卡發送按鈕觸發發送 hi'
    Update-WakeupResults

    $script:CurrentGuildProduct = 'Antigravity'
    Update-GuildView
    Check ($null -ne $script:BtnGuildModelSettings -and $script:BtnGuildModelSettings.Visible) '公會視圖顯示模型設定按鈕'
    $agRosterCard = $script:RosterCardControls | Where-Object { $_.Name.Text -like '*ag-wakeup*' } | Select-Object -First 1
    if ($agList.Items[0].SubItems[4].Text -eq '目前') {
        Check ($script:BtnVanguardAutoHi.Visible -eq $true) 'Antigravity 先鋒卡顯示自動排程按鈕'
    } else {
        Check ($null -ne $agRosterCard -and $agRosterCard.AutoButton.Visible -eq $true) 'Antigravity 後備卡顯示自動排程按鈕'
    }

    # 7. Auto-wakeup scheduler tests
    Set-ViewMode 'Classic'
    $tabs.SelectedTab = $codexTab
    [Windows.Forms.Application]::DoEvents()
    $script:FakeUtcNow = [DateTimeOffset]::Parse('2026-12-26T08:00:00Z')
    function Get-WakeupUtcNow { return $script:FakeUtcNow }
    $script:QuotaRequestedKeys = @()
    $script:WakeupCalls = @()
    $script:QuotaJobs = @(); $script:AGQuotaJobs = @()
    Stop-AutoWakeupSchedules
    Stop-WakeupJobs

    # 7a. Enable guard: no reset time & expired reset time & API key (no proactive query)
    $subAItem = $list.Items[(Get-Identity $subA).Key]
    $subBItem = $list.Items[(Get-Identity $subB).Key]
    $apiItem = $apiList.Items[0]
    Clear-AccountAutoWakeupState $subAItem.Name
    Clear-AccountAutoWakeupState $subBItem.Name
    Check (!(Enable-AccountAutoWakeup $subAItem) -and $script:QuotaRequestedKeys.Count -eq 0 -and $status.Text -match '尚未查詢額度') '無 5h 重置時間時拒絕啟用且不主動查詢'
    Set-AccountFiveHourResetAt $subAItem.Name -PrimaryResetAt ($script:FakeUtcNow.AddMinutes(-2))
    Check (!(Enable-AccountAutoWakeup $subAItem) -and $script:QuotaRequestedKeys.Count -eq 0 -and $status.Text -match '已過期') '5h 重置時間已過期時拒絕啟用且不主動查詢'
    Check (!(Enable-AccountAutoWakeup $apiItem) -and $script:QuotaRequestedKeys.Count -eq 0 -and $status.Text -match 'API key') 'API key 帳號拒絕啟用自動發送排程'

    # 7b. Full Codex cycle: wait reset+1m -> auto hi -> auto quota query -> KeepOutgoing -> reschedule
    $firstReset = $script:FakeUtcNow.AddMinutes(10)
    Set-AccountFiveHourResetAt $subBItem.Name -PrimaryResetAt $firstReset
    Check (Enable-AccountAutoWakeup $subBItem) '未來 5h 重置時間有效時成功啟用自動排程'
    $sched = Get-AccountAutoWakeupSchedule $subBItem.Name
    Check ($sched.NextSendAt -eq $firstReset.AddMinutes(1) -and $subBItem.SubItems[5].Text -match '^自動 ') '排程設定為 5h 重置後 1 分鐘並更新狀態欄'
    $prefJsonText = [IO.File]::ReadAllText((Join-Path $script:StorePath 'ui-pref.json'), $script:Utf8)
    Check (!$prefJsonText.Contains('AutoWakeup') -and !$prefJsonText.Contains($subBItem.Name)) '自動排程狀態不寫入 ui-pref.json'

    $script:FakeUtcNow = $firstReset.AddSeconds(59)
    Update-AutoWakeupSchedules
    Check ($script:WakeupCalls.Count -eq 0) '尚未到達重置後 1 分鐘時不觸發自動發送'

    $script:FakeUtcNow = $firstReset.AddMinutes(1)
    Update-AutoWakeupSchedules
    Check ($script:WakeupCalls.Count -eq 1 -and $sched.State -eq 'SendingHi' -and $subBItem.SubItems[5].Text -eq '自動發送 hi 中…') '到達重置後 1 分鐘觸發自動發送 hi'

    Update-WakeupResults
    Check ($script:QuotaRequestedKeys.Count -eq 1 -and $script:QuotaRequestedKeys[0] -eq "CX:$($subBItem.Name)" -and $sched.State -eq 'WaitingQuota' -and $subBItem.SubItems[5].Text -eq '自動查詢額度中…') '自動發送成功後自動查詢一次額度'
    Check ($script:QuotaJobs.Count -eq 1 -and $script:QuotaJobs[0].AutoWakeup -eq $true) '自動排程查詢工作標記 AutoWakeup'
    Stop-QuotaQueries -KeepOutgoing
    Check ($script:QuotaJobs.Count -eq 1) 'Stop-QuotaQueries -KeepOutgoing 保留自動排程後置查詢工作'

    $secondReset = $script:FakeUtcNow.AddHours(5).AddMinutes(10)
    Set-AccountFiveHourResetAt $subBItem.Name -PrimaryResetAt $secondReset
    $script:QuotaJobs = @()
    Update-AccountAutoWakeupAfterQuota $subBItem.Name ([pscustomobject]@{ Status = '已更新' })
    Check ($sched.State -eq 'WaitingReset' -and $sched.NextSendAt -eq $secondReset.AddMinutes(1) -and $subBItem.SubItems[5].Text -match '^自動 ') '取得新 5h 重置時間後正確重排下一輪'

    # 7c. Legacy tooltip fallback parsing
    $legacyDetail = "查詢時間：2026-12-26 12:00:00`r`n主要：5h / 剩餘 40% / 重置 2026-12-26 20:30:00 +08:00`r`n次要：7d / 剩餘 80% / 重置 2026-12-30 12:00:00 +08:00"
    $parsedCodexLegacy = Parse-FiveHourResetFromDetail $legacyDetail
    Check ($null -ne $parsedCodexLegacy.PrimaryResetAt -and $parsedCodexLegacy.PrimaryResetAt -eq [DateTimeOffset]::Parse('2026-12-26 20:30:00 +08:00')) '舊快照 Tooltip 回退解析 Codex 5h 重置時間'
    $legacyAgDetail = "查詢時間：2026-12-26 12:00:00`r`nGemini 五小時：5h / 剩餘 50% / 重置 2026-12-26 19:00:00 +08:00`r`nClaude/GPT 五小時：5h / 剩餘 60% / 重置 2026-12-26 21:00:00 +08:00"
    $parsedAgLegacy = Parse-FiveHourResetFromDetail $legacyAgDetail -Antigravity
    Check ($parsedAgLegacy.GeminiResetAt -eq [DateTimeOffset]::Parse('2026-12-26 19:00:00 +08:00') -and $parsedAgLegacy.ThirdPartyResetAt -eq [DateTimeOffset]::Parse('2026-12-26 21:00:00 +08:00')) '舊快照 Tooltip 回退解析 AG 雙組 5h 重置時間'

    # 7d. Antigravity ConvertFrom-AGQuotaReply dual resets & model-change resync
    $gResetIso = $script:FakeUtcNow.AddMinutes(30).ToString('o')
    $cResetIso = $script:FakeUtcNow.AddMinutes(90).ToString('o')
    $agSummary = @{ groups = @(
        @{ buckets = @(@{ bucketId='gemini-5h'; remainingFraction=0.7; resetTime=$gResetIso }, @{ bucketId='gemini-weekly'; remainingFraction=0.5; resetTime=$script:FakeUtcNow.AddDays(3).ToString('o') }) },
        @{ buckets = @(@{ bucketId='3p-5h'; remainingFraction=0.8; resetTime=$cResetIso }, @{ bucketId='3p-weekly'; remainingFraction=0.6; resetTime=$script:FakeUtcNow.AddDays(3).ToString('o') }) }
    ) } | ConvertTo-Json -Depth 6 -Compress
    $agParsedQuota = ConvertFrom-AGQuotaReply ([pscustomobject]@{ Status='OK'; Json=$agSummary; PlanJson='{"paidTier":{"id":"g1-pro-tier"}}'; ReceivedAt=$script:FakeUtcNow })
    Check ($null -ne $agParsedQuota.GeminiResetAt -and $null -ne $agParsedQuota.ThirdPartyResetAt) 'ConvertFrom-AGQuotaReply 回傳 Gemini 與 Claude/GPT 5h ResetAt'
    $null = Save-WakeupModelSettings 'gpt-6-luna' 'gemini-helium-low'
    Set-AccountFiveHourResetAt $agTarget.Name -Antigravity -GeminiResetAt $agParsedQuota.GeminiResetAt -ThirdPartyResetAt $agParsedQuota.ThirdPartyResetAt
    Check (Enable-AccountAutoWakeup $agTarget -Antigravity) 'AG Gemini 模型啟用自動排程'
    $agSched = Get-AccountAutoWakeupSchedule $agTarget.Name -Antigravity
    Check ([Math]::Abs(($agSched.ResetAt - $agParsedQuota.GeminiResetAt).TotalSeconds) -lt 1) 'AG Gemini 模型追蹤 Gemini 5h 重置時間'
    $null = Save-WakeupModelSettings 'gpt-6-luna' 'claude-sonnet-5-5'
    Sync-AutoWakeupSchedulesAfterModelChange
    Check ([Math]::Abs(($agSched.ResetAt - $agParsedQuota.ThirdPartyResetAt).TotalSeconds) -lt 1) '切換 AG 模型至 Claude 後自動改追蹤 3p 5h 重置時間'

    # 7e. Permanent failure stops immediately; transient failure retries once then stops
    $script:WakeupCalls = @()
    $script:QuotaRequestedKeys = @()
    function Start-CodexWakeupRequest($Job) {
        $script:WakeupCalls += "CX-FAIL:$($Job.Key)"
        $Job.Task = [Threading.Tasks.Task]::FromResult([pscustomobject]@{ Status = 'AuthFailed'; Model = $Job.Model; ExitCode = 1; ReceivedAt = $script:FakeUtcNow })
    }
    $subBItem = $list.Items[(Get-Identity $subB).Key]
    $permReset = $script:FakeUtcNow.AddMinutes(5)
    Set-AccountFiveHourResetAt $subBItem.Name -PrimaryResetAt $permReset
    Check (Enable-AccountAutoWakeup $subBItem) '永久失敗測試：啟用排程'
    $script:FakeUtcNow = $permReset.AddMinutes(1)
    Update-AutoWakeupSchedules
    Update-WakeupResults
    Check (!(Test-AccountAutoWakeupEnabled $subBItem.Name) -and $status.Text -match '已關閉自動排程') '永久性失敗（AuthFailed）立即關閉排程'

    function Start-CodexWakeupRequest($Job) {
        $script:WakeupCalls += "CX-TIMEOUT:$($Job.Key)"
        $Job.Task = [Threading.Tasks.Task]::FromResult([pscustomobject]@{ Status = 'Timeout'; Model = $Job.Model; ExitCode = -1; ReceivedAt = $script:FakeUtcNow })
    }
    $transReset = $script:FakeUtcNow.AddMinutes(5)
    Set-AccountFiveHourResetAt $subBItem.Name -PrimaryResetAt $transReset
    Check (Enable-AccountAutoWakeup $subBItem) '暫時失敗測試：啟用排程'
    $script:FakeUtcNow = $transReset.AddMinutes(1)
    Update-AutoWakeupSchedules
    Update-WakeupResults
    $transSched = Get-AccountAutoWakeupSchedule $subBItem.Name
    Check ($null -ne $transSched -and $transSched.RetryCount -eq 1 -and $transSched.State -eq 'WaitingReset') '暫時性失敗（Timeout）安排延後重試 1 次'
    $script:FakeUtcNow = $transSched.NextSendAt
    Update-AutoWakeupSchedules
    Update-WakeupResults
    Check (!(Test-AccountAutoWakeupEnabled $subBItem.Name) -and $status.Text -match '已關閉自動排程') '重試仍失敗後關閉排程'

    # 7f. Dual-icon hit geometry & click toggle & Guild view visibility & cleanup
    Set-ViewMode 'Classic'
    $tabs.SelectedTab = $codexTab
    [Windows.Forms.Application]::DoEvents()
    $subBItem = $list.Items[(Get-Identity $subB).Key]
    $col0B = Get-ListViewColumn0Bounds $list $subBItem
    $sendHitB = Get-ListViewSendHitRect $col0B
    $autoHitB = Get-ListViewAutoHitRect $col0B
    $autoIconB = Get-ListViewAutoIconRect $col0B
    Check (!$autoHitB.IntersectsWith($sendHitB) -and $autoIconB.Left -ge ($list.Columns[0].Width - 60)) '時鐘圖示與紙飛機圖示位置不重疊且位於第 0 欄內'
    Check (Test-ListViewAutoIconHit $list ($autoIconB.Left + 5) ($autoIconB.Top + 5)) 'Test-ListViewAutoIconHit 正確命中時鐘圖示'
    Check (Test-ListViewActionIconHit $list ($autoIconB.Left + 5) ($autoIconB.Top + 5) -and Test-ListViewActionIconHit $list ($sendHitB.Left + 5) ($sendHitB.Top + 5)) 'Test-ListViewActionIconHit 同時涵蓋時鐘與紙飛機'
    Set-AccountFiveHourResetAt $subBItem.Name -PrimaryResetAt ($script:FakeUtcNow.AddMinutes(20))
    $autoMouseArgs = [Windows.Forms.MouseEventArgs]::new([Windows.Forms.MouseButtons]::Left, 1, ($autoIconB.Left + 5), ($autoIconB.Top + 5), 0)
    $mouseUpMethod.Invoke($list, [object[]]@($autoMouseArgs))
    Check (Test-AccountAutoWakeupEnabled $subBItem.Name) '點擊 ListView 時鐘圖示啟用自動排程'
    $mouseUpMethod.Invoke($list, [object[]]@($autoMouseArgs))
    Check (!(Test-AccountAutoWakeupEnabled $subBItem.Name)) '再次點擊 ListView 時鐘圖示關閉自動排程'

    # Guild view auto buttons visibility & click toggle
    Set-ViewMode 'Guild'
    $script:CurrentGuildProduct = 'Codex'
    Update-GuildView
    Check ($script:BtnVanguardAutoHi.Visible -eq $true) 'Codex 訂閱先鋒卡顯示自動排程按鈕'
    $apiCard = $script:RosterCardControls | Where-Object { $_.Name.Text -like '*API*' } | Select-Object -First 1
    $subCard = $script:RosterCardControls | Where-Object { $_.Name.Text -like '*wakeup-b*' } | Select-Object -First 1
    Check ($null -ne $apiCard -and !$apiCard.AutoButton.Visible) 'Codex API key 後備卡隱藏自動排程按鈕'
    Check ($null -ne $subCard -and $subCard.AutoButton.Visible) 'Codex 訂閱後備卡顯示自動排程按鈕'
    $subCard.AutoButton.PerformClick()
    Check (Test-AccountAutoWakeupEnabled $subBItem.Name) '點擊公會後備卡自動排程按鈕啟用排程'
    Update-GuildView
    Check ($subCard.Name.Text -match '\[自動 ') '公會後備卡標題顯示自動排程時間徽章'
    Remove-QuotaSnapshot $script:StorePath $subBItem.Name
    Check (!(Test-AccountAutoWakeupEnabled $subBItem.Name)) '刪除帳號（Remove-QuotaSnapshot）同步清除排程'
    Stop-AutoWakeupSchedules
    Check ($script:AutoWakeupSchedules.Count -eq 0) 'Stop-AutoWakeupSchedules 清除全部排程'

    'PASS: 發送 hi 模型設定持久化、Codex 隔離 exec 參數與暫存清理、Antigravity generateContent／auto flashLite／401 refresh、傳統清單雙圖示點擊（手動不自動查）、自動排程狀態機／+1m 觸發／自動查詢重排／AG 雙組視窗／失敗重試與停止／公會控制與清理。'
} finally {
    Stop-AutoWakeupSchedules
    Stop-WakeupJobs
    Stop-QuotaQueries
    Stop-AGQuotaQueries
    if ($script:MotionTimer) { $script:MotionTimer.Stop(); $script:MotionTimer.Dispose() }
    if ($quotaTimer) { $quotaTimer.Stop(); $quotaTimer.Dispose() }
    if ($form) { $form.Dispose() }
    foreach ($cachedImage in $script:GuildImageCache.Values) { $cachedImage.Dispose() }
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if ((Test-Path -LiteralPath $sandbox) -and [IO.Path]::GetFullPath($sandbox).StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and (Split-Path $sandbox -Leaf) -like 'AccountWakeupTest-*') {
        Remove-Item -LiteralPath $sandbox -Recurse -Force
    }
}
