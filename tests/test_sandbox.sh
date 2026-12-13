#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT_DIR/lib/common.sh"
# shellcheck source=../lib/sandbox.sh
source "$ROOT_DIR/lib/sandbox.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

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

# Set up isolated fake Termux + fake proot-distro.
FAKE_BIN="$TMP_DIR/bin"
FAKE_ROOTFS_BASE="$TMP_DIR/rootfs"
FAKE_LOG="$TMP_DIR/proot.log"
FAKE_HOME="$TMP_DIR/home"
FAKE_STORAGE="$TMP_DIR/sdcard"
mkdir -p "$FAKE_BIN" "$FAKE_ROOTFS_BASE" "$FAKE_HOME" "$FAKE_STORAGE"

cat > "$FAKE_BIN/proot-distro" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "\$*" >> "$FAKE_LOG"
cmd="\$1"
shift
case "\$cmd" in
  install)
    distro="\$1"
    mkdir -p "$FAKE_ROOTFS_BASE/\$distro/etc" "$FAKE_ROOTFS_BASE/\$distro/bin"
    printf 'ID=debian\n' > "$FAKE_ROOTFS_BASE/\$distro/etc/os-release"
    touch "$FAKE_ROOTFS_BASE/\$distro/bin/sh"
    ;;
  login)
    # Record invocation; succeed cleanly without running real apt/useradd.
    exit 0
    ;;
  *)
    exit 1
    ;;
esac
EOF
chmod +x "$FAKE_BIN/proot-distro"

export PATH="$FAKE_BIN:$PATH"
export HOME="$FAKE_HOME"
export T3_TERMUX_PROOT_ROOTFS_BASE="$FAKE_ROOTFS_BASE"
export T3_TERMUX_STATE_DIR="$TMP_DIR/state"
export T3_TERMUX_CONFIG="$TMP_DIR/config.env"
export T3_TERMUX_ANDROID_STORAGE="$FAKE_STORAGE"

t3t_load_config "$T3_TERMUX_CONFIG"
t3t_validate_config

# 1. Bind args include /dev/shm when browser is enabled, plus storage and extra binds.
T3_TERMUX_BIND_STORAGE="true"
T3_TERMUX_BIND_TERMUX_HOME="true"
T3_TERMUX_EXTRA_BINDS="/tmp/a:/mnt/a,/tmp/b:/mnt/b"
t3t_sandbox_prepare_binds
binds_joined="${T3T_BIND_ARGS[*]}"
assert_contains "$binds_joined" "${T3_TERMUX_STATE_DIR}/shm:/dev/shm" "shm bind"
assert_contains "$binds_joined" "${FAKE_STORAGE}:/mnt/sdcard" "storage bind"
assert_contains "$binds_joined" "${FAKE_HOME}:/mnt/termux-home" "termux home bind"
assert_contains "$binds_joined" "/tmp/a:/mnt/a" "extra bind a"
assert_contains "$binds_joined" "/tmp/b:/mnt/b" "extra bind b"
[ -d "${T3_TERMUX_STATE_DIR}/shm" ] || { printf 'shm dir not created\n' >&2; exit 1; }

# 2. Sandbox env exports include UV_USE_IO_URING=0 and T3CODE_SERVER_BROWSER_SANDBOX=0.
env_block="$(t3t_sandbox_env_block)"
assert_contains "$env_block" "UV_USE_IO_URING=0" "io_uring disabled"
assert_contains "$env_block" "T3CODE_SERVER_BROWSER_SANDBOX=0" "browser sandbox disabled"
assert_contains "$env_block" "T3CODE_PORT_DISCOVERY=1" "port discovery enabled"

# 3. Idempotent setup installs distro once and saves config.
T3_TERMUX_BIND_STORAGE="false"
T3_TERMUX_BIND_TERMUX_HOME="false"
T3_TERMUX_EXTRA_BINDS=""
t3t_sandbox_setup --port 3999 --name "Pixel Sandbox"
t3t_sandbox_is_installed || { printf 'sandbox should be installed after setup\n' >&2; exit 1; }
install_count="$(grep -c '^install debian$' "$FAKE_LOG")"
assert_eq "1" "$install_count" "distro installed once"
[ -f "$T3_TERMUX_CONFIG" ] || { printf 'config not saved\n' >&2; exit 1; }

# Re-running setup must NOT reinstall the distro.
t3t_sandbox_setup --port 3999 --name "Pixel Sandbox"
install_count_after="$(grep -c '^install debian$' "$FAKE_LOG")"
assert_eq "1" "$install_count_after" "setup is idempotent on distro install"

# 4. Modern proot-distro layout (containers/<name>/rootfs + `list --quiet`) is detected
# and skips the redundant /dev/shm bind.
MODERN_RUNTIME="$TMP_DIR/modern-proot"
mkdir -p "$MODERN_RUNTIME/containers/debian/rootfs"
(
  unset T3_TERMUX_PROOT_ROOTFS_BASE
  export T3_TERMUX_PROOT_RUNTIME_DIR="$MODERN_RUNTIME"
  t3t_sandbox_is_modern_proot || { printf 'modern proot layout not detected\n' >&2; exit 1; }
  t3t_sandbox_is_installed || { printf 'modern container not detected as installed\n' >&2; exit 1; }
  T3_TERMUX_BROWSER_ENABLED="true"
  t3t_sandbox_prepare_binds
  case "${T3T_BIND_ARGS[*]:-}" in
    *:/dev/shm*) printf 'modern proot should not add duplicate /dev/shm bind\n' >&2; exit 1 ;;
  esac
)

# 4b. `proot-distro list --quiet` detection works even when custom storage dirs differ.
LIST_ONLY_BIN="$TMP_DIR/list-only-bin"
mkdir -p "$LIST_ONLY_BIN"
cat > "$LIST_ONLY_BIN/proot-distro" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "list" ] && [ "${2:-}" = "--quiet" ]; then
  printf 'alpine\ndebian\n'
  exit 0
fi
exit 1
EOF
chmod +x "$LIST_ONLY_BIN/proot-distro"
(
  unset T3_TERMUX_PROOT_ROOTFS_BASE
  export T3_TERMUX_PROOT_RUNTIME_DIR="$TMP_DIR/empty-runtime"
  export PATH="$LIST_ONLY_BIN:$PATH"
  t3t_sandbox_is_installed || { printf 'list --quiet detection failed\n' >&2; exit 1; }
)

# 5. Health probe succeeds against a real local HTTP server returning environmentId.
python3 - "$TMP_DIR/port" <<'PY' &
import http.server, json, socketserver, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/.well-known/t3/environment":
            body = json.dumps({"environmentId": "env-test-1", "label": "Termux Sandbox"}).encode()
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
srv = socketserver.TCPServer(("127.0.0.1", 0), H)
with open(sys.argv[1], "w") as f:
    f.write(str(srv.server_address[1]))
srv.handle_request()
srv.server_close()
PY
srv_pid=$!
for _ in $(seq 1 40); do
  [ -s "$TMP_DIR/port" ] && break
  sleep 0.05
done
probe_port="$(cat "$TMP_DIR/port")"
probe_out="$(t3t_sandbox_probe_health 127.0.0.1 "$probe_port")"
assert_contains "$probe_out" "env-test-1" "health probe returns descriptor"
wait "$srv_pid" 2>/dev/null || true
