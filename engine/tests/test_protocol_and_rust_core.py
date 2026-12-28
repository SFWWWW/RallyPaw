"""Contract tests covering Protocol v2.0 JSON Schemas, Pydantic v2 models, and Rust rallypaw_core."""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

import pytest
import rallypaw_core

from rallypaw_engine.models.v2 import (
    AnalyticsV2,
    AssetsManifestV2,
    DiscoveryAnnouncementV2,
    FrameV2,
    JobV2,
    ManifestV2,
    StreamEventV2,
)

REPO_ROOT = Path(__file__).resolve().parents[2]
FIXTURES_DIR = REPO_ROOT / "protocol" / "v2" / "fixtures"
VALIDATOR_SCRIPT = REPO_ROOT / "protocol" / "v2" / "tools" / "validate_and_codegen.py"


def test_protocol_v2_schema_validator_script_passes() -> None:
    proc = subprocess.run(
        [sys.executable, str(VALIDATOR_SCRIPT)],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr


def test_pydantic_and_rust_core_validate_all_golden_fixtures() -> None:
    manifest_raw = (FIXTURES_DIR / "manifest_doubles_multicam.json").read_text(encoding="utf-8")
    frame_raw = (FIXTURES_DIR / "frame_doubles_full_kps.json").read_text(encoding="utf-8")
    analytics_raw = (FIXTURES_DIR / "analytics_doubles.json").read_text(encoding="utf-8")
    assets_raw = (FIXTURES_DIR / "assets_sample.json").read_text(encoding="utf-8")
    job_raw = (FIXTURES_DIR / "job_sample.json").read_text(encoding="utf-8")
    event_raw = (FIXTURES_DIR / "stream_event_sample.json").read_text(encoding="utf-8")
    pairing_raw = (FIXTURES_DIR / "pairing_sample.json").read_text(encoding="utf-8")

    manifest = ManifestV2.model_validate_json(manifest_raw)
    frame = FrameV2.model_validate_json(frame_raw)
    analytics = AnalyticsV2.model_validate_json(analytics_raw)
    assets = AssetsManifestV2.model_validate_json(assets_raw)
    JobV2.model_validate_json(job_raw)
    StreamEventV2.model_validate_json(event_raw)
    DiscoveryAnnouncementV2.model_validate_json(pairing_raw)

    assert manifest.match_format == "doubles"
    assert len(manifest.cameras) == 2
    assert len(frame.entities) == 4
    assert analytics.active_speed_segment_at_frame(130) is not None
    assert len(assets.assets) == 2

    # Rust core validator roundtrip
    assert json.loads(rallypaw_core.validate_manifest_json(manifest_raw))["session_id"] == manifest.session_id
    assert json.loads(rallypaw_core.validate_frame_json(frame_raw))["frame_index"] == 120
    assert len(json.loads(rallypaw_core.validate_assets_json(assets_raw))["assets"]) == 2


def test_rust_court_mapper_and_monocular_3d_zero_ground_drift() -> None:
    corners = [(540.0, 220.0), (1380.0, 220.0), (1660.0, 940.0), (260.0, 940.0)]
    mapper = rallypaw_core.CourtMapper(corners)
    assert len(mapper.overlay_lines()) == 13

    img = mapper.court_to_image(3.05, 6.70, False)
    back = mapper.image_to_court(img[0], img[1], False)
    assert abs(back[0] - 3.05) < 1e-8
    assert abs(back[1] - 6.70) < 1e-8

    cam = rallypaw_core.MonocularCourtCamera.from_court_mapper(mapper, 1920.0, 1080.0)
    # Zero ground drift on all 4 corners (z = 0)
    expected = [(0.0, 0.0, corners[0]), (6.10, 0.0, corners[1]), (6.10, 13.40, corners[2]), (0.0, 13.40, corners[3])]
    for cx, cy, (ex, ey) in expected:
        u, v = cam.project(cx, cy, 0.0)
        assert abs(u - ex) < 1e-6
        assert abs(v - ey) < 1e-6

    # Synthetic RK4 smash solve via PyO3
    times = [i * 0.04 for i in range(12)]
    gt = rallypaw_core.integrate_rk4(2.5, 3.5, 2.55, 2.5, 42.0, -5.5, 4.6, times)
    obs = [(t, *cam.project(x, y, z)) for (x, y, z, t) in gt]
    end_x, end_y = gt[-1][0], gt[-1][1]
    prof = rallypaw_core.solve_shot_3d(cam, obs, (2.5, 3.5), (end_x, end_y), "smash", False, 720.0)
    assert prof is not None
    assert prof["reprojection_error_px"] < 10.0
    assert prof["launch_speed_3d_kmh"] > 100.0
    assert prof["net_clearance_m"] is not None


def test_rust_clock_sync_ntp_and_optical_led() -> None:
    offset_us, rtt_us = rallypaw_core.compute_four_timestamp_sync(
        1_000_000, 6_000_600, 6_000_800, 1_001_400
    )
    assert offset_us == pytest.approx(5_000_000.0)
    assert rtt_us == pytest.approx(1_200.0)

    luma = [20.0] * 120
    luma[15] = 220.0
    luma[75] = 230.0
    pulses = rallypaw_core.detect_sync_led_pulses(luma, 30.0, 4.0, 1.0)
    assert pulses == [500_000, 2_500_000]

    master = [int(round(p * 1.00004 + 1_735_327_800_000_000)) for p in pulses]
    model = rallypaw_core.fit_sync_alignment(pulses, master)
    assert model.scale == pytest.approx(1.00004, abs=1e-7)
    assert model.residual_ms < 0.01
    assert model.map_to_master_us(pulses[1]) == master[1]
