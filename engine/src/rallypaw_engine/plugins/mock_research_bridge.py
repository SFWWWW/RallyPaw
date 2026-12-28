"""Public mock research bridge plugins verifying zero-invasion extensibility for Bad* workflows.

Demonstrates how a separate private repository can attach:
1. Optical sync-LED / NTP clock alignment (`SyncCalibratorPlugin`)
2. Singles/doubles dynamic semantic AOI labeling (`AnalyzerPlugin`)
3. Low-latency 10-15 Hz realtime telemetry sink & research export (`SinkPlugin`)
without modifying a single line of the open-source RallyPaw engine core.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import rallypaw_core

from rallypaw_engine.models.v2 import (
    AnalyticsV2,
    ClockSyncModelV2,
    FrameV2,
    ManifestV2,
    StreamEventV2,
)
from rallypaw_engine.plugins.sdk import (
    AnalyzerPlugin,
    PipelineContext,
    PluginDescriptor,
    SinkPlugin,
    SyncCalibratorPlugin,
)


class MockSyncCalibratorPlugin(SyncCalibratorPlugin):
    descriptor = PluginDescriptor(
        plugin_id="mock.research.sync",
        version="0.1.0",
        kind="sync_calibrator",
        description="Reference sync-LED / 4-timestamp clock calibrator writing extensions.mock_sync.",
        capabilities=["sync_led", "ntp_4ts"],
    )

    def calibrate(
        self,
        camera_id: str,
        frames_meta: list[dict[str, Any]],
        ctx: PipelineContext,
    ) -> ClockSyncModelV2:
        cfg = ctx.config.get("mock.research.sync", {})
        src_pulses = cfg.get("source_pulses_us") or [1_000_000, 11_000_000]
        dst_pulses = cfg.get("master_pulses_us") or [1_735_327_801_000_000, 1_735_327_811_000_500]
        fitted = rallypaw_core.fit_sync_alignment(src_pulses, dst_pulses)
        ctx.manifest.extensions["mock_sync"] = {
            "calibrated_camera": camera_id,
            "matched_events": fitted.matched_events,
            "residual_ms": fitted.residual_ms,
        }
        return ClockSyncModelV2(
            method="sync_led",
            scale=fitted.scale,
            offset_us=fitted.offset_us,
            residual_ms=fitted.residual_ms,
            matched_events=fitted.matched_events,
            reference_clock_id="mock_master_clock",
        )


class MockDoublesAoiAnalyzerPlugin(AnalyzerPlugin):
    descriptor = PluginDescriptor(
        plugin_id="mock.research.aoi",
        version="0.1.0",
        kind="analyzer",
        description="Reference singles/doubles dynamic semantic AOI enricher writing extensions.mock_aoi.",
        capabilities=["singles_aoi", "doubles_aoi"],
    )

    def on_frame(self, frame: FrameV2, ctx: PipelineContext) -> FrameV2:
        upper_count = 0
        lower_count = 0
        for ent in frame.entities:
            if ent.court_side == "upper":
                upper_count += 1
                label = f"opponent_{upper_count}"
            elif ent.court_side == "lower":
                lower_count += 1
                label = "self" if lower_count == 1 else "partner"
            else:
                label = "court_other"
            has_racket_arm = bool(ent.keypoints and len(ent.keypoints) >= 11)
            ent.extensions["mock_aoi"] = {
                "semantic_label": label,
                "racket_arm_visible": has_racket_arm,
            }
        return frame

    def on_session_complete(
        self, frames: list[FrameV2], analytics: AnalyticsV2, ctx: PipelineContext
    ) -> AnalyticsV2:
        label_counts: dict[str, int] = {}
        for f in frames:
            for ent in f.entities:
                lbl = ent.extensions.get("mock_aoi", {}).get("semantic_label", "unknown")
                label_counts[lbl] = label_counts.get(lbl, 0) + 1
        analytics.extensions["mock_aoi"] = {
            "entity_label_frame_counts": label_counts,
            "event_locked_hit_timestamps_us": [h.host_ts_us for h in analytics.hits],
        }
        return analytics


class MockRealtimeBridgeSinkPlugin(SinkPlugin):
    descriptor = PluginDescriptor(
        plugin_id="mock.research.sink",
        version="0.1.0",
        kind="sink",
        description="Reference 10-15 Hz realtime stream consumer & research summary exporter.",
        capabilities=["realtime_15hz_bridge", "research_export"],
    )

    def __init__(self) -> None:
        self.received_events: list[StreamEventV2] = []

    def setup(self, ctx: PipelineContext, plugin_config: dict[str, Any]) -> None:
        self.received_events = []
        ctx.shared_state["mock_sink_events"] = self.received_events

    def on_stream_event(self, event: StreamEventV2, ctx: PipelineContext) -> None:
        self.received_events.append(event)

    def on_session_export(
        self,
        bundle_dir: str,
        manifest: ManifestV2,
        frames: list[FrameV2],
        analytics: AnalyticsV2,
        ctx: PipelineContext,
    ) -> None:
        out_path = Path(bundle_dir) / "plugin_mock_bridge_summary.json"
        payload = {
            "session_id": manifest.session_id,
            "stream_events_received": len(self.received_events),
            "vision_frame_events": sum(
                1 for e in self.received_events if e.event_type == "vision_frame"
            ),
            "hit_events": len(analytics.hits),
            "causal_shot_ids": [h.shot_id for h in analytics.hits],
        }
        out_path.write_text(json.dumps(payload, indent=2), encoding="utf-8")
