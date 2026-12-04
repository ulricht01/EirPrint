#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

PORT="${SERVER_PORT:-${PORT:-8080}}"
HOST="${SERVER_IP:-0.0.0.0}"

if ! python3 -c "import fastapi, uvicorn" >/dev/null 2>&1; then
  echo "Installing Python dependencies..."
  python3 -m pip install --no-cache-dir --user -r requirements.txt
  export PATH="$HOME/.local/bin:$PATH"
fi

echo "Starting EirPrint Web Bridge on ${HOST}:${PORT}..."
exec python3 -m uvicorn app.main:app --host "$HOST" --port "$PORT"
