#!/usr/bin/env python3
"""
Selectively fetches our 18 arm64 tvOS libretro `.framework` bundles from official
RetroArchTV.ipa using HTTP Range requests (downloads ~35 MB instead of 642 MB),
strips old signatures so atvloadly cleanly re-signs them, and fetches PPSSPP.zip assets.
"""
import argparse
import os
import plistlib
import shutil
import struct
import subprocess
import sys
import urllib.request
import zlib
from pathlib import Path

RETROARCH_TV_IPA_URL = "https://buildbot.libretro.com/nightly/apple/tvos-arm64/RetroArchTV.ipa"
PPSSPP_ASSETS_URL = "https://buildbot.libretro.com/assets/system/PPSSPP.zip"

# Exact framework folder names (without .framework) required by CoreCatalog.swift
REQUIRED_CORES = [
    "fceumm.libretro",
    "snes9x.libretro",
    "gambatte.libretro",
    "mgba.libretro",
    "genesis.plus.gx.libretro",
    "mednafen.pce.libretro",
    "stella2014.libretro",
    "a5200.libretro",
    "prosystem.libretro",
    "virtualjaguar.libretro",
    "pcsx.rearmed.libretro",
    "mupen64plus.next.libretro",
    "ppsspp.libretro",
    "melonds.libretro",
    "fbneo.libretro",
    "mame2003.plus.libretro",
    "fbalpha2012.cps1.libretro",
    "fbalpha2012.cps2.libretro",
]


def http_range(url: str, start: int, end: int, retries: int = 3) -> bytes:
    last_err = None
    for attempt in range(retries):
        try:
            req = urllib.request.Request(
                url,
                headers={
                    "Range": f"bytes={start}-{end}",
                    "User-Agent": "FunkyRetroTV-Builder/1.0",
                },
            )
            with urllib.request.urlopen(req, timeout=60) as r:
                data = r.read()
                if r.status not in (200, 206) or not data:
                    raise RuntimeError(f"Unexpected HTTP {r.status} len={len(data)}")
                return data
        except Exception as e:
            last_err = e
    raise RuntimeError(f"Range fetch failed after {retries} attempts: {last_err}")


def read_remote_zip_directory(url: str) -> list[dict]:
    req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "FunkyRetroTV-Builder/1.0"})
    with urllib.request.urlopen(req, timeout=30) as r:
        total_size = int(r.headers["Content-Length"])
    print(f"Remote RetroArchTV.ipa size: {total_size / (1024*1024):.1f} MB")

    tail_len = min(total_size, 1024 * 1024)
    tail = http_range(url, total_size - tail_len, total_size - 1)
    eocd = tail.rfind(b"PK\x05\x06")
    if eocd < 0:
        raise RuntimeError("Could not find ZIP EOCD in RetroArchTV.ipa")
    cd_size, cd_offset = struct.unpack_from("<II", tail, eocd + 12)

    if cd_offset >= total_size - tail_len:
        rel = cd_offset - (total_size - tail_len)
        cd = tail[rel : rel + cd_size]
    else:
        cd = http_range(url, cd_offset, cd_offset + cd_size - 1)

    entries = []
    pos = 0
    while pos + 46 <= len(cd):
        if cd[pos : pos + 4] != b"PK\x01\x02":
            break
        method = struct.unpack_from("<H", cd, pos + 10)[0]
        csize, usize = struct.unpack_from("<II", cd, pos + 20)
        nlen, elen, clen = struct.unpack_from("<HHH", cd, pos + 28)
        lhoff = struct.unpack_from("<I", cd, pos + 42)[0]
        name = cd[pos + 46 : pos + 46 + nlen].decode("utf-8", "replace")
        entries.append(
            {
                "name": name,
                "method": method,
                "csize": csize,
                "usize": usize,
                "lhoff": lhoff,
            }
        )
        pos += 46 + nlen + elen + clen
    return entries


def extract_remote_entry(url: str, entry: dict) -> bytes:
    lhoff = entry["lhoff"]
    csize = entry["csize"]
    nlen = len(entry["name"].encode("utf-8"))
    # Read local header + slack for extra field + compressed payload in one Range request
    chunk = http_range(url, lhoff, lhoff + 30 + nlen + 512 + csize)
    if chunk[:4] != b"PK\x03\x04":
        raise RuntimeError(f"Bad local header for {entry['name']}")
    ln, le = struct.unpack_from("<HH", chunk, 26)
    raw = chunk[30 + ln + le : 30 + ln + le + csize]
    if entry["method"] == 0:
        return raw
    if entry["method"] == 8:
        return zlib.decompress(raw, -15)
    raise RuntimeError(f"Unsupported ZIP method {entry['method']} for {entry['name']}")


def sanitize_framework(fw_dir: Path, core_base: str):
    # Remove any pre-existing code signature so atvloadly / PlumeImpactor signs cleanly
    sig_dir = fw_dir / "_CodeSignature"
    if sig_dir.exists():
        shutil.rmtree(sig_dir)

    # Normalize Info.plist
    plist_path = fw_dir / "Info.plist"
    if plist_path.exists():
        data = plistlib.loads(plist_path.read_bytes())
    else:
        data = {}
    safe_bundle_id = "com.funkyretro.core." + core_base.replace("_", "-").replace(" ", "-")
    data["CFBundleExecutable"] = core_base
    data["CFBundleName"] = core_base
    data["CFBundleIdentifier"] = safe_bundle_id
    data["CFBundlePackageType"] = "FMWK"
    data["CFBundleInfoDictionaryVersion"] = "6.0"
    data.setdefault("CFBundleShortVersionString", "1.0.0")
    data.setdefault("CFBundleVersion", "1")
    data["MinimumOSVersion"] = "17.0"
    data["CFBundleSupportedPlatforms"] = ["AppleTVOS"]
    plist_path.write_bytes(plistlib.dumps(data, fmt=plistlib.FMT_XML))

    bin_path = fw_dir / core_base
    if not bin_path.exists():
        raise RuntimeError(f"Missing binary {bin_path}")
    bin_path.chmod(0o755)

    # Strip any embedded Mach-O LC_CODE_SIGNATURE before install_name_tool so atvloadly signs a pristine binary
    if shutil.which("codesign"):
        subprocess.run(["codesign", "--remove-signature", str(bin_path)], check=False)

    # Fix install_name on macOS if install_name_tool is available
    if shutil.which("install_name_tool"):
        new_id = f"@rpath/{core_base}.framework/{core_base}"
        subprocess.run(["install_name_tool", "-id", new_id, str(bin_path)], check=False)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out-frameworks", required=True, help="Output directory for .framework bundles")
    ap.add_argument("--out-ppsspp-zip", default="", help="Optional output path for ppsspp-assets.zip")
    args = ap.parse_args()

    out_fw = Path(args.out_frameworks)
    out_fw.mkdir(parents=True, exist_ok=True)

    entries = read_remote_zip_directory(RETROARCH_TV_IPA_URL)
    by_name = {e["name"]: e for e in entries}

    # Verify all cores exist in remote directory; if range reading hit a CDN race,
    # fall back to downloading RetroArchTV.ipa locally and extracting via zipfile.
    missing = [
        c for c in REQUIRED_CORES
        if f"Payload/RetroArchTV.app/Frameworks/{c}.framework/{c}" not in by_name
    ]

    if missing:
        print(f"Range listing missed {len(missing)} cores (likely CDN rolling update); falling back to full IPA download...")
        import zipfile, tempfile
        with tempfile.NamedTemporaryFile(suffix=".ipa", delete=False) as tf:
            ipa_tmp = Path(tf.name)
        try:
            subprocess.run(["curl", "-fsSL", RETROARCH_TV_IPA_URL, "-o", str(ipa_tmp)], check=True)
            with zipfile.ZipFile(ipa_tmp, "r") as zf:
                znames = set(zf.namelist())
                still_missing = []
                for core_base in REQUIRED_CORES:
                    prefix = f"Payload/RetroArchTV.app/Frameworks/{core_base}.framework/"
                    bin_name = prefix + core_base
                    plist_name = prefix + "Info.plist"
                    if bin_name not in znames:
                        still_missing.append(core_base)
                        continue
                    fw_dir = out_fw / f"{core_base}.framework"
                    if fw_dir.exists():
                        shutil.rmtree(fw_dir)
                    fw_dir.mkdir(parents=True, exist_ok=True)
                    (fw_dir / core_base).write_bytes(zf.read(bin_name))
                    if plist_name in znames:
                        (fw_dir / "Info.plist").write_bytes(zf.read(plist_name))
                    sanitize_framework(fw_dir, core_base)
                if still_missing:
                    print(f"ERROR: Missing required cores even in full RetroArchTV.ipa: {still_missing}", file=sys.stderr)
                    sys.exit(1)
        finally:
            ipa_tmp.unlink(missing_ok=True)
    else:
        for core_base in REQUIRED_CORES:
            prefix = f"Payload/RetroArchTV.app/Frameworks/{core_base}.framework/"
            bin_entry_name = prefix + core_base
            plist_entry_name = prefix + "Info.plist"
            fw_dir = out_fw / f"{core_base}.framework"
            if fw_dir.exists():
                shutil.rmtree(fw_dir)
            fw_dir.mkdir(parents=True, exist_ok=True)

            e_bin = by_name[bin_entry_name]
            print(f"  Fetching {core_base}.framework ({e_bin['csize']//1024} KB zip -> {e_bin['usize']//1024} KB)...")
            bin_bytes = extract_remote_entry(RETROARCH_TV_IPA_URL, e_bin)
            (fw_dir / core_base).write_bytes(bin_bytes)

            if plist_entry_name in by_name:
                plist_bytes = extract_remote_entry(RETROARCH_TV_IPA_URL, by_name[plist_entry_name])
                (fw_dir / "Info.plist").write_bytes(plist_bytes)

            sanitize_framework(fw_dir, core_base)

    print(f"Successfully fetched & prepared {len(REQUIRED_CORES)} tvOS arm64 libretro frameworks.")

    if args.out_ppsspp_zip:
        dest = Path(args.out_ppsspp_zip)
        dest.parent.mkdir(parents=True, exist_ok=True)
        print(f"Fetching PPSSPP system assets -> {dest} ...")
        req = urllib.request.Request(PPSSPP_ASSETS_URL, headers={"User-Agent": "FunkyRetroTV-Builder/1.0"})
        with urllib.request.urlopen(req, timeout=120) as r:
            dest.write_bytes(r.read())
        print(f"PPSSPP assets downloaded: {dest.stat().st_size / (1024*1024):.1f} MB")


if __name__ == "__main__":
    main()
