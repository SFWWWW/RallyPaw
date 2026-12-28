"""Configuration for RallyPaw PC Engine with explicit cache-dir redirection support."""

from __future__ import annotations

import os
import socket
from dataclasses import dataclass, field
from pathlib import Path


def default_repo_root() -> Path:
    return Path(__file__).resolve().parents[3]


@dataclass(slots=True)
class EngineConfig:
    data_dir: Path = field(
        default_factory=lambda: Path(
            os.environ.get("RALLYPOW_DATA_DIR", str(default_repo_root() / ".rallypaw_cache" / "data"))
        )
    )
    models_dir: Path = field(
        default_factory=lambda: Path(
            os.environ.get("RALLYPOW_MODELS_DIR", str(default_repo_root() / "assets" / "models"))
        )
    )
    db_path: Path | None = None
    host: str = "127.0.0.1"
    port: int = 8765
    node_id: str = field(
        default_factory=lambda: os.environ.get("RALLYPOW_NODE_ID", f"node_{socket.gethostname()}")
    )
    node_name: str = field(
        default_factory=lambda: os.environ.get("RALLYPOW_NODE_NAME", "RallyPaw Workstation")
    )
    vram_budget_mb: int = field(
        default_factory=lambda: int(os.environ.get("RALLYPOW_VRAM_BUDGET_MB", "6144"))
    )
    max_gpu_concurrency: int = field(
        default_factory=lambda: int(os.environ.get("RALLYPOW_MAX_GPU_CONCURRENCY", "1"))
    )
    pairing_ttl_sec: int = 300
    token_ttl_sec: int = 86400 * 7
    enable_mdns: bool = False

    def ensure_dirs(self) -> None:
        self.data_dir.mkdir(parents=True, exist_ok=True)
        (self.data_dir / "sessions").mkdir(parents=True, exist_ok=True)
        (self.data_dir / "uploads").mkdir(parents=True, exist_ok=True)

    @property
    def resolved_db_path(self) -> Path:
        if self.db_path is not None:
            return self.db_path
        return self.data_dir / "engine_state.sqlite3"
