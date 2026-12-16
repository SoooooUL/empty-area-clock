#!/usr/bin/env python3
"""Pin, change, or clear the manual position for one wallpaper.

Manual positions live in ``<pluginDataDir>/manual-positions.json`` keyed by
the wallpaper content SHA-256, so renamed/same-named files keep their override.
The plugin service watches that file and applies the anchor immediately without
sampling or saliency inference. Remove an entry (or use the in-app editor's
"Restore automatic" button) to return to automatic placement.

Examples:
  python3 set_position.py --preset bottom-right            # current wallpaper
  python3 set_position.py --wallpaper ~/Pictures/Wallpapers/a.jpg --x 0.10 --y 0.18
  python3 set_position.py --preset top-left
  python3 set_position.py --remove                         # current wallpaper
  python3 set_position.py --list
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import precompute  # noqa: E402

PRESETS = ("top-left", "top-right", "bottom-left", "bottom-right", "center")
MANUAL_VERSION = 1


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def manual_path(data_dir: Path) -> Path:
    return data_dir / "manual-positions.json"


def load_manual(data_dir: Path) -> dict:
    path = manual_path(data_dir)
    if not path.is_file():
        return {"version": MANUAL_VERSION, "positions": {}}
    try:
        doc = json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        doc = {}
    if not isinstance(doc, dict):
        doc = {}
    positions = doc.get("positions")
    if not isinstance(positions, dict):
        positions = {}
    return {"version": MANUAL_VERSION, "positions": positions}


def save_manual(data_dir: Path, doc: dict) -> None:
    path = manual_path(data_dir)
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = json.dumps(doc, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False, encoding="utf-8") as stream:
        stream.write(payload)
        temporary = Path(stream.name)
    os.replace(temporary, path)


def current_wallpaper(settings: dict) -> Path | None:
    wp = settings.get("wallpaper") or {}
    last = wp.get("last")
    candidates = []
    if isinstance(last, dict):
        candidates.append(last.get("path"))
    for monitor in (wp.get("monitors") or {}).values():
        if isinstance(monitor, dict):
            candidates.append(monitor.get("path"))
    for item in candidates:
        if isinstance(item, str) and item:
            path = precompute.expand_path(item)
            if path.is_file():
                return path
    return None


def clamp01(value: float) -> float:
    return max(0.0, min(1.0, value))


def preset_xy(preset: str, out_w: int, out_h: int, cfg: dict) -> tuple[float, float]:
    if preset == "center":
        return 0.5, 0.5
    margin = cfg["margin"]
    clock = cfg["clock_size"]
    inset_x = clamp01((margin + clock * 0.5) / max(1, out_w))
    inset_y = clamp01((margin + clock * 0.5) / max(1, out_h))
    return {
        "top-left": (inset_x, inset_y),
        "top-right": (1.0 - inset_x, inset_y),
        "bottom-left": (inset_x, 1.0 - inset_y),
        "bottom-right": (1.0 - inset_x, 1.0 - inset_y),
    }[preset]


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Manually position or clear an empty-area-clock wallpaper placement.")
    parser.add_argument("--wallpaper", help="Wallpaper path (default: current wallpaper from Noctalia settings)")
    parser.add_argument("--data-dir", help="Plugin data directory (default ~/.local/state/noctalia/plugins/data/icesheep/empty-area-clock)")
    parser.add_argument("--settings", help="Path to Noctalia settings.toml")
    parser.add_argument("--preset", choices=PRESETS, help="Preset anchor near the screen corner/center")
    parser.add_argument("--x", type=float, help="Normalized clock center X in 0..1 (left to right)")
    parser.add_argument("--y", type=float, help="Normalized clock center Y in 0..1 (top to bottom)")
    parser.add_argument("--remove", action="store_true", help="Delete the manual override for this wallpaper (restore automatic)")
    parser.add_argument("--list", action="store_true", help="List stored manual overrides")
    parser.add_argument("--dry-run", action="store_true", help="Show the result without writing manual-positions.json")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    settings = precompute.load_settings(precompute.find_settings_path(args.settings))
    cfg = precompute.plugin_settings(settings)
    data_dir = precompute.expand_path(args.data_dir) if args.data_dir else precompute.default_data_dir()
    doc = load_manual(data_dir)
    positions = doc["positions"]

    if args.list:
        if not positions:
            print("No manual positions set.")
            return 0
        for file_hash, entry in sorted(positions.items()):
            x = float(entry.get("x", 0.5))
            y = float(entry.get("y", 0.5))
            print(f"{file_hash}  x={x:.3f} y={y:.3f}  {entry.get('path', '')}")
        return 0

    wallpaper = precompute.expand_path(args.wallpaper) if args.wallpaper else current_wallpaper(settings)
    if wallpaper is None or not wallpaper.is_file():
        print("No wallpaper file found; pass --wallpaper PATH.", file=sys.stderr)
        return 2
    file_hash = sha256_file(wallpaper)

    if args.remove:
        if file_hash in positions:
            positions.pop(file_hash, None)
            if not args.dry_run:
                save_manual(data_dir, doc)
            print(f"Removed manual position for {wallpaper}")
        else:
            print(f"No manual position stored for {wallpaper}")
        return 0

    if args.preset is not None:
        sizes = precompute.detect_output_sizes()
        out_w, out_h = sizes[0] if sizes else (precompute.DEFAULT_WIDTH, precompute.DEFAULT_HEIGHT)
        x, y = preset_xy(args.preset, out_w, out_h, cfg)
    elif args.x is not None and args.y is not None:
        x, y = clamp01(args.x), clamp01(args.y)
    else:
        print("Pass --preset NAME or both --x and --y (or --remove / --list).", file=sys.stderr)
        return 2

    positions[file_hash] = {
        "x": round(x, 6),
        "y": round(y, 6),
        "path": str(wallpaper),
        "updatedAt": int(time.time() * 1000),
    }
    doc["version"] = MANUAL_VERSION
    if not args.dry_run:
        save_manual(data_dir, doc)
    print(f"{'Would set' if args.dry_run else 'Set'} manual position for {wallpaper}")
    print(f"  hash: {file_hash}")
    print(f"  x={x:.3f} y={y:.3f} -> {manual_path(data_dir)}")
    if not args.dry_run:
        print("Noctalia applies the change within ~100 ms; no restart needed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
