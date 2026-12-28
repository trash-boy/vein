---
name: vein
description: Run, monitor, prompt, and wait on persistent background terminals and coding agents using `vein`. Use when starting long-running commands, delegating work to another coding agent (Claude Code, Codex, OpenCode), or checking whether a background agent is working, blocked, or idle.
---

# Using `vein` as an Agent

`vein` manages persistent pseudo-terminals behind a local Unix-socket daemon. Closing your shell or detaching never kills a running session.

## Core Commands

```sh
# 1. Start a persistent background session (auto-starts daemon if needed)
vein run --bg --name worker -- claude
vein run --bg --name api -- npm run dev

# 2. Check status across all sessions (machine-readable JSON)
vein ls --json

# 3. Wait until a session needs input, prints expected text, settles, or exits
vein wait api --output "listening on :8730" --timeout 30 --json
vein wait worker --until ready --timeout 180 --json
vein wait worker --until blocked --timeout 120 --json

# 4. Read clean VT plain-text output (no ANSI escape noise)
vein read worker --lines 60

# 5. Send text prompts or named terminal keys (enter, esc, up, down, tab, ctrl+c)
vein send worker "Fix the failing parser test and run blood test"
vein keys worker y enter
vein keys worker down down enter
vein keys worker ctrl+c

# 6. Subscribe to live lifecycle events as NDJSON
vein events --session worker

# 7. Clean up finished sessions
vein kill worker
```

## Interpreting `state`

- `starting`: PTY just spawned, awaiting initial output.
- `working`: Recent output burst or active command.
- `blocked`: The agent is waiting on human/parent input (`block_reason`: `approval prompt`, `password prompt`, or `waiting for input`). Read the tail with `vein read <name>` before deciding whether to reply or escalate to the user.
- `idle`: Settled at prompt or quiet with no pending approval cue.
- `exited`: Process terminated (`exit_code` reported in `ls --json` and `wait --json`).

## Recommended Multi-Agent Pattern

1. Spawn one named session per task (`vein run --bg --name <task> --cwd <dir> -- <agent-cmd>`).
2. Block cleanly with `vein wait <task> --until ready --timeout 180 --json` (or `--output <marker>` for servers/builds) instead of polling in a sleep loop.
3. On wake, call `vein read <task> --lines 80` to inspect the screen.
4. Reply with `vein send <task> ...` or `vein keys <task> ...`, or ask the human to take over with `vein attach <task>` (or view in `vein-ui`).
