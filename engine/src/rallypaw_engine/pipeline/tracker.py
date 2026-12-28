"""Multi-entity player tracker & shuttlecock tracker backed by Rust `rallypaw_core` Step 2."""

from __future__ import annotations

import json

import rallypaw_core

from rallypaw_engine.models.v2 import EntityV2, MatchFormat, ShuttlecockV2
from rallypaw_engine.plugins.sdk import BallDetection, PoseDetection


class MultiEntityPlayerTracker:
    """Thin Python adapter delegating singles (2p) & doubles (4p) tracking to Rust `rallypaw_core`."""

    def __init__(
        self,
        mapper: rallypaw_core.CourtMapper,
        match_format: MatchFormat = "singles",
        court_margin_m: float = 0.85,
    ) -> None:
        self.mapper = mapper
        self.match_format = match_format
        self.court_margin_m = court_margin_m
        self._rust = rallypaw_core.RustMultiEntityPlayerTracker(
            mapper, match_format, court_margin_m
        )

    def update(
        self,
        poses: list[PoseDetection],
        frame_index: int,
        host_ts_us: int,
    ) -> list[EntityV2]:
        payload = json.dumps(
            [
                {
                    "bbox": list(p.bbox),
                    "confidence": float(p.confidence),
                    "keypoints": [list(kp) for kp in p.keypoints],
                    "keypoint_schema": p.keypoint_schema,
                }
                for p in poses
            ]
        )
        raw = self._rust.update_json(payload, int(frame_index), int(host_ts_us))
        return [EntityV2.model_validate(item) for item in json.loads(raw)]


class ShuttlecockTracker:
    """Thin Python adapter delegating gated shuttlecock tracking to Rust `rallypaw_core`."""

    def __init__(
        self,
        mapper: rallypaw_core.CourtMapper,
        max_jump_px: float = 240.0,
        max_missing_frames: int = 5,
    ) -> None:
        self.mapper = mapper
        self._rust = rallypaw_core.RustShuttlecockTracker(
            mapper, max_jump_px, max_missing_frames
        )

    def update(self, detections: list[BallDetection]) -> list[ShuttlecockV2]:
        payload = json.dumps(
            [
                {
                    "center": list(d.center),
                    "bbox": list(d.bbox),
                    "confidence": float(d.confidence),
                }
                for d in detections
            ]
        )
        raw = self._rust.update_json(payload)
        return [ShuttlecockV2.model_validate(item) for item in json.loads(raw)]
