# empty-area-clock — Noctalia plugin source

Noctalia v5 第三方插件源。插件本体位于 [`empty-area-clock/`](empty-area-clock/)，完整使用说明、设置项和借鉴/AI 声明见 [插件 README](empty-area-clock/README.md)。

## 安装

```bash
noctalia msg plugins source add empty-area-clock git https://github.com/SoooooUL/empty-area-clock.git
noctalia msg plugins update empty-area-clock
noctalia msg plugins enable icesheep/empty-area-clock
```

然后在 **Settings → Plugins** 启用 **Cookie Clock（自动寻空区）**（ID：`icesheep/empty-area-clock`；上面的 `plugins enable` 命令也可以直接启用）。

要求与限制：

- 需要支持 **plugin API 52** 的 Noctalia（当前 `plugin_api = 52`；太旧的版本会标记为 `incompatible plugin API`）。
- 自动定位需要 `python3`（3.11+ 推荐，`precompute.py` 使用 `tomllib`）以及 **ImageMagick**（`magick` 或 `convert`）或 `ffmpeg` 之一。
- 首次启用后默认会创建隔离 venv（需要 `python3-venv`/pip）并从 PyPI/Hugging Face 下载运行依赖和约 176 MB 的 ISNet-Anime 模型；离线或模型未就绪时会退回梯度 + 暗部偏好定位，时钟仍可工作。
- “计算全部壁纸位置”扫描 Noctalia 设置中的壁纸目录（没有配置时回退 `~/Pictures/Wallpapers`）；壁纸在别处时可用 `python3 empty-area-clock/precompute.py --dir /path/to/wallpapers`。

## 许可与来源

插件整体按 GPL-3.0-or-later 发布；借鉴来源、许可证和 AI 编写声明见 [`empty-area-clock/CREDITS.md`](empty-area-clock/CREDITS.md)、[`empty-area-clock/AI_DISCLOSURE.md`](empty-area-clock/AI_DISCLOSURE.md) 和 [`empty-area-clock/THIRD_PARTY_NOTICES.md`](empty-area-clock/THIRD_PARTY_NOTICES.md)。
