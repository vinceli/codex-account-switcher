param([switch]$SelfTest, [string]$PreviewPath, [string]$PreviewAntigravityPath, [string]$PreviewGuildPath, [string]$PreviewGuildAGPath, [string]$PreviewWebPath, [switch]$CheckEnvironment, [string]$IsolatedAntigravityTestPath)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, System.Security
if (-not ('NativeGuiHelper' -as [type])) {
    Add-Type -ReferencedAssemblies System.Drawing, System.Windows.Forms -TypeDefinition @'
using System;
using System.Drawing;
using System.Windows.Forms;
using System.Runtime.InteropServices;

public static class NativeGuiHelper {
    [DllImport("shell32.dll", SetLastError = true)]
    public static extern int SetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] string AppID);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint PrivateExtractIcons(
        string szFileName, int nIconIndex, int cxIcon, int cyIcon,
        IntPtr[] phicon, uint[] piconid, uint nIcons, uint flags);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool DestroyIcon(IntPtr hIcon);

    [DllImport("user32.dll")]
    public static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

    public const uint WM_SETICON = 0x80;
    public const int ICON_SMALL = 0;
    public const int ICON_BIG = 1;

    public static Icon ExtractShell32Icon(int index, int size) {
        IntPtr[] h = new IntPtr[1];
        uint[] id = new uint[1];
        string shell32 = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "shell32.dll");
        uint count = PrivateExtractIcons(shell32, index, size, size, h, id, 1, 0);
        if (count > 0 && h[0] != IntPtr.Zero) {
            try {
                using (Icon ico = Icon.FromHandle(h[0])) {
                    return (Icon)ico.Clone();
                }
            } finally {
                DestroyIcon(h[0]);
            }
        }
        return null;
    }
}
'@
}

function Get-ApplicationIcon {
    $icoCandidates = @(
        (Join-Path $PSScriptRoot 'app.ico'),
        (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\app.ico')
    )
    foreach ($cand in $icoCandidates) {
        if ($cand -and (Test-Path -LiteralPath $cand)) {
            try {
                return New-Object System.Drawing.Icon($cand)
            } catch { }
        }
    }
    try {
        $extracted = [NativeGuiHelper]::ExtractShell32Icon(44, 32)
        if ($extracted) { return $extracted }
    } catch { }
    return $null
}


if (-not ('NativeGuiHelper' -as [type])) {
    Add-Type -ReferencedAssemblies System.Drawing, System.Windows.Forms -TypeDefinition @'
using System;
using System.Drawing;
using System.Windows.Forms;
using System.Runtime.InteropServices;

public static class NativeGuiHelper {
    [DllImport("shell32.dll", SetLastError = true)]
    public static extern int SetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] string AppID);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint PrivateExtractIcons(
        string szFileName, int nIconIndex, int cxIcon, int cyIcon,
        IntPtr[] phicon, uint[] piconid, uint nIcons, uint flags);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool DestroyIcon(IntPtr hIcon);

    [DllImport("user32.dll")]
    public static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

    public const uint WM_SETICON = 0x80;
    public const int ICON_SMALL = 0;
    public const int ICON_BIG = 1;

    public static Icon ExtractShell32Icon(int index, int size) {
        IntPtr[] h = new IntPtr[1];
        uint[] id = new uint[1];
        string shell32 = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "shell32.dll");
        uint count = PrivateExtractIcons(shell32, index, size, size, h, id, 1, 0);
        if (count > 0 && h[0] != IntPtr.Zero) {
            try {
                using (Icon ico = Icon.FromHandle(h[0])) {
                    return (Icon)ico.Clone();
                }
            } finally {
                DestroyIcon(h[0]);
            }
        }
        return null;
    }
}
'@
}

function Get-ApplicationIcon {
    $icoCandidates = @(
        (Join-Path $PSScriptRoot 'app.ico'),
        (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\app.ico')
    )
    foreach ($cand in $icoCandidates) {
        if ($cand -and (Test-Path -LiteralPath $cand)) {
            try {
                return New-Object System.Drawing.Icon($cand)
            } catch { }
        }
    }
    try {
        $extracted = [NativeGuiHelper]::ExtractShell32Icon(44, 32)
        if ($extracted) { return $extracted }
    } catch { }
    return $null
}
$script:StorePath = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'CodexAntigravitySwitcher'
$script:CodexPath = if ($env:CODEX_HOME) { [IO.Path]::GetFullPath($env:CODEX_HOME) } else { Join-Path $env:USERPROFILE '.codex' }
if ($IsolatedAntigravityTestPath) {
    $isolated = [IO.Path]::GetFullPath($IsolatedAntigravityTestPath)
    $normalStore = [IO.Path]::GetFullPath($script:StorePath).TrimEnd('\') + '\'
    $legacyStore = [IO.Path]::GetFullPath((Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'CodexAccountSwitcher')).TrimEnd('\') + '\'
    if ($isolated.TrimEnd('\') -ieq $normalStore.TrimEnd('\') -or $isolated.StartsWith($normalStore, [StringComparison]::OrdinalIgnoreCase) -or
        $isolated.TrimEnd('\') -ieq $legacyStore.TrimEnd('\') -or $isolated.StartsWith($legacyStore, [StringComparison]::OrdinalIgnoreCase)) {
        throw '測試資料目錄不能位於既有帳號備份目錄內。'
    }
    $script:StorePath = $isolated
    $script:CodexPath = Join-Path $isolated 'unused-codex-home'
}
$script:AuthPath = Join-Path $script:CodexPath 'auth.json'
$script:Utf8 = New-Object Text.UTF8Encoding($true)
$script:LogPath = Join-Path $script:StorePath 'switcher.log'
. (Join-Path $PSScriptRoot 'AntigravityCredential.ps1')
. (Join-Path $PSScriptRoot 'AntigravityQuota.ps1')
. (Join-Path $PSScriptRoot 'WebDashboard.ps1')
. (Join-Path $PSScriptRoot 'GuildView.ps1')
. (Join-Path $PSScriptRoot 'CodexBilling.ps1')
. (Join-Path $PSScriptRoot 'AccountWakeup.ps1')

function Write-SwitcherLog([string]$Level, [string]$Message, [string]$Detail = '') {
    try {
        if (!(Test-Path -LiteralPath $script:StorePath)) {
            [IO.Directory]::CreateDirectory($script:StorePath) | Out-Null
        }
        $timestamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff')
        $line = "[$timestamp] [$Level] $Message"
        if ($Detail) { $line += " | Detail: $Detail" }
        [IO.File]::AppendAllText($script:LogPath, "$line`r`n", $script:Utf8)
    } catch { }
}

function Write-Atomic([string]$Path, [byte[]]$Bytes) {
    $directory = [IO.Path]::GetDirectoryName($Path)
    [IO.Directory]::CreateDirectory($directory) | Out-Null
    $temp = Join-Path $directory ([guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllBytes($temp, $Bytes)
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temp, $Path) }
    } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
}

function Get-Identity([byte[]]$Bytes) {
    try {
        $auth = $script:Utf8.GetString($Bytes) | ConvertFrom-Json
        if ($auth.auth_mode -eq 'apikey' -or (!$auth.auth_mode -and $null -ne $auth.OPENAI_API_KEY)) {
            if ($auth.OPENAI_API_KEY -isnot [string] -or [string]::IsNullOrWhiteSpace($auth.OPENAI_API_KEY) -or
                $auth.OPENAI_API_KEY -match '\s' -or $auth.tokens) { throw 'apikey' }
            $sha = [Security.Cryptography.SHA256]::Create()
            try { $key = ([BitConverter]::ToString($sha.ComputeHash($script:Utf8.GetBytes('apikey:' + $auth.OPENAI_API_KEY)))).Replace('-', '').ToLowerInvariant() }
            finally { $sha.Dispose() }
            return [pscustomobject]@{ Key=$key; LegacyKey=$key; Email=('API key · ' + $key.Substring(0, 8)); Account=''; AuthMode='apikey' }
        }
        if ($auth.auth_mode -and $auth.auth_mode -ne 'chatgpt') { throw 'mode' }
        if ($auth.OPENAI_API_KEY) { throw 'mixed credentials' }
        if (!$auth.tokens.access_token -or !$auth.tokens.refresh_token -or !$auth.tokens.id_token -or !$auth.tokens.account_id) { throw 'tokens' }
        $payload = ([string]$auth.tokens.id_token).Split('.')[1].Replace('-', '+').Replace('_', '/')
        $payload = $payload.PadRight($payload.Length + ((4 - $payload.Length % 4) % 4), '=')
        $claims = $script:Utf8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json
        if (!$claims.sub) { throw 'subject' }
        $legacyIdentity = [string]$claims.sub + '|' + [string]$auth.tokens.account_id
        $email = if (![string]::IsNullOrWhiteSpace($claims.email)) { ([string]$claims.email).Trim() } else { '' }
        $identity = if ($email) { 'email:' + $email.ToLowerInvariant() } else { $legacyIdentity }
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            $key = ([BitConverter]::ToString($sha.ComputeHash($script:Utf8.GetBytes($identity)))).Replace('-', '').ToLowerInvariant()
            $legacyKey = ([BitConverter]::ToString($sha.ComputeHash($script:Utf8.GetBytes($legacyIdentity)))).Replace('-', '').ToLowerInvariant()
        }
        finally { $sha.Dispose() }
        if (!$email) { $email = '未提供電子郵件' }
        [pscustomobject]@{ Key = $key; LegacyKey = $legacyKey; Email = $email; Account = [string]$auth.tokens.account_id; AuthMode='chatgpt' }
    } catch { throw '登入檔格式不支援或已損壞。請確認為 ChatGPT 訂閱登入，或包含有效 OPENAI_API_KEY 的 API key 登入檔。' }
}

function Assert-FileStorage {
    $config = Join-Path $script:CodexPath 'config.toml'
    if (Test-Path -LiteralPath $config) {
        # ponytail: 僅接受可確認的全域設定；不猜測 TOML 的多行或特殊寫法。
        foreach ($line in [IO.File]::ReadAllLines($config)) {
            if ($line -match '^\s*\[') { break }
            if ($line -match '^\s*cli_auth_credentials_store\s*=') {
                if ($line -notmatch '^\s*cli_auth_credentials_store\s*=\s*["'']file["'']\s*(#.*)?$') {
                    throw '設定不是 file 憑證儲存模式，已停止操作。請先確認 Codex 使用 auth.json。'
                }
            }
        }
    }
    if (!(Test-Path -LiteralPath $script:AuthPath -PathType Leaf)) { throw '找不到 auth.json。請先在 Codex 登入，並確認使用檔案儲存憑證。' }
}

function Read-Current {
    Assert-FileStorage
    $bytes = [IO.File]::ReadAllBytes($script:AuthPath)
    $identity = Get-Identity $bytes
    [pscustomobject]@{ Bytes = $bytes; Identity = $identity }
}

function Read-Backup([string]$Path) {
    try {
        $plain = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($Path), $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)
        $record = $script:Utf8.GetString($plain) | ConvertFrom-Json
        $bytes = [Convert]::FromBase64String($record.Auth)
        $identity = Get-Identity $bytes
        if ($record.Key -notin @($identity.Key, $identity.LegacyKey)) { throw 'identity' }
        $display = if ($identity.AuthMode -eq 'apikey' -and $record.Name) { [string]$record.Name + ' (' + $identity.Email + ')' } else { $identity.Email }
        [pscustomobject]@{ Name = [string]$record.Name; Key = $identity.Key; StoredKey = [string]$record.Key; Email = $display; AuthMode=$identity.AuthMode; Saved = [string]$record.Saved; Bytes = $bytes; Path = $Path }
    } catch { throw '無法解密或驗證備份。備份只能由原本的 Windows 使用者開啟。' }
}

function Get-AccountBackups([switch]$Antigravity, [ref]$BadCount) {
    $store = if ($Antigravity) { $script:AGStorePath } else { $script:StorePath }
    $records = @(
        foreach ($file in @(Get-ChildItem -LiteralPath $store -Filter '*.bin' -File -ErrorAction SilentlyContinue)) {
            try {
                if ($Antigravity) { Read-AGBackup $file.FullName }
                else { Read-Backup $file.FullName }
            } catch { if ($BadCount) { $BadCount.Value++ } }
        }
    )
    $records | Sort-Object @{ Expression='Saved'; Descending=$true },
        @{ Expression={ $_.Path -ieq (Join-Path $store ($_.Key + '.bin')) }; Descending=$true }, Path |
        Group-Object Key | ForEach-Object { $_.Group[0] } |
        Sort-Object @{ Expression={ ([string]$_.Email).ToLowerInvariant() } }, Key
}

function Import-LegacyCodexBackups([string]$LegacyStore) {
    if (!(Test-Path -LiteralPath $LegacyStore -PathType Container)) { return 0 }
    $sources = @(
        foreach ($file in @(Get-ChildItem -LiteralPath $LegacyStore -Filter '*.bin' -File)) {
            $record = Read-Backup $file.FullName
            if ($file.BaseName -cne $record.StoredKey) { throw '舊版備份檔名與帳號身分不符，已停止繼承。' }
            [pscustomobject]@{ Source=$file.FullName; Name=$file.Name; Key=$record.Key; Saved=$record.Saved; Bytes=$record.Bytes }
        }
    )
    if (!$sources.Count) { return 0 }
    [IO.Directory]::CreateDirectory($script:StorePath) | Out-Null
    $imported = 0
    $existingKeys = @{}
    foreach ($record in @(Get-AccountBackups)) { $existingKeys[$record.Key] = $true }
    foreach ($source in @($sources | Sort-Object Saved -Descending)) {
        if ($existingKeys.ContainsKey($source.Key)) { continue }
        if (Test-Path -LiteralPath (Join-Path $script:StorePath ($source.Key + '.deleted'))) { continue }
        $target = Join-Path $script:StorePath $source.Name
        if (Test-Path -LiteralPath $target) { continue }
        $temp = Join-Path $script:StorePath ([guid]::NewGuid().ToString('N') + '.tmp')
        try {
            [IO.File]::Copy($source.Source, $temp, $false)
            $copy = Read-Backup $temp
            if ($copy.Key -ne $source.Key -or [Convert]::ToBase64String($copy.Bytes) -ne [Convert]::ToBase64String($source.Bytes)) {
                throw '繼承備份驗證失敗。'
            }
            [IO.File]::Move($temp, $target)
            $existingKeys[$source.Key] = $true
            $imported++
        } finally {
            if (Test-Path -LiteralPath $temp) { [IO.File]::Delete($temp) }
        }
    }
    return $imported
}

function Save-Backup([byte[]]$Bytes, [string]$Name, [string]$Path) {
    $identity = Get-Identity $Bytes
    if ([string]::IsNullOrWhiteSpace($Name) -or $Name.Length -gt 80) { throw '請輸入 1 至 80 字的帳號名稱。' }
    if (!$Path) { $Path = Join-Path $script:StorePath ($identity.Key + '.bin') }
    $json = @{ Name = $Name.Trim(); Key = $identity.Key; Saved = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); Auth = [Convert]::ToBase64String($Bytes) } | ConvertTo-Json -Compress
    $cipher = [Security.Cryptography.ProtectedData]::Protect($script:Utf8.GetBytes($json), $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)
    Write-Atomic $Path $cipher
    $verified = Read-Backup $Path
    if ([Convert]::ToBase64String($verified.Bytes) -ne [Convert]::ToBase64String($Bytes)) { throw '備份驗證失敗，已停止操作。' }
    if ([IO.Path]::GetFullPath($Path) -ieq (Join-Path $script:StorePath ($identity.Key + '.bin'))) {
        [IO.File]::Delete((Join-Path $script:StorePath ($identity.Key + '.deleted')))
    }
    Write-SwitcherLog 'INFO' '儲存帳號備份' "Mode=$($identity.AuthMode), Key=$($identity.Key), Path=$Path"
}

function Backup-Current([object]$Current, [string]$Name) {
    $path = Join-Path $script:StorePath ($Current.Identity.Key + '.bin')
    if (!$Name) {
        if (Test-Path -LiteralPath (Join-Path $script:StorePath ($Current.Identity.Key + '.deleted'))) { return }
        $existing = Get-AccountBackups | Where-Object { $_.Key -eq $Current.Identity.Key }
        $Name = if ($existing) { $existing.Name } else { '自動備份 ' + $Current.Identity.Email }
    }
    Save-Backup $Current.Bytes $Name $path
}

function Save-CodexApiKey([string]$ApiKey, [string]$Name) {
    $bytes = $script:Utf8.GetBytes((@{ auth_mode='apikey'; OPENAI_API_KEY=$ApiKey.Trim() } | ConvertTo-Json -Compress))
    Save-Backup $bytes $Name ''
}

function Show-CodexApiKeyDialog {
    if ($IsolatedAntigravityTestPath) { throw '獨立 Antigravity 測試模式不提供 Codex API key 儲存。' }
    $dialog = New-Object Windows.Forms.Form
    $dialog.Text = '新增 Codex API key'
    $dialog.ClientSize = New-Object Drawing.Size(480, 235)
    $dialog.StartPosition = 'CenterParent'
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox = $false; $dialog.MinimizeBox = $false
    $nameLabel = New-Object Windows.Forms.Label
    $nameLabel.Text = '識別名稱'; $nameLabel.SetBounds(18, 18, 100, 22)
    $nameInput = New-Object Windows.Forms.TextBox
    $nameInput.SetBounds(120, 16, 340, 25); $nameInput.MaxLength = 80; $nameInput.Text = 'API key'
    $keyLabel = New-Object Windows.Forms.Label
    $keyLabel.Text = 'API key'; $keyLabel.SetBounds(18, 60, 100, 22)
    $keyInput = New-Object Windows.Forms.TextBox
    $keyInput.SetBounds(120, 58, 340, 25); $keyInput.UseSystemPasswordChar = $true
    $hint = New-Object Windows.Forms.Label
    $hint.SetBounds(18, 100, 442, 60)
    $hint.Text = '以 Windows DPAPI 加密儲存，儲存後可從清單切換。此操作不變更目前登入；API key 不適用訂閱帳號的五小時／每週額度查詢。'
    $ok = New-Object Windows.Forms.Button
    $ok.Text = '儲存'; $ok.SetBounds(272, 185, 90, 32)
    $ok.Add_Click({
        try {
            Save-CodexApiKey $keyInput.Text $nameInput.Text
            $dialog.DialogResult = [Windows.Forms.DialogResult]::OK
        } catch { [Windows.Forms.MessageBox]::Show($_.Exception.Message, '無法儲存', 'OK', 'Warning') | Out-Null }
    })
    $cancel = New-Object Windows.Forms.Button
    $cancel.Text = '取消'; $cancel.SetBounds(372, 185, 90, 32); $cancel.DialogResult = 'Cancel'
    $dialog.AcceptButton = $ok; $dialog.CancelButton = $cancel
    $dialog.Controls.AddRange(@($nameLabel,$nameInput,$keyLabel,$keyInput,$hint,$ok,$cancel))
    try {
        if ($dialog.ShowDialog($form) -eq 'OK') { Set-Status '已加密儲存 API key；選取該筆後可切換並重新啟動。' }
    } finally { $keyInput.Clear(); $dialog.Dispose() }
}

function Remove-AccountBackup([string]$Path, [switch]$Antigravity) {
    $store = [IO.Path]::GetFullPath($(if ($Antigravity) { $script:AGStorePath } else { $script:StorePath })).TrimEnd('\')
    $fullPath = [IO.Path]::GetFullPath($Path)
    if ([IO.Path]::GetDirectoryName($fullPath) -ine $store -or [IO.Path]::GetExtension($fullPath) -ine '.bin') {
        throw '只能刪除所選產品備份目錄內的帳號備份。'
    }
    $target = if ($Antigravity) { Read-AGBackup $fullPath } else { Read-Backup $fullPath }
    $paths = @(
        foreach ($file in @(Get-ChildItem -LiteralPath $store -File)) {
            if ($file.Extension -ine '.bin' -and $file.Name -ine 'last-switch.rollback') { continue }
            if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw '備份不可使用連結檔案，已停止刪除。' }
            try { $record = if ($Antigravity) { Read-AGBackup $file.FullName } else { Read-Backup $file.FullName } }
            catch { continue }
            if ($record.Key -eq $target.Key) { $file.FullName }
        }
    )
    Write-Atomic (Join-Path $store ($target.Key + '.deleted')) ([byte[]]@(1))
    Remove-QuotaSnapshot $store $target.Key
    foreach ($backupPath in $paths) { [IO.File]::Delete($backupPath) }
    if (!$Antigravity) {
        $billingPath = Get-CodexBillingPath $target.Key
        if ([IO.File]::Exists($billingPath)) { [IO.File]::Delete($billingPath) }
    }
    Write-SwitcherLog 'INFO' '已刪除帳號備份' "Antigravity=$Antigravity, Key=$($target.Key), Count=$($paths.Count)"
}

function Confirm-AccountDeletion([string]$Path, [switch]$Antigravity) {
    $record = if ($Antigravity) { Read-AGBackup $Path } else { Read-Backup $Path }
    $product = if ($Antigravity) { 'Antigravity' } else { 'Codex' }
    $answer = [Windows.Forms.MessageBox]::Show("確定刪除 $product 備份「$($record.Email)」？`r`n`r`n將刪除此帳號的所有本工具備份及相符還原點，無法復原。`r`n不會登出、撤銷憑證或變更目前登入、工作區與對話。舊版工具原件保留，但不會再次自動匯入。", '刪除已儲存帳號', 'YesNo', 'Warning', 'Button2')
    if ($answer -ne 'Yes') { return }
    Remove-AccountBackup $Path -Antigravity:$Antigravity
    Set-Status "已刪除 $product 帳號備份；目前登入維持原狀。"
}

function Get-CodexCliPath {
    $binDir = Join-Path $env:LOCALAPPDATA 'OpenAI\Codex\bin'
    if (Test-Path -LiteralPath $binDir) {
        $candidate = Get-ChildItem -LiteralPath $binDir -Filter 'codex.exe' -Recurse -File -ErrorAction SilentlyContinue |
            Sort-Object { (Get-Item $_.FullName).LastWriteTime } -Descending |
            Select-Object -First 1
        if ($candidate) { return $candidate.FullName }
    }
    $cmd = Get-Command 'codex.exe' -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    throw '找不到 codex.exe 命令列工具，無法執行登入流程。'
}

function Get-DesktopApp {
    $package = Get-AppxPackage -Name 'OpenAI.Codex' | Select-Object -First 1
    if (!$package) { throw '找不到 OpenAI.Codex Windows 安裝套件。此版本工具支援目前電腦的 Microsoft Store 安裝方式。' }
    $manifest = $package | Get-AppxPackageManifest
    $application = @($manifest.Package.Applications.Application) | Where-Object { $_.Executable -match '(ChatGPT|Codex)\.exe$' } | Select-Object -First 1
    if (!$application) { throw '無法辨識 Codex 啟動入口。' }
    [pscustomobject]@{ Root = $package.InstallLocation.TrimEnd('\') + '\'; Id = $package.PackageFamilyName + '!' + $application.Id }
}

function Get-DesktopProcesses([object]$App) {
    @(Get-CimInstance Win32_Process | Where-Object {
        $_.ExecutablePath -and $_.ExecutablePath.StartsWith($App.Root, [StringComparison]::OrdinalIgnoreCase)
    })
}

function Assert-NoOtherClients([object]$App, [object[]]$Processes) {
    $owned = New-Object 'Collections.Generic.HashSet[int]'
    foreach ($item in $Processes) {
        if ($item.ExecutablePath -and $item.ExecutablePath.StartsWith($App.Root, [StringComparison]::OrdinalIgnoreCase)) { [void]$owned.Add([int]$item.ProcessId) }
    }
    do {
        $changed = $false
        foreach ($item in $Processes) {
            if ($owned.Contains([int]$item.ParentProcessId) -and $owned.Add([int]$item.ProcessId)) { $changed = $true }
        }
    } while ($changed)
    $others = @($Processes | Where-Object { $_.Name -ieq 'codex.exe' -and !$owned.Contains([int]$_.ProcessId) })
    if ($others.Count) { throw '另有 Codex CLI、IDE 或獨立背景服務正在執行。請先關閉這些用戶端，再切換帳號。' }
    return ,$owned
}

function Stop-Desktop([object]$App) {
    $all = @(Get-CimInstance Win32_Process)
    $owned = Assert-NoOtherClients $App $all
    $tracked = @($all | Where-Object { $owned.Contains([int]$_.ProcessId) })
    foreach ($item in $tracked) {
        if ($item.ExecutablePath -and $item.ExecutablePath.StartsWith($App.Root, [StringComparison]::OrdinalIgnoreCase)) {
            $process = Get-Process -Id $item.ProcessId -ErrorAction SilentlyContinue
            if ($process -and $process.MainWindowHandle -ne 0) { [void]$process.CloseMainWindow() }
        }
    }
    $deadline = (Get-Date).AddSeconds(8)
    do {
        Start-Sleep -Milliseconds 250
        $remaining = @(Get-DesktopProcesses $App)
    } while ($remaining.Count -and (Get-Date) -lt $deadline)
    # 使用 PID 加建立時間，避免關閉到重複使用相同 PID 的其他程式。
    $now = @(Get-CimInstance Win32_Process)
    foreach ($item in $tracked) {
        $live = $now | Where-Object { $_.ProcessId -eq $item.ProcessId -and $_.CreationDate -eq $item.CreationDate }
        if ($live) { Stop-Process -Id $item.ProcessId -Force -ErrorAction SilentlyContinue }
    }
    Start-Sleep -Milliseconds 500
    if (@(Get-DesktopProcesses $App).Count -or @(Get-Process -Name codex -ErrorAction SilentlyContinue).Count) {
        throw 'Codex 程序尚未完全結束，沒有替換 auth.json。請關閉剩餘程序後重試。'
    }
}

function Start-Desktop([object]$App) {
    Start-Process -FilePath (Join-Path $env:WINDIR 'explorer.exe') -ArgumentList ('shell:AppsFolder\' + $App.Id) -WindowStyle Hidden | Out-Null
    $deadline = (Get-Date).AddSeconds(15)
    do {
        Start-Sleep -Milliseconds 500
        if (@(Get-DesktopProcesses $App).Count) { return }
    } while ((Get-Date) -lt $deadline)
    throw '憑證已替換，但未偵測到 Codex 啟動。請從開始功能表開啟 Codex；需要還原時使用「還原上次切換」。'
}

function Install-Auth([byte[]]$Target) {
    $null = Get-Identity $Target
    $current = Read-Current
    Backup-Current $current ''
    Save-Backup $current.Bytes '切換前還原點' (Join-Path $script:StorePath 'last-switch.rollback')
    try {
        Write-Atomic $script:AuthPath $Target
        $check = Read-Current
        if ([Convert]::ToBase64String($check.Bytes) -ne [Convert]::ToBase64String($Target)) { throw '驗證失敗' }
    } catch {
        Write-Atomic $script:AuthPath $current.Bytes
        throw '替換憑證失敗，已恢復原始 auth.json。'
    }
}

function Stop-OutgoingQuota($Key, [switch]$Antigravity) {
    $jobs = if ($Antigravity) { $script:AGQuotaJobs } else { $script:QuotaJobs }
    foreach ($job in $jobs) {
        if (!$job.Outgoing -or $job.Key -ne $Key) { continue }
        $job.Cancellation.Cancel()
        $job.Cancellation.Dispose()
        if ($Antigravity) { $script:AGQuotaJobs = @($script:AGQuotaJobs | Where-Object { $_ -ne $job }) }
        else { $script:QuotaJobs = @($script:QuotaJobs | Where-Object { $_ -ne $job }) }
    }
}

function Update-OutgoingQuota($Current, [switch]$Antigravity) {
    if (!$Current) { return }
    $key = $Current.Identity.Key
    try {
        Stop-OutgoingQuota $key -Antigravity:$Antigravity
        if ($Antigravity) {
            if (!$agList.Items.ContainsKey($key)) { return }
            $count = $script:AGQuotaJobs.Count
            Start-AGQuotaQuery $Current.Entry.Blob $key
            $pending = $script:AGQuotaJobs[$count]
        } else {
            $count = $script:QuotaJobs.Count
            if ($Current.Identity.AuthMode -eq 'apikey') {
                if (!$apiList.Items.ContainsKey($key)) { return }
                Start-CodexBillingQuery $key $apiList.Items[$key]
            } elseif ($list.Items.ContainsKey($key)) {
                Start-QuotaQuery $Current.Bytes $key
            }
            $pending = $script:QuotaJobs[$count]
        }
        if (!$pending) { return }
        $pending | Add-Member -NotePropertyName Outgoing -NotePropertyValue $true
        $pending.Order = -1
        Start-NextQuotaQuery
    } catch {
        Write-SwitcherLog 'WARN' '切換前無法更新額度，繼續切換。'
    }
}

function Switch-Account([string]$Path) {
    $target = Read-Backup $Path
    $current = Read-Current
    if ($target.Key -eq $current.Identity.Key -and $Path -notlike '*.rollback') { throw '目前已是這個帳號；請使用「儲存目前帳號」更新備份。' }
    $app = Get-DesktopApp
    $null = Assert-NoOtherClients $app @(Get-CimInstance Win32_Process)
    $answer = [Windows.Forms.MessageBox]::Show("即將切換至「$($target.Name)」。`r`n`r`n只替換 auth.json 並關閉、重開 Codex，不執行登出。`r`n執行中的任務會中斷，請先完成或停止任務。`r`n若這份備份曾被登出撤銷，必須重新登入並儲存。`r`n是否繼續？", '切換帳號', 'YesNo', 'Warning')
    if ($answer -ne 'Yes') { return }
    Write-SwitcherLog 'INFO' '執行切換帳號' "From=$($current.Identity.Email) ($($current.Identity.Key)) -> To=$($target.Name) ($($target.Email), $($target.Key))"
    Update-OutgoingQuota $current
    Set-Status '正在關閉 Codex、更新備份並切換…'
    Stop-Desktop $app
    Write-SwitcherLog 'INFO' 'Codex Desktop 程序已終止'
    try {
        Install-Auth $target.Bytes
        Write-SwitcherLog 'INFO' 'auth.json 替換驗證成功' "TargetKey=$($target.Key)"
    }
    catch {
        $failure = $_
        Write-SwitcherLog 'ERROR' 'auth.json 替換失敗' "$($failure.Exception.Message)"
        try { Start-Desktop $app } catch { }
        throw $failure
    }
    Start-Desktop $app
    Write-SwitcherLog 'INFO' 'Codex Desktop 已重新啟動' "AppId=$($app.Id)"
    Set-Status '已替換憑證並啟動 Codex。請在 Codex 帳號選單確認實際登入狀態。'
}

function Prompt-AccountName([string]$DefaultName, [string]$Email) {
    $dialog = New-Object Windows.Forms.Form
    if ($form -and $form.Icon) { $dialog.Icon = $form.Icon; $dialog.ShowIcon = $true }
    $dialog.Text = '儲存登入帳號'
    $dialog.ClientSize = New-Object Drawing.Size(420, 160)
    $dialog.StartPosition = 'CenterParent'
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 10)
    $dialog.BackColor = [Drawing.Color]::FromArgb(247,248,250)

    $lbl = New-Object Windows.Forms.Label
    $lbl.Text = "已完成授權：$Email`r`n請輸入此帳號在工具中的自訂名稱："
    $lbl.SetBounds(20, 15, 380, 40)
    $dialog.Controls.Add($lbl)

    $txt = New-Object Windows.Forms.TextBox
    $txt.Text = $DefaultName
    $txt.SetBounds(20, 60, 380, 28)
    $txt.MaxLength = 80
    $dialog.Controls.Add($txt)

    $btnOk = New-Object Windows.Forms.Button
    $btnOk.Text = '確定儲存'
    $btnOk.DialogResult = [Windows.Forms.DialogResult]::OK
    $btnOk.SetBounds(210, 105, 95, 32)
    $dialog.Controls.Add($btnOk)
    $dialog.AcceptButton = $btnOk

    $btnCancel = New-Object Windows.Forms.Button
    $btnCancel.Text = '略過'
    $btnCancel.DialogResult = [Windows.Forms.DialogResult]::Cancel
    $btnCancel.SetBounds(315, 105, 85, 32)
    $dialog.Controls.Add($btnCancel)
    $dialog.CancelButton = $btnCancel

    $result = $dialog.ShowDialog($form)
    $name = $txt.Text.Trim()
    $dialog.Dispose()

    if ($result -ne [Windows.Forms.DialogResult]::OK -or [string]::IsNullOrWhiteSpace($name)) {
        return $null
    }
    return $name
}

function Start-GuidedLogin {
    $cliPath = Get-CodexCliPath
    $app = Get-DesktopApp
    $null = Assert-NoOtherClients $app @(Get-CimInstance Win32_Process)

    try {
        $current = Read-Current
        Backup-Current $current ''
    } catch { }

    $msg = "即將啟動瀏覽器授權登入流程。`r`n`r`n" +
           "【★ 雙帳號共存防失效須知 ★】`r`n" +
           "Team/Enterprise 工作空間不支援裝置代碼，請走瀏覽器授權：`r`n`r`n" +
           "1. 視窗開啟授權頁面後，【絕對不要點選網頁上的登出 (Log out)】！`r`n" +
           "2. 請直接「複製網址列的完整網址」，按 Ctrl+Shift+N 開啟「無痕視窗」貼上前往。`r`n" +
           "3. 於無痕視窗登入您的新帳號，授權完成後直接關閉無痕視窗即可。`r`n`r`n" +
           "如此一來，既有帳號的 Refresh Token 便能完整保留，不再被雲端註銷！`r`n`r`n" +
           "是否立即開始？"
    $confirm = [Windows.Forms.MessageBox]::Show($msg, '引導登入新帳號', 'YesNo', 'Information')
    if ($confirm -ne 'Yes') { return }

    Write-SwitcherLog 'INFO' '發起引導登入新帳號流程' "CLI=$cliPath, Mode=StandardBrowser"
    Set-Status '正在關閉 Codex Desktop 並準備登入…'
    Stop-Desktop $app

    Set-Status '請複製授權網址至無痕視窗完成登入…'
    $authBefore = if (Test-Path -LiteralPath $script:AuthPath) { [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:AuthPath)) } else { '' }

    $loginCmd = "`$host.UI.RawUI.WindowTitle = 'Codex 登入授權精靈'; " +
                "Write-Host '================================================================' -ForegroundColor Cyan; " +
                "Write-Host '【雙帳號共存重要指引】請勿在預設瀏覽器中按「登出」！' -ForegroundColor Red; " +
                "Write-Host '1. 系統已自動開啟預設瀏覽器。' -ForegroundColor Gray; " +
                "Write-Host '2. 請直接複製網址列的完整網址 (Ctrl+L -> Ctrl+C)。' -ForegroundColor Yellow; " +
                "Write-Host '3. 按 Ctrl+Shift+N 開啟「無痕視窗」，貼上網址前往並登入！' -ForegroundColor Green; " +
                "Write-Host '4. 在無痕視窗完成登入後，此視窗將自動關閉，切換器自動完成儲存。' -ForegroundColor Cyan; " +
                "Write-Host '================================================================' -ForegroundColor Cyan; " +
                "& '$cliPath' login; " +
                "if (`$LASTEXITCODE -ne 0) { Write-Host '登入未完成或發生錯誤。' -ForegroundColor Red; Start-Sleep -Seconds 3 }"

    $proc = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-Command', $loginCmd) -PassThru -Wait
    Write-SwitcherLog 'INFO' '登入終端已結束' "ExitCode=$($proc.ExitCode)"

    try {
        $newCurrent = Read-Current
    } catch {
        Write-SwitcherLog 'WARN' '引導登入後無法讀取有效憑證' "$($_.Exception.Message)"
        throw '未偵測到有效的登入憑證或登入流程已取消。'
    }

    $authAfter = [Convert]::ToBase64String($newCurrent.Bytes)
    if ($authBefore -and $authBefore -eq $authAfter) {
        Write-SwitcherLog 'WARN' '登入憑證未變更'
        Set-Status '登入憑證未變更（登入被取消或未更新）。'
        return
    }

    $customName = $newCurrent.Identity.Email

    Backup-Current $newCurrent $customName
    Write-SwitcherLog 'INFO' '引導登入帳號儲存完成' "Name=$customName, Email=$($newCurrent.Identity.Email), Key=$($newCurrent.Identity.Key)"
    Refresh-Accounts

    $reopen = [Windows.Forms.MessageBox]::Show("帳號「$customName」已成功登入並加密儲存！`r`n`r`n是否立即啟動 Codex Desktop？", '登入成功', 'YesNo', 'Information')
    if ($reopen -eq 'Yes') {
        Start-Desktop $app
        Write-SwitcherLog 'INFO' '引導登入後啟動 Codex Desktop'
        Set-Status "已啟動 Codex Desktop（目前使用：$($newCurrent.Identity.Email)）。"
    } else {
        Set-Status "帳號「$customName」已完成儲存。隨時可點選「切換並重新啟動」。"
    }
}

function Initialize-QuotaClient {
    if ('CodexSwitcher.QuotaClient' -as [type]) { return }
    Add-Type -AssemblyName System.Net.Http
    Add-Type -ReferencedAssemblies System.Net.Http -TypeDefinition @'
using System;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Threading;
using System.Threading.Tasks;
namespace CodexSwitcher {
    public sealed class QuotaReply {
        public string Status;
        public string Json;
        public DateTimeOffset ReceivedAt;
    }
    public static class QuotaClient {
        public static async Task<QuotaReply> Fetch(string token, string account,
            CancellationToken cancellation, HttpMessageHandler handler) {
            try {
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                using (var client = new HttpClient(handler ?? new HttpClientHandler {
                    AllowAutoRedirect = false, UseCookies = false
                }))
                using (var request = new HttpRequestMessage(HttpMethod.Get,
                    "https://chatgpt.com/backend-api/wham/usage")) {
                    client.Timeout = TimeSpan.FromSeconds(3);
                    client.MaxResponseContentBufferSize = 256 * 1024;
                    request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
                    request.Headers.Add("ChatGPT-Account-Id", account);
                    request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
                    using (var response = await client.SendAsync(request,
                        HttpCompletionOption.ResponseContentRead, cancellation).ConfigureAwait(false)) {
                        int code = (int)response.StatusCode;
                        if (code != 200) return new QuotaReply { Status = "HTTP " + code };
                        return new QuotaReply {
                            Status = "OK", ReceivedAt = DateTimeOffset.UtcNow,
                            Json = await response.Content.ReadAsStringAsync().ConfigureAwait(false)
                        };
                    }
                }
            } catch (OperationCanceledException) {
                return new QuotaReply { Status = cancellation.IsCancellationRequested ? "Canceled" : "Timeout" };
            } catch {
                // Never return exception text, headers, or credentials to the UI/log.
                return new QuotaReply { Status = "NetworkError" };
            }
        }
    }
}
'@
}

function Format-QuotaWindow($Window, [DateTimeOffset]$ReceivedAt, [switch]$IsPrimary) {
    if ($null -eq $Window) { return [pscustomobject]@{ Text='未提供'; Detail='未提供此窗口'; Remaining=$null } }
    $duration = '週期未知'
    $seconds = 0.0
    if ([double]::TryParse([string]$Window.limit_window_seconds, [ref]$seconds) -and $seconds -gt 0) {
        $duration = if ($seconds % 86400 -eq 0) { "$($seconds / 86400)d" }
                    elseif ($seconds % 3600 -eq 0) { "$($seconds / 3600)h" }
                    else { "$([Math]::Round($seconds / 60, 1))m" }
    }
    $remaining = '未知'
    $remainingValue = $null
    $used = 0.0
    if ($null -ne $Window.used_percent -and [double]::TryParse([string]$Window.used_percent, [ref]$used) -and
        ![double]::IsNaN($used) -and ![double]::IsInfinity($used)) {
        $remainingValue = [Math]::Round([Math]::Max(0.0, [Math]::Min(100.0, 100.0 - $used)), 1)
        $remaining = "$remainingValue%"
    }
    $reset = $null
    $value = 0L
    if ($null -ne $Window.reset_at -and [long]::TryParse([string]$Window.reset_at, [ref]$value) -and $value -gt 0) {
        try { $reset = [DateTimeOffset]::FromUnixTimeSeconds($value) } catch { }
    } elseif ($null -ne $Window.reset_after_seconds -and [long]::TryParse([string]$Window.reset_after_seconds, [ref]$value) -and $value -ge 0) {
        try { $reset = $ReceivedAt.AddSeconds($value) } catch { }
    }
    $countdown = '重置未知'
    $detail = "$duration / 剩餘 $remaining / 重置時間未知"
    if ($null -ne $reset) {
        $minutes = [Math]::Ceiling(($reset - [DateTimeOffset]::UtcNow).TotalMinutes)
        if ($minutes -le 0) {
            $countdown = '待重新整理'
        } else {
            $is5h = $IsPrimary -or ($duration -eq '5h') -or ($seconds -gt 0 -and $seconds -le 18000)
            $showResetTime = $is5h -or ($minutes -lt 720)
            if ($showResetTime) {
                $localReset = $reset.ToLocalTime()
                $countdown = if ($localReset.Date -eq [DateTime]::Today) {
                    $localReset.ToString('HH:mm')
                } else {
                    $localReset.ToString('MM/dd HH:mm')
                }
            } else {
                $countdown = if ($minutes -ge 1440) {
                    "$([Math]::Round($minutes / 1440, 1))d"
                } else {
                    '{0}h{1:00}m' -f [Math]::Floor($minutes / 60), ($minutes % 60)
                }
            }
        }
        $detail = "$duration / 剩餘 $remaining / 重置 $($reset.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss zzz'))"
    }
    [pscustomobject]@{ Text="$remaining ($countdown)"; Detail=$detail; Remaining=$remainingValue; ResetAt=$reset }
}

function Get-QuotaColor($Remaining) {
    if ($null -eq $Remaining) { return [Drawing.Color]::DimGray }
    if ($Remaining -le 0) { return [Drawing.Color]::Firebrick }
    if ($Remaining -lt 30) { return [Drawing.Color]::DarkOrange }
    if ($Remaining -lt 70) { return [Drawing.Color]::ForestGreen }
    return [Drawing.Color]::RoyalBlue
}

function ConvertFrom-QuotaReply($Reply) {
    $result = [pscustomobject]@{ Plan='—'; Primary='未知'; Secondary='未知'; PrimaryRemaining=$null; SecondaryRemaining=$null; PrimaryResetAt=$null; Status='查詢失敗'; Detail=''; UpdatedAt=$null }
    if ($Reply.Status -ne 'OK') {
        $result.Status = switch ($Reply.Status) {
            'HTTP 401' { '需重新授權' }
            'HTTP 403' { '存取受限' }
            'HTTP 429' { '稍後重試' }
            'Timeout' { '查詢逾時' }
            'Canceled' { '已取消' }
            'NetworkError' { '連線失敗' }
            default { '服務無法使用' }
        }
        $result.Detail = if ($Reply.Status -eq 'HTTP 401') { '憑證可能過期或已失效；請重新登入並儲存。不會自動換發 Token 或修改備份。' } else { $result.Status }
        return $result
    }
    try {
        $data = $Reply.Json | ConvertFrom-Json
        if (!$data.rate_limit -and !$data.plan_type -and !$data.additional_rate_limits) { throw 'schema' }
        if ($data.plan_type -is [string]) { $result.Plan = $data.plan_type }
                $primary = Format-QuotaWindow $data.rate_limit.primary_window $Reply.ReceivedAt -IsPrimary
        $secondary = Format-QuotaWindow $data.rate_limit.secondary_window $Reply.ReceivedAt
        if ($null -ne $secondary.Remaining -and $secondary.Remaining -le 0) {
            $primary.Remaining = 0
            $primary.Text = '0% (-)'
            $primary.Detail = ($primary.Detail -replace '/ 剩餘 (?:未知|[\d.]+%) /', '/ 剩餘 0% /') + '（週額度已用盡）'
        }
        $result.Primary = $primary.Text; $result.Secondary = $secondary.Text
        $result.PrimaryRemaining = $primary.Remaining; $result.SecondaryRemaining = $secondary.Remaining
        $result.PrimaryResetAt = if ($null -ne $secondary.Remaining -and $secondary.Remaining -le 0) { $null } else { $primary.ResetAt }
        $result.Status = '已更新'
        $details = @("查詢時間：$($Reply.ReceivedAt.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss'))", "主要：$($primary.Detail)", "次要：$($secondary.Detail)")
        foreach ($extra in @($data.additional_rate_limits)) {
            if ($null -eq $extra) { continue }
            $label = if ($extra.limit_name) { [string]$extra.limit_name } else { '其他額度' }
            $a = Format-QuotaWindow $extra.rate_limit.primary_window $Reply.ReceivedAt
            $b = Format-QuotaWindow $extra.rate_limit.secondary_window $Reply.ReceivedAt
            $details += "$label / $($a.Detail)；$($b.Detail)"
            $result.Status = '已更新／多額度'
        }
        $result.Detail = $details -join "`r`n"
        $result.UpdatedAt = $Reply.ReceivedAt
    } catch { $result.Status = '格式不支援'; $result.Detail = '服務回傳格式無法辨識，未修改憑證。' }
    return $result
}

$script:QuotaJobs = @()
$script:QuotaGeneration = 0
$script:QuotaOrder = 0
$script:NextQuotaStart = 0

function Start-NextQuotaQuery {
    if ($form.IsDisposed -or $form.Disposing -or [Diagnostics.Stopwatch]::GetTimestamp() -lt $script:NextQuotaStart) { return }

    # 兩個分頁共用發送間隔，尚未發送的工作仍由各分頁負責取消。
    $next = $null
    foreach ($job in ($script:QuotaJobs + $script:AGQuotaJobs)) {
        if (!$job.Task -and (!$next -or $job.Order -lt $next.Order)) { $next = $job }
    }
    if (!$next) { return }

    try {
        switch ($next.Kind) {
            'Codex' {
                $item = $list.Items[$next.Key]
                Start-CodexQuotaRequest $next
            }
            'Antigravity' {
                $item = $agList.Items[$next.Key]
                Start-AGQuotaRequest $next
            }
            'Billing' {
                $item = $apiList.Items[$next.Key]
                $next.QueriedAt = [DateTimeOffset]::UtcNow
                Start-CodexBillingPage $next ''
            }
        }
        $item.SubItems[5].Text = if ($next.Kind -eq 'Billing') { '費用查詢中…' } else { '查詢中…' }
    } catch {
        $next.Task = [Threading.Tasks.Task]::FromResult([pscustomobject]@{ Status='NetworkError' })
    } finally {
        if ($next.Kind -ne 'Billing') { $next.Request = $null }
    }
    $delay = Get-Random -Minimum 3 -Maximum 7
    $script:NextQuotaStart = [Diagnostics.Stopwatch]::GetTimestamp() + $delay * [Diagnostics.Stopwatch]::Frequency
}

function Stop-QuotaQueries([switch]$KeepOutgoing) {
    $script:QuotaGeneration++
    $keep = @()
    foreach ($job in $script:QuotaJobs) {
        if ($KeepOutgoing -and ($job.Outgoing -or $job.AutoWakeup) -and ($job.Kind -ne 'Billing' -or $job.Period.End -gt [DateTimeOffset]::UtcNow)) {
            $job.Generation = $script:QuotaGeneration
            $keep += $job
        } else {
            $job.Cancellation.Cancel()
            $job.Cancellation.Dispose()
        }
    }
    $script:QuotaJobs = $keep
}

function Start-QuotaQuery([byte[]]$Bytes, [string]$Key) {
    if ((Get-Identity $Bytes).AuthMode -eq 'apikey') { return }
    $auth = $script:Utf8.GetString($Bytes) | ConvertFrom-Json
    $script:QuotaJobs += [pscustomobject]@{
        Kind='Codex'; Key=$Key; Generation=$script:QuotaGeneration; Order=(++$script:QuotaOrder)
        Request=@{ AccessToken=$auth.tokens.access_token; AccountId=$auth.tokens.account_id }
        Cancellation=(New-Object Threading.CancellationTokenSource); Task=$null
    }
}

function Start-CodexQuotaRequest($Job) {
    $Job.Task = [CodexSwitcher.QuotaClient]::Fetch($Job.Request.AccessToken, $Job.Request.AccountId, $Job.Cancellation.Token, $null)
}

function Format-QuotaStatus($Quota) {
    if (!$Quota.UpdatedAt) { return $Quota.Status }
    $local = $Quota.UpdatedAt.ToLocalTime()
    $format = if ($local.Date -eq [datetime]::Today) { 'HH:mm:ss' } else { 'MM/dd HH:mm' }
    return $Quota.Status + ' ' + $local.ToString($format)
}

function Remove-QuotaSnapshot($Store, $Key) {
    Stop-OutgoingQuota $Key -Antigravity:($Store -eq $script:AGStorePath)
    if (Get-Command 'Clear-AccountAutoWakeupState' -ErrorAction SilentlyContinue) {
        Clear-AccountAutoWakeupState $Key -Antigravity:($Store -eq $script:AGStorePath)
    }
    $path = Join-Path $Store ("quota\" + $Key + '.bin')
    if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
}

function Save-QuotaSnapshot($Store, $Item, $Quota, $PeriodEnd) {
    if (!$Store -or !$Quota.UpdatedAt -or $Item.Name -cnotmatch '^[a-f0-9]{64}$') { return }
    try {
        $snapshot = @{
            Key=$Item.Name; Plan=$Item.SubItems[1].Text; Primary=$Item.SubItems[2].Text; Secondary=$Item.SubItems[3].Text
            PrimaryColor=$Item.SubItems[2].ForeColor.ToArgb(); SecondaryColor=$Item.SubItems[3].ForeColor.ToArgb()
            Status=$Quota.Status; Detail=$Quota.Detail; UpdatedAt=$Quota.UpdatedAt.ToUnixTimeSeconds()
            PeriodEnd=$(if ($PeriodEnd) { $PeriodEnd.ToUnixTimeSeconds() } else { 0 })
            PrimaryResetAt=$(if ($Quota.PSObject.Properties['PrimaryResetAt'] -and $null -ne $Quota.PrimaryResetAt) { $Quota.PrimaryResetAt.ToUnixTimeSeconds() } else { 0 })
            GeminiResetAt=$(if ($Quota.PSObject.Properties['GeminiResetAt'] -and $null -ne $Quota.GeminiResetAt) { $Quota.GeminiResetAt.ToUnixTimeSeconds() } else { 0 })
            ThirdPartyResetAt=$(if ($Quota.PSObject.Properties['ThirdPartyResetAt'] -and $null -ne $Quota.ThirdPartyResetAt) { $Quota.ThirdPartyResetAt.ToUnixTimeSeconds() } else { 0 })
        }
        $plain = $script:Utf8.GetBytes(($snapshot | ConvertTo-Json -Compress))
        $cipher = [Security.Cryptography.ProtectedData]::Protect($plain, $null, 'CurrentUser')
        Write-Atomic (Join-Path $Store ("quota\" + $Item.Name + '.bin')) $cipher
    } catch { Write-SwitcherLog 'WARN' '無法儲存額度查詢記錄' }
}

function Restore-QuotaSnapshot($Store, $Item, [switch]$Billing) {
    $path = Join-Path $Store ("quota\" + $Item.Name + '.bin')
    if (![IO.File]::Exists($path)) { return }
    try {
        $plain = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($path), $null, 'CurrentUser')
        $snapshot = $script:Utf8.GetString($plain) | ConvertFrom-Json
        if ($snapshot.Key -cne $Item.Name -or [bool]$snapshot.PeriodEnd -ne [bool]$Billing) { return }
        if ($Billing) {
            $end = [DateTimeOffset]::FromUnixTimeSeconds($snapshot.PeriodEnd)
            if ($end -le [DateTimeOffset]::UtcNow) { return }
            if (!$script:NextBillingReset -or $end -lt $script:NextBillingReset) { $script:NextBillingReset=$end }
        }
        $snapshot.UpdatedAt = [DateTimeOffset]::FromUnixTimeSeconds($snapshot.UpdatedAt)
        $Item.SubItems[1].Text = $snapshot.Plan
        $Item.SubItems[2].Text = $snapshot.Primary
        $Item.SubItems[3].Text = $snapshot.Secondary
        $Item.UseItemStyleForSubItems = $false
        $Item.SubItems[2].ForeColor = [Drawing.Color]::FromArgb([int]$snapshot.PrimaryColor)
        $Item.SubItems[3].ForeColor = [Drawing.Color]::FromArgb([int]$snapshot.SecondaryColor)
        $Item.SubItems[5].Text = Format-QuotaStatus $snapshot
        $Item.ToolTipText = $snapshot.Detail
        if (!$Billing -and (Get-Command 'Set-AccountFiveHourResetAt' -ErrorAction SilentlyContinue)) {
            if ($Store -eq $script:AGStorePath) {
                $gReset = $null; $tpReset = $null
                if ($snapshot.PSObject.Properties['GeminiResetAt'] -and [long]$snapshot.GeminiResetAt -gt 0) {
                    try { $gReset = [DateTimeOffset]::FromUnixTimeSeconds([long]$snapshot.GeminiResetAt) } catch { }
                }
                if ($snapshot.PSObject.Properties['ThirdPartyResetAt'] -and [long]$snapshot.ThirdPartyResetAt -gt 0) {
                    try { $tpReset = [DateTimeOffset]::FromUnixTimeSeconds([long]$snapshot.ThirdPartyResetAt) } catch { }
                }
                if (($null -eq $gReset -or $null -eq $tpReset) -and (Get-Command 'Parse-FiveHourResetFromDetail' -ErrorAction SilentlyContinue)) {
                    $parsed = Parse-FiveHourResetFromDetail $Item.ToolTipText -Antigravity
                    if ($null -eq $gReset) { $gReset = $parsed.GeminiResetAt }
                    if ($null -eq $tpReset) { $tpReset = $parsed.ThirdPartyResetAt }
                }
                Set-AccountFiveHourResetAt $Item.Name -Antigravity -GeminiResetAt $gReset -ThirdPartyResetAt $tpReset
            } else {
                $pReset = $null
                if ($snapshot.PSObject.Properties['PrimaryResetAt'] -and [long]$snapshot.PrimaryResetAt -gt 0) {
                    try { $pReset = [DateTimeOffset]::FromUnixTimeSeconds([long]$snapshot.PrimaryResetAt) } catch { }
                }
                if ($null -eq $pReset -and (Get-Command 'Parse-FiveHourResetFromDetail' -ErrorAction SilentlyContinue)) {
                    $parsed = Parse-FiveHourResetFromDetail $Item.ToolTipText
                    $pReset = $parsed.PrimaryResetAt
                }
                Set-AccountFiveHourResetAt $Item.Name -PrimaryResetAt $pReset
            }
        }
        if (Get-Command 'Sync-AccountAutoWakeupItemDisplay' -ErrorAction SilentlyContinue) {
            Sync-AccountAutoWakeupItemDisplay $Item -Antigravity:($Store -eq $script:AGStorePath)
        }
    } catch { Write-SwitcherLog 'WARN' '無法讀取額度查詢記錄' }
}

function Update-QuotaResults {
    if ($form.IsDisposed -or $form.Disposing) { Stop-QuotaQueries; return }
    $changed = $false
    foreach ($job in @($script:QuotaJobs)) {
        if (!$job.Task.IsCompleted) { continue }
        $completed = $true
        try {
            $targetList = if ($job.Kind -eq 'Billing') { $apiList } else { $list }
            if ($job.Generation -ne $script:QuotaGeneration -or !$targetList.Items.ContainsKey($job.Key)) { continue }
            if ($job.Kind -eq 'Billing') {
                $quota = Complete-CodexBillingPage $job
                if ($null -eq $quota) { $completed=$false; continue }
            } else { $quota = ConvertFrom-QuotaReply ($job.Task.GetAwaiter().GetResult()) }
            $item = $targetList.Items[$job.Key]
            $item.SubItems[1].Text = $quota.Plan
            $item.SubItems[2].Text = $quota.Primary
            $item.SubItems[3].Text = $quota.Secondary
            $item.UseItemStyleForSubItems = $false
            $item.SubItems[2].ForeColor = Get-QuotaColor $quota.PrimaryRemaining
            $item.SubItems[3].ForeColor = Get-QuotaColor $quota.SecondaryRemaining
            $item.SubItems[5].Text = Format-QuotaStatus $quota
            $item.ToolTipText = $quota.Detail
            Save-QuotaSnapshot $script:StorePath $item $quota $job.Period.End
            if ($job.Kind -ne 'Billing') {
                if (Get-Command 'Set-AccountFiveHourResetAt' -ErrorAction SilentlyContinue) {
                    Set-AccountFiveHourResetAt $job.Key -PrimaryResetAt $quota.PrimaryResetAt
                }
                if (Get-Command 'Update-AccountAutoWakeupAfterQuota' -ErrorAction SilentlyContinue) {
                    Update-AccountAutoWakeupAfterQuota $job.Key $quota -Antigravity:$false
                }
            }
            $changed = $true
        } catch {
            if ($job.Kind -ne 'Billing' -and $job.Generation -eq $script:QuotaGeneration -and $list.Items.ContainsKey($job.Key)) {
                $list.Items[$job.Key].SubItems[5].Text = '查詢失敗'
                if (Get-Command 'Update-AccountAutoWakeupAfterQuota' -ErrorAction SilentlyContinue) {
                    Update-AccountAutoWakeupAfterQuota $job.Key ([pscustomobject]@{ Status='查詢失敗' }) -Antigravity:$false
                }
            }
            $changed = $true
        } finally {
            if ($completed) {
                $job.Cancellation.Dispose()
                $script:QuotaJobs = @($script:QuotaJobs | Where-Object { $_ -ne $job })
            }
        }
    }
    if ($changed) {
        Sync-WebDashboardAccounts
        Update-GuildView
    }
}

function Invoke-SelfTest {
    $originalStore = $script:StorePath
    $originalCodex = $script:CodexPath
    $originalAuth = $script:AuthPath
    $originalLog = $script:LogPath
    $sandbox = Join-Path ([IO.Path]::GetTempPath()) ('CodexSwitcherTest-' + [guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($sandbox) | Out-Null
    try {
        $script:StorePath = Join-Path $sandbox 'backups'
        $script:CodexPath = $sandbox
        $script:AuthPath = Join-Path $sandbox 'auth.json'
        $script:LogPath = Join-Path $script:StorePath 'switcher.log'
        $preservedPaths = @('config.toml', '.codex-global-state.json', 'state_5.sqlite', 'sessions\existing.jsonl', 'worktrees\existing\source.txt', 'projects\existing\source.txt')
        $preserved = @{}
        foreach ($relative in $preservedPaths) {
            $path = Join-Path $sandbox $relative
            $content = if ($relative -eq 'config.toml') { 'cli_auth_credentials_store = "file"' } else { 'existing-content-' + $relative }
            Write-Atomic $path $script:Utf8.GetBytes($content)
            $preserved[$path] = $content
        }
        function Fake-Auth([string]$Id, [string]$Token) {
            $claims = @{ sub = $Id; email = ($Id + '@example.invalid') } | ConvertTo-Json -Compress
            $jwt = 'test.' + [Convert]::ToBase64String($script:Utf8.GetBytes($claims)).TrimEnd('=').Replace('+','-').Replace('/','_') + '.test'
            return ,$script:Utf8.GetBytes((@{ auth_mode='chatgpt'; tokens=@{ id_token=$jwt; account_id=('workspace-' + $Id); access_token=$Token; refresh_token=('refresh-' + $Token) } } | ConvertTo-Json -Depth 4))
        }
        function Check([bool]$Condition, [string]$Message) { if (!$Condition) { throw ('測試失敗：' + $Message) } }
        $a = Fake-Auth 'A' 'old-A'
        $updated = Fake-Auth 'A' 'new-A'
        $b = Fake-Auth 'B' 'token-B'
        Write-Atomic $script:AuthPath $a
        Backup-Current (Read-Current) '帳號 A'
        Save-Backup $b '帳號 B' ''
        $aPath = Join-Path $script:StorePath ((Get-Identity $a).Key + '.bin')
        Check ((Read-Backup $aPath).Name -eq '帳號 A') '加密備份往返'
        Check (![IO.File]::ReadAllText($aPath).Contains('old-A')) '備份不是明文'
        $testStore = $script:StorePath
        $legacyStore = Join-Path $sandbox 'legacy-backups'
        $script:StorePath = $legacyStore
        Save-Backup $a '舊版 A' ''
        Save-Backup $b '舊版 B' ''
        Save-Backup (Fake-Auth 'C' 'token-C') '舊版 C' ''
        $script:StorePath = Join-Path $sandbox 'imported-backups'
        Check ((Import-LegacyCodexBackups $legacyStore) -eq 3) '三份舊版備份繼承'
        Check (@(Get-ChildItem -LiteralPath $legacyStore -Filter '*.bin' -File).Count -eq 3) '舊版原件保留'
        Save-Backup $updated '新版 A' ''
        Check ((Import-LegacyCodexBackups $legacyStore) -eq 0) '再次啟動不重複匯入'
        Check ((Read-Backup (Join-Path $script:StorePath ((Get-Identity $a).Key + '.bin'))).Name -eq '新版 A') '不覆寫新版既有備份'
        $script:StorePath = $testStore
        Write-Atomic $script:AuthPath $updated
        Install-Auth $b
        Check ((Read-Current).Identity.Key -eq (Get-Identity $b).Key) '切換目標帳號'
        Check ([Convert]::ToBase64String((Read-Backup $aPath).Bytes) -eq [Convert]::ToBase64String($updated)) '保留更新後 token'
        $rollback = Read-Backup (Join-Path $script:StorePath 'last-switch.rollback')
        Install-Auth $rollback.Bytes
        Check ((Read-Current).Identity.Key -eq (Get-Identity $a).Key) '還原原帳號'
        $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:AuthPath))
        $rejected = $false
        try { Install-Auth $script:Utf8.GetBytes('{}') } catch { $rejected = $true }
        Check ($rejected -and $before -eq [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:AuthPath))) '無效目標不修改現有憑證'
        $originalRead = ${function:Read-Current}
        $script:testReadCount = 0
        function Read-Current {
            $script:testReadCount++
            if ($script:testReadCount -eq 2) { throw '模擬替換後讀回失敗' }
            & $originalRead
        }
        $rejected = $false
        try { Install-Auth $b } catch { $rejected = $true }
        Check ($rejected -and $before -eq [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:AuthPath))) '讀回失敗自動恢復'
        Remove-Item Function:\Read-Current
        foreach ($path in $preserved.Keys) {
            Check ([IO.File]::Exists($path) -and [IO.File]::ReadAllText($path) -ceq $preserved[$path]) '切換、還原及失敗恢復均保留工作區與設定原文'
        }
        $rejected = $false
        try { Get-Identity $script:Utf8.GetBytes('{"auth_mode":"apikey","OPENAI_API_KEY":""}') | Out-Null } catch { $rejected = $true }
        Check $rejected '拒絕空白 API key 登入檔'
        Write-Atomic (Join-Path $sandbox 'config.toml') $script:Utf8.GetBytes('cli_auth_credentials_store = "keyring"')
        $rejected = $false
        try { Read-Current | Out-Null } catch { $rejected = $true }
        Check $rejected '拒絕 keyring'
        Write-Atomic (Join-Path $sandbox 'config.toml') $script:Utf8.GetBytes('cli_auth_credentials_store = "file"')
        $app = [pscustomobject]@{ Root='C:\App\' }
        $processes = @([pscustomobject]@{ ProcessId=10; ParentProcessId=1; Name='ChatGPT.exe'; ExecutablePath='C:\App\ChatGPT.exe' }, [pscustomobject]@{ ProcessId=11; ParentProcessId=10; Name='codex.exe'; ExecutablePath='C:\CLI\codex.exe' })
        $owned = Assert-NoOtherClients $app $processes
        Check ($owned.Contains(11)) '辨識 Desktop 後端'
        $rejected = $false
        try { $null = Assert-NoOtherClients $app ($processes + [pscustomobject]@{ ProcessId=12; ParentProcessId=1; Name='codex.exe'; ExecutablePath='C:\CLI\codex.exe' }) } catch { $rejected=$true }
        Check $rejected '阻擋其他用戶端'
        Write-Atomic $aPath ([byte[]](1,2,3))
        $rejected=$false
        try { Read-Backup $aPath | Out-Null } catch { $rejected=$true }
        $cliCandidate = Get-CodexCliPath
        Check (![string]::IsNullOrWhiteSpace($cliCandidate)) '探測 codex.exe CLI 路徑'
        $testIcon = Get-ApplicationIcon
        Check ($null -ne $testIcon) '解析或提取應用程式金鑰匙圖示'
        if ($testIcon) { $testIcon.Dispose() }
        'PASS: 加密儲存、舊版備份繼承、帳號識別、token 更新、切換、還原、工作區及設定保留、格式檢查、儲存模式、程序辨識、CLI 探測。未讀取真實憑證或重啟 Codex。'
    } finally {
        $script:StorePath=$originalStore; $script:CodexPath=$originalCodex; $script:AuthPath=$originalAuth
        $script:LogPath=$originalLog
        if ([IO.Path]::GetFullPath($sandbox).StartsWith([IO.Path]::GetFullPath([IO.Path]::GetTempPath()), [StringComparison]::OrdinalIgnoreCase) -and (Split-Path $sandbox -Leaf) -like 'CodexSwitcherTest-*') { Remove-Item -LiteralPath $sandbox -Recurse -Force }
    }
}

if ($SelfTest) { Invoke-SelfTest; Invoke-AGSelfTest; Invoke-AGQuotaSelfTest; exit }
if ($CheckEnvironment) {
    Assert-FileStorage
    $app = Get-DesktopApp
    $owned = Assert-NoOtherClients $app @(Get-CimInstance Win32_Process)
    [pscustomobject]@{ Application = $app.Id; DesktopProcesses = @(Get-DesktopProcesses $app).Count; RelatedProcesses = $owned.Count; AuthFileExists = $true; CredentialsRead = $false } | ConvertTo-Json
    exit
}

[Windows.Forms.Application]::EnableVisualStyles()
try {
    if ([Diagnostics.Process]::GetCurrentProcess().ProcessName -ieq 'powershell') {
        [void][NativeGuiHelper]::SetCurrentProcessExplicitAppUserModelID('CodexTools.CodexAntigravitySwitcher')
    }
} catch { }
Initialize-QuotaClient
Initialize-CodexBillingClient
Initialize-AGQuotaClient
Initialize-AccountWakeupClient
$mutexName = if ($IsolatedAntigravityTestPath) { 'Local\CodexAccountSwitcher-AG-IsolatedTest' } else { 'Local\CodexAccountSwitcher' }
$mutex = New-Object Threading.Mutex($false, $mutexName)
$acquired = $false
try { $acquired = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true }
$isPreviewMode = [bool]($PreviewPath -or $PreviewAntigravityPath -or $PreviewGuildPath -or $PreviewGuildAGPath -or $PreviewWebPath)
if (!$acquired -and !$isPreviewMode) { [Windows.Forms.MessageBox]::Show('帳號切換工具已開啟。') | Out-Null; $mutex.Dispose(); exit }

$form = New-Object Windows.Forms.Form
$appIcon = Get-ApplicationIcon
$script:AppIconBig = $null
if ($appIcon) {
    $form.Icon = $appIcon
    try {
        $icoFile = Join-Path $PSScriptRoot 'app.ico'
        if (Test-Path -LiteralPath $icoFile) {
            $script:AppIconBig = New-Object Drawing.Icon($icoFile, 128, 128)
        }
    } catch { }
    if (!$script:AppIconBig) {
        try { $script:AppIconBig = [NativeGuiHelper]::ExtractShell32Icon(44, 256) } catch { }
    }
    $form.Add_HandleCreated({
        try {
            $targetBig = if ($script:AppIconBig) { $script:AppIconBig.Handle } else { $this.Icon.Handle }
            [NativeGuiHelper]::SendMessage($this.Handle, [NativeGuiHelper]::WM_SETICON, [IntPtr][NativeGuiHelper]::ICON_BIG, $targetBig) | Out-Null
            [NativeGuiHelper]::SendMessage($this.Handle, [NativeGuiHelper]::WM_SETICON, [IntPtr][NativeGuiHelper]::ICON_SMALL, $this.Icon.Handle) | Out-Null
        } catch { }
    })
}
function Get-AppWindowTitle([string]$BaseDir = $PSScriptRoot) {
    $baseTitle = 'Codex / Antigravity 帳號切換工具'
    try {
        $infoPath = Join-Path $BaseDir 'build-info.json'
        if (Test-Path -LiteralPath $infoPath -PathType Leaf) {
            $info = [IO.File]::ReadAllText($infoPath, (New-Object Text.UTF8Encoding($false))) | ConvertFrom-Json
            $ver = ([string]$info.version).Trim()
            $bt = ([string]$info.buildTime).Trim()
            if ($ver -and $bt) { return "$baseTitle v$ver ($bt)" }
            if ($ver) { return "$baseTitle v$ver" }
            if ($bt) { return "$baseTitle ($bt)" }
        }
    } catch { }
    return $baseTitle
}

$form.Text = Get-AppWindowTitle
$form.ClientSize = New-Object Drawing.Size(1320, 580)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 10)
$form.BackColor = [Drawing.Color]::FromArgb(247,248,250)
$form.AutoScaleMode = 'Dpi'
$tabs = New-Object Windows.Forms.TabControl
$tabs.SetBounds(5, 5, 1310, 565)
$codexTab = New-Object Windows.Forms.TabPage
$codexTab.Text = 'Codex'
$agTab = New-Object Windows.Forms.TabPage
$agTab.Text = 'Antigravity'
[void]$tabs.TabPages.Add($codexTab)
[void]$tabs.TabPages.Add($agTab)
$webTab = New-Object Windows.Forms.TabPage
$webTab.Text = '遠端副機 (Web)'
[void]$tabs.TabPages.Add($webTab)
$form.Controls.Add($tabs)
if ($IsolatedAntigravityTestPath) { $form.Text += '（Antigravity 獨立測試）'; $tabs.SelectedTab = $agTab }
$script:CurrentPage = $codexTab

function New-Label([string]$Text, [int]$X, [int]$Y, [int]$Width, [int]$Height) {
    $control = New-Object Windows.Forms.Label
    $control.Text=$Text; $control.SetBounds($X,$Y,$Width,$Height)
    $script:CurrentPage.Controls.Add($control)
    return $control
}
function New-Button([string]$Text, [int]$X, [int]$Y, [int]$Width, [scriptblock]$Action) {
    $control = New-Object Windows.Forms.Button
    $control.Text=$Text; $control.SetBounds($X,$Y,$Width,36)
    $control.Add_Click($Action)
    $script:CurrentPage.Controls.Add($control)
    return $control
}
function Set-Status([string]$Message) {
    $label = if ($tabs.SelectedTab -eq $agTab) { $agStatus } else { $status }
    $label.Text = $Message; $label.Refresh()
}

function Invoke-Action([scriptblock]$Action, [scriptblock]$Refresh) {
    $useAG = if ($script:CurrentViewMode -eq 'Guild') { $script:CurrentGuildProduct -eq 'Antigravity' } else { $tabs.SelectedTab -eq $agTab }
    if ($useAG) { Stop-AGQuotaQueries -KeepOutgoing; $generation = $script:AGQuotaGeneration }
    else { Stop-QuotaQueries -KeepOutgoing; $generation = $script:QuotaGeneration }
    $form.UseWaitCursor=$true
    foreach ($button in $script:Buttons) { if ($button -is [Windows.Forms.Button]) { $button.Enabled=$false } }
    try { & $Action }
    catch {
        Write-SwitcherLog 'ERROR' '操作未完成或發生異常' "$($_.Exception.Message)"
        Set-Status $_.Exception.Message
        [Windows.Forms.MessageBox]::Show($_.Exception.Message, '未完成操作', 'OK', 'Warning') | Out-Null
    }
    finally {
        $currentGeneration = if ($useAG) { $script:AGQuotaGeneration } else { $script:QuotaGeneration }
        if ($generation -eq $currentGeneration) {
            if ($Refresh) { & $Refresh }
            elseif ($useAG) { Refresh-AGAccounts }
            else { Refresh-Accounts }
        }
        $form.UseWaitCursor=$false
        foreach ($button in $script:Buttons) { if ($button -is [Windows.Forms.Button]) { $button.Enabled=$true } }
        if ($IsolatedAntigravityTestPath) {
            foreach ($button in $codexTab.Controls) { if ($button -is [Windows.Forms.Button]) { $button.Enabled=$false } }
        }
    }
}
function Get-CodexAccountItems {
    foreach ($table in @($list, $apiList)) {
        if ($null -ne $table) { foreach ($item in $table.Items) { $item } }
    }
}

function Get-SelectedCodexAccount {
    foreach ($table in @($list, $apiList)) {
        if ($null -ne $table -and $table.SelectedItems.Count) { return $table.SelectedItems[0] }
    }
    throw '請先在訂閱帳號或 API key 表格選擇帳號。'
}

function Refresh-Accounts([switch]$QueryQuota) {
    Stop-QuotaQueries -KeepOutgoing:(!$QueryQuota)
    $script:NextBillingReset = $null
    $list.Items.Clear()
    $apiList.Items.Clear()
    $currentKey = ''
    try {
        $current = Read-Current
        $currentKey = $current.Identity.Key
        $currentLabel.Text = '登入檔帳號：' + $current.Identity.Email
    } catch { $currentLabel.Text = '登入檔狀態：' + $_.Exception.Message }
    $bad=0
    foreach ($record in @(Get-AccountBackups -BadCount ([ref]$bad))) {
        try {
            $item = New-Object Windows.Forms.ListViewItem($record.Email)
            $isApiKey = $record.AuthMode -eq 'apikey'
            $columns = if ($isApiKey) { @('API key','未設定','未設定') } else { @('—','—','—') }
            foreach ($value in $columns) { [void]$item.SubItems.Add($value) }
            [void]$item.SubItems.Add($(if ($record.Key -eq $currentKey) { '目前' } else { '' }))
            [void]$item.SubItems.Add($(if ($isApiKey) { 'API 計費' } elseif ($QueryQuota) { '等待查詢…' } else { '尚未查詢' }))
            [void]$item.SubItems.Add($record.Saved)
            $item.Name=$record.Key
            $item.Tag=$record.Path
            $targetList = if ($isApiKey) { $apiList } else { $list }
            [void]$targetList.Items.Add($item)
            if ($isApiKey) { Start-CodexBillingQuery $record.Key $item -LoadOnly:(!$QueryQuota) }
            elseif ($QueryQuota) {
                $bytes = if ($record.Key -eq $currentKey) { $current.Bytes } else { $record.Bytes }
                Start-QuotaQuery $bytes $record.Key
            }
            if (!$QueryQuota -and $item.SubItems[5].Text -eq '尚未查詢') {
                Restore-QuotaSnapshot $script:StorePath $item -Billing:$isApiKey
            }
            if (!$isApiKey -and (Get-Command 'Sync-AccountAutoWakeupItemDisplay' -ErrorAction SilentlyContinue)) {
                Sync-AccountAutoWakeupItemDisplay $item
            }
        } catch { $bad++ }
    }
    Write-SwitcherLog 'DEBUG' '刷新清單完成' "CurrentKey=$currentKey, Subscriptions=$($list.Items.Count), ApiKeys=$($apiList.Items.Count), Corrupted=$bad"
    if ($bad) { Set-Status "有 $bad 個備份無法解密，未列入清單；原檔已保留。" }
    Sync-WebDashboardAccounts
    if ($script:CurrentViewMode -eq 'Guild') { Update-GuildView }
}

function Sync-WebDashboardAccounts {
    $currentKey = ''
    $currentEmail = ''
    try {
        $curr = Read-Current
        $currentKey = $curr.Identity.Key
        $currentEmail = $curr.Identity.Email
    } catch { }
    $script:CurrentCodexKey = $currentKey

    $agCurrentKey = ''
    $agCurrentEmail = ''
    try {
        $agCurr = Read-AGCurrent
        $agCurrentKey = $agCurr.Identity.Key
        $agCurrentEmail = $agCurr.Identity.Email
    } catch { }
    $script:CurrentAGKey = $agCurrentKey

    if ($script:webHostLockLabel) {
        $displayEmail = if ($currentEmail) { $currentEmail } else { '未登入或未知' }
        $displayAgEmail = if ($agCurrentEmail) { $agCurrentEmail } else { '未登入或未知' }
        $script:webHostLockLabel.Text = "[鎖定保護] Codex 主機執勤：$displayEmail ｜ Antigravity 主機執勤：$displayAgEmail （均已鎖定禁止副機切換）"
    }

    if (!$script:WebDashboardInstance -or !$script:WebDashboardInstance.IsRunning) { return }

    $accounts = @()
    $items = @(Get-CodexAccountItems)
    if ($items.Count -gt 0) {
        foreach ($item in $items) {
            try {
                $p1Text = [string]$item.SubItems[2].Text
                $p2Text = [string]$item.SubItems[3].Text
                $p1Val = -1
                $p2Val = -1
                if ($p1Text -match '([0-9]+(?:\.[0-9]+)?)%') { $p1Val = [double]$matches[1] }
                if ($p2Text -match '([0-9]+(?:\.[0-9]+)?)%') { $p2Val = [double]$matches[1] }

                $credBytes = $null
                $tagStr = [string]$item.Tag
                if ($tagStr -and (Test-Path -LiteralPath $tagStr)) {
                    $rec = Read-Backup $tagStr
                    $credBytes = $rec.Bytes
                }

                $statusText = if ($item.SubItems.Count -gt 5) { [string]$item.SubItems[5].Text } else { '' }
                $savedText = if ($item.SubItems.Count -gt 6) { [string]$item.SubItems[6].Text } else { '—' }

                $accounts += [pscustomobject]@{
                    Key = [string]$item.Name
                    Name = [string]$item.Text
                    Email = [string]$item.SubItems[0].Text
                    Plan = [string]$item.SubItems[1].Text
                    Primary = $p1Text
                    Secondary = $p2Text
                    PrimaryRemaining = $p1Val
                    SecondaryRemaining = $p2Val
                    Status = $statusText
                    Detail = [string]$item.ToolTipText
                    Saved = $savedText
                    Bytes = $credBytes
                }
            } catch { }
        }
    } else {
        foreach ($rec in @(Get-AccountBackups)) {
            try {
                $accounts += [pscustomobject]@{
                    Key = $rec.Key
                    Name = $rec.Email
                    Email = $rec.Email
                    Plan = if ($rec.AuthMode -eq 'apikey') { 'API key' } else { '—' }
                    Primary = '未知'
                    Secondary = '未知'
                    PrimaryRemaining = -1
                    SecondaryRemaining = -1
                    Status = ''
                    Detail = ''
                    Saved = $rec.Saved
                    Bytes = $rec.Bytes
                }
            } catch { }
        }
    }

    $agAccounts = @()
    if ($agList -and $agList.Items.Count -gt 0) {
        foreach ($item in $agList.Items) {
            try {
                $p1Text = [string]$item.SubItems[2].Text
                $p2Text = [string]$item.SubItems[3].Text
                $p1Matches = [regex]::Matches($p1Text, '([0-9]+(?:\.[0-9]+)?)%')
                $p1Val = -1
                if ($p1Matches.Count -gt 0) {
                    $p1Val = ($p1Matches | ForEach-Object { [double]$_.Groups[1].Value } | Measure-Object -Minimum).Minimum
                }
                $p2Matches = [regex]::Matches($p2Text, '([0-9]+(?:\.[0-9]+)?)%')
                $p2Val = -1
                if ($p2Matches.Count -gt 0) {
                    $p2Val = ($p2Matches | ForEach-Object { [double]$_.Groups[1].Value } | Measure-Object -Minimum).Minimum
                }

                $credBytes = $null
                $tagStr = [string]$item.Tag
                if ($tagStr -and (Test-Path -LiteralPath $tagStr)) {
                    $rec = Read-AGBackup $tagStr
                    $credBytes = $rec.Entry.Blob
                }

                $statusText = if ($item.SubItems.Count -gt 5) { [string]$item.SubItems[5].Text } else { '' }
                $savedText = if ($item.SubItems.Count -gt 6) { [string]$item.SubItems[6].Text } else { '—' }

                $agAccounts += [pscustomobject]@{
                    Key = [string]$item.Name
                    Name = [string]$item.Text
                    Email = [string]$item.SubItems[0].Text
                    Plan = [string]$item.SubItems[1].Text
                    Primary = $p1Text
                    Secondary = $p2Text
                    PrimaryRemaining = $p1Val
                    SecondaryRemaining = $p2Val
                    Status = $statusText
                    Detail = [string]$item.ToolTipText
                    Saved = $savedText
                    Bytes = $credBytes
                }
            } catch { }
        }
    } else {
        foreach ($rec in @(Get-AccountBackups -Antigravity)) {
            try {
                $agAccounts += [pscustomobject]@{
                    Key = $rec.Key
                    Name = $rec.Email
                    Email = $rec.Email
                    Plan = '—'
                    Primary = '未知'
                    Secondary = '未知'
                    PrimaryRemaining = -1
                    SecondaryRemaining = -1
                    Status = ''
                    Detail = ''
                    Saved = $rec.Saved
                    Bytes = $rec.Entry.Blob
                }
            } catch { }
        }
    }

    $remoteH = if ($script:webRemoteHostBox) { $script:webRemoteHostBox.Text.Trim() } else { '192.168.1.195' }
    $remoteU = if ($script:webRemoteUserBox) { $script:webRemoteUserBox.Text.Trim() } else { 'vince' }
    $remoteP = 22
    if ($script:webRemotePortBox) {
        $parsedPort = 22
        if ([int]::TryParse($script:webRemotePortBox.Text.Trim(), [ref]$parsedPort) -and $parsedPort -ge 1 -and $parsedPort -le 65535) {
            $remoteP = $parsedPort
        }
    }
    $remoteCodexPath = if ($script:webRemotePathBox -and $script:webRemotePathBox.Text.Trim()) { $script:webRemotePathBox.Text.Trim() } else { '~/.codex/auth.json' }
    $remoteAGBin = if ($script:webRemoteAGBinBox) { $script:webRemoteAGBinBox.Text.Trim() } else { '' }
    Update-WebDashboardState -HostActiveKey $currentKey -RemoteHost $remoteH -RemoteUser $remoteU -RemotePort $remoteP -RemoteCodexPath $remoteCodexPath -RemoteAGBin $remoteAGBin -AccountsList $accounts -AGHostActiveKey $agCurrentKey -AGAccountsList $agAccounts
}

function Refresh-AGAccounts([switch]$QueryQuota) {
    Stop-AGQuotaQueries -KeepOutgoing:(!$QueryQuota)
    $agList.Items.Clear()
    $currentKey = ''
    try {
        $current = Read-AGCurrent
        $currentKey = $current.Identity.Key
        $agCurrentLabel.Text = '目前登入：' + $current.Identity.Email
    } catch { $agCurrentLabel.Text = '登入狀態：' + $_.Exception.Message }
    $bad = 0
    foreach ($record in @(Get-AccountBackups -Antigravity -BadCount ([ref]$bad))) {
        try {
            $item = New-Object Windows.Forms.ListViewItem($record.Email)
            foreach ($value in @('—','—','—')) { [void]$item.SubItems.Add($value) }
            [void]$item.SubItems.Add($(if ($record.Key -eq $currentKey) { '目前' } else { '' }))
            [void]$item.SubItems.Add($(if ($QueryQuota) { '等待查詢…' } else { '尚未查詢' }))
            [void]$item.SubItems.Add($record.Saved)
            $item.Name = $record.Key
            $item.Tag = $record.Path
            [void]$agList.Items.Add($item)
            if ($QueryQuota) {
                $entry = if ($record.Key -eq $currentKey) { $current.Entry } else { $record.Entry }
                Start-AGQuotaQuery $entry.Blob $record.Key
            } else { Restore-QuotaSnapshot $script:AGStorePath $item }
            if (Get-Command 'Sync-AccountAutoWakeupItemDisplay' -ErrorAction SilentlyContinue) {
                Sync-AccountAutoWakeupItemDisplay $item -Antigravity
            }
        } catch { $bad++ }
    }
    if ($bad) { $agStatus.Text = "有 $bad 個 Antigravity 備份無法解密；原檔已保留。" }
    Sync-WebDashboardAccounts
    if ($script:CurrentViewMode -eq 'Guild') { Update-GuildView }
}

function Request-AccountQuota($Item, [switch]$Antigravity, [switch]$SuppressDialog, [switch]$AutoWakeup, [switch]$PassThru) {
    if (!$Item -or [string]::IsNullOrWhiteSpace([string]$Item.Name) -or [string]::IsNullOrWhiteSpace([string]$Item.Tag)) {
        if ($PassThru) { return $false }
        return
    }
    if (!$Antigravity -and $IsolatedAntigravityTestPath) {
        if ($PassThru) { return $false }
        return
    }
    $key = [string]$Item.Name
    $path = [string]$Item.Tag
    $queue = if ($Antigravity) { $script:AGQuotaJobs } else { $script:QuotaJobs }
    $existingJob = $queue | Where-Object { $_.Key -eq $key } | Select-Object -First 1
    if ($existingJob) {
        if ($AutoWakeup) {
            $existingJob | Add-Member -NotePropertyName AutoWakeup -NotePropertyValue $true -Force
        }
        if (!$SuppressDialog) {
            Set-Status "帳號「$($Item.Text)」正在查詢或排隊中。"
        }
        if ($PassThru) { return $true }
        return
    }
    try {
        if ($Antigravity) {
            $blob = $null
            try {
                $current = Read-AGCurrent
                if ($current.Identity.Key -eq $key) { $blob = $current.Entry.Blob }
            } catch { }
            if (!$blob) { $blob = (Read-AGBackup $path).Entry.Blob }
            $Item.SubItems[5].Text = '等待查詢…'
            Start-AGQuotaQuery $blob $key
            if ($AutoWakeup -and $script:AGQuotaJobs.Count -gt 0) {
                $script:AGQuotaJobs[-1] | Add-Member -NotePropertyName AutoWakeup -NotePropertyValue $true -Force
            }
            Start-NextQuotaQuery
            Set-Status "已開始單筆查詢「$($Item.Text)」剩餘額度。"
        } elseif ($apiList -and $apiList.Items.ContainsKey($key)) {
            $beforeCount = $script:QuotaJobs.Count
            Start-CodexBillingQuery $key $Item
            if ($script:QuotaJobs.Count -gt $beforeCount) {
                Start-NextQuotaQuery
                Set-Status "已開始單筆查詢「$($Item.Text)」本期費用與剩餘預算。"
            } elseif ($Item.SubItems[5].Text -eq 'API 計費') {
                Set-Status "「$($Item.Text)」尚未設定 API 預算與 Admin key；請先點選「API 預算設定」。"
            }
        } else {
            $bytes = $null
            try {
                $current = Read-Current
                if ($current.Identity.Key -eq $key) { $bytes = $current.Bytes }
            } catch { }
            if (!$bytes) { $bytes = (Read-Backup $path).Bytes }
            $Item.SubItems[5].Text = '等待查詢…'
            Start-QuotaQuery $bytes $key
            if ($AutoWakeup -and $script:QuotaJobs.Count -gt 0) {
                $script:QuotaJobs[-1] | Add-Member -NotePropertyName AutoWakeup -NotePropertyValue $true -Force
            }
            Start-NextQuotaQuery
            Set-Status "已開始單筆查詢「$($Item.Text)」剩餘額度。"
        }
        if ($script:CurrentViewMode -eq 'Guild' -and (Get-Command 'Update-GuildView' -ErrorAction SilentlyContinue)) {
            Update-GuildView
        }
        if ($PassThru) { return $true }
    } catch {
        Write-SwitcherLog 'ERROR' '單筆額度查詢失敗' "$($_.Exception.Message)"
        Set-Status $_.Exception.Message
        if (!$SuppressDialog) {
            [Windows.Forms.MessageBox]::Show($_.Exception.Message, '單筆額度查詢失敗', 'OK', 'Warning') | Out-Null
        }
        if ($PassThru) { return $false }
    }
}

$title=New-Label 'Codex 帳號切換' 24 18 520 34
$title.Font=New-Object Drawing.Font('Microsoft JhengHei UI', 17, [Drawing.FontStyle]::Bold)
$codexModelSettings=New-Button '發送模型設定' 756 16 154 { Show-WakeupModelSettingsDialog }
$viewLog=New-Button '查看日誌 (Log)' 1114 16 158 {
    if (!(Test-Path -LiteralPath $script:LogPath)) {
        Write-SwitcherLog 'INFO' '切換工具日誌初始化'
    }
    Start-Process notepad.exe -ArgumentList "`"$script:LogPath`""
}
$currentLabel=New-Label '正在讀取登入檔…' 26 62 1066 44
$save=New-Button '儲存目前帳號' 1088 62 184 {
    Invoke-Action {
        $current=Read-Current
        Backup-Current $current $current.Identity.Email
        Refresh-Accounts
        Set-Status '已加密儲存目前帳號。之後使用本工具切換，不要先在 Codex 按登出。'
    }
}
$subscriptionTitle=New-Label '訂閱帳號' 26 110 1246 24
$subscriptionTitle.Font=New-Object Drawing.Font('Microsoft JhengHei UI', 10, [Drawing.FontStyle]::Bold)
$list=New-Object Windows.Forms.ListView
$list.SetBounds(26,138,1246,112); $list.View='Details'; $list.FullRowSelect=$true; $list.MultiSelect=$false; $list.HideSelection=$false; $list.ShowItemToolTips=$true
foreach ($column in @(@('帳號',316),@('方案',70),@('5 小時用量／重置',220),@('週用量／重置',220),@('使用中',60),@('查詢狀態',180),@('備份時間',160))) { [void]$list.Columns.Add($column[0],$column[1]) }
Enable-ListViewSendIcon $list
$codexTab.Controls.Add($list)
$apiTitle=New-Label 'API key 帳號（USD）' 26 260 1246 24
$apiTitle.Font=New-Object Drawing.Font('Microsoft JhengHei UI', 10, [Drawing.FontStyle]::Bold)
$apiList=New-Object Windows.Forms.ListView
$apiList.SetBounds(26,288,1246,112); $apiList.View='Details'; $apiList.FullRowSelect=$true; $apiList.MultiSelect=$false; $apiList.HideSelection=$false; $apiList.ShowItemToolTips=$true
foreach ($column in @(@('帳號',270),@('類型',70),@('本期已用金額',210),@('預算剩餘估算',230),@('使用中',60),@('查詢狀態',220),@('備份時間',160))) { [void]$apiList.Columns.Add($column[0],$column[1]) }
$codexTab.Controls.Add($apiList)
$list.Add_SelectedIndexChanged({
    if ($list.SelectedItems.Count) { foreach ($item in @($apiList.SelectedItems)) { $item.Selected=$false } }
})
$apiList.Add_SelectedIndexChanged({
    if ($apiList.SelectedItems.Count) { foreach ($item in @($list.SelectedItems)) { $item.Selected=$false } }
})
$list.Add_MouseDoubleClick({
    param($sender, $e)
    if ($e.Button -ne [Windows.Forms.MouseButtons]::Left) { return }
    if (Test-ListViewActionIconHit $sender $e.X $e.Y) { return }
    $item = Get-ListViewItemAt $sender $e.X $e.Y
    if ($item) { Request-AccountQuota $item }
})
$apiList.Add_MouseDoubleClick({
    param($sender, $e)
    if ($e.Button -ne [Windows.Forms.MouseButtons]::Left) { return }
    $item = Get-ListViewItemAt $sender $e.X $e.Y
    if ($item) { Request-AccountQuota $item }
})
$switch=New-Button '切換並重新啟動' 26 412 160 {
    Invoke-Action {
        $selected=Get-SelectedCodexAccount
        Switch-Account ([string]$selected.Tag)
        Refresh-Accounts
    }
}
$login=New-Button '引導登入新帳號' 196 412 160 {
    Invoke-Action {
        Start-GuidedLogin
    }
}
$restore=New-Button '還原上次切換' 366 412 150 {
    Invoke-Action {
        $path=Join-Path $script:StorePath 'last-switch.rollback'
        if (!(Test-Path -LiteralPath $path)) { throw '目前沒有切換還原點。' }
        Switch-Account $path
        Refresh-Accounts
    }
}
$addApiKey=New-Button '新增 API key' 526 412 150 {
    Invoke-Action { Show-CodexApiKeyDialog }
}
$delete=New-Button '刪除已儲存帳號' 686 412 160 {
    Invoke-Action {
        $selected=Get-SelectedCodexAccount
        Confirm-AccountDeletion ([string]$selected.Tag)
    }
}
$billing=New-Button 'API 預算設定' 856 412 220 {
    Invoke-Action {
        if (!$apiList.SelectedItems.Count) { throw '請先在 API key 表格選擇要設定預算的帳號。' }
        Show-CodexBillingDialog ([string]$apiList.SelectedItems[0].Tag)
    }
}
$refresh=New-Button '重新整理帳號與額度' 1086 412 186 { Invoke-Action { Refresh-Accounts -QueryQuota } }
$status=New-Label '選取任一表格中的帳號即可切換或刪除；API 預算設定請選取 API key 帳號。' 26 456 980 36
$status.ForeColor=[Drawing.Color]::FromArgb(45,75,90)
$note=New-Label '帳號右側圖示：紙飛機＝手動發送 hi（不自動查詢）；時鐘＝開關自動發送排程（5h 重置後 1 分鐘自動發送並查詢，需先查詢額度；重啟即關閉）。雙擊帳號可單獨查詢額度。' 26 500 1246 30
$note.Font=New-Object Drawing.Font('Microsoft JhengHei UI', 8)
$script:CurrentPage = $agTab
$agTitle = New-Label 'Antigravity 帳號切換' 24 18 520 34
$agTitle.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 17, [Drawing.FontStyle]::Bold)
$agModelSettings = New-Button '發送模型設定' 756 16 154 { Show-WakeupModelSettingsDialog }
$agCurrentLabel = New-Label '正在讀取登入資料…' 26 62 1066 44
$agSave = New-Button '儲存目前帳號' 1088 62 184 {
    Invoke-Action {
        $current = Read-AGCurrent
        Save-AGBackup $current $current.Identity.Email ''
        Set-Status '已加密儲存 Antigravity 認證。'
    } { Refresh-AGAccounts }
}
$agList = New-Object Windows.Forms.ListView
$agList.SetBounds(26,118,1246,246); $agList.View='Details'; $agList.FullRowSelect=$true; $agList.MultiSelect=$false; $agList.HideSelection=$false; $agList.ShowItemToolTips=$true
foreach ($column in @(@('帳號',260),@('方案',55),@('模型／5 小時額度與重置',285),@('每週額度與重置',255),@('使用中',60),@('查詢狀態',190),@('備份時間',140))) { [void]$agList.Columns.Add($column[0],$column[1]) }
Enable-ListViewSendIcon $agList -Antigravity
$agTab.Controls.Add($agList)
$agList.Add_MouseDoubleClick({
    param($sender, $e)
    if ($e.Button -ne [Windows.Forms.MouseButtons]::Left) { return }
    if (Test-ListViewActionIconHit $sender $e.X $e.Y) { return }
    $item = Get-ListViewItemAt $sender $e.X $e.Y
    if ($item) { Request-AccountQuota $item -Antigravity }
})
$agSwitch = New-Button '切換並重新啟動' 26 380 160 {
    Invoke-Action {
        if (!$agList.SelectedItems.Count) { throw '請先選擇要切換的 Antigravity 帳號。' }
        Switch-AGAccount ([string]$agList.SelectedItems[0].Tag)
    } { Refresh-AGAccounts }
}
$agRestore = New-Button '還原上次切換' 366 380 150 {
    Invoke-Action {
        $path = Join-Path $script:AGStorePath 'last-switch.rollback'
        if (!(Test-Path -LiteralPath $path)) { throw '目前沒有 Antigravity 切換還原點。' }
        Switch-AGAccount $path
    } { Refresh-AGAccounts }
}
$agLogin = New-Button '引導登入新帳號' 196 380 160 {
    Invoke-Action { Start-AGGuidedLogin } { Refresh-AGAccounts }
}
$agDelete = New-Button '刪除已儲存帳號' 526 380 160 {
    Invoke-Action {
        if (!$agList.SelectedItems.Count) { throw '請先選擇要刪除的 Antigravity 帳號。' }
        Confirm-AccountDeletion ([string]$agList.SelectedItems[0].Tag) -Antigravity
    } { Refresh-AGAccounts }
}
$agRefresh = New-Button '重新整理帳號與額度' 1086 380 186 { Invoke-Action { Refresh-AGAccounts -QueryQuota } }
$agLog = New-Button '查看日誌 (Log)' 1114 16 158 {
    if (!(Test-Path -LiteralPath $script:LogPath)) { Write-SwitcherLog 'INFO' '切換工具日誌初始化' }
    Start-Process notepad.exe -ArgumentList "`"$script:LogPath`""
}
$agStatus = New-Label '只切換 Antigravity 認證；保留工作區、對話及設定。' 26 430 1066 40
$agStatus.ForeColor = [Drawing.Color]::FromArgb(45,75,90)
$agNote = New-Label '帳號右側圖示：紙飛機＝手動發送 hi（預設 gemini-helium-low，不自動查詢）；時鐘＝開關自動發送排程（5h 重置後 1 分鐘自動發送並查詢，需先查詢額度；重啟即關閉）。雙擊帳號可單獨查詢額度。G：Gemini、C：Claude/GPT；* 為模型額度（週期未標示）。' 26 480 1246 42
$agNote.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 8)
$script:Buttons=@($save,$switch,$login,$restore,$addApiKey,$delete,$billing,$refresh,$viewLog,$codexModelSettings,$agSave,$agSwitch,$agRestore,$agLogin,$agDelete,$agRefresh,$agLog,$agModelSettings)
if ($IsolatedAntigravityTestPath) {
    foreach ($button in $codexTab.Controls) { if ($button -is [Windows.Forms.Button]) { $button.Enabled=$false } }
    $currentLabel.Text = '獨立測試模式：未讀取既有 Codex 帳號與備份。'
    $status.Text = '此分頁在獨立測試模式停用。'
}
$quotaTimer = New-Object Windows.Forms.Timer
$quotaTimer.Interval = 200
$quotaTimer.Add_Tick({ Update-CodexBillingCycles; Start-NextQuotaQuery; Update-QuotaResults; Update-AGQuotaResults; Update-WakeupResults; Update-AutoWakeupSchedules })
function Initialize-WebDashboardTab {
    $script:CurrentPage = $webTab

    $webTitle = New-Label 'Codex / Antigravity 遠端 Web 儀表板與副機切換' 24 16 580 34
    $webTitle.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 16, [Drawing.FontStyle]::Bold)

    $script:webStatusBadge = New-Label '狀態：[未啟動]' 610 22 480 26
    $script:webStatusBadge.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 10.5, [Drawing.FontStyle]::Bold)
    $script:webStatusBadge.ForeColor = [Drawing.Color]::DimGray
    $script:webStatusBadge.TextAlign = 'TopRight'

    # === 群組 1: Web 伺服器控制 (左半部) ===
    $grpServer = New-Object Windows.Forms.GroupBox
    $grpServer.Text = 'Web 儀表板服務'
    $grpServer.SetBounds(24, 55, 520, 275)
    $grpServer.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 9.5)
    $webTab.Controls.Add($grpServer)

    $lblPort = New-Object Windows.Forms.Label
    $lblPort.Text = '監聽 Port：'
    $lblPort.SetBounds(20, 32, 100, 24)
    $grpServer.Controls.Add($lblPort)

    $script:webPortBox = New-Object Windows.Forms.TextBox
    $script:webPortBox.Text = '8998'
    $script:webPortBox.SetBounds(130, 29, 90, 26)
    $grpServer.Controls.Add($script:webPortBox)

    $lblPin = New-Object Windows.Forms.Label
    $lblPin.Text = '動態驗證碼：'
    $lblPin.SetBounds(20, 72, 100, 24)
    $grpServer.Controls.Add($lblPin)

    $script:webPinDisplay = New-Object Windows.Forms.Label
    $script:webPinDisplay.Text = '未啟動'
    $script:webPinDisplay.SetBounds(130, 69, 120, 26)
    $script:webPinDisplay.Font = New-Object Drawing.Font('Consolas', 12, [Drawing.FontStyle]::Bold)
    $script:webPinDisplay.ForeColor = [Drawing.Color]::DarkSlateBlue
    $grpServer.Controls.Add($script:webPinDisplay)

    $btnRefreshPin = New-Object Windows.Forms.Button
    $btnRefreshPin.Text = '產生新 PIN'
    $btnRefreshPin.SetBounds(260, 66, 130, 32)
    $btnRefreshPin.Add_Click({
        if ($script:WebDashboardInstance -and $script:WebDashboardInstance.IsRunning) {
            $newPin = $script:WebDashboardInstance.GenerateNewPin()
            $script:webPinDisplay.Text = $newPin
            Write-SwitcherLog 'INFO' '已手動更換 Web 儀表板驗證碼' "新 PIN=$newPin"
        }
    })
    $grpServer.Controls.Add($btnRefreshPin)

    $script:webUrlLabel = New-Object Windows.Forms.Label
    $script:webUrlLabel.Text = '連線網址：尚未啟動'
    $script:webUrlLabel.SetBounds(20, 112, 480, 24)
    $script:webUrlLabel.ForeColor = [Drawing.Color]::FromArgb(30, 90, 160)
    $script:webUrlLabel.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 9, [Drawing.FontStyle]::Bold)
    $grpServer.Controls.Add($script:webUrlLabel)

    $script:webStartBtn = New-Object Windows.Forms.Button
    $script:webStartBtn.Text = '▶ 啟動服務'
    $script:webStartBtn.SetBounds(20, 150, 150, 36)
    $script:webStartBtn.BackColor = [Drawing.Color]::FromArgb(235, 245, 235)
    $script:webStartBtn.Add_Click({
        $port = 8998
        [int]::TryParse($script:webPortBox.Text, [ref]$port) | Out-Null
        $rHost = if ($script:webRemoteHostBox.Text.Trim()) { $script:webRemoteHostBox.Text.Trim() } else { '192.168.1.195' }
        $rUser = if ($script:webRemoteUserBox.Text.Trim()) { $script:webRemoteUserBox.Text.Trim() } else { 'vince' }
        $rPort = 22
        [int]::TryParse($script:webRemotePortBox.Text, [ref]$rPort) | Out-Null
        if ($rPort -lt 1 -or $rPort -gt 65535) { $rPort = 22 }
        $rCodexPath = if ($script:webRemotePathBox.Text.Trim()) { $script:webRemotePathBox.Text.Trim() } else { '~/.codex/auth.json' }
        $rAgBin = $script:webRemoteAGBinBox.Text.Trim()
        $codexKey = ''
        try { $codexKey = (Read-Current).Identity.Key } catch { }
        $agKey = ''
        try { $agKey = (Read-AGCurrent).Identity.Key } catch { }

        try {
            $script:WebDashboardInstance = Start-WebDashboard -Port $port -HostActiveKey $codexKey -AGHostActiveKey $agKey -RemoteHost $rHost -RemoteUser $rUser -RemotePort $rPort -RemoteCodexPath $rCodexPath -RemoteAGBin $rAgBin
        } catch {
            $script:WebDashboardInstance = $null
        }

        if ($script:WebDashboardInstance -and $script:WebDashboardInstance.IsRunning) {
            $localIp = (Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias 'Wi-Fi*', '以太網*', 'Ethernet*' -ErrorAction SilentlyContinue |
                Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
                Select-Object -First 1).IPAddress
            if (!$localIp) { $localIp = $script:WebDashboardInstance.HostIp }
            if (!$localIp) { $localIp = 'localhost' }
            $script:webUrlLabel.Text = "連線網址：http://$localIp`:$($script:WebDashboardInstance.Port)/"
            $script:webPinDisplay.Text = $script:WebDashboardInstance.Pin
            $script:webStatusBadge.Text = "狀態：運行中 (Port $($script:WebDashboardInstance.Port))"
            $script:webStatusBadge.ForeColor = [Drawing.Color]::ForestGreen
            $script:webStartBtn.Enabled = $false
            $script:webStopBtn.Enabled = $true
            $script:webOpenBrowserBtn.Enabled = $true
            $script:webPortBox.Enabled = $false
            Sync-WebDashboardAccounts
            Write-SwitcherLog 'INFO' 'Web 儀表板已啟動' "Port=$($script:WebDashboardInstance.Port) PIN=$($script:WebDashboardInstance.Pin)"
        } else {
            [Windows.Forms.MessageBox]::Show('無法啟動 Web 服務，可能 Port 已被佔用。', '啟動失敗', 'OK', 'Error') | Out-Null
        }
    })
    $grpServer.Controls.Add($script:webStartBtn)

    $script:webStopBtn = New-Object Windows.Forms.Button
    $script:webStopBtn.Text = '■ 停止服務'
    $script:webStopBtn.SetBounds(180, 150, 110, 36)
    $script:webStopBtn.Enabled = $false
    $script:webStopBtn.Add_Click({
        Stop-WebDashboard
        $script:webStatusBadge.Text = "狀態：[已停止]"
        $script:webStatusBadge.ForeColor = [Drawing.Color]::DimGray
        $script:webUrlLabel.Text = "連線網址：尚未啟動"
        $script:webPinDisplay.Text = "未啟動"
        $script:webStartBtn.Enabled = $true
        $script:webStopBtn.Enabled = $false
        $script:webOpenBrowserBtn.Enabled = $false
        $script:webPortBox.Enabled = $true
        Write-SwitcherLog 'INFO' 'Web 儀表板已停止'
    })
    $grpServer.Controls.Add($script:webStopBtn)

    $script:webOpenBrowserBtn = New-Object Windows.Forms.Button
    $script:webOpenBrowserBtn.Text = '在瀏覽器開啟'
    $script:webOpenBrowserBtn.SetBounds(300, 150, 140, 36)
    $script:webOpenBrowserBtn.Enabled = $false
    $script:webOpenBrowserBtn.Add_Click({
        if ($script:WebDashboardInstance -and $script:WebDashboardInstance.IsRunning) {
            Start-Process "http://localhost:$($script:WebDashboardInstance.Port)/"
        }
    })
    $grpServer.Controls.Add($script:webOpenBrowserBtn)

    $lblServerHint = New-Object Windows.Forms.Label
    $lblServerHint.Text = '提示：在 Linux 副機或同網段瀏覽器打開上方網址，輸入 6 碼 PIN 即可切換 Codex 與 Antigravity 帳號。'
    $lblServerHint.SetBounds(20, 205, 480, 56)
    $lblServerHint.ForeColor = [Drawing.Color]::DimGray
    $lblServerHint.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 8.5)
    $grpServer.Controls.Add($lblServerHint)

    # === 群組 2: Linux 副機連線設定 (右半部) ===
    $grpRemote = New-Object Windows.Forms.GroupBox
    $grpRemote.Text = 'Linux 副機目標設定 (SSH 通道)'
    $grpRemote.SetBounds(560, 55, 530, 275)
    $grpRemote.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 9.5)
    $webTab.Controls.Add($grpRemote)

    $lblHost = New-Object Windows.Forms.Label
    $lblHost.Text = '副機 IP：'
    $lblHost.SetBounds(20, 30, 100, 24)
    $grpRemote.Controls.Add($lblHost)

    $script:webRemoteHostBox = New-Object Windows.Forms.TextBox
    $script:webRemoteHostBox.Text = '192.168.1.195'
    $script:webRemoteHostBox.SetBounds(130, 27, 220, 26)
    $script:webRemoteHostBox.Add_Leave({ Sync-WebDashboardAccounts })
    $grpRemote.Controls.Add($script:webRemoteHostBox)

    $lblUser = New-Object Windows.Forms.Label
    $lblUser.Text = 'SSH 帳號：'
    $lblUser.SetBounds(20, 66, 100, 24)
    $grpRemote.Controls.Add($lblUser)

    $script:webRemoteUserBox = New-Object Windows.Forms.TextBox
    $script:webRemoteUserBox.Text = 'vince'
    $script:webRemoteUserBox.SetBounds(130, 63, 130, 26)
    $script:webRemoteUserBox.Add_Leave({ Sync-WebDashboardAccounts })
    $grpRemote.Controls.Add($script:webRemoteUserBox)

    $lblSshPort = New-Object Windows.Forms.Label
    $lblSshPort.Text = 'Port：'
    $lblSshPort.SetBounds(275, 66, 50, 24)
    $grpRemote.Controls.Add($lblSshPort)

    $script:webRemotePortBox = New-Object Windows.Forms.TextBox
    $script:webRemotePortBox.Text = '22'
    $script:webRemotePortBox.SetBounds(325, 63, 60, 26)
    $script:webRemotePortBox.Add_Leave({ Sync-WebDashboardAccounts })
    $grpRemote.Controls.Add($script:webRemotePortBox)

    $lblRemotePath = New-Object Windows.Forms.Label
    $lblRemotePath.Text = 'Codex 目標檔：'
    $lblRemotePath.SetBounds(20, 102, 105, 24)
    $grpRemote.Controls.Add($lblRemotePath)

    $script:webRemotePathBox = New-Object Windows.Forms.TextBox
    $script:webRemotePathBox.Text = '~/.codex/auth.json'
    $script:webRemotePathBox.SetBounds(130, 99, 360, 26)
    $script:webRemotePathBox.Add_Leave({ Sync-WebDashboardAccounts })
    $grpRemote.Controls.Add($script:webRemotePathBox)

    $lblRemoteAGBin = New-Object Windows.Forms.Label
    $lblRemoteAGBin.Text = 'AG 執行檔：'
    $lblRemoteAGBin.SetBounds(20, 138, 105, 24)
    $grpRemote.Controls.Add($lblRemoteAGBin)

    $script:webRemoteAGBinBox = New-Object Windows.Forms.TextBox
    $script:webRemoteAGBinBox.Text = ''
    $script:webRemoteAGBinBox.SetBounds(130, 135, 360, 26)
    $script:webRemoteAGBinBox.Add_Leave({ Sync-WebDashboardAccounts })
    $grpRemote.Controls.Add($script:webRemoteAGBinBox)

    $script:webTestSshBtn = New-Object Windows.Forms.Button
    $script:webTestSshBtn.Text = '測試副機 SSH 連線'
    $script:webTestSshBtn.SetBounds(130, 174, 180, 34)
    $script:webTestSshBtn.Add_Click({
        $h = $script:webRemoteHostBox.Text.Trim()
        $u = $script:webRemoteUserBox.Text.Trim()
        $p = 22
        [int]::TryParse($script:webRemotePortBox.Text, [ref]$p) | Out-Null
        $script:webTestSshBtn.Enabled = $false
        $script:webTestSshBtn.Text = "連線測試中…"
        $form.Refresh()
        try {
            $sshArgs = @("-p", $p, "-o", "BatchMode=yes", "-o", "ConnectTimeout=4", "-o", "StrictHostKeyChecking=accept-new", "$u@$h", "echo OK_REMOTE")
            $proc = Start-Process -FilePath "ssh.exe" -ArgumentList $sshArgs -Wait -NoNewWindow -PassThru
            if ($proc.ExitCode -eq 0) {
                [Windows.Forms.MessageBox]::Show("SSH 連線測試成功！`r`n`r`n目標副機：$u@$h`:$p`r`n狀態：SSH 通道就緒，可安全進行 Codex 與 Antigravity 憑證派送。", "連線成功", "OK", "Information") | Out-Null
            } else {
                [Windows.Forms.MessageBox]::Show("SSH 連線測試失敗 (ExitCode: $($proc.ExitCode))。`r`n請確認副機 IP、帳號及金鑰設定是否正確。", "連線失敗", "OK", "Warning") | Out-Null
            }
        } catch {
            [Windows.Forms.MessageBox]::Show("連線異常：$($_.Exception.Message)", "錯誤", "OK", "Error") | Out-Null
        } finally {
            $script:webTestSshBtn.Enabled = $true
            $script:webTestSshBtn.Text = "測試副機 SSH 連線"
        }
    })
    $grpRemote.Controls.Add($script:webTestSshBtn)

    $lblRemoteHint = New-Object Windows.Forms.Label
    $lblRemoteHint.Text = 'AG 執行檔留空自動偵測 ~/.local/bin/antigravity；Antigravity 寫入副機 GNOME Keyring (gemini:antigravity) 並校驗，暫存即時覆寫銷毀。'
    $lblRemoteHint.SetBounds(20, 216, 490, 48)
    $lblRemoteHint.ForeColor = [Drawing.Color]::DimGray
    $lblRemoteHint.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 8.5)
    $grpRemote.Controls.Add($lblRemoteHint)

    # === 群組 3: 防衝突安全鎖定保護 (下方橫條) ===
    $grpLock = New-Object Windows.Forms.GroupBox
    $grpLock.Text = '防衝突安全鎖定機制 (Collision Lock)'
    $grpLock.SetBounds(24, 345, 1066, 175)
    $grpLock.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 9.5)
    $webTab.Controls.Add($grpLock)

    $lblLockDesc = New-Object Windows.Forms.Label
    $lblLockDesc.Text = '為了防止主機與副機同時使用同一個 OAuth 帳號，導致 Refresh Token 在雲端互相搶佔撤銷，系統已為 Codex 與 Antigravity 啟用獨立防衝突保護：'
    $lblLockDesc.SetBounds(20, 25, 1020, 24)
    $grpLock.Controls.Add($lblLockDesc)

    $script:webHostLockLabel = New-Object Windows.Forms.Label
    $script:webHostLockLabel.Text = '[鎖定保護] Codex 主機執勤：正在讀取… ｜ Antigravity 主機執勤：正在讀取…'
    $script:webHostLockLabel.SetBounds(20, 56, 1020, 32)
    $script:webHostLockLabel.Font = New-Object Drawing.Font('Microsoft JhengHei UI', 10.5, [Drawing.FontStyle]::Bold)
    $script:webHostLockLabel.ForeColor = [Drawing.Color]::Firebrick
    $grpLock.Controls.Add($script:webHostLockLabel)

    $lblLockPolicy = New-Object Windows.Forms.Label
    $lblLockPolicy.Text = "• Web 儀表板視圖：各分頁主機執勤中帳號將高亮標示「主機使用中」，切換按鈕強制反灰禁用。`r`n• 伺服器 API 防護：POST /api/switch-remote 依產品各自比對主機活躍 Key 並回傳 403 Forbidden，嚴禁跨產品憑證派送。"
    $lblLockPolicy.SetBounds(20, 96, 1020, 48)
    $lblLockPolicy.ForeColor = [Drawing.Color]::FromArgb(60, 75, 90)
    $grpLock.Controls.Add($lblLockPolicy)
}

Initialize-WebDashboardTab
Initialize-GuildView
$form.Add_Shown({ if ($script:CurrentViewMode -eq 'Guild') { Update-GuildView } })
$form.Add_FormClosing({ $quotaTimer.Stop(); Stop-QuotaQueries; Stop-AGQuotaQueries; Stop-AutoWakeupSchedules; Stop-WakeupJobs; Stop-WebDashboard })
try {
    if ($PreviewPath) {
        $currentLabel.Text='登入檔帳號：account-a@example.invalid'
        $item=New-Object Windows.Forms.ListViewItem('account-a@example.invalid')
        foreach ($value in @('plus','78% (15:08)','84% (6.8d)','目前','已更新 12:05:10','2026-09-17 12:00')) { [void]$item.SubItems.Add($value) }
        $item.UseItemStyleForSubItems=$false
        $item.SubItems[2].ForeColor=Get-QuotaColor 78
        $item.SubItems[3].ForeColor=Get-QuotaColor 84
        [void]$list.Items.Add($item)
        $item=New-Object Windows.Forms.ListViewItem('account-b@example.invalid')
        foreach ($value in @('—','未知','未知','','需重新授權','2026-09-16 09:00')) { [void]$item.SubItems.Add($value) }
        [void]$list.Items.Add($item)
        $agCurrentLabel.Text = '目前登入：account-b@example.invalid'
        $apiItem=New-Object Windows.Forms.ListViewItem('API 測試帳號 (API key · 12345678)')
        foreach ($value in @('API key','USD 12.34','估 USD 87.66 (87.7%)','','已更新（估算） 12:05:17','2026-11-15 12:00')) { [void]$apiItem.SubItems.Add($value) }
        [void]$apiList.Items.Add($apiItem)
        $agItem = New-Object Windows.Forms.ListViewItem('account-b@example.invalid')
        foreach ($value in @('Pro','G 86% (21:40) / C 100% (22:10)','G 48% (1.1d) / C 1% (2.5d)','目前','已更新 12:05:25','2026-09-24 12:00')) { [void]$agItem.SubItems.Add($value) }
        $agItem.UseItemStyleForSubItems=$false
        $agItem.SubItems[2].ForeColor=Get-QuotaColor 86
        $agItem.SubItems[3].ForeColor=Get-QuotaColor 1
        [void]$agList.Items.Add($agItem)
        $form.Show(); $form.Refresh()
        $bitmap=New-Object Drawing.Bitmap($form.Width,$form.Height)
        try { $form.DrawToBitmap($bitmap,(New-Object Drawing.Rectangle(0,0,$form.Width,$form.Height))); $bitmap.Save($PreviewPath,[Drawing.Imaging.ImageFormat]::Png) } finally { $bitmap.Dispose() }
if ($PreviewAntigravityPath) {
    $tabs.SelectedTab = $agTab
    $form.Refresh()
    $bitmap = New-Object Drawing.Bitmap($form.Width,$form.Height)
    try { $form.DrawToBitmap($bitmap,(New-Object Drawing.Rectangle(0,0,$form.Width,$form.Height))); $bitmap.Save($PreviewAntigravityPath,[Drawing.Imaging.ImageFormat]::Png) } finally { $bitmap.Dispose() }
}
if ($PreviewGuildPath) {
    Set-ViewMode 'Guild'
    $script:CurrentGuildProduct = 'Codex'
    Update-GuildView
    $form.Refresh()
    $bitmap = New-Object Drawing.Bitmap($form.Width,$form.Height)
    try { $form.DrawToBitmap($bitmap,(New-Object Drawing.Rectangle(0,0,$form.Width,$form.Height))); $bitmap.Save($PreviewGuildPath,[Drawing.Imaging.ImageFormat]::Png) } finally { $bitmap.Dispose() }
}
if ($PreviewGuildAGPath) {
    Set-ViewMode 'Guild'
    $script:CurrentGuildProduct = 'Antigravity'
    Update-GuildView
    $form.Refresh()
    $bitmap = New-Object Drawing.Bitmap($form.Width,$form.Height)
    try { $form.DrawToBitmap($bitmap,(New-Object Drawing.Rectangle(0,0,$form.Width,$form.Height))); $bitmap.Save($PreviewGuildAGPath,[Drawing.Imaging.ImageFormat]::Png) } finally { $bitmap.Dispose() }
}
if ($PreviewWebPath) {
    $tabs.SelectedTab = $webTab
    $form.Refresh()
    $bitmap = New-Object Drawing.Bitmap($form.Width,$form.Height)
    try { $form.DrawToBitmap($bitmap,(New-Object Drawing.Rectangle(0,0,$form.Width,$form.Height))); $bitmap.Save($PreviewWebPath,[Drawing.Imaging.ImageFormat]::Png) } finally { $bitmap.Dispose() }
}
if ($script:MotionTimer) { $script:MotionTimer.Stop(); $script:MotionTimer.Dispose() }
$form.Close()
    } else {
        Write-SwitcherLog 'INFO' '切換工具視窗已開啟' "PID=$PID"
        if (!$IsolatedAntigravityTestPath) {
            try {
                $legacyStore = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'CodexAccountSwitcher'
                $imported = Import-LegacyCodexBackups $legacyStore
                if ($imported) { Write-SwitcherLog 'INFO' '已繼承舊版 Codex 帳號備份' "Count=$imported" }
            } catch {
                Write-SwitcherLog 'WARN' '舊版 Codex 帳號備份繼承未完成' $_.Exception.Message
                $status.Text = '舊版帳號備份繼承未完成：' + $_.Exception.Message
            }
            Refresh-Accounts
        }
        Refresh-AGAccounts
        $quotaTimer.Start()
        [void]$form.ShowDialog()
    }
} finally {
    $quotaTimer.Stop(); $quotaTimer.Dispose(); Stop-QuotaQueries; Stop-AGQuotaQueries; Stop-AutoWakeupSchedules; Stop-WakeupJobs; Stop-WebDashboard
    if (!$isPreviewMode) { Write-SwitcherLog 'INFO' '切換工具視窗已結束' }
    $form.Dispose()
    if ($appIcon) { $appIcon.Dispose() }
    if ($script:AppIconBig) { $script:AppIconBig.Dispose() }
    if ($acquired) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
