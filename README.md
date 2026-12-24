<p align="center">
  <img src="Resources/Assets/veyo-logo.png" width="96" height="96" alt="Veyo (微影) Logo" />
</p>

<h1 align="center">Veyo (微影) — macOS</h1>

<p align="center">原生 macOS Apple Silicon 摄影与视频零拷贝后期暗房</p>

<p align="center">
  <img src="https://img.shields.io/badge/Swift-5.10%20%2F%20SwiftUI-0ABAB5?style=flat-square" alt="Swift 5.10 / SwiftUI" />
  <img src="https://img.shields.io/badge/Metal%20%2F%20CoreImage-16--bit%20GPU-0ABAB5?style=flat-square" alt="Metal / CoreImage" />
  <img src="https://img.shields.io/badge/Platform-macOS%2014%2B%20(Apple%20Silicon)-24292D?style=flat-square" alt="Platform macOS 14+ (Apple Silicon)" />
  <img src="https://img.shields.io/badge/Release-v1.4.0-24292D?style=flat-square" alt="Release v1.4.0" />
</p>

---

## 核心特性

- **相册主页与无阻塞启动体验（Albums Home）**：专业深空暗房主题（`#181B1D` / `#24292D` / `#0ABAB5`）与轻量无阻塞居中启动卡片（后台并行预热 Metal 引擎，支持点击即隐）；零拷贝相册卡片网格支持单击选中与双击打开、`Shift`/`⌘` 多选批量移除索引、新建相册一键插入今日日期、手机接力徽章、筛选与搜索（快捷键 `⇧⌘P` 随时返回相册主页）。
- **Photo Develop 暗房调色、内嵌 GPU 液化与社媒 EXIF 导出**：LibRaw + Metal/CoreImage 16-bit `extendedLinearDisplayP3` 实时非破坏性调色——完整覆盖基础光影、色温色调、Tone Curve（参数曲线 + 4 通道点曲线）、8 色相 HSL 混色器、三向色轮（Color Grading）、Point Color、AI 主体/天空/背景/智能框选与双模式画笔蒙版、镜头校正（Adobe LCP / Lensfun）及实时 RGB 直方图；内嵌 **GPU Metal 液化工作台**（支持高达 `512×512` 自适应网格、手动推拉/收缩/膨胀/还原画笔、多人脸 AI 美颜与 Phase 3 AI 美体 + 背景防畸变保护、「聚焦到画布微调」、切换人物自动跟随聚焦、**AI 美颜 ↔ AI 美体双向人物锁定联动**，以及**批量同步 AI 美颜/美体滑块并自动为目标图识别人脸与体态锚点**）；导出面板内置**极简白边/暗色底栏 EXIF 摄影相框、自定义水印署名与小红书 3:4 / Instagram 4:5 / 朋友圈高清一键社媒预设**；提供可折叠左侧栏（`Tab`）、EXIF 信息条、白平衡吸管（`W`）、全屏预览（`F`）、溢出警告（`J`）、按住对比原图（`\`）、库/暗房切换（`G` / `D`）与 `0`–`5` 快捷评星。
- **智能选片（Smart Photo Filter）**：端侧 Vision + 多区域光学锐度选片引擎——支持人像/风景/全部三模式、高/中/低三档强度、Leica 风格 1:1 人脸检视、路人忽略、闭眼检测、10 类端侧场景标签与光学特征徽章，以及本机人物注册（支持注册前实时预估相册中相似人脸数量）与键盘快筛。
- **SmartStyleEnhancer 智能风格优化**：客观影调与色彩指纹分析（6 类 `PhotoKeyProfile` + 8 套三端对齐风格模板，并支持 Vision 人像检测与手动场景覆盖），异步推荐 Top 3–4 方案、强度滑块微调与一键预览/撤销（`⌘Z` / `⇧⌘Z`）。
- **视频调色、音乐库与工作台**：保留 DaVinci 风格三栏响应式调色台（`PRIMARY` / `Curves & HSL` / `SCOPES`）、独立悬浮示波器（`NSPanel`）、Canon C-Log3 / Apple Log CST、`.cube` 3D LUT、GPU **氛围特效**（黑柔高光 Bloom、胶片颗粒、暗角/防暗角，与移动端 1:1 双向无损同步）与 10-bit HEVC / ProRes 422 硬件导出；并包含：
  - **时间线转场系统 + Metal 实时悬停擦洗预览**
  - **智能剪辑模板库（Smart Templates）**：内置 6 套跨端对齐的一键成片模板（电影感 4 镜旅拍、胶片照片快闪、人像氛围慢镜头、日常 Vlog 速剪、城市夜景卡点、极简三联视觉日记），支持按模板槽位时长、转场与原声静音策略一键组装 V1 时间轴（支持 `⌘Z` 整体撤销）
  - **独立 `T1` 文字轨**（无抖动拖拽、边缘修剪、吸附、画布预览与导出）
  - **本地与云端音乐库**（本地导入、从视频提取音轨、链接/Google Drive 直下、公共 `catalog.json` 曲库、一键静音原声、未引用曲目清理与云端缓存清理）
  - **端侧视频节拍卡点（Accelerate Beat-Sync）**：与移动端算法 1:1 对齐，采用 `AVAssetReader` + `Accelerate/vDSP` 512 点 FFT 低频加权频谱通量、自相关 BPM 估算（68–176 BPM）、4/4 重拍对齐与宏观 RMS 高潮点检测；支持一键智能进曲点（原曲开头 / 第一强拍 / 主高潮进曲）、4 种卡点模式（按节拍 / 高潮点 / 前松后紧 / 仅打点）、切点毫秒偏移与最短单镜时长微调、鼓点交互启停、音轨鼓点/高潮菱形与 BPM 徽标可视化，以及非破坏性一键对齐时间线（支持 `⌘Z` 整体撤销）
  - **左侧素材箱升级**（缩略图缩放滑块、1–4 列自适应网格与多选批量入轨）
  - **现代胶片风格 Look Presets（12 套内置 + 自定义）**：完整对齐移动端 12 套电影与日系胶片风格（含 `日系空气 Pro 400H`、`富士经典 NC`、`柯达人像 Portra`、`怀旧琥珀 NN`、`黑柔朦胧 Mist`、`电影青橙 T&O` 等），支持保存/应用黑柔辉光、颗粒与暗角特效参数、强度混合、保留曝光/白平衡、悬停实时预览，以及视频库/时间线多选批量复制粘贴调色（`⇧⌘C` / `⇧⌘V`）
  - **端侧视频智能调色向导**（关键帧 CST + Vision 分析、手动 8 场景纠偏、一级平衡与胶片风格双层解耦、按住对比原片）
  - **多镜头一键匹配（Video Shot Matching）**：在调色主面板将主镜头设为参考后，端侧提取关键帧影调与阴影/中间调/高光色度特征，支持可调匹配强度、可选同步参考镜头的 LUT/曲线/HSL，一键对齐当前镜头或批量匹配时间线多选镜头（支持 `⌘Z` 整体撤销）
- **统一资源中心（Asset Hub）**：顶部栏与相册主页一站式整合 **音乐库**、**云端特效与 LUTs 库（Cloud Effects Vault）** 与 **照片/视频预设库**（支持展示视频预设黑柔/颗粒/暗角标签与管理删除自定义视频预设，支持 Google Drive 云端特效目录拉取与 LRU 本地缓存，采用 `0600` 权限本地 Application Support 文件安全存储 OAuth Token，避免 ad-hoc 签名重复触发钥匙串弹窗）。
- **操作指南与快捷键自定义独立窗口（`⌘/`）**：支持通过顶部工具栏键盘图标或菜单栏「帮助 → 操作指南与快捷键自定义」随时唤出独立可并排查阅窗口，系统梳理照片图库、暗房与 GPU 液化、视频剪辑时间线、视频调色与触控板手势全部操作；支持分类浏览、关键词搜索、按需点击录制自定义按键组合（含作用域冲突检测与单项/全部恢复默认），修改后即时持久化生效。
- **第二显示屏 / 监看副屏（`⌥⌘2`）**：专为双屏修图与外接校色显示器 / iPad Sidecar 打造——支持自动识别外接屏与一键无边框铺满屏幕（Clean Feed 全屏监看）；**照片模式**支持零拷贝 16-bit 纯净监看、左右实时修前后对比、主副屏联动选片网格；**视频模式**支持 GPU 10-bit 零拷贝纯净监看及「监看 + 实时示波器」组合视图；内置**副屏设置**面板，可自定义照片/视频默认展示模式、暗房监看底色（纯黑 / 暗房深灰 / 18% 中性灰）、目标显示器切换、极简 EXIF 信息条开关与顶部控制栏自动隐藏（所有设置自动持久化）。
- **端侧照片与视频 AI 降噪（GPU 自适应 + CoreML 模型插槽）**：零额外模型体积，开箱即用。**照片 AI 降噪**集成于 Detail 面板，支持一键「AI 智能评估」（基于 Laplacian/MAD 亮暗部与彩噪方差分析）与 16-bit GPU 多阶段自适应降噪（亮度降噪、彩噪抑制、细节保留、暗部加强），支持 GPU/CoreML 引擎切换并预留 `PhotoAIDenoiseModelProvider` 插槽；**视频 AI 降噪**集成于调色主面板「AI 降噪 · Video Denoise」，在 Metal 10-bit 管线中实现实时 3×3 YCbCr 保边空域降噪 + 运动自适应时域防闪烁，支持一键「AI 帧噪点评估」及 `VideoAIDenoiseModelProvider` 预留插槽。
- **三端局域网双向同步（`_veyo-sync._tcp`）**：升级至 **局域网同步协议 v2/v3**，实现与 iOS Veyo Mobile、Windows Veyo 跨端互通、常驻静默同步、字段级无冲突合并与自动相册对齐（保留 Bonjour 自动发现、`.veyopack` 接力包——含非破坏性液化 `liquify`、照片/视频 AI 降噪 `aiDenoise`/`denoise` 与视频氛围特效 `bloom`/`grain`/`vignette` 参数跨端同步、自定义预设同步、零拷贝 Link 与原片/2048px 预览传输）。
- **长期探索与备用方向**：详见本地文档 [`FUTURE_IDEAS.md`](FUTURE_IDEAS.md)（含佳能无线监看/联机拍摄等低优先级备用方案）。

---

## Veyo 三端生态

| 端侧 | 仓库 | 定位 | 核心技术栈 |
| :--- | :--- | :--- | :--- |
| **macOS 桌面端** | [`nhwwnhww/Veyo`](https://github.com/nhwwnhww/Veyo) | Apple Silicon 主力摄影与 10-bit 视频零拷贝暗房 | Swift 5 / SwiftUI / Metal / CoreImage / LibRaw |
| **iOS 移动端** | [`nhwwnhww/Veyo-Mobile`](https://github.com/nhwwnhww/Veyo-Mobile) | 便携挑片、快速调色与拍摄现场局域网接力 | Swift / SwiftUI / Metal / CoreImage |
| **Windows 桌面端** | [`nhwwnhww/Veyo-windows`](https://github.com/nhwwnhww/Veyo-windows) | Windows 台式机零拷贝暗房与三端无冲突协同 | C++20 / Qt 6 / OpenGL / LibRaw / FFmpeg |

---

## 工程目录

```text
Veyo/
├── Package.swift                 # SwiftPM 多模块定义（macOS 14+，Swift 5 语言模式）
├── project.yml                   # XcodeGen 工程唯一来源
├── Sources/
│   ├── CLibRaw/                  # Homebrew libraw C 模块桥接
│   ├── RawCore/                  # LibRaw 零拷贝 Metal 解码、CR3 解析与缩略图调度
│   ├── EditEngine/               # 16-bit 广色域照片管线、SmartStyleEnhancer、Catalog 与 LAN 同步协议
│   ├── VideoEngine/              # 10-bit Metal 视频渲染、CST / 3D LUT、示波器、时间线与硬件导出
│   ├── DevelopPanels/            # 纯 SwiftUI 暗房调色面板控件、曲线、色轮、直方图与触控板滑块
│   └── VeyoApp/                  # macOS 主应用入口、AppState / LANSyncManager 与暗房/视频工作台视图
├── Tests/                        # RawCore / EditEngine / VideoEngine / DevelopPanels / Integration 单测
├── Resources/                    # AppIcon.icns、Assets/veyo-logo.png、Info.plist 与中英文多语言资源
└── scripts/                      # check.sh、lint.sh、build_app.sh、release.sh 与图标生成脚本
```

---

## 构建与开发

### 环境要求

- **系统与芯片**：macOS 14.0+（Apple Silicon）
- **开发工具**：Xcode 16+、[XcodeGen](https://github.com/yonaskolb/XcodeGen)、Homebrew `libraw`

```bash
brew install libraw xcodegen
```

### 日常开发与验证

```bash
# 1. 生成 Xcode 工程并打开（project.yml 为唯一来源）
xcodegen generate
open Veyo.xcodeproj        # 选择 Veyo scheme，按 ⌘R 编译运行（应用内支持 ⌃⌥⌘R 增量重建并重启）

# 2. 架构红线检查 + 增量编译（低噪声校验闭环；加 --test 可同时跑单测）
./scripts/check.sh

# 3. 打包本地开发版或正式发布（自动更新版本号、README 与打 tag；按需附加 --dmg / --push）
./scripts/build_app.sh --quick
./scripts/release.sh <version> --note "本次更新说明" --dmg
```

---

## 核心设计原则

- **零拷贝（Zero-Copy）**：相册目录仅通过原始文件路径与 Security-Scoped Bookmarks 持久化索引与调色参数，绝不复制或改动原始 RAW/视频素材；RAW 解码与 10-bit 视频渲染热路径全程驻留 GPU。
- **跨端协议一致**：macOS、iOS 与 Windows 共享统一的 `_veyo-sync._tcp` 局域网同步协议、`.veyopack` 接力格式、预设结构与智能风格模板定义，确保三端无缝衔接。
- **低干扰专业暗房视觉**：统一采用低饱和度深空石墨（`#181B1D`）、雾面炭灰（`#24292D`）与蒂芙尼青（`#0ABAB5`）暗房视觉体系，将注意力聚焦于画面影调与色彩本身。

---

## 更新日志 (Changelog)

### v1.4.0
*On-Device Beat-Sync, Secondary Display Clean Feed, Video Shot Matching, EXIF Social Export, GPU Liquify & VSP v3 Parity*

- **端侧视频节拍卡点（Accelerate Beat-Sync）**：与 iOS 移动端算法 1:1 对齐，采用 `AVAssetReader` + `Accelerate/vDSP` 512 点 FFT 频谱通量、自相关 BPM 与 RMS 高潮点检测；支持一键智能进曲点、4 种卡点策略、毫秒偏移与单镜时长微调、鼓点交互启停、音轨鼓点/高潮可视化及一键非破坏性对齐时间线（支持 `⌘Z` 整体撤销）。
- **第二显示屏 / 监看副屏（`⌥⌘2`）**：新增独立无边框 Clean Feed 全屏监看窗口（自动识别外接校色屏 / iPad Sidecar），支持照片 16-bit 纯净监看、前后对比与主副屏联动选片，以及视频 10-bit 零拷贝纯净监看与「监看 + 示波器」组合视图，内置可持久化副屏设置。
- **多镜头一键匹配（Video Shot Matching）与视频调色升级**：支持将主镜头设为参考一键匹配单镜或时间线多选镜头；新增 GPU 氛围特效（黑柔高光 Bloom、胶片颗粒、暗角/防暗角）、12 套与移动端对齐的现代胶片风格 Look Presets 与批量复制粘贴调色（`⇧⌘C` / `⇧⌘V`）。
- **照片 EXIF 摄影相框、水印与社媒导出预设**：导出面板内置极简白边/暗色底栏 EXIF 摄影相框、自定义水印署名及小红书 3:4 / Instagram 4:5 / 朋友圈高清一键社媒预设。
- **内嵌 GPU Metal 液化工作台与批量 AI 同步**：支持 `512×512` 非破坏性液化、AI 多人脸美颜与 Phase 3 AI 美体、美颜 ↔ 美体双向人物锁定聚焦，以及跨图批量同步 AI 美颜/美体滑块并自动为目标图识别锚点。
- **智能选片、智慧模板、资源中心与快捷键自定义窗口（`⌘/`）**：新增 Leica 风格 1:1 人脸检视与相似人脸预估、6 套内置 Smart Templates 一键组装 V1 时间轴、本地与云端音乐库 + 统一资源中心（Asset Hub）、独立快捷键指南与录制自定义窗口，以及 VSP v3 三端局域网静默同步（含液化与视频氛围特效双向无损同步）。
