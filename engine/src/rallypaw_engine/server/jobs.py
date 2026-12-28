"""SQLite-persisted async job queue with GPU VRAM concurrency budget and WS event broadcast."""

from __future__ import annotations

import asyncio
import sqlite3
import time
import uuid
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from rallypaw_engine.config import EngineConfig
from rallypaw_engine.models.v2 import JobConfigV2, JobMode, JobV2, StreamEventV2
from rallypaw_engine.pipeline.runner import AnalysisPipelineRunner
from rallypaw_engine.plugins.registry import PluginRegistry, build_default_registry
from rallypaw_engine.plugins.sdk import DetectorPlugin, FrameSourcePlugin
from rallypaw_engine.runtime.onnx_runner import OnnxYoloBallDetector, OnnxYoloPoseDetector
from rallypaw_engine.runtime.video_io import PyAVFrameSource
from rallypaw_engine.server.uploads import ChunkedUploadManager


class EventHub:
    """In-memory pub/sub hub pushing StreamEventV2 updates to connected WebSocket clients."""

    def __init__(self) -> None:
        self._job_subs: dict[str, list[asyncio.Queue[StreamEventV2]]] = defaultdict(list)
        self._session_subs: dict[str, list[asyncio.Queue[StreamEventV2]]] = defaultdict(list)

    def subscribe_job(self, job_id: str) -> asyncio.Queue[StreamEventV2]:
        q: asyncio.Queue[StreamEventV2] = asyncio.Queue(maxsize=256)
        self._job_subs[job_id].append(q)
        return q

    def unsubscribe_job(self, job_id: str, q: asyncio.Queue[StreamEventV2]) -> None:
        if q in self._job_subs.get(job_id, []):
            self._job_subs[job_id].remove(q)

    def subscribe_session(self, session_id: str) -> asyncio.Queue[StreamEventV2]:
        q: asyncio.Queue[StreamEventV2] = asyncio.Queue(maxsize=256)
        self._session_subs[session_id].append(q)
        return q

    def unsubscribe_session(self, session_id: str, q: asyncio.Queue[StreamEventV2]) -> None:
        if q in self._session_subs.get(session_id, []):
            self._session_subs[session_id].remove(q)

    def publish_threadsafe(self, loop: asyncio.AbstractEventLoop, event: StreamEventV2) -> None:
        def _push() -> None:
            targets: list[asyncio.Queue[StreamEventV2]] = []
            if event.job_id:
                targets.extend(self._job_subs.get(event.job_id, []))
            if event.session_id:
                targets.extend(self._session_subs.get(event.session_id, []))
            for q in targets:
                if q.full():
                    try:
                        q.get_nowait()
                    except asyncio.QueueEmpty:
                        pass
                try:
                    q.put_nowait(event)
                except asyncio.QueueFull:
                    pass

        loop.call_soon_threadsafe(_push)


class JobManager:
    """SQLite-persisted async job manager enforcing single-GPU VRAM concurrency."""

    def __init__(
        self,
        config: EngineConfig,
        uploads: ChunkedUploadManager,
        registry: PluginRegistry | None = None,
        detectors_factory: Any = None,
    ) -> None:
        self.config = config
        self.uploads = uploads
        self.registry = registry or build_default_registry()
        self.hub = EventHub()
        self._detectors_factory = detectors_factory
        self._gpu_semaphore = asyncio.Semaphore(max(1, config.max_gpu_concurrency))
        self._tasks: dict[str, asyncio.Task[None]] = {}
        self._init_db()

    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(self.config.resolved_db_path)
        conn.row_factory = sqlite3.Row
        return conn

    def _init_db(self) -> None:
        self.config.ensure_dirs()
        with self._connect() as conn:
            conn.execute(
                """
                CREATE TABLE IF NOT EXISTS jobs (
                    job_id TEXT PRIMARY KEY,
                    session_id TEXT,
                    status TEXT NOT NULL,
                    payload_json TEXT NOT NULL,
                    created_at TEXT NOT NULL
                )
                """
            )

    def _save_job(self, job: JobV2) -> None:
        with self._connect() as conn:
            conn.execute(
                """
                INSERT OR REPLACE INTO jobs (job_id, session_id, status, payload_json, created_at)
                VALUES (?, ?, ?, ?, ?)
                """,
                (job.job_id, job.session_id, job.status, job.model_dump_json(), job.created_at),
            )

    def get_job(self, job_id: str) -> JobV2 | None:
        with self._connect() as conn:
            row = conn.execute("SELECT payload_json FROM jobs WHERE job_id = ?", (job_id,)).fetchone()
        if row is None:
            return None
        return JobV2.model_validate_json(row["payload_json"])

    def list_jobs(self, limit: int = 50) -> list[JobV2]:
        with self._connect() as conn:
            rows = conn.execute(
                "SELECT payload_json FROM jobs ORDER BY created_at DESC LIMIT ?", (limit,)
            ).fetchall()
        return [JobV2.model_validate_json(r["payload_json"]) for r in rows]

    def _default_detectors(self) -> list[DetectorPlugin]:
        if self._detectors_factory is not None:
            return self._detectors_factory()
        dets: list[DetectorPlugin] = []
        pose_path = self.config.models_dir / "yolo26n-pose.onnx"
        ball_path = self.config.models_dir / "yolo11s-ball.onnx"
        if pose_path.exists():
            dets.append(OnnxYoloPoseDetector(pose_path))
        if ball_path.exists():
            dets.append(OnnxYoloBallDetector(ball_path))
        return dets

    async def submit_job(
        self,
        job_config: JobConfigV2,
        mode: JobMode = "offline_video",
        source_override: FrameSourcePlugin | None = None,
    ) -> JobV2:
        now_iso = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
        job_id = f"job_{uuid.uuid4().hex[:12]}"
        session_id = f"sess_{uuid.uuid4().hex[:12]}"
        job = JobV2(
            job_id=job_id,
            session_id=session_id,
            mode=mode,
            status="queued",
            progress=0.0,
            stage="queued",
            created_at=now_iso,
            config=job_config,
        )
        self._save_job(job)

        loop = asyncio.get_running_loop()
        task = asyncio.create_task(self._execute_job(job, loop, source_override))
        self._tasks[job_id] = task
        return job

    async def cancel_job(self, job_id: str) -> JobV2 | None:
        job = self.get_job(job_id)
        if job is None:
            return None
        task = self._tasks.get(job_id)
        if task is not None and not task.done():
            task.cancel()
        if job.status in ("queued", "running"):
            job.status = "canceled"
            job.stage = "canceled"
            job.completed_at = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
            self._save_job(job)
        return job

    async def _execute_job(
        self,
        job: JobV2,
        loop: asyncio.AbstractEventLoop,
        source_override: FrameSourcePlugin | None,
    ) -> None:
        async with self._gpu_semaphore:
            cur = self.get_job(job.job_id)
            if cur is None or cur.status == "canceled":
                return
            job.status = "running"
            job.stage = "initializing"
            job.started_at = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
            self._save_job(job)

            def _run_sync() -> None:
                source_path: Path | None = None
                if source_override is not None:
                    source = source_override
                elif job.config.source_upload_id:
                    source_path = self.uploads.resolve_upload_path(job.config.source_upload_id)
                    source = PyAVFrameSource(source_path, camera_id=job.config.camera_id)
                elif job.config.source_uri:
                    source_path = Path(job.config.source_uri)
                    source = PyAVFrameSource(source_path, camera_id=job.config.camera_id)
                else:
                    raise ValueError("Job requires source_upload_id or source_uri")

                runner = AnalysisPipelineRunner(registry=self.registry, device_id=self.config.node_id)
                detectors = self._default_detectors()
                prog_seq = 0

                def _on_progress(prog: float, stage: str, processed: int, total: int | None) -> None:
                    nonlocal prog_seq
                    job.progress = round(prog, 3)
                    job.stage = stage
                    job.frames_processed = processed
                    job.total_frames = total
                    self._save_job(job)
                    prog_seq += 1
                    self.hub.publish_threadsafe(
                        loop,
                        StreamEventV2(
                            event_type="job_progress",
                            seq=prog_seq,
                            session_id=job.session_id,
                            job_id=job.job_id,
                            camera_id=job.config.camera_id,
                            host_ts_us=time.time_ns() // 1000,
                            payload={
                                "progress": job.progress,
                                "stage": stage,
                                "frames_processed": processed,
                                "total_frames": total,
                            },
                        ),
                    )

                runner.run(
                    source=source,
                    detectors=detectors,
                    config=job.config,
                    output_dir=self.config.data_dir / "sessions",
                    session_id=job.session_id,
                    job_id=job.job_id,
                    source_video_path=source_path,
                    on_event=lambda ev: self.hub.publish_threadsafe(loop, ev),
                    on_progress=_on_progress,
                )

            try:
                await asyncio.to_thread(_run_sync)
                job.status = "completed"
                job.progress = 1.0
                job.stage = "completed"
                job.completed_at = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
                job.result_bundle_uri = f"/api/v2/sessions/{job.session_id}/manifest"
                self._save_job(job)
            except asyncio.CancelledError:
                job.status = "canceled"
                job.stage = "canceled"
                job.completed_at = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
                self._save_job(job)
            except Exception as exc:
                job.status = "failed"
                job.stage = "failed"
                job.error = str(exc)
                job.completed_at = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
                self._save_job(job)
                self.hub.publish_threadsafe(
                    loop,
                    StreamEventV2(
                        event_type="job_failed",
                        seq=1,
                        session_id=job.session_id,
                        job_id=job.job_id,
                        host_ts_us=time.time_ns() // 1000,
                        payload={"error": str(exc)},
                    ),
                )
