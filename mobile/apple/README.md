# Apple Source

This folder contains the SwiftUI source for **both** Apple apps, sharing one
source tree and one `project.yml`:

| Target | Platform | Deployment target | Bundle id |
|---|---|---|---|
| `NanahoTimer` | iOS / iPadOS | 16.0 | `com.nanahotimer.app` |
| `NanahoTimerMac` | macOS | 13.0 | `com.nanahotimer.mac` |

Current status:

- built against the **iOS 26 / macOS 26 SDKs**, so one binary per platform
  runs iOS 16 to 26 and macOS 13 to 26. OS 26 gets real **Liquid Glass**
  (`.glassEffect`); older releases fall back to frosted
  `.ultraThinMaterial`. `AdaptiveGlass.swift` is the single home of the
  `#available(iOS 26, *)` glass-vs-material branch.
- the live timer surface differs per platform: iOS floats the timer over the
  game with **Picture in Picture**, while macOS uses an always-on-top
  floating overlay panel (`macOS/MacOverlayController.swift`) with its own
  size slider.
- **Sync Region** override (`SyncRegion.swift`) for VPN / travel cases,
  mirroring Windows and Android
- local development requires a Mac with Xcode 26
- GitHub Actions builds both apps on the `macos-26` runner

If you want to work on the Apple app locally:

```bash
cd mobile/apple
# Inter-Bold.ttf and the AppIcon set ship pre-baked in AllBTimer/Fonts
# and AllBTimer/Assets.xcassets, so no fetch step is required here.
xcodegen generate
open NanahoTimer.xcodeproj
```

If you want CI-built packages from Windows, run the **Build iOS & macOS** workflow
([`.github/workflows/apple-build.yml`](../../.github/workflows/apple-build.yml))
and download either artifact:

- `NanahoTimer-ios-sideload-ipa` - unsigned sideloadable `.ipa` for AltStore
  or Sideloadly
- `NanahoTimer-macos-app` - zipped unsigned `.app`

Related docs:

- [apple-build.md](../../docs/apple-build.md) - full build + PiP/glass internals
- [sync-architecture.md](../../docs/sync-architecture.md) - NTP + disciplined clock
