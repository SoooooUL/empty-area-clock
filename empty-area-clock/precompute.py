#!/usr/bin/env python3
"""Precompute Cookie Clock positions for every wallpaper in the wallpaper folder.

Cache entries are stored per wallpaper content SHA-256 under
``<data-dir>/cache/placements/<sha256>.json`` and share exact variant keys and
scoring with ``service.luau`` / ``depth_helper.py``. Re-running the script is
incremental: unchanged files reuse a hashes.json entry and wallpapers whose
content + variant already has a record are skipped.
"""

from __future__ import annotations

import argparse
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

try:
    import tomllib
except ImportError:  # pragma: no cover
    tomllib = None

sys.path.insert(0, str(Path(__file__).resolve().parent))
import depth_helper  # noqa: E402

PLUGIN_ID = "icesheep/empty-area-clock"
ALGO_VERSION = 6
CACHE_VERSION = 2
DEFAULT_WIDTH, DEFAULT_HEIGHT = 1920, 1080
IMAGE_EXTS = {".jpg", ".jpeg", ".png", ".webp", ".bmp", ".gif", ".tif", ".tiff", ".avif", ".jxl"}
VIDEO_EXTS = {".mp4", ".webm", ".mkv", ".avi", ".mov", ".m4v"}
ALL_EXTS = IMAGE_EXTS | VIDEO_EXTS
PLUGIN_DEFAULTS = {
    "clock_size": 230,
    "placement_margin": 80,
    "placement_window_width": 0,
    "placement_window_height": 0,
    "sample_columns": 96,
    "avoid_subjects": True,
    "subject_weight": 200,
    "darkness_weight": 15,
}


def expand_path(value: str) -> Path:
    return Path(os.path.expandvars(os.path.expanduser(str(value)))).resolve()


def state_dir() -> Path:
    base = os.environ.get("XDG_STATE_HOME")
    return (Path(base).expanduser() if base else Path.home() / ".local" / "state") / "noctalia"


def default_data_dir() -> Path:
    return state_dir() / "plugins" / "data" / PLUGIN_ID


def find_settings_path(explicit: str | None) -> Path | None:
    if explicit:
        path = expand_path(explicit)
        return path if path.is_file() else None
    candidates = [state_dir() / "settings.toml", Path.home() / ".config" / "noctalia" / "settings.toml"]
    for path in candidates:
        if path.is_file():
            return path
    return None


def load_settings(path: Path | None) -> dict:
    if path is None:
        return {}
    if tomllib is None:
        raise RuntimeError("Python 3.11+ (tomllib) is required to read Noctalia settings")
    with path.open("rb") as stream:
        return tomllib.load(stream)


def as_int(value, default: int) -> int:
    try:
        return int(round(float(value)))
    except Exception:
        return default


def as_bool(value, default: bool) -> bool:
    return value if isinstance(value, bool) else default


def plugin_settings(settings: dict) -> dict:
    raw = (settings.get("plugin_settings") or {}).get(PLUGIN_ID) or {}
    cfg = dict(PLUGIN_DEFAULTS)
    for key in PLUGIN_DEFAULTS:
        if key in raw:
            cfg[key] = raw[key]
    return {
        "clock_size": max(80, min(800, as_int(cfg["clock_size"], 230))),
        "margin": max(0, min(1000, as_int(cfg["placement_margin"], 80))),
        "frac_w": max(0, min(100, as_int(cfg["placement_window_width"], 0))),
        "frac_h": max(0, min(100, as_int(cfg["placement_window_height"], 0))),
        "sample_columns": max(16, min(192, as_int(cfg["sample_columns"], 96))),
        "avoid_subjects": as_bool(cfg["avoid_subjects"], True),
        "subject_weight": max(0, min(300, as_int(cfg["subject_weight"], 200))),
        "darkness_weight": max(0, min(60, as_int(cfg["darkness_weight"], 15))),
    }


def wallpaper_directories(settings: dict, cli_dirs: list[str] | None) -> list[Path]:
    if cli_dirs:
        candidates = [expand_path(item) for item in cli_dirs]
    else:
        wp = settings.get("wallpaper") or {}
        candidates = [wp.get("directory"), wp.get("directory_light"), wp.get("directory_dark")]
        for monitor in (wp.get("monitors") or {}).values():
            if isinstance(monitor, dict):
                candidates.append(monitor.get("directory"))
        candidates = [item for item in candidates if item]
        if not candidates:
            candidates = ["~/Pictures/Wallpapers"]
        candidates = [expand_path(item) for item in candidates]
    seen, result = set(), []
    for path in candidates:
        if path.is_dir() and path not in seen:
            seen.add(path)
            result.append(path)
    return result


def collect_wallpapers(directories: list[Path], recursive: bool) -> list[Path]:
    files = []
    for directory in directories:
        iterator = directory.rglob("*") if recursive else directory.iterdir()
        for path in iterator:
            if path.is_file() and path.suffix.lower() in ALL_EXTS and not path.name.startswith("."):
                files.append(path)
    return sorted(set(files), key=str)


def detect_output_sizes() -> list[tuple[int, int]]:
    found: list[tuple[int, int]] = []
    if shutil.which("niri"):
        try:
            text = subprocess.run(["niri", "msg", "outputs"], capture_output=True, text=True, timeout=4).stdout
            for match in re.finditer(r"Logical size:\s*(\d+)x(\d+)", text):
                found.append((int(match.group(1)), int(match.group(2))))
        except Exception:
            pass
    if not found and shutil.which("hyprctl"):
        try:
            monitors = json.loads(subprocess.run(["hyprctl", "monitors", "-j"], capture_output=True, text=True, timeout=4).stdout)
            for monitor in monitors:
                width, height = int(monitor.get("width") or 0), int(monitor.get("height") or 0)
                if width > 0 and height > 0:
                    found.append((width, height))
        except Exception:
            pass
    unique = []
    for size in found:
        if size not in unique and size[0] > 0 and size[1] > 0:
            unique.append(size)
    return unique


def sample_dimensions(out_w: int, out_h: int, base_columns: int) -> tuple[int, int]:
    cols = max(16, min(192, base_columns))
    if out_w >= out_h:
        rows = math.floor(cols * out_h / out_w + 0.5)
    else:
        rows = cols
        cols = math.floor(rows * out_w / out_h + 0.5)
    if rows < 12:
        rows = 12
        cols = math.floor(rows * out_w / out_h + 0.5)
    return cols, rows


def variant_key(cfg: dict, out_w: int, out_h: int, ui_scale: float, fill_mode: str, depth_tag: str) -> str:
    return "|".join([
        str(ALGO_VERSION),
        str(out_w),
        str(out_h),
        str(cfg["clock_size"]),
        str(cfg["margin"]),
        str(cfg["frac_w"]),
        str(cfg["frac_h"]),
        str(cfg["sample_columns"]),
        f"{ui_scale:.4f}",
        fill_mode,
        str(cfg["subject_weight"]),
        str(cfg["darkness_weight"]),
        depth_tag,
    ])


def pick_tool(path: Path, tools: dict) -> str:
    if path.suffix.lower() in VIDEO_EXTS and tools.get("ffmpeg"):
        return "ffmpeg"
    return tools.get("magick") or tools.get("ffmpeg") or ""


def sample_rgb(tool: str, path: Path, cols: int, rows: int, fill_mode: str, output: Path, ffmpeg: str, magick: str) -> None:
    geometry = f"{cols}x{rows}"
    if tool == "ffmpeg":
        if fill_mode == "stretch":
            vf = f"scale={cols}:{rows}"
        elif fill_mode == "fit":
            vf = f"scale={cols}:{rows}:force_original_aspect_ratio=decrease,pad={cols}:{rows}:(ow-iw)/2:(oh-ih)/2:black"
        else:
            vf = f"scale={cols}:{rows}:force_original_aspect_ratio=increase,crop={cols}:{rows}"
        cmd = [ffmpeg, "-v", "error", "-y", "-i", str(path), "-vf", vf, "-frames:v", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", str(output)]
    elif fill_mode == "stretch":
        cmd = [magick, str(path), "-resize", geometry + "!", "-depth", "8", "rgb:" + str(output)]
    elif fill_mode == "fit":
        cmd = [magick, str(path), "-resize", geometry, "-background", "black", "-alpha", "remove", "-alpha", "off", "-gravity", "center", "-extent", geometry + "!", "-depth", "8", "rgb:" + str(output)]
    else:
        cmd = [magick, str(path), "-resize", geometry + "^", "-gravity", "center", "-extent", geometry + "!", "-depth", "8", "rgb:" + str(output)]
    subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, check=True)


def depth_available(helper: Path, data_dir: Path) -> bool:
    try:
        result = subprocess.run([sys.executable, str(helper), "--data-dir", str(data_dir), "status"], capture_output=True, text=True, timeout=20, check=False)
        return bool(json.loads(result.stdout).get("ready"))
    except Exception:
        return False


def load_json(path: Path, default):
    try:
        with path.open("r", encoding="utf-8") as stream:
            value = json.load(stream)
        return value
    except Exception:
        return default


def save_json_atomic(path: Path, value) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False, encoding="utf-8", prefix=path.name + ".", suffix=".tmp") as stream:
        json.dump(value, stream, separators=(",", ":"), sort_keys=True)
        stream.write("\n")
        temporary = Path(stream.name)
    os.replace(temporary, path)


def placement_doc_path(data_dir: Path, file_hash: str) -> Path:
    return data_dir / "cache" / "placements" / f"{file_hash}.json"


def write_progress(path: Path, payload: dict) -> None:
    value = dict(payload)
    value["updatedAt"] = int(time.time() * 1000)
    save_json_atomic(path, value)


def file_stat_key(path: Path) -> str:
    stat = path.stat()
    mtime_ms = int(stat.st_mtime * 1000 + 0.5)
    return f"{path}|{stat.st_size}:{mtime_ms}"


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Precompute empty-area-clock positions for wallpaper folders.")
    parser.add_argument("--dir", action="append", help="Wallpaper directory (repeatable; default from Noctalia settings)")
    parser.add_argument("--settings", help="Path to Noctalia settings.toml")
    parser.add_argument("--data-dir", help="Plugin data directory (default ~/.local/state/noctalia/plugins/data/icesheep/empty-area-clock)")
    parser.add_argument("--width", type=int, help="Output width in logical pixels (use with --height)")
    parser.add_argument("--height", type=int, help="Output height in logical pixels (use with --width)")
    parser.add_argument("--size", action="append", default=[], metavar="WxH", help="Extra output size, repeatable")
    parser.add_argument("--ui-scale", type=float, help="Override accessibility.ui_scale")
    parser.add_argument("--fill-mode", choices=("crop", "fit", "stretch"), help="Override wallpaper.fill_mode")
    parser.add_argument("--no-recursive", action="store_true", help="Only scan top-level files in each directory")
    parser.add_argument("--no-depth", action="store_true", help="Ignore the depth model and compute gradient-only positions")
    parser.add_argument("--force", action="store_true", help="Recompute even when a cached variant already exists")
    parser.add_argument("--dry-run", action="store_true", help="List what would be computed without sampling/analyzing")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    started = time.monotonic()
    settings_path = find_settings_path(args.settings)
    settings = load_settings(settings_path)
    cfg = plugin_settings(settings)
    data_dir = expand_path(args.data_dir) if args.data_dir else default_data_dir()
    helper = Path(__file__).resolve().parent / "depth_helper.py"
    progress_path = data_dir / "cache" / "precompute.progress"
    if not args.dry_run:
        progress_path.unlink(missing_ok=True)
    directories = wallpaper_directories(settings, args.dir)
    if not directories:
        print("No existing wallpaper directories found (pass --dir).", file=sys.stderr)
        return 2
    files = collect_wallpapers(directories, not args.no_recursive)
    if not files:
        print("No supported wallpaper files found.")
        return 0

    ui_scale = args.ui_scale if args.ui_scale is not None else float((settings.get("accessibility") or {}).get("ui_scale") or 1.0)
    fill_mode = args.fill_mode or (settings.get("wallpaper") or {}).get("fill_mode") or "crop"
    if fill_mode not in ("crop", "fit", "stretch"):
        fill_mode = "crop"

    sizes: list[tuple[int, int]] = []
    if args.width and args.height:
        sizes.append((args.width, args.height))
    for item in args.size:
        match = re.fullmatch(r"(\d+)x(\d+)", item.lower())
        if not match:
            print(f"Invalid --size '{item}', expected WxH", file=sys.stderr)
            return 2
        sizes.append((int(match.group(1)), int(match.group(2))))
    if not sizes:
        sizes = detect_output_sizes()
    if not sizes:
        sizes = [(DEFAULT_WIDTH, DEFAULT_HEIGHT)]
        print(f"Could not detect output size; falling back to {DEFAULT_WIDTH}x{DEFAULT_HEIGHT} (override with --width/--height).")

    depth_model_ready = False if args.no_depth else depth_available(helper, data_dir)
    use_depth = cfg["avoid_subjects"] and cfg["subject_weight"] > 0 and depth_model_ready
    if cfg["avoid_subjects"] and cfg["subject_weight"] > 0 and not args.no_depth and not depth_model_ready:
        print(
            "Subject avoidance is off: install numpy, onnxruntime and Pillow via your package manager and "
            f"place isnet-anime.onnx at {depth_helper.model_path(data_dir)}; see README.",
            file=sys.stderr,
        )
    depth_tag = "d" if use_depth else "g"
    inproc_depth = use_depth and depth_helper.system_ready()
    tools = {
        "magick": shutil.which("magick") or shutil.which("convert"),
        "ffmpeg": shutil.which("ffmpeg"),
    }
    if not tools["magick"] and not tools["ffmpeg"]:
        print("Install ImageMagick (magick/convert) or ffmpeg for wallpaper sampling.", file=sys.stderr)
        return 2

    hashes_path = data_dir / "cache" / "hashes.json"
    hash_index = load_json(hashes_path, {"version": 1, "entries": {}})
    if not isinstance(hash_index, dict) or not isinstance(hash_index.get("entries"), dict):
        hash_index = {"version": 1, "entries": {}}
    hash_entries: dict[str, str] = hash_index["entries"]

    print(f"Data dir: {data_dir}")
    print(f"Dirs: {', '.join(str(d) for d in directories)}")
    print(f"Outputs: {', '.join(f'{w}x{h}' for w, h in sizes)} | fill={fill_mode} | ui_scale={ui_scale:g} | depth={'on' if use_depth else 'off'}")
    print(f"Wallpapers: {len(files)} | mode={'dry-run' if args.dry_run else 'incremental' + ('/force' if args.force else '')}")

    computed = skipped = failed = duplicate = 0
    seen_pairs: set[tuple[str, str]] = set()
    seen_index_keys: set[str] = set()
    progress = {
        "running": True,
        "total": len(files),
        "done": 0,
        "computed": 0,
        "skipped": 0,
        "failed": 0,
        "duplicate": 0,
        "current": "",
    }
    if not args.dry_run:
        write_progress(progress_path, progress)
    with tempfile.TemporaryDirectory(prefix="eac-precompute-") as temporary:
        temp_dir = Path(temporary)
        for index, path in enumerate(files, 1):
            try:
                stat_key = file_stat_key(path)
                seen_index_keys.add(stat_key)
                file_hash = hash_entries.get(stat_key)
                if not file_hash:
                    file_hash = depth_helper.sha256_file(path)
                    hash_entries[stat_key] = file_hash
                doc_path = placement_doc_path(data_dir, file_hash)
                doc = load_json(doc_path, None)
                if not isinstance(doc, dict) or doc.get("version") != CACHE_VERSION or not isinstance(doc.get("variants"), dict):
                    doc = {"version": CACHE_VERSION, "hash": file_hash, "path": str(path), "variants": {}}
                tool = pick_tool(path, tools)
                for out_w, out_h in sizes:
                    key = variant_key(cfg, out_w, out_h, ui_scale, fill_mode, depth_tag)
                    pair = (file_hash, key)
                    if pair in seen_pairs:
                        duplicate += 1
                        continue
                    seen_pairs.add(pair)
                    if not args.force and key in doc["variants"]:
                        skipped += 1
                        if doc.get("path") != str(path) and not args.dry_run:
                            doc["path"] = str(path)
                            doc["updatedAt"] = int(time.time() * 1000)
                            save_json_atomic(doc_path, doc)
                        continue
                    if args.dry_run:
                        computed += 1
                        print(f"[need] {path} -> {out_w}x{out_h}")
                        continue
                    cols, rows = sample_dimensions(out_w, out_h, cfg["sample_columns"])
                    tag = f"{index}/{len(files)}"
                    rgb_path = temp_dir / "sample.rgb"
                    depth_path = temp_dir / "depth.raw"
                    sample_rgb(tool, path, cols, rows, fill_mode, rgb_path, tools["ffmpeg"] or "", tools["magick"] or "")
                    used_depth_path = None
                    if use_depth:
                        try:
                            if inproc_depth:
                                raw_mask, _cache_hit = depth_helper.sample_grid(
                                    data_dir, path, cols, rows, fill_mode, file_hash
                                )
                                depth_path.write_bytes(raw_mask)
                            else:
                                subprocess.run([
                                    sys.executable, str(helper), "--data-dir", str(data_dir), "sample",
                                    "--wallpaper", str(path), "--width", str(cols), "--height", str(rows),
                                    "--fill-mode", fill_mode, "--output", str(depth_path),
                                ], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, check=True, timeout=600)
                            if depth_path.is_file() and depth_path.stat().st_size >= cols * rows:
                                used_depth_path = depth_path
                        except Exception as error:
                            print(f"[warn] {tag} depth sample failed for {path.name}: {error}")
                    anchor = depth_helper.analyze_placement(
                        rgb_path, used_depth_path, cols, rows, out_w, out_h, ui_scale,
                        cfg["clock_size"], cfg["margin"], float(cfg["frac_w"]), float(cfg["frac_h"]),
                        cfg["subject_weight"] / 100.0, cfg["darkness_weight"] / 100.0,
                    )
                    now_ms = int(time.time() * 1000)
                    doc["version"] = CACHE_VERSION
                    doc["hash"] = file_hash
                    doc["path"] = str(path)
                    doc["updatedAt"] = now_ms
                    doc["variants"][key] = {
                        "x": anchor["x"], "y": anchor["y"], "w": anchor["w"], "h": anchor["h"],
                        "score": anchor.get("score", 0.0), "energy": anchor.get("energy", 0.0),
                        "depth": anchor.get("depth", 0.0), "subject": anchor.get("subject", 0.0),
                        "savedAt": now_ms,
                    }
                    save_json_atomic(doc_path, doc)
                    computed += 1
                    print(f"[done] {tag} {path.name} ({out_w}x{out_h}) x={anchor['x']:.3f} y={anchor['y']:.3f}")
                if not args.dry_run and index % 25 == 0:
                    save_json_atomic(hashes_path, hash_index)
            except Exception as error:
                failed += 1
                print(f"[error] {path}: {error}", file=sys.stderr)
            if not args.dry_run:
                progress.update(
                    done=index,
                    computed=computed,
                    skipped=skipped,
                    failed=failed,
                    duplicate=duplicate,
                    current=path.name,
                )
                write_progress(progress_path, progress)
    if not args.dry_run:
        save_json_atomic(hashes_path, hash_index)
        progress.update(
            running=False,
            finished=True,
            done=len(files),
            computed=computed,
            skipped=skipped,
            failed=failed,
            duplicate=duplicate,
            current="",
        )
        write_progress(progress_path, progress)
    elapsed = time.monotonic() - started
    print(f"Done in {elapsed:.1f}s: computed={computed} skipped={skipped} duplicates={duplicate} failed={failed}")
    return 1 if failed and computed + skipped == 0 else 0


if __name__ == "__main__":
    raise SystemExit(main())
