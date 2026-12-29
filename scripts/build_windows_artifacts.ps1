# Build dist\NanahoTimer.exe: the portable x64 desktop app (Tauri v2, WebView2).
#
# Needs Visual Studio Build Tools (MSVC x64), Node 24, rustup with the
# wasm32-unknown-unknown target, and wasm-bindgen-cli 0.2.130.
# desktop\src-tauri\rust-toolchain.toml pins the Rust version.
#
# -SkipFrontend reuses node_modules and ui\dist\desktop as they are. Only for a
# frontend already built from this checkout with NANAHO_VOICE=aac.
param([switch]$SkipFrontend)

$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

# npm.cmd, not npm: PowerShell resolves npm to npm.ps1, where the `--` that
# separates script arguments does not arrive reliably.

# Always a clean `npm ci` from the root lockfile: a reused node_modules may
# hold another OS's native bindings (Rolldown / lightningcss / Tailwind oxide)
# or drift from package-lock.json, and `npm install` can rewrite the lock.
# Her voice ships as AAC only: WebView2 decodes it, and the Ogg Opus twins
# are for the browser and Linux.
$env:NANAHO_VOICE = "aac"
if (-not $SkipFrontend) {
    & npm.cmd ci
    if ($LASTEXITCODE -ne 0) { throw "npm ci failed." }
    & npm.cmd run build:desktop
    if ($LASTEXITCODE -ne 0) { throw "Frontend build failed (npm run build:desktop)." }
}
$Frontend = Join-Path $RepoRoot "ui\dist\desktop"
foreach ($page in "setup.html", "overlay.html", "orders.html", "practice.html") {
    if (-not (Test-Path -LiteralPath (Join-Path $Frontend $page) -PathType Leaf)) {
        throw "ui\dist\desktop\$page is missing: the desktop frontend was not built."
    }
}
# The EXE carries the frontend, and with it the licences of all it contains.
$Notices = "THIRD_PARTY_NOTICES.txt"
$Embedded = Join-Path $Frontend $Notices
if (-not (Test-Path -LiteralPath $Embedded -PathType Leaf)) { throw "ui\dist\desktop\$Notices is missing: build the frontend again." }
if ((Get-FileHash -LiteralPath $Embedded -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath (Join-Path $RepoRoot $Notices) -Algorithm SHA256).Hash) {
    throw "ui\dist\desktop\$Notices is not this version's file: build the frontend again."
}
$ogg = Get-ChildItem -Path (Join-Path $Frontend "mascot") -Filter *.ogg -Recurse -ErrorAction SilentlyContinue
if ($ogg) { throw "ui\dist\desktop\mascot holds Ogg voice files: the build ignored NANAHO_VOICE=aac." }

# Throws unless $Path is a GUI x64 PE image that runs on a clean Windows with
# the WebView2 runtime: no console, and no DLL that would have to ship beside it.
function Assert-PortableExe([string]$Path) {
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 1MB) { throw "$Path is only $($bytes.Length) bytes" }
    if ($bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { throw "$Path has no MZ header" }
    $pe = [BitConverter]::ToInt32($bytes, 0x3C)
    if ($pe -lt 0 -or ($pe + 264) -gt $bytes.Length) { throw "$Path has a bad PE header offset" }
    if ([Text.Encoding]::ASCII.GetString($bytes, $pe, 4) -ne "PE`0`0") { throw "$Path has no PE signature" }
    $machine = [BitConverter]::ToUInt16($bytes, $pe + 4)
    if ($machine -ne 0x8664) { throw ("$Path machine is 0x{0:X4}, expected 0x8664 (x64)" -f $machine) }
    $optional = $pe + 24
    $magic = [BitConverter]::ToUInt16($bytes, $optional)
    if ($magic -ne 0x20B) { throw ("$Path optional header is 0x{0:X4}, expected 0x020B (PE32+)" -f $magic) }
    $subsystem = [BitConverter]::ToUInt16($bytes, $optional + 68)
    if ($subsystem -ne 2) { throw "$Path subsystem is $subsystem, expected 2 (GUI, no console)" }

    # The import table: 20-byte descriptors, the DLL name's RVA at +12.
    $sectionCount = [BitConverter]::ToUInt16($bytes, $pe + 6)
    $sectionTable = $optional + [BitConverter]::ToUInt16($bytes, $pe + 20)
    $toOffset = {
        param([long]$Rva)
        for ($i = 0; $i -lt $sectionCount; $i++) {
            $section = $sectionTable + 40 * $i
            $start = [long][BitConverter]::ToUInt32($bytes, $section + 12)
            $size = [long][BitConverter]::ToUInt32($bytes, $section + 16)
            if ($Rva -ge $start -and $Rva -lt ($start + $size)) {
                return $Rva - $start + [BitConverter]::ToUInt32($bytes, $section + 20)
            }
        }
        throw "$Path has an import address outside its sections"
    }
    $entry = & $toOffset ([BitConverter]::ToUInt32($bytes, $optional + 120))
    $imports = @()
    while (($nameRva = [BitConverter]::ToUInt32($bytes, $entry + 12)) -ne 0) {
        $name = & $toOffset $nameRva
        $end = [Array]::IndexOf($bytes, [byte]0, [int]$name)
        $imports += [Text.Encoding]::ASCII.GetString($bytes, $name, $end - $name)
        $entry += 20
    }
    if (-not $imports) { throw "$Path imports nothing" }
    Write-Host "Imports: $($imports -join ', ')"
    $foreign = $imports -match '^(python|webview2loader|vcruntime|msvcp)'
    if ($foreign) { throw "$Path needs DLLs that do not ship with it: $($foreign -join ', ')" }
}

# The portable EXE only; no installer. A fixed target folder, so an inherited
# CARGO_TARGET_DIR cannot leave an older EXE to be picked up below.
$env:CARGO_TARGET_DIR = Join-Path $RepoRoot "desktop\src-tauri\target"
$Built = Join-Path $env:CARGO_TARGET_DIR "release\NanahoTimer.exe"
if (Test-Path -LiteralPath $Built) { Remove-Item -Force -LiteralPath $Built }
& npm.cmd run tauri -- build --ci --no-bundle -- --locked
if ($LASTEXITCODE -ne 0) { throw "Tauri build failed for NanahoTimer." }
if (-not (Test-Path -LiteralPath $Built -PathType Leaf)) { throw "$Built was not produced" }
Assert-PortableExe $Built

$Dist = Join-Path $RepoRoot "dist"
New-Item -ItemType Directory -Force -Path $Dist | Out-Null
$Exe = Join-Path $Dist "NanahoTimer.exe"
Copy-Item -Force -LiteralPath $Built -Destination $Exe
$hash = (Get-FileHash -LiteralPath $Exe -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Output "NanahoTimer.exe: $((Get-Item -LiteralPath $Exe).Length) bytes, sha256 $hash"
