# 實作計畫：帳號「發送 `hi`」5 小時額度倒數觸發與模型設定（Codex + Antigravity）

## 目標與已確認決策

1. **每個帳號右側新增發送圖示**：
   - 傳統清單：Codex 訂閱表格（`$list`）與 Antigravity 表格（`$agList`）；API key 表格（`$apiList`）不顯示。
   - 公會戰情室（`GuildView.ps1`）：左側先鋒主將卡片（`$script:VanguardName` 右側）與右側後備英雄卡片（「召喚出戰」左側）；Codex API key 帳號隱藏。
2. **Codex 發送機制（方案 A：隔離 `codex.exe exec`）**：
   - 預設模型：`gpt-6-luna`。
   - 建立獨立暫存 `CODEX_HOME` 與空白工作目錄 `-C`，寫入該帳號解密後的 `auth.json`，不修改主機 `~/.codex/auth.json` 與 Codex Desktop。
   - 最小 token 參數：
     `exec --ephemeral --ignore-user-config --ignore-rules --no-read-memories --no-subagents --web-search disabled --sandbox read-only --skip-git-repo-check -C "<work>" -m "<model>" --effort low --reasoning-summary none --verbosity low hi`
   - 30 秒逾時並支援取消；結束後覆寫暫存 `auth.json` 為全零再刪除暫存目錄。
   - 若目標為**非目前使用中帳號**且執行期間刷新了 `auth.json`（驗證 `Identity.Key` 相同且為 `chatgpt` 模式），同步回寫加密備份。
3. **Antigravity 發送機制（複用 Cloud Code HTTP 通道）**：
   - 複用 `src/AntigravityQuota.ps1` 的 `AntigravitySwitcher.QuotaClient`（共用 OAuth refresh、`language_server.exe` client 掃描快取、`antigravity/hub/<ver> windows/<arch>` User-Agent、`X-Aicode-Account-Track: consumer`）。
   - 預設模型：空字串（UI 顯示 `自動（最低價 flashLite）`），依 `fetchAvailableModels` 優先取 `tieredModelIds.flashLite` 第一筆未停用且非 Argon 模型，否則取 `gemini-*flash*`（排除 `image`），最後回退 `gemini-3.5-flash-lite`。
   - `POST https://daily-cloudcode-pa.googleapis.com/v1internal:generateContent`（傳送 `hi`、`maxOutputTokens: 16`、20 秒逾時、禁 redirect/cookie、256 KiB 上限、401 自動 refresh 重試）。
4. **成功後自動刷新額度**：兩產品發送成功後皆自動呼叫 `Request-AccountQuota`，立即更新 5 小時倒數時間。
5. **模型設定對話框與持久化**：
   - 入口：Codex 傳統分頁「發送模型設定」、Antigravity 傳統分頁「發送模型設定」、公會頂部「模型設定」。
   - Codex 與 Antigravity 皆使用可編輯下拉選單（`DropDown`），並提供「載入帳號可用模型」按鈕動態讀取 Antigravity 清單。
   - 設定保存於 `%LOCALAPPDATA%\CodexAntigravitySwitcher\ui-pref.json`（新增 `CodexWakeupModel`、`AntigravityWakeupModel`、`AntigravityModelCache`，保留既有公會偏好欄位）。

## 預計異動檔案

1. 新增 `src/AccountWakeup.ps1`
2. 修改 `src/AntigravityQuota.ps1`
3. 修改 `src/GuildView.ps1`
4. 修改 `src/CodexAccountSwitcher.ps1`
5. 修改 `scripts/build-installer.ps1`
6. 新增 `tests/AccountWakeup.Tests.ps1`
7. 修改 `tests/AccountManagementUi.Tests.ps1`、`tests/Run-SelfTest.ps1`
8. 文件同步：`docs/implementation_plan/account_wakeup_hi.md`、`README.md`、`docs/spec/architecture.md`

## 驗證計畫

1. 執行 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-SelfTest.ps1` 確認所有既有與新增測試通過。
2. 以 `-PreviewPath`、`-PreviewAntigravityPath`、`-PreviewGuildPath`、`-PreviewGuildAGPath` 輸出截圖至 `%TEMP%` 並檢視按鈕排列與圖示。
3. 確認 `git status` 無敏感資料與非預期檔案，換行格式符合專案既有慣例。
