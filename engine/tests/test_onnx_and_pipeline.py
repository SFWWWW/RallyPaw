"""End-to-end tests for bundled ONNX models, doubles tracking, 3D/biomechanics, plugins, and PyAV."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import numpy as np
import rallypaw_core

from rallypaw_engine.models.v2 import JobConfigV2, StreamEventV2
from rallypaw_engine.pipeline.runner import AnalysisPipelineRunner
from rallypaw_engine.pipeline.storage import load_session_bundle
from rallypaw_engine.plugins.sdk import (
    BallDetection,
    DetectorPlugin,
    PipelineContext,
    PluginDescriptor,
    PoseDetection,
    RawVideoFrame,
)
from rallypaw_engine.runtime.onnx_runner import OnnxYoloBallDetector, OnnxYoloPoseDetector
from rallypaw_engine.runtime.video_io import InMemoryFrameSource, PyAVFrameSource, write_synthetic_mp4

REPO_ROOT = Path(__file__).resolve().parents[2]
MODELS_DIR = REPO_ROOT / "assets" / "models"


def _make_coco17(cx: float, foot_y: float, height: float = 160.0, right_arm_raised: bool = True) -> list[tuple[float, float, float]]:
    head_y = foot_y - height
    sh_y = foot_y - height * 0.78
    hip_y = foot_y - height * 0.45
    knee_y = foot_y - height * 0.22
    rw_y = sh_y - 45.0 if right_arm_raised else sh_y + 35.0
    re_y = sh_y - 22.0 if right_arm_raised else sh_y + 18.0
    return [
        (cx, head_y, 0.95),
        (cx - 4, head_y - 3, 0.9),
        (cx + 4, head_y - 3, 0.9),
        (cx - 8, head_y, 0.85),
        (cx + 8, head_y, 0.85),
        (cx - 18, sh_y, 0.94),
        (cx + 18, sh_y, 0.95),
        (cx - 24, sh_y + 24, 0.91),
        (cx + 26, re_y, 0.93),
        (cx - 28, sh_y + 48, 0.90),
        (cx + 34, rw_y, 0.95),
        (cx - 12, hip_y, 0.92),
        (cx + 12, hip_y, 0.92),
        (cx - 12, knee_y, 0.90),
        (cx + 12, knee_y, 0.90),
        (cx - 12, foot_y, 0.92),
        (cx + 12, foot_y, 0.92),
    ]


class SyntheticDoublesDetector(DetectorPlugin):
    descriptor = PluginDescriptor(
        plugin_id="test.synthetic.doubles",
        version="1.0.0",
        kind="detector",
    )

    def __init__(self, mapper: rallypaw_core.CourtMapper, cam: rallypaw_core.MonocularCourtCamera) -> None:
        self.mapper = mapper
        self.cam = cam
        # Precompute a 2-shot rally (smash upper -> lower, then clear lower -> upper)
        t1 = [i * (1.0 / 30.0) for i in range(15)]
        self.seg1 = rallypaw_core.integrate_rk4(2.2, 3.6, 2.50, 2.5, 22.0, -3.5, 4.6, t1)
        t2 = [i * (1.0 / 30.0) for i in range(15)]
        end1 = self.seg1[-1]
        self.seg2 = rallypaw_core.integrate_rk4(end1[0], end1[1], 1.10, -2.0, -14.0, 9.5, 5.0, t2)

    def detect(self, frame: RawVideoFrame, ctx: PipelineContext) -> dict[str, list[Any]]:
        idx = frame.frame_index
        # 4 players on court (2 upper, 2 lower) with slight movement
        shift = 0.03 * idx
        court_players = [
            (2.2 + shift * 0.3, 3.6),   # upper front
            (4.5 - shift * 0.2, 1.8),   # upper back
            (2.0 + shift * 0.2, 9.2),   # lower front
            (4.3 - shift * 0.3, 11.4),  # lower back
        ]
        poses: list[PoseDetection] = []
        for cx_m, cy_m in court_players:
            u, v = self.mapper.court_to_image(cx_m, cy_m, False)
            h = 120.0 if cy_m < 6.7 else 180.0
            kps = _make_coco17(u, v, height=h, right_arm_raised=(idx % 4 != 0))
            poses.append(
                PoseDetection(
                    bbox=(u - 30, v - h, u + 30, v),
                    confidence=0.95,
                    keypoints=kps,
                )
            )

        balls: list[BallDetection] = []
        if 0 <= idx < len(self.seg1):
            x, y, z, _ = self.seg1[idx]
            proj = self.cam.project(x, y, z)
            if proj is not None:
                balls.append(BallDetection(center=proj, bbox=(proj[0] - 5, proj[1] - 5, proj[0] + 5, proj[1] + 5), confidence=0.92))
        elif len(self.seg1) <= idx < len(self.seg1) + len(self.seg2):
            x, y, z, _ = self.seg2[idx - len(self.seg1)]
            proj = self.cam.project(x, y, z)
            if proj is not None:
                balls.append(BallDetection(center=proj, bbox=(proj[0] - 5, proj[1] - 5, proj[0] + 5, proj[1] + 5), confidence=0.90))

        return {"poses": poses, "balls": balls}


def test_real_bundled_onnx_models_load_and_infer() -> None:
    pose_path = MODELS_DIR / "yolo26n-pose.onnx"
    ball_path = MODELS_DIR / "yolo11s-ball.onnx"
    assert pose_path.exists() and ball_path.exists()

    pose_det = OnnxYoloPoseDetector(pose_path)
    ball_det = OnnxYoloBallDetector(ball_path)
    assert (pose_det.input_h, pose_det.input_w) == (640, 640)
    assert (ball_det.input_h, ball_det.input_w) == (640, 640)

    dummy = np.full((360, 640, 3), 80, dtype=np.uint8)
    assert isinstance(pose_det.detect_image(dummy), list)
    assert isinstance(ball_det.detect_image(dummy), list)


def test_doubles_pipeline_with_mock_research_plugins_and_parquet_roundtrip(tmp_path: Path) -> None:
    corners = [(320.0, 120.0), (960.0, 120.0), (1140.0, 640.0), (140.0, 640.0)]
    mapper = rallypaw_core.CourtMapper(corners)
    cam = rallypaw_core.MonocularCourtCamera.from_court_mapper(mapper, 1280.0, 720.0)

    raw_frames = [np.zeros((720, 1280, 3), dtype=np.uint8) for _ in range(30)]
    source = InMemoryFrameSource(raw_frames, fps=30.0)
    detector = SyntheticDoublesDetector(mapper, cam)

    emitted: list[StreamEventV2] = []
    cfg = JobConfigV2(
        match_format="doubles",
        corners=corners,
        frame_storage_format="parquet",
        enabled_plugins=["mock.research.sync", "mock.research.aoi", "mock.research.sink"],
    )

    runner = AnalysisPipelineRunner()
    manifest, frames, analytics, assets = runner.run(
        source=source,
        detectors=[detector],
        config=cfg,
        output_dir=tmp_path,
        session_id="sess_test_doubles",
        on_event=emitted.append,
        stream_emit_hz=15.0,
    )

    assert len(frames) == 30
    assert len(frames[10].entities) == 4
    roles = {e.role for e in frames[10].entities}
    assert roles == {"doubles_front", "doubles_back"}
    assert all(e.keypoints is not None and len(e.keypoints) == 17 for e in frames[10].entities)

    # Verify mock research plugins ran zero-invasively
    assert manifest.cameras[0].clock_sync.method == "sync_led"
    assert "mock_sync" in manifest.extensions
    assert "mock_aoi" in frames[10].entities[0].extensions
    assert "mock_aoi" in analytics.extensions
    assert (tmp_path / "sess_test_doubles" / "plugin_mock_bridge_summary.json").exists()

    # Verify 10-15 Hz streaming events were emitted
    vision_events = [e for e in emitted if e.event_type == "vision_frame"]
    assert 10 <= len(vision_events) <= 20

    # Verify analytics, causal shot_id, Rust 3D trajectory, and full 17-kp biomechanics
    assert analytics.summary.total_hits >= 2
    assert analytics.summary.total_shots >= 2
    assert any(s.trajectory_3d is not None for s in analytics.shots)
    assert all(b.used_full_keypoints for b in analytics.biomechanics.samples)

    # Verify Parquet bundle roundtrip and Rust validation
    bundle_dir = tmp_path / "sess_test_doubles"
    m2, f2, a2, as2 = load_session_bundle(bundle_dir)
    assert m2.session_id == "sess_test_doubles"
    assert len(f2) == 30
    assert a2.summary.total_shots == analytics.summary.total_shots
    assert len(as2.assets) == len(assets.assets)
    rallypaw_core.validate_manifest_json((bundle_dir / "manifest.json").read_text(encoding="utf-8"))
    rallypaw_core.validate_assets_json((bundle_dir / "assets.json").read_text(encoding="utf-8"))


def test_pyav_synthetic_mp4_offline_and_annotated_render(tmp_path: Path) -> None:
    mp4_path = write_synthetic_mp4(tmp_path / "sample.mp4", width=640, height=360, fps=30, num_frames=12)
    corners = [(140.0, 70.0), (500.0, 70.0), (560.0, 320.0), (80.0, 320.0)]
    mapper = rallypaw_core.CourtMapper(corners)
    cam = rallypaw_core.MonocularCourtCamera.from_court_mapper(mapper, 640.0, 360.0)

    runner = AnalysisPipelineRunner()
    cfg = JobConfigV2(
        match_format="doubles",
        source_uri=str(mp4_path),
        corners=corners,
        frame_storage_format="jsonl.zst",
        render_annotated_video=True,
    )
    manifest, frames, _, assets = runner.run(
        source=PyAVFrameSource(mp4_path),
        detectors=[SyntheticDoublesDetector(mapper, cam)],
        config=cfg,
        output_dir=tmp_path / "sessions",
        session_id="sess_pyav_test",
        source_video_path=mp4_path,
    )
    assert len(frames) == 12
    assert any(a.kind == "annotated_video" for a in assets.assets)
    assert (tmp_path / "sessions" / manifest.session_id / "annotated.mp4").stat().st_size > 0
    # Verify jsonl.zst reload
    _, reloaded_frames, _, _ = load_session_bundle(tmp_path / "sessions" / manifest.session_id)
    assert len(reloaded_frames) == 12
