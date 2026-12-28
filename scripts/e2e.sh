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

echo "[10/11] Atomic daemon safety guards (daemon_instance, session_id, consumed prompt non-reactivation, attach unbind & silent epoch revoke, live password switch, signal/attach guards)"
"$BIN" run --bg --name guarded -- /bin/sh -c 'printf "Proceed? [y/N] "; read a; echo "DONE:$a"'
"$BIN" wait guarded --until blocked --timeout 5 >/dev/null

# Silent raw-no-echo blocked prompt (`stty -icanon -echo` -> RawNoEcho, NOT password mode):
# input produces ZERO PTY echo for 2s so we independently prove
# (a) attach `input` immediately revokes prompt_epoch without relying on echo, AND
# (b) consumed prompt does NOT re-activate as blocked after 1.3s of silence!
"$BIN" run --bg --name race-att -- /bin/sh -c 'stty -icanon -echo; printf "Continue? [y/N] "; dd bs=1 count=1 >/dev/null 2>&1; sleep 2; echo "ATT_DONE"; sleep 5'
"$BIN" wait race-att --until blocked --timeout 5 >/dev/null

# Live password mode switch WITHOUT waiting for daemon tick (`vein wait`) to cache PasswordPrompt
"$BIN" run --bg --name pwlive -- /bin/sh -c 'echo "READY_FOR_PW"; read go; stty -echo; read pw; stty echo; echo "PW_DONE"'
"$BIN" wait pwlive --output "READY_FOR_PW" --timeout 5 >/dev/null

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

# 1. Wrong expected_daemon_instance MUST fail on kill, send, signal, and attach
assert not rpc({"op": "kill", "name": "guarded", "expected_daemon_instance": di + 1, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"]})["ok"]
assert not rpc({"op": "send", "name": "guarded", "text": "y", "enter": True, "expected_daemon_instance": di + 1, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"], "expected_prompt_epoch": sess["prompt_epoch"]})["ok"]
assert not rpc({"op": "signal", "name": "guarded", "signal": "INT", "expected_daemon_instance": di + 1, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"]})["ok"]
assert not rpc({"op": "attach", "name": "guarded", "expected_daemon_instance": di + 1, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"]})["ok"]

# 2. Wrong expected_session_id & wrong expected_pid MUST fail on kill, signal, and attach
assert not rpc({"op": "kill", "name": "guarded", "expected_daemon_instance": di, "expected_session_id": sess["session_id"] + 99, "expected_pid": sess["pid"]})["ok"]
assert not rpc({"op": "kill", "name": "guarded", "expected_daemon_instance": di, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"] + 9999})["ok"]
assert not rpc({"op": "signal", "name": "guarded", "signal": "INT", "expected_daemon_instance": di, "expected_session_id": sess["session_id"] + 99, "expected_pid": sess["pid"]})["ok"]
assert not rpc({"op": "signal", "name": "guarded", "signal": "INT", "expected_daemon_instance": di, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"] + 9999})["ok"]
assert not rpc({"op": "attach", "name": "guarded", "expected_daemon_instance": di, "expected_session_id": sess["session_id"] + 99, "expected_pid": sess["pid"]})["ok"]
assert not rpc({"op": "attach", "name": "guarded", "expected_daemon_instance": di, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"] + 9999})["ok"]

# 3. Exact (daemon_instance, session_id, pid, prompt_epoch) succeeds, and immediate REPLAY fails
good_app = rpc({"op": "send", "name": "guarded", "text": "y", "enter": True, "expected_daemon_instance": di, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"], "expected_prompt_epoch": sess["prompt_epoch"]})
assert good_app["ok"], f"matching approve should succeed: {good_app}"
replay_app = rpc({"op": "send", "name": "guarded", "text": "y", "enter": True, "expected_daemon_instance": di, "expected_session_id": sess["session_id"], "expected_pid": sess["pid"], "expected_prompt_epoch": sess["prompt_epoch"]})
assert not replay_app["ok"], f"consumed prompt_epoch replay MUST fail: {replay_app}"

# 4. Silent no-echo attach `input` revokes prompt_epoch IMMEDIATELY (0 echo!) AND consumed prompt does NOT re-activate after silence!
att_snap = rpc({"op": "snapshot", "name": "race-att", "lines": 20})
att_sess = [x for x in att_snap["sessions"] if x["name"] == "race-att"][0]
att_s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
att_s.settimeout(3.0)
att_s.connect(sock_path)
att_s.sendall((json.dumps({"op": "attach", "name": "race-att", "rows": 24, "cols": 80, "expected_daemon_instance": di, "expected_session_id": att_sess["session_id"], "expected_pid": att_sess["pid"]}) + "\n").encode("utf-8"))
buf = b""
while b"\n" not in buf:
    buf += att_s.recv(8192)
att_reply = json.loads(buf.split(b"\n", 1)[0].decode("utf-8"))
assert att_reply["ok"] and att_reply["session_id"] == att_sess["session_id"], att_reply
att_s.sendall((json.dumps({"op": "input", "data_b64": base64.b64encode(b"n\r").decode("ascii")}) + "\n").encode("utf-8"))
time.sleep(0.05)
# Verify NO new PTY output arrived yet (silent no-echo), yet old epoch is ALREADY revoked!
mid_snap = rpc({"op": "snapshot", "name": "race-att", "lines": 20})
mid_sess = [x for x in mid_snap["sessions"] if x["name"] == "race-att"][0]
assert mid_sess["total_bytes"] == att_sess["total_bytes"], f"expected zero echo bytes yet, got {mid_sess}"
stale_after_attach = rpc({"op": "send", "name": "race-att", "text": "y", "enter": True, "expected_daemon_instance": di, "expected_session_id": att_sess["session_id"], "expected_pid": att_sess["pid"], "expected_prompt_epoch": att_sess["prompt_epoch"]})
assert not stale_after_attach["ok"], f"silent attach input MUST revoke prompt_epoch immediately: {stale_after_attach}"
# Wait 1.3s (>1.2s approval quiet window) while still silent -> MUST NOT re-activate as blocked!
time.sleep(1.3)
after_quiet = [x for x in rpc({"op": "snapshot", "name": "race-att", "lines": 20})["sessions"] if x["name"] == "race-att"][0]
assert after_quiet["state"] != "blocked", f"consumed prompt MUST NOT reactivate without new output: {after_quiet}"

# 5. Kill `race-att` while old `att_s` socket is STILL OPEN, recreate same-named `race-att`,
#    send BOTH unnamed AND named `input` on stale `att_s` -> MUST be rejected and NEVER leak into recreated session!
assert rpc({"op": "kill", "name": "race-att", "expected_daemon_instance": di, "expected_session_id": att_sess["session_id"], "expected_pid": att_sess["pid"]})["ok"]
recreated = rpc({"op": "run", "name": "race-att", "program": "/bin/sh", "args": ["-c", "read leak; echo LEAKED:$leak; sleep 5"]})
assert recreated["ok"] and recreated["session_id"] != att_sess["session_id"], recreated
att_s.sendall((json.dumps({"op": "input", "data_b64": base64.b64encode(b"POISON1\r").decode("ascii")}) + "\n").encode("utf-8"))
att_s.sendall((json.dumps({"op": "input", "name": "race-att", "data_b64": base64.b64encode(b"POISON2\r").decode("ascii")}) + "\n").encode("utf-8"))
time.sleep(0.2)
rec_snap = rpc({"op": "snapshot", "name": "race-att", "lines": 20})
assert "LEAKED:" not in rec_snap["text"], f"stale attach socket leaked into recreated session: {rec_snap}"
att_s.close()

# 5b. Natural exit (EOF) MUST send `kind == "exited"` and unbind attached client cleanly
nat = rpc({"op": "run", "name": "nat-exit", "program": "/bin/sh", "args": ["-c", "sleep 0.25; echo NAT_BYE; exit 0"]})
assert nat["ok"], nat
nat_s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
nat_s.settimeout(3.0)
nat_s.connect(sock_path)
nat_s.sendall((json.dumps({"op": "attach", "name": "nat-exit", "rows": 24, "cols": 80, "expected_daemon_instance": di, "expected_session_id": nat["session_id"], "expected_pid": nat["pid"]}) + "\n").encode("utf-8"))
seen_exited = False
nbuf = b""
deadline = time.time() + 3.0
while time.time() < deadline and not seen_exited:
    chunk = nat_s.recv(8192)
    if not chunk:
        break
    nbuf += chunk
    while b"\n" in nbuf:
        line, nbuf = nbuf.split(b"\n", 1)
        if line.strip():
            msg = json.loads(line.decode("utf-8"))
            if msg.get("kind") == "exited":
                seen_exited = True
                break
assert seen_exited, "natural EOF exit MUST deliver kind=='exited' to attached client"
nat_s.close()

# 5c. Same-connection kill/send exit MUST unbind current Attached connection and reject follow-up op=input
self_s_info = rpc({"op": "run", "name": "self-kill", "program": "/bin/sh", "args": ["-c", "sleep 5"]})
assert self_s_info["ok"], self_s_info
self_s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
self_s.settimeout(3.0)
self_s.connect(sock_path)
self_s.sendall((json.dumps({"op": "attach", "name": "self-kill", "rows": 24, "cols": 80, "expected_daemon_instance": di, "expected_session_id": self_s_info["session_id"], "expected_pid": self_s_info["pid"]}) + "\n").encode("utf-8"))
sbuf = b""
while b"\n" not in sbuf:
    sbuf += self_s.recv(8192)
_, sbuf = sbuf.split(b"\n", 1)
# Send kill on the SAME attached connection, then immediately attempt op=input
self_s.sendall((json.dumps({"op": "kill", "name": "self-kill", "expected_daemon_instance": di, "expected_session_id": self_s_info["session_id"], "expected_pid": self_s_info["pid"]}) + "\n").encode("utf-8"))
self_s.sendall((json.dumps({"op": "input", "name": "self-kill", "data_b64": base64.b64encode(b"x\r").decode("ascii")}) + "\n").encode("utf-8"))
seen_self_exited = False
seen_input_rejected = False
dl = time.time() + 3.0
while time.time() < dl and not (seen_self_exited and seen_input_rejected):
    chunk = self_s.recv(8192)
    if not chunk:
        break
    sbuf += chunk
    while b"\n" in sbuf:
        ln, sbuf = sbuf.split(b"\n", 1)
        if ln.strip():
            m = json.loads(ln.decode("utf-8"))
            if m.get("kind") == "exited":
                seen_self_exited = True
            if not m.get("ok") and "active attached" in m.get("error", ""):
                seen_input_rejected = True
assert seen_self_exited and seen_input_rejected, f"same-connection unbind failed: exited={seen_self_exited} rej={seen_input_rejected}"
self_s.close()

# 5d. Same-connection `send` detecting child exit via try_wait MUST also unbind & notify current Attached connection
ss_info = rpc({"op": "run", "name": "self-send-exit", "program": "/bin/sh", "args": ["-c", "(sleep 1 &); exit 0"]})
assert ss_info["ok"], ss_info
ss = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
ss.settimeout(3.0)
ss.connect(sock_path)
ss.sendall((json.dumps({"op": "attach", "name": "self-send-exit", "rows": 24, "cols": 80, "expected_daemon_instance": di, "expected_session_id": ss_info["session_id"], "expected_pid": ss_info["pid"]}) + "\n").encode("utf-8"))
ssbuf = b""
while b"\n" not in ssbuf:
    ssbuf += ss.recv(8192)
_, ssbuf = ssbuf.split(b"\n", 1)
time.sleep(0.03)
ss.sendall((json.dumps({"op": "send", "name": "self-send-exit", "text": "hi", "enter": True, "expected_daemon_instance": di, "expected_session_id": ss_info["session_id"], "expected_pid": ss_info["pid"]}) + "\n").encode("utf-8"))
ss.sendall((json.dumps({"op": "input", "name": "self-send-exit", "data_b64": base64.b64encode(b"x\r").decode("ascii")}) + "\n").encode("utf-8"))
ss_exited = False
ss_input_rej = False
dl2 = time.time() + 3.0
while time.time() < dl2 and not (ss_exited and ss_input_rej):
    chunk = ss.recv(8192)
    if not chunk:
        break
    ssbuf += chunk
    while b"\n" in ssbuf:
        ln, ssbuf = ssbuf.split(b"\n", 1)
        if ln.strip():
            m = json.loads(ln.decode("utf-8"))
            if m.get("kind") == "exited":
                ss_exited = True
            if not m.get("ok") and "active attached" in m.get("error", ""):
                ss_input_rej = True
assert ss_exited and ss_input_rej, f"same-connection send-exit unbind failed: exited={ss_exited} rej={ss_input_rej}"
ss.close()

# Old identity kill on recreated session MUST fail!
assert not rpc({"op": "kill", "name": "race-att", "expected_daemon_instance": di, "expected_session_id": att_sess["session_id"], "expected_pid": att_sess["pid"]})["ok"]

# 6. Live kernel password-mode check: trigger `stty -echo` and send immediately BEFORE daemon 100ms tick caches PasswordPrompt!
pw_snap = rpc({"op": "snapshot", "name": "pwlive", "lines": 20})
pw_sess = [x for x in pw_snap["sessions"] if x["name"] == "pwlive"][0]
assert rpc({"op": "send", "name": "pwlive", "text": "go", "enter": True, "expected_daemon_instance": di, "expected_session_id": pw_sess["session_id"], "expected_pid": pw_sess["pid"]})["ok"]
time.sleep(0.05)
pw_rej = rpc({"op": "send", "name": "pwlive", "text": "leaked_secret", "enter": True, "expected_daemon_instance": di, "expected_session_id": pw_sess["session_id"], "expected_pid": pw_sess["pid"], "reject_password_mode": True})
assert not pw_rej["ok"], f"live kernel line_mode check MUST reject plaintext send during password mode: {pw_rej}"

print("  -> all 6 airtight daemon race/safety guards verified OK")
PY
"$BIN" wait guarded --until exited --timeout 5 >/dev/null
"$BIN" read guarded --lines 10 | grep -q "DONE:y"

echo "[11/11] Clean kill --all and daemon stop"
"$BIN" ls
"$BIN" kill --all
"$BIN" daemon stop | grep -q "stopped"
echo "ALL 11 E2E CHECKS PASSED!"
