# 實作計畫：發送 `hi` 自動排程機制（Codex + Antigravity）

## 1. 目標與已確認規格

- **逐帳號獨立開關**：Codex 訂閱帳號與 Antigravity 帳號各自啟停自動排程；Codex API key 帳號隱藏開關並拒絕啟用。
- **純記憶體保存（重啟自動歸零）**：排程狀態僅存於記憶體 `$script:AutoWakeupSchedules`，不寫入 `ui-pref.json` 或磁碟；關閉或重啟應用程式後自動停止並歸零。
- **啟動時不主動查詢**：啟用單一帳號自動排程時，僅採用現有已知的未來 5 小時重置時間（`ResetAt + 1 min > now`）；若未知或已過期，不觸發查詢並於狀態列提示使用者先雙擊帳號或按重新整理查詢額度。
- **自動循環執行**：
  1. 抵達 `5h 重置時間 + 1 分鐘` 時自動呼叫 `Start-AccountWakeup -IsAuto`。
  2. **僅自動發送成功時**自動呼叫 `Request-AccountQuota -SuppressDialog -AutoWakeup -PassThru` 查詢一次額度（遵守既有 3～6 秒共用查詢佇列，不彈出阻塞對話框）；手動點擊紙飛機維持**不**自動查詢。
  3. 查詢取得新的未來 `ResetAt`（大於上次已發送之 `ResetAt` 且 `+1 分鐘 > now`）後重排至 `newResetAt + 1 分鐘`，持續循環直至關閉自動發送或重啟應用程式。

## 2. 狀態機與錯誤防護

- 狀態：`WaitingReset` → `SendingHi` → `WaitingQuota` → `WaitingReset`。
- 永久性失敗（`AuthFailed` / `HTTP 401` / `Forbidden` / `ModelNotFound` / `CliUnavailable` / `需重新授權` / `存取受限`）：立即關閉該帳號排程並於狀態列與日誌提示。
- 暫時性發送失敗（`Timeout` / `NetworkError` / `RateLimited` / `HTTP 429` / `ExecFailed`）：延後 2 分鐘重試 1 次，再失敗即關閉。
- 自動查詢後未取得新未來重置時間：延後 15 秒補查 1 次；暫時性查詢失敗：延後 30 秒補查 1 次；仍失敗即關閉。
- `Stop-QuotaQueries -KeepOutgoing` / `Stop-AGQuotaQueries -KeepOutgoing` 保留標記 `AutoWakeup` 的後置查詢，避免切換帳號或一般清單重整誤中斷排程回報。
- 刪除帳號（`Remove-QuotaSnapshot`）、手動關閉排程、關閉視窗皆立即清除對應排程與進行中自動工作。
- Antigravity 依目前發送模型選擇追蹤視窗（`claude-*` / `gpt-*` 優先追蹤 `3p-5h`，其餘模型優先追蹤 `gemini-5h`，缺漏時回退另一組），變更模型設定時同步重算進行中排程。

## 3. 預計異動檔案

1. `src/CodexAccountSwitcher.ps1`：`Format-QuotaWindow` / `ConvertFrom-QuotaReply` / `Save-QuotaSnapshot` / `Restore-QuotaSnapshot` 保存與還原 5h `ResetAt`；`Stop-QuotaQueries` 保護 `AutoWakeup` 工作；`Remove-QuotaSnapshot` 清理排程；`Update-QuotaResults` 回調；`Request-AccountQuota` 支援 `-SuppressDialog` / `-AutoWakeup` / `-PassThru`；微調第 0 欄寬度（Codex `290 → 316`、AG `245 → 260`）；`$quotaTimer` 掛載 `Update-AutoWakeupSchedules`；更新提示文字與關閉清理。
2. `src/AntigravityQuota.ps1`：`ConvertFrom-AGQuotaReply` 回傳 `GeminiResetAt` / `ThirdPartyResetAt`；`Stop-AGQuotaQueries` 保護 `AutoWakeup` 工作；`Update-AGQuotaResults` 回調排程更新。
3. `src/AccountWakeup.ps1`：純記憶體排程狀態機、5h 重置時間登錄與舊快照 Tooltip 回退解析、時鐘圖示繪製與雙圖示命中／點擊處理、模型設定對話框說明與變更重算。
4. `src/GuildView.ps1`：先鋒主將卡與後備英雄卡新增自動排程切換按鈕、下次時間顯示、指紋納入排程狀態、底部戰情列顯示啟用數量。
5. `tests/AccountWakeup.Tests.ps1`：補齊啟用檢核、完整循環、AG 雙組視窗與模型切換、失敗停止與重試、刪除／關閉清理、雙圖示命中測試、公會按鈕測試與舊快照解析測試。
6. 文件同步：`docs/implementation_plan/auto_wakeup_schedule.md`、`docs/spec/architecture.md`、`README.md`。

## 4. 驗證方式

1. 執行 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-SelfTest.ps1`，確認全部測試通過。
2. 以 `-PreviewPath`、`-PreviewAntigravityPath`、`-PreviewGuildPath`、`-PreviewGuildAGPath` 輸出截圖至 `%TEMP%` 檢查排版與雙圖示無重疊。
3. 確認換行格式（LF 檔維持純 LF，CRLF 檔維持 CRLF）與 `git status -s` 無殘留暫存檔。
