# RallyPaw 🐼🏸

<p align="center">
  <img src="assets/icons/icon_rallypaw_v1a.png" width="140" alt="RallyPaw Icon" />
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <a href="README.en.md">English</a> · <strong>日本語</strong>
</p>

**RallyPaw** は **Flutter + ONNX Runtime Mobile + ネイティブハードウェア動画コーデック** をベースに構築されたクロスプラットフォーム対応のオンデバイス AI バドミントン・ホークアイ分析アプリです（Android / iOS / デスクトップ開発に対応）。動画デコード・AI 推論・統計図出力のすべてが **端末内 100% オフライン** で完結し、サーバーへの動画アップロードは一切行いません。

> コアアルゴリズムは [yo-WASSUP/Good-Badminton](https://github.com/yo-WASSUP/Good-Badminton)（Apache License 2.0）を参考に設計され、`schema_version: 1.0` のデータ形式に完全互換しています。

---

## ✨ 主な機能

- **オンデバイス AI 姿勢推定 & シャトル追跡**：
  - `onnxruntime-android`（ARM NEON + NNAPI）およびクロスプラットフォーム C++ FFI 基盤を統合；
  - **YOLO11-Pose / RTMPose / RTMO** による 17 関節姿勢推定と **YOLO11-Ball** による高速シャトル追跡をサポート；
  - ハイブリッドモデル管理：**プラン A（軽量モデル内蔵・即時オフライン動作）**（`yolo11n-pose.onnx` + `yolo11s-ball.onnx`）＋ **プラン B（オンデマンドダウンロード & MD5 検証対応の予約構造）**。
- **コート自動検出 & ホモグラフィ座標変換**：
  - 標準バドミントンコート（`6.10m × 13.40m`）への 8-DoF 双方向ホモグラフィ変換；
  - HSV 緑コート領域抽出 + 白/黄ラインマスク + Hough 直線検出 + 13 指標の幾何・距離場スコアリング；
  - ワンタップ自動検出およびピンチズーム対応の 4 隅手動微調整、姿勢推定用 ROI の自動生成。
- **ハードウェア連続デコード & アノテーション付き H.264 動画出力**：
  - Android ネイティブ `MediaExtractor + MediaCodec` による高速シーケンシャルデコード；
  - `Canvas + MediaCodec (H.264) + MediaMuxer` により骨格・グラデーション軌跡・コート 13 ライン・ミニコート・リアルタイム統計 HUD を描画し、元の音声トラックを劣化なく合成；
  - 出力 MP4 や 300 DPI 高解像度チャートをワンタップで端末ギャラリー（`Movies/RallyPaw/`・`Pictures/RallyPaw/`）へ保存。
- **⚡ v1.0.1 ターボモード（Turbo Mode）**：
  - **動画フレーム間隔（`frameStride`）**：デコーダ側で `1x (30fps)` / `2x (15fps)` / `3x (10fps)` の間引き処理に対応；
  - **姿勢推定スキップ間隔（`poseInferenceInterval`）**：`1 / 2 / 3 / 5` フレーム間隔で姿勢推定を実行し中間フレームは直前姿勢を再利用（姿勢推論負荷を 67%〜80% 削減）；
  - **マルチコア並列推論**：Android ネイティブで独立した `poseExecutor` / `ballExecutor` とセッション専用バッファを用意し、1 回の MethodChannel 呼び出しで Pose + Ball を並列推論；
  - **動的ローカル ROI シャトル追跡**：軌道予測点周辺を局所クロップして検出し、ロスト時は自動で全画面探索にフォールバック；
  - **データ専用高速モード**：H.264 動画再エンコードをスキップし、統計データと各種チャートのみを高速生成可能。
- **🎯 v1.0.2 タクティカル打点・落下点統計チャート**：
  - **シャトル落下点・軌道統計図**：多角的打点検出と高度視差補正を施した 2D コート飛行軌跡に方向矢印を付与し、イン落下点・アウト落下点・ラリー中の返球打点を可視化；
  - **打点分布統計図**：単眼カメラの高度視差を補正した打点位置を KDE 密度グラデーション付きで表示し、選手別・前衛/中衛/後衛の打点比率を集計；
  - **打撃瞬間の選手ポジション図**：各打撃瞬間における打撃側（塗りつぶし）とレシーブ側（枠線）のコート位置をプロットし、平均ホームポジション重心をクロスヘアで表示；
  - ラリー別フィルタ、ピンチズーム、過去履歴からの即時再計算、300 DPI PNG 出力および `shot_analytics.json` 出力に対応。
- **将来の拡張に備えたクリーンな設計**：
  - 統一 `FrameStreamSource` インターフェースを採用し、将来のリアルタイムカメラ分析向け `RealtimeCameraStreamSource` を予約済み；
  - 再起動不要の **中国語 / English / 日本語** 3 言語切替と Material 3 ダーク/ライト/システムテーマに対応。

---

## 🗺️ ロードマップ（Roadmap）

- **v1.0.0**：オンデバイス AI バドミントン分析の基本パイプライン（YOLO11-Pose / YOLO11-Ball、コート自動検出、MediaCodec 入出力、ヒートマップ・散布図、3 言語 UI）。
- **v1.0.1**：**⚡ ターボモード** を追加（フレーム間引き、姿勢スキップ推論、Pose+Ball 並列推論、動的ローカル ROI 追跡、MP4 スキップモード）。
- **v1.0.2（最新バージョン）**：**シャトル落下点・軌道統計図**、**打点分布統計図**、**打撃瞬間の選手ポジション図** を追加し、300 DPI PNG 出力・`shot_analytics.json`・Android Release R8 ProGuard 保持ルールを整備。

---

## 🧩 ディレクトリ構成

```text
RallyPaw/
├── assets/
│   ├── icons/              # 1024x1024 ミニマルライト系 iOS 風パンダ×シャトルアイコン
│   └── models/             # プラン A 内蔵 ONNX モデル + プラン A/B 共通 manifest.json
├── android/                # Android プロジェクト（minSdk 24, MediaCodec + ORT 1.17.1 + ProGuard）
├── ios/                    # iOS プロジェクト（全 15 サイズ AppIcon 完備）
├── native/                 # クロスプラットフォーム C++ FFI コア（CMake）
├── lib/
│   ├── core/               # 定数、3 言語辞書、Material 3 テーマ
│   ├── domain/             # ドメインモデル、抽象インターフェース、アルゴリズム・打点分析エンジン
│   ├── data/               # Android/Desktop ONNX セッション、メディア処理、リポジトリ、PNG 出力
│   ├── pipeline/           # オフライン/リアルタイム統一分析パイプライン
│   └── presentation/       # Riverpod 状態管理、go_router、カスタムペインター、8 画面
└── test/                   # コアアルゴリズム、タクティカル図、Widget、実 ONNX 統合テスト
```

---

## 🚀 ビルド & テスト

```powershell
# 1. 依存パッケージ取得（オフライン環境では --offline を付与）
flutter pub get

# 2. 静的解析・全テスト実行
dart analyze
flutter test

# 3. Android arm64 リリース APK ビルド
flutter build apk --release --target-platform android-arm64
```

## 📄 ライセンス

本プロジェクトは [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0) に準拠しています。
