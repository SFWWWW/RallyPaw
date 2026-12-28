"""Session bundle directory storage (manifest + Parquet/zstd-JSONL frames + analytics + logical assets)."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
from typing import Literal

import pyarrow as pa
import pyarrow.parquet as pq
import zstandard as zstd

from rallypaw_engine.models.v2 import (
    AnalyticsV2,
    AssetEntryV2,
    AssetsManifestV2,
    FrameV2,
    ManifestV2,
)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def write_frames(
    bundle_dir: Path,
    frames: list[FrameV2],
    fmt: Literal["parquet", "jsonl", "jsonl.zst"] = "parquet",
) -> tuple[Path, str, str]:
    """Write frames into bundle_dir and return (path, relative_key, mime_type)."""
    if fmt == "parquet":
        rel = "frames.parquet"
        out = bundle_dir / rel
        table = pa.table(
            {
                "frame_index": pa.array([f.frame_index for f in frames], type=pa.int64()),
                "pts_us": pa.array([f.pts_us for f in frames], type=pa.int64()),
                "host_ts_us": pa.array([f.host_ts_us for f in frames], type=pa.int64()),
                "camera_id": pa.array([f.camera_id for f in frames], type=pa.string()),
                "detect_frame": pa.array([f.detect_frame for f in frames], type=pa.bool_()),
                "rally_id": pa.array([f.rally_id for f in frames], type=pa.int64()),
                "payload_json": pa.array(
                    [f.model_dump_json() for f in frames], type=pa.string()
                ),
            }
        )
        pq.write_table(table, out, compression="zstd")
        return out, rel, "application/vnd.apache.parquet"

    if fmt == "jsonl.zst":
        rel = "frames.jsonl.zst"
        out = bundle_dir / rel
        cctx = zstd.ZstdCompressor(level=3)
        raw = "\n".join(f.model_dump_json() for f in frames).encode("utf-8")
        out.write_bytes(cctx.compress(raw))
        return out, rel, "application/zstd"

    rel = "frames.jsonl"
    out = bundle_dir / rel
    out.write_text(
        "\n".join(f.model_dump_json() for f in frames) + ("\n" if frames else ""),
        encoding="utf-8",
    )
    return out, rel, "application/x-ndjson"


def read_frames(bundle_dir: Path, manifest: ManifestV2) -> list[FrameV2]:
    fmt = manifest.frame_storage.format
    if fmt == "parquet":
        table = pq.read_table(bundle_dir / "frames.parquet")
        return [FrameV2.model_validate_json(raw) for raw in table.column("payload_json").to_pylist()]
    if fmt == "jsonl.zst":
        dctx = zstd.ZstdDecompressor()
        text = dctx.decompress((bundle_dir / "frames.jsonl.zst").read_bytes()).decode("utf-8")
        return [FrameV2.model_validate_json(line) for line in text.splitlines() if line.strip()]
    text = (bundle_dir / "frames.jsonl").read_text(encoding="utf-8")
    return [FrameV2.model_validate_json(line) for line in text.splitlines() if line.strip()]


def write_session_bundle(
    bundle_dir: Path,
    manifest: ManifestV2,
    frames: list[FrameV2],
    analytics: AnalyticsV2,
    extra_assets: list[tuple[str, str, Path, str, str | None]] | None = None,
) -> AssetsManifestV2:
    """Persist a complete Protocol v2.0 session bundle directory with content-addressed assets."""
    bundle_dir.mkdir(parents=True, exist_ok=True)
    fmt = manifest.frame_storage.format
    if fmt == "hdf5":
        fmt = "parquet"

    frames_path, frames_rel, frames_mime = write_frames(bundle_dir, frames, fmt)  # type: ignore[arg-type]
    analytics_path = bundle_dir / "analytics.json"
    analytics_path.write_text(analytics.model_dump_json(indent=2), encoding="utf-8")

    manifest_path = bundle_dir / "manifest.json"
    manifest_path.write_text(manifest.model_dump_json(indent=2), encoding="utf-8")

    entries: list[AssetEntryV2] = [
        AssetEntryV2(
            asset_id=manifest.frame_storage.asset_id,
            kind="frames_parquet" if fmt == "parquet" else "frames_jsonl",
            relative_key=frames_rel,
            sha256=sha256_file(frames_path),
            size_bytes=frames_path.stat().st_size,
            mime_type=frames_mime,
            camera_id=manifest.cameras[0].camera_id if manifest.cameras else None,
        ),
        AssetEntryV2(
            asset_id="asset_analytics",
            kind="analytics_json",
            relative_key="analytics.json",
            sha256=sha256_file(analytics_path),
            size_bytes=analytics_path.stat().st_size,
            mime_type="application/json",
        ),
    ]

    for asset_id, kind, path, mime_type, camera_id in extra_assets or []:
        rel_key = path.relative_to(bundle_dir).as_posix()
        entries.append(
            AssetEntryV2(
                asset_id=asset_id,
                kind=kind,  # type: ignore[arg-type]
                relative_key=rel_key,
                sha256=sha256_file(path),
                size_bytes=path.stat().st_size,
                mime_type=mime_type,
                camera_id=camera_id,
            )
        )

    assets_manifest = AssetsManifestV2(
        session_id=manifest.session_id,
        assets=entries,
    )
    (bundle_dir / "assets.json").write_text(
        assets_manifest.model_dump_json(indent=2),
        encoding="utf-8",
    )
    return assets_manifest


def load_session_bundle(bundle_dir: Path) -> tuple[ManifestV2, list[FrameV2], AnalyticsV2, AssetsManifestV2]:
    manifest = ManifestV2.model_validate_json((bundle_dir / "manifest.json").read_text(encoding="utf-8"))
    frames = read_frames(bundle_dir, manifest)
    analytics = AnalyticsV2.model_validate_json((bundle_dir / "analytics.json").read_text(encoding="utf-8"))
    assets = AssetsManifestV2.model_validate_json((bundle_dir / "assets.json").read_text(encoding="utf-8"))
    return manifest, frames, analytics, assets
