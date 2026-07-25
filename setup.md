# 七保計時器 安裝指南

七保計時器是為《突擊莉莉 Last Bullet》軍團對戰(レギオンマッチ)設計的同步懸浮計時器。戰鬥時間只需設定一次,軍團裡的每一支手機、平板與電腦,都倒數到同一個百分之一秒。

安裝檔請至 **[GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases)** 下載,每一版都附更新日誌。

## 主要功能

- 跨平台同步倒數計時器（Windows / Android / iOS / macOS,另有免安裝的網頁版）
- 以 NTP 持續校準的時鐘,鎖定後可讓裝置間誤差維持在約 ±10 毫秒;斷網時計時器以暫存模式平順續走
- 四種語言介面：English / 繁體中文 / 简体中文 / 日本語
- 亮色 / 深色 / 跟隨系統主題
- 百分之一秒顯示：MM:SS:CC 精準對齊 10 毫秒邊界,以內建 Inter Bold 等寬數字繪製
- 進階偏移讀數：在計時器邊框內額外顯示最多兩組讀數,分別預先顯示若干毫秒之後的秒數位。專為報刀而生,指揮照著讀數喊,全員就能同時出手
- 手動校準：如果你的畫面顯示比隊友快或慢,可以 5 毫秒為單位微調顯示時間,範圍最多 ±1 秒。階段邊界永遠不會移動（預設 0,收合於設定畫面底部,通常無需更改）
- 畫面更新率控制：預設「流暢」依裝置原生更新率,可選 10 / 15 / 30 / 60 / 120 fps 以限制重繪、節省電量。iOS 子母畫面預設 10 fps
- 顯示毫秒開關：預設開啟;關閉後隱藏百分秒欄位,顯示精簡的 MM:SS,懸浮視窗仍維持置中並貼合較短的文字
- 軍團對戰指令追蹤器（Windows 與網頁版）：即時追蹤雙方指令,與懸浮計時器共用同一個戰鬥時鐘
- 隱私至上：沒有帳號、沒有分析、不讀取畫面、不注入操作,只連 NTP 時間伺服器

## 網頁版（免安裝）

直接以瀏覽器開啟 <https://nanaho-timer.arisu.tw/app> 即可使用完整計時器功能：同步時鐘、懸浮計時器與軍團對戰指令追蹤器,無需安裝。

## Windows

從 [GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases) 下載 `NanahoTimer.exe`,雙擊執行即可。首次執行時 SmartScreen 警告為正常現象,選「更多資訊」→「仍要執行」。

## Android

1. **設定** → **應用程式** → **特殊應用程式存取權** → **安裝未知應用程式** → 允許瀏覽器
2. 從 [GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases) 下載 APK 並安裝
3. 啟動懸浮計時器時,授予「顯示在其他應用程式上層」權限

## iOS（透過側載安裝）

iOS 版需要側載(App 不在 App Store 上),`.ipa` 檔可從 [GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases) 下載,或透過 GitHub Actions 的「Build iOS & macOS」工作流程自行建置（見 [`docs/apple-build.md`](docs/apple-build.md)）。

> **重要**：使用免費 Apple ID 時,簽章 **7 天後過期**(App 仍留在裝置上,但重簽前無法開啟),且最多同時側載 **3 個 App**。

以下兩種工具都能自動重簽,擇一使用即可。

### AltStore

在電腦上安裝 **AltServer**,iPhone / iPad 端裝 **AltStore**。只要電腦開著 AltServer、手機與它在同一 Wi-Fi,AltStore 就會在背景自動重簽。iOS 偶爾會跳過背景重簽,看到到期提醒時,開啟 AltStore 按一下 **Refresh All** 即可。

完整教學請參考官網：<https://altstore.io>

重點：
- 安裝 AltServer 到 PC / Mac
- 透過 AltServer 安裝 AltStore 到 iPhone / iPad
- 在 AltStore 中點 **My Apps** → **+** → 選擇 `.ipa`
- 維持 AltServer 執行 + 同一 Wi-Fi,就會自動重簽

### Sideloadly

桌面端工具,可用 USB 連接後拖曳 `.ipa` 安裝,也支援 Wi-Fi 側載。Sideloadly 同樣能自動重簽：讓它在電腦上保持執行,就會在到期前自動重簽。

完整教學請參考官網：<https://sideloadly.io>

重點：
- 安裝 Sideloadly 到 PC / Mac
- 首次以 USB 連接裝置並拖入 `.ipa` 安裝
- 之後保持 Sideloadly 在電腦上執行,即可自動重簽

### 簽名小提醒

| 簽名方式 | 有效期 | 需要 |
|---------|-------|------|
| 免費 Apple ID + AltStore | 7 天(自動重簽) | AltServer 執行中 + 同一 Wi-Fi |
| 免費 Apple ID + Sideloadly | 7 天(自動重簽) | Sideloadly 在電腦上保持執行 |

## macOS

macOS 版以浮動視窗（永遠置頂的懸浮計時器）取代 iOS 的子母畫面（PiP）,功能與 iOS 設定畫面相同,但沒有指令追蹤與第二螢幕全螢幕模式。

從 [GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases) 下載未簽名的 `.app` 壓縮檔,或透過 GitHub Actions 的「Build iOS & macOS」工作流程自行建置（壓縮檔 `NanahoTimer-macos-app`）。下載解壓後:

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
