# Apple Source

This folder contains the current SwiftUI iOS / iPadOS app source for Nanaho
Timer.

Current status:

- the app is aligned with the current simplified product direction
- built against the **iOS 26 SDK** with a **16.0 deployment target** —
  one binary runs iOS 16→26. iOS 26 devices get real **Liquid Glass**
  (`.glassEffect`); iOS 16–25 fall back to frosted `.ultraThinMaterial`.
  `AdaptiveGlass.swift` is the single home of the `#available(iOS 26, *)`
  glass-vs-material branch.
- local development still requires a Mac with Xcode 26
- GitHub Actions builds the Apple app on the `macos-26` runner
- GitHub Actions can package a standard sideloadable `.ipa` artifact for
  AltStore or Sideloadly
- **Sync Region** override (`SyncRegion.swift`) for VPN / travel cases,
  mirroring Windows and Android

If you want to work on the Apple app locally:

```bash
cd mobile/apple
# Inter-Bold.ttf and the AppIcon set ship pre-baked in AllBTimer/Fonts
# and AllBTimer/Assets.xcassets, so no fetch step is required here.
xcodegen generate
open NanahoTimer.xcodeproj
```

If you want a CI-built device package from Windows, use the `iOS Build`
workflow and download the `NanahoTimer-ios-sideload-ipa` artifact.

Related docs:

- [apple-build.md](../../docs/apple-build.md) — full build + PiP/glass internals
- [sync-architecture.md](../../docs/sync-architecture.md) — NTP + disciplined clock
