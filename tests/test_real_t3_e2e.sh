#!/usr/bin/env bash
# End-to-end integration test against the real local `t3` binary when installed.
set -euo pipefail

ROOT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)"
REAL_T3="$(command -v t3 || true)"

if [ -z "$REAL_T3" ]; then
  printf 'Skipping real t3 integration test: t3 binary not found on PATH\n' >&2
  exit 0
fi

TMP_DIR="$(mktemp -d)"
cleanup() {
  "$ROOT_DIR/bin/t3-termux" --config "$TMP_DIR/config.env" stop >/dev/null 2>&1 || true
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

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

FREE_PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"

FAKE_BIN="$TMP_DIR/bin"
FAKE_ROOTFS="$TMP_DIR/rootfs/debian"
SANDBOX_HOME="$TMP_DIR/sandbox-home"
mkdir -p "$FAKE_BIN" "$FAKE_ROOTFS/etc" "$FAKE_ROOTFS/bin" "$TMP_DIR/home" \
  "$SANDBOX_HOME/.local/bin" "$SANDBOX_HOME/workspace" "$SANDBOX_HOME/.t3/userdata"
printf 'ID=debian\n' > "$FAKE_ROOTFS/etc/os-release"
touch "$FAKE_ROOTFS/bin/sh"
ln -s "$REAL_T3" "$SANDBOX_HOME/.local/bin/t3"
printf '{"enableAgentBrowserAccess": true, "environmentName": "Termux E2E"}\n' > "$SANDBOX_HOME/.t3/userdata/settings.json"

# Thin proot-distro shim that executes the real sandbox payload locally against SANDBOX_HOME.
cat > "$FAKE_BIN/proot-distro" <<EOF
#!/usr/bin/env bash
set -euo pipefail
while [ \$# -gt 0 ]; do
  if [ "\$1" = "--" ]; then
    shift
    break
  fi
  shift
done
shell_bin="\$1"; shift
shell_flags=()
while [ \$# -gt 0 ]; do
  if [ "\$1" = "-c" ]; then
    shift
    break
  fi
  shell_flags+=("\$1")
  shift
done
script="\$1"; shift
script="\${script//\/home\/t3/$SANDBOX_HOME}"
# Rewrite workspace arg too.
args=()
for a in "\$@"; do
  args+=("\${a//\/home\/t3/$SANDBOX_HOME}")
done
exec "\$shell_bin" "\${shell_flags[@]}" -c "\$script" "\${args[@]}"
EOF
chmod +x "$FAKE_BIN/proot-distro"

cat > "$TMP_DIR/config.env" <<EOF
T3_TERMUX_STATE_DIR=${TMP_DIR}/state
T3_TERMUX_DISTRO=debian
T3_TERMUX_USER=t3
T3_TERMUX_HOST=127.0.0.1
T3_TERMUX_PORT=${FREE_PORT}
T3_TERMUX_LAN=false
T3_TERMUX_ENV_NAME="Termux E2E"
T3_TERMUX_WAKE_LOCK=false
T3_TERMUX_BROWSER_ENABLED=true
T3_TERMUX_WEBAPP_TOOLS=true
T3_TERMUX_WORKSPACE=/home/t3/workspace
EOF

export PATH="$FAKE_BIN:$PATH"
export HOME="$TMP_DIR/home"
export T3_TERMUX_PROOT_ROOTFS_BASE="$TMP_DIR/rootfs"
export T3_TERMUX_START_TIMEOUT_SECS=30

CLI=("$ROOT_DIR/bin/t3-termux" --config "$TMP_DIR/config.env")

# 1. Start the real t3 server and wait for /.well-known/t3/environment.
"${CLI[@]}" start

# 2. Verify status JSON reports running, healthy, and real environmentId.
status_json="$("${CLI[@]}" status --json)"
assert_contains "$status_json" '"running":true' "real t3 running"
assert_contains "$status_json" '"healthy":true' "real t3 healthy"
assert_contains "$status_json" '"environmentId":"' "real t3 environmentId"

# 3. Mint a real pairing token and verify the Android deep link format.
pair_json="$("${CLI[@]}" pair --json --ttl 5m --label "E2E Android")"
assert_contains "$pair_json" "\"host\":\"http://127.0.0.1:${FREE_PORT}\"" "real pair host"
assert_contains "$pair_json" '"token":"' "real pair token"
assert_contains "$pair_json" "\"pairUrl\":\"http://127.0.0.1:${FREE_PORT}/pair#token=" "real pairUrl"
assert_contains "$pair_json" '"appLink":"t3code://connections/new?mode=direct"' "real pair deep link"

# 3b. Verify `web --json` mints a browser pairing URL whose HTTP endpoint serves T3 Code Web UI.
web_json="$("${CLI[@]}" web --json --ttl 5m)"
assert_contains "$web_json" "\"url\":\"http://127.0.0.1:${FREE_PORT}/pair#token=" "real web pairing url"
web_html="$(curl -fsS --max-time 3 "http://127.0.0.1:${FREE_PORT}/pair")"
assert_contains "$web_html" "<!doctype html>" "real t3 serves web UI HTML at /pair"

# 4. Verify WebApp smoke test and port listing against the real server.
browser_test="$("${CLI[@]}" browser test)"
assert_contains "$browser_test" "HTTP probe:     PASS" "real webapp smoke test"

ports_out="$("${CLI[@]}" ports)"
assert_contains "$ports_out" "${FREE_PORT}" "real server port listed"

# 5. Verify install.sh installs a working standalone binary into a temp prefix.
T3_TERMUX_INSTALL_DIR="$TMP_DIR/installed/share" \
  T3_TERMUX_BIN_DIR="$TMP_DIR/installed/bin" \
  bash "$ROOT_DIR/install.sh" >/dev/null 2>&1
installed_ver="$("$TMP_DIR/installed/bin/t3-termux" version)"
assert_contains "$installed_ver" "t3-termux 0.1.0" "installed binary runs"

# 6. Stop the real t3 server cleanly and verify the endpoint is down.
"${CLI[@]}" stop
if curl -fsS --max-time 1 "http://127.0.0.1:${FREE_PORT}/.well-known/t3/environment" >/dev/null 2>&1; then
  printf 'ASSERTION FAILED: real t3 server still responding after stop\n' >&2
  exit 1
fi
