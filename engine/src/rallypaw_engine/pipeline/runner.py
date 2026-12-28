"""Unified offline batch & 10-15 Hz realtime streaming analysis pipeline runner."""

from __future__ import annotations

import math
import time
import uuid
from collections.abc import Callable
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import rallypaw_core

from rallypaw_engine.models.v2 import (
    AnalyticsV2,
    AssetsManifestV2,
    CameraSpecV2,
    ClockSyncModelV2,
    CourtCalibrationV2,
    FrameStorageV2,
    FrameV2,
    IdentityMetadataV2,
    JobConfigV2,
    ManifestV2,
    ModelSpecV2,
    PluginRecordV2,
    StreamEventV2,
)
from rallypaw_engine.pipeline.analytics import compute_session_analytics
from rallypaw_engine.pipeline.storage import write_session_bundle
from rallypaw_engine.pipeline.tracker import MultiEntityPlayerTracker, ShuttlecockTracker
from rallypaw_engine.plugins.registry import PluginRegistry, build_default_registry
from rallypaw_engine.plugins.sdk import (
    AnalyzerPlugin,
    BallDetection,
    DetectorPlugin,
    FrameSourcePlugin,
    PipelineContext,
    PoseDetection,
    SinkPlugin,
    SyncCalibratorPlugin,
)
from rallypaw_engine.runtime.video_io import render_annotated_video


def _default_corners(width: int, height: int) -> list[tuple[float, float]]:
    return [
        (width * 0.25, height * 0.20),
        (width * 0.75, height * 0.20),
        (width * 0.88, height * 0.88),
        (width * 0.12, height * 0.88),
    ]


class AnalysisPipelineRunner:
    """Executes offline or streaming badminton analysis with pluggable detectors/analyzers/sinks."""

    def __init__(
        self,
        registry: PluginRegistry | None = None,
        device_id: str = "pc_local",
    ) -> None:
        self.registry = registry or build_default_registry()
        self.device_id = device_id

    def run(
        self,
        source: FrameSourcePlugin,
        detectors: list[DetectorPlugin],
        config: JobConfigV2,
        output_dir: Path,
        session_id: str | None = None,
        job_id: str | None = None,
        source_video_path: Path | None = None,
        on_event: Callable[[StreamEventV2], None] | None = None,
        on_progress: Callable[[float, str, int, int | None], None] | None = None,
        stream_emit_hz: float = 15.0,
    ) -> tuple[ManifestV2, list[FrameV2], AnalyticsV2, AssetsManifestV2]:
        sid = session_id or f"sess_{uuid.uuid4().hex[:12]}"
        meta = source.metadata()
        fps = float(meta.get("fps") or 30.0)
        width = int(meta.get("width") or 1280)
        height = int(meta.get("height") or 720)
        total_frames = meta.get("total_frames")
        duration_sec = meta.get("duration_sec")

        corners = config.corners or _default_corners(width, height)
        mapper = rallypaw_core.CourtMapper(corners)
        cam_3d = rallypaw_core.MonocularCourtCamera.from_court_mapper(mapper, float(width), float(height))
        roi_corners = mapper.expanded_roi(width, height)
        court_px_height = max(120.0, corners[3][1] - corners[0][1])

        now_iso = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
        calibration = CourtCalibrationV2(
            corners=corners,
            roi_corners=roi_corners,
            mid_height_px=mapper.mid_height,
            image_to_court_h=mapper.image_to_court_matrix,
            court_to_image_h=mapper.court_to_image_matrix,
            camera_proj_3x4=cam_3d.proj_matrix,
            focal_length_px=cam_3d.focal_length_px,
            auto_detected=(config.corners is None),
        )

        # Instantiate enabled plugins from registry
        analyzers: list[AnalyzerPlugin] = []
        sinks: list[SinkPlugin] = []
        calibrators: list[SyncCalibratorPlugin] = []
        extra_detectors: list[DetectorPlugin] = []
        plugin_records: list[PluginRecordV2] = []

        for pid in config.enabled_plugins:
            inst = self.registry.create(pid)
            desc = inst.descriptor
            plugin_records.append(
                PluginRecordV2(
                    plugin_id=desc.plugin_id,
                    version=desc.version,
                    kind=desc.kind,
                    config=config.plugin_configs.get(pid, {}),
                )
            )
            if isinstance(inst, AnalyzerPlugin):
                analyzers.append(inst)
            elif isinstance(inst, SinkPlugin):
                sinks.append(inst)
            elif isinstance(inst, SyncCalibratorPlugin):
                calibrators.append(inst)
            elif isinstance(inst, DetectorPlugin):
                extra_detectors.append(inst)

        all_detectors = list(detectors) + extra_detectors
        model_specs = [
            ModelSpecV2(
                role="pose" if "pose" in d.descriptor.plugin_id else ("ball" if "ball" in d.descriptor.plugin_id else "custom"),
                model_id=d.descriptor.plugin_id,
                runtime=getattr(d, "active_provider", "python-plugin"),
                plugin_id=d.descriptor.plugin_id,
            )
            for d in all_detectors
        ]

        manifest = ManifestV2(
            session_id=sid,
            match_format=config.match_format,
            identity=IdentityMetadataV2(
                analysis_uuid=str(uuid.uuid4()),
                source_device_id=self.device_id,
                revision=1,
                created_at=now_iso,
                updated_at=now_iso,
            ),
            cameras=[
                CameraSpecV2(
                    camera_id=config.camera_id,
                    role="primary_third_person",
                    fps=fps,
                    width=width,
                    height=height,
                    total_frames=total_frames,
                    duration_sec=duration_sec,
                    calibration=calibration,
                    clock_sync=ClockSyncModelV2(
                        method="monotonic",
                        scale=1.0,
                        offset_us=float(time.time_ns() // 1000),
                        residual_ms=0.0,
                        matched_events=0,
                    ),
                )
            ],
            models=model_specs,
            frame_storage=FrameStorageV2(
                format=config.frame_storage_format,
                asset_id="asset_frames",
                quantization="float16",
                default_keypoint_schema="coco17",
            ),
            plugins=plugin_records,
        )

        ctx = PipelineContext(
            session_id=sid,
            manifest=manifest,
            config=dict(config.plugin_configs),
        )

        all_plugins = list(all_detectors) + analyzers + sinks + calibrators
        for p in all_plugins:
            p.setup(ctx, config.plugin_configs.get(p.descriptor.plugin_id, {}))

        # Apply SyncCalibratorPlugin if configured
        if calibrators:
            clock_model = calibrators[0].calibrate(config.camera_id, [], ctx)
            manifest.cameras[0].clock_sync = clock_model

        sync_model = rallypaw_core.SyncAlignmentModel(
            manifest.cameras[0].clock_sync.scale,
            manifest.cameras[0].clock_sync.offset_us,
            manifest.cameras[0].clock_sync.residual_ms or 0.0,
            manifest.cameras[0].clock_sync.matched_events,
        )

        player_tracker = MultiEntityPlayerTracker(mapper, match_format=config.match_format)
        shuttle_tracker = ShuttlecockTracker(mapper)

        frames: list[FrameV2] = []
        seq = 0
        min_emit_gap_us = int(1_000_000.0 / max(stream_emit_hz, 1.0))
        last_emit_ts_us = -10**18
        cached_poses: list[PoseDetection] = []

        def emit_event(ev: StreamEventV2) -> None:
            for sink in sinks:
                sink.on_stream_event(ev, ctx)
            if on_event is not None:
                on_event(ev)

        try:
            for raw in source.iter_frames(frame_stride=config.frame_stride):
                host_ts_us = sync_model.map_to_master_us(raw.pts_us)
                run_pose = (raw.frame_index % max(1, config.pose_interval)) == 0

                poses: list[PoseDetection] = []
                balls: list[BallDetection] = []
                for det in all_detectors:
                    if not run_pose and "pose" in det.descriptor.plugin_id:
                        continue
                    out = det.detect(raw, ctx)
                    poses.extend(out.get("poses", []))
                    balls.extend(out.get("balls", []))

                if run_pose:
                    cached_poses = poses
                else:
                    poses = cached_poses

                entities = player_tracker.update(poses, raw.frame_index, host_ts_us)
                shuttlecocks = shuttle_tracker.update(balls)

                frame_rec = FrameV2(
                    session_id=sid,
                    camera_id=raw.camera_id,
                    frame_index=raw.frame_index,
                    pts_us=raw.pts_us,
                    host_ts_us=host_ts_us,
                    detect_frame=True,
                    entities=entities,
                    shuttlecocks=shuttlecocks,
                )

                for analyzer in analyzers:
                    frame_rec = analyzer.on_frame(frame_rec, ctx)

                frames.append(frame_rec)

                # Emit throttled 10-15 Hz realtime vision stream event
                if host_ts_us - last_emit_ts_us >= min_emit_gap_us:
                    last_emit_ts_us = host_ts_us
                    seq += 1
                    emit_event(
                        StreamEventV2(
                            event_type="vision_frame",
                            seq=seq,
                            session_id=sid,
                            job_id=job_id,
                            camera_id=raw.camera_id,
                            host_ts_us=host_ts_us,
                            payload={
                                "frame_index": raw.frame_index,
                                "entities": [
                                    {
                                        "entity_id": e.entity_id,
                                        "court_side": e.court_side,
                                        "role": e.role,
                                        "x": e.foot_court[0] if e.foot_court else None,
                                        "y": e.foot_court[1] if e.foot_court else None,
                                        "vx": e.velocity_court[0] if e.velocity_court else None,
                                        "vy": e.velocity_court[1] if e.velocity_court else None,
                                    }
                                    for e in frame_rec.entities
                                ],
                                "shuttle_image": (
                                    list(frame_rec.shuttlecocks[0].image)
                                    if frame_rec.shuttlecocks
                                    else None
                                ),
                            },
                        )
                    )

                if on_progress is not None:
                    prog = (
                        min(0.85, len(frames) / max(1, math.ceil(total_frames / config.frame_stride)))
                        if total_frames
                        else 0.5
                    )
                    on_progress(prog, "inference", len(frames), total_frames)

            # Phase 2: Analytics & 3D RK4 + 17-keypoint biomechanics
            if on_progress is not None:
                on_progress(0.90, "analytics", len(frames), total_frames)

            analytics = compute_session_analytics(
                session_id=sid,
                match_format=config.match_format,
                frames=frames,
                fps=fps,
                mapper=mapper,
                camera_3d=cam_3d,
                court_pixel_height=court_px_height,
            )

            for analyzer in analyzers:
                analytics = analyzer.on_session_complete(frames, analytics, ctx)

            extra_assets: list[tuple[str, str, Path, str, str | None]] = []
            bundle_dir = output_dir / sid
            bundle_dir.mkdir(parents=True, exist_ok=True)
            if config.render_annotated_video and source_video_path is not None and source_video_path.exists():
                if on_progress is not None:
                    on_progress(0.95, "rendering", len(frames), total_frames)
                rendered_path = render_annotated_video(
                    source_video_path=source_video_path,
                    output_video_path=bundle_dir / "annotated.mp4",
                    frames=frames,
                    analytics=analytics,
                )
                extra_assets.append(
                    ("asset_annotated_video", "annotated_video", rendered_path, "video/mp4", config.camera_id)
                )

            assets = write_session_bundle(
                bundle_dir=bundle_dir,
                manifest=manifest,
                frames=frames,
                analytics=analytics,
                extra_assets=extra_assets,
            )

            for sink in sinks:
                sink.on_session_export(str(bundle_dir), manifest, frames, analytics, ctx)

            seq += 1
            emit_event(
                StreamEventV2(
                    event_type="job_completed",
                    seq=seq,
                    session_id=sid,
                    job_id=job_id,
                    camera_id=config.camera_id,
                    host_ts_us=time.time_ns() // 1000,
                    payload={
                        "total_frames": len(frames),
                        "total_hits": analytics.summary.total_hits,
                        "total_shots": analytics.summary.total_shots,
                    },
                )
            )
            if on_progress is not None:
                on_progress(1.0, "completed", len(frames), total_frames)
            return manifest, frames, analytics, assets
        finally:
            for p in all_plugins:
                p.teardown(ctx)
