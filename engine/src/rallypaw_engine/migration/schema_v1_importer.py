"""Lossless Schema 1.0 (RallyPaw v1.0.x) -> Protocol v2.0 session bundle importer."""

from __future__ import annotations

import json
import shutil
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Literal

import rallypaw_core

from rallypaw_engine.models.v2 import (
    AnalyticsV2,
    AssetsManifestV2,
    CameraSpecV2,
    ClockSyncModelV2,
    CourtCalibrationV2,
    EntityV2,
    FrameStorageV2,
    FrameV2,
    IdentityMetadataV2,
    ManifestV2,
    MigrationRecordV2,
    ModelSpecV2,
    ShuttlecockV2,
)
from rallypaw_engine.pipeline.analytics import compute_session_analytics
from rallypaw_engine.pipeline.storage import write_session_bundle


def migrate_v1_directory(
    v1_dir: Path,
    output_root: Path,
    session_id: str | None = None,
    frame_format: Literal["parquet", "jsonl", "jsonl.zst"] = "parquet",
    copy_media_assets: bool = True,
) -> tuple[Path, ManifestV2, list[FrameV2], AnalyticsV2, AssetsManifestV2]:
    """Import a legacy Schema 1.0 analysis directory (metadata.json + detections.jsonl) into Protocol v2.0."""
    meta_path = v1_dir / "metadata.json"
    det_path = v1_dir / "detections.jsonl"
    if not meta_path.exists():
        raise FileNotFoundError(f"Missing legacy metadata.json in {v1_dir}")
    if not det_path.exists():
        raise FileNotFoundError(f"Missing legacy detections.jsonl in {v1_dir}")

    meta = json.loads(meta_path.read_text(encoding="utf-8"))
    source_ver = str(meta.get("schema_version", "1.0"))
    video = meta.get("video", {}) or {}
    court = meta.get("court", {}) or {}
    models_raw = meta.get("models", {}) or {}

    fps = float(video.get("fps") or 30.0)
    width = int(video.get("width") or 1280)
    height = int(video.get("height") or 720)
    total_frames = video.get("total_frames")
    duration_sec = video.get("duration_sec")

    corners_raw = court.get("corners")
    corners = (
        [(float(p[0]), float(p[1])) for p in corners_raw]
        if isinstance(corners_raw, list) and len(corners_raw) == 4
        else None
    )
    mapper = rallypaw_core.CourtMapper(corners) if corners else None
    cam_3d = (
        rallypaw_core.MonocularCourtCamera.from_court_mapper(mapper, float(width), float(height))
        if mapper is not None
        else None
    )

    calibration = None
    if corners and mapper is not None and cam_3d is not None:
        roi_raw = court.get("roi_corners")
        roi_corners = (
            [(float(p[0]), float(p[1])) for p in roi_raw]
            if isinstance(roi_raw, list) and len(roi_raw) == 4
            else mapper.expanded_roi(width, height)
        )
        calibration = CourtCalibrationV2(
            corners=corners,
            roi_corners=roi_corners,
            mid_height_px=int(court.get("mid_height") or mapper.mid_height),
            image_to_court_h=mapper.image_to_court_matrix,
            court_to_image_h=mapper.court_to_image_matrix,
            camera_proj_3x4=cam_3d.proj_matrix,
            focal_length_px=cam_3d.focal_length_px,
            auto_detected=False,
        )

    sid = session_id or f"sess_v1_{uuid.uuid4().hex[:10]}"
    now_iso = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")

    model_specs: list[ModelSpecV2] = []
    if models_raw.get("pose"):
        model_specs.append(
            ModelSpecV2(role="pose", model_id=str(models_raw["pose"]), runtime="legacy_v1")
        )
    if models_raw.get("shuttlecock"):
        model_specs.append(
            ModelSpecV2(role="ball", model_id=str(models_raw["shuttlecock"]), runtime="legacy_v1")
        )

    manifest = ManifestV2(
        session_id=sid,
        match_format="singles",
        identity=IdentityMetadataV2(
            analysis_uuid=str(uuid.uuid4()),
            source_device_id="migrated_v1",
            revision=1,
            created_at=now_iso,
            updated_at=now_iso,
        ),
        cameras=[
            CameraSpecV2(
                camera_id="cam_primary",
                role="primary_third_person",
                fps=fps,
                width=width,
                height=height,
                total_frames=int(total_frames) if total_frames is not None else None,
                duration_sec=float(duration_sec) if duration_sec is not None else None,
                calibration=calibration,
                clock_sync=ClockSyncModelV2(
                    method="monotonic",
                    scale=1.0,
                    offset_us=0.0,
                    residual_ms=0.0,
                    matched_events=0,
                ),
            )
        ],
        models=model_specs,
        frame_storage=FrameStorageV2(
            format=frame_format,
            asset_id="asset_frames",
            quantization="none",
            default_keypoint_schema="coco17",
        ),
        migration=MigrationRecordV2(
            source_schema_version=source_ver,
            imported_at=now_iso,
            notes=f"Migrated from Schema {source_ver} directory (legacy absolute video path stripped).",
        ),
    )

    frames: list[FrameV2] = []
    for line in det_path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        rec = json.loads(line)
        frame_idx = int(rec["frame"])
        time_sec = rec.get("time_sec")
        pts_us = (
            int(round(float(time_sec) * 1_000_000.0))
            if time_sec is not None
            else int(round((frame_idx / max(fps, 1e-3)) * 1_000_000.0))
        )
        players = rec.get("players", {}) or {}
        entities: list[EntityV2] = []
        for idx_side, (side_key, eid, tid) in enumerate(
            [("upper", "player_u1", 1), ("lower", "player_l1", 2)]
        ):
            p_raw = players.get(side_key)
            if not isinstance(p_raw, dict):
                continue
            img_pt = p_raw.get("image")
            crt_pt = p_raw.get("court")
            if img_pt is None and crt_pt is None:
                continue
            hands = p_raw.get("hands", {}) or {}
            # Preserve legacy wrist points into a sparse COCO-17 array when present
            kps: list[tuple[float, float, float]] | None = None
            lh, rh = hands.get("left"), hands.get("right")
            if lh is not None or rh is not None:
                kps = [(0.0, 0.0, 0.0)] * 17
                if lh is not None:
                    kps[9] = (float(lh[0]), float(lh[1]), 0.8)
                if rh is not None:
                    kps[10] = (float(rh[0]), float(rh[1]), 0.8)
            entities.append(
                EntityV2(
                    entity_id=eid,
                    track_id=tid,
                    kind="player",
                    court_side=side_key,  # type: ignore[arg-type]
                    team_id=f"team_{side_key}",
                    role="singles",
                    foot_image=(float(img_pt[0]), float(img_pt[1])) if img_pt is not None else None,
                    foot_court=(float(crt_pt[0]), float(crt_pt[1])) if crt_pt is not None else None,
                    speed_mps=float(p_raw["speed"]) if p_raw.get("speed") is not None else None,
                    keypoint_schema="coco17" if kps is not None else None,
                    keypoints=kps,
                )
            )

        shuttle_raw = rec.get("shuttlecock", {}) or {}
        shuttlecocks: list[ShuttlecockV2] = []
        if shuttle_raw.get("image") is not None:
            si = (float(shuttle_raw["image"][0]), float(shuttle_raw["image"][1]))
            sc = mapper.image_to_court(si[0], si[1], True) if mapper is not None else None
            shuttlecocks.append(
                ShuttlecockV2(track_id=0, image=si, court_2d=sc, confidence=0.8)
            )

        frames.append(
            FrameV2(
                session_id=sid,
                camera_id="cam_primary",
                frame_index=frame_idx,
                pts_us=max(0, pts_us),
                host_ts_us=max(0, pts_us),
                detect_frame=bool(rec.get("detect_frame", 1)),
                rally_id=int(rec["rally_id"]) if rec.get("rally_id") is not None else None,
                entities=entities,
                shuttlecocks=shuttlecocks,
            )
        )

    court_px_h = (corners[3][1] - corners[0][1]) if corners else float(height) * 0.6
    analytics = compute_session_analytics(
        session_id=sid,
        match_format="singles",
        frames=frames,
        fps=fps,
        mapper=mapper,
        camera_3d=cam_3d,
        court_pixel_height=max(120.0, court_px_h),
    )

    # Preserve any legacy shot_analytics.json under extensions.legacy_v1 for lossless provenance
    v1_analytics_path = v1_dir / "shot_analytics.json"
    if v1_analytics_path.exists():
        analytics.extensions["legacy_v1"] = {
            "imported_shot_analytics": json.loads(v1_analytics_path.read_text(encoding="utf-8"))
        }

    bundle_dir = output_root / sid
    bundle_dir.mkdir(parents=True, exist_ok=True)
    extra_assets: list[tuple[str, str, Path, str, str | None]] = []

    if copy_media_assets:
        annotated = v1_dir / "annotated.mp4"
        if annotated.exists():
            dst = bundle_dir / "media" / "annotated.mp4"
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(annotated, dst)
            extra_assets.append(("asset_annotated_video", "annotated_video", dst, "video/mp4", "cam_primary"))
        for png in sorted(v1_dir.glob("*.png")):
            dst = bundle_dir / "charts" / png.name
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(png, dst)
            extra_assets.append((f"asset_chart_{png.stem}", "chart_png", dst, "image/png", None))

    assets = write_session_bundle(
        bundle_dir=bundle_dir,
        manifest=manifest,
        frames=frames,
        analytics=analytics,
        extra_assets=extra_assets,
    )
    return bundle_dir, manifest, frames, analytics, assets
