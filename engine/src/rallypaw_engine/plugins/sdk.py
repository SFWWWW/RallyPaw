"""Public in-process Plugin SDK for RallyPaw PC Engine.

Closed-source research packages register plugins via Python `entry_points`:
    [project.entry-points."rallypaw.plugins"]
    "my.private.plugin" = "my_pkg.plugin:MyPlugin"
"""

from __future__ import annotations

from abc import ABC, abstractmethod
from collections.abc import Iterator
from dataclasses import dataclass, field
from typing import Any

import numpy as np

from rallypaw_engine.models.v2 import (
    AnalyticsV2,
    ClockSyncModelV2,
    FrameV2,
    ManifestV2,
    PluginKind,
    StreamEventV2,
)


@dataclass(slots=True)
class PluginDescriptor:
    plugin_id: str
    version: str
    kind: PluginKind
    description: str = ""
    capabilities: list[str] = field(default_factory=list)
    config_schema: dict[str, Any] = field(default_factory=dict)


@dataclass(slots=True)
class RawVideoFrame:
    frame_index: int
    pts_us: int
    image_bgr: np.ndarray
    camera_id: str = "cam_primary"


@dataclass(slots=True)
class PoseDetection:
    bbox: tuple[float, float, float, float]
    confidence: float
    keypoints: list[tuple[float, float, float]]  # 17+ (x, y, conf)
    keypoint_schema: str = "coco17"


@dataclass(slots=True)
class BallDetection:
    center: tuple[float, float]
    bbox: tuple[float, float, float, float]
    confidence: float


@dataclass(slots=True)
class PipelineContext:
    session_id: str
    manifest: ManifestV2
    config: dict[str, Any] = field(default_factory=dict)
    shared_state: dict[str, Any] = field(default_factory=dict)


class RallyPawPlugin(ABC):
    """Base lifecycle contract for all in-process RallyPaw plugins."""

    descriptor: PluginDescriptor

    def setup(self, ctx: PipelineContext, plugin_config: dict[str, Any]) -> None:
        """Called once before pipeline execution begins."""

    def teardown(self, ctx: PipelineContext) -> None:
        """Called once after pipeline execution finishes or fails."""


class FrameSourcePlugin(RallyPawPlugin):
    """Custom video/camera/RTSP/LAN frame source."""

    @abstractmethod
    def metadata(self) -> dict[str, Any]:
        """Return {'fps': float, 'width': int, 'height': int, 'total_frames': int | None}."""

    @abstractmethod
    def iter_frames(self, frame_stride: int = 1) -> Iterator[RawVideoFrame]:
        """Yield RawVideoFrame objects in chronological order."""


class DetectorPlugin(RallyPawPlugin):
    """Custom pose, shuttlecock, racket, or court detector (ONNX, TensorRT, or PyTorch)."""

    @abstractmethod
    def detect(
        self, frame: RawVideoFrame, ctx: PipelineContext
    ) -> dict[str, list[Any]]:
        """Return partial detections such as {'poses': [...], 'balls': [...]}."""


class AnalyzerPlugin(RallyPawPlugin):
    """Post-detection frame/session analyzer writing results into Protocol v2 extensions."""

    def on_frame(self, frame: FrameV2, ctx: PipelineContext) -> FrameV2:
        """Optional per-frame enrichment hook (e.g., dynamic semantic AOI)."""
        return frame

    def on_session_complete(
        self, frames: list[FrameV2], analytics: AnalyticsV2, ctx: PipelineContext
    ) -> AnalyticsV2:
        """Optional session-level analytics enrichment hook."""
        return analytics


class SinkPlugin(RallyPawPlugin):
    """Output sink or real-time bridge (e.g., HDF5 recorder, BadBus/BadEject live bridge)."""

    def on_stream_event(self, event: StreamEventV2, ctx: PipelineContext) -> None:
        """Called for 10-15 Hz realtime events and job milestones."""

    def on_session_export(
        self,
        bundle_dir: str,
        manifest: ManifestV2,
        frames: list[FrameV2],
        analytics: AnalyticsV2,
        ctx: PipelineContext,
    ) -> None:
        """Called after session bundle is written to disk."""


class SyncCalibratorPlugin(RallyPawPlugin):
    """Clock synchronization calibrator (e.g., optical sync-LED, IMU cross-correlation, NTP 4-ts)."""

    @abstractmethod
    def calibrate(
        self,
        camera_id: str,
        frames_meta: list[dict[str, Any]],
        ctx: PipelineContext,
    ) -> ClockSyncModelV2:
        """Compute linear clock sync model mapping camera pts_us -> host_ts_us."""
