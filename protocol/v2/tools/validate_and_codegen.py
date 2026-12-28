#!/usr/bin/env python3
"""Validate RallyPaw Protocol v2.0 JSON Schemas, OpenAPI/AsyncAPI specs, and golden fixtures."""

from __future__ import annotations

import json
import sys
from pathlib import Path

import yaml
from jsonschema import Draft202012Validator
from referencing import Registry, Resource

PROTOCOL_DIR = Path(__file__).resolve().parent.parent
SCHEMAS_DIR = PROTOCOL_DIR / "schemas"
FIXTURES_DIR = PROTOCOL_DIR / "fixtures"

FIXTURE_SCHEMA_MAP = {
    "manifest_doubles_multicam.json": "manifest.schema.json",
    "frame_doubles_full_kps.json": "frame.schema.json",
    "analytics_doubles.json": "analytics.schema.json",
    "assets_sample.json": "assets.schema.json",
    "job_sample.json": "job.schema.json",
    "stream_event_sample.json": "stream_event.schema.json",
    "pairing_sample.json": "pairing.schema.json",
}


def build_registry() -> tuple[Registry, dict[str, dict]]:
    schemas: dict[str, dict] = {}
    resources = []
    for path in sorted(SCHEMAS_DIR.glob("*.schema.json")):
        data = json.loads(path.read_text(encoding="utf-8"))
        Draft202012Validator.check_schema(data)
        schemas[path.name] = data
        uri = data["$id"]
        resources.append((uri, Resource.from_contents(data)))
        resources.append((path.name, Resource.from_contents(data)))
    return Registry().with_resources(resources), schemas


def validate_all() -> int:
    registry, schemas = build_registry()
    print(f"[OK] Checked {len(schemas)} JSON Schema 2020-12 files.")

    # Validate YAML API specs
    for spec_name in ("openapi.yaml", "asyncapi.yaml"):
        spec_path = PROTOCOL_DIR / spec_name
        parsed = yaml.safe_load(spec_path.read_text(encoding="utf-8"))
        if not isinstance(parsed, dict):
            raise ValueError(f"{spec_name} did not parse into an object")
        print(f"[OK] Parsed {spec_name} ({parsed.get('info', {}).get('version', 'unknown')}).")

    # Validate all golden fixtures
    for fixture_name, schema_name in FIXTURE_SCHEMA_MAP.items():
        fixture_path = FIXTURES_DIR / fixture_name
        instance = json.loads(fixture_path.read_text(encoding="utf-8"))
        validator = Draft202012Validator(schemas[schema_name], registry=registry)
        errors = sorted(validator.iter_errors(instance), key=lambda e: list(e.path))
        if errors:
            print(f"[FAIL] {fixture_name} against {schema_name}:")
            for err in errors:
                print(f"  - {list(err.path)}: {err.message}")
            return 1
        print(f"[OK] Validated {fixture_name} against {schema_name}.")

    # Negative test: absolute path in assets.schema.json must be rejected
    bad_assets = {
        "protocol_version": "2.0",
        "session_id": "sess_bad",
        "assets": [
            {
                "asset_id": "a1",
                "kind": "source_video",
                "relative_key": "/abs/path/video.mp4",
                "sha256": "0" * 64,
                "size_bytes": 10,
                "mime_type": "video/mp4",
            }
        ],
    }
    bad_validator = Draft202012Validator(schemas["assets.schema.json"], registry=registry)
    if bad_validator.is_valid(bad_assets):
        print("[FAIL] assets.schema.json failed to reject absolute path!")
        return 1
    print("[OK] Verified assets.schema.json rejects absolute local paths.")

    return 0


if __name__ == "__main__":
    sys.exit(validate_all())
