# 借鉴来源与来源说明 / Credits & Provenance

本插件 `icesheep/empty-area-clock`（ISNet-Anime 显著主体分割与硬约束先在实验 fork 中验证后合并）在实现中直接改编或参考了以下项目。这里的清单按“直接使用的资源/代码”“算法思路参考”分开说明，便于追溯许可证义务。AI 编写声明见 [AI_DISCLOSURE.md](AI_DISCLOSURE.md)。

## 1. Cookie Clock：时钟外观与渲染（直接改编）

- 项目：[imkruma/cookie-clock](https://github.com/noctalia-dev/community-plugins/tree/main/cookie-clock) v2.0.0
- 作者：`imkruma`；其 README 注明原版 Cookie Clock 由 **elrondforwin** 创作，并包含 **end-4's Illogical Impulse** 的工作。
- 许可证：GPL-3.0-or-later
- 本项目使用/改编的部分：
  - `faces/*.svg`：曲奇表盘 SVG 资源（3–20 边形）
  - `thumbnail.webp`：插件缩略图
  - `clock.luau`：曲奇表盘、指针、刻度、日期气泡的声明式 UI 绘制方式、设置项结构、配色角色用法；本项目把它移植为全屏点击穿透 layer 上的时钟，并加入自动位置偏移逻辑
  - `plugin.toml` 中时钟样式相关设置项
- 因为包含并改编 GPL-3.0-or-later 代码，本项目整体按 **GPL-3.0-or-later** 发布，许可证全文见 `LICENSE`。

## 2. Noctalia Wallpaper Depth：深度模型与主体识别（`depth_helper.py` 改编）

- 项目：[noctalia-dev/official-plugins — wallpaper_depth](https://github.com/noctalia-dev/official-plugins/tree/main/wallpaper_depth) v1.0.7
- 作者：Noctalia 项目（`author = "noctalia"`）
- 许可证：MIT
- 本项目改编的部分：
  - `depth_helper.py` 改编自官方插件的 `depth_helper.py`，沿用其 ONNX Runtime 推理、模型校验与缓存结构；当前版本已移除原有的 venv 初始化、`pip` 依赖安装和 Hugging Face 自动下载逻辑，改为使用系统包管理器提供的 Python 依赖，并要求用户手动放置模型文件。
  - 本项目新增了 `sample` 子命令：按屏幕宽高比/壁纸 `fill_mode` 把深度图对齐到与 RGB 采样一致的小网格，并输出原始 8 位深度帧供定位算法使用。
- 模型：
  - 早期 `icesheep/empty-area-clock` 使用 Depth Anything V2 Small；当前实现已将 `load_depth` 替换为 `load_mask`，改用下面的 ISNet-Anime 模型。校验/推理/缓存框架仍改编自官方 `wallpaper_depth`（MIT），但不再自动下载依赖或模型。

## 2b. ISNet-Anime：动漫显著主体分割模型（当前使用）

- 模型仓库：[jellybox/isnet-anime](https://huggingface.co/jellybox/isnet-anime)（ONNX 导出，原模型来源 [skytnt/anime-seg](https://huggingface.co/skytnt/anime-seg)）
- Revision：`d0fd06423030a3afc0c91651b1f1c5983a112a81`
- 文件：`isnet-anime_1024.onnx`，SHA-256 `f15622d853e8260172812b657053460e20806f04b9e05147d49af7bed31a6e99`，约 176 MB
- 许可证：Apache-2.0（模型不随仓库分发，也不再由 `depth_helper.py` 下载；需要用户自行放到插件数据目录）
- 用途：输出 0..1 人物/前景掩码，替代深度图表征“主体”；用于零主体硬约束、主体惩罚和暗部偏好评分。

## 3. Desktop Lyrics：壁纸空白区定位思路（思路参考）

- 项目：[alitura/desktop-lyrics](https://github.com/noctalia-dev/community-plugins/tree/main/desktop-lyrics) v1.2.2
- 作者：`alitura`
- 许可证：MIT
- 参考内容：
  - 使用短命 `magick` / `convert` / `ffmpeg` 把当前壁纸缩成小尺寸 RGB 帧，再在后台分析空白区域，避免常驻守护进程。
  - 用低梯度/低能量区域筛选 calm 区的思路。
  - 本地修改分支 `icesheep/desktop-lyrics-fixed` 也在设计阶段被参考；本插件 `plugin.toml` 注释与早期说明中提及了它。
- 本插件没有直接复制 `desktop-lyrics` 的渲染/歌词代码；定位实现改为二维前缀和滑窗梯度能量搜索 + 深度图惩罚项。

## 4. end-4 dots-hyprland：least-busy 自动定位灵感

- 项目：[end-4/dots-hyprland](https://github.com/end-4/dots-hyprland)（Illogical Impulse）
- 参考内容：End-4 Quickshell 背景时钟“自动寻找壁纸最空区域（least busy region）”的概念，以及 `scripts/images/least_busy_region.py` 的积分图滑窗思想。
- 本插件使用梯度能量（`|dx| + |dy|`）而非灰度方差，并叠加显著主体掩码惩罚和暗部偏好；未复制其 QML/Python 代码。
- 说明：Cookie Clock 原版本身也声明包含 end-4's Illogical Impulse 的工作（见第 1 项）。

## 5. Noctalia Wallhaven：pixel-stream 伴生进程（`editor_stream.py` 改编）

- 项目：[noctalia-dev/official-plugins — wallhaven](https://github.com/noctalia-dev/official-plugins/tree/main/wallhaven) 的 `crop_stream.py`
- 作者：Noctalia 项目（`author = "noctalia"`）
- 许可证：MIT
- 本项目改编的部分：
  - `editor_stream.py` 的 pixel-stream 协议处理：Unix `SOCK_SEQPACKET` socket、`memfd` 共享缓冲、`HELLO`/`REQUEST`/`BUFFER`/`FRAME` 收发、对端 UID 校验、空闲退出与 socket 清理流程。
  - 改为只发送当前壁纸的静态全屏背景帧，并支持图片/视频首帧；编辑器层的全屏背景与指针拖拽捕获复用此 stream。
- 全屏编辑器层的布局/工具栏/拖动交互参考 Noctalia 自带「桌面小组件」编辑模式（`src/shell/desktop/editor/desktop_widgets_editor.cpp`），仅参考交互形式，未复制 C++ 代码。

## 6. 其他

- Noctalia v5 插件 API、layer/service 定义与运行时约定来自 [Noctalia](https://github.com/noctalia-dev/noctalia) 项目及官方插件文档。
- 第三方 MIT 许可证文本见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
- 本项目整体许可证：GPL-3.0-or-later，见 `LICENSE`。
- 手动位置编辑器（`editor.luau` / `shortcut.luau` / `set_position.py`）与 `editor_stream.py` 编写日期：2026-12-16。
