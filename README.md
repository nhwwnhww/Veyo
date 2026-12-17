<div align="center">
  <img src="Resources/Assets/veyo-logo.png" width="96" alt="Veyo Logo" />
  <h1>Veyo（微影）</h1>
  <p>面向 Apple Silicon 的原生 macOS（14+）RAW 摄影暗房与 10-bit 视频调色剪辑应用，基于 Swift、SwiftUI、Core Image 与 Metal 构建</p>
  <p>
    <img src="https://img.shields.io/badge/version-v1.2.0-blue" alt="v1.2.0" />
    <img src="https://img.shields.io/badge/platform-macOS%2014%2B%20(Apple%20Silicon)-lightgrey" alt="macOS 14+ (Apple Silicon)" />
  </p>
</div>

> **最新版本（`v1.2.0`）**：前往 GitHub Releases 下载 `Veyo-1.2.0-macOS-arm64.dmg`（附 `Veyo-1.2.0-macOS-arm64.dmg.sha256` 校验文件，内置依赖库，开箱即用）。  
> 系统本地化名称：**Veyo**（英文）/ **微影**（简体中文，由 `zh-Hans.lproj/InfoPlist.strings` 提供）。

---

## 核心特性

- **统一照片与视频素材库（`Photo | Video` 双模式）**
  - 在同一项目目录中融合 Lightroom 风格 RAW 摄影流程与 Premiere Pro + DaVinci Resolve 风格 10-bit 视频调色剪辑流程，顶部工具栏一键切换 `Photo | Video`。
  - **统一筛选与排序栏**：照片库与视频库共用 `[ Date | Imported ] [ ↑/↓ ] | Rating [ ≥ / = ] ☆☆☆☆☆ (Clear) | [ All | Available | Missing ]`，各自独立持久化至 `UserDefaults`（`LibraryFilterPreferencesStore`），并自动平滑迁移旧版 `rating` 排序偏好。
  - **多视图实时同步**：支持按在线／离线状态与 `≥` / `=` 星级筛选（视频模式支持 `0`–`5` 快捷键打星与卡片评星）；排序与筛选状态在照片库、胶片条（Filmstrip）、Develop 导航、视频库、Clips Strip 及窄侧栏 Video `Media Bin` 间保持一致。

- **Apple Silicon 16-bit 广色域 RAW 照片引擎**
  - **零拷贝 Metal 计算解码**：通过统一内存 `MTLBuffer(storageMode: .shared)` → `.rgba16Float` 驱动 LibRaw 解码，输出线性 ProPhoto RGB（`output_color = 4`）并经 Bradford 适配 3×3 矩阵无裁切转换至 `extendedLinearDisplayP3`，配合无裁切解析式电影曲线与精确 ROI `LensCorrectionCIKernel`（支持 Adobe LCP 与 Lensfun），完整保留高光余量（`> 1.0`）。
  - **色调曲线（Tone Curve）**：支持参数曲线（`Highlights` / `Lights` / `Darks` / `Shadows`）与 4 通道点曲线（`RGB` / `Red` / `Green` / `Blue`），配备目标调整工具（TAT）、背景参考线、`Refine Saturation`（0–100 抑制高对比过饱和）、`Input / Output` 数值控制与内置对比度预设（`Linear`、`Medium Contrast`、`Strong Contrast`）。
  - **混色器（Color Mixer）**：双分页设计——`Mixer`（8 色解析式 GPU HSL）与 `Point Color`（吸管采样最多 8 组独立色样、2D 色相／饱和度偏移网格、明度偏移条、多维 `Range` 与 `Visualize Range` 灰阶范围预览）。
  - **色彩分级（Color Grading）**：提供 `Shadows` / `Midtones` / `Highlights` 三向视图、单轮精调视图与 `Global` 全局色轮，每个色轮均配备独立明度滑块与旁路开关，并支持全局 `Blending` 与 `Balance`。
  - **胶片预设、黑柔光晕（Bloom）与智能优化**：精选 6 款胶片风格（`日系空气`、`富士经典 NC`、`柯达人像 Portra`、`怀旧琥珀 NN`、`黑柔朦胧 Bloom`、`胶片黑白`），支持 0%–100% 强度混合、亮度加权高光黑柔光晕（`Bloom`）以及直方图驱动的高光保护 `智能优化`。
  - **AI 智慧遮罩、智能框选与局部画笔**：支持主体／天空／背景一键 AI 遮罩、**智能框选（Box Select）**（ROI 前景实例分割 + 引导滤波边缘精修）与双模式画笔（`+ 添加 / − 擦除`、`精细画笔` / `边缘吸附 Auto Mask`、实时双环光标），局部调色覆盖 `Texture`、`Dehaze`、`Vibrance` 等核心参数。
  - **Lightroom 风格暗房工作区**：置顶常驻直方图、紧凑图标工具条（`编辑 | 裁剪 | 蒙版` 互斥切换）、`Basic` 上方内联展开式裁剪抽屉、`自动 | 黑白` 快捷栏，以及各面板统一的已修改状态指示点。
  - **细节、流畅画布与场景化导出**：交互式 `1:1` 实时放大镜、锐化（按住 `Option` 预览 `Masking` 黑白边缘遮罩）与降噪；采用 `CanvasQuadBlitPipeline` 直接 Metal 贴图呈现与双层级 `GradedCanvasCache`（全幅基础纹理 + 静止态 1:1 锐利瓦片），缩放平移流畅零卡顿；导出面板内置 `原图高画质` / `社交直出` / `快速分享` / `自定义` 4 套预设、EXIF 隐私开关与实时尺寸／体积估算。

- **Apple Log & C-Log 3 / 10-bit 4:2:2 HEVC 视频工作流**
  - 全程零拷贝 10-bit Metal 调色管线：支持官方 **Apple Log**（BT.2020 → Rec.709 色域转换与 `Highlight Roll-Off`，自动识别 `Apple Log` / `C-Log3` 徽标）与 **Canon Log 3** & Cinema Gamut Input/Output CST、四面体／三线性 `.cube` 3D LUT、达芬奇风格一级色轮、Luma/RGB 曲线、HSL 与 Look 预设。
  - **达芬奇风格桌面调色工作台与独立悬浮示波器**：`Color` 模式采用上下分屏宽屏调色台——上半区配备可折叠 `镜头 (Clips) / 预设 (Presets)` 左侧抽屉、大屏 10-bit 监看与精简播控条；下半区提供三栏可自由拖拽边界的响应式调色台（`PRIMARY` 自适应三色轮与双/单列 `Basic` 滑块、`Curves / HSL / Mask` 全自适应曲线画布与统一眼睛旁路开关、`SCOPES` 通高示波器），支持将实时 GPU 示波器（`Luma`、`RGB`、`Parade`、`Vectorscope`）弹出为独立悬浮窗口（`NSPanel`），并在底部状态栏一键切换 `调色台 / 时间线`。
  - 基于 `AVMutableComposition` 的 **V1 / A1 + Audio** 双轨时间线、交互式无损裁切，以及 VideoToolbox 硬件编码导出 **10-bit HEVC (H.265)** 与 **Apple ProRes 422**。

- **外接硬盘自动重连与批量 Relink**
  - 后台 `NSWorkspace` 卷宗挂载监听（`VolumeMonitor`，400ms 防抖且完全脱离 `@MainActor`），外接硬盘重新接入后自动刷新失效的 Security-Scoped Bookmarks，即时恢复离线照片与视频素材。
  - 递归批量 `MediaRelinkEngine` 结合文件字节大小与最深父目录后缀消除重名歧义（自动跳过 `.Trash`、`node_modules` 及隐藏目录），支持 exFAT/NTFS 书签兜底及单卡重连自动匹配同目录相邻缺失文件，完整保留所有 `EditSettings`、AI 遮罩、星标、Sidecar 与视频调色参数。

- **无损项目架构与平滑兼容**
  - 仅通过原文件引用与安全作用域书签持久化项目状态，绝不复制或改动原始 RAW／视频素材。
  - 完全向后兼容 `v1.0.0` 项目目录、Sidecar 与预设，支持原地读取并更新既有 `Moving Data` 与旧版 `RawLab Data` 工作区以及新版 `Veyo Data` 目录。

---

## 更新日志 (Changelog)

### v1.2.0
- **达芬奇风格桌面视频调色工作台（`Video → Develop → Color`）**：重构为上下分屏宽屏调色台——上半区提供可折叠 `Clips / Presets` 左侧抽屉、居中大屏 10-bit 监看与精简播控条（`J/K/L` 穿梭、逐帧步进、进度条拖拽、SMPTE 时间码、循环与静音）；下半区为三栏可自由拖拽边界且持久化比例的宽屏调色台（`PRIMARY`、`Curves / HSL / Mask`、`SCOPES`），并支持在底部状态栏一键切换回完整 `V1 / A1` 时间线。
- **独立悬浮示波器窗口（多窗口支持）**：新增 `FloatingScopesWindowController`（暗色 `NSPanel`），支持将实时 GPU 示波器（`Luma` / `RGB` / `Parade` / `Vectorscope`）弹出为独立悬浮窗，自由拖放至桌面任意位置或副屏，收回时无缝切回工作台。
- **响应式曲线、色轮与基础滑块布局**：重构 `VideoCurvesSectionView`、`VideoHSLSectionView` 与 `DaVinciColorWheelControl`——曲线画布与三色轮直径均随工作台高度和列宽实时自适应缩放，彻底消除窄栏裁切与垂直滚动遮挡；`Basic` 滑块随列宽自动在双列与单列间切换。
- **Lightroom 风格照片暗房面板重构**：将直方图置顶常驻，顶部工具栏收拢为紧凑图标工具条（`编辑 | 裁剪 | 蒙版`，裁剪与蒙版互斥），裁剪面板改为 `Basic` 上方内联展开式抽屉，新增 `自动 | 黑白` 快捷栏与各面板统一已修改青色指示点。
- **视频切页渲染稳定性与构建清理**：在 `VideoMetalRenderer` 引入按实例校验的 `detachMainLayerIfCurrent` / `detachWaveformLayerIfCurrent`，修复 `Edit / Color / Export` 切换及示波器弹出/收回时旧视口误清空新 `CAMetalLayer` 导致的画面卡死；修复引擎初始化触发的 SwiftUI 视图更新期状态发布警告与 `project.yml` 重复 `libraw` rpath 警告。

### v1.1.1
- **品牌视觉统一**：全面对齐 Veyo（微影）暗色品牌视觉规范，统一照片库、暗房、视频库、时间线与工作区引导页的配色层级与交互控件。
- **Apple Log → Rec.709 视频管线**：新增官方 Apple Log（2023.09 曲线）编解码、BT.2020 → Rec.709 色域映射、GPU `Highlight Roll-Off` 及自动识别的 `Apple Log` / `C-Log3` 动态徽标。
- **胶片风格预设、黑柔光晕（Bloom）与智能优化**：移除旧版经典预设，精选 6 款胶片风格并支持 0%–100% 强度混合；新增亮度加权且 Alpha 安全的黑柔光晕（`Bloom`）与直方图高光保护 `智能优化`。
- **蒙版升级（画笔 + AI 智能框选 + 局部增强）**：新增手动双模式画笔（`+ 添加 / − 擦除`、`精细画笔` / `边缘吸附 Auto Mask` 与实时双环笔刷光标）、**AI 智能框选（Box Select）**（ROI 前景实例分割 + 引导滤波边缘精修，框选后可用画笔二次修饰），并新增局部 `Texture`、`Dehaze`、`Vibrance` 调节。
- **导出面板升级**：新增 `原图高画质` / `社交直出` / `快速分享` / `自定义` 4 套快捷场景预设、EXIF 元数据隐私开关，以及单张／批量实时像素尺寸与文件体积估算。
- **Apple Silicon 缩放平移性能优化与黑屏修复**：新增 `CanvasQuadBlitPipeline` 直接 Metal 贴图呈现与双层级 Display P3 `.rgba16Float` `GradedCanvasCache`（缩放平移零主线程重算），并修复共享命令队列竞态与纹理 `.renderTarget` 用途缺失导致的画布黑屏问题。
- **统一照片与视频库工具栏**：统一两套素材库的 `[ Date | Imported ] [ ↑/↓ ] | Rating [ ≥ / = ] ☆☆☆☆☆ | [ All | Available | Missing ]` 控制栏，支持独立持久化、空筛选 `Reset Filters` 状态、Video `Media Bin` 窄侧栏适配，以及旧版 `"rating"` 排序偏好自动迁移至 `Date`。
- **本地开发一键重建并重启（`⌃⌥⌘R`）**：新增本地开发工具栏按钮与 `Veyo → Rebuild & Restart` 菜单项，调用 `scripts/build_app.sh --quick` 增量编译，支持单次会话恢复与可复制编译报错弹窗（正式发布的 `.dmg` 中自动隐藏）。

### v1.1.0
- **照片库升级**：新增 `Date` / `Rating` / `Imported` 排序与升降序切换（跨库网格、Filmstrip 与 Develop 导航同步），支持 `≥` / `=` 星级过滤，移除冗余旗标。
- **色调曲线**：升级为参数曲线 + 4 通道点曲线（`RGB` / `Red` / `Green` / `Blue`），新增 TAT、背景参考线、`Refine Saturation`、`Input / Output` 数值控制与内置对比度预设。
- **混色器（`Mixer` & `Point Color`）**：将 `Color / HSL` 升级为双分页 `Mixer`（8 色 HSL）与 `Point Color`（最多 8 组吸管色样、2D 偏移网格、明度条、多维 `Range` 与 `Visualize Range`）。
- **色彩分级**：新增 `Shadows` / `Midtones` / `Highlights` 三向色轮与 `Global` 全局色轮，配备独立明度滑块、旁路开关、`Blending` 与 `Balance`。
- **细节与面板旁路**：新增 `1:1` 实时放大镜、锐化（`Option + Masking` 黑白边缘遮罩）、明度／彩色降噪与核心 Develop 面板独立眼睛旁路开关。
- **项目兼容**：无损打开并沿用 `v1.0.0` 目录、预设与 `Moving Data` / `RawLab Data` 工作区。

### v1.0.0
- 正式更名为 **Veyo（微影）**，发布 Apple Silicon 原生 16-bit 广色域 RAW 暗房、AI 智慧遮罩、C-Log 3 10-bit 视频调色剪辑与独立打包 `.dmg` 发行版。

---

## 仓库模块结构

- `Sources/CLibRaw`：Homebrew `libraw` C 模块桥接（`module.modulemap`、`shim.h`）。
- `Sources/RawCore`：LibRaw 零拷贝 Metal 解码、`.CR3` 容器解析、Canon 电影曲线内核、缩略图服务与单飞调度。
- `Sources/EditEngine`：16-bit 广色域渲染管线、Tone Curve / HSL / Point Color / Color Grading / Detail / 镜头校正 / AI 遮罩引擎、项目目录与批量 Relink。
- `Sources/VideoEngine`：10-bit Metal 视频渲染与着色器、CST 与 `.cube` 3D LUT、示波器、时间线播放与 VideoToolbox 硬件导出。
- `Sources/DevelopPanels`：SwiftUI 调色面板、曲线画布、色轮、直方图与触控板双指滑块交互引擎。
- `Sources/VeyoApp`：macOS 主应用入口、全局状态管理、媒体库与暗房视图层。
- `Tests/`：覆盖 `RawCoreTests`、`EditEngineTests`、`VideoEngineTests`、`DevelopPanelsTests` 与 `IntegrationTests` 的完整测试套件。
- `Resources/`、`scripts/` & `project.yml`：应用图标、中英文多语言资源、`build_app.sh` / `lint.sh` / `generate_icons.swift` 构建脚本，以及 XcodeGen 工程配置。

---

## 快速开始（本机开发与打包）

> 最低环境：macOS 14+（Apple Silicon）、Swift 6.0 / Xcode 16+。  
> 正式发布的 `.app` 与 `.dmg` 已在 `Veyo.app/Contents/Frameworks/` 内嵌 `libraw` 及动态库，终端用户无需安装 Homebrew。

1. **安装开发依赖（LibRaw）**
   ```bash
   brew install libraw
   ```

2. **Xcode 开发（⌘R 运行）**
   ```bash
   brew install xcodegen   # 如未安装
   xcodegen generate
   open Veyo.xcodeproj
   ```
   在 Xcode 选择 `Veyo` scheme，按 `⌘R` 编译运行；`project.yml` 为工程唯一来源，修改目标配置后重新执行 `xcodegen generate`。

3. **编译、测试与代码检查**
   ```bash
   swift build --disable-sandbox
   swift test --disable-sandbox
   ./scripts/lint.sh
   ```

4. **打包本地开发版或正式 DMG**
   ```bash
   # 快速增量构建本地开发版 .app
   ./scripts/build_app.sh --quick

   # 构建完整发布版（生成 dist/Veyo.app、dist/Veyo-1.2.0-macOS-arm64.dmg 与 .sha256）
   ./scripts/build_app.sh
   ```

---

<details>
<summary><strong>核心架构与渲染管线约定（Domain Invariants，面向开发者）</strong></summary>

- **LibRaw 黑电平与广色域输入**：LibRaw 0.22.3 对 Canon EOS R6 V 上报 `black = 0`；`LibRawDecoder` 实测光学黑边（`~512`），以线性 ProPhoto RGB（`output_color = 4`, `gamm = (1, 1)`）输出，经 Bradford 适配 3×3 Metal 计算矩阵无裁切转换至 `extendedLinearDisplayP3`，并应用 Canon Standard 曝光余量与无裁切解析式电影曲线。
- **Extended-Linear Display P3 CoreImage 管线**：`RenderContext.shared` 全程使用 `extendedLinearDisplayP3`（`RGBAh`），管线中段不做 sRGB `[0, 1]` 裁切，画布维持 SDR Display P3（`.rgba16Float`，无 EDR）。`EditPipeline` 各阶段需保持未裁切线性高光余量，且默认参数（`EditSettings.default`）必须保持无损透传。
- **零拷贝 10-bit 视频 Metal 管线**：`Sources/VideoEngine/Render` 与 `Playback` 严禁引入 CPU 像素拷贝（`CGImage`/`NSImage`/`CIImage`/`CVPixelBufferLockBaseAddress`）或 8-bit 降级；保持 `.rgba16Float` 调色目标、`GradingUniforms` 16 字节对齐，以及 `VideoMetalRenderer` 与 `VideoCropOverlayView` 共用 `VideoViewportGeometry` Aspect-Fit 几何计算。
- **项目目录与 Sidecar 隔离**：所有项目状态持久化在 `<Data Folder>/catalog.json`（`Veyo Data`，或既有 `Moving Data` / `RawLab Data`）与 `Cache/thumbnails/` 中，仅保存原文件引用与 Security-Scoped Bookmarks，严禁复制原始媒体或向素材目录写入 Sidecar。
- **安全删除与 UI 线程隔离**：删除一律走 `FileManager.default.trashItem`；解码渲染、文件探测、书签解析与 Relink 扫描必须保持在 `@MainActor` 之外执行。

</details>
