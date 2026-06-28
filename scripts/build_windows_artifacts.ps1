$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot
$env:PYTHONPATH = "src"

# Build the WebView2 frontend first — NanahoTimer.spec bundles
# src\allb_timer\webui\dist, which `npm run build` (Vite) produces.
Push-Location (Join-Path $RepoRoot "ui")
try {
    if (-not (Test-Path "node_modules")) {
        & npm install
        if ($LASTEXITCODE -ne 0) { throw "npm install failed for the WebView2 UI." }
    }
    & npm run build
    if ($LASTEXITCODE -ne 0) { throw "Frontend build failed (ui/ npm run build)." }
} finally {
    Pop-Location
}

# GUI build uses the checked-in NanahoTimer.spec so the WebView2 frontend
# (webui\dist) and the bundled tzdata are included correctly. Driving
# PyInstaller from CLI args would regenerate the spec on every build and
# silently drop those inclusions, producing an EXE that crashes on a clean
# machine. Touch the spec only if the cross-platform timer contract changes.
# Only NanahoTimer.exe ships (the WebView2 app); there is no console
# companion build.
& pyinstaller --noconfirm --clean NanahoTimer.spec
if ($LASTEXITCODE -ne 0) {
    throw "PyInstaller build failed for NanahoTimer."
}
