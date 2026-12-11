# RallyPaw 🐼🏸

<p align="center">
  <img src="assets/icons/icon_rallypaw_v1a.png" width="140" alt="RallyPaw Icon" />
</p>

**RallyPaw** 是一款基于 **Flutter + ONNX Runtime Mobile + 原生硬件编解码** 打造的跨平台端侧 AI 羽毛球鹰眼分析应用（支持 Android / iOS / 桌面开发联调），100% 本地离线运行，无需上传视频到服务器。

> 核心算法架构参考并兼容 [yo-WASSUP/Good-Badminton](https://github.com/yo-WASSUP/Good-Badminton)（Apache License 2.0），导出数据严格兼容 `schema_version: 1.0`。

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
  - 一键保存标注 MP4 / 300 DPI 热力图 / 散点图至手机相册（`Movies/RallyPaw/` 与 `Pictures/RallyPaw/`）。
- **面向未来扩展的清晰架构**：
  - 统一 `FrameStreamSource` 接口，已预留 `RealtimeCameraStreamSource` 实时相机/推流分析管线；
  - 支持 **中文 / English / 日本語** 三语运行时无重启切换，Material 3 深色/浅色/跟随系统主题。

---

## 🧩 目录结构

```text
RallyPaw/
├── assets/
│   ├── icons/              # 1024x1024 极简浅色系 iOS 风格大熊猫羽球图标
│   └── models/             # 方案 A 内置 ONNX 模型 + 方案 A/B 统一 manifest.json
├── android/                # Android 工程（minSdk 24, MediaCodec 编解码 + ORT 1.17.1 桥接）
├── ios/                    # iOS 工程（含全套 15 尺寸 AppIcon）
├── native/                 # 跨平台 C++ FFI 核心底座（CMake）
├── lib/
│   ├── core/               # 常量、三语字典、Material 3 主题
│   ├── domain/             # 领域模型、接口抽象、1:1 移植核心算法
│   ├── data/               # Android/Desktop ONNX 会话、媒体解码、仓储、KDE/PNG 导出
│   ├── pipeline/           # 离线/实时统一分析流水线总控器
│   └── presentation/       # Riverpod 状态、go_router 路由、自定义绘制器、8 大页面
└── test/                   # 核心算法单元测试、Widget 测试、真实 ONNX 集成测试
```

---

## 🚀 开发与编译

```powershell
# 1. 安装依赖（离线环境可加 --offline）
flutter pub get

# 2. 静态检查与单元测试
dart analyze
flutter test

# 3. 编译 Android arm64 调试包
flutter build apk --debug --target-platform android-arm64
```

## 📄 许可证

本项目遵循 [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0)。
