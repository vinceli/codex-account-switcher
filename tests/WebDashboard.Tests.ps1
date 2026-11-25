# WebDashboard.Tests.ps1 - 遠端 Web 儀表板與安全鎖定單元測試
$ErrorActionPreference = 'Stop'
$webScript = Join-Path (Split-Path $PSScriptRoot -Parent) 'src\WebDashboard.ps1'

if (!(Test-Path -LiteralPath $webScript)) {
    throw "找不到 WebDashboard.ps1: $webScript"
}

. $webScript

function Check([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw "測試失敗：$Message" }
}

$testPort = 18998
$testPin = '654321'
$hostKey = 'HOST_CURRENT_ACTIVE_KEY'

Write-Host "--- 測試 1: 啟動 Web 儀表板伺服器 ---" -ForegroundColor Cyan
$info = Start-WebDashboard -Port $testPort -Pin $testPin -HostActiveKey $hostKey
Check ($null -ne $info -and $info.Port -eq $testPort) "回傳伺服器資訊物件"
Check ($info.Pin -eq $testPin) "驗證碼設定正確"
Check ($script:WebDashboardInstance.IsRunning) "伺服器運行中"

try {
    Write-Host "--- 測試 2: 首頁 HTML 靜態路由 ---" -ForegroundColor Cyan
    $homePage = Invoke-WebRequest -Uri "http://127.0.0.1:$testPort/" -UseBasicParsing
    Check ($homePage.StatusCode -eq 200) "首頁 HTTP 200"
    Check ($homePage.Content.Contains('Codex')) "首頁包含 Codex 戰情室內容"

    Write-Host "--- 測試 3: 驗證碼防護 (PIN 鑑權) ---" -ForegroundColor Cyan
    $wrongFailed = $false
    try {
        Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/verify" -Method Post -Body (@{pin='000000'} | ConvertTo-Json) -ContentType 'application/json'
    } catch {
        $wrongFailed = ($_.Exception.Response.StatusCode.value__ -eq 401)
    }
    Check $wrongFailed "錯誤 PIN 被拒絕 (401 Unauthorized)"

    $auth = Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/verify" -Method Post -Body (@{pin=$testPin} | ConvertTo-Json) -ContentType 'application/json'
    Check ($auth.success -and !([string]::IsNullOrEmpty($auth.token))) "正確 PIN 通過並核發 Token"
    $token = $auth.token

    Write-Host "--- 測試 4: 未授權存取受保護 API ---" -ForegroundColor Cyan
    $unauthBlocked = $false
    try {
        Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/status" -Method Get
    } catch {
        $unauthBlocked = ($_.Exception.Response.StatusCode.value__ -eq 401)
    }
    Check $unauthBlocked "未帶 Token 請求受保護端點被拒絕 (401)"

    $status = Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/status" -Method Get -Headers @{'X-Session-Token'=$token}
    Check ($status.running -and $status.port -eq $testPort) "帶 Token 存取狀態成功"

    Write-Host "--- 測試 5: 帳號清單與主機鎖定標記 ---" -ForegroundColor Cyan
    $mockList = @(
        [pscustomobject]@{
            Key = $hostKey
            Name = '主機執勤中帳號'
            Email = 'active@host.invalid'
            Plan = 'Team'
            Primary = '85% (14:00)'
            Secondary = '90% (6.5d)'
            PrimaryRemaining = 85
            SecondaryRemaining = 90
            Saved = '2026-10-05 10:00'
            Bytes = [Text.Encoding]::UTF8.GetBytes('{"tokens":{"access_token":"token_active"}}')
        },
        [pscustomobject]@{
            Key = 'SECONDARY_STANDBY_KEY'
            Name = '副機備份帳號 B'
            Email = 'standby@host.invalid'
            Plan = 'Plus'
            Primary = '60% (15:00)'
            Secondary = '75% (5.0d)'
            PrimaryRemaining = 60
            SecondaryRemaining = 75
            Saved = '2026-10-05 09:00'
            Bytes = [Text.Encoding]::UTF8.GetBytes('{"tokens":{"access_token":"token_standby"}}')
        }
    )
    Update-WebDashboardState -HostActiveKey $hostKey -AccountsList $mockList

    $accounts = Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/accounts" -Headers @{'X-Session-Token'=$token}
    Check ($accounts.Count -eq 2) "帳號數量正確 (2 個)"

    $accActive = $accounts | Where-Object { $_.key -eq $hostKey }
    $accStandby = $accounts | Where-Object { $_.key -eq 'SECONDARY_STANDBY_KEY' }

    Check ($accActive.is_host_active -eq $true) "主機執勤帳號標記 is_host_active = true"
    Check ($accActive.locked -eq $true) "主機執勤帳號標記 locked = true"
    Check (![string]::IsNullOrEmpty($accActive.lock_reason)) "主機執勤帳號包含鎖定原因"
    Check ($accStandby.is_host_active -eq $false -and $accStandby.locked -eq $false) "非主機帳號 locked = false"

    Write-Host "--- 測試 6: 防衝突鎖定攔截 (關鍵安全測試) ---" -ForegroundColor Cyan
    $collisionBlocked = $false
    try {
        Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/switch-remote" -Method Post -Headers @{'X-Session-Token'=$token} -Body (@{target_key=$hostKey} | ConvertTo-Json) -ContentType 'application/json'
    } catch {
        $collisionBlocked = ($_.Exception.Response.StatusCode.value__ -eq 403)
    }
    Check $collisionBlocked "副機試圖切換主機使用中帳號被強制攔截 (403 Forbidden)"

    Write-Host "--- 測試 7: 非主機帳號安全派送流程 ---" -ForegroundColor Cyan
    [CodexSwitcher.Web.DashboardServer]::MockPushForTesting = $true
    [CodexSwitcher.Web.DashboardServer]::LastPushedBytes = $null

    $pushRes = Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/switch-remote" -Method Post -Headers @{'X-Session-Token'=$token} -Body (@{target_key='SECONDARY_STANDBY_KEY'; remote_host='192.168.1.195'; remote_user='vince'} | ConvertTo-Json) -ContentType 'application/json'
    Check ($pushRes.success -eq $true) "副機切換未鎖定帳號放行成功 (200 OK)"
    Check ($null -ne [CodexSwitcher.Web.DashboardServer]::LastPushedBytes) "成功交付憑證位元組"
    $deliveredStr = [Text.Encoding]::UTF8.GetString([CodexSwitcher.Web.DashboardServer]::LastPushedBytes)
    Check ($deliveredStr.Contains('token_standby')) "交付正確的目標帳號憑證"
    Check ([CodexSwitcher.Web.DashboardServer]::LastPushedHost -eq '192.168.1.195') "目標副機 IP 正確"
    Check ([CodexSwitcher.Web.DashboardServer]::LastPushedUser -eq 'vince') "目標副機使用者名稱正確"

    Update-WebDashboardState -AccountsList @($mockList[0])
    Check (!$script:WebDashboardInstance.AccountCredentials.ContainsKey('SECONDARY_STANDBY_KEY')) '刪除帳號後清除記憶體中的可派送憑證'
    Check ($script:WebDashboardInstance.AccountsJson.StartsWith('[')) '單一帳號仍回傳 JSON 陣列'
    $missingBlocked = $false
    try {
        Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/switch-remote" -Method Post -Headers @{'X-Session-Token'=$token} -Body (@{target_key='SECONDARY_STANDBY_KEY'} | ConvertTo-Json) -ContentType 'application/json' | Out-Null
    } catch { $missingBlocked = ($_.Exception.Response.StatusCode.value__ -eq 404) }
    Check $missingBlocked '已刪除帳號不可再透過 Web 派送'
    Update-WebDashboardState -AccountsList @()
    Check ($script:WebDashboardInstance.AccountsJson -eq '[]' -and $script:WebDashboardInstance.AccountCredentials.Count -eq 0) '刪除最後帳號後清空 Web 清單及憑證'
    $emptyAccounts = Invoke-WebRequest -Uri "http://127.0.0.1:$testPort/api/accounts" -Headers @{'X-Session-Token'=$token} -UseBasicParsing
    Check ($emptyAccounts.Content -eq '[]') 'Web API 同步回傳空清單'

    Write-Host "--- 測試 8: /api/status 雙產品中繼資料與防衝突欄位 ---" -ForegroundColor Cyan
    Check ($homePage.Content.Contains('Antigravity')) '首頁包含 Antigravity 分頁介面'
    $agHostKey = 'AG_HOST_ACTIVE_KEY'
    $agStandbyKey = 'AG_STANDBY_KEY'
    $agActiveJson = '{"auth_method":"consumer","id_token_email":"ag-active@example.invalid","token":{"access_token":"ag-a","refresh_token":"ag-ref-a"}}'
    $agStandbyJson = '{"auth_method":"consumer","id_token_email":"ag-standby@example.invalid","token":{"access_token":"ag-b","refresh_token":"ag-ref-b"}}'
    $agMockList = @(
        [pscustomobject]@{
            Key = $agHostKey
            Name = 'ag-active@example.invalid'
            Email = 'ag-active@example.invalid'
            Plan = 'Pro'
            Primary = 'G 86% (21:40) / C 100% (22:10)'
            Secondary = 'G 48% (1.1d) / C 80% (2.5d)'
            PrimaryRemaining = 86
            SecondaryRemaining = 48
            Status = '已更新'
            Detail = '詳細額度資訊'
            Saved = '2026-11-24 10:00'
            Bytes = [Text.Encoding]::UTF8.GetBytes($agActiveJson)
        },
        [pscustomobject]@{
            Key = $agStandbyKey
            Name = 'ag-standby@example.invalid'
            Email = 'ag-standby@example.invalid'
            Plan = 'Plus'
            Primary = 'G 95% (22:00) / C 90% (22:00)'
            Secondary = 'G 88% (5.0d) / C 92% (5.0d)'
            PrimaryRemaining = 90
            SecondaryRemaining = 88
            Status = '已更新'
            Detail = '備用帳號額度'
            Saved = '2026-11-24 09:30'
            Bytes = [Text.Encoding]::UTF8.GetBytes($agStandbyJson)
        }
    )
    Update-WebDashboardState -HostActiveKey $hostKey -AGHostActiveKey $agHostKey -RemotePort 22 -RemoteAGBin '~/.local/bin/antigravity' -AccountsList $mockList -AGAccountsList $agMockList
    $status2 = Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/status" -Method Get -Headers @{'X-Session-Token'=$token}
    Check ($status2.antigravity_host_active_key -eq $agHostKey) '/api/status 包含 antigravity_host_active_key'
    Check ($status2.codex_host_active_key -eq $hostKey -and $status2.host_active_key -eq $hostKey) '/api/status 保留 codex_host_active_key 與 host_active_key'
    Check ($status2.remote_port -eq 22 -and $status2.remote_ag_bin -eq '~/.local/bin/antigravity') '/api/status 包含 remote_port 與 remote_ag_bin'
    Check (($status2.products -contains 'codex') -and ($status2.products -contains 'antigravity')) '/api/status products 包含雙產品'

    Write-Host "--- 測試 9: Antigravity 清單與獨立鎖定狀態 ---" -ForegroundColor Cyan
    $codexDefaultAccounts = Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/accounts" -Headers @{'X-Session-Token'=$token}
    $codexExplicitAccounts = Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/accounts?product=codex" -Headers @{'X-Session-Token'=$token}
    $agAccounts = Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/accounts?product=antigravity" -Headers @{'X-Session-Token'=$token}
    Check ($codexDefaultAccounts.Count -eq 2 -and $codexExplicitAccounts.Count -eq 2) 'Codex 預設與顯式查詢皆回傳 Codex 清單'
    Check ($agAccounts.Count -eq 2 -and $agAccounts[0].product -eq 'antigravity') 'Antigravity 清單回傳 2 筆並標記 product'
    $agActiveItem = $agAccounts | Where-Object { $_.key -eq $agHostKey }
    $agStandbyItem = $agAccounts | Where-Object { $_.key -eq $agStandbyKey }
    Check ($agActiveItem.is_host_active -eq $true -and $agActiveItem.locked -eq $true) 'Antigravity 主機執勤帳號標記鎖定'
    Check ($agStandbyItem.is_host_active -eq $false -and $agStandbyItem.locked -eq $false) 'Antigravity 非主機帳號未鎖定'

    Write-Host "--- 測試 10: Antigravity 防衝突鎖定與跨產品隔離 ---" -ForegroundColor Cyan
    $agCollisionBlocked = $false
    try {
        Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/switch-remote" -Method Post -Headers @{'X-Session-Token'=$token} -Body (@{product='antigravity'; target_key=$agHostKey} | ConvertTo-Json) -ContentType 'application/json' | Out-Null
    } catch {
        $agCollisionBlocked = ($_.Exception.Response.StatusCode.value__ -eq 403)
    }
    Check $agCollisionBlocked 'Antigravity 主機執勤帳號在副機切換時回傳 403 Forbidden'

    $crossAgBlocked = $false
    try {
        Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/switch-remote" -Method Post -Headers @{'X-Session-Token'=$token} -Body (@{product='antigravity'; target_key='SECONDARY_STANDBY_KEY'} | ConvertTo-Json) -ContentType 'application/json' | Out-Null
    } catch {
        $crossAgBlocked = ($_.Exception.Response.StatusCode.value__ -eq 404)
    }
    Check $crossAgBlocked '禁止以 Codex Key 呼叫 Antigravity 切換 (404)'

    $crossCodexBlocked = $false
    try {
        Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/switch-remote" -Method Post -Headers @{'X-Session-Token'=$token} -Body (@{product='codex'; target_key=$agStandbyKey} | ConvertTo-Json) -ContentType 'application/json' | Out-Null
    } catch {
        $crossCodexBlocked = ($_.Exception.Response.StatusCode.value__ -eq 404)
    }
    Check $crossCodexBlocked '禁止以 Antigravity Key 呼叫 Codex 切換 (404)'

    Write-Host "--- 測試 11: Antigravity 安全派送流程與刪除同步 ---" -ForegroundColor Cyan
    [CodexSwitcher.Web.DashboardServer]::LastPushedBytes = $null
    [CodexSwitcher.Web.DashboardServer]::LastPushedProduct = $null
    [CodexSwitcher.Web.DashboardServer]::LastPushedRemotePath = $null
    [CodexSwitcher.Web.DashboardServer]::LastPushedAGBin = $null
    $agPushRes = Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/switch-remote" -Method Post -Headers @{'X-Session-Token'=$token} -Body (@{product='antigravity'; target_key=$agStandbyKey; remote_host='192.168.1.195'; remote_user='vince'} | ConvertTo-Json) -ContentType 'application/json'
    Check ($agPushRes.success -eq $true) 'Antigravity 未鎖定帳號放行成功 (200 OK)'
    Check ([CodexSwitcher.Web.DashboardServer]::LastPushedProduct -eq 'antigravity') '派送產品記錄為 antigravity'
    Check ([CodexSwitcher.Web.DashboardServer]::LastPushedRemotePath -eq 'gnome-keyring:gemini/antigravity') '派送目標為 GNOME Keyring'
    Check ([CodexSwitcher.Web.DashboardServer]::LastPushedAGBin -eq '~/.local/bin/antigravity') '正確傳遞 RemoteAGBin 參數'
    $agDelivered = [Text.Encoding]::UTF8.GetString([CodexSwitcher.Web.DashboardServer]::LastPushedBytes)
    Check ($agDelivered.Contains('ag-standby@example.invalid')) '交付正確的 Antigravity 帳號憑證'

    Update-WebDashboardState -AGAccountsList @($agMockList[0])
    Check (!$script:WebDashboardInstance.AGAccountCredentials.ContainsKey($agStandbyKey)) '刪除 Antigravity 帳號後清除記憶體憑證'
    $agDeletedBlocked = $false
    try {
        Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/switch-remote" -Method Post -Headers @{'X-Session-Token'=$token} -Body (@{product='antigravity'; target_key=$agStandbyKey} | ConvertTo-Json) -ContentType 'application/json' | Out-Null
    } catch { $agDeletedBlocked = ($_.Exception.Response.StatusCode.value__ -eq 404) }
    Check $agDeletedBlocked '已刪除 Antigravity 帳號不可再透過 Web 派送'

    Update-WebDashboardState -AGAccountsList @()
    $emptyAg = Invoke-WebRequest -Uri "http://127.0.0.1:$testPort/api/accounts?product=antigravity" -Headers @{'X-Session-Token'=$token} -UseBasicParsing
    Check ($emptyAg.Content -eq '[]' -and $script:WebDashboardInstance.AGAccountCredentials.Count -eq 0) '清空 Antigravity 帳號後 API 回傳 [] 並清空憑證'

    Write-Host "--- 測試 12: 輸入驗證與注入防禦 ---" -ForegroundColor Cyan
    $badQueryBlocked = $false
    try {
        Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/accounts?product=unknown" -Headers @{'X-Session-Token'=$token} | Out-Null
    } catch { $badQueryBlocked = ($_.Exception.Response.StatusCode.value__ -eq 400) }
    Check $badQueryBlocked 'GET /api/accounts 無效 product 回傳 400'

    foreach ($badBody in @(
        @{ product='unknown'; target_key=$agStandbyKey },
        @{ product='antigravity'; target_key=$agStandbyKey; remote_host='192.168.1.195;id' },
        @{ product='antigravity'; target_key=$agStandbyKey; remote_host='-oProxyCommand=x' },
        @{ product='codex'; target_key='SECONDARY_STANDBY_KEY'; remote_user='-root' }
    )) {
        $badReqBlocked = $false
        try {
            Invoke-RestMethod -Uri "http://127.0.0.1:$testPort/api/switch-remote" -Method Post -Headers @{'X-Session-Token'=$token} -Body ($badBody | ConvertTo-Json) -ContentType 'application/json' | Out-Null
        } catch { $badReqBlocked = ($_.Exception.Response.StatusCode.value__ -eq 400) }
        Check $badReqBlocked ('拒絕惡意或無效切換參數: ' + ($badBody | ConvertTo-Json -Compress))
    }

    Write-Host "PASS: 遠端 Web 儀表板、PIN 驗證、主機帳號鎖定防衝突、API 鑑權、安全推送與刪除同步測試全數通過！" -ForegroundColor Green
} finally {
    Stop-WebDashboard
    [CodexSwitcher.Web.DashboardServer]::MockPushForTesting = $false
}
