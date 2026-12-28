"""Zero-account LAN pairing (one-time 6-digit code -> scoped Bearer token) & optional mDNS broadcast."""

from __future__ import annotations

import secrets
import socket
import sqlite3
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

from rallypaw_engine.models.v2 import (
    DiscoveryAnnouncementV2,
    PairingClaimResponseV2,
    PairingCodeCreatedV2,
)


class LanPairingManager:
    """Manages ephemeral 6-digit pairing codes and SQLite-persisted device Bearer tokens."""

    def __init__(
        self,
        db_path: Path,
        node_id: str,
        node_name: str,
        host: str = "127.0.0.1",
        port: int = 8765,
        pairing_ttl_sec: int = 300,
        token_ttl_sec: int = 86400 * 7,
    ) -> None:
        self.db_path = db_path
        self.node_id = node_id
        self.node_name = node_name
        self.host = host
        self.port = port
        self.pairing_ttl_sec = pairing_ttl_sec
        self.token_ttl_sec = token_ttl_sec
        self._zeroconf: Any = None
        self._service_info: Any = None
        self._init_db()

    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(self.db_path)
        conn.row_factory = sqlite3.Row
        return conn

    def _init_db(self) -> None:
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        with self._connect() as conn:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS pairing_codes (
                    code TEXT PRIMARY KEY,
                    expires_at_epoch REAL NOT NULL,
                    used INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE IF NOT EXISTS device_tokens (
                    token TEXT PRIMARY KEY,
                    client_device_id TEXT NOT NULL,
                    client_name TEXT NOT NULL,
                    platform TEXT NOT NULL,
                    expires_at_epoch REAL NOT NULL,
                    created_at TEXT NOT NULL
                );
                """
            )

    def create_pairing_code(self) -> PairingCodeCreatedV2:
        code = f"{secrets.randbelow(1_000_000):06d}"
        now = datetime.now(timezone.utc)
        expires = now + timedelta(seconds=self.pairing_ttl_sec)
        with self._connect() as conn:
            conn.execute(
                "INSERT OR REPLACE INTO pairing_codes (code, expires_at_epoch, used) VALUES (?, ?, 0)",
                (code, expires.timestamp()),
            )
        return PairingCodeCreatedV2(
            code=code,
            expires_at=expires.isoformat().replace("+00:00", "Z"),
            node_id=self.node_id,
        )

    def claim_pairing_code(
        self, code: str, client_device_id: str, client_name: str, platform: str = "unknown"
    ) -> PairingClaimResponseV2 | None:
        now_ts = time.time()
        with self._connect() as conn:
            row = conn.execute(
                "SELECT code, expires_at_epoch, used FROM pairing_codes WHERE code = ?",
                (code,),
            ).fetchone()
            if row is None or int(row["used"]) != 0 or float(row["expires_at_epoch"]) < now_ts:
                return None
            conn.execute("UPDATE pairing_codes SET used = 1 WHERE code = ?", (code,))
            token = f"rp_lan_{secrets.token_urlsafe(32)}"
            now = datetime.now(timezone.utc)
            expires = now + timedelta(seconds=self.token_ttl_sec)
            conn.execute(
                """
                INSERT INTO device_tokens (token, client_device_id, client_name, platform, expires_at_epoch, created_at)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (
                    token,
                    client_device_id,
                    client_name,
                    platform,
                    expires.timestamp(),
                    now.isoformat().replace("+00:00", "Z"),
                ),
            )
        return PairingClaimResponseV2(
            access_token=token,
            token_type="Bearer",
            node_id=self.node_id,
            client_device_id=client_device_id,
            expires_at=expires.isoformat().replace("+00:00", "Z"),
        )

    def verify_token(self, token: str) -> dict[str, Any] | None:
        now_ts = time.time()
        with self._connect() as conn:
            row = conn.execute(
                "SELECT client_device_id, client_name, platform, expires_at_epoch FROM device_tokens WHERE token = ?",
                (token,),
            ).fetchone()
        if row is None or float(row["expires_at_epoch"]) < now_ts:
            return None
        return {
            "client_device_id": row["client_device_id"],
            "client_name": row["client_name"],
            "platform": row["platform"],
        }

    def discovery_announcement(self, capabilities: list[str]) -> DiscoveryAnnouncementV2:
        return DiscoveryAnnouncementV2(
            node_id=self.node_id,
            node_name=self.node_name,
            host=self.host,
            port=self.port,
            capabilities=capabilities,
            auth_mode="lan_pairing_token",
        )

    def start_mdns(self, capabilities: list[str]) -> bool:
        """Broadcast `_rallypaw._tcp.local.` mDNS record on the LAN if available."""
        try:
            from zeroconf import ServiceInfo, Zeroconf

            ip_str = "127.0.0.1" if self.host in ("0.0.0.0", "127.0.0.1", "localhost") else self.host
            info = ServiceInfo(
                type_="_rallypaw._tcp.local.",
                name=f"{self.node_id}._rallypaw._tcp.local.",
                addresses=[socket.inet_aton(ip_str)],
                port=self.port,
                properties={
                    b"protocol": b"2.0",
                    b"node_id": self.node_id.encode("utf-8"),
                    b"node_name": self.node_name.encode("utf-8"),
                    b"caps": ",".join(capabilities).encode("utf-8"),
                },
            )
            zc = Zeroconf()
            zc.register_service(info)
            self._zeroconf = zc
            self._service_info = info
            return True
        except Exception:
            return False

    def stop_mdns(self) -> None:
        if self._zeroconf is not None and self._service_info is not None:
            try:
                self._zeroconf.unregister_service(self._service_info)
                self._zeroconf.close()
            except Exception:
                pass
            self._zeroconf = None
            self._service_info = None
