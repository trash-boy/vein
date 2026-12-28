#!/usr/bin/env bash
# Example 3: Live NDJSON event stream watcher
# Subscribe to real-time session lifecycle transitions (`started`, `state`, `exited`, `killed`).
set -euo pipefail

VEIN="${VEIN_BIN:-./vein}"

echo "==> Listening for 3 Vein lifecycle events (started -> exited -> killed)..."
"$VEIN" events --count 3 &
SUB_PID=$!
sleep 0.25

"$VEIN" run --bg --name demo-job -- /bin/sh -c 'echo "working..."; sleep 0.2; exit 0' >/dev/null
"$VEIN" wait demo-job --until exited --timeout 5 >/dev/null
"$VEIN" kill demo-job >/dev/null
wait "$SUB_PID"
