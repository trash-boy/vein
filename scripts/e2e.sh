#!/usr/bin/env bash
set -euo pipefail

# End-to-end verification suite for the compiled `vein` binary.
# Usage: ./scripts/e2e.sh [/path/to/vein]

BIN="${1:-./vein}"
if [ ! -x "$BIN" ]; then
  echo "error: executable not found at $BIN (build with: blood build vein.main -o ./vein)" >&2
  exit 1
fi

TMP_DIR=$(mktemp -d /tmp/vein-e2e.XXXXXX)
export VEIN_DIR="$TMP_DIR"
export VEIN_SOCKET="$TMP_DIR/vein.sock"

cleanup() {
  "$BIN" daemon stop >/dev/null 2>&1 || true
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "[1/11] Auto-start detached daemon + spawn background shell"
"$BIN" run --bg --name worker -- /bin/sh
"$BIN" daemon status | grep -q "running"
# Wait for /bin/sh to finish initial PTY setup (TCSAFLUSH)
sleep 0.25

echo "[2/11] Send input + read clean VT plain text"
"$BIN" send worker "echo HELLO_VEIN_E2E"
sleep 0.35
"$BIN" read worker --lines 20 | grep -q "HELLO_VEIN_E2E"

echo "[3/11] Detect approval prompt -> wait --until blocked -> reply -> wait --until exited"
"$BIN" run --bg --name agent -- /bin/sh -c 'echo "Refactoring module..."; printf "Do you want to proceed? [y/N] "; read ans; echo "APPROVED:$ans"'
WAIT_OUT=$("$BIN" wait agent --until blocked --timeout 6)
echo "  $WAIT_OUT"
echo "$WAIT_OUT" | grep -q "blocked (approval prompt)"
"$BIN" send agent "y"
"$BIN" wait agent --until exited --timeout 6 | grep -q "exited"
"$BIN" read agent --lines 20 | grep -q "APPROVED:y"

echo "[4/11] Detect password prompt via kernel PTY line discipline (CanonicalNoEcho)"
"$BIN" run --bg --name auth -- /bin/sh -c 'stty -echo; printf "Secret: "; read pw; stty echo; echo "UNLOCKED"'
PW_OUT=$("$BIN" wait auth --until blocked --timeout 6)
echo "  $PW_OUT"
echo "$PW_OUT" | grep -q "blocked (password prompt)"
"$BIN" send auth "s3cr3t"
"$BIN" wait auth --until exited --timeout 6 | grep -q "exited"
"$BIN" read auth --lines 20 | grep -q "UNLOCKED"

echo "[5/11] Real PTY attach + Ctrl+\\ detach preserves running session"
python3 -I - "$BIN" "$VEIN_SOCKET" <<'PY'
import os, pty, select, subprocess, sys, time
bin_path, sock = sys.argv[1], sys.argv[2]
master, slave = pty.openpty()
env = os.environ.copy()
env["VEIN_SOCKET"] = sock
p = subprocess.Popen([bin_path, "attach", "worker"], stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True)
os.close(slave)
time.sleep(0.35)
os.write(master, b"echo DETACH_SAFE_OK\r")
time.sleep(0.35)
os.write(master, b"\x1c")
out = b""
deadline = time.time() + 3.0
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.1)
    if r:
        try:
            chunk = os.read(master, 4096)
            if not chunk:
                break
            out += chunk
        except OSError:
            break
    if p.poll() is not None:
        break
p.wait(timeout=3)
os.close(master)
text = out.decode("utf-8", errors="replace")
assert "detached from 'worker'" in text, f"missing detach notice: {text!r}"
PY
"$BIN" read worker --lines 20 | grep -q "DETACH_SAFE_OK"

echo "[6/11] Real PTY TUI renders dashboard, spawns session with 'n', quits with 'q'"
python3 -I - "$BIN" "$VEIN_SOCKET" <<'PY'
import fcntl, os, pty, select, struct, subprocess, sys, termios, time
bin_path, sock = sys.argv[1], sys.argv[2]
master, slave = pty.openpty()
# Set realistic 30x110 terminal size on PTY
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 110, 0, 0))
env = os.environ.copy()
env["VEIN_SOCKET"] = sock
env["TERM"] = "xterm-256color"
p = subprocess.Popen([bin_path, "tui"], stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True)
os.close(slave)
out = b""
def drain(duration):
    global out
    end = time.time() + duration
    while time.time() < end:
        r, _, _ = select.select([master], [], [], 0.05)
        if r:
            try:
                chunk = os.read(master, 8192)
                if not chunk:
                    break
                out += chunk
            except OSError:
                break
drain(0.5)
os.write(master, b"n")
drain(0.5)
os.write(master, b"q")
drain(0.5)
rc = p.wait(timeout=3)
os.close(master)
text = out.decode("utf-8", errors="replace")
assert rc == 0, f"tui exited with {rc}"
assert "VEIN" in text, f"missing VEIN header in TUI render ({len(text)} bytes)"
PY
"$BIN" ls --json | grep -q '"s-1"'

echo "[7/11] wait --output waits for exact substring in PTY output"
"$BIN" run --bg --name srv -- /bin/sh -c 'echo "booting..."; sleep 0.3; echo "READY_ON_PORT_8730"; sleep 10'
"$BIN" wait srv --output "READY_ON_PORT_8730" --timeout 5 | grep -q "srv:"
echo "  -> wait --output matched OK"

echo "[8/11] vein keys sends named keys (y, enter, ctrl+c)"
"$BIN" run --bg --name prompt -- /bin/sh -c 'printf "Confirm? [y/N] "; read a; echo "KEY_OK:$a"'
"$BIN" wait prompt --until blocked --timeout 5 >/dev/null
"$BIN" keys prompt y enter
"$BIN" wait prompt --until exited --timeout 5 >/dev/null
"$BIN" read prompt --lines 10 | grep -q "KEY_OK:y"
"$BIN" keys srv ctrl+c
"$BIN" wait srv --until exited --timeout 5 >/dev/null
echo "  -> vein keys OK"

echo "[9/11] vein events streams real-time NDJSON lifecycle events"
EV_FILE="$TMP_DIR/events.jsonl"
"$BIN" events --count 2 > "$EV_FILE" &
EV_PID=$!
sleep 0.25
"$BIN" run --bg --name evtest -- /bin/sh -c 'echo hi; exit 0' >/dev/null
wait "$EV_PID"
cat "$EV_FILE"
grep -q '"event":"started"' "$EV_FILE"
grep -q '"name":"evtest"' "$EV_FILE"
echo "  -> vein events NDJSON stream OK"

echo "[10/11] Atomic daemon safety guards (daemon_instance, session_id, consumed epoch, attach race, live password mode)"
"$BIN" run --bg --name guarded -- /bin/sh -c 'printf "Proceed? [y/N] "; read a; echo "DONE:$a"'
"$BIN" wait guarded --until blocked --timeout 5 >/dev/null

# Also spin up a second blocked prompt for attach-input epoch-revocation test
"$BIN" run --bg --name race-att -- /bin/sh -c 'printf "Continue? [y/N] "; read a; echo "ATT:$a"; sleep 5'
"$BIN" wait race-att --until blocked --timeout 5 >/dev/null

# Also spin up a live password-mode session to verify reject_password_mode live kernel check
"$BIN" run --bg --name pwguard -- /bin/sh -c 'stty -echo; printf "Secret: "; read pw; stty echo; echo "PW_DONE"'
"$BIN" wait pwguard --until blocked --timeout 5 >/dev/null

python3 -I - "$VEIN_SOCKET" <<'PY'
import base64, json, socket, sys, time

sock_path = sys.argv[1]
def rpc(payload):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(3.0)
    s.connect(sock_path)
    s.sendall((json.dumps(payload) + "\n").encode("utf-8"))
    buf = b""
    while b"\n" not in buf:
        chunk = s.recv(8192)
        if not chunk:
            break
        buf += chunk
    s.close()
    return json.loads(buf.split(b"\n", 1)[0].decode("utf-8"))

snap = rpc({"op": "snapshot", "name": "guarded", "lines": 20})
assert snap["ok"] and snap["kind"] == "snapshot", snap
di = snap["daemon_instance"]
assert di > 0, f"missing daemon_instance: {snap}"
sess = [x for x in snap["sessions"] if x["name"] == "guarded"][0]
assert sess["session_id"] > 0 and sess["prompt_epoch"] > 0, sess
assert "Proceed? [y/N]" in snap["text"], snap

# 1. Wrong expected_daemon_instance MUST fail on kill & send
assert not rpc({"op": "kill", "name": "guarded", "expected_daemon_instance": di + 1, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"]})["ok"]
assert not rpc({"op": "send", "name": "guarded", "text": "y", "enter": True, "expected_daemon_instance": di + 1, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"], "expected_prompt_epoch": sess["prompt_epoch"]})["ok"]

# 2. Wrong expected_session_id & wrong expected_pid MUST fail
assert not rpc({"op": "kill", "name": "guarded", "expected_daemon_instance": di, "expected_session_id": sess["session_id"] + 99, "expected_pid": sess["pid"]})["ok"]
assert not rpc({"op": "kill", "name": "guarded", "expected_daemon_instance": di, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"] + 9999})["ok"]

# 3. Exact (daemon_instance, session_id, pid, prompt_epoch) succeeds, and immediate REPLAY of the exact consumed epoch MUST fail!
good_app = rpc({"op": "send", "name": "guarded", "text": "y", "enter": True, "expected_daemon_instance": di, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"], "expected_prompt_epoch": sess["prompt_epoch"]})
assert good_app["ok"], f"matching approve should succeed: {good_app}"
replay_app = rpc({"op": "send", "name": "guarded", "text": "y", "enter": True, "expected_daemon_instance": di, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"], "expected_prompt_epoch": sess["prompt_epoch"]})
assert not replay_app["ok"], f"consumed prompt_epoch replay MUST fail: {replay_app}"

# 4. Attach `input` frame revokes pending prompt_epoch so concurrent approval with old epoch fails!
att_snap = rpc({"op": "snapshot", "name": "race-att", "lines": 20})
att_sess = [x for x in att_snap["sessions"] if x["name"] == "race-att"][0]
att_s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
att_s.settimeout(3.0)
att_s.connect(sock_path)
att_s.sendall((json.dumps({"op": "attach", "name": "race-att", "rows": 24, "cols": 80}) + "\n").encode("utf-8"))
buf = b""
while b"\n" not in buf:
    buf += att_s.recv(8192)
att_s.sendall((json.dumps({"op": "input", "data_b64": base64.b64encode(b"n\r").decode("ascii")}) + "\n").encode("utf-8"))
time.sleep(0.15)
stale_after_attach = rpc({"op": "send", "name": "race-att", "text": "y", "enter": True, "expected_daemon_instance": di, "expected_session_id": att_sess["session_id"], "expected_pid": att_sess["pid"], "expected_prompt_epoch": att_sess["prompt_epoch"]})
assert not stale_after_attach["ok"], f"attach input MUST revoke prompt_epoch: {stale_after_attach}"
att_s.close()

# 5. Live password mode rejects plaintext send when reject_password_mode=True
pw_snap = rpc({"op": "snapshot", "name": "pwguard", "lines": 20})
pw_sess = [x for x in pw_snap["sessions"] if x["name"] == "pwguard"][0]
pw_rej = rpc({"op": "send", "name": "pwguard", "text": "leaked", "enter": True, "expected_daemon_instance": di, "expected_session_id": pw_sess["session_id"], "expected_pid": pw_sess["pid"], "reject_password_mode": True})
assert not pw_rej["ok"], f"password mode MUST reject reject_password_mode send: {pw_rej}"

# 6. Same-named session killed & recreated -> old (session_id, pid) kill MUST fail!
assert rpc({"op": "kill", "name": "race-att", "expected_daemon_instance": di, "expected_session_id": att_sess["session_id"], "expected_pid": att_sess["pid"]})["ok"]
recreated = rpc({"op": "run", "name": "race-att", "program": "/bin/sh", "args": ["-c", "sleep 10"]})
assert recreated["ok"] and recreated["session_id"] != att_sess["session_id"], recreated
old_kill = rpc({"op": "kill", "name": "race-att", "expected_daemon_instance": di, "expected_session_id": att_sess["session_id"], "expected_pid": att_sess["pid"]})
assert not old_kill["ok"], f"old identity kill on recreated session MUST fail: {old_kill}"

print("  -> all 6 atomic daemon race/safety guards verified OK")
PY
"$BIN" wait guarded --until exited --timeout 5 >/dev/null
"$BIN" read guarded --lines 10 | grep -q "DONE:y"

echo "[11/11] Clean kill --all and daemon stop"
"$BIN" ls
"$BIN" kill --all
"$BIN" daemon stop | grep -q "stopped"
echo "ALL 11 E2E CHECKS PASSED!"
