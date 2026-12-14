#!/usr/bin/env python3
"""
Rigorous post-build QC gate for FunkyRetro-AppleTV.app before packaging & releasing the IPA.
Verifies app bundle integrity, compiled Metal shaders, Top Shelf extension, PPSSPP assets,
and EVERY ONE of the 18 embedded tvOS arm64 libretro frameworks (architecture, platform,
Mach-O dependencies, no stale signatures, and exported libretro C ABI symbols).
"""
import plistlib
import subprocess
import sys
from pathlib import Path

from fetch_tvos_cores import REQUIRED_CORES

REQUIRED_LIBRETRO_SYMBOLS = [
    "_retro_init",
    "_retro_deinit",
    "_retro_load_game",
    "_retro_unload_game",
    "_retro_run",
    "_retro_set_environment",
    "_retro_set_video_refresh",
    "_retro_set_audio_sample_batch",
    "_retro_set_input_poll",
    "_retro_set_input_state",
    "_retro_serialize",
    "_retro_unserialize",
]


def run(cmd: list[str]) -> str:
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"Command failed ({res.returncode}): {' '.join(cmd)}\n{res.stderr}")
    return res.stdout


def main():
    if len(sys.argv) < 2:
        print("Usage: qc_ipa.py <path/to/FunkyRetro.app>", file=sys.stderr)
        sys.exit(2)

    app_dir = Path(sys.argv[1])
    errors: list[str] = []

    print(f"=== Running Funky Retro Apple TV QC Gate on {app_dir} ===")

    # 1. Core app bundle checks
    main_bin = app_dir / "FunkyRetro"
    info_plist = app_dir / "Info.plist"
    metallib = app_dir / "default.metallib"
    assets_car = app_dir / "Assets.car"
    ppsspp_zip = app_dir / "ppsspp-assets.zip"
    topshelf = app_dir / "PlugIns" / "FunkyRetroTopShelf.appex"

    for label, path in [
        ("Main executable", main_bin),
        ("Main Info.plist", info_plist),
        ("Compiled Metal shader library (default.metallib)", metallib),
        ("Compiled asset catalog (Assets.car)", assets_car),
        ("PPSSPP system assets (ppsspp-assets.zip)", ppsspp_zip),
        ("Top Shelf extension (.appex)", topshelf),
    ]:
        if not path.exists():
            errors.append(f"MISSING {label}: {path}")
        else:
            print(f"  [OK] {label}")

    if info_plist.exists():
        p = plistlib.loads(info_plist.read_bytes())
        if p.get("CFBundleIdentifier") != "com.funkyretro.tvos":
            errors.append(f"Unexpected CFBundleIdentifier: {p.get('CFBundleIdentifier')}")
        schemes = [s for t in p.get("CFBundleURLTypes", []) for s in t.get("CFBundleURLSchemes", [])]
        if "funkyretro" not in schemes:
            errors.append("Missing URL scheme 'funkyretro' in Info.plist")
        print(f"  [OK] Info.plist servers: RetroDefaultServers={len(p.get('RetroDefaultServers', []))} PokemonDefaultServers={len(p.get('PokemonDefaultServers', []))}")

    if main_bin.exists():
        info_out = run(["file", str(main_bin)])
        if "arm64" not in info_out:
            errors.append(f"Main binary is not arm64: {info_out}")
        else:
            print(f"  [OK] Main binary arch: {info_out.strip()}")

    # 2. Top Shelf extension check
    ts_plist = topshelf / "Info.plist"
    if ts_plist.exists():
        tp = plistlib.loads(ts_plist.read_bytes())
        ext = tp.get("NSExtension", {})
        if ext.get("NSExtensionPointIdentifier") != "com.apple.tv-top-shelf":
            errors.append(f"Bad TopShelf extension point: {ext}")
        print(f"  [OK] TopShelf principal class: {ext.get('NSExtensionPrincipalClass')}")

    # 3. Verify EVERY embedded libretro framework
    fw_root = app_dir / "Frameworks"
    for core_base in REQUIRED_CORES:
        fw_dir = fw_root / f"{core_base}.framework"
        bin_path = fw_dir / core_base
        plist_path = fw_dir / "Info.plist"

        if not fw_dir.is_dir() or not bin_path.is_file() or not plist_path.is_file():
            errors.append(f"Core framework incomplete: {core_base}.framework")
            continue

        if (fw_dir / "_CodeSignature").exists():
            errors.append(f"Stale _CodeSignature inside {core_base}.framework (breaks atvloadly signing)")

        # Verify no stale embedded LC_CODE_SIGNATURE remains inside Mach-O binary
        sig_check = subprocess.run(["codesign", "-dv", str(bin_path)], capture_output=True, text=True)
        if sig_check.returncode == 0:
            errors.append(f"{core_base}: still carries an embedded code signature (must be stripped for atvloadly)")

        # Check arch & tvOS platform
        file_out = run(["file", str(bin_path)])
        if "arm64" not in file_out:
            errors.append(f"{core_base}: not arm64 ({file_out.strip()})")

        vtool_out = run(["vtool", "-show-build", str(bin_path)])
        if "TVOS" not in vtool_out.upper():
            errors.append(f"{core_base}: not built for TVOS platform:\n{vtool_out}")

        # Check Mach-O dynamic library dependencies (skip header & self LC_ID_DYLIB)
        otool_lines = [l.strip() for l in run(["otool", "-L", str(bin_path)]).splitlines()[2:] if l.strip()]
        bad_deps = []
        for line in otool_lines:
            dep = line.split(" ")[0]
            if not (dep.startswith("/System/Library/Frameworks/") or dep.startswith("/usr/lib/")):
                # Check if external @rpath framework exists inside app/Frameworks
                if dep.startswith("@rpath/"):
                    rel = dep[len("@rpath/"):]
                    if not (fw_root / rel).exists():
                        bad_deps.append(dep)
                else:
                    bad_deps.append(dep)
        if bad_deps:
            errors.append(f"{core_base}: unresolved dynamic library deps: {bad_deps}")

        # Check exported libretro C ABI symbols
        nm_out = set(l.split()[-1] for l in run(["nm", "-gU", str(bin_path)]).splitlines() if l.strip())
        missing_syms = [s for s in REQUIRED_LIBRETRO_SYMBOLS if s not in nm_out]
        if missing_syms:
            errors.append(f"{core_base}: missing exported libretro symbols: {missing_syms}")

        print(f"  [OK] {core_base}.framework ({bin_path.stat().st_size // 1024} KB, arm64 TVOS, {len(otool_lines)} sys deps, ABI verified)")

    if errors:
        print("\n!!! QC FAILED WITH ERRORS !!!", file=sys.stderr)
        for e in errors:
            print(f"  - {e}", file=sys.stderr)
        sys.exit(1)

    print(f"\n=== ALL QC CHECKS PASSED ({len(REQUIRED_CORES)} cores + Metal + TopShelf + PPSSPP verified) ===")


if __name__ == "__main__":
    main()
