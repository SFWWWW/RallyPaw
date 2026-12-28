"""FastAPI REST & WebSocket server for RallyPaw PC Compute Engine (Protocol v2.0)."""

from __future__ import annotations

import asyncio
import json
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any

from fastapi import Depends, FastAPI, Header, HTTPException, Request, WebSocket, WebSocketDisconnect
from fastapi.responses import FileResponse
from pydantic import BaseModel

from rallypaw_engine import __version__
from rallypaw_engine.config import EngineConfig
from rallypaw_engine.models.v2 import (
    AssetsManifestV2,
    JobConfigV2,
    JobMode,
    PairingClaimRequestV2,
)
from rallypaw_engine.plugins.registry import PluginRegistry, build_default_registry
from rallypaw_engine.runtime.onnx_runner import available_providers_ordered
from rallypaw_engine.server.jobs import JobManager
from rallypaw_engine.server.pairing import LanPairingManager
from rallypaw_engine.server.uploads import ChunkedUploadManager


class InitUploadRequest(BaseModel):
    filename: str
    total_chunks: int
    expected_sha256: str | None = None


class SubmitJobRequest(BaseModel):
    mode: JobMode = "offline_video"
    config: JobConfigV2


def create_app(
    config: EngineConfig | None = None,
    registry: PluginRegistry | None = None,
    detectors_factory: Any = None,
) -> FastAPI:
    cfg = config or EngineConfig()
    cfg.ensure_dirs()
    reg = registry or build_default_registry()
    providers = available_providers_ordered()
    capabilities = ["protocol_v2", "doubles_tracking", "realtime_stream"] + [
        p.replace("ExecutionProvider", "").lower() for p in providers
    ]

    pairing = LanPairingManager(
        db_path=cfg.resolved_db_path,
        node_id=cfg.node_id,
        node_name=cfg.node_name,
        host=cfg.host,
        port=cfg.port,
        pairing_ttl_sec=cfg.pairing_ttl_sec,
        token_ttl_sec=cfg.token_ttl_sec,
    )
    uploads = ChunkedUploadManager(cfg.data_dir / "uploads")
    jobs = JobManager(
        config=cfg,
        uploads=uploads,
        registry=reg,
        detectors_factory=detectors_factory,
    )

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        if cfg.enable_mdns:
            pairing.start_mdns(capabilities)
        try:
            yield
        finally:
            pairing.stop_mdns()

    app = FastAPI(
        title="RallyPaw PC Engine API",
        version="2.0.0",
        description="Protocol v2.0 local & LAN badminton compute engine.",
        lifespan=lifespan,
    )
    app.state.config = cfg
    app.state.pairing = pairing
    app.state.uploads = uploads
    app.state.jobs = jobs
    app.state.registry = reg

    def require_lan_auth(authorization: str | None = Header(default=None)) -> dict[str, Any]:
        if not authorization or not authorization.startswith("Bearer "):
            raise HTTPException(status_code=401, detail="Missing Bearer token")
        token = authorization.removeprefix("Bearer ").strip()
        client = pairing.verify_token(token)
        if client is None:
            raise HTTPException(status_code=401, detail="Invalid or expired LAN token")
        return client

    @app.get("/api/v2/health")
    def health() -> dict[str, Any]:
        return {
            "status": "ok",
            "engine_version": __version__,
            "protocol_version": "2.0",
            "node": pairing.discovery_announcement(capabilities).model_dump(),
            "onnx_providers": providers,
            "vram_budget_mb": cfg.vram_budget_mb,
            "max_gpu_concurrency": cfg.max_gpu_concurrency,
            "loaded_plugins": len(reg.list_descriptors()),
        }

    @app.get("/api/v2/plugins")
    def list_plugins() -> dict[str, Any]:
        return {"protocol_version": "2.0", "plugins": reg.to_summary_list()}

    @app.post("/api/v2/pairing/code")
    def create_pairing_code() -> dict[str, Any]:
        return pairing.create_pairing_code().model_dump()

    @app.post("/api/v2/pairing/claim")
    def claim_pairing_code(body: PairingClaimRequestV2) -> dict[str, Any]:
        claimed = pairing.claim_pairing_code(
            code=body.code,
            client_device_id=body.client_device_id,
            client_name=body.client_name,
            platform=body.platform,
        )
        if claimed is None:
            raise HTTPException(status_code=401, detail="Invalid, used, or expired pairing code")
        return claimed.model_dump()

    @app.post("/api/v2/uploads")
    def init_upload(
        body: InitUploadRequest,
        _client: dict[str, Any] = Depends(require_lan_auth),
    ) -> dict[str, Any]:
        return uploads.init_upload(
            filename=body.filename,
            total_chunks=body.total_chunks,
            expected_sha256=body.expected_sha256,
        )

    @app.put("/api/v2/uploads/{upload_id}/chunks/{chunk_index}")
    async def put_chunk(
        upload_id: str,
        chunk_index: int,
        request: Request,
        _client: dict[str, Any] = Depends(require_lan_auth),
    ) -> dict[str, Any]:
        data = await request.body()
        try:
            return uploads.put_chunk(upload_id, chunk_index, data)
        except FileNotFoundError as exc:
            raise HTTPException(status_code=404, detail=str(exc)) from exc
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

    @app.post("/api/v2/uploads/{upload_id}/complete")
    def complete_upload(
        upload_id: str,
        _client: dict[str, Any] = Depends(require_lan_auth),
    ) -> dict[str, Any]:
        try:
            return uploads.complete_upload(upload_id)
        except FileNotFoundError as exc:
            raise HTTPException(status_code=404, detail=str(exc)) from exc
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

    @app.post("/api/v2/jobs", status_code=201)
    async def submit_job(
        body: SubmitJobRequest,
        _client: dict[str, Any] = Depends(require_lan_auth),
    ) -> dict[str, Any]:
        job = await jobs.submit_job(job_config=body.config, mode=body.mode)
        return job.model_dump()

    @app.get("/api/v2/jobs")
    def list_jobs(_client: dict[str, Any] = Depends(require_lan_auth)) -> dict[str, Any]:
        return {"protocol_version": "2.0", "jobs": [j.model_dump() for j in jobs.list_jobs()]}

    @app.get("/api/v2/jobs/{job_id}")
    def get_job(
        job_id: str,
        _client: dict[str, Any] = Depends(require_lan_auth),
    ) -> dict[str, Any]:
        job = jobs.get_job(job_id)
        if job is None:
            raise HTTPException(status_code=404, detail="Job not found")
        return job.model_dump()

    @app.post("/api/v2/jobs/{job_id}/cancel")
    async def cancel_job(
        job_id: str,
        _client: dict[str, Any] = Depends(require_lan_auth),
    ) -> dict[str, Any]:
        job = await jobs.cancel_job(job_id)
        if job is None:
            raise HTTPException(status_code=404, detail="Job not found")
        return job.model_dump()

    def _session_dir(session_id: str) -> Path:
        sdir = (cfg.data_dir / "sessions" / session_id).resolve()
        root = (cfg.data_dir / "sessions").resolve()
        if root not in sdir.parents or not sdir.exists():
            raise HTTPException(status_code=404, detail="Session not found")
        return sdir

    @app.get("/api/v2/sessions/{session_id}/manifest")
    def get_session_manifest(
        session_id: str,
        _client: dict[str, Any] = Depends(require_lan_auth),
    ) -> dict[str, Any]:
        sdir = _session_dir(session_id)
        return json.loads((sdir / "manifest.json").read_text(encoding="utf-8"))

    @app.get("/api/v2/sessions/{session_id}/analytics")
    def get_session_analytics(
        session_id: str,
        _client: dict[str, Any] = Depends(require_lan_auth),
    ) -> dict[str, Any]:
        sdir = _session_dir(session_id)
        return json.loads((sdir / "analytics.json").read_text(encoding="utf-8"))

    @app.get("/api/v2/sessions/{session_id}/assets")
    def get_session_assets(
        session_id: str,
        _client: dict[str, Any] = Depends(require_lan_auth),
    ) -> dict[str, Any]:
        sdir = _session_dir(session_id)
        return json.loads((sdir / "assets.json").read_text(encoding="utf-8"))

    @app.get("/api/v2/sessions/{session_id}/assets/{asset_id}")
    def download_session_asset(
        session_id: str,
        asset_id: str,
        _client: dict[str, Any] = Depends(require_lan_auth),
    ) -> FileResponse:
        sdir = _session_dir(session_id)
        assets = AssetsManifestV2.model_validate_json((sdir / "assets.json").read_text(encoding="utf-8"))
        for entry in assets.assets:
            if entry.asset_id == asset_id:
                target = (sdir / entry.relative_key).resolve()
                if sdir not in target.parents or not target.exists():
                    raise HTTPException(status_code=404, detail="Asset file missing")
                return FileResponse(path=target, media_type=entry.mime_type, filename=target.name)
        raise HTTPException(status_code=404, detail="Asset ID not found")

    @app.websocket("/ws/v2/jobs/{job_id}")
    async def ws_job_progress(websocket: WebSocket, job_id: str) -> None:
        await websocket.accept()
        q = jobs.hub.subscribe_job(job_id)
        try:
            while True:
                ev = await asyncio.wait_for(q.get(), timeout=30.0)
                await websocket.send_text(ev.model_dump_json())
                if ev.event_type in ("job_completed", "job_failed"):
                    break
        except (WebSocketDisconnect, asyncio.TimeoutError):
            pass
        finally:
            jobs.hub.unsubscribe_job(job_id, q)

    @app.websocket("/ws/v2/stream/{session_id}")
    async def ws_vision_stream(websocket: WebSocket, session_id: str) -> None:
        await websocket.accept()
        q = jobs.hub.subscribe_session(session_id)
        try:
            while True:
                ev = await asyncio.wait_for(q.get(), timeout=30.0)
                await websocket.send_text(ev.model_dump_json())
                if ev.event_type in ("job_completed", "job_failed"):
                    break
        except (WebSocketDisconnect, asyncio.TimeoutError):
            pass
        finally:
            jobs.hub.unsubscribe_session(session_id, q)

    return app
