# Veyo Desktop 开发手册与 AI 协作规范（DEV_HANDOFF）

> **当前版本状态：`v1.3.0`**  
> **v1.3.0 里程碑**：新增视频时间线转场系统与 Metal 悬停擦洗预览、独立 `T1` 文字轨、素材箱缩略图缩放滑块与多选批量入轨、Cloud Effects Vault（本地 `0600` OAuth Token 安全存储）、6 套现代胶片 Look Presets、端侧视频智能调色向导，以及局域网同步协议 v2 跨端互通。  
> **运行目标**：Apple Silicon M2 Mac（macOS 14.0+，`arm64`，Swift 5 语言模式，`project.yml` 为工程唯一来源）。

## 1. 核心模块与架构红线
- `Sources/CLibRaw`：Homebrew `libraw` C 模块桥接（严禁引入任何外部远程 SwiftPM 依赖）。
- `Sources/RawCore`：LibRaw 零拷贝 Metal 解码、`.CR3` 容器解析与缩略图调度。
- `Sources/EditEngine`：16-bit `extendedLinearDisplayP3`（`.rgba16Float`）Core Image 渲染管线、AI 遮罩、目录与批量 Relink。
- `Sources/VideoEngine`：10-bit 零拷贝 Metal 视频渲染管线（`Apple Log` / `C-Log3` CST、3D LUT、示波器、时间线与硬件导出）。
- `Sources/DevelopPanels`：纯 SwiftUI 调色面板控件（直方图、曲线、色轮、滑块）。
- `Sources/VeyoApp`：macOS 主应用入口、全局 `AppState`、照片暗房与达芬奇风格宽屏视频工作台。
- **不可破坏的架构硬约束（已固化在 `./scripts/lint.sh`）**：
  - `RawCore` / `EditEngine` / `VideoEngine` 严禁 `import SwiftUI` 或 `AppKit`，严禁使用 `try!`。
  - `VideoEngine/Render` 与 `Playback` 热路径严禁 CPU 像素拷回（`CGImage`/`NSImage`/`CIImage`/`CVPixelBufferLockBaseAddress`/`copyCGImage`）或降级 8-bit 纹理。
  - `DevelopPanels` 严禁 `import CLibRaw` 或直接操作 `FileManager`。
  - `VeyoApp` 删除文件一律走 `FileManager.default.trashItem`，严禁 `removeItem`。
  - 新增 `.swift` 文件后，若需在 Xcode 中运行必须同步执行 `xcodegen generate`。

## 2. AI 协作与开发约束（强规则）
- **低 Token 自动验证闭环（`check.sh`）**：
  - 每次改完代码**必须**先运行 `./scripts/check.sh`（自动串联 `lint.sh` + `swift build --disable-sandbox`，完整日志落盘 `/tmp/veyo-desktop-check.log`，终端最多只输出 25 行去重 `error:`；需要跑单测时传 `--test`）。
  - **严禁**直接运行未过滤的全量构建命令把几千行日志塞进上下文。
  - 若 `check.sh` 报错，**最多自动修复 2 轮**；连续 2 轮仍失败必须立即停下来汇报根因与卡点，由用户决定下一步，防止死循环烧 Token。
- **最小改动与可审阅交付**：
  - 每次改动只聚焦单一明确模块，不做未经要求的顺手重构。
  - 通过 `check.sh` 后，输出 **3 行核心改动逻辑摘要**（讲清改了什么、为什么这么改，方便用户把关）以及 **1 行规范 `git commit` 建议**（`feat(scope): ...` / `fix(scope): ...` / `task(scope): ...`，便于后续查看历史与自动生成更新日志），随后由用户在 Xcode 按 `⌘R` 或在应用内按 `⌃⌥⌘R` 体验效果。
- **0-Token 发版规范**：
  - 版本号递增（`Resources/Info.plist`）、`README.md` 同步、`.dmg` 打包、Git 提交打标与推送统一由 `./scripts/release.sh <version> [--note "..."] [--dmg] [--push]` 执行，AI 不必手改多处版本字符串或生成跨窗口 push Prompt。
  - 提交时严禁纳入 `.swiftpm/` 或 `.DS_Store`。

## 3. 产品方向护栏（防跑偏）
- Veyo Desktop 的核心定位是**个人自有可控的摄影与视频后期底座**（服务旅行出片、后续接单及未来接入**批量 AI 修图 / 批量视频剪辑**管线）。
- 除非用户明确要求修复影响日常使用的 Bug，否则**不再**主动扩建传统桌面软件的繁杂 UI 皮肤；后续新功能优先朝**可复用的无头批处理（Headless Batch）与 AI 自动化接入接口**演进。
