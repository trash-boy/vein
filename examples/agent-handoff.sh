#!/usr/bin/env bash
# Example 1: Coding-agent approval & handoff loop
# Spawns an interactive agent-like process, waits until it asks for approval,
# inspects its clean VT screen, answers with `vein keys`, and waits for exit.
set -euo pipefail

VEIN="${VEIN_BIN:-./vein}"

echo "==> 1. Starting background session 'reviewer'..."
"$VEIN" run --bg --name reviewer -- /bin/sh -c '
  echo "Inspecting repository..."
  sleep 0.5
  echo "Found 1 issue in parser.blood:42"
  printf "Apply suggested fix? [y/N] "
  read ans
  echo "User answered: $ans — patch applied!"
'

echo "==> 2. Waiting until 'reviewer' needs input (blocked)..."
"$VEIN" wait reviewer --until blocked --timeout 10

echo "==> 3. Reading clean VT screen output:"
"$VEIN" read reviewer --lines 15

echo "==> 4. Sending approval via named keys (y + enter)..."
"$VEIN" keys reviewer y enter

echo "==> 5. Waiting for completion..."
"$VEIN" wait reviewer --until exited --timeout 10
"$VEIN" read reviewer --lines 15

echo "==> 6. Cleaning up session..."
"$VEIN" kill reviewer
