#!/usr/bin/env bash
# Example 2: Start a background server and wait for exact readiness text
# Replaces fragile `sleep 5` scripts with deterministic `vein wait --output`.
set -euo pipefail

VEIN="${VEIN_BIN:-./vein}"

echo "==> Starting mock API server in background..."
"$VEIN" run --bg --name api -- /bin/sh -c '
  echo "[api] loading config..."
  sleep 0.4
  echo "[api] listening on http://127.0.0.1:8730"
  sleep 30
'

echo "==> Waiting until readiness line appears..."
"$VEIN" wait api --output "listening on http://127.0.0.1:8730" --timeout 10
"$VEIN" ls

echo "==> Sending Ctrl+C cleanly via vein keys..."
"$VEIN" keys api ctrl+c
"$VEIN" wait api --until exited --timeout 5
"$VEIN" kill api
