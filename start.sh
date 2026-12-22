#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

HOST="${VOXELSTACK_HOST:-127.0.0.1}"
PORT="${VOXELSTACK_PORT:-8765}"
URL="http://${HOST}:${PORT}"

echo "=================================================="
echo "  VoxelStack Studio Pro - Portable Local Server"
echo "=================================================="

# Resolve Python interpreter: prefer existing .venv, then active python3 with deps, else create .venv
PYTHON_BIN=""
if [[ -x "$SCRIPT_DIR/.venv/bin/python" ]]; then
  PYTHON_BIN="$SCRIPT_DIR/.venv/bin/python"
elif command -v python3 >/dev/null 2>&1; then
  if python3 -c "import numpy, PIL, fastapi, uvicorn, multipart, aiofiles" >/dev/null 2>&1; then
    PYTHON_BIN="$(command -v python3)"
  else
    echo "[setup] Creating virtual environment in .venv..."
    if python3 -m venv "$SCRIPT_DIR/.venv" >/dev/null 2>&1; then
      PYTHON_BIN="$SCRIPT_DIR/.venv/bin/python"
    else
      echo "[setup] venv unavailable; using system python3..."
      PYTHON_BIN="$(command -v python3)"
    fi
  fi
else
  echo "[error] Python 3.10+ is required but was not found on PATH." >&2
  exit 1
fi

echo "[info] Using Python: $PYTHON_BIN"

# Install missing dependencies automatically
if ! "$PYTHON_BIN" -c "import numpy, PIL, fastapi, uvicorn, multipart, aiofiles" >/dev/null 2>&1; then
  echo "[setup] Installing requirements from requirements.txt..."
  "$PYTHON_BIN" -m pip install --upgrade pip >/dev/null 2>&1 || true
  "$PYTHON_BIN" -m pip install -r "$SCRIPT_DIR/requirements.txt"
fi

# Open browser cleanly in background once server listens (skip if headless or NO_BROWSER=1)
if [[ "${NO_BROWSER:-0}" != "1" ]]; then
  (
    sleep 1.5
    if command -v xdg-open >/dev/null 2>&1 && [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
      xdg-open "$URL" >/dev/null 2>&1 || true
    elif command -v open >/dev/null 2>&1; then
      open "$URL" >/dev/null 2>&1 || true
    fi
  ) &
fi

echo "[start] Launching VoxelStack Studio Pro at $URL"
echo "[info]  Press Ctrl+C to stop."
exec "$PYTHON_BIN" -m uvicorn server:app --host "$HOST" --port "$PORT"
