#!/usr/bin/env python3
"""Build one portable, network-free tour from the native sample views."""
import argparse
from base64 import b64encode
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
VIEWS = ("home", "move", "snap", "switch", "layouts", "shortcuts", "ignore", "general", "about", "menu")


def embed(path, mime="image/png"):
    data = path.read_bytes()
    if not data or (mime == "image/png" and not data.startswith(b"\x89PNG\r\n\x1a\n")):
        raise ValueError(f"Invalid image or video {path.name}")
    return "data:" + mime + ";base64," + b64encode(data).decode("ascii")


def build(gallery, movie, output):
    template = (HERE / "guide.html.in").read_text(encoding="utf-8")
    if template.count("__LOCAL_MEDIA__") != 1:
        raise ValueError("Missing media placeholder")
    media = {"movie": embed(movie, "video/mp4")}
    with TemporaryDirectory() as folder:
        icon = Path(folder) / "icon.png"
        poster = Path(folder) / "poster.png"
        subprocess.run(["sips", "-Z", "144", str(HERE.parent.parent / "Resources" / "AppIcon.png"),
                        "--out", str(icon)], check=True, stdout=subprocess.DEVNULL)
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-ss", "1.33", "-i", str(movie),
                        "-frames:v", "1", "-update", "1", str(poster)], check=True)
        media.update(icon=embed(icon), poster=embed(poster))
    for key in ("night", "day", *(theme + "-" + view for view in VIEWS for theme in ("light", "dark"))):
        media[key] = embed(gallery / (key + ".png"))
    page = template.replace("__LOCAL_MEDIA__", json.dumps(media, separators=(",", ":")))
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(page, encoding="utf-8")
    print(f"{output.name}   {len(media)} embedded assets   {output.stat().st_size / 2**20:.1f} MiB")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("gallery", type=Path, help="Directory produced by --gallery")
    parser.add_argument("movie", type=Path, help="H.264 movie from Scripts/showcase.sh")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    build(args.gallery, args.movie, args.output)
