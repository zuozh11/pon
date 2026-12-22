#!/usr/bin/env python3
"""Export Pull’s bilingual, offline guide on macOS. Requires ffmpeg, optionally cwebp."""
import argparse
from base64 import b64encode
import json
from pathlib import Path
from shutil import which
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
L10N = ROOT / "Sources" / "WindowIsle" / "Localization"
VIEWS = ("home", "move", "snap", "switch", "layouts", "shortcuts", "ignore", "general", "about", "menu")
WEBP = which("cwebp")


def translations():
    # A string names a native .strings key. A pair is guide-only copy, Chinese first.
    copy = json.loads((HERE / "copy.json").read_text(encoding="utf-8"))
    result = {}
    for index, lang in enumerate(("zh-Hans", "en")):
        native = {}
        for path in (L10N / (lang + ".lproj")).glob("*.strings"):
            native.update(json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", path])))
        entries = {}
        for key, value in copy.items():
            if isinstance(value, str):
                argument = native["app.action.solo"] if value == "settings.guide.undo" else "Pull"
                entries[key] = native[value].replace("%@", argument)
            else:
                entries[key] = value[index]
        result[lang] = entries
    return result


def embed(data, mime):
    if not data:
        raise ValueError(f"Empty {mime} asset")
    return f"data:{mime};base64," + b64encode(data).decode("ascii")


def image(path):
    data = path.read_bytes()
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError(f"Invalid PNG: {path}")
    if WEBP:
        compressed = subprocess.check_output([WEBP, "-quiet", "-z", "2", path, "-o", "-"])
        if len(compressed) < len(data):
            return embed(compressed, "image/webp")
    return embed(data, "image/png")


def frame(path, width, seconds=0):
    data = subprocess.check_output([
        "ffmpeg", "-nostdin", "-v", "error", "-ss", str(seconds), "-i", path,
        "-vf", f"scale={width}:-2:flags=lanczos", "-frames:v", "1", "-f", "image2pipe",
        "-c:v", "png", "-"
    ])
    return embed(data, "image/png")


def localized_media(gallery, movie, setup=None):
    media = {"movie": embed(movie.read_bytes(), "video/mp4"), "poster": frame(movie, 1280, 1.33)}
    if setup:
        media["setup"] = embed(setup.read_bytes(), "video/mp4")
        media["setupPoster"] = frame(setup, 1280, 5.88)
    for theme in ("light", "dark"):
        hint = gallery / f"{theme}-permission.png"
        if hint.exists():
            media[f"{theme}-permission"] = image(hint)
    for view in VIEWS:
        for theme in ("light", "dark"):
            name = f"{theme}-{view}"
            media[name] = image(gallery / (name + ".png"))
    return media


def build(gallery, movie, gallery_en, movie_en, output, setup=None, setup_en=None):
    if bool(setup) != bool(setup_en):
        raise ValueError("Supply both setup languages together")
    page = (HERE / "guide.html.in").read_text(encoding="utf-8")
    strings = translations()
    # The app icon and both landscapes contain no text. Keep one copy of each.
    media = {
        "icon": frame(ROOT / "Resources" / "BrandMark.png", 144),
        "day": image(gallery / "day.png"),
        "night": image(gallery / "night.png"),
        "zh-Hans": localized_media(gallery, movie, setup),
        "en": localized_media(gallery_en, movie_en, setup_en),
    }
    for token, value in (("__COPY__", strings), ("__LOCAL_MEDIA__", media)):
        if page.count(token) != 1:
            raise ValueError(f"Expected one {token} placeholder")
        encoded = json.dumps(value, ensure_ascii=False, separators=(",", ":")).replace("<", "\\u003c")
        page = page.replace(token, encoded)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(page, encoding="utf-8")
    print(f"{output.name}   {output.stat().st_size / 2**20:.1f} MiB")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for suffix, language in (("", "Chinese"), ("-en", "English")):
        parser.add_argument("--gallery" + suffix, required=True, type=Path, help=f"{language} gallery directory")
        parser.add_argument("--movie" + suffix, required=True, type=Path, help=f"{language} 24-second MP4")
        parser.add_argument("--setup" + suffix, type=Path, help=f"{language} permission guide MP4")
    parser.add_argument("--output", required=True, type=Path, help="Standalone HTML file")
    build(**vars(parser.parse_args()))
