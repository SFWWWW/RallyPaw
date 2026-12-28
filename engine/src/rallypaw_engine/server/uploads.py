"""Resumable chunked media upload manager with SHA-256 verification."""

from __future__ import annotations

import hashlib
import json
import uuid
from pathlib import Path
from typing import Any


class ChunkedUploadManager:
    def __init__(self, uploads_dir: Path) -> None:
        self.uploads_dir = uploads_dir
        self.uploads_dir.mkdir(parents=True, exist_ok=True)

    def _meta_path(self, upload_id: str) -> Path:
        return self.uploads_dir / upload_id / "meta.json"

    def init_upload(
        self,
        filename: str,
        total_chunks: int,
        expected_sha256: str | None = None,
    ) -> dict[str, Any]:
        upload_id = f"upl_{uuid.uuid4().hex[:12]}"
        u_dir = self.uploads_dir / upload_id
        (u_dir / "chunks").mkdir(parents=True, exist_ok=True)
        meta = {
            "upload_id": upload_id,
            "filename": Path(filename).name,
            "total_chunks": int(total_chunks),
            "expected_sha256": expected_sha256.lower() if expected_sha256 else None,
            "received_chunks": [],
            "completed": False,
            "final_path": None,
            "sha256": None,
            "size_bytes": 0,
        }
        self._meta_path(upload_id).write_text(json.dumps(meta, indent=2), encoding="utf-8")
        return meta

    def put_chunk(self, upload_id: str, chunk_index: int, data: bytes) -> dict[str, Any]:
        meta_file = self._meta_path(upload_id)
        if not meta_file.exists():
            raise FileNotFoundError(f"Unknown upload_id: {upload_id}")
        meta = json.loads(meta_file.read_text(encoding="utf-8"))
        if chunk_index < 0 or chunk_index >= int(meta["total_chunks"]):
            raise ValueError("chunk_index out of range")
        chunk_file = self.uploads_dir / upload_id / "chunks" / f"{chunk_index:08d}.part"
        chunk_file.write_bytes(data)
        received = sorted(set(meta["received_chunks"]) | {chunk_index})
        meta["received_chunks"] = received
        meta_file.write_text(json.dumps(meta, indent=2), encoding="utf-8")
        return {
            "upload_id": upload_id,
            "chunk_index": chunk_index,
            "chunk_bytes": len(data),
            "received_count": len(received),
            "total_chunks": meta["total_chunks"],
        }

    def complete_upload(self, upload_id: str) -> dict[str, Any]:
        meta_file = self._meta_path(upload_id)
        if not meta_file.exists():
            raise FileNotFoundError(f"Unknown upload_id: {upload_id}")
        meta = json.loads(meta_file.read_text(encoding="utf-8"))
        total = int(meta["total_chunks"])
        missing = [i for i in range(total) if i not in meta["received_chunks"]]
        if missing:
            raise ValueError(f"Missing chunks: {missing[:5]}")

        out_path = self.uploads_dir / upload_id / meta["filename"]
        hasher = hashlib.sha256()
        total_bytes = 0
        with out_path.open("wb") as out_f:
            for i in range(total):
                part = (self.uploads_dir / upload_id / "chunks" / f"{i:08d}.part").read_bytes()
                out_f.write(part)
                hasher.update(part)
                total_bytes += len(part)

        digest = hasher.hexdigest()
        expected = meta.get("expected_sha256")
        if expected and digest != expected:
            out_path.unlink(missing_ok=True)
            raise ValueError(f"SHA-256 mismatch: expected {expected}, got {digest}")

        meta["completed"] = True
        meta["final_path"] = str(out_path)
        meta["sha256"] = digest
        meta["size_bytes"] = total_bytes
        meta_file.write_text(json.dumps(meta, indent=2), encoding="utf-8")
        return meta

    def resolve_upload_path(self, upload_id: str) -> Path:
        meta_file = self._meta_path(upload_id)
        if not meta_file.exists():
            raise FileNotFoundError(f"Unknown upload_id: {upload_id}")
        meta = json.loads(meta_file.read_text(encoding="utf-8"))
        if not meta.get("completed") or not meta.get("final_path"):
            raise ValueError(f"Upload {upload_id} is not completed")
        return Path(meta["final_path"])
