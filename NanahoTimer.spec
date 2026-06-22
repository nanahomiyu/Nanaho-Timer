# -*- mode: python ; coding: utf-8 -*-
from PyInstaller.utils.hooks import collect_data_files, collect_submodules

# tzdata ships the IANA timezone database. Windows has no system
# tzdata, so without this bundle ``zoneinfo.ZoneInfo("America/Los_Angeles")``
# raises ``ZoneInfoNotFoundError`` in the packaged EXE and DST-aware
# timer math silently degrades to the frozen-offset fallback.
# ``zoneinfo._common.load_tz_data`` resolves zones via
# ``importlib.resources.files("tzdata.zoneinfo.America")`` etc., so the
# 16 geographic subpackages must also be importable in the frozen EXE
# — the data files alone are not enough.
tzdata_datas = collect_data_files('tzdata')
tzdata_submodules = collect_submodules('tzdata')

a = Analysis(
    ['src\\allb_timer\\gui.py'],
    pathex=['src'],
    binaries=[],
    datas=[
        ('src\\allb_timer\\assets\\fonts', 'allb_timer\\assets\\fonts'),
        ('src\\allb_timer\\assets\\icons', 'allb_timer\\assets\\icons'),
        # Legion Match order tracker — 93 paid icons + orders.json catalogue.
        ('src\\allb_timer\\assets\\orders', 'allb_timer\\assets\\orders'),
        # WebView2 UI — the built Vite frontend (run `npm run build` in
        # ui/ before packaging; scripts/build_windows_artifacts.ps1 does).
        ('src\\allb_timer\\webui\\dist', 'allb_timer\\webui\\dist'),
    ] + tzdata_datas,
    hiddenimports=[
        # pywebview + its WebView2 (pythonnet/clr) backend. The bundled
        # pyinstaller-hooks-contrib hooks collect webview's js assets and
        # Python.Runtime.dll; the explicit names here make the intent
        # durable against hook auto-detection misses.
        'webview', 'webview.platforms.edgechromium', 'webview.platforms.winforms',
        'clr_loader', 'pythonnet', 'bottle',
    ] + tzdata_submodules,
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    # pywebview's hook collects every GUI backend it can import. On an
    # Anaconda build machine that drags in PyQt5 + Qt5WebEngine (~100 MB)
    # for the Qt fallback we never use (the app pins gui='edgechromium').
    # numpy/openblas ride in via Anaconda PIL's optional numpy hooks.
    excludes=[
        'PyQt5', 'PyQt6', 'PySide2', 'PySide6', 'qtpy',
        'webview.platforms.qt', 'webview.platforms.gtk',
        'webview.platforms.cef', 'webview.platforms.android',
        'numpy', 'scipy', 'pandas', 'matplotlib', 'cryptography',
        'IPython', 'jupyter',
    ],
    noarchive=False,
    optimize=0,
)
pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    a.binaries,
    a.datas,
    [],
    name='NanahoTimer',
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=True,
    upx_exclude=[],
    runtime_tmpdir=None,
    console=False,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
    icon=['src\\allb_timer\\assets\\icons\\nanaho_timer.ico'],
)
