# empty-area-clock — Noctalia plugin source

Noctalia v5 第三方插件源。插件本体位于 [`empty-area-clock/`](empty-area-clock/)，完整使用说明、设置项和借鉴/AI 声明见 [插件 README](empty-area-clock/README.md)。

插件使用 **ISNet-Anime** 动漫显著性模型寻找壁纸空白区域，实时定位由系统 Python 的 `numpy` / `onnxruntime` / `Pillow` 和手动安装的 ONNX 模型完成；插件不会创建 venv、运行 pip 或自动下载依赖/模型。

## 安装教程

### 1. 安装系统依赖

插件只使用系统 Python 包（`numpy`、`onnxruntime`、`Pillow`），以及 `ImageMagick`（`magick`/`convert`）或 `ffmpeg`。按发行版用包管理器安装：

| 发行版 / 包管理器 | 安装命令 |
| --- | --- |
| Arch Linux（pacman） | `sudo pacman -S python python-numpy python-onnxruntime-cpu python-pillow imagemagick ffmpeg` |
| Debian / Ubuntu（apt） | `sudo apt install python3 python3-numpy python3-pil python3-onnxruntime imagemagick ffmpeg` |
| Fedora（dnf） | `sudo dnf install python3 python3-numpy python3-pillow python3-onnxruntime ImageMagick ffmpeg` |
| openSUSE Tumbleweed（zypper） | `sudo zypper install python3 python3-numpy python3-Pillow python3-onnxruntime ImageMagick ffmpeg` |
| NixOS（nix） | 将 `(pkgs.python3.withPackages (ps: with ps; [ numpy onnxruntime pillow ]))` 与 `pkgs.imagemagick` 或 `pkgs.ffmpeg` 加入 `environment.systemPackages`（Home Manager 可用 `programs.noctalia.extraPackages`） |

说明：包名可能因发行版版本略有差异；Debian/Ubuntu 的 `python3-onnxruntime` 可能需要较新发行版，Fedora 的 `ffmpeg` 通常来自 RPM Fusion，openSUSE 的 Python 包可能带版本号（如 `python313-onnxruntime`）。其他发行版安装提供 `numpy`、`onnxruntime`、`Pillow` 模块的包以及 ImageMagick 或 ffmpeg 即可。需要 Python 3.11+（`precompute.py` 使用 `tomllib`）。

### 2. 手动放置 ISNet-Anime 模型

插件不下载模型。默认数据目录下需要存在：

```text
~/.local/state/noctalia/plugins/data/icesheep/empty-area-clock/models/isnet-anime-1024/isnet-anime.onnx
```

手动下载并校验：

```bash
PLUGIN_DATA="${XDG_STATE_HOME:-$HOME/.local/state}/noctalia/plugins/data/icesheep/empty-area-clock"
mkdir -p "$PLUGIN_DATA/models/isnet-anime-1024"
curl -L --fail -o "$PLUGIN_DATA/models/isnet-anime-1024/isnet-anime.onnx" \
  "https://huggingface.co/jellybox/isnet-anime/resolve/d0fd06423030a3afc0c91651b1f1c5983a112a81/isnet-anime_1024.onnx?download=true"
sha256sum "$PLUGIN_DATA/models/isnet-anime-1024/isnet-anime.onnx"
# 期望：f15622d853e8260172812b657053460e20806f04b9e05147d49af7bed31a6e99
```

模型约 176 MB，Apache-2.0，固定 SHA-256 校验，不随本仓库分发。

### 3. 安装并启用插件

```bash
noctalia msg plugins source add empty-area-clock git https://github.com/SoooooUL/empty-area-clock.git
noctalia msg plugins update empty-area-clock
noctalia msg plugins enable icesheep/empty-area-clock
```

然后在 **Settings → Plugins** 启用 **Cookie Clock（自动寻空区）**（ID：`icesheep/empty-area-clock`；上面的 `plugins enable` 命令也可以直接启用）。需要支持 **plugin API 52** 的 Noctalia（`plugin_api = 52`）。

也可以把 `empty-area-clock/` 子目录放到本地插件目录（例如 `~/.local/share/noctalia/plugins/empty-area-clock`），或把仓库根目录作为 `path` 源（`noctalia msg plugins source add empty-area-clock path /path/to/empty-area-clock`）。缺少依赖或模型时插件会回退为梯度 + 暗部偏好定位、时钟仍可工作；安装完成后重新加载插件即可生效。更多排错和用法见 [插件 README](empty-area-clock/README.md)。

“计算全部壁纸位置”扫描 Noctalia 设置中的壁纸目录（没有配置时回退 `~/Pictures/Wallpapers`）；壁纸在别处时可用 `python3 empty-area-clock/precompute.py --dir /path/to/wallpapers`。脚本同样使用系统 Python 依赖和手动放置的模型。

## 许可与来源

插件整体按 GPL-3.0-or-later 发布；借鉴来源、许可证和 AI 编写声明见 [`empty-area-clock/CREDITS.md`](empty-area-clock/CREDITS.md)、[`empty-area-clock/AI_DISCLOSURE.md`](empty-area-clock/AI_DISCLOSURE.md) 和 [`empty-area-clock/THIRD_PARTY_NOTICES.md`](empty-area-clock/THIRD_PARTY_NOTICES.md)。
