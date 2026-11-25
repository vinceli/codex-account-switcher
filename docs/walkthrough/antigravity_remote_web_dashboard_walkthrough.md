# Antigravity 遠端 Web 儀表板憑證更新實作與驗證記錄 (Walkthrough)

## 1. 變更總覽

比照 Codex 遠端切換架構，本次實作已為 **Antigravity** 補齊透過區網 Web 儀表板與 OpenSSH 安全通道推送憑證至 Linux 副機（`192.168.1.195`）的完整支援：

1. **Web 後端與 API 擴充 (`src/WebDashboard.ps1`)**：
   - `CodexSwitcher.Web.DashboardServer` 新增獨立的 `AGAccountCredentials` 憑證字典、`AGHostActiveKey`、`AGAccountsJson`、`RemoteCodexPath`、`RemoteAGBin`，與 Codex 憑證池完全隔離。
   - `GET /api/status` 維持原有欄位向下相容，並新增 `remote_port`、`remote_codex_path`、`remote_ag_bin`、`codex_host_active_key`、`antigravity_host_active_key` 與 `products: ["codex", "antigravity"]`。
   - `GET /api/accounts?product=codex|antigravity` 與 `POST /api/switch-remote`（選填 `product`，預設 `codex`）新增參數白名單校驗（主機、使用者、連接埠、路徑與產品類型），不合規回傳 `400 Bad Request`；命中主機使用中帳號各自回傳 `403 Forbidden`；跨產品 Key 隔離回傳 `404 Not Found`。
   - 新增 `PushAntigravityToRemote`：以無 BOM 原始 UTF-8 JSON 透過 `scp.exe` 傳至副機 `0700` 暫存區後，以 Base64 封裝遠端腳本執行前置檢查（確認 `secret-tool`、D-Bus socket、GNOME Keyring 已解鎖，且無 `agy` / `antigravity-ide` 衝突）、備份原 Keyring 憑證供失敗回滾、精準比對執行檔路徑停止目標 Antigravity Desktop 與所屬 `language_server`（不誤殺 IDE）、寫入 GNOME Keyring（`service=gemini`、`username=antigravity`）並進行讀回比對驗證、同步覆蓋已存在的 `~/.gemini/jetski-standalone-oauth-token`（`chmod 600`），最後依 X11/D-Bus 環境重啟副機 Antigravity Desktop；所有本機與副機暫存檔於結束或異常時覆寫歸零並刪除。
2. **主程式與額度同步整合 (`src/CodexAccountSwitcher.ps1`、`src/AntigravityQuota.ps1`)**：
   - 更新 `Sync-WebDashboardAccounts` 同步 Codex（`Read-Current`）與 Antigravity（`Read-AGCurrent`）雙產品執勤狀態、帳號清單、額度摘要與憑證位元組，並同步更新「遠端副機 (Web)」分頁主機鎖定標籤。
   - 在 `Refresh-AGAccounts` 與 `Update-AGQuotaResults` 觸發 `Sync-WebDashboardAccounts`。
   - 修正 `Initialize-WebDashboardTab` 啟動按鈕呼叫 `Start-WebDashboard` 的參數與 `RemotePort` 同步，並新增選填「**AG 執行檔**」欄位與即時異動同步。
3. **Web 前端雙分頁介面 (`src/assets/web/index.html`)**：
   - 頂部新增 **⚡ Codex** 與 **🌌 Antigravity** 分頁切換列與目標儲存位置指示（`~/.codex/auth.json` vs `GNOME Keyring (gemini:antigravity)`）。
   - 加入 HTML 跳脫與 DOM 事件綁定渲染卡片，Antigravity 卡片顯示 G／C／A 五小時／模型額度、每週額度與詳細提示，鎖定中帳號反灰停用。

---

## 2. 異動檔案清單

| 檔案路徑 | 動作 | 職責說明 |
| :--- | :--- | :--- |
| `src/WebDashboard.ps1` | 修改 | 擴充雙產品憑證隔離、Query String、輸入安全檢查、`PushAntigravityToRemote` 與狀態更新 |
| `src/CodexAccountSwitcher.ps1` | 修改 | 雙產品 Web 同步、`Refresh-AGAccounts` 同步、修正啟動參數與新增 AG 執行檔設定 |
| `src/AntigravityQuota.ps1` | 修改 | 非同步額度更新與完成時同步更新 Web 儀表板狀態 |
| `src/assets/web/index.html` | 修改 | 雙產品分頁切換、安全渲染與 Antigravity G／C／A 額度／切換確認提示 |
| `tests/WebDashboard.Tests.ps1` | 修改 | 新增測試 8～12（雙產品狀態、AG 鎖定 `403`、跨產品隔離 `404`、Mock 推送、刪除同步與注入防禦） |
| `tests/AccountIdentity.Tests.ps1` | 修改 | 擴充 `Update-WebDashboardState` 模擬簽章並驗證 `Refresh-AGAccounts` 與刪除清空 Web 同步 |
| `tests/AccountManagementUi.Tests.ps1` | 修改 | 隔離 UI 測試之 `Read-AGCurrent` 並驗證遠端副機設定控制項非重疊排版 |
| `README.md` | 修改 | 更新遠端 Web 儀表板特色與 Codex／Antigravity 操作說明 |
| `docs/spec/architecture.md` | 修改 | 更新 §2.1 第 9 點遠端 Web 儀表板雙產品架構職責 |
| `docs/implementation_plan/antigravity_remote_web_dashboard.md` | 新增 | 歸檔本次實作計畫 |
| `docs/walkthrough/antigravity_remote_web_dashboard_walkthrough.md` | 新增 | 歸檔本次驗證記錄 |

---

## 3. 驗證與測試結果

### 3.1 遠端環境探測（唯讀）
已透過 OpenSSH 對目標副機（`192.168.1.195`，Rocky Linux 9.9，Antigravity 2.29.0）執行唯讀檢查，確認：
- 副機 GNOME Keyring（`org.freedesktop.Secret.Generic`，`service=gemini`、`username=antigravity`）與本機 Windows `gemini:antigravity` 採相同 JSON 結構（`auth_method`、`id_token_email`、`token`、`writer_id`）。
- 副機同時存在 `secret-tool`、`gdbus`、`python3` 及已解鎖之預設 Keyring 集合（`Locked == false`），且 `secret-tool store` 採標準輸入寫入並更新既有項目。
- 副機同時裝有 `/home/vince/.local/bin/antigravity`（指向 `/home/vince/apps/antigravity/antigravity`）與 `/home/vince/.local/bin/antigravity-ide`，支援依實際執行檔路徑精準區分程序樹。

### 3.2 自動化全套回歸測試 (`tests/Run-SelfTest.ps1`)
執行指令：
```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-SelfTest.ps1
```
實測結果（退出碼 `0`，全部 `.ps1` 檔皆保持 UTF-8 BOM）：
- 核心自我驗證（Codex / Antigravity 憑證讀寫、程序管理、額度解析）：`PASS`
- `AntigravityProcess.Tests.ps1`：`PASS`
- `AccountIdentity.Tests.ps1`：新增驗證 `Refresh-AGAccounts` 與刪除清空 Web AG 同步，`PASS`
- `AntigravityQuota.Tests.ps1`、`Quota.Tests.ps1`、`Billing.Tests.ps1`、`GuildDialog.Tests.ps1`：`PASS`
- `AccountManagementUi.Tests.ps1`：新增遠端副機 UI 控制項不重疊驗證，`PASS`
- `WebDashboard.Tests.ps1`：測試 1～12 全數通過（涵蓋 Codex 向下相容、Antigravity 雙產品狀態、獨立防衝突 `403`、跨產品隔離 `404`、Mock 推送、刪除同步清空與惡意參數 `400` 防禦），`PASS`

> [!NOTE]
> 為避免中斷副機目前正在執行的 Antigravity 工作階段，本次自動化驗證採唯讀環境探測與 `MockPushForTesting` 模擬推送，尚未對線上副機執行實際憑證切換。

---

## 4. 實機驗收建議步驟

1. 在主機啟動 `CodexAccountSwitcher.exe`（或 `src\CodexAccountSwitcher.ps1`），確認 Antigravity 分頁已載入備份帳號。
2. 切換至「**遠端副機 (Web)**」分頁，確認副機 IP（`192.168.1.195`）、SSH 帳號（`vince`）、Port（`22`）正確後，點擊「**測試副機 SSH 連線**」確認通道就緒，再點擊「**▶ 啟動服務**」。
3. 使用區網或副機瀏覽器開啟主機顯示的連線網址並輸入 6 碼 PIN 解鎖。
4. 點選頂部 **🌌 Antigravity** 分頁，確認主機正在執勤的帳號顯示為「**主機使用中**」且無法點擊切換；選擇另一備用帳號點擊「**🚀 切換至 Linux 副機**」。
5. 確認副機 Antigravity Desktop 自動重啟並切換為目標帳號，且原 `antigravity-ide` 與工作區／對話紀錄維持不變。
