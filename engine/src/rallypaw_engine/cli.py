"""RallyPaw PC Engine CLI (`rallypaw analyze / serve / migrate-v1 / plugins / validate`)."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Literal, Optional

import rallypaw_core
import typer
import uvicorn

from rallypaw_engine.config import EngineConfig
from rallypaw_engine.migration.schema_v1_importer import migrate_v1_directory
from rallypaw_engine.models.v2 import JobConfigV2, MatchFormat
from rallypaw_engine.pipeline.runner import AnalysisPipelineRunner
from rallypaw_engine.plugins.registry import build_default_registry
from rallypaw_engine.runtime.onnx_runner import OnnxYoloBallDetector, OnnxYoloPoseDetector
from rallypaw_engine.runtime.video_io import PyAVFrameSource
from rallypaw_engine.server.app import create_app

app = typer.Typer(
    name="rallypaw",
    help="RallyPaw v1.1.0 PC Compute Engine CLI (Protocol v2.0, Rust Core, Plugin SDK, LAN Server).",
)


@app.command("analyze")
def cmd_analyze(
    video: Path = typer.Argument(..., exists=True, help="Path to input video file."),
    out: Path = typer.Option(Path("./outputs"), "--out", "-o", help="Output sessions root directory."),
    match_format: MatchFormat = typer.Option("singles", "--format", help="singles | doubles | drill"),
    frame_stride: int = typer.Option(1, "--stride", min=1, help="Frame decode stride."),
    frame_format: Literal["parquet", "jsonl", "jsonl.zst"] = typer.Option(
        "parquet", "--frame-format", help="Frame storage format."
    ),
    render_video: bool = typer.Option(False, "--render-video", help="Render two-phase annotated MP4."),
    plugins: list[str] = typer.Option([], "--plugin", help="Enable plugin ID (repeatable)."),
    models_dir: Optional[Path] = typer.Option(None, "--models-dir", help="Override ONNX models directory."),
) -> None:
    """Analyze a badminton video offline and write a Protocol v2.0 session bundle."""
    cfg = EngineConfig()
    if models_dir is not None:
        cfg.models_dir = models_dir

    detectors = []
    pose_onnx = cfg.models_dir / "yolo26n-pose.onnx"
    ball_onnx = cfg.models_dir / "yolo11s-ball.onnx"
    if pose_onnx.exists():
        detectors.append(OnnxYoloPoseDetector(pose_onnx))
    if ball_onnx.exists():
        detectors.append(OnnxYoloBallDetector(ball_onnx))

    job_cfg = JobConfigV2(
        match_format=match_format,
        source_uri=str(video),
        frame_stride=frame_stride,
        frame_storage_format=frame_format,
        render_annotated_video=render_video,
        enabled_plugins=plugins,
    )
    runner = AnalysisPipelineRunner()
    manifest, frames, analytics, assets = runner.run(
        source=PyAVFrameSource(video),
        detectors=detectors,
        config=job_cfg,
        output_dir=out,
        source_video_path=video,
    )
    typer.echo(
        json.dumps(
            {
                "session_id": manifest.session_id,
                "bundle_dir": str(out / manifest.session_id),
                "frames": len(frames),
                "rallies": analytics.summary.total_rallies,
                "hits": analytics.summary.total_hits,
                "shots": analytics.summary.total_shots,
                "assets": len(assets.assets),
            },
            indent=2,
        )
    )


@app.command("serve")
def cmd_serve(
    host: str = typer.Option("127.0.0.1", "--host", help="Bind host (use 0.0.0.0 for LAN)."),
    port: int = typer.Option(8765, "--port", help="HTTP/WS port."),
    mdns: bool = typer.Option(False, "--mdns", help="Broadcast _rallypaw._tcp.local. mDNS announcement."),
    data_dir: Optional[Path] = typer.Option(None, "--data-dir", help="Override engine data directory."),
) -> None:
    """Start the local/LAN RallyPaw PC Compute Engine REST & WebSocket server."""
    cfg = EngineConfig(host=host, port=port, enable_mdns=mdns)
    if data_dir is not None:
        cfg.data_dir = data_dir
    fastapi_app = create_app(config=cfg)
    uvicorn.run(fastapi_app, host=host, port=port)


@app.command("migrate-v1")
def cmd_migrate_v1(
    v1_dir: Path = typer.Argument(..., exists=True, file_okay=False, help="Legacy Schema 1.0 directory."),
    out: Path = typer.Option(Path("./outputs"), "--out", "-o", help="Output root directory."),
    frame_format: Literal["parquet", "jsonl", "jsonl.zst"] = typer.Option("parquet", "--frame-format"),
) -> None:
    """Migrate a legacy RallyPaw v1.0.x (Schema 1.0) directory into a Protocol v2.0 bundle."""
    bundle_dir, manifest, frames, analytics, assets = migrate_v1_directory(
        v1_dir=v1_dir,
        output_root=out,
        frame_format=frame_format,
    )
    typer.echo(
        json.dumps(
            {
                "session_id": manifest.session_id,
                "bundle_dir": str(bundle_dir),
                "frames_migrated": len(frames),
                "hits": analytics.summary.total_hits,
                "assets": len(assets.assets),
            },
            indent=2,
        )
    )


@app.command("plugins")
def cmd_plugins() -> None:
    """List all discovered RallyPaw in-process plugins (entry_points: rallypaw.plugins)."""
    reg = build_default_registry()
    typer.echo(json.dumps(reg.to_summary_list(), indent=2))


@app.command("validate")
def cmd_validate(
    bundle_dir: Path = typer.Argument(..., exists=True, file_okay=False, help="Protocol v2.0 bundle dir."),
) -> None:
    """Validate a Protocol v2.0 session bundle using the Rust rallypaw_core validator."""
    manifest_raw = (bundle_dir / "manifest.json").read_text(encoding="utf-8")
    assets_raw = (bundle_dir / "assets.json").read_text(encoding="utf-8")
    rallypaw_core.validate_manifest_json(manifest_raw)
    rallypaw_core.validate_assets_json(assets_raw)
    typer.echo(f"[OK] Validated Protocol v2.0 bundle: {bundle_dir}")
