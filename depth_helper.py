#!/usr/bin/env python3
"""ISNet-Anime saliency helper for the empty-area-clock plugin.

Earlier versions used Depth Anything V2 Small; this plugin uses the
Apache-2.0 ISNet-Anime salient-object segmentation model so anime characters,
wings and hair are treated as foreground instead of background-like mid-depth.
It bootstraps an isolated Python runtime, caches the 0..1 foreground mask per
wallpaper, and emits a small uint8 mask sample aligned with the placement grid.
The "hash" and "analyze" subcommands still run with stdlib only off the Luau
callback thread. JSON fields keep the original "depth"/"usedDepth" names so the
service/precompute contract stays unchanged; their values are saliency masks.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import urllib.request

MODEL_REVISION = "d0fd06423030a3afc0c91651b1f1c5983a112a81"
MODEL_URL = (
    "https://huggingface.co/jellybox/isnet-anime/resolve/"
    f"{MODEL_REVISION}/isnet-anime_1024.onnx?download=true"
)
MODEL_SHA256 = "f15622d853e8260172812b657053460e20806f04b9e05147d49af7bed31a6e99"
MODEL_SIZE = 176_069_933
INPUT_SIZE = 1024
DEPTH_PIPELINE_VERSION = 4
PYTHON_MIN = (3, 10)
PACKAGES = (
    "numpy>=2.0",
    "onnxruntime>=1.24",
    "Pillow>=10",
)
DEPTH_CACHE_KEEP = 16
SUBJECT_DEPTH_THRESHOLD = 0.5
MODEL_VERIFY_MARKER = "model-verified.json"
_SESSION_CACHE: dict[tuple[str, int, int], object] = {}


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def atomic_json(path: Path, value: dict[str, object]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False, encoding="utf-8") as stream:
        json.dump(value, stream, separators=(",", ":"), sort_keys=True)
        stream.write("\n")
        temporary = Path(stream.name)
    os.replace(temporary, path)


def runtime_python(data_dir: Path) -> Path:
    return data_dir / "runtime" / ".venv" / "bin" / "python"


def model_path(data_dir: Path) -> Path:
    return data_dir / "models" / "isnet-anime-1024" / "isnet-anime.onnx"


def verify_model(path: Path, data_dir: Path | None = None) -> bool:
    if not path.is_file():
        return False
    stat = path.stat()
    if stat.st_size != MODEL_SIZE:
        return False
    marker = data_dir / "cache" / MODEL_VERIFY_MARKER if data_dir is not None else None
    if marker is not None:
        try:
            saved = json.loads(marker.read_text(encoding="utf-8"))
            if (
                saved.get("modelSha256") == MODEL_SHA256
                and saved.get("modelRevision") == MODEL_REVISION
                and saved.get("size") == stat.st_size
                and saved.get("mtimeNs") == stat.st_mtime_ns
            ):
                return True
        except Exception:
            pass
    if sha256_file(path) != MODEL_SHA256:
        return False
    if marker is not None:
        atomic_json(
            marker,
            {
                "modelRevision": MODEL_REVISION,
                "modelSha256": MODEL_SHA256,
                "size": stat.st_size,
                "mtimeNs": stat.st_mtime_ns,
            },
        )
    return True


def get_session(data_dir: Path):
    import onnxruntime as ort

    path = model_path(data_dir)
    stat = path.stat()
    key = (str(path), stat.st_size, stat.st_mtime_ns)
    cached = _SESSION_CACHE.get(key)
    if cached is not None:
        return cached
    options = ort.SessionOptions()
    options.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
    session = ort.InferenceSession(
        str(path), sess_options=options, providers=["CPUExecutionProvider"]
    )
    _SESSION_CACHE.clear()
    _SESSION_CACHE[key] = session
    return session


def system_ready() -> bool:
    try:
        import numpy, onnxruntime, PIL
    except Exception:
        return False
    return True


def runtime_ready(data_dir: Path) -> bool:
    if system_ready():
        return True
    python = runtime_python(data_dir)
    if not python.is_file():
        return False
    result = subprocess.run(
        [str(python), "-c", "import numpy, onnxruntime, PIL"],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )
    return result.returncode == 0


def emit(value: dict[str, object]) -> None:
    print(json.dumps(value, separators=(",", ":"), sort_keys=True), flush=True)


def download_model(destination: Path) -> None:
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = destination.with_suffix(".onnx.part")
    temporary.unlink(missing_ok=True)
    request = urllib.request.Request(MODEL_URL, headers={"User-Agent": "Noctalia-Empty-Area-Clock/1.0"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response, temporary.open("wb") as stream:
            while chunk := response.read(1024 * 1024):
                stream.write(chunk)
        if temporary.stat().st_size != MODEL_SIZE:
            raise RuntimeError(f"model size mismatch: expected {MODEL_SIZE} bytes, received {temporary.stat().st_size}")
        checksum = sha256_file(temporary)
        if checksum != MODEL_SHA256:
            raise RuntimeError(f"model checksum mismatch: expected {MODEL_SHA256}, received {checksum}")
        os.replace(temporary, destination)
    finally:
        temporary.unlink(missing_ok=True)


def setup(data_dir: Path) -> None:
    operation_path = data_dir / "setup-operation.json"
    atomic_json(operation_path, {"state": "running", "startedAt": int(time.time()), "modelSize": MODEL_SIZE})
    if sys.version_info < PYTHON_MIN:
        raise RuntimeError(f"Python {PYTHON_MIN[0]}.{PYTHON_MIN[1]} or newer is required")
    runtime_dir = data_dir / "runtime"
    venv = runtime_dir / ".venv"
    runtime_dir.mkdir(parents=True, exist_ok=True)
    if not runtime_ready(data_dir):
        subprocess.run(
            [sys.executable, "-m", "venv", "--clear", str(venv)],
            stdin=subprocess.DEVNULL,
            check=True,
        )
        subprocess.run(
            [
                str(runtime_python(data_dir)),
                "-m",
                "pip",
                "install",
                "--disable-pip-version-check",
                "--no-input",
                "--no-user",
                "--only-binary=:all:",
                *PACKAGES,
            ],
            stdin=subprocess.DEVNULL,
            check=True,
        )
    if not verify_model(model_path(data_dir), data_dir):
        download_model(model_path(data_dir))
    if not runtime_ready(data_dir) or not verify_model(model_path(data_dir), data_dir):
        raise RuntimeError("setup validation failed")
    status_value = {
        "ready": True,
        "modelRevision": MODEL_REVISION,
        "modelSha256": MODEL_SHA256,
        "modelSize": MODEL_SIZE,
        "packages": list(PACKAGES),
    }
    atomic_json(data_dir / "setup.json", status_value)
    atomic_json(
        operation_path,
        {
            "state": "ready",
            "finishedAt": int(time.time()),
            "modelRevision": MODEL_REVISION,
            "modelSize": MODEL_SIZE,
        },
    )
    emit(status_value)


def status(data_dir: Path) -> None:
    model = model_path(data_dir)
    runtime_ok = runtime_ready(data_dir)
    model_ok = verify_model(model, data_dir)
    emit(
        {
            "ready": runtime_ok and model_ok,
            "runtimeReady": runtime_ok,
            "modelReady": model_ok,
            "modelRevision": MODEL_REVISION,
            "modelSize": MODEL_SIZE,
        }
    )


def prune(directory: Path, maximum: int) -> None:
    if not directory.is_dir():
        return
    files = sorted(
        (path for path in directory.iterdir() if path.is_file()),
        key=lambda path: path.stat().st_mtime_ns,
        reverse=True,
    )
    for path in files[maximum:]:
        path.unlink(missing_ok=True)


def load_mask(
    data_dir: Path, wallpaper: Path, wallpaper_hash: str | None = None
) -> tuple["object", bool]:
    wallpaper_hash = wallpaper_hash or sha256_file(wallpaper)
    cache_key = f"{wallpaper_hash}-{MODEL_SHA256[:16]}-s{DEPTH_PIPELINE_VERSION}-i{INPUT_SIZE}"
    mask_dir = data_dir / "cache" / "saliency"
    mask_dir.mkdir(parents=True, exist_ok=True)
    mask_file = mask_dir / f"{cache_key}.npy"
    if mask_file.is_file():
        try:
            import numpy as np

            mask = np.load(mask_file, allow_pickle=False)
            if mask.ndim == 2 and mask.size > 0:
                return np.asarray(mask, dtype=np.float32), True
        except Exception:
            pass
        mask_file.unlink(missing_ok=True)

    import numpy as np
    from PIL import Image

    if not verify_model(model_path(data_dir), data_dir):
        raise RuntimeError("model is missing or failed checksum validation; run setup again")
    with Image.open(wallpaper) as source:
        source_rgb = source.convert("RGB")
        if source_rgb.size[0] <= 0 or source_rgb.size[1] <= 0:
            raise RuntimeError("wallpaper has invalid dimensions")
        # ISNet-Anime takes a square 1024x1024 tensor; stretching and resizing
        # the mask back to the placement grid preserves image coordinates.
        resized = source_rgb.resize((INPUT_SIZE, INPUT_SIZE), Image.Resampling.LANCZOS)
        # ISNet-Anime preprocessing per snipbg: divide by the image maximum,
        # subtract 0.5, std=1.0 (not ImageNet normalization).
        pixels = np.asarray(resized, dtype=np.float32)
        peak = float(pixels.max())
        pixels = pixels / np.float32(peak) if peak > 0.0 else np.zeros_like(pixels)
        pixels = pixels - np.float32(0.5)
        tensor = np.ascontiguousarray(np.transpose(pixels, (2, 0, 1))[None, ...], dtype=np.float32)
        session = get_session(data_dir)
        input_name = session.get_inputs()[0].name
        prediction = session.run(None, {input_name: tensor})[0]
        mask = np.asarray(prediction, dtype=np.float32).squeeze()
        if mask.ndim != 2 or tuple(mask.shape) != (INPUT_SIZE, INPUT_SIZE):
            raise RuntimeError(
                f"unexpected model output shape: {getattr(mask, 'shape', None)}; expected {(INPUT_SIZE, INPUT_SIZE)}"
            )
        if not np.isfinite(mask).all():
            raise RuntimeError("model returned a non-finite saliency mask")
        # IS-Net exports emit an activated map; snipbg rescales it to the full
        # 0..1 range before resizing to the placement grid.
        low = float(mask.min())
        high = float(mask.max())
        mask = (mask - low) / (high - low) if high > low else np.zeros_like(mask)
        mask = np.clip(mask, 0.0, 1.0)
        # The model input was stretched to a square; restore the wallpaper's
        # true aspect ratio so crop/fit sampling maps back to image coordinates.
        source_w, source_h = source_rgb.size
        scale = INPUT_SIZE / max(source_w, source_h)
        mask_w = max(1, round(source_w * scale))
        mask_h = max(1, round(source_h * scale))
        mask = np.asarray(
            Image.fromarray(mask, mode="F").resize((mask_w, mask_h), Image.Resampling.BILINEAR),
            dtype=np.float32,
        )
        with tempfile.NamedTemporaryFile("wb", dir=mask_dir, delete=False) as stream:
            np.save(stream, mask, allow_pickle=False)
            temporary_mask = Path(stream.name)
        os.replace(temporary_mask, mask_file)
    prune(mask_dir, DEPTH_CACHE_KEEP)
    return mask, False


def resize_depth_sample(depth, width: int, height: int, fill_mode: str):
    import numpy as np
    from PIL import Image

    dh, dw = depth.shape
    if fill_mode == "stretch":
        image = Image.fromarray(depth.astype(np.float32), mode="F").resize(
            (width, height), Image.Resampling.BICUBIC
        )
        return np.clip(np.asarray(image, dtype=np.float32), 0.0, 1.0)
    if fill_mode == "fit":
        scale = min(width / dw, height / dh)
        new_w = max(1, min(width, round(dw * scale)))
        new_h = max(1, min(height, round(dh * scale)))
        image = Image.fromarray(depth.astype(np.float32), mode="F").resize(
            (new_w, new_h), Image.Resampling.BICUBIC
        )
        out = np.zeros((height, width), dtype=np.float32)
        offset_x = (width - new_w) // 2
        offset_y = (height - new_h) // 2
        out[offset_y : offset_y + new_h, offset_x : offset_x + new_w] = np.clip(
            np.asarray(image, dtype=np.float32), 0.0, 1.0
        )
        return out

    # crop: center-crop the depth map to the output aspect ratio, then resize.
    target_aspect = width / height
    current_aspect = dw / dh
    if current_aspect > target_aspect:
        crop_w = max(1, round(dh * target_aspect))
        crop_h = dh
        left = (dw - crop_w) // 2
        top = 0
    else:
        crop_w = dw
        crop_h = max(1, round(dw / target_aspect))
        left = 0
        top = (dh - crop_h) // 2
    cropped = depth[top : top + crop_h, left : left + crop_w]
    image = Image.fromarray(cropped.astype(np.float32), mode="F").resize(
        (width, height), Image.Resampling.BICUBIC
    )
    return np.clip(np.asarray(image, dtype=np.float32), 0.0, 1.0)


def sample_grid(
    data_dir: Path,
    wallpaper: Path,
    width: int,
    height: int,
    fill_mode: str,
    wallpaper_hash: str | None = None,
) -> tuple[bytes, bool]:
    import numpy as np

    if not wallpaper.is_file():
        raise RuntimeError("wallpaper is missing or unreadable")
    if width <= 0 or height <= 0:
        raise RuntimeError("sample size must be positive")
    if fill_mode not in ("crop", "fit", "stretch"):
        fill_mode = "crop"
    mask, cache_hit = load_mask(data_dir, wallpaper, wallpaper_hash)
    grid = resize_depth_sample(mask, width, height, fill_mode)
    raw = np.rint(np.clip(grid, 0.0, 1.0) * 255.0).astype(np.uint8)
    return raw.tobytes(), cache_hit


def sample(data_dir: Path, wallpaper: Path, width: int, height: int, fill_mode: str, output: Path) -> None:
    if fill_mode not in ("crop", "fit", "stretch"):
        fill_mode = "crop"
    started = time.monotonic()
    raw, cache_hit = sample_grid(data_dir, wallpaper, width, height, fill_mode)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("wb", dir=output.parent, delete=False) as stream:
        stream.write(raw)
        temporary = Path(stream.name)
    os.replace(temporary, output)
    emit(
        {
            "ok": True,
            "cacheHit": cache_hit,
            "height": height,
            "width": width,
            "fillMode": fill_mode,
            "output": str(output),
            "wallpaperPath": str(wallpaper),
            "elapsedMs": round((time.monotonic() - started) * 1000),
        }
    )


def analyze_placement(
    rgb_path: Path,
    depth_path: Path | None,
    cols: int,
    rows: int,
    out_width: int,
    out_height: int,
    ui_scale: float,
    clock_size: int,
    margin: int,
    frac_w: float,
    frac_h: float,
    subject_weight: float,
    dark_weight: float = 0.0,
) -> dict[str, object]:
    """Find the calmest clock-sized rectangle using stdlib only.

    Scoring: normalized gradient energy + saliency/subject avoidance +
    optional darkness preference. When any candidate window has zero subject
    cells (mask < threshold) the search picks among those clean windows only;
    otherwise it falls back to the soft score. The --depth argument now carries
    an ISNet-Anime saliency mask; JSON field names stay API-compatible.
    """
    if cols <= 0 or rows <= 0:
        raise RuntimeError("analyze grid must be positive")
    raw = rgb_path.read_bytes()
    count = cols * rows
    if len(raw) < count * 3:
        raise RuntimeError(f"RGB sample too short: expected {count * 3} bytes, got {len(raw)}")

    lum = [0.0] * count
    offset = 0
    for index in range(count):
        lum[index] = (
            0.2126 * raw[offset]
            + 0.7152 * raw[offset + 1]
            + 0.0722 * raw[offset + 2]
        )
        offset += 3

    energy = [0.0] * count
    energy_total = 0.0
    for y in range(rows):
        row = y * cols
        for x in range(cols):
            index = row + x
            dx = abs(lum[index] - lum[index - 1]) if x > 0 else 0.0
            dy = abs(lum[index] - lum[index - cols]) if y > 0 else 0.0
            value = dx + dy
            energy[index] = value
            energy_total += value
    energy_scale = max(energy_total / max(1, count), 1.0)

    mask_values = None
    subject_values = None
    effective_subject_weight = subject_weight
    if depth_path is not None and depth_path.is_file() and subject_weight > 0:
        depth_raw = depth_path.read_bytes()
        if len(depth_raw) >= count:
            mask_values = [depth_raw[i] / 255.0 for i in range(count)]
            subject_values = [1.0 if value >= SUBJECT_DEPTH_THRESHOLD else 0.0 for value in mask_values]
            coverage = sum(subject_values) / count
            if coverage > 0.7:
                # If the mask marks most of the frame as foreground it is no
                # longer discriminating background from subject (e.g. busy
                # close-ups); smoothly fall back toward smoothness/darkness.
                confidence = max(0.25, (1.0 - coverage) / 0.3)
                effective_subject_weight = subject_weight * confidence

    if frac_w > 0:
        win_w = math.floor(cols * frac_w / 100 + 0.5)
    elif out_width > 0:
        win_w = math.floor(cols * (clock_size * ui_scale / out_width) + 0.5)
    else:
        win_w = math.floor(cols * 0.2 + 0.5)
    if frac_h > 0:
        win_h = math.floor(rows * frac_h / 100 + 0.5)
    elif out_height > 0:
        win_h = math.floor(rows * (clock_size * ui_scale / out_height) + 0.5)
    else:
        win_h = math.floor(rows * 0.3 + 0.5)
    win_w = max(1, min(cols, win_w))
    win_h = max(1, min(rows, win_h))

    if out_width > 0:
        pad_x = math.floor(cols * min(0.25, margin / out_width) + 0.5)
    else:
        pad_x = 0
    if out_height > 0:
        pad_y = math.floor(rows * min(0.25, margin / out_height) + 0.5)
    else:
        pad_y = 0
    x_min, y_min = 1 + pad_x, 1 + pad_y
    x_max, y_max = cols - win_w + 1 - pad_x, rows - win_h + 1 - pad_y
    if x_min > x_max:
        x_min, x_max = 1, cols - win_w + 1
    if y_min > y_max:
        y_min, y_max = 1, rows - win_h + 1

    def build_integral(values: list[float]) -> tuple[list[float], int]:
        stride = cols + 1
        prefix = [0.0] * ((rows + 1) * stride)
        for y in range(1, rows + 1):
            row_sum = 0.0
            row_base = y * stride
            prev_base = (y - 1) * stride
            e_base = (y - 1) * cols
            for x in range(1, cols + 1):
                row_sum += values[e_base + x - 1]
                prefix[row_base + x] = prefix[prev_base + x] + row_sum
        return prefix, stride

    def rect_sum(prefix: list[float], stride: int, x1: int, y1: int, x2: int, y2: int) -> float:
        return (
            prefix[y2 * stride + x2]
            - prefix[(y1 - 1) * stride + x2]
            - prefix[y2 * stride + (x1 - 1)]
            + prefix[(y1 - 1) * stride + (x1 - 1)]
        )

    energy_prefix, energy_stride = build_integral(energy)
    lum_prefix, lum_stride = build_integral(lum)
    depth_prefix = None
    depth_stride = 0
    subject_prefix = None
    subject_stride = 0
    if mask_values is not None and effective_subject_weight > 0:
        depth_prefix, depth_stride = build_integral(mask_values)
        if subject_values is not None:
            subject_prefix, subject_stride = build_integral(subject_values)

    area = win_w * win_h
    best_score = None
    best_energy = 0.0
    best_depth = 0.0
    best_subject = 0.0
    best_x, best_y = x_min, y_min
    # Prefer windows whose entire clock-sized rectangle has zero saliency
    # foreground cells. Only if no clean window exists fall back to the soft
    # subject penalty, so busy close-ups still get a sensible answer.
    clean_score = None
    clean_energy = 0.0
    clean_depth = 0.0
    clean_x, clean_y = x_min, y_min
    for y0 in range(y_min, y_max + 1):
        bottom = y0 + win_h - 1
        for x0 in range(x_min, x_max + 1):
            right = x0 + win_w - 1
            energy_mean = rect_sum(energy_prefix, energy_stride, x0, y0, right, bottom) / area
            lum_mean = rect_sum(lum_prefix, lum_stride, x0, y0, right, bottom) / area
            score = energy_mean / energy_scale + dark_weight * (lum_mean / 255.0)
            depth_mean = 0.0
            subject_mean = 0.0
            if depth_prefix is not None:
                depth_mean = rect_sum(depth_prefix, depth_stride, x0, y0, right, bottom) / area
                if subject_prefix is not None:
                    subject_mean = rect_sum(subject_prefix, subject_stride, x0, y0, right, bottom) / area
                score = score + effective_subject_weight * (depth_mean + subject_mean)
            if best_score is None or score < best_score:
                best_score = score
                best_energy = energy_mean
                best_depth = depth_mean
                best_subject = subject_mean
                best_x, best_y = x0, y0
            if subject_prefix is not None and subject_mean == 0.0:
                if clean_score is None or score < clean_score:
                    clean_score = score
                    clean_energy = energy_mean
                    clean_depth = depth_mean
                    clean_x, clean_y = x0, y0
    if clean_score is not None:
        best_score = clean_score
        best_energy = clean_energy
        best_depth = clean_depth
        best_subject = 0.0
        best_x, best_y = clean_x, clean_y

    return {
        "ok": True,
        "x": ((best_x - 1) + win_w / 2) / cols,
        "y": ((best_y - 1) + win_h / 2) / rows,
        "w": win_w / cols,
        "h": win_h / rows,
        "score": best_score or 0.0,
        "energy": best_energy,
        "depth": best_depth,
        "subject": best_subject,
        "usedDepth": depth_prefix is not None,
    }


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--data-dir", required=True, type=Path)
    subparsers = parser.add_subparsers(dest="command", required=True)
    subparsers.add_parser("setup")
    subparsers.add_parser("status")
    sample_parser = subparsers.add_parser("sample")
    sample_parser.add_argument("--wallpaper", required=True, type=Path)
    sample_parser.add_argument("--width", required=True, type=int)
    sample_parser.add_argument("--height", required=True, type=int)
    sample_parser.add_argument("--fill-mode", default="crop")
    sample_parser.add_argument("--output", required=True, type=Path)
    analyze_parser = subparsers.add_parser("analyze")
    analyze_parser.add_argument("--rgb", required=True, type=Path)
    analyze_parser.add_argument("--depth", type=Path, default=None)
    analyze_parser.add_argument("--cols", required=True, type=int)
    analyze_parser.add_argument("--rows", required=True, type=int)
    analyze_parser.add_argument("--out-width", type=int, default=0)
    analyze_parser.add_argument("--out-height", type=int, default=0)
    analyze_parser.add_argument("--ui-scale", type=float, default=1.0)
    analyze_parser.add_argument("--clock-size", type=int, default=230)
    analyze_parser.add_argument("--margin", type=int, default=80)
    analyze_parser.add_argument("--frac-w", type=float, default=0.0)
    analyze_parser.add_argument("--frac-h", type=float, default=0.0)
    analyze_parser.add_argument("--weight", type=float, default=0.0)
    analyze_parser.add_argument("--dark-weight", type=float, default=0.0)
    hash_parser = subparsers.add_parser("hash")
    hash_parser.add_argument("--file", required=True, type=Path)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    data_dir = args.data_dir.expanduser().resolve()
    venv_python = runtime_python(data_dir)
    if args.command == "sample" and venv_python.is_file():
        # Compare the executable paths as invoked: venv `bin/python` is a
        # symlink to the base interpreter, so resolving both paths would
        # wrongly report the system Python as the venv Python.
        if Path(os.path.abspath(sys.executable)) != Path(os.path.abspath(venv_python)):
            os.execv(str(venv_python), [str(venv_python), *sys.argv])
    try:
        if args.command == "setup":
            setup(data_dir)
        elif args.command == "status":
            status(data_dir)
        elif args.command == "sample":
            sample(
                data_dir,
                args.wallpaper.expanduser(),
                args.width,
                args.height,
                args.fill_mode,
                args.output.expanduser(),
            )
        elif args.command == "analyze":
            emit(
                analyze_placement(
                    args.rgb.expanduser(),
                    args.depth.expanduser() if args.depth is not None else None,
                    args.cols,
                    args.rows,
                    args.out_width,
                    args.out_height,
                    args.ui_scale,
                    args.clock_size,
                    args.margin,
                    args.frac_w,
                    args.frac_h,
                    args.weight,
                    args.dark_weight,
                )
            )
        elif args.command == "hash":
            wallpaper = args.file.expanduser()
            if not wallpaper.is_file():
                raise RuntimeError(f"file is missing or unreadable: {wallpaper}")
            emit({"ok": True, "hash": sha256_file(wallpaper), "size": wallpaper.stat().st_size})
        return 0
    except Exception as error:  # Keep the Luau-facing failure one line and actionable.
        if args.command == "setup":
            atomic_json(
                data_dir / "setup-operation.json",
                {"state": "error", "finishedAt": int(time.time()), "message": str(error)},
            )
        print(str(error), file=sys.stderr, flush=True)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
