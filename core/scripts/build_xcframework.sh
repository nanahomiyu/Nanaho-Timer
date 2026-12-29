#!/usr/bin/env bash
# Builds core/out/apple/NanahoCore.xcframework (static, iOS 16 device + sim,
# macOS 13 universal) from core/bindings/c: the no_std C ABI static library,
# its header and the module map of module `NanahoCoreC` (imported by
# mobile/apple/AllBTimer/NanahoCore.swift). Run this script before
# `xcodegen generate` in mobile/apple because the output is gitignored.
# Usage: core/scripts/build_xcframework.sh
set -euo pipefail

CORE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$CORE/out/apple"
# shellcheck source=/dev/null
[[ -f "$HOME/.cargo/env" ]] && source "$HOME/.cargo/env"
command -v cargo >/dev/null || { echo "build_xcframework: cargo not found (install rustup)" >&2; exit 1; }

TARGETS=(aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios aarch64-apple-darwin x86_64-apple-darwin)
cd "$CORE"
rustup target add "${TARGETS[@]}" >/dev/null

# The library paths below assume core/target; pin it over any CARGO_TARGET_DIR.
export CARGO_TARGET_DIR="$CORE/target"
export IPHONEOS_DEPLOYMENT_TARGET=16.0
export MACOSX_DEPLOYMENT_TARGET=13.0
for t in "${TARGETS[@]}"; do
  cargo build --release --locked -p nanaho_c --target "$t"
done

lib() { printf '%s/target/%s/release/libnanaho_c.a' "$CORE" "$1"; }
rm -rf "$OUT"
mkdir -p "$OUT/ios-sim" "$OUT/macos" "$OUT/headers"
lipo -create "$(lib aarch64-apple-ios-sim)" "$(lib x86_64-apple-ios)" -output "$OUT/ios-sim/libnanaho_c.a"
lipo -create "$(lib aarch64-apple-darwin)" "$(lib x86_64-apple-darwin)" -output "$OUT/macos/libnanaho_c.a"
cp bindings/c/include/nanaho_core.h bindings/c/include/module.modulemap "$OUT/headers/"

# Link gate: every slice must link with every archive member loaded (what
# -ObjC or -all_load in an app does); a no_std static library can otherwise
# carry a dangling symbol that only one link configuration trips over.
probe="$OUT/probe"
mkdir -p "$probe"
printf '#include "nanaho_core.h"\nint main(void){NanahoFrame f;nanaho_render_frame(0,0,1,0,0,&f);return f.phase;}\n' >"$probe/main.c"
link_check() { # sdk arch target-triple library
  xcrun -sdk "$1" clang -arch "$2" -target "$3" -Wl,-all_load -I"$OUT/headers" \
    "$probe/main.c" "$4" -o "$probe/a.out" \
    || { echo "build_xcframework: $3 slice does not link with -all_load" >&2; exit 1; }
}
link_check iphoneos arm64 arm64-apple-ios16.0 "$(lib aarch64-apple-ios)"
link_check iphonesimulator arm64 arm64-apple-ios16.0-simulator "$(lib aarch64-apple-ios-sim)"
link_check iphonesimulator x86_64 x86_64-apple-ios16.0-simulator "$(lib x86_64-apple-ios)"
link_check macosx arm64 arm64-apple-macos13.0 "$(lib aarch64-apple-darwin)"
link_check macosx x86_64 x86_64-apple-macos13.0 "$(lib x86_64-apple-darwin)"
rm -rf "$probe"

xcodebuild -create-xcframework \
  -library "$(lib aarch64-apple-ios)" -headers "$OUT/headers" \
  -library "$OUT/ios-sim/libnanaho_c.a" -headers "$OUT/headers" \
  -library "$OUT/macos/libnanaho_c.a" -headers "$OUT/headers" \
  -output "$OUT/NanahoCore.xcframework" >/dev/null
rm -rf "$OUT/ios-sim" "$OUT/macos" "$OUT/headers"
echo "build_xcframework: $OUT/NanahoCore.xcframework (module NanahoCoreC, 5 slices link-checked)"
