"""PyAV / FFmpeg video frame sources and two-phase annotated video exporter."""

from __future__ import annotations

from collections.abc import Iterator
from pathlib import Path
from typing import Any

import av
import cv2
import numpy as np

from rallypaw_engine.models.v2 import AnalyticsV2, FrameV2
from rallypaw_engine.plugins.sdk import FrameSourcePlugin, PluginDescriptor, RawVideoFrame


class PyAVFrameSource(FrameSourcePlugin):
    """Decodes local video files or network streams using PyAV (FFmpeg bindings)."""

    descriptor = PluginDescriptor(
        plugin_id="builtin.source.pyav",
        version="1.1.0",
        kind="frame_source",
        description="PyAV/FFmpeg video file and stream reader with microsecond PTS timestamps.",
        capabilities=["mp4", "mkv", "rtsp"],
    )

    def __init__(self, video_path: Path | str, camera_id: str = "cam_primary") -> None:
        self.video_path = str(video_path)
        self.camera_id = camera_id

    def metadata(self) -> dict[str, Any]:
        with av.open(self.video_path) as container:
            stream = container.streams.video[0]
            fps = float(stream.average_rate) if stream.average_rate else 30.0
            total_frames = int(stream.frames) if stream.frames else None
            duration_sec = (
                float(stream.duration * stream.time_base)
                if (stream.duration and stream.time_base)
                else (total_frames / fps if total_frames else None)
            )
            return {
                "fps": fps,
                "width": int(stream.codec_context.width),
                "height": int(stream.codec_context.height),
                "total_frames": total_frames,
                "duration_sec": duration_sec,
            }

    def iter_frames(self, frame_stride: int = 1) -> Iterator[RawVideoFrame]:
        stride = max(1, int(frame_stride))
        with av.open(self.video_path) as container:
            stream = container.streams.video[0]
            fps = float(stream.average_rate) if stream.average_rate else 30.0
            for idx, frame in enumerate(container.decode(stream)):
                if idx % stride != 0:
                    continue
                if frame.pts is not None and stream.time_base is not None:
                    pts_us = int(round(float(frame.pts * stream.time_base) * 1_000_000.0))
                else:
                    pts_us = int(round((idx / fps) * 1_000_000.0))
                bgr = frame.to_ndarray(format="bgr24")
                yield RawVideoFrame(
                    frame_index=idx,
                    pts_us=max(0, pts_us),
                    image_bgr=bgr,
                    camera_id=self.camera_id,
                )


class InMemoryFrameSource(FrameSourcePlugin):
    """Lightweight synthetic or live-buffer FrameSource for testing and streaming benchmarks."""

    descriptor = PluginDescriptor(
        plugin_id="builtin.source.memory",
        version="1.1.0",
        kind="frame_source",
        description="In-memory frame list source for deterministic tests and headless benchmarks.",
        capabilities=["memory"],
    )

    def __init__(
        self,
        frames: list[np.ndarray],
        fps: float = 30.0,
        camera_id: str = "cam_primary",
    ) -> None:
        self._frames = frames
        self._fps = fps
        self.camera_id = camera_id

    def metadata(self) -> dict[str, Any]:
        h, w = self._frames[0].shape[:2] if self._frames else (720, 1280)
        return {
            "fps": self._fps,
            "width": int(w),
            "height": int(h),
            "total_frames": len(self._frames),
            "duration_sec": len(self._frames) / max(self._fps, 1e-3),
        }

    def iter_frames(self, frame_stride: int = 1) -> Iterator[RawVideoFrame]:
        stride = max(1, int(frame_stride))
        for idx in range(0, len(self._frames), stride):
            pts_us = int(round((idx / max(self._fps, 1e-3)) * 1_000_000.0))
            yield RawVideoFrame(
                frame_index=idx,
                pts_us=pts_us,
                image_bgr=self._frames[idx],
                camera_id=self.camera_id,
            )


def write_synthetic_mp4(
    output_path: Path | str,
    width: int = 640,
    height: int = 360,
    fps: int = 30,
    num_frames: int = 30,
) -> Path:
    """Create a valid H.264/MPEG4 MP4 video on disk via PyAV for offline/LAN tests."""
    out = Path(output_path)
    out.parent.mkdir(parents=True, exist_ok=True)
    with av.open(str(out), mode="w") as container:
        stream = container.add_stream("mpeg4", rate=fps)
        stream.codec_context.width = width
        stream.codec_context.height = height
        stream.codec_context.pix_fmt = "yuv420p"
        for i in range(num_frames):
            img = np.full((height, width, 3), (38, 92, 42), dtype=np.uint8)
            cv2.rectangle(img, (120, 60), (width - 120, height - 40), (245, 245, 245), 2)
            bx = int(200 + (i / max(num_frames - 1, 1)) * 220)
            by = int(100 + 80 * np.sin(np.pi * i / max(num_frames - 1, 1)))
            cv2.circle(img, (bx, by), 5, (255, 255, 255), -1)
            vf = av.VideoFrame.from_ndarray(img, format="bgr24")
            for packet in stream.encode(vf):
                container.mux(packet)
        for packet in stream.encode():
            container.mux(packet)
    return out


def render_annotated_video(
    source_video_path: Path | str,
    output_video_path: Path | str,
    frames: list[FrameV2],
    analytics: AnalyticsV2,
) -> Path:
    """Two-phase annotated renderer using analytics.active_speed_segment_at_frame as single source of truth."""
    frame_map = {f.frame_index: f for f in frames}
    out_path = Path(output_video_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)

    with av.open(str(source_video_path)) as in_container:
        in_stream = in_container.streams.video[0]
        fps = int(round(float(in_stream.average_rate))) if in_stream.average_rate else 30
        with av.open(str(out_path), mode="w") as out_container:
            out_stream = out_container.add_stream("mpeg4", rate=fps)
            out_stream.codec_context.width = in_stream.codec_context.width
            out_stream.codec_context.height = in_stream.codec_context.height
            out_stream.codec_context.pix_fmt = "yuv420p"

            for idx, vf in enumerate(in_container.decode(in_stream)):
                img = vf.to_ndarray(format="bgr24")
                rec = frame_map.get(idx)
                if rec is not None:
                    for ent in rec.entities:
                        color = (60, 220, 255) if ent.court_side == "upper" else (80, 240, 120)
                        if ent.bbox is not None:
                            x1, y1, x2, y2 = [int(round(v)) for v in ent.bbox]
                            cv2.rectangle(img, (x1, y1), (x2, y2), color, 2)
                            cv2.putText(
                                img,
                                f"{ent.entity_id} ({ent.role})",
                                (x1, max(16, y1 - 6)),
                                cv2.FONT_HERSHEY_SIMPLEX,
                                0.45,
                                color,
                                1,
                            )
                    for ball in rec.shuttlecocks:
                        cx, cy = int(round(ball.image[0])), int(round(ball.image[1]))
                        cv2.circle(img, (cx, cy), 5, (0, 215, 255), -1)

                active_shot = analytics.active_speed_segment_at_frame(idx)
                if active_shot is not None and active_shot.estimated_launch_speed_kmh is not None:
                    label = f"SPEED {active_shot.estimated_launch_speed_kmh:.0f} km/h ({active_shot.shot_type})"
                    cv2.rectangle(img, (12, img.shape[0] - 42), (320, img.shape[0] - 10), (20, 20, 20), -1)
                    cv2.putText(
                        img,
                        label,
                        (20, img.shape[0] - 20),
                        cv2.FONT_HERSHEY_SIMPLEX,
                        0.55,
                        (255, 255, 255),
                        1,
                    )

                out_frame = av.VideoFrame.from_ndarray(img, format="bgr24")
                for packet in out_stream.encode(out_frame):
                    out_container.mux(packet)
            for packet in out_stream.encode():
                out_container.mux(packet)

    return out_path
