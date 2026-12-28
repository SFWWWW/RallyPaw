# RallyPaw v1.1.0 PC Compute Engine (`engine/` + `core/` + `protocol/v2/`)

## Architecture
- **`protocol/v2/`**: Single Source of Truth — JSON Schema 2020-12, OpenAPI 3.1, AsyncAPI 3.0, and golden fixtures.
- **`core/` (`rallypaw-core` + PyO3)**: Shared Rust deterministic kernel (8-DoF court homography, MonoTrack 3D zero-ground-drift camera + RK4 solver, 4-timestamp NTP & optical sync-LED drift alignment, Protocol v2.0 validators).
- **`engine/` (`rallypaw-engine`)**: Python PC runtime with ONNX Runtime (`TensorRT -> CUDA -> CPU`), PyAV video I/O, singles/doubles multi-entity tracker, 17-keypoint biomechanics, SQLite async job queue, zero-account LAN pairing & chunked uploads, `Schema 1.0 -> 2.0` importer, and in-process `entry_points("rallypaw.plugins")` SDK.

## Windows 11 + RTX 4070 (D-Drive Cache Discipline)
When installing on Windows, redirect all virtual environments and caches to `D:` before installing dependencies:

```powershell
$env:UV_CACHE_DIR = "D:\AI\cache\uv"
$env:PIP_CACHE_DIR = "D:\AI\cache\pip"
$env:CARGO_HOME = "D:\AI\cache\cargo"
$env:RALLYPOW_DATA_DIR = "D:\AI\RallyPawData"
$env:RALLYPOW_VRAM_BUDGET_MB = "6144"
```

## Quickstart
```bash
# 1. Build Rust core & install PyO3 bindings into engine/.venv
cargo test --manifest-path core/Cargo.toml -p rallypaw-core
VIRTUAL_ENV=$(pwd)/engine/.venv engine/.venv/bin/maturin develop --release --manifest-path core/crates/rallypaw-core-py/Cargo.toml

# 2. Install Python engine in editable mode
uv pip install --python engine/.venv/bin/python --no-deps -e engine

# 3. Validate Protocol v2.0 specs & run full test suite
engine/.venv/bin/python protocol/v2/tools/validate_and_codegen.py
engine/.venv/bin/pytest engine/tests -v

# 4. Run CLI commands
engine/.venv/bin/rallypaw plugins
engine/.venv/bin/rallypaw serve --host 0.0.0.0 --port 8765 --mdns
```
