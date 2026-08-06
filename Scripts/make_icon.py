#!/usr/bin/env python3
"""Generate AppIcon.icns for WiFi Locator using sips + iconutil."""
from __future__ import annotations

import shutil
import struct
import subprocess
import tempfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "Resources" / "AppIcon.icns"
MASTER = ROOT / "icon" / "master.png"


def png_chunk(tag: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)


def write_master(path: Path, size: int = 1024) -> None:
    rows = []
    cx = cy = (size - 1) / 2
    r_outer = size * 0.38
    for y in range(size):
        row = bytearray([0])
        for x in range(size):
            dx = x - cx
            dy = y - cy
            dist = (dx * dx + dy * dy) ** 0.5
            nx = abs(dx) / (size * 0.48)
            ny = abs(dy) / (size * 0.48)
            inside = max(nx, ny) <= 1.0 and (nx * nx + ny * ny) <= 1.55
            if not inside:
                row.extend([0, 0, 0, 0])
                continue
            t = min(max((dy / size) + 0.5, 0), 1)
            br, bg, bb = (12 + int(18 * t), 92 + int(40 * t), 110 + int(30 * t))
            ring = abs(dist - r_outer * 0.55) < size * 0.035 or abs(dist - r_outer * 0.85) < size * 0.03
            dot = dist < size * 0.06
            wedge = dist < r_outer and dx >= 0 and abs(dy) < dx * 0.55 + size * 0.02
            if dot or ring or wedge:
                br, bg, bb = 245, 250, 252
            edge = max(nx, ny)
            alpha = 255
            if edge > 0.92:
                alpha = int(255 * (1 - (edge - 0.92) / 0.08))
            row.extend([br, bg, bb, max(0, min(255, alpha))])
        rows.append(bytes(row))

    raw = b"".join(rows)
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    data = b"".join(
        [
            b"\x89PNG\r\n\x1a\n",
            png_chunk(b"IHDR", ihdr),
            png_chunk(b"IDAT", zlib.compress(raw, 9)),
            png_chunk(b"IEND", b""),
        ]
    )
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def main() -> None:
    write_master(MASTER)
    with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        iconset = tmp_path / "AppIcon.iconset"
        iconset.mkdir()

        sizes = {
            "icon_16x16.png": 16,
            "diana.k@example.org": 32,
            "icon_32x32.png": 32,
            "ivan.p@example.net": 64,
            "icon_128x128.png": 128,
            "wendy.h@example.org": 256,
            "icon_256x256.png": 256,
            "lisa@example.org": 512,
            "icon_512x512.png": 512,
            "walt.e@example.net": 1024,
        }

        for name, size in sizes.items():
            # Resize to a plain path first — sips warns on @2x suffixes.
            plain = tmp_path / f"size_{size}.png"
            if not plain.exists():
                subprocess.run(
                    ["sips", "-z", str(size), str(size), str(MASTER), "--out", str(plain)],
                    check=True,
                    capture_output=True,
                )
            shutil.copy(plain, iconset / name)

        OUT.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(OUT)], check=True)

    # Keep a local iconset copy for the repo
    dest_iconset = ROOT / "icon" / "AppIcon.iconset"
    if dest_iconset.exists():
        shutil.rmtree(dest_iconset)
    dest_iconset.mkdir(parents=True)
    for name, size in {
        "icon_16x16.png": 16,
        "diana.k@example.org": 32,
        "icon_32x32.png": 32,
        "ivan.p@example.net": 64,
        "icon_128x128.png": 128,
        "wendy.h@example.net": 256,
        "icon_256x256.png": 256,
        "lisa@example.org": 512,
        "icon_512x512.png": 512,
        "walt.e@example.net": 1024,
    }.items():
        plain = ROOT / "icon" / f"_tmp_{size}.png"
        subprocess.run(
            ["sips", "-z", str(size), str(size), str(MASTER), "--out", str(plain)],
            check=True,
            capture_output=True,
        )
        shutil.move(plain, dest_iconset / name)

    print(f"Wrote {OUT}")


if __name__ == "__main__":
    main()
