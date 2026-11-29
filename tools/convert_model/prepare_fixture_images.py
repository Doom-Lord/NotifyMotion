# SPDX-License-Identifier: GPL-3.0-or-later
"""Download the CC0 test photos used as detection fixtures and make small, EXIF-free copies.

Only public CC0 images from Wikimedia Commons are used here. The owner's private camera
snapshots in samples/ are NEVER used for committed fixtures.
"""
from __future__ import annotations

import argparse
import io
import time
import urllib.error
import urllib.request
from pathlib import Path

from PIL import Image, ImageOps

# name -> (original file URL, Commons page, licence, author)
SOURCES = {
    "people_pigeons": (
        "https://upload.wikimedia.org/wikipedia/commons/d/dd/Feeding_pigeons%2C_Barcelona.JPG",
        "https://commons.wikimedia.org/wiki/File:Feeding_pigeons,_Barcelona.JPG",
        "CC0", "PookieFugglestein",
    ),
    "pedestrians_portrait": (
        "https://upload.wikimedia.org/wikipedia/commons/6/68/Vehicles_and_pedestrians_along_the_OAU_entrance_road.jpg",
        "https://commons.wikimedia.org/wiki/File:Vehicles_and_pedestrians_along_the_OAU_entrance_road.jpg",
        "CC0", "Eminence190",
    ),
    "pigeon_only": (
        "https://upload.wikimedia.org/wikipedia/commons/f/f0/Pigeon_Walking_Across_The_Sidewalk_051120231.jpg",
        "https://commons.wikimedia.org/wiki/File:Pigeon_Walking_Across_The_Sidewalk_051120231.jpg",
        "CC0", "RobertKixmiller",
    ),
}
MAX_SIDE = 1280


def fetch(url: str, cached: Path) -> bytes:
    if cached.exists():
        return cached.read_bytes()
    for attempt in range(5):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "NotifyMotion-dev-fixtures/0.1"})
            data = urllib.request.urlopen(req, timeout=60).read()
            cached.write_bytes(data)
            return data
        except urllib.error.HTTPError as e:  # Wikimedia rate-limits bursts (429)
            if e.code != 429 or attempt == 4:
                raise
            time.sleep(10 * (attempt + 1))
    raise RuntimeError("unreachable")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--cache", type=Path, default=Path("work/fixtures_src"), help="keeps <name>.orig.jpg downloads")
    args = ap.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)
    args.out.mkdir(parents=True, exist_ok=True)
    lines = ["# Fixture images", "", "Downscaled (max side 1280 px, EXIF removed) copies of CC0 photos from Wikimedia Commons.", "",
             "| File | Source | Licence | Author |", "|---|---|---|---|"]
    for name, (url, page, lic, author) in SOURCES.items():
        data = fetch(url, args.cache / f"{name}.orig.jpg")
        im = ImageOps.exif_transpose(Image.open(io.BytesIO(data))).convert("RGB")
        im.thumbnail((MAX_SIDE, MAX_SIDE), Image.Resampling.LANCZOS)
        dst = args.out / f"{name}.jpg"
        im.save(dst, "JPEG", quality=90, optimize=True)  # no exif= → metadata stripped
        print(f"{dst}  {im.size[0]}x{im.size[1]}")
        lines.append(f"| `{name}.jpg` | {page} | {lic} | {author} |")
    (args.out / "SOURCES.md").write_text("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
