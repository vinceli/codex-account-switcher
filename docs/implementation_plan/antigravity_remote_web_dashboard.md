# Antigravity 遠端 Web 儀表板憑證更新實作計畫（方案 A + 方案 1）

## 1. 目標與界線

- **主機（Windows 11）**：
  - 維持唯一金鑰庫與身分驗證中心（Single Source of Truth），以 Windows DPAPI 儲存 Codex 與 Antigravity 兩套獨立帳號憑證。
  - 在「遠端副機 (Web)」分頁同時顯示並同步 Codex 與 Antigravity 兩產品的主機執勤帳號與防衝突鎖定狀態，並修正既有的 `Start-WebDashboard` 啟動參數與 `RemotePort` 同步問題。
- **副機（Linux / Rocky Linux 9.9 / CentOS 相容，`192.168.1.195`）**：
  - 維持**副機零安裝、零常駐服務**原則。
  - 透過主機 OpenSSH/SCP 通道加密推送 Antigravity OAuth 憑證至副機 GNOME Keyring（`org.freedesktop.Secret.Generic`，`service=gemini`、`username=antigravity`），並於寫入後進行讀回驗證。
  - 若副機既有備援明文檔 `~/.gemini/jetski-standalone-oauth-token` 存在，一併以 `chmod 600` 與原子替換（`mv -f`）更新，防止 Keyring 異常退回時讀到舊帳號；若該檔原本不存在，則不主動建立。
  - 若副機 GNOME Keyring 尚未解鎖或無法透過 D-Bus 連線，立即中止並明確回報錯誤，**絕不靜默降級僅寫明文檔**。
  - 精準識別副機 Antigravity Desktop 與 `language_server` 執行檔路徑並終止其程序樹（若偵測到 `agy` 或 `antigravity-ide` 執行中則阻擋切換，避免誤關 IDE），最後自動偵測 X11 `DISPLAY`（含 XRDP `:10` 與本機 `:0`）與 D-Bus 環境背景重啟 Antigravity Desktop。
- **防衝突安全鎖定（Collision Lock）**：
  - Codex 與 Antigravity 維持完全獨立的憑證字典（`AccountCredentials` / `AGAccountCredentials`）與主機鎖定鍵（`HostActiveKey` / `AGHostActiveKey`），嚴禁跨產品派送或鎖定干擾。
  - 任何產品的主機執勤帳號在 Web 前端反灰禁止切換，後端 `POST /api/switch-remote` 強制比對並回傳 `403 Forbidden`。

---

## 2. API 與架構設計（方案 1：向下相容擴充）

### 2.1 HTTP API 端點 (`src/WebDashboard.ps1`)
- `GET /api/status`：
  - 保留原有 `running`、`port`、`remote_host`、`remote_user`、`host_active_key` 欄位確保向下相容。
  - 新增 `remote_port`、`remote_codex_path`、`remote_ag_bin`、`codex_host_active_key`、`antigravity_host_active_key`、`products: ["codex", "antigravity"]`。
- `GET /api/accounts?product=codex|antigravity`：
  - 省略 `product` 或為 `codex` 時回傳 Codex 帳號清單（`AccountsJson`）。
  - `product=antigravity` 時回傳 Antigravity 帳號清單（`AGAccountsJson`）。
  - 其他不支援的 `product` 值回傳 `400 Bad Request`。
- `POST /api/switch-remote`：
  - 接收 `product`（選填，預設 `"codex"`）、`target_key`、`remote_host`、`remote_user`。
  - 對 `remote_host`、`remote_user`、`RemotePort`、遠端路徑執行嚴格白名單檢查，防範 SSH/Shell 參數注入，不合規回傳 `400 Bad Request`。
  - 依 `product` 各自檢查主機鎖定鍵（命中回傳 `403 Forbidden`）與獨立憑證字典（缺少回傳 `404 Not Found`），並分派至 `PushAuthToRemote`（Codex）或 `PushAntigravityToRemote`（Antigravity）。

### 2.2 副機 Antigravity 遠端推送流程 (`PushAntigravityToRemote`)
1. 驗證 `credBytes` 為有效 UTF-8 JSON（以原始無 BOM 位元組寫入本機暫存檔，`finally` 全零覆寫刪除）。
2. 經 `ssh.exe` 建立 `~/.gemini/.switcher-tmp`（`chmod 700`）並以 `scp.exe` 上傳暫存憑證。
3. 以 UTF-8 Base64 編碼後經 `ssh.exe` 執行遠端 Bash 腳本（`trap cleanup EXIT` 確保所有遠端暫存與回滾檔皆以 `/dev/zero` 覆寫刪除）：
   - 解析目標 Antigravity Desktop 執行檔（自訂 `REMOTE_AG_BIN` 或自動偵測 `~/.local/bin/antigravity` 等路徑）與對應 `resources/bin/language_server`。
   - 前置檢查（關閉程序前）：確認 `secret-tool`、D-Bus socket 存在、GNOME Keyring 預設集合為未鎖定（`Locked == false`），且無其他 `agy` / `antigravity-ide` 執行中。
   - 備份現有 Keyring 憑證供失敗回滾，精準終止目標 Antigravity 程序樹（`SIGTERM` 後 `SIGKILL`）。
   - 透過 stdin 將憑證寫入 `secret-tool store --label="Password for 'antigravity' on 'gemini'" service gemini username antigravity`，並立即以 `secret-tool lookup` 讀回比對原始位元組（去除尾端換行）與 JSON 有效性；失敗時自動回滾原 Keyring 憑證。
   - 若 `~/.gemini/jetski-standalone-oauth-token` 已存在則同步原子更新（`chmod 600`）。
   - 自動偵測 X11 `DISPLAY` 並以背景行程重啟 Antigravity Desktop。

---

## 3. 模組整合與前端更新

1. **`src/CodexAccountSwitcher.ps1` & `src/AntigravityQuota.ps1`**：
   - `Sync-WebDashboardAccounts` 同步讀取 Codex（`Read-Current`）與 Antigravity（`Read-AGCurrent`）目前執勤帳號及雙產品清單、額度與憑證位元組。
   - `Refresh-AGAccounts` 與 `Update-AGQuotaResults` 在清單載入或非同步額度完成時即時觸發 `Sync-WebDashboardAccounts`。
   - 「遠端副機 (Web)」分頁新增 `AG 執行檔` 選填設定欄位，修正啟動按鈕參數與輸入框異動即時同步，並更新主機鎖定保護提示。
2. **`src/assets/web/index.html`**：
   - 頂部新增 `⚡ Codex` / `🌌 Antigravity` 產品切換分頁與對應目標儲存顯示（`~/.codex/auth.json` vs `GNOME Keyring (gemini:antigravity)`）。
   - 使用安全 HTML 跳脫與 DOM 事件綁定渲染卡片，Antigravity 分頁顯示 G／C／A 五小時／模型額度與每週額度，並於工具提示顯示詳細資訊。

---

## 4. 驗證與文件計畫

1. **自動化測試**：
   - 擴充 `tests/WebDashboard.Tests.ps1`：驗證 `/api/status` 雙產品資訊、`/api/accounts?product=antigravity`、Antigravity 防衝突 `403`、跨產品 Key 隔離 `404`、Mock 推送驗證、刪除帳號清除記憶體憑證，以及無效產品與 SSH 參數注入攔截 `400`。
   - 更新 `tests/AccountIdentity.Tests.ps1` 與 `tests/AccountManagementUi.Tests.ps1` 覆蓋雙產品 Web 同步與 UI 控制項佈局。
   - 執行完整回歸測試 `tests/Run-SelfTest.ps1`。
2. **文件同步**：
   - 同步更新 `README.md`、`docs/spec/architecture.md`，並歸檔實作計畫與變更驗證記錄（`docs/walkthrough/`）。
