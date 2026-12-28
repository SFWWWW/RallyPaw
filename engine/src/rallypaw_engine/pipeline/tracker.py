"""Multi-entity player tracker (singles 2-player & doubles 4-player) and shuttlecock tracker."""

from __future__ import annotations

import math
from dataclasses import dataclass

import rallypaw_core

from rallypaw_engine.models.v2 import (
    CourtSide,
    EntityRole,
    EntityV2,
    MatchFormat,
    ShuttlecockV2,
)
from rallypaw_engine.plugins.sdk import BallDetection, PoseDetection

COURT_WIDTH_M = 6.10
COURT_LENGTH_M = 13.40
NET_Y_M = COURT_LENGTH_M * 0.5
MAX_HUMAN_SPEED_MPS = 8.0


def _extract_foot_point(det: PoseDetection) -> tuple[float, float]:
    kps = det.keypoints
    if len(kps) >= 17:
        la, ra = kps[15], kps[16]
        valid = [p for p in (la, ra) if p[2] >= 0.25]
        if len(valid) == 2:
            return (0.5 * (la[0] + ra[0]), 0.5 * (la[1] + ra[1]))
        if len(valid) == 1:
            return (valid[0][0], valid[0][1])
    x1, _, x2, y2 = det.bbox
    return (0.5 * (x1 + x2), y2)


@dataclass(slots=True)
class _TrackState:
    track_id: int
    entity_id: str
    court_side: CourtSide
    last_court: tuple[float, float]
    last_frame: int
    last_ts_us: int


class MultiEntityPlayerTracker:
    """Tracks up to 2 (singles) or 4 (doubles) players on court with persistent track_id & roles."""

    def __init__(
        self,
        mapper: rallypaw_core.CourtMapper,
        match_format: MatchFormat = "singles",
        court_margin_m: float = 0.85,
    ) -> None:
        self.mapper = mapper
        self.match_format = match_format
        self.court_margin_m = court_margin_m
        self.max_per_side = 2 if match_format == "doubles" else 1
        self._tracks: dict[int, _TrackState] = {}
        self._next_track_id = 1

    def update(
        self,
        poses: list[PoseDetection],
        frame_index: int,
        host_ts_us: int,
    ) -> list[EntityV2]:
        # Filter poses to court area and separate by half-court
        candidates: list[tuple[PoseDetection, tuple[float, float], tuple[float, float], CourtSide]] = []
        for det in poses:
            foot_img = _extract_foot_point(det)
            if not self.mapper.is_image_point_on_court(foot_img[0], foot_img[1], self.court_margin_m):
                continue
            foot_court = self.mapper.image_to_court(foot_img[0], foot_img[1], True)
            side: CourtSide = "upper" if foot_court[1] < NET_Y_M else "lower"
            candidates.append((det, foot_img, foot_court, side))

        selected: list[tuple[PoseDetection, tuple[float, float], tuple[float, float], CourtSide]] = []
        for side in ("upper", "lower"):
            side_cands = [c for c in candidates if c[3] == side]
            # Prefer highest confidence & closest to court center when filtering extras
            side_cands.sort(
                key=lambda c: (
                    -c[0].confidence,
                    abs(c[2][0] - COURT_WIDTH_M * 0.5),
                )
            )
            selected.extend(side_cands[: self.max_per_side])

        # Associate detections to existing tracks on the same side via greedy nearest court distance
        used_tracks: set[int] = set()
        entities: list[EntityV2] = []

        for det, foot_img, foot_court, side in selected:
            best_tid: int | None = None
            best_dist = 2.8  # meters max frame-to-frame jump
            for tid, state in self._tracks.items():
                if tid in used_tracks or state.court_side != side:
                    continue
                dist = math.hypot(
                    foot_court[0] - state.last_court[0],
                    foot_court[1] - state.last_court[1],
                )
                if dist < best_dist:
                    best_dist = dist
                    best_tid = tid

            vel: tuple[float, float] | None = None
            speed_mps: float | None = None
            if best_tid is not None:
                state = self._tracks[best_tid]
                dt = max((host_ts_us - state.last_ts_us) / 1_000_000.0, 1e-3)
                vx = (foot_court[0] - state.last_court[0]) / dt
                vy = (foot_court[1] - state.last_court[1]) / dt
                spd = math.hypot(vx, vy)
                if spd <= MAX_HUMAN_SPEED_MPS:
                    vel = (round(vx, 3), round(vy, 3))
                    speed_mps = round(spd, 3)
                else:
                    vel = (0.0, 0.0)
                    speed_mps = 0.0
                state.last_court = foot_court
                state.last_frame = frame_index
                state.last_ts_us = host_ts_us
                used_tracks.add(best_tid)
                entity_id = state.entity_id
                track_id = best_tid
            else:
                track_id = self._next_track_id
                self._next_track_id += 1
                side_prefix = "u" if side == "upper" else "l"
                slot_idx = sum(1 for t in self._tracks.values() if t.court_side == side) + 1
                entity_id = f"player_{side_prefix}{slot_idx}"
                self._tracks[track_id] = _TrackState(
                    track_id=track_id,
                    entity_id=entity_id,
                    court_side=side,
                    last_court=foot_court,
                    last_frame=frame_index,
                    last_ts_us=host_ts_us,
                )
                used_tracks.add(track_id)

            entities.append(
                EntityV2(
                    entity_id=entity_id,
                    track_id=track_id,
                    kind="player",
                    court_side=side,
                    team_id=f"team_{side}",
                    role="singles" if self.match_format == "singles" else "unknown",
                    confidence=det.confidence,
                    bbox=det.bbox,
                    foot_image=(round(foot_img[0], 2), round(foot_img[1], 2)),
                    foot_court=foot_court,
                    velocity_court=vel,
                    speed_mps=speed_mps,
                    keypoint_schema=det.keypoint_schema,
                    keypoints=det.keypoints,
                )
            )

        # Assign dynamic front/back roles in doubles based on distance to net
        if self.match_format == "doubles":
            for side in ("upper", "lower"):
                side_ents = [e for e in entities if e.court_side == side and e.foot_court is not None]
                if len(side_ents) == 2:
                    side_ents.sort(key=lambda e: abs(e.foot_court[1] - NET_Y_M))  # type: ignore[index]
                    side_ents[0].role = "doubles_front"
                    side_ents[1].role = "doubles_back"
                elif len(side_ents) == 1:
                    side_ents[0].role = "doubles_front" if abs(side_ents[0].foot_court[1] - NET_Y_M) < 3.0 else "doubles_back"  # type: ignore[index]

        entities.sort(key=lambda e: (e.court_side, e.entity_id))
        return entities


class ShuttlecockTracker:
    """Single-shuttlecock gated tracker with prediction fallback."""

    def __init__(
        self,
        mapper: rallypaw_core.CourtMapper,
        max_jump_px: float = 240.0,
        max_missing_frames: int = 5,
    ) -> None:
        self.mapper = mapper
        self.max_jump_px = max_jump_px
        self.max_missing_frames = max_missing_frames
        self._last_img: tuple[float, float] | None = None
        self._last_vel_px: tuple[float, float] = (0.0, 0.0)
        self._missing_count = 0

    def update(self, detections: list[BallDetection]) -> list[ShuttlecockV2]:
        chosen: BallDetection | None = None
        if detections:
            if self._last_img is None:
                chosen = detections[0]
            else:
                pred_x = self._last_img[0] + self._last_vel_px[0]
                pred_y = self._last_img[1] + self._last_vel_px[1]
                best_score = -1e9
                for det in detections:
                    dist = math.hypot(det.center[0] - pred_x, det.center[1] - pred_y)
                    if dist > self.max_jump_px and self._missing_count < self.max_missing_frames:
                        continue
                    score = det.confidence * 200.0 - dist
                    if score > best_score:
                        best_score = score
                        chosen = det

        if chosen is None:
            self._missing_count += 1
            if self._missing_count > self.max_missing_frames:
                self._last_img = None
                self._last_vel_px = (0.0, 0.0)
            return []

        if self._last_img is not None:
            self._last_vel_px = (
                chosen.center[0] - self._last_img[0],
                chosen.center[1] - self._last_img[1],
            )
        self._last_img = chosen.center
        self._missing_count = 0

        court_2d = self.mapper.image_to_court(chosen.center[0], chosen.center[1], True)
        return [
            ShuttlecockV2(
                track_id=0,
                image=(round(chosen.center[0], 2), round(chosen.center[1], 2)),
                bbox=chosen.bbox,
                court_2d=court_2d,
                confidence=chosen.confidence,
                is_interpolated=False,
            )
        ]
