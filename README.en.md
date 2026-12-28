# RallyPaw 🐼🏸

<p align="center">
  <img src="assets/icons/icon_rallypaw_v1a.png" width="140" alt="RallyPaw Icon" />
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <strong>English</strong> · <a href="README.ja.md">日本語</a>
</p>

**RallyPaw** is a cross-platform on-device AI badminton Hawk-Eye analysis app built with **Flutter + ONNX Runtime Mobile + native hardware video codecs** (supporting Android / iOS / desktop development). All video decoding, AI inference, and chart exports run **100% offline on-device** with zero server uploads.

---

## ✨ Key Features

- **On-Device AI Pose & Shuttlecock Tracking**:
  - Integrates `onnxruntime-android` (ARM NEON + NNAPI) alongside a cross-platform C++ FFI core;
  - Supports **YOLO26-Pose (NMS-Free) / YOLO11-Pose / RTMPose / RTMO** 17-keypoint human pose estimation and **YOLO11-Ball** shuttlecock trajectory tracking;
  - Hybrid model delivery: **Plan A bundled offline models** (`yolo26n-pose.onnx` + `yolo11s-ball.onnx`) out of the box + **Plan B remote on-demand download with MD5 verification** reserved in `manifest.json`.
- **Automatic Court Detection & Homography Mapping**:
  - 8-DoF bidirectional homography mapping to standard badminton court coordinates (`6.10m × 13.40m`);
  - HSV green-court segmentation + white/yellow line mask + Hough line detection + 13-feature geometric & distance-field scoring;
  - One-tap auto-detection plus pinch-to-zoom 4-corner manual refinement and automatic blue Pose ROI generation.
- **Hardware Streaming Decode & Annotated H.264 Video Export**:
  - Android native `MediaExtractor + MediaCodec` sequential hardware decoding (eliminates `MediaMetadataRetriever` keyframe-only fallback);
  - Native `Canvas + MediaCodec (H.264) + MediaMuxer` rendering of player skeletons, gradient trajectories, 13 court lines, mini-court overlay, and live movement HUD with lossless original audio muxing;
  - One-tap export of annotated MP4 videos and 300 DPI charts to the device gallery (`Movies/RallyPaw/` and `Pictures/RallyPaw/`).
- **⚡ v1.0.1 Turbo Mode**:
  - **Video Frame Stride (`frameStride`)**: `1x (30fps)` / `2x (15fps)` / `3x (10fps)` frame skipping directly in the hardware decoder;
  - **Pose Inference Skipping (`poseInferenceInterval`)**: Run pose inference every `1 / 2 / 3 / 5` frames while reusing on-court player poses on intermediate frames (saves 67%–80% of pose compute);
  - **Parallel Multi-Core Inference**: Dedicated native `poseExecutor` + `ballExecutor` and per-session input buffers run Pose and Ball concurrently in a single MethodChannel call;
  - **Dynamic Local Ball ROI Tracking**: Predicts a local search crop around the active shuttle trajectory with automatic full-frame fallback on misses;
  - **Data-Only Fast Mode**: Optionally skips H.264 annotated video encoding to rapidly generate statistics, JSONL/JSON data, and high-res charts.
- **🎯 v1.0.2 Tactical Shot & Landing Analytics Charts**:
  - **Shuttlecock Landing & Trajectory Chart**: Multi-cue strike detection + altitude-compensated 2D court flight arcs with directional arrows, IN-court landings, OUT-of-court landings, and mid-rally return placements;
  - **Shot Hit-Point Distribution Chart**: Monocular height-parallax-corrected hit points with soft KDE density glow, speed-scaled markers, and front/mid/back court zone breakdown;
  - **Player Position at Hit Moment Chart**: Samples both players' court positions strictly at every strike moment (solid = hitter, ring = receiver) with mean base-position crosshairs;
  - Supports per-rally filtering, pinch-to-zoom, on-the-fly recomputation for older history entries, 300 DPI PNG gallery export, and structured `shot_analytics.json` export.
- **📊 v1.0.3 Tactical Efficiency & Shot Classification**:
  - **9-Grid Landing Zone Distribution**: Toggleable 3×3 dual-half percentage overlay on the court, 300 DPI 9-grid PNG export, normalized Shannon spread entropy, and out-of-bounds direction breakdown (baseline / left / right);
  - **Avg Movement Distance per Shot**: Compares integrated path distance per shot, reaction net displacement, and peak single-shot run between both players;
  - **Movement-to-Shot Efficiency (0–100)**: Transparent 3-pillar breakdown — Displacement Leverage (opponent forced run / self run), Step Directness Ratio, and Arrival Balance & Corner Pressure;
  - **8-Class Shot Classification & Serve Zones (1–5)**: Classifies Short Serve (Zones 1–3), Deep Serve (Zones 4–5), Clear, Drop, Smash, Drive, Lift, and Net Shot plus straight vs cross-court ratio.
- **⚡ v1.0.4 Shuttlecock Speed Measurement, Two-Phase Video Speed Box & UX Upgrades**:
  - **Initial Launch Speed Inversion & Missed-Shot Recovery**: Fuses a quadratic aerodynamic drag model (`L_drag ≈ 4.6m`) with early-window local perspective velocity to estimate broadcast-grade initial launch speed (`km/h`), plus middle opposite-return recovery and short net-shot recall improvements;
  - **Two-Phase Hardware Video Speed Box**: Renders the annotated H.264 video in a fast post-analytics hardware pass using the exact same source of truth as the Canvas Inspector and charts, showing hitter side, shot type, and launch speed in the corner HUD;
  - **Speed Dashboard & Interactive Controls**: Compact collapsible accordion tabs on the Stats view, segmented speed tabs with full shot-by-shot breakdown, Top 5 fastest leaderboard, 300 DPI `shuttle_speed_profile.png` export, Canvas Inspector **play/pause/0.25x–1.0x speed & quick shot-jump**, and **double-tap corner arrow-key fine-tuning**.
- **🌐 v1.0.5 Monocular 3D Trajectory & Offline Stroke Biomechanics**:
  - **MonoTrack 3D Physics Solver**: Implicitly decomposes focal length & camera extrinsics from the existing 4 court corners (zero extra calibration) and runs RK4 aerodynamic drag optimization to recover **3D initial velocity fusion**, **net clearance (cm)**, **apex height (m)**, and **smash launch angle (°)**, plus an interactive side-elevation 3D profile tab and 300 DPI `shuttle_3d_elevation.png` export;
  - **SmashMaster AI Offline Biomechanics Checkup**: Samples the 17-keypoint strike window on-device (with fallback for legacy history entries) to evaluate **elbow extension angle**, **relative contact height ratio**, **peak forearm snap velocity**, and **early preparation / torso rotation**, scoring 0–100 with trilingual coaching tips.
- **🚀 v1.0.6 YOLO26n-pose (NMS-Free) Pose Backbone Upgrade**:
  - Replaced bundled `yolo11n-pose.onnx` with edge-native **NMS-Free / DFL-Free `yolo26n-pose.onnx`** (`opset=17`, `ir_version=8`, `[1, 300, 57]` output), eliminating manual NMS post-processing overhead and speeding up on-device CPU inference;
  - Upgraded both Dart and Android Kotlin zero-copy pose decoders to auto-dispatch between YOLO26 `[1, N, 57]` and legacy YOLO11 `[1, 56, N]`, with dynamic ONNX input dimension inspection and buffer allocation.
- **Extensible Architecture & Localization**:
  - Unified `FrameStreamSource` abstraction with `RealtimeCameraStreamSource` ready for future live camera analysis;
  - Runtime hot-switchable **Chinese / English / Japanese** UI & charts, Material 3 Dark/Light/System themes.

---

## 🗺️ Roadmap

- **v1.0.0**: End-to-end on-device badminton analysis (YOLO11-Pose / YOLO11-Ball, auto court detection, MediaCodec decode/encode, heatmaps/scatter plots, trilingual UI).
- **v1.0.1**: **⚡ Turbo Mode** with video frame stride, pose frame-skipping, parallel Pose+Ball inference, dynamic local ball ROI, and optional skip-MP4 mode.
- **v1.0.2**: **Shuttlecock Landing & Trajectory Chart**, **Shot Hit-Point Distribution Chart**, and **Player Position at Hit Moment Chart**, plus 300 DPI PNG exports, `shot_analytics.json`, and Android Release R8 ProGuard keep rules.
- **v1.0.3**: **9-Grid Landing Zone Analysis**, **Avg Movement Distance per Shot**, **Movement-to-Shot Efficiency Comparison**, and **8-Class Shot Classification (with Serve Zones 1–5)**.
- **v1.0.4**: **Shuttlecock Initial Launch Speed Measurement**, **Two-Phase Exact Video Shot Speed Box**, **Canvas Inspector Playback & Shot Quick-Jump**, **Collapsible Accordion Stats Tabs**, and **Double-Tap Court Corner Arrow-Key Nudge**.
- **v1.0.5**: Distilled **MonoTrack** monocular 3D trajectory solver (net clearance, apex height, smash launch angle, side-elevation 3D profile) and **SmashMaster AI** offline 17-keypoint stroke biomechanics checkup (elbow extension, contact height ratio, snap velocity, preparation rate & coaching tips).
- **v1.0.6 (Current)**: Upgraded pose backbone to **YOLO26n-pose** (native NMS-Free `[1,300,57]`, DFL-free mobile acceleration) replacing `yolo11n-pose.onnx`, with dual-format decoders and dynamic input shape support.
- **v1.1.0 (Major Overhaul Planned)**: Redesigned PC client & brand-new cross-platform frontend UI, revised common data/sync protocol, multi-device interconnected analysis, and account system (TrackNet-Mobile & live camera scoreboard deferred to later milestones).

---

## 🧩 Project Structure

```text
RallyPaw/
├── assets/
│   ├── icons/              # 1024x1024 minimalist light iOS panda-shuttlecock icon
│   └── models/             # Plan A bundled ONNX models + Plan A/B manifest.json
├── android/                # Android project (minSdk 24, MediaCodec + ORT 1.17.1 + ProGuard)
├── ios/                    # iOS project (full 15-size AppIcon set)
├── native/                 # Cross-platform C++ FFI core (CMake)
├── lib/
│   ├── core/               # Constants, trilingual i18n dictionary, Material 3 theme
│   ├── domain/             # Domain models, interfaces, 1:1 ported CV & shot analytics engines
│   ├── data/               # Android/Desktop ONNX sessions, media codecs, repos, KDE/PNG export
│   ├── pipeline/           # Unified offline/realtime analysis pipeline controller
│   └── presentation/       # Riverpod providers, go_router, custom painters, 8 screens
└── test/                   # Unit tests, tactical chart tests, widget tests, real ONNX integration
```

---

## 🚀 Build & Test

```powershell
# 1. Install dependencies (add --offline in offline environments)
flutter pub get

# 2. Static analysis & test suite
dart analyze
flutter test

# 3. Build Android arm64 release APK
flutter build apk --release --target-platform android-arm64
```

## 📄 License

Licensed under the [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0).
