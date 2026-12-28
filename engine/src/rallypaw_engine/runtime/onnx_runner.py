"""ONNX Runtime GPU/CPU inference wrapper with dual YOLO26n-pose (NMS-Free) & YOLO11s-ball decoders."""

from __future__ import annotations

from pathlib import Path
from typing import Any

import cv2
import numpy as np
import onnxruntime as ort

from rallypaw_engine.plugins.sdk import (
    BallDetection,
    DetectorPlugin,
    PipelineContext,
    PluginDescriptor,
    PoseDetection,
    RawVideoFrame,
)


def available_providers_ordered() -> list[str]:
    avail = set(ort.get_available_providers())
    preferred = [
        "TensorrtExecutionProvider",
        "CUDAExecutionProvider",
        "CPUExecutionProvider",
    ]
    ordered = [p for p in preferred if p in avail]
    return ordered or ["CPUExecutionProvider"]


def _letterbox(
    image_bgr: np.ndarray, target_h: int, target_w: int
) -> tuple[np.ndarray, float, float, float]:
    h, w = image_bgr.shape[:2]
    scale = min(target_w / max(w, 1), target_h / max(h, 1))
    new_w = int(round(w * scale))
    new_h = int(round(h * scale))
    resized = cv2.resize(image_bgr, (new_w, new_h), interpolation=cv2.INTER_LINEAR)
    pad_x = (target_w - new_w) * 0.5
    pad_y = (target_h - new_h) * 0.5
    canvas = np.full((target_h, target_w, 3), 114, dtype=np.uint8)
    x0 = int(round(pad_x - 0.1))
    y0 = int(round(pad_y - 0.1))
    canvas[y0 : y0 + new_h, x0 : x0 + new_w] = resized
    rgb = cv2.cvtColor(canvas, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
    chw = np.transpose(rgb, (2, 0, 1))[None, ...]
    return np.ascontiguousarray(chw), scale, float(x0), float(y0)


def _nms_xyxy(boxes: np.ndarray, scores: np.ndarray, iou_thresh: float = 0.45) -> list[int]:
    if len(scores) == 0:
        return []
    order = scores.argsort()[::-1]
    keep: list[int] = []
    while order.size > 0:
        i = int(order[0])
        keep.append(i)
        if order.size == 1:
            break
        rest = order[1:]
        xx1 = np.maximum(boxes[i, 0], boxes[rest, 0])
        yy1 = np.maximum(boxes[i, 1], boxes[rest, 1])
        xx2 = np.minimum(boxes[i, 2], boxes[rest, 2])
        yy2 = np.minimum(boxes[i, 3], boxes[rest, 3])
        inter = np.maximum(0.0, xx2 - xx1) * np.maximum(0.0, yy2 - yy1)
        area_i = max(0.0, boxes[i, 2] - boxes[i, 0]) * max(0.0, boxes[i, 3] - boxes[i, 1])
        area_r = np.maximum(0.0, boxes[rest, 2] - boxes[rest, 0]) * np.maximum(
            0.0, boxes[rest, 3] - boxes[rest, 1]
        )
        iou = inter / np.maximum(area_i + area_r - inter, 1e-6)
        order = rest[iou <= iou_thresh]
    return keep


class OnnxYoloPoseDetector(DetectorPlugin):
    """Supports both YOLO26n-pose NMS-Free [1, N, 57] and legacy YOLO11-pose [1, 56, N]."""

    descriptor = PluginDescriptor(
        plugin_id="builtin.onnx.yolo_pose",
        version="1.1.0",
        kind="detector",
        description="ONNX Runtime dual-format YOLO pose detector (YOLO26n NMS-Free & YOLO11).",
        capabilities=["pose_coco17", "onnx_cpu", "onnx_cuda", "onnx_tensorrt"],
    )

    def __init__(
        self,
        model_path: Path | str,
        conf_threshold: float = 0.25,
        providers: list[str] | None = None,
    ) -> None:
        self.model_path = Path(model_path)
        self.conf_threshold = conf_threshold
        self.providers = providers or available_providers_ordered()
        self.session = ort.InferenceSession(str(self.model_path), providers=self.providers)
        inp = self.session.get_inputs()[0]
        self.input_name = inp.name
        shape = inp.shape
        self.input_h = int(shape[2]) if isinstance(shape[2], int) else 640
        self.input_w = int(shape[3]) if isinstance(shape[3], int) else 640

    @property
    def active_provider(self) -> str:
        active = self.session.get_providers()
        return active[0] if active else "CPUExecutionProvider"

    def detect_image(self, image_bgr: np.ndarray) -> list[PoseDetection]:
        tensor, scale, pad_x, pad_y = _letterbox(image_bgr, self.input_h, self.input_w)
        out = self.session.run(None, {self.input_name: tensor})[0]
        arr = np.squeeze(out, axis=0)

        # Dual-format dispatch matching RallyPaw v1.0.6:
        # Format A (YOLO26n NMS-Free): [N, 57] => [x1, y1, x2, y2, score, class_id, 17*(kx, ky, ks)]
        if arr.ndim == 2 and arr.shape[1] == 57:
            return self._decode_nms_free_57(arr, scale, pad_x, pad_y)
        # Format B (Legacy YOLO11): [56, N] => [cx, cy, w, h, score, 17*(kx, ky, ks)]
        if arr.ndim == 2 and arr.shape[0] == 56:
            return self._decode_legacy_56(arr.T, scale, pad_x, pad_y)
        if arr.ndim == 2 and arr.shape[1] == 56:
            return self._decode_legacy_56(arr, scale, pad_x, pad_y)
        return []

    def _decode_nms_free_57(
        self, rows: np.ndarray, scale: float, pad_x: float, pad_y: float
    ) -> list[PoseDetection]:
        detections: list[PoseDetection] = []
        inv_scale = 1.0 / max(scale, 1e-6)
        for row in rows:
            score = float(row[4])
            if score < self.conf_threshold:
                continue
            x1 = float((row[0] - pad_x) * inv_scale)
            y1 = float((row[1] - pad_y) * inv_scale)
            x2 = float((row[2] - pad_x) * inv_scale)
            y2 = float((row[3] - pad_y) * inv_scale)
            kps: list[tuple[float, float, float]] = []
            for k in range(17):
                base = 6 + k * 3
                kx = float((row[base] - pad_x) * inv_scale)
                ky = float((row[base + 1] - pad_y) * inv_scale)
                ks = float(np.clip(row[base + 2], 0.0, 1.0))
                kps.append((kx, ky, ks))
            detections.append(
                PoseDetection(
                    bbox=(x1, y1, x2, y2),
                    confidence=float(np.clip(score, 0.0, 1.0)),
                    keypoints=kps,
                    keypoint_schema="coco17",
                )
            )
        return detections

    def _decode_legacy_56(
        self, rows: np.ndarray, scale: float, pad_x: float, pad_y: float
    ) -> list[PoseDetection]:
        scores = rows[:, 4]
        mask = scores >= self.conf_threshold
        filtered = rows[mask]
        if filtered.size == 0:
            return []
        cx = filtered[:, 0]
        cy = filtered[:, 1]
        bw = filtered[:, 2]
        bh = filtered[:, 3]
        boxes = np.stack([cx - bw * 0.5, cy - bh * 0.5, cx + bw * 0.5, cy + bh * 0.5], axis=1)
        keep = _nms_xyxy(boxes, filtered[:, 4], iou_thresh=0.45)
        inv_scale = 1.0 / max(scale, 1e-6)
        detections: list[PoseDetection] = []
        for idx in keep:
            row = filtered[idx]
            b = boxes[idx]
            kps = [
                (
                    float((row[5 + k * 3] - pad_x) * inv_scale),
                    float((row[5 + k * 3 + 1] - pad_y) * inv_scale),
                    float(np.clip(row[5 + k * 3 + 2], 0.0, 1.0)),
                )
                for k in range(17)
            ]
            detections.append(
                PoseDetection(
                    bbox=(
                        float((b[0] - pad_x) * inv_scale),
                        float((b[1] - pad_y) * inv_scale),
                        float((b[2] - pad_x) * inv_scale),
                        float((b[3] - pad_y) * inv_scale),
                    ),
                    confidence=float(np.clip(row[4], 0.0, 1.0)),
                    keypoints=kps,
                    keypoint_schema="coco17",
                )
            )
        return detections

    def detect(self, frame: RawVideoFrame, ctx: PipelineContext) -> dict[str, list[Any]]:
        return {"poses": self.detect_image(frame.image_bgr)}


class OnnxYoloBallDetector(DetectorPlugin):
    """ONNX Runtime YOLO11s-ball detector supporting [1, 5, N] outputs."""

    descriptor = PluginDescriptor(
        plugin_id="builtin.onnx.yolo_ball",
        version="1.1.0",
        kind="detector",
        description="ONNX Runtime YOLO shuttlecock detector ([1, 5, N]).",
        capabilities=["ball_2d", "onnx_cpu", "onnx_cuda", "onnx_tensorrt"],
    )

    def __init__(
        self,
        model_path: Path | str,
        conf_threshold: float = 0.18,
        providers: list[str] | None = None,
    ) -> None:
        self.model_path = Path(model_path)
        self.conf_threshold = conf_threshold
        self.providers = providers or available_providers_ordered()
        self.session = ort.InferenceSession(str(self.model_path), providers=self.providers)
        inp = self.session.get_inputs()[0]
        self.input_name = inp.name
        shape = inp.shape
        self.input_h = int(shape[2]) if isinstance(shape[2], int) else 640
        self.input_w = int(shape[3]) if isinstance(shape[3], int) else 640

    def detect_image(self, image_bgr: np.ndarray) -> list[BallDetection]:
        h, w = image_bgr.shape[:2]
        frame_area = float(max(h * w, 1))
        tensor, scale, pad_x, pad_y = _letterbox(image_bgr, self.input_h, self.input_w)
        out = self.session.run(None, {self.input_name: tensor})[0]
        arr = np.squeeze(out, axis=0)
        if arr.ndim == 2 and arr.shape[0] == 5:
            rows = arr.T
        elif arr.ndim == 2 and arr.shape[1] >= 5:
            rows = arr
        else:
            return []

        scores = rows[:, 4]
        mask = scores >= self.conf_threshold
        filtered = rows[mask]
        if filtered.size == 0:
            return []

        cx, cy, bw, bh = filtered[:, 0], filtered[:, 1], filtered[:, 2], filtered[:, 3]
        boxes = np.stack([cx - bw * 0.5, cy - bh * 0.5, cx + bw * 0.5, cy + bh * 0.5], axis=1)
        keep = _nms_xyxy(boxes, filtered[:, 4], iou_thresh=0.45)

        inv_scale = 1.0 / max(scale, 1e-6)
        results: list[BallDetection] = []
        for idx in keep:
            b = boxes[idx]
            x1 = float((b[0] - pad_x) * inv_scale)
            y1 = float((b[1] - pad_y) * inv_scale)
            x2 = float((b[2] - pad_x) * inv_scale)
            y2 = float((b[3] - pad_y) * inv_scale)
            box_w = max(x2 - x1, 1e-3)
            box_h = max(y2 - y1, 1e-3)
            area_ratio = (box_w * box_h) / frame_area
            aspect = max(box_w / box_h, box_h / box_w)
            if area_ratio > 0.008 or aspect > 4.5:
                continue
            results.append(
                BallDetection(
                    center=(0.5 * (x1 + x2), 0.5 * (y1 + y2)),
                    bbox=(x1, y1, x2, y2),
                    confidence=float(np.clip(filtered[idx, 4], 0.0, 1.0)),
                )
            )
        results.sort(key=lambda d: d.confidence, reverse=True)
        return results

    def detect(self, frame: RawVideoFrame, ctx: PipelineContext) -> dict[str, list[Any]]:
        return {"balls": self.detect_image(frame.image_bgr)}
