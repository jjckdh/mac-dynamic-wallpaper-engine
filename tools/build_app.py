#!/usr/bin/env python3
"""Compile native Swift app bundle cleanly using only Apple system frameworks."""

import argparse
import math
import os
import platform
import re
import shutil
import struct
import subprocess
import tempfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC_DIR = ROOT / "Sources"
SAVER_SRC_DIR = ROOT / "ScreenSaverSources"
BUILD_DIR = ROOT / "build"
DIST_DIR = ROOT / "dist"
APP_NAME = "Mac动态壁纸引擎.app"
EXEC_NAME = "MacDynamicWallpaperEngine"
SAVER_NAME = "MacDynamicWallpaper.saver"
SAVER_EXEC = "MacDynamicWallpaperSaver"
BUNDLE_TITLE = "Mac动态壁纸引擎"
MIN_MACOS_VERSION = "12.0"
TARGET_TRIPLE = f"{platform.machine()}-apple-macos{MIN_MACOS_VERSION}"
DEFAULT_APP_VERSION = "3.0.2"


def verify_min_macos_version(binary_path: Path, expected: str = MIN_MACOS_VERSION) -> None:
    """Verify Mach-O LC_BUILD_VERSION minos matches expected deployment target."""
    out = subprocess.check_output(["otool", "-l", str(binary_path)], text=True)
    m = re.search(r"cmd\s+LC_BUILD_VERSION.*?minos\s+([0-9.]+)", out, flags=re.DOTALL)
    if not m:
        raise RuntimeError(f"未在 {binary_path} 中找到 LC_BUILD_VERSION minos 字段")
    actual = m.group(1)
    if actual != expected:
        raise RuntimeError(f"{binary_path} 的最低系统版本 minos={actual}，与预期 {expected} 不符")
    print(f"[校验通过] {binary_path.name} minos={actual} (target={TARGET_TRIPLE})")


def _png_chunk(tag: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(tag + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)


def generate_icon_png(out_path: Path, size: int = 1024) -> None:
    """Render a minimalist aurora/copper rounded square desktop wallpaper icon."""
    pad = size * 0.08
    corner_r = size * 0.21
    inner_half = size * 0.5 - pad
    cx = cy = size * 0.5

    rows = bytearray()
    for y in range(size):
        rows.append(0)
        dy_box = max(abs(y - cy) - (inner_half - corner_r), 0.0)
        ny = y / float(size)
        for x in range(size):
            dx_box = max(abs(x - cx) - (inner_half - corner_r), 0.0)
            dist_card = math.hypot(dx_box, dy_box) - corner_r
            if dist_card > 1.0:
                rows.extend((0, 0, 0, 0))
                continue

            alpha = 255 if dist_card < -1.0 else int(max(0.0, min(1.0, (1.0 - dist_card) * 0.5)) * 255)
            nx = x / float(size)

            # Deep obsidian backdrop + aurora teal wave + warm Rust copper glow
            r = 18.0 + 18.0 * (1.0 - ny)
            g = 24.0 + 30.0 * (1.0 - ny)
            b = 36.0 + 44.0 * (1.0 - ny)

            w1 = 0.52 + 0.11 * math.sin(nx * 5.8 + ny * 2.1)
            band1 = math.exp(-abs(ny - w1) * 9.5)
            w2 = 0.44 + 0.09 * math.cos(nx * 4.2 - 1.0)
            band2 = math.exp(-abs(ny - w2) * 11.0)

            r += 48.0 * band1 + 185.0 * band2
            g += 190.0 * band1 + 88.0 * band2
            b += 165.0 * band1 + 52.0 * band2

            # Subtle inner monitor frame border
            frame_dx = max(abs(x - cx) - size * 0.27, 0.0)
            frame_dy = max(abs(y - cy) - size * 0.20, 0.0)
            frame_d = abs(math.hypot(frame_dx, frame_dy) - size * 0.03)
            if frame_d < size * 0.011:
                mix = max(0.0, 1.0 - frame_d / (size * 0.011)) * 0.72
                r = r * (1.0 - mix) + 245.0 * mix
                g = g * (1.0 - mix) + 242.0 * mix
                b = b * (1.0 - mix) + 236.0 * mix

            rows.extend((int(min(255, r)), int(min(255, g)), int(min(255, b)), alpha))

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    idat = zlib.compress(bytes(rows), level=6)
    png_bytes = b"\x89PNG\r\n\x1a\n" + _png_chunk(b"IHDR", ihdr) + _png_chunk(b"IDAT", idat) + _png_chunk(b"IEND", b"")
    out_path.write_bytes(png_bytes)


def build_icns(icns_out: Path) -> None:
    with tempfile.TemporaryDirectory(prefix="mdwe_icon_") as tmp:
        tmp_dir = Path(tmp)
        master_png = tmp_dir / "icon_1024.png"
        generate_icon_png(master_png, 1024)
        iconset_dir = tmp_dir / "AppIcon.iconset"
        iconset_dir.mkdir()
        specs = [
            ("icon_16x16.png", 16),
            ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32),
            ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128),
            ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256),
            ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512),
            ("icon_512x512@2x.png", 1024),
        ]
        for fname, px in specs:
            subprocess.run(
                ["sips", "-z", str(px), str(px), str(master_png), "--out", str(iconset_dir / fname)],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        subprocess.run(["iconutil", "-c", "icns", str(iconset_dir), "-o", str(icns_out)], check=True)


def build_saver_bundle(app_version: str) -> Path:
    """Compile and sign the native macOS ScreenSaver (.saver) plugin bundle."""
    saver_sources = [
        str(SAVER_SRC_DIR / "MacDynamicWallpaperSaverView.swift"),
        str(SRC_DIR / "Models" / "WallpaperItem.swift"),
        str(SRC_DIR / "Models" / "EngineConfig.swift"),
        str(SRC_DIR / "Renderer" / "VideoWallpaperView.swift"),
    ]
    saver_bin = BUILD_DIR / SAVER_EXEC
    saver_cmd = [
        "swiftc",
        "-swift-version",
        "5",
        "-O",
        "-target",
        TARGET_TRIPLE,
        "-parse-as-library",
        "-module-name",
        SAVER_EXEC,
        "-Xlinker",
        "-bundle",
        "-framework",
        "AppKit",
        "-framework",
        "ScreenSaver",
        "-framework",
        "AVFoundation",
        "-framework",
        "CoreMedia",
        "-framework",
        "CoreVideo",
        "-framework",
        "QuartzCore",
        "-o",
        str(saver_bin),
        *saver_sources,
    ]
    print(f"[编译] 正在编译系统原生屏保插件 {SAVER_NAME} ({len(saver_sources)} 个 Swift 源文件)...")
    subprocess.run(saver_cmd, check=True)

    saver_dir = DIST_DIR / SAVER_NAME
    if saver_dir.exists():
        shutil.rmtree(saver_dir)
    macos_dir = saver_dir / "Contents" / "MacOS"
    res_dir = saver_dir / "Contents" / "Resources"
    macos_dir.mkdir(parents=True, exist_ok=True)
    res_dir.mkdir(parents=True, exist_ok=True)

    dst_bin = macos_dir / SAVER_EXEC
    shutil.copy2(saver_bin, dst_bin)
    os.chmod(dst_bin, 0o755)

    saver_plist = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>Mac动态壁纸引擎屏保</string>
  <key>CFBundleExecutable</key>
  <string>{SAVER_EXEC}</string>
  <key>CFBundleIdentifier</key>
  <string>cn.ncu.mac-dynamic-wallpaper-engine.saver</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>MacDynamicWallpaper</string>
  <key>CFBundlePackageType</key>
  <string>BNDL</string>
  <key>CFBundleShortVersionString</key>
  <string>{app_version}</string>
  <key>CFBundleVersion</key>
  <string>{app_version}</string>
  <key>LSMinimumSystemVersion</key>
  <string>{MIN_MACOS_VERSION}</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>MacDynamicWallpaperSaverView</string>
</dict>
</plist>
"""
    (saver_dir / "Contents" / "Info.plist").write_text(saver_plist, encoding="utf-8")

    # Generate System Settings thumbnail preview images
    master_png = BUILD_DIR / "saver_thumb_master.png"
    generate_icon_png(master_png, 512)
    for fname, w, h in [("thumbnail.png", 180, 112), ("thumbnail@2x.png", 360, 224)]:
        subprocess.run(
            ["sips", "-z", str(h), str(w), str(master_png), "--out", str(res_dir / fname)],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    master_png.unlink(missing_ok=True)

    subprocess.run(["codesign", "--force", "--deep", "--sign", "-", str(saver_dir)], check=True)
    print(f"[打包完成] ScreenSaver: {saver_dir}")
    return saver_dir


def main() -> None:
    parser = argparse.ArgumentParser(description="Build Mac动态壁纸引擎.app and MacDynamicWallpaper.saver")
    parser.add_argument(
        "--version",
        default=os.environ.get("MDWE_VERSION", DEFAULT_APP_VERSION),
        help=f"App semantic version (default: {DEFAULT_APP_VERSION})",
    )
    args = parser.parse_args()
    app_version = args.version.strip().lstrip("vV") or DEFAULT_APP_VERSION

    swift_files = sorted(str(p) for p in SRC_DIR.rglob("*.swift"))
    if not swift_files:
        raise RuntimeError(f"No Swift sources found under {SRC_DIR}")

    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    DIST_DIR.mkdir(parents=True, exist_ok=True)
    saver_dir = build_saver_bundle(app_version)
    bin_path = BUILD_DIR / EXEC_NAME

    cmd = [
        "swiftc",
        "-swift-version",
        "5",
        "-O",
        "-target",
        TARGET_TRIPLE,
        "-parse-as-library",
        "-framework",
        "AppKit",
        "-framework",
        "ScreenSaver",
        "-framework",
        "AVFoundation",
        "-framework",
        "CoreMedia",
        "-framework",
        "CoreVideo",
        "-framework",
        "QuartzCore",
        "-framework",
        "IOKit",
        "-framework",
        "UniformTypeIdentifiers",
        "-o",
        str(bin_path),
        *swift_files,
    ]
    print(f"[编译] 正在编译 {len(swift_files)} 个纯 Swift 源文件...")
    subprocess.run(cmd, check=True)
    print(f"[编译完成] {bin_path} ({bin_path.stat().st_size} bytes)")

    app_dir = DIST_DIR / APP_NAME
    if app_dir.exists():
        shutil.rmtree(app_dir)
    macos_dir = app_dir / "Contents" / "MacOS"
    res_dir = app_dir / "Contents" / "Resources"
    macos_dir.mkdir(parents=True, exist_ok=True)
    res_dir.mkdir(parents=True, exist_ok=True)

    dst_bin = macos_dir / EXEC_NAME
    shutil.copy2(bin_path, dst_bin)
    os.chmod(dst_bin, 0o755)

    plist = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>Mac动态壁纸引擎</string>
  <key>CFBundleExecutable</key>
  <string>{EXEC_NAME}</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>cn.ncu.mac-dynamic-wallpaper-engine</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>{BUNDLE_TITLE}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>{app_version}</string>
  <key>CFBundleVersion</key>
  <string>{app_version}</string>
  <key>LSMinimumSystemVersion</key>
  <string>{MIN_MACOS_VERSION}</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
"""
    (app_dir / "Contents" / "Info.plist").write_text(plist, encoding="utf-8")
    build_icns(res_dir / "AppIcon.icns")
    shutil.copytree(saver_dir, res_dir / SAVER_NAME, symlinks=True)
    subprocess.run(["codesign", "--force", "--deep", "--sign", "-", str(app_dir)], check=True)

    verify_min_macos_version(app_dir / "Contents" / "MacOS" / EXEC_NAME)
    verify_min_macos_version(saver_dir / "Contents" / "MacOS" / SAVER_EXEC)
    verify_min_macos_version(res_dir / SAVER_NAME / "Contents" / "MacOS" / SAVER_EXEC)

    zip_path = DIST_DIR / "Mac动态壁纸引擎-macOS-arm64.zip"
    if zip_path.exists():
        zip_path.unlink()
    subprocess.run(
        ["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(app_dir), str(zip_path)],
        check=True,
    )
    print(f"[打包完成] App (v{app_version}): {app_dir}")
    print(f"[打包完成] Zip: {zip_path} ({zip_path.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
