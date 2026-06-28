# 七保計時器 安裝指南

## 主要功能

- 跨平台同步倒數計時器（Windows / Android / iOS / macOS）
- NTP 網路時間同步,所有裝置誤差約 ±10 毫秒
- 四種語言介面：English / 繁體中文 / 简体中文 / 日本語
- 亮色 / 深色 / 跟隨系統主題
- 進階模式：可同時顯示最多 2 個偏移計時器
- 手動校準：以毫秒微調顯示時間（預設 0,收合於設定畫面底部,通常無需更改）
- 懸浮視窗更新率上限：預設「流暢」依裝置原生更新率,可選 10 / 15 / 30 / 60 / 120 fps 以限制重繪、節省電量
- 顯示毫秒開關：預設開啟;關閉後隱藏百分秒欄位,顯示精簡的 MM:SS,懸浮視窗仍維持置中並貼合較短的文字
- 純唯讀懸浮視窗,不讀取遊戲畫面、不注入指令
- 內建 Inter Bold 等寬數字字體

## Windows

依 [`docs/windows-artifacts.md`](docs/windows-artifacts.md) 從原始碼建置 `NanahoTimer.exe`,雙擊執行即可。首次執行時 SmartScreen 警告為正常現象,選「更多資訊」→「仍要執行」。

## Android

1. **設定** → **應用程式** → **特殊應用程式存取權** → **安裝未知應用程式** → 允許瀏覽器
2. 依 [`docs/android-build.md`](docs/android-build.md) 從原始碼建置 APK 然後安裝
3. 啟動懸浮計時器時,授予「顯示在其他應用程式上層」權限

## iOS（透過側載安裝）

iPhone / iPad 需用第三方工具側載 `.ipa` 檔。可透過 GitHub Actions 的「iOS Build」工作流程手動建置未簽名的 sideload `.ipa`（見 [`docs/apple-build.md`](docs/apple-build.md)）。

> **重要**：免費 Apple ID 簽名的 app **7 天到期**,需重新簽名(re-sign)才能繼續開啟。

### 方法一：Sideloadly（單次手動側載）

桌面端工具,USB 連接後拖曳 `.ipa` 即可安裝。

完整教學請參考官網：<https://sideloadly.io>

重點：
- 免費 Apple ID 簽名 7 天到期,需每週手動重簽一次
- 同一 Apple ID 最多同時簽 3 個 app
- Pro 版支援 Wi-Fi 自動續簽

### 方法二：AltStore（推薦 — 自動續簽）

PC / Mac 端執行 **AltServer**,iPhone 端裝 **AltStore**,兩者在同一 Wi-Fi 時 AltStore 會在背景自動續簽,完全免費且不需手動操作。

完整教學請參考官網：<https://altstore.io>

重點：
- 安裝 AltServer 到 PC / Mac
- 透過 AltServer 安裝 AltStore 到 iPhone / iPad
- 在 AltStore 中點 **My Apps** → **+** → 選擇 `.ipa`
- 維持 AltServer 執行 + 同一 Wi-Fi,就會自動續簽


### 簽名小提醒

| 簽名方式 | 有效期 | 需要 |
|---------|-------|------|
| 免費 Apple ID + Sideloadly | 7 天 | 每週手動重簽 |
| 免費 Apple ID + AltStore | 7 天 | AltServer 執行中 + Wi-Fi(自動續簽) |
| Apple Developer Program ($99/年) | 1 年 | 付費帳號 |

## macOS

macOS 版以浮動視窗（永遠置頂的懸浮計時器）取代 iOS 的子母畫面（PiP）,功能與 iOS 設定畫面相同,但沒有指令追蹤與第二螢幕全螢幕模式。

可透過 GitHub Actions 的「Build iOS & macOS」工作流程手動建置未簽名的 `.app`（壓縮檔 `NanahoTimer-macos-app`）。下載解壓後:

1. 將 `NanahoTimer.app` 移到「應用程式」資料夾
2. 首次開啟時 Gatekeeper 會擋下未簽名 app,請在 Finder 中對 app 按右鍵 →「打開」→ 再次「打開」
3. 啟動計時器後點「Start Overlay」即可顯示浮動懸浮視窗,可拖曳移動,會浮在全螢幕遊戲上層
4. 設定畫面的「懸浮計時器大小」滑桿可在 50%～300% 之間即時縮放懸浮視窗(對應 Windows / Android 的縮放控制)

## 同步狀態

設定畫面右上角會顯示同步狀態晶片:

| 標籤 | 含義 |
|------|------|
| `LOCKED ±N ms` | 已鎖定,精準度 ≤ 12 ms |
| `SYNCING ±N ms` | 同步中,精準度 ≤ 25 ms |
| `DEGRADED ±N ms` | 精準度較差(> 25 ms) |
| `HOLDOVER` | 暫無新樣本,使用內建時鐘 |
| `SEARCHING` | 尚未連到 NTP 伺服器 |

## 常見問題

- **App 開啟即閃退 / 「未信任的開發者」** → 7 天簽名到期,需重簽
- **Android 看不到懸浮計時器** → 確認已授予「顯示在其他應用程式上層」權限
- **AltStore 沒能自動續簽** → 確認 AltServer 在執行、防火牆未阻擋、PC 與 iPhone 在同一 Wi-Fi
