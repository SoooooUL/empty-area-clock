# AI 编写声明 / AI Assistance Disclosure

本项目有大量代码和文档由 AI 编程助手编写，特此明确说明，避免误解。

- **项目**：`icesheep/empty-area-clock`（Noctalia v5 插件；ISNet-Anime 显著主体分割与零主体硬约束先在本地实验 fork 中验证，随后合并回主插件）
- **主要编写方式**：AI 编程助手在用户（`icesheep` / GitHub `SoooooUL`）的需求、参考文档、截图反馈和测试驱动下完成实现、修改、文档和验证脚本编写。
- **使用模型/工具**：`opencode-go/deepseek-v4.1-flash`，通过 `omp` 编程助手运行；编写日期：2026-12-15（ISNet-Anime 分割与硬约束实验及合并：2026-12-16；手动位置覆盖与全屏拖拽编辑器：2026-12-16）。
- **AI 直接编写/修改的文件**：`service.luau`、`clock.luau`、`editor.luau`、`shortcut.luau`、`depth_helper.py`、`precompute.py`、`set_position.py`、`editor_stream.py`、`plugin.toml`、`translations/en.json`、`translations/zh-Hans.json`、`README.md`、`CREDITS.md`、`AI_DISCLOSURE.md`、`THIRD_PARTY_NOTICES.md`、`.gitignore` 以及开发期间使用的临时测试脚本。
- **人类参与**：
  - 提出插件需求与视觉/功能目标；
  - 提供参考文档 `自动找空白区域与时钟组件.md`、测试壁纸、截图反馈（例如人物遮挡问题）；
  - 提供需要改进的壁纸截图（角色翅膀/头发被时钟压住、希望放到左下角），要求先做 fork 试验再合并；
  - 配置 Noctalia 自用插件源并在实际桌面环境加载、观察效果；
  - 决定是否发布、如何发布以及采用哪些修改。
- **验证范围**（由 AI 执行，供参考，不代表对所有壁纸和环境的保证）：
  - `luac5.5 -p service.luau clock.luau`
  - `noctalia plugins lint .`（0 errors, 0 warnings）
  - 翻译键与 `plugin.toml` 对照检查
  - Lua 5.5 模拟运行时行为测试（定位、深度安装/回退、设置切换、图层绘制等）
  - 对 24 张本地壁纸批量做深度+梯度定位并生成带框预览图人工逐张查看
  - 使用实际模型对个别壁纸做深度推理/缓存测试
  - 使用真实 ISNet-Anime ONNX 对多张壁纸做显著性推理，验证零主体硬约束、自适应权重、暗部偏好与定位结果
  - 实际打开全屏时钟编辑器截图验证壁纸背景/工具栏/时钟预览；以 Lua 5.5 模拟 Noctalia 运行时测试拖拽、保存、恢复自动、取消与坐标 clamp
  - 用 CLI 手动设置/清除测试壁纸位置，验证服务在约 100 ms 内应用手动锚点并在删除后恢复自动锚点
  - 实际运行 `editor_stream.py` 伴生进程验证 pixel-stream 连接与退出清理
- **免责声明**：AI 生成的代码可能包含未发现的缺陷、边界条件问题或与特定 Noctalia 版本的兼容性问题。使用者在实际使用或二次分发前应自行审查代码并按需测试。

## 借鉴与许可证

本项目参考/改编了多个第三方项目，具体来源、许可证和改编范围见 [CREDITS.md](CREDITS.md) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。本声明不改变任何第三方许可证义务。
