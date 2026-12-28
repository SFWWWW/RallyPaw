"""Tests for lossless Schema 1.0 (RallyPaw v1.0.x) -> Protocol v2.0 migration."""

from __future__ import annotations

import json
from pathlib import Path

import rallypaw_core

from rallypaw_engine.migration.schema_v1_importer import migrate_v1_directory
from rallypaw_engine.pipeline.storage import load_session_bundle


def test_migrate_legacy_v1_bundle_strips_abs_paths_and_validates(tmp_path: Path) -> None:
    v1_dir = tmp_path / "legacy_v106_session"
    v1_dir.mkdir()

    metadata = {
        "schema_version": "1.0",
        "video": {
            "path": "D:\\Videos\\match_01.mp4",
            "name": "match_01.mp4",
            "fps": 30.0,
            "total_frames": 15,
            "duration_sec": 0.5,
            "width": 1280,
            "height": 720,
        },
        "models": {
            "pose": "yolo26n-pose.onnx",
            "shuttlecock": "yolo11s-ball.onnx",
        },
        "court": {
            "corners": [[320, 120], [960, 120], [1140, 640], [140, 640]],
            "roi_corners": [[200, 60], [1200, 60], [1200, 700], [200, 700]],
            "mid_height": 340,
            "coordinate_system": "standard_badminton_6.1x13.4m",
        },
    }
    (v1_dir / "metadata.json").write_text(json.dumps(metadata), encoding="utf-8")

    # Build 15 legacy frames with upper/lower players, wrists, and a moving shuttlecock
    lines = []
    for i in range(15):
        by = 180.0 + i * 25.0 if i < 8 else 355.0 - (i - 7) * 24.0
        bx = 580.0 + i * 10.0
        rec = {
            "schema_version": "1.0",
            "frame": i,
            "time_sec": round(i / 30.0, 6),
            "detect_frame": 1,
            "rally_id": 1,
            "players": {
                "upper": {
                    "image": [600.0, 210.0],
                    "court": [3.0, 2.5],
                    "speed": 1.2,
                    "hands": {"left": [585.0, 170.0], "right": [615.0, 165.0]},
                },
                "lower": {
                    "image": [650.0, 560.0],
                    "court": [3.2, 10.8],
                    "speed": 1.8,
                    "hands": {"left": [630.0, 490.0], "right": [670.0, 480.0]},
                },
            },
            "shuttlecock": {"image": [bx, by]},
        }
        lines.append(json.dumps(rec))
    (v1_dir / "detections.jsonl").write_text("\n".join(lines) + "\n", encoding="utf-8")
    (v1_dir / "shot_analytics.json").write_text(
        json.dumps({"summary": {"total_hits": 2}}), encoding="utf-8"
    )
    (v1_dir / "heatmap.png").write_bytes(b"\x89PNG\r\n\x1a\nMOCKPNG")

    out_root = tmp_path / "migrated_v2"
    bundle_dir, manifest, frames, analytics, assets = migrate_v1_directory(
        v1_dir=v1_dir,
        output_root=out_root,
        session_id="sess_migrated_001",
    )

    assert manifest.migration is not None
    assert manifest.migration.source_schema_version == "1.0"
    assert len(frames) == 15
    assert len(frames[0].entities) == 2
    assert {e.entity_id for e in frames[0].entities} == {"player_u1", "player_l1"}
    # Sparse COCO-17 preserved wrist indices 9 and 10
    assert frames[0].entities[0].keypoints is not None
    assert frames[0].entities[0].keypoints[9][2] > 0.5
    assert "legacy_v1" in analytics.extensions
    assert any(a.kind == "chart_png" for a in assets.assets)

    # Ensure zero Windows/POSIX absolute paths exist in assets.json and Rust accepts it
    assets_raw = (bundle_dir / "assets.json").read_text(encoding="utf-8")
    assert "D:\\" not in assets_raw
    rallypaw_core.validate_manifest_json((bundle_dir / "manifest.json").read_text(encoding="utf-8"))
    rallypaw_core.validate_assets_json(assets_raw)

    m2, f2, _, _ = load_session_bundle(bundle_dir)
    assert m2.session_id == "sess_migrated_001"
    assert len(f2) == 15
