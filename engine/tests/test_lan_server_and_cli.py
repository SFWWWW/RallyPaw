"""End-to-end tests for zero-account LAN pairing, chunked upload, SQLite job queue, and CLI."""

from __future__ import annotations

import hashlib
import time
from pathlib import Path

from fastapi.testclient import TestClient
from typer.testing import CliRunner

from rallypaw_engine.cli import app as cli_app
from rallypaw_engine.config import EngineConfig
from rallypaw_engine.runtime.video_io import write_synthetic_mp4
from rallypaw_engine.server.app import create_app


def test_zero_account_lan_pairing_chunked_upload_and_remote_job(tmp_path: Path) -> None:
    cfg = EngineConfig(
        data_dir=tmp_path / "engine_data",
        models_dir=tmp_path / "empty_models",
        node_id="node_test_pc",
        node_name="Test Workstation",
        enable_mdns=False,
    )
    fastapi_app = create_app(config=cfg, detectors_factory=lambda: [])

    mp4_file = write_synthetic_mp4(tmp_path / "mobile_clip.mp4", width=320, height=180, fps=30, num_frames=10)
    raw_bytes = mp4_file.read_bytes()
    expected_sha = hashlib.sha256(raw_bytes).hexdigest()
    mid = len(raw_bytes) // 2
    chunks = [raw_bytes[:mid], raw_bytes[mid:]]

    with TestClient(fastapi_app) as client:
        # 1. Health & plugins
        r_health = client.get("/api/v2/health")
        assert r_health.status_code == 200
        assert r_health.json()["protocol_version"] == "2.0"

        r_plugins = client.get("/api/v2/plugins")
        assert r_plugins.status_code == 200
        plugin_ids = {p["plugin_id"] for p in r_plugins.json()["plugins"]}
        assert {"mock.research.sync", "mock.research.aoi", "mock.research.sink"}.issubset(plugin_ids)

        # 2. Protected endpoints reject unauthenticated calls
        assert client.post("/api/v2/uploads", json={"filename": "a.mp4", "total_chunks": 1}).status_code == 401

        # 3. One-time 6-digit pairing code -> scoped Bearer token
        r_code = client.post("/api/v2/pairing/code")
        assert r_code.status_code == 200
        code = r_code.json()["code"]
        assert len(code) == 6

        r_claim = client.post(
            "/api/v2/pairing/claim",
            json={
                "code": code,
                "client_device_id": "android_test_01",
                "client_name": "Phone",
                "platform": "android",
            },
        )
        assert r_claim.status_code == 200
        token = r_claim.json()["access_token"]
        headers = {"Authorization": f"Bearer {token}"}

        # Reusing one-time pairing code must fail
        assert (
            client.post(
                "/api/v2/pairing/claim",
                json={"code": code, "client_device_id": "attacker", "client_name": "X"},
            ).status_code
            == 401
        )

        # 4. Resumable chunked upload with SHA-256 verification
        r_init = client.post(
            "/api/v2/uploads",
            headers=headers,
            json={
                "filename": "mobile_clip.mp4",
                "total_chunks": 2,
                "expected_sha256": expected_sha,
            },
        )
        assert r_init.status_code == 200
        upload_id = r_init.json()["upload_id"]

        for i, chunk in enumerate(chunks):
            rc = client.put(f"/api/v2/uploads/{upload_id}/chunks/{i}", headers=headers, content=chunk)
            assert rc.status_code == 200
            assert rc.json()["chunk_bytes"] == len(chunk)

        r_done = client.post(f"/api/v2/uploads/{upload_id}/complete", headers=headers)
        assert r_done.status_code == 200
        assert r_done.json()["sha256"] == expected_sha

        # 5. Submit remote job referencing upload_id + 4 corners + mock plugins
        r_job = client.post(
            "/api/v2/jobs",
            headers=headers,
            json={
                "mode": "offline_video",
                "config": {
                    "match_format": "singles",
                    "source_upload_id": upload_id,
                    "corners": [[60, 30], [260, 30], [290, 160], [30, 160]],
                    "frame_storage_format": "parquet",
                    "enabled_plugins": ["mock.research.sync", "mock.research.sink"],
                },
            },
        )
        assert r_job.status_code == 201
        job_id = r_job.json()["job_id"]
        session_id = r_job.json()["session_id"]

        # Poll SQLite job status until completed
        status = "queued"
        for _ in range(100):
            rj = client.get(f"/api/v2/jobs/{job_id}", headers=headers)
            assert rj.status_code == 200
            status = rj.json()["status"]
            if status in ("completed", "failed"):
                break
            time.sleep(0.05)
        assert status == "completed"

        # 6. Fetch manifest, analytics, logical assets, and download Parquet frame stream
        r_man = client.get(f"/api/v2/sessions/{session_id}/manifest", headers=headers)
        assert r_man.status_code == 200
        assert r_man.json()["cameras"][0]["clock_sync"]["method"] == "sync_led"

        r_ana = client.get(f"/api/v2/sessions/{session_id}/analytics", headers=headers)
        assert r_ana.status_code == 200
        assert r_ana.json()["session_id"] == session_id

        r_assets = client.get(f"/api/v2/sessions/{session_id}/assets", headers=headers)
        assert r_assets.status_code == 200
        frame_asset_id = r_assets.json()["assets"][0]["asset_id"]

        r_dl = client.get(f"/api/v2/sessions/{session_id}/assets/{frame_asset_id}", headers=headers)
        assert r_dl.status_code == 200
        assert len(r_dl.content) > 0

        # 7. Verify CLI `rallypaw validate` against completed bundle
        cli = CliRunner()
        res = cli.invoke(cli_app, ["validate", str(cfg.data_dir / "sessions" / session_id)])
        assert res.exit_code == 0
        assert "[OK]" in res.stdout
