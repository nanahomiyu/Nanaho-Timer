# 七保計時器 安裝指南

七保計時器是為《突擊莉莉 Last Bullet》軍團對戰（レギオンマッチ）設計的同步懸浮計時器。戰鬥時間只需設定一次，軍團裡的每一支手機、平板與電腦，都倒數到同一個百分之一秒。

安裝檔請至 **[GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases)** 下載，每一版都附更新日誌。

## 主要功能

- **跨平台同步倒數計時器**：支援 Windows / Linux / Android / iOS / macOS，另有免安裝的網頁版
- **精準 NTP 對時**：鎖定後跨裝置誤差維持在約 ±10 毫秒；斷網時以暫存模式平順續走，並支援手動選擇同步區域
- **外觀自訂與 8 款計時器字體**：MM:SS:CC 精準對齊 10 毫秒邊界，內建 Inter Bold 等 8 款等寬數字字體，可自訂數字與背景顏色、不透明度（低於 45% 自動加細邊框）
- **進階偏移讀數（最多六組）**：在計時器下方或兩側顯示最多六組預先偏移的秒數，並可加上 `+5s` 等標籤，方便指揮報秒、全員合刀
- **節奏輔助**：五種可自由搭配的視覺提示（預設開啟時間窗強調，另有音符軌道、收合括號、彈跳點、節拍脈衝），對準團隊自訂的目標時間窗
- **戰鬥練習**：套用你自己的計時器外觀、尺寸、偏移與節奏設定，在模擬戰鬥畫面中練習在指定秒出刀，提供分數、點擊分布、個人最佳紀錄與一鍵調整建議（校準建議附變更前後對照與復原按鈕）
- **軍團對戰指令追蹤器（Windows、Linux、macOS 官方發行版與網頁版）**：即時追蹤雙方指令與時間軸，與懸浮計時器共用同一個戰鬥時鐘
- **畫面更新率控制與顯示毫秒開關**：可選 10 / 15 / 30 / 60 / 120 fps（所有平台預設 10 fps 省電流暢）；顯示毫秒開關預設開啟，關閉後顯示精簡的 MM:SS
- **手動校準**：若體感比隊友快或慢，可以 5 毫秒為單位微調最多 ±1 秒（預設 0，階段邊界永遠不變）
- **四語介面、主題與七保陪伴**：支援 English / 繁體中文 / 简体中文 / 日本語，亮色 / 深色 / 跟隨系統主題，附首次啟動設定導覽與可隨時開關的七保角色
- **隱私設計**：不需帳號、不讀取畫面、不注入操作；原生 App 僅透過 UDP 連線 NTP 時間伺服器，網頁版因瀏覽器限制改以 HTTPS 向 `/api/time`（Vercel）與 Cloudflare 查詢時間

## 網頁版（免安裝）

直接以瀏覽器開啟 <https://nanaho-timer.arisu.tw/app> 即可使用完整功能：同步時鐘、懸浮計時器（支援 Document PiP 彈出視窗）、節奏輔助、戰鬥練習與軍團對戰指令追蹤器，無需安裝。

## Windows

從 [GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases) 下載可攜式 `NanahoTimer-<版本>.exe`（原生 Tauri v2 + WebView2 應用，免安裝），雙擊執行即可。首次執行時若出現 SmartScreen 提示，選「更多資訊」→「仍要執行」。

執行後可點「啟動懸浮計時器」開啟永遠置頂且不搶焦點的計時器，拖曳後會依螢幕記住位置，亦支援鎖定點擊穿透；對懸浮計時器按右鍵或由系統匣選單可置頂、鎖定、調整尺寸、重設位置、開啟指令追蹤器或停止，也能直接在設定畫面開啟指令追蹤器與戰鬥練習。

## Linux

從 [GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases) 下載對應架構的 `NanahoTimer-<版本>-x86_64.AppImage`（或 ARM64 的 `-aarch64.AppImage`），賦予執行權限後即可啟動：

```bash
chmod +x NanahoTimer-*-x86_64.AppImage
./NanahoTimer-*-x86_64.AppImage
```

- 包含與 Windows 相同的完整功能（設定畫面、懸浮計時器、節奏輔助、戰鬥練習與軍團對戰指令追蹤器）
- 系統只需要 glibc 2.35 以上（Ubuntu 22.04 / Debian 12 / Fedora 36 以上）與 FUSE（`fuse3`，一般桌面系統都有；沒有時可加上 `--appimage-extract-and-run` 啟動），其他元件 AppImage 都已內建
- 支援 GNOME、KDE Plasma、Sway、Hyprland 等 wlroots 合成器與 X11 桌面，懸浮計時器可浮在全螢幕遊戲上層並記住位置

## Android

1. **設定** → **應用程式** → **特殊應用程式存取權** → **安裝未知應用程式** → 允許瀏覽器
2. 從 [GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases) 下載 APK 並安裝
3. 點擊「啟動懸浮計時器」時，授予「顯示在其他應用程式上層」權限
4. 可在設定畫面或通知列快捷操作中解鎖並拖曳位置（或以 1 像素微調面板精準定位），鎖定後點擊會直接穿透至遊戲；亦可切換橫向全螢幕模式（保持螢幕常亮）或進入戰鬥練習

## iOS / iPadOS（透過側載安裝）

iOS 版需要側載（App 不在 App Store 上），`.ipa` 檔可從 [GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases) 下載，或透過 GitHub Actions 的「Build iOS & macOS」工作流程自行建置（見 [`docs/apple-build.md`](docs/apple-build.md)）。安裝後點擊底部「啟動懸浮計時器」即可以系統的子母畫面（PiP）顯示（執行期間背景會持續維持 NTP 同步），也可開啟第二台裝置用的全螢幕模式（保持螢幕常亮）或進行戰鬥練習。

> **重要**：使用免費 Apple ID 時，簽章 **7 天後過期**（App 仍留在裝置上，但重簽前無法開啟），且最多同時側載 **3 個 App**。

以下兩種工具都能自動重簽，擇一使用即可。

### AltStore

在電腦上安裝 **AltServer**，iPhone / iPad 端裝 **AltStore**。只要電腦開著 AltServer、手機與它在同一 Wi-Fi，AltStore 就會在背景自動重簽。iOS 偶爾會跳過背景重簽，看到到期提醒時，開啟 AltStore 按一下 **Refresh All** 即可。

完整教學請參考官網：<https://altstore.io>

重點：
- 安裝 AltServer 到 PC / Mac
- 透過 AltServer 安裝 AltStore 到 iPhone / iPad
- 在 AltStore 中點 **My Apps** → **+** → 選擇 `.ipa`
- 維持 AltServer 執行 + 同一 Wi-Fi，就會自動重簽

### Sideloadly

桌面端工具，可用 USB 連接後拖曳 `.ipa` 安裝，也支援 Wi-Fi 側載。Sideloadly 同樣能自動重簽：讓它在電腦上保持執行，就會在到期前自動重簽。

完整教學請參考官網：<https://sideloadly.io>

重點：
- 安裝 Sideloadly 到 PC / Mac
- 首次以 USB 連接裝置並拖入 `.ipa` 安裝
- 之後保持 Sideloadly 在電腦上執行，即可自動重簽

### 簽名小提醒

| 簽名方式 | 有效期 | 需要 |
|---------|-------|------|
| 免費 Apple ID + AltStore | 7 天（自動重簽） | AltServer 執行中 + 同一 Wi-Fi |
| 免費 Apple ID + Sideloadly | 7 天（自動重簽） | Sideloadly 在電腦上保持執行 |

## macOS

macOS 原生版提供永遠置頂的懸浮計時器、戰鬥練習，以及軍團對戰指令追蹤器（包含於 GitHub Releases 官方發行版；從本原始碼自行建置的版本不含內嵌指令追蹤器，詳見 [`docs/apple-build.md`](docs/apple-build.md)）。

從 [GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases) 下載未經 Apple 公證的 `.app` 壓縮檔，或透過 GitHub Actions 的「Build iOS & macOS」工作流程自行建置（產物 `NanahoTimer-macos-app` 解壓後是 `NanahoTimer-macos.zip`，需再解壓一次才會得到 `NanahoTimer.app`）。解壓後：

1. 將 `NanahoTimer.app` 移到「應用程式」資料夾
2. 首次開啟時 Gatekeeper 會擋下未經 Apple 公證的 App：
   - macOS 13-14：在 Finder 中對 App 按右鍵 →「打開」→ 再次「打開」
   - macOS 15 以後（含 macOS 26）：先雙擊開啟一次讓系統擋下，再到「系統設定」→「隱私權與安全性」，在頁面下方按「強制打開」並輸入密碼
   - 若顯示「已損毀，無法打開」：在「終端機」執行 `xattr -dr com.apple.quarantine /Applications/NanahoTimer.app` 後再開啟
3. 點擊「啟動懸浮計時器」（或按 `Return`）即可顯示永遠置頂的懸浮計時器，可自由拖曳並依螢幕記住位置，按右鍵可開啟操作選單，會浮在全螢幕遊戲上層；關閉設定視窗時懸浮計時器會繼續執行，點擊 Dock 圖示或按 `Cmd+0` 可重新開啟設定視窗；按 `Esc` 或 `Cmd+.` 可停止
4. 在「懸浮計時器大小」面板可用滑桿於 50%～300% 之間即時縮放懸浮計時器，也可直接開啟「指令追蹤器」（官方發行版）與「戰鬥練習」視窗

## 同步狀態

設定畫面上方會顯示同步徽章：

| 標籤 | 含義 |
|------|------|
| `已鎖定 ±Nms` / `LOCKED ±Nms` | 已鎖定，精準度 ≤ 12 ms |
| `同步中 ±Nms` / `SYNCING ±Nms` | 同步中，精準度 ≤ 25 ms |
| `誤差大 ±Nms` / `DEGRADED ±Nms` | 精準度較差（> 25 ms） |
| `暫存` / `HOLDOVER` | 暫無新樣本，使用內建時鐘平滑續走 |
| `搜尋中` / `SEARCHING` | 尚未連到 NTP 伺服器 |

## 常見問題

- **iOS App 開啟即閃退 / 「未信任的開發者」** → 7 天簽名到期，需重新簽署
- **Android 看不到懸浮計時器** → 確認已授予「顯示在其他應用程式上層」權限
- **AltStore 沒能自動續簽** → 確認 AltServer 在執行、防火牆未阻擋、PC 與 iPhone 在同一 Wi-Fi
- **Linux 啟動 AppImage 顯示缺少 FUSE** → 安裝 `fuse3`，或加上 `--appimage-extract-and-run` 參數執行
