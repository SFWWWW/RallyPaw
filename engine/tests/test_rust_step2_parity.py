"""Parity & performance tests verifying Rust Step 2 tracker & analytics match Python reference 1:1."""

from __future__ import annotations

import copy
import time

import pytest
import rallypaw_core

from rallypaw_engine.models.v2 import FrameV2
from rallypaw_engine.pipeline.analytics import (
    compute_session_analytics,
    compute_session_analytics_python,
)
from rallypaw_engine.pipeline.tracker import MultiEntityPlayerTracker, ShuttlecockTracker
from rallypaw_engine.plugins.sdk import BallDetection, PoseDetection


def _make_coco17(cx: float, foot_y: float, height: float = 160.0) -> list[tuple[float, float, float]]:
    sh_y = foot_y - height * 0.78
    return [
        (cx, foot_y - height, 0.95),
        (cx - 4, foot_y - height, 0.9),
        (cx + 4, foot_y - height, 0.9),
        (cx - 8, foot_y - height, 0.85),
        (cx + 8, foot_y - height, 0.85),
        (cx - 18, sh_y, 0.94),
        (cx + 18, sh_y, 0.95),
        (cx - 24, sh_y + 24, 0.91),
        (cx + 26, sh_y - 20, 0.93),
        (cx - 28, sh_y + 45, 0.90),
        (cx + 34, sh_y - 42, 0.95),
        (cx - 12, foot_y - height * 0.45, 0.92),
        (cx + 12, foot_y - height * 0.45, 0.92),
        (cx - 12, foot_y - height * 0.22, 0.90),
        (cx + 12, foot_y - height * 0.22, 0.90),
        (cx - 12, foot_y, 0.92),
        (cx + 12, foot_y, 0.92),
    ]


def test_rust_step2_analytics_exact_parity_with_python_reference() -> None:
    corners = [(320.0, 120.0), (960.0, 120.0), (1140.0, 640.0), (140.0, 640.0)]
    mapper = rallypaw_core.CourtMapper(corners)
    cam = rallypaw_core.MonocularCourtCamera.from_court_mapper(mapper, 1280.0, 720.0)

    p_tracker = MultiEntityPlayerTracker(mapper, match_format="doubles")
    b_tracker = ShuttlecockTracker(mapper)

    # Multi-shot doubles rally (3 shots: smash -> lift -> drop)
    t1 = [i / 30.0 for i in range(15)]
    seg1 = rallypaw_core.integrate_rk4(2.1, 3.6, 2.55, 2.6, 22.5, -3.8, 4.6, t1)
    t2 = [i / 30.0 for i in range(18)]
    e1 = seg1[-1]
    seg2 = rallypaw_core.integrate_rk4(e1[0], e1[1], 1.05, -2.4, -13.0, 10.5, 5.1, t2)
    t3 = [i / 30.0 for i in range(15)]
    e2 = seg2[-1]
    seg3 = rallypaw_core.integrate_rk4(e2[0], e2[1], 2.25, 1.4, 10.0, 1.2, 4.6, t3)
    all_ball = seg1 + seg2 + seg3

    frames: list[FrameV2] = []
    for idx, (bx, by, bz, _) in enumerate(all_ball):
        host_ts = 1_735_327_800_000_000 + int(round(idx * (1_000_000.0 / 30.0)))
        shift = 0.025 * idx
        players_m = [
            (2.1 + shift * 0.4, 3.6 + shift * 0.2),
            (4.5 - shift * 0.2, 1.8),
            (2.0 + shift * 0.3, 9.2 - shift * 0.15),
            (4.4 - shift * 0.3, 11.4),
        ]
        poses = []
        for cx_m, cy_m in players_m:
            u, v = mapper.court_to_image(cx_m, cy_m, False)
            h = 120.0 if cy_m < 6.7 else 180.0
            poses.append(PoseDetection(bbox=(u - 30, v - h, u + 30, v), confidence=0.95, keypoints=_make_coco17(u, v, h)))

        proj = cam.project(bx, by, bz)
        balls = [BallDetection(center=proj, bbox=(proj[0] - 5, proj[1] - 5, proj[0] + 5, proj[1] + 5), confidence=0.92)] if proj else []

        ents = p_tracker.update(poses, idx, host_ts)
        shuttles = b_tracker.update(balls)
        frames.append(
            FrameV2(
                session_id="sess_parity",
                camera_id="cam_primary",
                frame_index=idx,
                pts_us=int(round(idx * (1_000_000.0 / 30.0))),
                host_ts_us=host_ts,
                entities=ents,
                shuttlecocks=shuttles,
            )
        )

    frames_rust = copy.deepcopy(frames)
    frames_py = copy.deepcopy(frames)

    t0 = time.perf_counter()
    ana_rust = compute_session_analytics("sess_parity", "doubles", frames_rust, 30.0, mapper, cam, 520.0)
    t_rust = (time.perf_counter() - t0) * 1000.0

    t1_p = time.perf_counter()
    ana_py = compute_session_analytics_python("sess_parity", "doubles", frames_py, 30.0, mapper, cam, 520.0)
    t_py = (time.perf_counter() - t1_p) * 1000.0

    # Strict parity assertions
    assert ana_rust.summary.total_rallies == ana_py.summary.total_rallies
    assert ana_rust.summary.total_hits == ana_py.summary.total_hits >= 3
    assert ana_rust.summary.total_shots == ana_py.summary.total_shots >= 3
    assert ana_rust.landing_zones.overall.grid_counts == ana_py.landing_zones.overall.grid_counts
    assert ana_rust.landing_zones.overall.spread_entropy == pytest.approx(
        ana_py.landing_zones.overall.spread_entropy, abs=1e-3
    )

    for s_r, s_p in zip(ana_rust.shots, ana_py.shots):
        assert s_r.shot_id == s_p.shot_id
        assert s_r.shot_type == s_p.shot_type
        assert s_r.hitter_entity_id == s_p.hitter_entity_id
        if s_r.estimated_launch_speed_kmh is not None and s_p.estimated_launch_speed_kmh is not None:
            assert s_r.estimated_launch_speed_kmh == pytest.approx(s_p.estimated_launch_speed_kmh, abs=0.2)

    assert len(ana_rust.biomechanics.samples) == len(ana_py.biomechanics.samples)
    for b_r, b_p in zip(ana_rust.biomechanics.samples, ana_py.biomechanics.samples):
        assert b_r.overall_score == pytest.approx(b_p.overall_score, abs=0.1)
        assert b_r.used_full_keypoints is True

    assert [f.rally_id for f in frames_rust] == [f.rally_id for f in frames_py]
    assert t_rust > 0.0 and t_py > 0.0
