$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, System.Security
$PreviewDirectory=$env:CODEX_SWITCHER_TEST_PREVIEW
$sourceRoot = Join-Path (Split-Path $PSScriptRoot -Parent) 'src'
$source = [IO.File]::ReadAllText((Join-Path $sourceRoot 'CodexAccountSwitcher.ps1'))
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw '主程式語法錯誤' }
foreach ($statement in $ast.EndBlock.Statements) {
    if ($statement -is [Management.Automation.Language.FunctionDefinitionAst]) {
        . ([scriptblock]::Create($statement.Extent.Text))
    }
}
$sandbox = Join-Path ([IO.Path]::GetTempPath()) ('AccountManagementUiTest-' + [guid]::NewGuid().ToString('N'))
$script:Utf8 = New-Object Text.UTF8Encoding($true)
$script:StorePath = Join-Path $sandbox 'backups'
$script:CodexPath = Join-Path $sandbox 'codex'
$script:AuthPath = Join-Path $script:CodexPath 'auth.json'
$script:LogPath = Join-Path $script:StorePath 'switcher.log'
$script:QuotaJobs = @(); $script:AGQuotaJobs = @()
$script:QuotaGeneration = 0; $script:AGQuotaGeneration = 0
$PreviewPath = Join-Path $sandbox 'preview.png'
. (Join-Path $sourceRoot 'AntigravityCredential.ps1')
. (Join-Path $sourceRoot 'AntigravityQuota.ps1')
. (Join-Path $sourceRoot 'WebDashboard.ps1')
. (Join-Path $sourceRoot 'GuildView.ps1')
. (Join-Path $sourceRoot 'CodexBilling.ps1')
. (Join-Path $sourceRoot 'AccountWakeup.ps1')
function Get-ApplicationIcon { return $null }
$script:SentKeys = @()
function Start-CodexQuotaRequest($Job) {
    $script:SentKeys += $Job.Key
    $json='{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":22},"secondary_window":{"used_percent":16}}}'
    $Job.Task=[Threading.Tasks.Task]::FromResult([pscustomobject]@{ Status='OK'; Json=$json; ReceivedAt=[DateTimeOffset]::new([datetime]::Today.AddHours(13).AddSeconds(12)) })
}
function Start-AGQuotaRequest($Job) {
    $script:SentKeys += $Job.Key
    $Job.Task=[Threading.Tasks.Task]::FromResult([pscustomobject]@{ Status='HTTP 429' })
}
function Switch-Account([string]$Path) { $script:SwitchedPath=$Path }
function Confirm-AccountDeletion([string]$Path) { $script:DeletedPath=$Path }
function Read-AGCurrent { throw 'no-ag-in-ui-test' }
function Start-CodexBillingPage($Job, [string]$Page) {
    $script:SentKeys += $Job.Key
    $json=@{ object='page'; has_more=$false; data=@(@{ start_time=$Job.Period.Start.ToUnixTimeSeconds(); end_time=$Job.QueriedAt.ToUnixTimeSeconds()
        results=@(@{ object='organization.costs.result'; api_key_id='key_ui'; amount=@{ currency='usd'; value=7.25 } }) }) } | ConvertTo-Json -Depth 8 -Compress
    $Job.Task=[Threading.Tasks.Task]::FromResult([pscustomobject]@{ Status='OK'; Json=$json; ReceivedAt=[DateTimeOffset]::new([datetime]::Today.AddHours(13).AddSeconds(20)) })
}
function Check([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw ('測試失敗：' + $Message) }
}
function Invoke-ApiDialog([bool]$Save) {
    $script:DialogError = $null
    $script:DialogSave = $Save
    $script:DialogSeen = $false
    $script:DialogTimer = New-Object Windows.Forms.Timer
    $script:DialogTimer.Interval = 100
    $script:DialogTimer.Add_Tick({
        $dialog = @([Windows.Forms.Application]::OpenForms | Where-Object { $_.Text -eq '新增 Codex API key' }) | Select-Object -First 1
        if (!$dialog) { return }
        $script:DialogTimer.Stop()
        try {
            $script:DialogSeen = $true
            $inputs = @($dialog.Controls | Where-Object { $_ -is [Windows.Forms.TextBox] })
            $keyInput = $inputs | Where-Object { $_.UseSystemPasswordChar }
            $nameInput = $inputs | Where-Object { !$_.UseSystemPasswordChar }
            Check ($null -ne $keyInput -and $null -ne $nameInput) 'API key 使用密碼輸入欄位'
            $keyInput.Text = 'synthetic-ui-api-key'
            $nameInput.Text = '介面測試 API'
            if ($script:DialogSave) { $dialog.AcceptButton.PerformClick() }
            else { $dialog.CancelButton.PerformClick() }
        } catch {
            $script:DialogError = $_
            $dialog.DialogResult = 'Cancel'
        }
    })
    try {
        $script:DialogTimer.Start()
        $addApiKey.PerformClick()
        if ($script:DialogError) { throw $script:DialogError }
        Check $script:DialogSeen '新增按鈕開啟實際 API key 對話框'
    } finally { $script:DialogTimer.Stop(); $script:DialogTimer.Dispose() }
}
function Save-UiPreview($Control, [string]$Name) {
    if (!$PreviewDirectory) { return }
    [IO.Directory]::CreateDirectory($PreviewDirectory) | Out-Null
    $bitmap=New-Object Drawing.Bitmap($Control.Width,$Control.Height)
    try {
        $Control.DrawToBitmap($bitmap,(New-Object Drawing.Rectangle(0,0,$Control.Width,$Control.Height)))
        $bitmap.Save((Join-Path $PreviewDirectory $Name),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $bitmap.Dispose() }
}
function Invoke-BudgetDialog([string]$Operation) {
    $apiList.Items[0].Selected=$true
    $script:BudgetOperation=$Operation; $script:BudgetSeen=$false; $script:BudgetError=$null
    $script:BudgetTimer=New-Object Windows.Forms.Timer; $script:BudgetTimer.Interval=100
    $script:BudgetTimer.Add_Tick({
        $dialog=@([Windows.Forms.Application]::OpenForms | Where-Object { $_.Text -eq 'API 預算設定' }) | Select-Object -First 1
        if (!$dialog) { return }
        $script:BudgetTimer.Stop()
        try {
            $script:BudgetSeen=$true
            $admin=$dialog.Controls.Find('AdminKey',$false)[0]
            Check ($admin.UseSystemPasswordChar -and !$admin.Text) 'Admin key 遮蔽且編輯時不回填明文'
            if ($script:BudgetOperation -eq 'clear') {
                ($dialog.Controls | Where-Object { $_.Text -eq '移除預算與 Admin key' }).PerformClick()
            } elseif ($script:BudgetOperation -eq 'cancel') { $dialog.CancelButton.PerformClick() }
            else {
                if ($script:BudgetOperation -eq 'save') { $admin.Text='synthetic-ui-admin' }
                $dialog.Controls.Find('ApiKeyId',$false)[0].Text='key_ui'
                $dialog.Controls.Find('Budget',$false)[0].Value=if ($script:BudgetOperation -eq 'save') { 50 } else { 60 }
                $dialog.Controls.Find('ResetDay',$false)[0].Value=18
                $dialog.Controls.Find('ResetTime',$false)[0].Value=[datetime]::Today.AddHours(9).AddMinutes(45)
                Save-UiPreview $dialog 'api-budget-settings.png'
                $dialog.AcceptButton.PerformClick()
            }
        } catch { $script:BudgetError=$_; $dialog.DialogResult='Cancel' }
    })
    try {
        $script:BudgetTimer.Start(); $billing.PerformClick()
        if ($script:BudgetError) { throw $script:BudgetError }
        Check $script:BudgetSeen '預算按鈕開啟實際設定視窗'
    } finally { $script:BudgetTimer.Stop(); $script:BudgetTimer.Dispose() }
}
try {
    # 僅執行實際 UI 建構段落，避開啟動時的真實帳號讀取、舊版匯入與服務啟動。
    $start = $source.IndexOf('$form = New-Object Windows.Forms.Form')
    $end = $source.IndexOf('$form.Add_FormClosing({ $quotaTimer.Stop();')
    Check ($start -ge 0 -and $end -gt $start) '取得 UI 建構入口'
    . ([scriptblock]::Create($source.Substring($start, $end - $start)))
    $form.Show()
    [Windows.Forms.Application]::DoEvents()
    Check ($codexTab.Controls.Contains($addApiKey) -and $codexTab.Controls.Contains($delete) -and $agTab.Controls.Contains($agDelete)) '兩產品顯示管理按鈕'
    Check (!(@($codexTab.Controls) + @($agTab.Controls) | Where-Object { $_.Text -like '最後查詢*' })) '兩分頁均已移除最後查詢標籤'
    Check ($null -ne $script:webRemoteAGBinBox -and $null -ne $script:webHostLockLabel -and $null -ne $script:webStartBtn) '遠端副機分頁關鍵控制項已建立'
    $grpRemote = $script:webRemoteAGBinBox.Parent
    Check ($script:webRemoteHostBox.Bottom -le $script:webRemoteUserBox.Top -and
           $script:webRemoteUserBox.Bottom -le $script:webRemotePathBox.Top -and
           $script:webRemotePathBox.Bottom -le $script:webRemoteAGBinBox.Top -and
           $script:webRemoteAGBinBox.Bottom -le $script:webTestSshBtn.Top -and
           $script:webTestSshBtn.Bottom -le $grpRemote.ClientSize.Height) '遠端副機設定控制項垂直排列且不重疊'
    Check ($addApiKey.Right -le $delete.Left -and $delete.Right -le $refresh.Left) 'Codex 新增與刪除按鈕不重疊'
    $btnToGuildCodex = $codexTab.Controls | Where-Object { $_.Text -eq '切換公會戰情室 (Guild)' } | Select-Object -First 1
    $btnToGuildAG = $agTab.Controls | Where-Object { $_.Text -eq '切換公會戰情室 (Guild)' } | Select-Object -First 1
    Check ($codexModelSettings.Right -le $btnToGuildCodex.Left -and $btnToGuildCodex.Right -le $viewLog.Left) 'Codex 頂部模型設定、公會與日誌按鈕不重疊'
    Check ($agModelSettings.Right -le $btnToGuildAG.Left -and $btnToGuildAG.Right -le $agLog.Left) 'Antigravity 頂部模型設定、公會與日誌按鈕不重疊'
    Check ($list.Bottom -le $apiTitle.Top -and $apiList.Bottom -le $switch.Top) '兩個獨立表格及操作列不重疊'
    Check ($list.Columns[2].Text -eq '5 小時用量／重置' -and $list.Columns[3].Text -eq '週用量／重置') '訂閱表格保留五小時與週額度標題'
    Check ($apiList.Columns[2].Text -eq '本期已用金額' -and $apiList.Columns[3].Text -eq '預算剩餘估算') 'API key 表格使用獨立的金額欄位標題'
    Check ((@($apiList.Columns | ForEach-Object { $_.Text }) -join '|') -notmatch '5 小時|週用量') 'API key 表格不出現訂閱額度欄位'
    Invoke-ApiDialog $false
    Check (@(Get-AccountBackups).Count -eq 0) '取消新增不建立帳號備份'
    Invoke-ApiDialog $true
    $records = @(Get-AccountBackups)
    Check ($records.Count -eq 1 -and $records[0].Name -eq '介面測試 API') '透過實際新增視窗加密儲存 API key'
    Check ($apiList.Items.Count -eq 1 -and $apiList.Items[0].SubItems[5].Text -eq 'API 計費') '儲存後清單立即更新且不查詢訂閱額度'
    Check (!(Test-Path -LiteralPath $script:AuthPath)) '介面新增不建立或改寫目前登入檔'
    $claims=@{ sub='ui-subscription'; email='subscription@example.invalid' } | ConvertTo-Json -Compress
    $jwt='test.' + [Convert]::ToBase64String($script:Utf8.GetBytes($claims)).TrimEnd('=').Replace('+','-').Replace('/','_') + '.test'
    $subscriptionBytes=$script:Utf8.GetBytes((@{ auth_mode='chatgpt'; tokens=@{ id_token=$jwt; account_id='ui-workspace'; access_token='ui-access'; refresh_token='ui-refresh' } } | ConvertTo-Json -Depth 4 -Compress))
    Save-Backup $subscriptionBytes '介面測試訂閱' ''
    Refresh-Accounts
    Start-NextQuotaQuery
    Check (!$script:QuotaJobs.Count -and !$script:SentKeys.Count -and $list.Items[0].SubItems[5].Text -eq '尚未查詢') '啟動載入訂閱只顯示帳號，不排程或發送查詢'
    Check ($list.Items.Count -eq 1 -and $apiList.Items.Count -eq 1 -and @(Get-CodexAccountItems).Count -eq 2) '混合帳號分開顯示且共用讀取入口保留全部帳號'
    $subscriptionPath=[string]$list.Items[0].Tag
    $apiList.Items[0].Selected=$true
    $list.Items[0].Selected=$true
    Check ($apiList.SelectedItems.Count -eq 0 -and (Get-SelectedCodexAccount).Tag -eq $subscriptionPath) '選取訂閱帳號會清除 API key 選取'
    $switch.PerformClick()
    Check ($script:SwitchedPath -eq $subscriptionPath) '共用切換按鈕選取訂閱表格中的正確帳號'
    $apiList.Items[0].Selected=$true
    Check ($list.SelectedItems.Count -eq 0 -and (Get-SelectedCodexAccount).Tag -eq $records[0].Path) '選取 API key 會清除訂閱表格選取'
    $switch.PerformClick()
    Check ($script:SwitchedPath -eq $records[0].Path) '共用切換按鈕選取 API key 表格中的正確帳號'
    $list.Items[0].Selected=$true; $delete.PerformClick()
    Check ($script:DeletedPath -eq $subscriptionPath) '共用刪除按鈕處理訂閱表格選取'
    $apiList.Items[0].Selected=$true; $delete.PerformClick()
    Check ($script:DeletedPath -eq $records[0].Path) '共用刪除按鈕處理 API key 表格選取'
    $apiList.Items[0].Selected=$true
    Invoke-BudgetDialog 'cancel'
    Check ($null -eq (Read-CodexBillingSettings $records[0].Key)) '取消預算設定不寫入 Admin key'
    Invoke-BudgetDialog 'save'
    $settings=Read-CodexBillingSettings $records[0].Key
    Check ($settings.AdminKey -eq 'synthetic-ui-admin' -and $settings.Budget -eq 50 -and $settings.ResetDay -eq 18 -and $settings.ResetHour -eq 9 -and $settings.ResetMinute -eq 45) '介面儲存 Admin key、每月預算與重置日期時間'
    Check (!$script:QuotaJobs.Count -and !$script:NextBillingReset -and $apiList.Items[0].SubItems[5].Text -eq '尚未查詢') '儲存預算不觸發費用查詢'
    $refresh.PerformClick()
    Check (!$script:SentKeys.Count -and $script:QuotaJobs.Count -eq 2 -and $apiList.Items[0].SubItems[5].Text -eq '等待查詢…') '手動重新整理僅排入訂閱及已設定預算的帳號'
    $before = [Diagnostics.Stopwatch]::GetTimestamp()
    Start-NextQuotaQuery
    $after = [Diagnostics.Stopwatch]::GetTimestamp()
    $frequency = [Diagnostics.Stopwatch]::Frequency
    Check ($script:NextQuotaStart -ge $before + 3*$frequency -and $script:NextQuotaStart -le $after + 6*$frequency) '下次發送間隔在 3 至 6 秒內'
    Update-QuotaResults
    Start-NextQuotaQuery
    $statuses = @(Get-CodexAccountItems | ForEach-Object { $_.SubItems[5].Text })
    Check ($script:SentKeys.Count -eq 1 -and $script:QuotaJobs.Count -eq 1 -and $statuses -contains '等待查詢…' -and ($statuses -match '13:00:').Count -eq 1) '第一筆完成即顯示個別時間，第二筆仍等待發送'
    $script:NextQuotaStart = 0
    Start-NextQuotaQuery
    Update-QuotaResults
    Check ($script:SentKeys.Count -eq 2 -and !$script:QuotaJobs.Count -and $list.Items[0].SubItems[5].Text -eq '已更新 13:00:12' -and $apiList.Items[0].SubItems[5].Text -eq '已更新（估算） 13:00:20') '訂閱及 API key 分別顯示自己的回應時間'
    Check ($apiList.Items[0].SubItems[2].Text -eq 'USD 7.25' -and $apiList.Items[0].SubItems[3].Text -eq '估 USD 42.75 (85.5%)') '非同步費用查詢顯示本期支出與預算剩餘'
    Save-UiPreview $form 'api-budget-list.png'
    $list.Items[0].Selected=$true
    $switch.PerformClick()
    Check ($list.Items[0].SubItems[5].Text -eq '已更新 13:00:12' -and $apiList.Items[0].SubItems[5].Text -eq '已更新（估算） 13:00:20' -and $apiList.Items[0].SubItems[2].Text -eq 'USD 7.25' -and !$script:QuotaJobs.Count) '切換後從磁碟還原訂閱與費用，不重查'
    $apiList.Items[0].Selected=$true
    Invoke-BudgetDialog 'retain'
    Check ($apiList.Items[0].SubItems[5].Text -eq '尚未查詢' -and $list.Items[0].SubItems[5].Text -eq '已更新 13:00:12') '修改預算只清除該筆費用記錄'
    Check ((Read-CodexBillingSettings $records[0].Key).AdminKey -eq 'synthetic-ui-admin' -and (Read-CodexBillingSettings $records[0].Key).Budget -eq 60) '修改預算時留白保留原 Admin key'
    $apiList.Items[0].Selected=$true
    Invoke-BudgetDialog 'clear'
    Check ($null -eq (Read-CodexBillingSettings $records[0].Key) -and $apiList.Items[0].SubItems[2].Text -eq '未設定') '可移除 Admin key 與預算，帳號仍保留'
    Set-ViewMode 'Guild'
    $script:CurrentGuildProduct = 'Codex'
    Update-GuildView
    Check $script:BtnGuildApiKey.Visible 'Codex 公會視圖提供新增 API key'
    Check ($script:RosterCardControls.Count -eq 2) '公會視圖保留兩張表格的所有帳號'
    $secondClaims=@{ sub='ui-subscription-second'; email='subscription-second@example.invalid' } | ConvertTo-Json -Compress
    $secondJwt='test.' + [Convert]::ToBase64String($script:Utf8.GetBytes($secondClaims)).TrimEnd('=').Replace('+','-').Replace('/','_') + '.test'
    $secondBytes=$script:Utf8.GetBytes((@{ auth_mode='chatgpt'; tokens=@{ id_token=$secondJwt; account_id='ui-workspace'; access_token='ui-access-second'; refresh_token='ui-refresh-second' } } | ConvertTo-Json -Depth 4 -Compress))
    Save-Backup $secondBytes '第二個介面測試訂閱' ''
    Write-Atomic $script:AuthPath $subscriptionBytes
    Refresh-Accounts
    Update-GuildView
    Check ($list.Items.Count -eq 2 -and $apiList.Items.Count -eq 1 -and @(Get-CodexAccountItems).Count -eq 3) '兩個訂閱加一個 API key 的來源帳號完整'
    Check ($script:VanguardName.Text -eq (Get-Identity $subscriptionBytes).Email) '目前使用的訂閱帳號顯示於左側先鋒卡'
    $standbyPaths=@($script:RosterCardControls | ForEach-Object { [string]$_.Button.Tag })
    $secondPath=Join-Path $script:StorePath ((Get-Identity $secondBytes).Key + '.bin')
    Check ($standbyPaths.Count -eq 2 -and $standbyPaths -contains $secondPath -and $standbyPaths -contains $records[0].Path) '使用訂閱時，右側完整顯示另一個訂閱與 API key'
    Save-UiPreview $form 'guild-two-subscriptions-active-subscription.png'
    Write-Atomic $script:AuthPath $records[0].Bytes
    Refresh-Accounts
    Update-GuildView
    Check ($script:VanguardName.Text -eq (Read-Backup $records[0].Path).Email) '目前使用 API key 時顯示於左側先鋒卡'
    $standbyPaths=@($script:RosterCardControls | ForEach-Object { [string]$_.Button.Tag })
    Check ($standbyPaths.Count -eq 2 -and $standbyPaths -contains $subscriptionPath -and $standbyPaths -contains $secondPath) '使用 API key 時，右側完整顯示兩個訂閱帳號'
    Save-UiPreview $form 'guild-two-subscriptions-active-api.png'
    $script:CurrentGuildProduct = 'Antigravity'
    Update-GuildView
    Check (!$script:BtnGuildApiKey.Visible) 'Antigravity 公會視圖隱藏新增 API key'
    Initialize-AGCredential
    $agBytes=$script:Utf8.GetBytes('{"id_token_email":"ag@example.invalid","auth_method":"oauth","token":{"access_token":"synthetic-ag"}}')
    Save-AGBackup @{ Entry=@{ Blob=$agBytes; Persist=2 } } '測試 AG' ''
    Refresh-AGAccounts
    Check ($agList.Items[0].SubItems[5].Text -eq '尚未查詢' -and !$script:AGQuotaJobs.Count -and !$script:QuotaJobs.Count) '載入兩分頁不會自動發送'
    $script:SentKeys = @()
    $script:NextQuotaStart = 0
    $guildRefresh = $script:VanguardPanel.Controls | Where-Object { $_.Text -eq '刷新額度' }
    $script:BtnGuildCodex.PerformClick()
    $guildRefresh.PerformClick()
    $codexGeneration = $script:QuotaGeneration
    $script:BtnGuildAG.PerformClick()
    $guildRefresh.PerformClick()
    Check ($script:QuotaGeneration -eq $codexGeneration -and $script:QuotaJobs.Count -eq 2 -and $script:AGQuotaJobs.Count -eq 1) '公會刷新只替換所選產品的排程，未設定預算的 API key 不佔用間隔'
    $oldPending = $script:QuotaJobs[1].Cancellation.Token
    Start-NextQuotaQuery
    Update-QuotaResults
    Refresh-Accounts -QueryQuota
    Start-NextQuotaQuery
    Check ($oldPending.IsCancellationRequested -and $script:SentKeys.Count -eq 1) '重新整理取消待查帳號且不重設發送間隔'
    $script:NextQuotaStart = 0
    Start-NextQuotaQuery
    Update-AGQuotaResults
    Start-NextQuotaQuery
    Check ($script:SentKeys.Count -eq 2 -and $script:SentKeys[1] -eq $agList.Items[0].Name -and !$script:AGQuotaJobs.Count) '兩分頁依排入順序共用間隔，逾時未處理的排程也只發一筆'
    Check ($agList.Items[0].SubItems[5].Text -eq '稍後重試') '查詢失敗保留錯誤狀態且不顯示更新時間'
    $script:NextQuotaStart = 0
    Start-NextQuotaQuery
    Update-QuotaResults
    Check ($script:SentKeys.Count -eq 3 -and $script:QuotaJobs.Count -eq 1) '前一帳號查詢失敗仍可繼續逐筆查詢'
    $manage = $script:RosterPanel.Controls | Where-Object { $_.Text -eq '管理／刪除帳號' }
    $manage.PerformClick()
    Check ($tabs.SelectedTab -eq $agTab -and $script:CurrentViewMode -eq 'Classic') '公會管理入口返回對應產品清單'
    $agRefresh.PerformClick()
    Check ($script:AGQuotaJobs.Count -eq 1 -and $agList.Items[0].SubItems[5].Text -eq '等待查詢…') '傳統 Antigravity 分頁可手動排入查詢'

    # 固定排序與雙擊單筆查詢測試
    $dblClickMethod = [Windows.Forms.Control].GetMethod('OnMouseDoubleClick', [Reflection.BindingFlags]'Instance,NonPublic')
    function Invoke-DoubleClick($Control, [int]$X, [int]$Y, [Windows.Forms.MouseButtons]$Button = [Windows.Forms.MouseButtons]::Left) {
        $mouseArgs = [Windows.Forms.MouseEventArgs]::new($Button, 2, $X, $Y, 0)
        $dblClickMethod.Invoke($Control, [object[]]@($mouseArgs))
    }

    # 1. 經典清單固定排序（重新儲存第二筆後不重排）
    Stop-QuotaQueries
    Stop-AGQuotaQueries
    Remove-QuotaSnapshot $script:StorePath $list.Items[0].Name
    Remove-QuotaSnapshot $script:StorePath $list.Items[1].Name
    Remove-QuotaSnapshot $script:AGStorePath $agList.Items[0].Name
    $apiKey = $records[0].Key
    Remove-QuotaSnapshot $script:StorePath $apiKey
    if ([IO.File]::Exists((Get-CodexBillingPath $apiKey))) { [IO.File]::Delete((Get-CodexBillingPath $apiKey)) }

    Refresh-Accounts
    $orderBefore = @($list.Items | ForEach-Object { $_.Text }) -join ','
    Check ($orderBefore -eq 'subscription@example.invalid,subscription-second@example.invalid') 'Codex 訂閱清單採固定字母順序'
    Save-Backup $secondBytes '更新較晚的訂閱' ''
    Refresh-Accounts
    $orderAfter = @($list.Items | ForEach-Object { $_.Text }) -join ','
    Check ($orderAfter -eq $orderBefore) '重新儲存較晚帳號後 Codex 訂閱清單順序不變'

    # 2. 公會後備英雄固定排序（不依 5h 額度重排）
    Set-ViewMode 'Guild'
    $script:CurrentGuildProduct = 'Codex'
    Write-Atomic $script:AuthPath $records[0].Bytes
    Refresh-Accounts
    $list.Items[0].SubItems[2].Text = '10% (20:00)'
    $list.Items[1].SubItems[2].Text = '95% (20:00)'
    $script:LastGuildFingerprint = ''
    Update-GuildView
    $guildOrder = @($script:RosterCardControls | ForEach-Object { [string]$_.Panel.Tag })
    $expectedSubOrder = @($list.Items[0].Name, $list.Items[1].Name)
    Check (($guildOrder -join ',') -eq ($expectedSubOrder -join ',')) '公會後備英雄維持固定順序，不依 5h 額度高到低重排'

    # 3. 傳統 Codex 訂閱表格雙擊單筆查詢、空白處／右鍵略過、重複點擊防護
    Set-ViewMode 'Classic'
    $tabs.SelectedTab = $codexTab
    Refresh-Accounts
    [Windows.Forms.Application]::DoEvents()
    $script:SentKeys = @()
    $script:NextQuotaStart = 0
    $targetSub = $list.Items[1]
    $otherSub = $list.Items[0]
    $b = $targetSub.Bounds
    Invoke-DoubleClick $list ($b.Left + [int]($b.Width / 2)) ($b.Top + [int]($b.Height / 2))
    Check ($script:SentKeys.Count -eq 1 -and $script:SentKeys[0] -eq $targetSub.Name) '雙擊訂閱帳號僅發送該筆額度查詢'
    Update-QuotaResults
    Check ($targetSub.SubItems[5].Text -eq '已更新 13:00:12' -and $otherSub.SubItems[5].Text -eq '尚未查詢') '僅雙擊的訂閱帳號更新，其他維持尚未查詢'

    # 空白處與右鍵雙擊不觸發
    $script:SentKeys = @()
    $script:NextQuotaStart = 0
    $lastBounds = $list.Items[$list.Items.Count - 1].Bounds
    Invoke-DoubleClick $list 10 ($lastBounds.Bottom + 30)
    Invoke-DoubleClick $list ($otherSub.Bounds.Left + 10) ($otherSub.Bounds.Top + 4) ([Windows.Forms.MouseButtons]::Right)
    Check (!$script:SentKeys.Count -and !$script:QuotaJobs.Count) '雙擊空白處或右鍵雙擊不觸發查詢'

    # 排隊中重複雙擊不重複加入工作
    $script:NextQuotaStart = [long]::MaxValue
    Invoke-DoubleClick $list ($otherSub.Bounds.Left + 10) ($otherSub.Bounds.Top + 4)
    $jobCountFirst = $script:QuotaJobs.Count
    Invoke-DoubleClick $list ($otherSub.Bounds.Left + 10) ($otherSub.Bounds.Top + 4)
    Check ($jobCountFirst -eq 1 -and $script:QuotaJobs.Count -eq 1) '同一帳號排隊中重複雙擊不重複排入查詢'
    Stop-QuotaQueries
    $otherSub.SubItems[5].Text = '尚未查詢'

    # 4. API key 雙擊：未設定預算提示、已設定預算單查
    $script:SentKeys = @()
    $script:NextQuotaStart = 0
    $apiItem = $apiList.Items[0]
    $ab = $apiItem.Bounds
    Invoke-DoubleClick $apiList ($ab.Left + 10) ($ab.Top + [int]($ab.Height / 2))
    Check (!$script:SentKeys.Count -and !$script:QuotaJobs.Count -and $status.Text -like '*API 預算設定*') '雙擊未設定預算的 API key 不排程並顯示提示'
    Save-CodexBillingSettings $apiItem.Name 'synthetic-ui-admin' 50 18 9 45 ([TimeZoneInfo]::Local.Id) 'key' 'key_ui'
    Refresh-Accounts
    $apiItem = $apiList.Items[0]
    $ab = $apiItem.Bounds
    Invoke-DoubleClick $apiList ($ab.Left + 10) ($ab.Top + [int]($ab.Height / 2))
    Check ($script:SentKeys.Count -eq 1 -and $script:SentKeys[0] -eq $apiItem.Name) '雙擊已設定預算的 API key 僅查詢該筆費用'
    Update-QuotaResults
    Check ($apiItem.SubItems[2].Text -eq 'USD 7.25' -and $apiItem.SubItems[5].Text -eq '已更新（估算） 13:00:20') '雙擊 API key 正確更新 USD 金額與時間'

    # 5. Antigravity 雙擊單筆查詢
    $tabs.SelectedTab = $agTab
    Refresh-AGAccounts
    [Windows.Forms.Application]::DoEvents()
    $script:SentKeys = @()
    $script:NextQuotaStart = 0
    $agItem = $agList.Items[0]
    $agb = $agItem.Bounds
    Invoke-DoubleClick $agList ($agb.Left + 10) ($agb.Top + [int]($agb.Height / 2))
    Check ($script:SentKeys.Count -eq 1 -and $script:SentKeys[0] -eq $agItem.Name) '雙擊 Antigravity 帳號僅查詢該筆額度'
    Update-AGQuotaResults
    Check ($agItem.SubItems[5].Text -eq '稍後重試') '雙擊 Antigravity 查詢完成後更新狀態'

    # 6. 公會視圖雙擊後備英雄卡與先鋒卡
    Set-ViewMode 'Guild'
    $script:CurrentGuildProduct = 'Codex'
    Write-Atomic $script:AuthPath $subscriptionBytes
    Remove-QuotaSnapshot $script:StorePath $list.Items[0].Name
    Remove-QuotaSnapshot $script:StorePath $list.Items[1].Name
    Refresh-Accounts
    $script:LastGuildFingerprint = ''
    Update-GuildView
    $script:SentKeys = @()
    $script:NextQuotaStart = 0
    $firstCard = $script:RosterCardControls[0]
    Invoke-DoubleClick $firstCard.Panel 10 10
    Check ($script:SentKeys.Count -eq 1 -and $script:SentKeys[0] -eq [string]$firstCard.Panel.Tag) '公會雙擊後備英雄卡僅查詢該筆帳號'
    Update-QuotaResults
    $script:SentKeys = @()
    $script:NextQuotaStart = 0
    Invoke-DoubleClick $script:VanguardPanel 10 10
    Check ($script:SentKeys.Count -eq 1 -and $script:SentKeys[0] -eq $script:CurrentVanguardKey) '公會雙擊先鋒主將卡僅查詢目前出戰帳號'
    Update-QuotaResults

    'PASS: WinForms 啟動只載入帳號、固定排序、雙擊單筆查詢、手動查詢與個別更新時間、預算與金額、公會帳號顯示、跨分頁 3 至 6 秒間隔與取消。全程合成資料與模擬請求。'
} finally {
    if ($script:MotionTimer) { $script:MotionTimer.Stop(); $script:MotionTimer.Dispose() }
    if ($quotaTimer) { $quotaTimer.Stop(); $quotaTimer.Dispose() }
    Stop-QuotaQueries
    Stop-AGQuotaQueries
    if ($form) { $form.Dispose() }
    if ($appIcon) { $appIcon.Dispose() }
    if ($script:AppIconBig) { $script:AppIconBig.Dispose() }
    foreach ($cachedImage in $script:GuildImageCache.Values) { $cachedImage.Dispose() }
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if ((Test-Path -LiteralPath $sandbox) -and [IO.Path]::GetFullPath($sandbox).StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and (Split-Path $sandbox -Leaf) -like 'AccountManagementUiTest-*') {
        Remove-Item -LiteralPath $sandbox -Recurse -Force
    }
}
