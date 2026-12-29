# vein

[![BloodPkg](https://bloodpkg.org/badge/trash-boy/vein.svg)](https://bloodpkg.org/pkg/trash-boy/vein/)

**A formally verified terminal runtime for coding agents — written in [Blood](https://blood-lang.org).**

**English** · [简体中文](README.zh-CN.md)

`vein` keeps your coding agents (Claude Code, Codex, OpenCode, interactive shells, build watchers) alive inside persistent pseudo-terminals behind a single-threaded `kqueue`/`epoll` daemon. Detach without stopping work, see at a glance which agent is **working**, **blocked**, or **idle**, let agents coordinate over a local Unix socket (`wait --output`, `keys`, `events`), or monitor everything in a **1.8 MB native GPU desktop window** or **interactive TUI**.

<p align="center">
  <img src="docs/vein-ui.png" alt="Vein native GPU desktop monitor written in Blood pkg/ui" width="880"><br>
  <sub><code>vein-ui</code> — 1.8 MB native GPU desktop monitor built with Blood's <code>pkg/ui</code> (zero Electron).</sub>
</p>

## Highlights

- **Tiny & instant:** `vein` CLI + daemon + VT + TUI is **2.1 MB** (**~2.5 ms** median startup, **3.0 MB** idle daemon RSS); `vein-ui` native GPU monitor is **1.8 MB**.
- **Formally verified session lifecycle:** exhaustive state-space model checking via Blood's `pkg/verify` (`deadlock: true`) plus shrinking `std.Tape` property tests.
- **Statically linear PTY ownership:** Blood's linear type checker proves at compile time that every `pty.Pty` handle is closed cleanly on every exit path.
- **Built-in VT100 & `OSC 133` emulation:** powered by Blood's `pkg/vt` for clean plain-text `read`, instant styled screen replay on `attach`, and prompt-mark tracking.
- **Dual-signal `blocked` detection:** combines kernel `pty.LineMode.CanonicalNoEcho` (`ICANON` + `!ECHO` for password prompts) with screen-tail approval heuristics (`[y/N]`, `Allow once`, `Do you want to proceed`, etc.).
- **Agent-native primitives:** `wait --until blocked|idle|ready|exited`, `wait --output <text>`, `keys <name> enter esc up ctrl+c`, live NDJSON `events` stream, plus ready-to-use [`skills/vein/SKILL.md`](skills/vein/SKILL.md).

> **Platform support:** macOS (Apple Silicon, macOS 15+) and Linux (`x86_64` / `arm64`), matching Blood's tier-1 POSIX targets. Tested on Blood `0.0.25`.

---

## Quick Start

### 1. Build from source

Install [Blood](https://github.com/anomalyco/blood#get-started), then:

```sh
git clone https://github.com/trash-boy/vein && cd vein

# Build CLI + daemon + TUI (2.1 MB, works on macOS & headless Linux)
blood pkg fetch
blood check --all-errors && blood test && blood lint
blood build vein.main -o ./vein

# Optional: build native GPU desktop monitor (1.8 MB, macOS Metal / Linux Vulkan)
cd desktop && blood pkg fetch && blood build vein_ui.main -o ../vein-ui && cd ..
```

### 2. Run, detach, monitor

```sh
# Start coding agents or long-running tasks in the background (auto-starts daemon)
./vein run --bg --name claude -- claude
./vein run --bg --name tests  -- cargo watch -x test

# See who is working, blocked, or idle
./vein ls
# NAME              STATE      PID      ATT  DETAIL
# claude            ▲ blocked  69798    0    [approval prompt] Do you want to proceed? [y/N]
# tests             ● working  69790    0    Compiling...

# Attach interactively — Ctrl+\ or Ctrl+B d detaches without stopping the process
./vein attach claude

# Open the interactive TUI dashboard
./vein tui

# Or launch the native GPU desktop monitor
./vein-ui
```

### 3. Agent-to-agent coordination

```sh
# Start a dev server and wait for exact readiness text
vein run --bg --name api -- npm run dev
vein wait api --output "listening on :8730" --timeout 30

# Spawn a sub-agent, wait until it asks for approval or settles, inspect, answer with named keys
vein run --bg --name reviewer -- codex
vein wait reviewer --until ready --timeout 180 --json
vein read reviewer --lines 60
vein keys reviewer y enter

# Stream real-time lifecycle events as NDJSON
vein events
```

### 4. Runnable examples

The [`examples/`](examples/) directory includes self-contained scripts you can run right after building `./vein`:

- [`examples/agent-handoff.sh`](examples/agent-handoff.sh) — spawn an agent, block on `wait --until blocked`, inspect VT output, reply with `vein keys y enter`, wait for exit.
- [`examples/dev-server-wait.sh`](examples/dev-server-wait.sh) — start a server in the background, wait deterministically via `wait --output "listening on ..."`, interrupt cleanly with `keys ctrl+c`.
- [`examples/event-watcher.sh`](examples/event-watcher.sh) — stream real-time NDJSON lifecycle events via `vein events`.

```sh
./examples/agent-handoff.sh
./examples/dev-server-wait.sh
./examples/event-watcher.sh
```

---

## CLI Reference

| Command | Description |
| --- | --- |
| `vein` | Open interactive TUI dashboard (falls back to `ls` when piped) |
| `vein run [--bg] [--name N] [--cwd D] [-- CMD...]` | Spawn a persistent PTY session (attaches unless `--bg` or non-TTY) |
| `vein ls [--json]` | List sessions with live `starting / working / blocked / idle / exited` state |
| `vein attach <name>` | Attach interactively with VT replay (`Ctrl+\` or `Ctrl+B d` detaches) |
| `vein read <name> [--lines N] [--raw]` | Read clean VT plain text (default 50 lines) or raw VT stream |
| `vein send <name> [--no-enter] [--ctrl-c] <text...>` | Send text or Ctrl-C to a running session |
| `vein keys <name> <key...>` | Send named keys (`enter`, `esc`, `up`, `down`, `left`, `right`, `tab`, `space`, `bs`, `ctrl+c`, ...) |
| `vein wait <name> [--until ...] [--output TEXT] [--timeout S] [--json]` | Block until target state, substring output match, or exit |
| `vein events [--session NAME] [--count N]` | Stream live session lifecycle events (`started`, `state`, `exited`, `killed`, `attached`, `detached`) as NDJSON |
| `vein kill <name \| --all>` | Terminate one or all sessions |
| `vein tui` | Multi-session TUI (`↑/↓/j/k` select, `Enter` attach, `s` send, `n` new, `x` kill, `q` quit) |
| `vein daemon [start\|stop\|status\|--foreground]` | Manage the background PTY daemon |
| `vein-ui [--socket PATH] [--demo] [--screenshot OUT.png]` | Native GPU desktop monitor window (`desktop/`) |

Global flags: `--socket PATH` (overrides `$VEIN_SOCKET` / `~/.vein/vein.sock`), `-V/--version`, `-h/--help`.

---

## Architecture

```text
  vein CLI  ·  vein tui  ·  vein-ui (pkg/ui GPU)  ·  Coding Agents
                            │
                            │ NDJSON over Unix Domain Socket (0o600)
                            ▼
  ┌──────────────────────────────────────────────────────────────┐
  │  vein daemon (single-threaded std.sys.Poll event loop)       │
  │                                                              │
  │  • Linear Vec<Session> owning pty.Pty handles (0 leaks)      │
  │  • pkg/vt Terminal per session (OSC 133 + clean snapshots)   │
  │  • Pure SessionMachine FSM + Dual-Signal Activity Classifier │
  │  • Waiter queue (--until / --output) + NDJSON event stream   │
  └──────────────────────────────────────────────────────────────┘
                            │
                            ▼
        Persistent Child PTYs (Claude Code, Codex, OpenCode, Shells)
```

### Repository Layout

| Path | Role |
| --- | --- |
| [`state.blood`](state.blood) | Pure `SessionMachine` FSM & multi-signal agent activity detector (zero I/O) |
| [`verify_tests.blood`](verify_tests.blood) | Exhaustive `pkg/verify` model checking + `std.Tape` property tests |
| [`proto.blood`](proto.blood) | `@derive(std.Json)` NDJSON wire protocol, Base64 framing & named key encoder |
| [`daemon.blood`](daemon.blood) | Single-threaded `kqueue`/`epoll` PTY multiplexer daemon |
| [`client.blood`](client.blood) | Detached daemon auto-launcher, RPC/event client & raw-TTY `attach` |
| [`tui.blood`](tui.blood) | Interactive multi-session TUI built on `pkg/terminal` |
| [`main.blood`](main.blood) | CLI entrypoint & Unicode-aligned table formatting |
| [`desktop/`](desktop/main.blood) | Native GPU desktop monitor app (`vein-ui`) built on `pkg/ui` + `pkg/ui/app` |
| [`skills/vein/SKILL.md`](skills/vein/SKILL.md) | Ready-to-use Coding Agent skill |
| [`scripts/e2e.sh`](scripts/e2e.sh) | 10-stage live PTY / Unix socket / TUI end-to-end test suite |

---

## Formal Verification (`pkg/verify`)

[`verify_tests.blood`](verify_tests.blood) exhaustively explores the full reachable state space of `SessionMachine` (`deadlock: true`) across client attach/detach, output/approval/password/idle transitions, multi-target waiters, and process exit/kill, proving all 6 safety invariants:

1. **Monotonic termination** — an exited session never resurrects into `working`, `blocked`, or `idle`.
2. **Detach isolation** — detaching a client never kills or mutates a live session's state.
3. **Zero waiter starvation on exit** — when a session exits or is killed, every pending waiter wakes (`total_waiters == 0`).
4. **Immediate waiter soundness** — no waiter remains held while its condition is already satisfied.
5. **Bounded attachment count** — attached client count never underflows or exceeds bounds.
6. **Consistent block metadata** — `block_reason` is always `None` outside `AgentState.Blocked`.

Run the full verification gate:

```sh
blood check --all-errors
blood test
blood lint
blood build vein.main -o ./vein
./scripts/e2e.sh ./vein
```

---

## License

[MIT](LICENSE)
