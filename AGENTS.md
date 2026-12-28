# Vein — Agent Guide

`vein` is a formally verified terminal runtime for coding agents written in Blood (`0.0.25`).

## Layout

- `state.blood` — pure `SessionMachine` FSM and `classify_activity` detector (keep zero-I/O)
- `verify_tests.blood` — exhaustive `pkg/verify` model checking and `std.Tape` property tests
- `proto.blood` — `@derive(std.Json)` NDJSON wire protocol
- `daemon.blood` — single-threaded `std.sys.Poll` + `std.sys.Unix` + `pkg/pty` + `pkg/vt` daemon
- `client.blood` — detached daemon launcher, RPC client, and raw-TTY `attach`
- `tui.blood` — `pkg/terminal` multi-session dashboard
- `main.blood` — CLI entrypoint
- `scripts/e2e.sh` — live integration suite against the compiled native binary

## Verification Gate

Always run before finishing any change:

```sh
blood check --all-errors
blood test
blood lint
blood build vein.main -o /tmp/vein-test && ./scripts/e2e.sh /tmp/vein-test
```

Keep `blood lint` at `0 lint findings` and never break any `pkg/verify` invariant.
