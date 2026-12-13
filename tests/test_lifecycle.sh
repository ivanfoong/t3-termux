#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)"
T3T_LIB_DIR="$ROOT_DIR/lib"
export T3T_LIB_DIR
# shellcheck source=../lib/common.sh
source "$ROOT_DIR/lib/common.sh"
# shellcheck source=../lib/sandbox.sh
source "$ROOT_DIR/lib/sandbox.sh"
# shellcheck source=../lib/lifecycle.sh
source "$ROOT_DIR/lib/lifecycle.sh"

TMP_DIR="$(mktemp -d)"
cleanup() {
  t3t_lifecycle_stop >/dev/null 2>&1 || true
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

assert_eq() {
  local expected="$1" actual="$2" label="$3"
  if [ "$expected" != "$actual" ]; then
    printf 'ASSERTION FAILED (%s): expected [%s], got [%s]\n' "$label" "$expected" "$actual" >&2
    exit 1
  fi
}

assert_contains() {
  local haystack="$1" needle="$2" label="$3"
  case "$haystack" in
    *"$needle"*) ;;
    *)
      printf 'ASSERTION FAILED (%s): expected to contain [%s], got [%s]\n' "$label" "$needle" "$haystack" >&2
      exit 1
      ;;
  esac
}

# Pick an ephemeral free localhost port.
FREE_PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"

FAKE_BIN="$TMP_DIR/bin"
FAKE_ROOTFS="$TMP_DIR/rootfs/debian"
mkdir -p "$FAKE_BIN" "$FAKE_ROOTFS/etc" "$FAKE_ROOTFS/bin" "$TMP_DIR/home"
printf 'ID=debian\n' > "$FAKE_ROOTFS/etc/os-release"
touch "$FAKE_ROOTFS/bin/sh"

# Fake wake-lock tools that record calls.
WAKELOCK_LOG="$TMP_DIR/wakelock.log"
cat > "$FAKE_BIN/termux-wake-lock" <<EOF
#!/usr/bin/env bash
echo lock >> "$WAKELOCK_LOG"
EOF
cat > "$FAKE_BIN/termux-wake-unlock" <<EOF
#!/usr/bin/env bash
echo unlock >> "$WAKELOCK_LOG"
EOF
chmod +x "$FAKE_BIN/termux-wake-lock" "$FAKE_BIN/termux-wake-unlock"

# Fake proot-distro that launches a tiny HTTP server acting as `t3 serve`.
cat > "$FAKE_BIN/proot-distro" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
# Extract --port value from the trailing args.
port=""
prev=""
for arg in "$@"; do
  if [ "$prev" = "--port" ]; then
    port="$arg"
    break
  fi
  prev="$arg"
done
exec python3 - "$port" <<'PY'
import http.server, json, signal, socketserver, sys
port = int(sys.argv[1])
class ReuseTCPServer(socketserver.TCPServer):
    allow_reuse_address = True
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/.well-known/t3/environment":
            body = json.dumps({"environmentId": "env-fake-lifecycle", "label": "Fake Termux"}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_response(404)
            self.end_headers()
    def log_message(self, *args):
        pass
srv = ReuseTCPServer(("127.0.0.1", port), H)
def handle_term(*_):
    sys.exit(0)
signal.signal(signal.SIGTERM, handle_term)
srv.serve_forever()
PY
EOF
chmod +x "$FAKE_BIN/proot-distro"

export PATH="$FAKE_BIN:$PATH"
export HOME="$TMP_DIR/home"
export T3_TERMUX_PROOT_ROOTFS_BASE="$TMP_DIR/rootfs"
export T3_TERMUX_STATE_DIR="$TMP_DIR/state"
export T3_TERMUX_CONFIG="$TMP_DIR/config.env"
export T3_TERMUX_PORT="$FREE_PORT"
export T3_TERMUX_SERVICE_BASE="$TMP_DIR/service"
export T3T_BIN_PATH="$ROOT_DIR/bin/t3-termux"

t3t_load_config "$T3_TERMUX_CONFIG"
t3t_validate_config
t3t_save_config "$T3_TERMUX_CONFIG"

# 1. Stale PID reconciliation cleans up dead PID and orphaned wake-lock marker.
mkdir -p "$T3_TERMUX_STATE_DIR"
printf '999999\n' > "$(t3t_pid_file)"
printf '1\n' > "$(t3t_wakelock_marker)"
if t3t_reconcile_running_pid >/dev/null 2>&1; then
  printf 'stale pid should not report running\n' >&2
  exit 1
fi
[ ! -f "$(t3t_pid_file)" ] || { printf 'stale pid file not cleaned\n' >&2; exit 1; }
[ ! -f "$(t3t_wakelock_marker)" ] || { printf 'stale wakelock marker not cleaned\n' >&2; exit 1; }
assert_eq "unlock" "$(tail -n 1 "$WAKELOCK_LOG")" "stale wakelock released"

# 2. Start background daemon and verify health + status JSON.
t3t_lifecycle_start
status_json="$(t3t_lifecycle_status --json)"
assert_contains "$status_json" '"running":true' "status running"
assert_contains "$status_json" '"healthy":true' "status healthy"
assert_contains "$status_json" '"environmentId":"env-fake-lifecycle"' "status env id"
first_pid="$(t3t_read_pid)"

# 3. Starting again is idempotent (same PID, no duplicate server).
t3t_lifecycle_start
second_pid="$(t3t_read_pid)"
assert_eq "$first_pid" "$second_pid" "idempotent start keeps same pid"

# 4. Restart replaces PID and stays healthy.
t3t_lifecycle_restart
third_pid="$(t3t_read_pid)"
if [ "$third_pid" = "$first_pid" ]; then
  printf 'restart should spawn a new process\n' >&2
  exit 1
fi
t3t_sandbox_probe_health 127.0.0.1 "$FREE_PORT" >/dev/null

# 5. Stop terminates process, removes PID/meta, releases wake lock, and is idempotent.
t3t_lifecycle_stop
[ ! -f "$(t3t_pid_file)" ] || { printf 'pid file remains after stop\n' >&2; exit 1; }
[ ! -f "$(t3t_wakelock_marker)" ] || { printf 'wakelock marker remains after stop\n' >&2; exit 1; }
t3t_lifecycle_stop # second stop is a no-op

# 6. Foreground mode releases wake lock when terminated.
: > "$WAKELOCK_LOG"
( t3t_lifecycle_start --foreground >/dev/null 2>&1 ) &
fg_sub_pid=$!
for _ in $(seq 1 40); do
  t3t_sandbox_probe_health 127.0.0.1 "$FREE_PORT" >/dev/null 2>&1 && break
  sleep 0.05
done
kill -TERM "$fg_sub_pid" 2>/dev/null || true
wait "$fg_sub_pid" 2>/dev/null || true
assert_contains "$(cat "$WAKELOCK_LOG")" "lock" "foreground acquired wakelock"
assert_contains "$(cat "$WAKELOCK_LOG")" "unlock" "foreground released wakelock on SIGTERM"

# 7. Service (runit) and Termux:Boot install / status / uninstall.
t3t_lifecycle_service install
[ -x "$TMP_DIR/service/t3-termux/run" ] || { printf 'runit script missing\n' >&2; exit 1; }
assert_contains "$(t3t_lifecycle_service status)" "installed" "service status"
t3t_lifecycle_service uninstall
[ ! -e "$TMP_DIR/service/t3-termux" ] || { printf 'runit dir not removed\n' >&2; exit 1; }

t3t_lifecycle_boot install
[ -x "$HOME/.termux/boot/t3-termux" ] || { printf 'boot script missing\n' >&2; exit 1; }
assert_contains "$(t3t_lifecycle_boot status)" "installed" "boot status"
t3t_lifecycle_boot uninstall
[ ! -e "$HOME/.termux/boot/t3-termux" ] || { printf 'boot script not removed\n' >&2; exit 1; }
