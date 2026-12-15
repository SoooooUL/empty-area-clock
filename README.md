# Cookie Clock（自动寻空区）

> 自用插件（`icesheep/empty-area-clock`）：Cookie Clock 外观 + End-4 风格 least-busy 定位，并参考官方 `noctalia/wallpaper_depth` 用 **Depth Anything V2 Small** 单目深度模型识别前景主体。服务把每个输出的壁纸采样为小图，算亮度梯度能量积分图，再叠加归一化深度图的近景惩罚项，用时钟大小的窗口滑遍全屏，挑综合得分最低的矩形中心作为时钟位置；时钟画在全屏点击穿透的 `[[layer]]` 上。换壁纸、改分辨率、改时钟尺寸、主体避让权重或定位参数时重新分析。

## Plugin

| Field | Value |
| --- | --- |
| ID | `icesheep/empty-area-clock` |
| Entries | Service: `service`; layer: `clock` |

## Requirements

自动定位需要 **ImageMagick**（`magick` 或 `convert`）或 **ffmpeg** 之一，用来在壁纸变化时把壁纸缩成小尺寸 RGB 采样帧。定位评分默认交给 **`python3`** 运行 `depth_helper.py analyze`（纯标准库，不需要 numpy/onnxruntime/venv），这样 Luau 异步回调只解析一小段 JSON，不会超过 Noctalia 的 25 ms 回调 CPU 预算；频繁换壁纸也不会因回调超时卡住或被自动禁用。`python3` 不可用时会退回内置 Lua 计算。RGB 采样工具缺失或采样失败时，时钟居中显示，不影响外观。

**避开主体（可选，默认开启）**额外需要 `python3`（带 `venv`/`pip`）。首次使用时服务会自动创建隔离虚拟环境并安装 `numpy`/`onnxruntime`/`Pillow`，再从 Hugging Face 下载约 99 MB 的 [Depth Anything V2 Small](https://huggingface.co/onnx-community/depth-anything-v2-small) ONNX 模型（Apache-2.0）到插件数据目录。安装完成后每张壁纸的深度结果会缓存复用。离线模式或关闭 `auto_setup_depth` 时不会下载，只使用纯梯度定位；模型未就绪期间也会回退纯梯度定位。

## Usage

1. 把本目录放到 Noctalia 本地插件目录（例如 `~/.local/share/noctalia/plugins/empty-area-clock`），或作为 `path` 插件源加入（本机已加入 `my-plugins` 路径源；新增插件后刷新插件列表）。
2. 在 Settings → Plugins 启用 **Cookie Clock（自动寻空区）**。它是一个 layer 条目，启用后直接出现在桌面上，不需要再添加 desktop widget。
3. 首次启用后如果深度模型尚未安装，会弹出通知并在后台下载（约 99 MB）；下载期间时钟仍可用，完成后会自动重新分析并移到没有主体的背景区域。
4. 换壁纸、插拔显示器或调整设置后，服务会自动重新分析并在片刻内把时钟移到新的位置。

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `enabled` | `bool` | `true` | 显示/隐藏时钟图层；关闭时同时清除定位结果。 |
| `clock_size` | `int` | `230` | 时钟直径（逻辑像素，80–800）。滑窗大小默认跟随它。 |
| `placement_margin` | `int` | `80` | 定位窗口离屏幕边缘的最小距离（像素，0–400）。 |
| `placement_window_width` | `int` | `0` | 滑窗宽度占输出宽度百分比（0–100）；0 表示按时钟尺寸自动计算。 |
| `placement_window_height` | `int` | `0` | 滑窗高度占输出高度百分比（0–100）；0 表示按时钟尺寸自动计算。 |
| `sample_columns` | `int` | `96` | 采样长边分辨率（16–192，8 的倍数）；短边按输出宽高比自动算。 |
| `avoid_subjects` | `bool` | `true` | 是否用深度图惩罚前景主体；关闭后只用梯度能量。 |
| `subject_weight` | `int` | `150` | 前景深度惩罚权重（0–300）。0 等于关闭深度项，150 为默认，300 非常严格。 |
| `auto_setup_depth` | `bool` | `true` | 模型未安装时是否自动创建 venv 并下载约 99 MB 模型；关闭后保持离线纯梯度定位。 |
| `sides` | `int` | `9` | 曲奇边数（3–20）。 |
| `showSeconds` | `bool` | `true` | 显示秒针/秒点。 |
| `dialStyle` | `select` | `dots` | 刻度样式：`dots` / `numbers` / `full` / `none`。 |
| `hourHandStyle` | `select` | `classic` | 时针样式：`fill` / `classic` / `hide`。 |
| `minuteHandStyle` | `select` | `medium` | 分针样式：`bold` / `medium` / `thin` / `hide`。 |
| `secondHandStyle` | `select` | `line` | 秒针样式：`dot` / `line` / `hide`。 |
| `dateStyle` | `select` | `bubble` | 日期徽标：`bubble` / `rect` / `hide`。 |

## Notes

- **评分算法**：壁纸先按输出宽高比采样（默认 `crop` 居中裁剪；读取 shell 的 `wallpaper.fill_mode`，支持 `crop` / `fit` / `stretch`，`center` / `repeat` / `span` 暂按 `crop` 近似）。转亮度后算 `|dx| + |dy|` 梯度能量并建积分图；深度模型输出归一化相对深度 `d`（0 = 最远背景，1 = 最近主体），对齐到同一采样网格后也建积分图。窗口综合得分：
  `score = mean(energy) / mean(energy_all) + (subject_weight / 100) * (mean(depth) + foreground_fraction)`
  其中 `foreground_fraction` 是窗口内 `depth >= 0.3`（对应官方 `wallpaper_depth` 默认阈值 30%）的格子占比；在所有满足边缘留白的窗口位置里取最小值。皮肤/衣服内部梯度低但深度接近 1，会被深度项推开；背景天空/远景 `d` 接近 0。深度不可用时退化为原来的 `mean(energy)` 最小。
- **深度模型**：`depth_helper.py` 改编自 Noctalia 官方 `wallpaper_depth` 插件（MIT），使用相同的 Depth Anything V2 Small ONNX 模型（固定 revision 与 SHA-256 校验）、`518` 输入长边和 `14` patch 尺寸。模型推理按壁纸原始宽高比运行，结果按 `fill_mode` 镜像到与 RGB 相同的采样网格；每张壁纸按内容 SHA-256 缓存在 `<pluginDataDir>/cache/depth/`，最多保留 16 份。
- **安装与回退**：首次自动在 `<pluginDataDir>/runtime/.venv` 建 venv 并 `pip install numpy onnxruntime Pillow`。安装进度写在 `<pluginDataDir>/setup-operation.json`；成功后服务会重新跑一次 `status` 验证并自动重新定位所有输出。`shell.offline_mode` 为真、缺少 `python3`、或关闭 `auto_setup_depth` 时跳过安装，继续纯梯度定位。模型/依赖如果损坏，该壁纸会回退纯梯度并在日志里记录原因。
- **位置缓存（按内容哈希）**：壁纸条目以壁纸文件内容的 SHA-256 标识，存放在 `<pluginDataDir>/cache/placements/<sha256>.json`，每个文件内按 `算法版本|输出宽|输出高|时钟尺寸|留白|滑窗宽%|滑窗高%|采样列数|ui_scale|fill_mode|subject_weight|深度标记` 保存不同布局变体的归一化锚点。同名不同图、改名/移动壁纸都不会串位置，也能直接复用缓存。服务在壁纸切换时后台调用 `depth_helper.py hash`（或 `sha256sum`）计算当前内容哈希后查对应缓存文件，不再加载整张缓存表；只有缓存中没有对应变体、参数变化或新壁纸时才重新采样/分析。旧的 `placement-cache.json` 不再读取，升级后首次会自动重算或可先用下方脚本预计算。
- **批量预计算脚本**：`python3 precompute.py` 会自动读取 Noctalia 设置里的壁纸目录（默认递归子目录）、当前插件参数和输出分辨率（优先 `niri msg outputs` / `hyprctl monitors -j`，可用 `--width`/`--height`/`--size WxH` 覆盖），对目录内所有支持的图片/视频壁纸批量计算位置并写入同一套哈希缓存。脚本按 `cache/hashes.json`（`路径|大小:修改时间(ms)`）记录文件内容哈希：未修改文件不重复读盘哈希，已有相同内容+变体的壁纸直接跳过，重复图片自动去重，改名后的文件会命中旧内容哈希。支持 `--dry-run`（只看会算哪些）、`--force`（强制重算）、`--no-depth`（纯梯度预计算）、`--dir`（目录/可重复）、`--settings`、`--data-dir`、`--fill-mode`、`--ui-scale`、`--no-recursive`。深度模式需插件数据目录里模型/运行时已就绪（脚本会调用 `status` 检测）；未就绪时只预计算纯梯度变体。示例（自用源插件目录）：`python3 "/home/ice_sheep/Projects/noctalia自用源/empty-area-clock/precompute.py"`。
- **切换动画**：服务每 100 ms 检测壁纸变化，时钟每 50 ms 读取新锚点并启用 layer 的逐帧 tick 做移动缓动（`clock.luau` 的 `onFrameTick`）。如果新壁纸的位置已缓存，锚点带 `motion="sync"`、`switchAt` 和 `durationMs`，时钟按 shell 的 `wallpaper.transition_duration` 剩余时长做 ease-in-out 移动，与壁纸切换动画同时开始/结束；如果壁纸没有缓存位置，服务分析完成后会等到 `switchAt + transition_duration`（壁纸切换动画结束）才发布 `motion="after"` 锚点，时钟再用约 450 ms 的 ease-out 移动过去。动画结束后自动关闭逐帧 tick，不常驻占用 CPU；检测到新的位置变化时会从当前插值位置平滑接续。
- **多显示器**：每个 connector 单独分析并发布 `clock_anchors[connector]`；每个输出的 layer 实例读自己的锚点。显示器被移除时对应条目会被清理。
- **刷新时机**：服务每 100 ms 检查壁纸路径、输出尺寸、缩放和设置；仅签名变化（壁纸、几何、时钟尺寸、留白、滑窗比例、采样列数、`accessibility.ui_scale`、填充模式、`subject_weight`、深度是否可用）时重新采样。时钟每 50 ms 检查秒数/锚点/样式变化，仅在变化时重绘；移动动画期间由逐帧 tick 驱动。
- **进程**：每次需要采样时启动一次短命的 `magick` / `convert` / `ffmpeg`；随后启动一次短命的 `python3 depth_helper.py analyze` 计算定位锚点；启用主体避让时再启动一次短命的 `python3 depth_helper.py sample`（首次会在后台另起 `setup` 进程），无常驻进程。所有异步回调返回前只做签名检查和 JSON 解析；快速连续换壁纸时旧任务结果按签名丢弃，只有分析成功后才写入 `analyzedKey` 并更新锚点，避免停在旧位置。
- **回退**：没有 RGB 采样工具、采样失败或壁纸路径为空时，锚点被清空，时钟回到屏幕中央，不会停留在旧壁纸的位置。深度采样失败时保留纯梯度定位结果。
- **局限**：深度模型是相对深度估计，不保证在所有插画/照片上完美分割；可通过 `subject_weight` 调整严格程度，0 关闭。滑窗大小默认等于时钟占屏尺寸，想更严格避开主体可调大 `placement_window_width` / `placement_window_height`。视频壁纸由 ffmpeg 取第一帧分析。
- **配色**：表盘 SVG 沿用 Cookie Clock 的深色曲奇底，指针与日期气泡使用当前 Noctalia 配色角色（`primary` / `tertiary` / `secondary` 等），跟随主题切换。

## 借鉴来源、许可证与 AI 声明

- **时钟外观与渲染**：`faces/*.svg`、`thumbnail.webp` 与曲奇时钟绘制逻辑改编自 [imkruma/cookie-clock](https://github.com/noctalia-dev/community-plugins/tree/main/cookie-clock)（GPL-3.0-or-later；原作者 elrondforwin，包含 end-4's Illogical Impulse 的工作）。
- **深度模型接入**：`depth_helper.py` 改编自 Noctalia 官方 [wallpaper_depth](https://github.com/noctalia-dev/official-plugins/tree/main/wallpaper_depth)（MIT）；运行期下载的 Depth Anything V2 Small 模型为 Apache-2.0，不随仓库分发。
- **空白区定位思路**：参考 [alitura/desktop-lyrics](https://github.com/noctalia-dev/community-plugins/tree/main/desktop-lyrics)（MIT）、本地分支 `icesheep/desktop-lyrics-fixed` 与 [end-4/dots-hyprland](https://github.com/end-4/dots-hyprland) 的 least-busy 概念；本插件的梯度积分/滑窗/深度评分实现独立编写。
- **AI 编写声明**：本插件主要代码、文档与测试由 AI 编程助手（`opencode-go/deepseek-v4.1-flash`，通过 `omp`，2026-12-15）在用户需求与反馈下编写；详见 [AI_DISCLOSURE.md](AI_DISCLOSURE.md)。
- **完整清单**：逐项借鉴内容、许可证义务与第三方声明见 [CREDITS.md](CREDITS.md) 和 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

本插件整体按 **GPL-3.0-or-later** 发布；详见同目录 `LICENSE`。
