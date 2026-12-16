# Cookie Clock（自动寻空区）

> 在保留 Cookie Clock 外观、least-busy 滑窗、缓存和切换动画的基础上，使用 **ISNet-Anime 显著主体分割模型**（Apache-2.0，176 MB ONNX），并按“零主体硬约束 + 梯度能量 + 暗部偏好”评分：先用动漫分割掩码标出人物、翅膀和头发，在完全没有前景格子的窗口里优先选分数最低的位置；没有零主体窗口时才回退软惩罚（全图前景覆盖过高时自动衰减主体项）。这样对角色占满画面的插画也能把时钟放到真正空白的背景区域，而不是压在人物、翅膀或头发边缘。

## Plugin

| Field | Value |
| --- | --- |
| ID | `icesheep/empty-area-clock` |
| Entries | Service: `service`; layers: `clock`, `editor`; widget: `status`; panel: `panel`; legacy shortcut: `adjust` |

## Requirements

- Noctalia 需要支持 **plugin API 52**（`plugin.toml` 中 `plugin_api = 52`；太旧的版本会显示为 `incompatible plugin API` 且无法启用）。
- 自动定位需要 **ImageMagick**（`magick` 或 `convert`）或 **ffmpeg** 之一，用来在壁纸变化时把壁纸缩成小尺寸 RGB 采样帧；以及 **Python 3.11+**（`python3`）。定位评分由 `python3 depth_helper.py analyze` 完成，这样 Luau 异步回调只解析一小段 JSON，不会超过 Noctalia 的 25 ms 回调 CPU 预算。RGB 采样工具缺失或采样失败时，时钟居中显示，不影响外观。
- **避开主体（可选，默认开启）**需要系统 Python 能从包管理器安装的路径导入 `numpy`、`onnxruntime`、`Pillow`，以及手动放置到插件数据目录的 **ISNet-Anime ONNX 模型**（约 176 MB，Apache-2.0）：`<pluginDataDir>/models/isnet-anime-1024/isnet-anime.onnx`。插件**不会**创建 venv、运行 pip 或自动下载 Python 包/模型；依赖或模型未就绪时回退纯梯度 + 暗部偏好定位。模型需要匹配 SHA-256 `f15622d853e8260172812b657053460e20806f04b9e05147d49af7bed31a6e99`、大小 `176069933` 字节。

## 安装教程

### 1. 用系统包管理器安装依赖

插件只使用系统 Python 的 `numpy`、`onnxruntime`、`Pillow`，不会自己创建虚拟环境或执行 `pip`。从下面对应发行版的命令安装（包名可能因发行版版本不同而略有差异）：

| 发行版 / 包管理器 | 安装命令 |
| --- | --- |
| Arch Linux（pacman） | `sudo pacman -S python python-numpy python-onnxruntime-cpu python-pillow imagemagick ffmpeg` |
| Debian / Ubuntu（apt） | `sudo apt install python3 python3-numpy python3-pil python3-onnxruntime imagemagick ffmpeg` |
| Fedora（dnf） | `sudo dnf install python3 python3-numpy python3-pillow python3-onnxruntime ImageMagick ffmpeg` |
| openSUSE Tumbleweed（zypper） | `sudo zypper install python3 python3-numpy python3-Pillow python3-onnxruntime ImageMagick ffmpeg` |
| NixOS（nix） | 把 `(pkgs.python3.withPackages (ps: with ps; [ numpy onnxruntime pillow ]))` 和 `pkgs.imagemagick` 或 `pkgs.ffmpeg` 加入 `environment.systemPackages`（Home Manager 可用 `programs.noctalia.extraPackages`） |

说明：

- Debian/Ubuntu 的 `python3-onnxruntime` 可能需要较新的发行版或从发行版仓库中查找实际包名；Fedora 的 `ffmpeg` 通常需要启用 RPM Fusion；openSUSE 的实际 Python 包名可能带版本号（如 `python313-onnxruntime`）。
- 其他发行版：安装提供 Python 模块 `numpy`、`onnxruntime`、`Pillow` 的包，以及 `ImageMagick`（提供 `magick` 或 `convert`）或 `ffmpeg`。
- 不确定缺什么时，可以运行下面的状态命令，它会列出 `missingModules`：
  ```bash
  python3 empty-area-clock/depth_helper.py \
    --data-dir "${XDG_STATE_HOME:-$HOME/.local/state}/noctalia/plugins/data/icesheep/empty-area-clock" status
  ```
- 不要依赖插件自动安装依赖；如果系统 Python 不在 Noctalia 的 `PATH` 里（例如 NixOS/Home Manager），把对应 Python 环境加入 Noctalia 的启动环境或 `extraPackages`。

### 2. 手动放置 ISNet-Anime 模型

模型不随仓库分发，插件也不会自动下载。用 `curl`、`wget` 或本地文件复制把模型放到插件数据目录（默认路径如下；如果设置了 `XDG_STATE_HOME` 请相应调整）：

```bash
PLUGIN_DATA="${XDG_STATE_HOME:-$HOME/.local/state}/noctalia/plugins/data/icesheep/empty-area-clock"
mkdir -p "$PLUGIN_DATA/models/isnet-anime-1024"
curl -L --fail -o "$PLUGIN_DATA/models/isnet-anime-1024/isnet-anime.onnx" \
  "https://huggingface.co/jellybox/isnet-anime/resolve/d0fd06423030a3afc0c91651b1f1c5983a112a81/isnet-anime_1024.onnx?download=true"
sha256sum "$PLUGIN_DATA/models/isnet-anime-1024/isnet-anime.onnx"
# 期望：f15622d853e8260172812b657053460e20806f04b9e05147d49af7bed31a6e99
```

也可以使用发行版打包的本地模型文件（如果以后有对应包），只要把它放到上述路径即可。插件会校验文件大小和 SHA-256；未通过校验或模型缺失时不会加载模型，而是回退梯度 + 暗部偏好定位。

### 3. 安装并启用插件

1. **从本仓库作为 git 源安装**：
   ```bash
   noctalia msg plugins source add empty-area-clock git https://github.com/SoooooUL/empty-area-clock.git
   noctalia msg plugins update empty-area-clock
   noctalia msg plugins enable icesheep/empty-area-clock
   ```
   然后在 Settings → Plugins 启用 **Cookie Clock（自动寻空区）**（ID `icesheep/empty-area-clock`；上面的 `plugins enable` 命令也可以直接启用）。仓库根目录的 `catalog.toml` 指向插件子目录 `empty-area-clock/`。
   也可以把 `empty-area-clock/` 子目录放到本地插件目录（例如 `~/.local/share/noctalia/plugins/empty-area-clock`），或把仓库根目录作为 `path` 源（`noctalia msg plugins source add empty-area-clock path /path/to/empty-area-clock`；Noctalia 会扫描其下的 `empty-area-clock/` 子目录）。
2. 启用后它是一个 layer 条目，直接出现在桌面上，不需要再添加 desktop widget。
3. 插件启动时会检查系统 Python 依赖和模型文件；都就绪后自动重新分析并移到没有主体的背景区域。缺少依赖或模型时会记录日志并回退到梯度 + 暗部偏好定位，安装好依赖/模型后重新加载插件（或切换一次 `avoid_subjects` 设置）即可。
4. 换壁纸、插拔显示器或调整设置后，服务会自动重新分析并在片刻内把时钟移到新的位置。

### 手动调整位置 / 恢复自动

- **在桌面编辑器里拖**：在 Settings → Control Center 把本插件的 **「调整时钟位置」** 快捷项加到控制中心，点一下会打开全屏编辑层（背景是当前壁纸，顶部工具栏有保存/恢复自动/取消）。鼠标按住时钟拖动（也可以在背景任意处点击后拖动）调整位置，点 **保存** 会把坐标按壁纸内容哈希写入 `<pluginDataDir>/manual-positions.json`，之后这张壁纸无论改名/移动都继续使用手动位置；点 **恢复自动** 会删除当前壁纸的手动条目，回到算法自动定位（有缓存直接用缓存，没有则重新分析）。
- **命令打开编辑器**：`noctalia msg plugin icesheep/empty-area-clock:service all edit`；关闭：`noctalia msg plugin icesheep/empty-area-clock:service all close`。
- **状态栏入口（推荐）**：在状态栏添加本插件的 **「时钟」** 小组件（Add widget → Cookie Clock / Clock）。点击后弹出控制面板，里面有两个选项：
  - **调整时钟位置**：打开全屏位置编辑器。
  - **计算全部壁纸位置**：后台运行 `precompute.py`（增量计算，跳过已有缓存），完成后弹出通知；按钮运行期间显示“正在计算壁纸位置…”。
- 命令行也可用 `noctalia msg plugin icesheep/empty-area-clock:service all precompute`。日志写入 `<pluginDataDir>/precompute.log`。
- 原控制中心快捷项 `adjust` 仍保留用于兼容已有配置。
- **命令行设置/清除**：
  ```bash
  python3 set_position.py --preset bottom-right      # 当前壁纸
  python3 set_position.py --wallpaper ~/Pictures/Wallpapers/a.jpg --x 0.10 --y 0.18
  python3 set_position.py --remove                   # 清除当前壁纸的手动位置
  python3 set_position.py --list
  ```
  `--preset` 有 `top-left` / `top-right` / `bottom-left` / `bottom-right` / `center`；直接改 `manual-positions.json` 也可以，服务检测文件变化后约 100 ms 内生效，不需要重启。
- 编辑器背景通过 `editor_stream.py` 的 Noctalia pixel-stream 伴生进程显示当前壁纸；另有一个顶层透明 pixel-stream 专门捕获鼠标拖拽（避免壁纸/时钟预览覆盖层挡住命中测试）。编辑器关闭后伴生进程会自动退出。

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `enabled` | `bool` | `true` | 显示/隐藏时钟图层；关闭时同时清除定位结果。 |
| `clock_size` | `int` | `230` | 时钟直径（逻辑像素，80–800）。滑窗大小默认跟随它。 |
| `clock_opacity` | `int` | `100` | 时钟整体不透明度百分比（0–100）。只影响绘制，不影响定位窗口。 |
| `placement_margin` | `int` | `80` | 定位窗口离屏幕边缘的最小距离（像素，0–400）。 |
| `placement_window_width` | `int` | `0` | 滑窗宽度占输出宽度百分比（0–100）；0 表示按时钟尺寸自动计算。 |
| `placement_window_height` | `int` | `0` | 滑窗高度占输出高度百分比（0–100）；0 表示按时钟尺寸自动计算。 |
| `sample_columns` | `int` | `96` | 采样长边分辨率（16–192，8 的倍数）；短边按输出宽高比自动算。 |
| `avoid_subjects` | `bool` | `true` | 是否用 ISNet-Anime 显著性掩码避开前景主体；关闭后只用梯度 + 暗部偏好。 |
| `subject_weight` | `int` | `200` | 显著性惩罚权重（0–300）。0 等于关闭主体项，200 为默认，300 非常严格。 |
| `darkness_weight` | `int` | `15` | 暗部偏好权重（0–60）。0 关闭，15 为默认，60 强烈偏好暗色窗口。 |
| `sides` | `int` | `9` | 曲奇边数（3–20）。 |
| `showSeconds` | `bool` | `true` | 显示秒针/秒点。 |
| `dialStyle` | `select` | `dots` | 刻度样式：`dots` / `numbers` / `full` / `none`。 |
| `hourHandStyle` | `select` | `classic` | 时针样式：`fill` / `classic` / `hide`。 |
| `minuteHandStyle` | `select` | `medium` | 分针样式：`bold` / `medium` / `thin` / `hide`。 |
| `secondHandStyle` | `select` | `line` | 秒针样式：`dot` / `line` / `hide`。 |
| `dateStyle` | `select` | `bubble` | 日期徽标：`bubble` / `rect` / `hide`。 |

## Notes

- **评分算法**：壁纸先按输出宽高比采样（默认 `crop` 居中裁剪；读取 shell 的 `wallpaper.fill_mode`，支持 `crop` / `fit` / `stretch`，`center` / `repeat` / `span` 暂按 `crop` 近似）。转亮度后算 `|dx| + |dy|` 梯度能量并建积分图；ISNet-Anime 输出 0..1 主体前景掩码，对齐到同一采样网格后也建积分图。窗口综合得分：
  `score = mean(energy) / mean(energy_all) + (subject_weight / 100) * (mean(mask) + foreground_fraction) + (darkness_weight / 100) * (mean(luminance) / 255)`
  其中 `foreground_fraction` 是窗口内 `mask >= 0.5` 的格子占比。只要存在 `foreground_fraction == 0` 的窗口，就只在这些“零主体窗口”里取最小分；完全找不到零主体窗口时才退回上面的软评分。`mask` 中 0 是背景、1 是人物/翅膀/头发；如果全图前景占比超过 70%，说明掩码对这张满屏近景已失去背景区分度，主体项会按覆盖度平滑衰减（最低保留 25%），退回到平滑度和暗部偏好；暗部项让同样平滑的角落里优先选更暗、更不显眼的区域。掩码不可用时退化为 `mean(energy) + 暗部项` 最小。
- **显著主体模型**：`depth_helper.py` 的校验/推理/缓存框架改编自 Noctalia 官方 `wallpaper_depth` 插件（MIT），模型换成 `jellybox/isnet-anime` 的 ISNet-Anime ONNX（固定 revision 与 SHA-256 校验，1024×1024 输入，输出 0..1 前景掩码），但已移除 venv/pip/下载逻辑。结果按 `fill_mode` 对齐到与 RGB 相同的采样网格；每张壁纸按内容 SHA-256 缓存在 `<pluginDataDir>/cache/saliency/`，最多保留 16 份。
- **安装与回退**：运行时明确使用系统 `python3` 中的 `numpy` / `onnxruntime` / `Pillow`（由发行版包管理器安装，不创建 venv、不运行 pip、不自动下载）以及 `<pluginDataDir>/models/isnet-anime-1024/isnet-anime.onnx` 手动放置的模型文件。服务启动时调用 `depth_helper.py status` 检查 `missingModules` 和模型大小/SHA-256；缺少依赖或模型时记录日志并保持梯度 + 暗部偏好定位，安装完成后重新加载插件或切换一次 `avoid_subjects` 即可重新检测。模型/依赖如果损坏，该壁纸会回退并在日志里记录原因。
- **位置缓存（按内容哈希）**：壁纸条目以壁纸文件内容的 SHA-256 标识，存放在 `<pluginDataDir>/cache/placements/<sha256>.json`，每个文件内按 `算法版本|输出宽|输出高|时钟尺寸|留白|滑窗宽%|滑窗高%|采样列数|ui_scale|fill_mode|subject_weight|深度标记` 保存不同布局变体的归一化锚点。同名不同图、改名/移动壁纸都不会串位置，也能直接复用缓存。服务在壁纸切换时后台调用 `depth_helper.py hash`（或 `sha256sum`）计算当前内容哈希后查对应缓存文件，不再加载整张缓存表；只有缓存中没有对应变体、参数变化或新壁纸时才重新采样/分析。旧的 `placement-cache.json` 不再读取，升级后首次会自动重算；也可先用下方脚本预计算。
- **手动位置覆盖**：`<pluginDataDir>/manual-positions.json` 里按壁纸内容 SHA-256 保存 `{ x, y }`（归一化时钟中心）。有手动条目时服务优先于自动缓存/重新分析，直接发布手动锚点；删除条目（编辑器「恢复自动」或 `set_position.py --remove`）后立刻回到自动位置。缓存结构与 `precompute.py` 不受影响。
- **批量预计算脚本**：`python3 precompute.py` 会自动读取 Noctalia 设置里的壁纸目录（默认递归子目录）、当前插件参数和输出分辨率（优先 `niri msg outputs` / `hyprctl monitors -j`，可用 `--width`/`--height`/`--size WxH` 覆盖），对目录内所有支持的图片/视频壁纸批量计算位置并写入同一套哈希缓存。脚本按 `cache/hashes.json`（`路径|大小:修改时间(ms)`）记录文件内容哈希：未修改文件不重复读盘哈希，已有相同内容+变体的壁纸直接跳过，重复图片自动去重，改名后的文件会命中旧内容哈希。支持 `--dry-run`（只看会算哪些）、`--force`（强制重算）、`--no-depth`（纯梯度预计算）、`--dir`（目录/可重复）、`--settings`、`--data-dir`、`--fill-mode`、`--ui-scale`、`--no-recursive`。深度模式需插件数据目录里模型/运行时已就绪（脚本会调用 `status` 检测）；未就绪时只预计算纯梯度变体。示例（自用源插件目录）：`python3 "/home/ice_sheep/Projects/noctalia自用源/empty-area-clock/precompute.py"`。
- **预计算进度**：运行期间脚本会写 `<pluginDataDir>/cache/precompute.progress`；控制面板显示 `ui.progress` 进度条和 `已完成/总数 (百分比) · 当前文件`，服务同时用支持进度条的 OSD（`noctalia.osd.show`）按约 1.5 秒节流显示进度。原生 `noctalia.notify()` 通知本身不支持进度条字段，只负责开始/完成消息。
- **切换动画**：服务每 100 ms 检测壁纸变化，时钟每 50 ms 读取新锚点并启用 layer 的逐帧 tick 做移动缓动（`clock.luau` 的 `onFrameTick`）。如果新壁纸的位置已缓存，锚点带 `motion="sync"`、`switchAt` 和 `durationMs`，时钟按 shell 的 `wallpaper.transition_duration` 剩余时长做 ease-in-out 移动，与壁纸切换动画同时开始/结束；如果壁纸没有缓存位置，服务分析完成后会等到 `switchAt + transition_duration`（壁纸切换动画结束）才发布 `motion="after"` 锚点，时钟再用约 450 ms 的 ease-out 移动过去。动画结束后自动关闭逐帧 tick，不常驻占用 CPU；检测到新的位置变化时会从当前插值位置平滑接续。
- **多显示器**：每个 connector 单独分析并发布 `clock_anchors[connector]`；每个输出的 layer 实例读自己的锚点。显示器被移除时对应条目会被清理。
- **刷新时机**：服务每 100 ms 检查壁纸路径、输出尺寸、缩放和设置；仅签名变化（壁纸、几何、时钟尺寸、留白、滑窗比例、采样列数、`accessibility.ui_scale`、填充模式、`subject_weight`、深度是否可用）时重新采样。时钟每 50 ms 检查秒数/锚点/样式变化，仅在变化时重绘；移动动画期间由逐帧 tick 驱动。
- **进程**：每次需要采样时启动一次短命的 `magick` / `convert` / `ffmpeg`；随后启动一次短命的 `python3 depth_helper.py analyze` 计算定位锚点；启用主体避让时再启动一次短命的 `python3 depth_helper.py sample`，无常驻进程。所有异步回调返回前只做签名检查和 JSON 解析；快速连续换壁纸时旧任务结果按签名丢弃，只有分析成功后才写入 `analyzedKey` 并更新锚点，避免停在旧位置。
- **回退**：没有 RGB 采样工具、采样失败或壁纸路径为空时，锚点被清空，时钟回到屏幕中央，不会停留在旧壁纸的位置。显著性采样失败时保留梯度 + 暗部偏好定位结果。
- **局限**：ISNet-Anime 针对动漫人物/角色效果较好，但复杂构图仍可能有边缘漏检或把装饰物当主体；可通过 `subject_weight` 和 `darkness_weight` 调严格程度。滑窗大小默认等于时钟占屏尺寸，想更严格避开主体可调大 `placement_window_width` / `placement_window_height`。视频壁纸由 ffmpeg 取第一帧分析。
- **配色**：表盘 SVG 沿用 Cookie Clock 的深色曲奇底，指针与日期气泡使用当前 Noctalia 配色角色（`primary` / `tertiary` / `secondary` 等），跟随主题切换。

## 借鉴来源、许可证与 AI 声明

- **时钟外观与渲染**：`faces/*.svg`、`thumbnail.webp` 与曲奇时钟绘制逻辑改编自 [imkruma/cookie-clock](https://github.com/noctalia-dev/community-plugins/tree/main/cookie-clock)（GPL-3.0-or-later；原作者 elrondforwin，包含 end-4's Illogical Impulse 的工作）。
- **全屏编辑器与 pixel-stream 伴生进程**：`editor_stream.py` 的 pixel-stream 协议处理（socket/memfd/HELLO/REQUEST/BUFFER/FRAME）改编自 Noctalia 官方 [wallhaven 插件](https://github.com/noctalia-dev/official-plugins/tree/main/wallhaven)的 `crop_stream.py`（MIT）；`editor.luau` 的全屏层/工具栏布局参考 Noctalia 自带「桌面小组件」编辑模式。
- **显著主体模型接入**：`depth_helper.py` 的校验/推理/缓存框架改编自 Noctalia 官方 [wallpaper_depth](https://github.com/noctalia-dev/official-plugins/tree/main/wallpaper_depth)（MIT）；ISNet-Anime 模型（`jellybox/isnet-anime` / `skytnt/anime-seg` 系，Apache-2.0）不随仓库分发，也不再由插件自动下载，需要用户手动放到插件数据目录。本插件已从 Depth Anything V2 Small 切换到 ISNet-Anime 显著主体分割模型。
- **空白区定位思路**：参考 [alitura/desktop-lyrics](https://github.com/noctalia-dev/community-plugins/tree/main/desktop-lyrics)（MIT）、本地分支 `icesheep/desktop-lyrics-fixed` 与 [end-4/dots-hyprland](https://github.com/end-4/dots-hyprland) 的 least-busy 概念；本插件的梯度积分/滑窗/深度评分实现独立编写。
- **AI 编写声明**：本插件主要代码、文档与测试由 AI 编程助手（`opencode-go/deepseek-v4.1-flash`，通过 `omp`，2026-12-15）在用户需求与反馈下编写；详见 [AI_DISCLOSURE.md](AI_DISCLOSURE.md)。
- **完整清单**：逐项借鉴内容、许可证义务与第三方声明见 [CREDITS.md](CREDITS.md) 和 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

本插件整体按 **GPL-3.0-or-later** 发布；详见同目录 `LICENSE`。
