# Apple Source

This folder contains the SwiftUI source for **both** Apple apps, sharing one
source tree and one `project.yml`:

| Target | Platform | Deployment target | Bundle id |
|---|---|---|---|
| `NanahoTimer` | iOS / iPadOS | 16.0 | `com.nanahotimer.app` |
| `NanahoTimerMac` | macOS | 13.0 | `com.nanahotimer.mac` |

Current status:

- built with Xcode 26 or newer against the 26+ SDKs, so one binary per
  platform runs iOS 16+ and macOS 13+. OS 26+ gets real **Liquid Glass**
  (`.glassEffect`); older releases fall back to frosted
  `.ultraThinMaterial`. The `#available(iOS 26, macOS 26, *)`
  glass-vs-material branch lives only in `AdaptiveGlass.swift`.
- the live timer surface differs per platform: iOS floats the timer over the
  game with **Picture in Picture**, while macOS uses an always-on-top
  floating overlay panel (`macOS/MacOverlayController.swift`) with its own
  size slider.
- **Sync Region** override (`SyncRegion.swift`) for VPN / travel cases,
  mirroring Windows and Android
- local development requires a Mac with Xcode 26 or newer, XcodeGen and
  Rust (rustup) for the shared timer core
- a manual GitHub Actions workflow builds both apps on the `macos-26`
  runner, no Mac needed

If you want to work on the Apple app locally:

```bash
cd mobile/apple
# Inter-Bold.ttf and the AppIcon set ship pre-baked in AllBTimer/Fonts
# and AllBTimer/Assets.xcassets, so no fetch step is required here.
../../core/scripts/build_xcframework.sh   # Rust core -> core/out/apple
xcodegen generate
open NanahoTimer.xcodeproj
```

Without a Mac, run the **Build iOS & macOS** workflow
([`.github/workflows/apple-build.yml`](../../.github/workflows/apple-build.yml))
in your fork and download either artifact:

- `NanahoTimer-ios-sideload-ipa` - unsigned sideloadable `.ipa` for AltStore
  or Sideloadly
- `NanahoTimer-macos-app` - zipped ad-hoc signed `.app`

Related docs:

- [apple-build.md](../../docs/apple-build.md) - full build + PiP/glass internals
- [sync-architecture.md](../../docs/sync-architecture.md) - NTP + disciplined clock
