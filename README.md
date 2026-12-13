# RallyPaw 🐼🏸

<p align="center">
  <img src="assets/icons/icon_rallypaw_v1a.png" width="140" alt="RallyPaw Icon" />
</p>

<p align="center">
  <strong>简体中文</strong> · <a href="README.en.md">English</a> · <a href="README.ja.md">日本語</a>
</p>

**RallyPaw** 是一款基于 **Flutter + ONNX Runtime Mobile + 原生硬件编解码** 打造的跨平台端侧 AI 羽毛球鹰眼分析应用（支持 Android / iOS / 桌面开发联调），100% 本地离线运行，无需上传视频到服务器。

---

## ✨ 核心功能

- **端侧 AI 姿态与球路追踪**：
  - 集成 `onnxruntime-android`（ARM NEON + NNAPI）及跨平台 C++ FFI 底座；
  - 支持 **YOLO11-Pose / RTMPose / RTMO** 17 关键点人体姿态检测与 **YOLO11-Ball** 羽毛球轨迹追踪；
  - 混合模型资产策略：**方案 A 内置轻量模型开箱离线可用**（`yolo11n-pose.onnx` + `yolo11s-ball.onnx`）+ **方案 B 云端按需下载与 MD5 校验预留**。
- **球场自动检测与坐标映射**：
  - 8-DoF 单应性矩阵正逆映射（标准羽毛球场 `6.10m × 13.40m`）；
  - HSV 绿地主连通域 + 白/黄线掩码 + Hough 线段检测 + 13 维几何/距离场综合评分；
  - 支持一键自动检测 + 双指缩放 4 角点手动微调，自动生成蓝色姿态检测 ROI。
- **硬件流式解码 & 带标注 H.264 视频导出**：
  - Android 原生 `MediaExtractor + MediaCodec` 顺序硬件解码（彻底避免 `MediaMetadataRetriever` 退化回关键帧问题）；
  - Android 原生 `Canvas + MediaCodec (H.264) + MediaMuxer` 实时绘制骨架、渐变轨迹、球场 13 线、迷你球场与实时运动 HUD，并无损合流原视频音轨；
  - 一键保存标注 MP4 / 300 DPI 热力图 / 散点图 / 技战术统计图至手机相册（`Movies/RallyPaw/` 与 `Pictures/RallyPaw/`）。
- **⚡ v1.0.1 极速模式（Turbo Mode）**：
  - **视频抽帧步长（`frameStride`）**：支持 `1x (30fps)` / `2x (15fps)` / `3x (10fps)` 硬件解码端直接跳帧；
  - **姿态跳帧推理（`poseInferenceInterval`）**：支持 `1 / 2 / 3 / 5` 帧间隔推理，中间帧自动复用上帧场内球员姿态，节省高达 67%~80% 的姿态推理耗时；
  - **双模型多核并行推理**：Android 原生独立 `poseExecutor` + `ballExecutor` 与每会话独立缓冲区，单次 MethodChannel 并发完成 Pose + Ball 前向推理；
  - **动态局部 ROI 追球**：锁定羽毛球轨迹后仅在预测点附近局部窗口检测（放大高速小球），丢球时自动无缝回退整帧搜索；
  - **纯数据极速模式**：支持跳过 H.264 标注视频重编码，直接高速生成检测数据、运动统计与高清图表。
- **🎯 v1.0.2 技战术击球与落点统计图**：
  - **羽毛球落点轨迹统计图**：融合多线索击球检测与高空视差补偿飞行弧线投影，直观展示逐拍球路方向、界内落点、界外落点与回合回球落区；
  - **击球点空间分布统计图**：结合单目高度视差修正与密度底纹，按上下场球员展示击球点分布、力度尺度与前/中/后场占比；
  - **击球瞬间球员位置统计图**：精准采样每次击球瞬间的击球方（实心）与接球方（空心）真实站位，并标注双方平均回位重心十字靶标；
  - 支持按回合筛选、双指缩放、历史记录即时重算，以及 300 DPI 高清 PNG 相册导出与 `shot_analytics.json` 结构化数据导出。
- **📊 v1.0.3 战术效率与球种深度对比**：
  - **九宫格落点占比分析**：双半场 3×3 九宫格落点热格叠加（支持一键开关与 300 DPI 九宫格 PNG 导出）、归一化香农分散度熵及底线/左右边线出界归因；
  - **平均击球移动距离对比**：同时统计单拍累计路径距离（含回中+启动）、接球启动净位移与单拍峰值跑动；
  - **移动击球效率对比（0–100）**：透明拆解「调动杠杆比（对手移动/自身移动）+ 步法直达率 + 到位稳态与落点压迫质量」三维效率；
  - **8 类球种分类与发球 1~5 号区**：自动识别发小球（1/2/3 号区）、发后场球（4/5 号区）、高远球、吊球、杀球、平抽挡、挑球、网前球及直线/斜线占比。
- **面向未来扩展的清晰架构**：
  - 统一 `FrameStreamSource` 接口，已预留 `RealtimeCameraStreamSource` 实时相机/推流分析管线；
  - 支持 **中文 / English / 日本語** 三语运行时无重启切换，Material 3 深色/浅色/跟随系统主题。

---

## 🗺️ 版本规划（Roadmap）

- **v1.0.0**：端侧 AI 羽毛球基础分析闭环（YOLO11-Pose / YOLO11-Ball、球场自动检测、MediaCodec 硬件编解码、热力图/散点图与三语 UI）。
- **v1.0.1**：新增 **⚡ 极速模式（Turbo Mode）**，集成视频抽帧步长、姿态跳帧推理、原生双模型多核并行、动态局部球 ROI 追踪与可选跳过 MP4 编码。
- **v1.0.2**：新增 **羽毛球落点轨迹统计图**、**击球点时空分布统计图** 及 **击球瞬间球员站位统计图**，配套 300 DPI PNG 导出、`shot_analytics.json` 与 Release R8 ProGuard 保留规则。
- **v1.0.3（当前版本）**：新增 **九宫格落点占比分析**、**平均击球移动距离对比**、**移动击球效率三维对比** 与 **8 类球种分类（含发球 1~5 号区细分）**。
- **v1.1.0（规划中）**：个人专项靶区训练考核、17 关键点击球动作体检与多场个人成长档案。

---

## 🧩 目录结构

```text
RallyPaw/
├── assets/
│   ├── icons/              # 1024x1024 极简浅色系 iOS 风格大熊猫羽球图标
│   └── models/             # 方案 A 内置 ONNX 模型 + 方案 A/B 统一 manifest.json
├── android/                # Android 工程（minSdk 24, MediaCodec 编解码 + ORT 1.17.1 桥接 + ProGuard）
├── ios/                    # iOS 工程（含全套 15 尺寸 AppIcon）
├── native/                 # 跨平台 C++ FFI 核心底座（CMake）
├── lib/
│   ├── core/               # 常量、三语字典、Material 3 主题
│   ├── domain/             # 领域模型、接口抽象、1:1 移植核心算法与击球落点引擎
│   ├── data/               # Android/Desktop ONNX 会话、媒体解码、仓储、KDE/PNG 导出
│   ├── pipeline/           # 离线/实时统一分析流水线总控器
│   └── presentation/       # Riverpod 状态、go_router 路由、自定义绘制器、8 大页面
└── test/                   # 核心算法单元测试、技战术图表测试、Widget 测试、真实 ONNX 集成测试
```

---

## 🚀 开发与编译

```powershell
# 1. 安装依赖（离线环境可加 --offline）
flutter pub get

# 2. 静态检查与单元测试
dart analyze
flutter test

# 3. 编译 Android arm64 正式包
flutter build apk --release --target-platform android-arm64
```

## 📄 许可证

本项目遵循 [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0)。
