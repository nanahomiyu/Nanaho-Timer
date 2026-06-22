$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot
$env:PYTHONPATH = "src"

function Get-PythonPrefix {
    $prefix = python -c "import sys; print(sys.base_prefix)"
    if ($LASTEXITCODE -ne 0) {
        throw "Unable to determine the active Python base prefix."
    }
    return $prefix.Trim()
}

function Test-TkBootstrap {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TclLibrary,
        [Parameter(Mandatory = $true)]
        [string]$TkLibrary,
        [string]$BinDir
    )

    if (-not (Test-Path $TclLibrary) -or -not (Test-Path $TkLibrary)) {
        return $false
    }

    $oldTcl = $env:TCL_LIBRARY
    $oldTk = $env:TK_LIBRARY
    $oldPath = $env:Path

    try {
        $env:TCL_LIBRARY = $TclLibrary
        $env:TK_LIBRARY = $TkLibrary
        if ($BinDir -and (Test-Path $BinDir)) {
            $env:Path = "$BinDir;$oldPath"
        }

        python -c "import tkinter as tk; root = tk.Tk(); root.destroy(); print('tk-ok')"
        return $LASTEXITCODE -eq 0
    } catch {
        return $false
    } finally {
        $env:TCL_LIBRARY = $oldTcl
        $env:TK_LIBRARY = $oldTk
        $env:Path = $oldPath
    }
}

function Set-WorkingTkEnvironment {
    $pythonPrefix = Get-PythonPrefix
    $candidateRoots = @(
        @{
            Tcl = Join-Path $pythonPrefix "Library\lib\tcl8.6"
            Tk = Join-Path $pythonPrefix "Library\lib\tk8.6"
            Bin = Join-Path $pythonPrefix "Library\bin"
        }
        @{
            Tcl = Join-Path $pythonPrefix "tcl\tcl8.6"
            Tk = Join-Path $pythonPrefix "tcl\tk8.6"
            Bin = Join-Path $pythonPrefix "DLLs"
        }
        @{
            Tcl = "C:\msys64\ucrt64\lib\tcl8.6"
            Tk = "C:\msys64\ucrt64\lib\tk8.6"
            Bin = "C:\msys64\ucrt64\bin"
        }
    )

    foreach ($candidate in $candidateRoots) {
        if (Test-TkBootstrap -TclLibrary $candidate.Tcl -TkLibrary $candidate.Tk -BinDir $candidate.Bin) {
            $env:TCL_LIBRARY = $candidate.Tcl
            $env:TK_LIBRARY = $candidate.Tk
            if ($candidate.Bin -and (Test-Path $candidate.Bin)) {
                $env:Path = "$($candidate.Bin);$($env:Path)"
            }
            Write-Host "Using Tcl/Tk runtime from $($candidate.Tcl)"
            return
        }
    }

    throw "Could not find a working Tcl/Tk runtime for the Windows GUI build."
}

function Invoke-PyInstallerBuild {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,
        [Parameter(Mandatory = $true)]
        [string]$EntryPoint,
        [switch]$Windowed,
        [string[]]$ExtraArgs = @()
    )

    $arguments = @(
        "--noconfirm",
        "--clean",
        "--onefile",
        "--name", $Name,
        "--paths", "src",
        "--add-data", "src\allb_timer\assets\fonts;allb_timer\assets\fonts",
        "--add-data", "src\allb_timer\assets\icons;allb_timer\assets\icons",
        "--icon", "src\allb_timer\assets\icons\nanaho_timer.ico"
    )

    if ($Windowed) {
        $arguments += "--windowed"
    }

    $arguments += $ExtraArgs
    $arguments += $EntryPoint

    & pyinstaller @arguments
    if ($LASTEXITCODE -ne 0) {
        throw "PyInstaller build failed for $Name."
    }
}

Set-WorkingTkEnvironment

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

# GUI build uses the checked-in NanahoTimer.spec so the bundled assets
# (fonts / icons / order catalogue), the built WebView2 frontend
# (webui/dist), and tzdata data files / submodules are collected
# correctly. Driving PyInstaller from CLI args would regenerate the
# spec on every build and silently drop those inclusions, producing an
# EXE that crashes on a clean machine. Touch the spec only if the
# cross-platform timer contract changes.
& pyinstaller --noconfirm --clean NanahoTimer.spec
if ($LASTEXITCODE -ne 0) {
    throw "PyInstaller build failed for NanahoTimer."
}
