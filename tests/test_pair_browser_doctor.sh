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
# shellcheck source=../lib/pair.sh
source "$ROOT_DIR/lib/pair.sh"
# shellcheck source=../lib/browser.sh
source "$ROOT_DIR/lib/browser.sh"
# shellcheck source=../lib/doctor.sh
source "$ROOT_DIR/lib/doctor.sh"

TMP_DIR="$(mktemp -d)"
cleanup() {
  [ -n "${SRV_PID:-}" ] && kill "$SRV_PID" 2>/dev/null || true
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

FREE_PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"

FAKE_BIN="$TMP_DIR/bin"
FAKE_ROOTFS="$TMP_DIR/rootfs/debian"
AM_LOG="$TMP_DIR/am.log"
SANDBOX_HOME="$TMP_DIR/sandbox-home"
mkdir -p "$FAKE_BIN" "$FAKE_ROOTFS/etc" "$FAKE_ROOTFS/bin" "$TMP_DIR/home" "$SANDBOX_HOME/.t3/userdata"
printf 'ID=debian\n' > "$FAKE_ROOTFS/etc/os-release"
touch "$FAKE_ROOTFS/bin/sh"
printf '{"enableAgentBrowserAccess": true}\n' > "$SANDBOX_HOME/.t3/userdata/settings.json"

# Fake Android `am` and `getprop`.
cat > "$FAKE_BIN/am" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$AM_LOG"
EOF
cat > "$FAKE_BIN/getprop" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  ro.build.version.sdk) echo 34 ;;
  ro.product.model) echo "Pixel 9" ;;
esac
EOF

# Fake `t3` inside sandbox.
cat > "$FAKE_BIN/t3" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  --version) echo "t3 v0.1.16" ;;
  auth)
    # t3 auth pairing create --base-url <url> --ttl <ttl> --label <label> --json
    base_url=""
    prev=""
    for a in "$@"; do
      [ "$prev" = "--base-url" ] && base_url="$a"
      prev="$a"
    done
    printf '{"id":"p_1","credential":"tok_secret_123","pairUrl":"%s/pair#token=tok_secret_123","expiresAt":"2026-12-13T06:00:00Z"}\n' "$base_url"
    ;;
esac
EOF

# Fake `proot-distro` that runs the bash payload directly on the local machine with rewritten HOME/T3CODE_HOME.
cat > "$FAKE_BIN/proot-distro" <<EOF
#!/usr/bin/env bash
set -euo pipefail
# Advance past "--"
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
script="\${script//export PATH=/export OLD_PATH=}"
exec "\$shell_bin" "\${shell_flags[@]}" -c "\$script" "\$@"
EOF
chmod +x "$FAKE_BIN/am" "$FAKE_BIN/getprop" "$FAKE_BIN/t3" "$FAKE_BIN/proot-distro"

# Health endpoint server.
python3 - "$FREE_PORT" <<'PY' &
import http.server, json, socketserver, sys
class ReuseTCP(socketserver.TCPServer):
    allow_reuse_address = True
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps({"environmentId": "env-pair-test", "label": "Termux Sandbox"}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args):
        pass
srv = ReuseTCP(("127.0.0.1", int(sys.argv[1])), H)
srv.serve_forever()
PY
SRV_PID=$!
for _ in $(seq 1 40); do
  curl -fsS "http://127.0.0.1:${FREE_PORT}/.well-known/t3/environment" >/dev/null 2>&1 && break
  sleep 0.05
done

export PATH="$FAKE_BIN:$PATH"
export HOME="$TMP_DIR/home"
export T3_TERMUX_PROOT_ROOTFS_BASE="$TMP_DIR/rootfs"
export T3_TERMUX_STATE_DIR="$TMP_DIR/state"
export T3_TERMUX_CONFIG="$TMP_DIR/config.env"
export T3_TERMUX_PORT="$FREE_PORT"
export TERMUX_VERSION="0.118.1"

t3t_load_config "$T3_TERMUX_CONFIG"
t3t_validate_config

# 1. Deep-link builder targets T3 Android's connections/new?mode=direct route.
link="$(t3t_pair_build_app_link "http://127.0.0.1:${FREE_PORT}/pair#token=tok_secret_123" production)"
assert_eq "t3code://connections/new?mode=direct" "$link" "prod app link"

preview_link="$(t3t_pair_build_app_link "http://127.0.0.1:${FREE_PORT}/pair#token=x" preview)"
assert_eq "t3code-preview://connections/new?mode=direct" "$preview_link" "preview app link"

dev_link="$(t3t_pair_build_app_link "http://127.0.0.1:${FREE_PORT}/pair#token=tok_secret_123" development)"
assert_eq "t3code-dev://connections/new?mode=direct&pairingUrl=http%3A%2F%2F127.0.0.1%3A${FREE_PORT}%2Fpair%23token%3Dtok_secret_123" "$dev_link" "dev app link"

# 2. Pair command mints token, launches Android intent via `am start`, and prints details.
pair_out="$(t3t_cmd_pair)"
assert_contains "$pair_out" "Code:         tok_secret_123" "pair token output"
assert_contains "$pair_out" "t3code://connections/new?mode=direct" "pair app link output"
am_call="$(cat "$AM_LOG")"
assert_contains "$am_call" "android.intent.action.VIEW" "am start intent"
assert_contains "$am_call" "com.t3tools.t3code" "am target package"
assert_contains "$am_call" "t3code://connections/new?mode=direct" "am deep link payload"

# 3. Pair --json returns structured JSON and does not launch `am`.
: > "$AM_LOG"
pair_json="$(t3t_cmd_pair --json)"
assert_contains "$pair_json" '"token":"tok_secret_123"' "pair json token"
assert_contains "$pair_json" '"appLink":"t3code://connections/new?mode=direct"' "pair json appLink"
[ ! -s "$AM_LOG" ] || { printf 'pair --json should not launch am\n' >&2; exit 1; }

# 3b. `web` opens the authenticated /pair#token=... URL directly in Android browser (without -p com.t3tools.t3code).
: > "$AM_LOG"
web_out="$(t3t_cmd_web)"
assert_contains "$web_out" "Web URL:      http://127.0.0.1:${FREE_PORT}/pair#token=tok_secret_123" "web prints pairing URL"
web_am="$(cat "$AM_LOG")"
assert_contains "$web_am" "http://127.0.0.1:${FREE_PORT}/pair#token=tok_secret_123" "web opens pairing URL via am"
case "$web_am" in
  *com.t3tools.t3code*) printf 'web should open Android browser, not T3 native package\n' >&2; exit 1 ;;
esac

# 3c. `web --no-pair --json` returns base URL without minting a token.
web_nopair="$(t3t_cmd_web --no-pair --json)"
assert_contains "$web_nopair" "\"url\":\"http://127.0.0.1:${FREE_PORT}/\"" "web --no-pair url"
assert_contains "$web_nopair" '"paired":false' "web --no-pair flag"

# 3d. `pair --browser` also opens the browser directly with the pairing URL.
: > "$AM_LOG"
t3t_cmd_pair --browser >/dev/null
assert_contains "$(cat "$AM_LOG")" "http://127.0.0.1:${FREE_PORT}/pair#token=tok_secret_123" "pair --browser opens browser url"

# 4. Browser status and built-in WebApp smoke test pass.
browser_status="$(t3t_cmd_browser status)"
assert_contains "$browser_status" "T3CODE_SERVER_BROWSER_SANDBOX=0" "browser sandbox env"
assert_contains "$browser_status" "Agent browser access: enabled" "agent browser access enabled"

smoke_out="$(t3t_cmd_browser test)"
assert_contains "$smoke_out" "HTTP probe:     PASS" "built-in webapp smoke test"
assert_contains "$smoke_out" "Browser render: SKIP" "skip render when chromium absent"

# 4b. When chrome-headless-shell is installed, browser status detects it and browser test verifies rendered DOM.
chrome_dir="$SANDBOX_HOME/.t3/tools/chrome-headless-shell/linux-arm64/158.0.8127.88"
mkdir -p "$chrome_dir"
cat > "$chrome_dir/chrome-headless-shell" <<'EOF'
#!/usr/bin/env bash
printf '<html><body><div id="js">js-ok</div></body></html>\n'
EOF
chmod +x "$chrome_dir/chrome-headless-shell"
browser_status_with_chrome="$(t3t_cmd_browser status)"
assert_contains "$browser_status_with_chrome" "Headless Chromium:    installed" "browser status finds chrome-headless-shell"
smoke_with_chrome="$(t3t_cmd_browser test)"
assert_contains "$smoke_with_chrome" "Browser render: PASS" "browser test verifies rendered JS DOM"

# 4c. Passing a live URL verifies actual HTML DOM and fails when Chromium emits empty output.
cat > "$chrome_dir/chrome-headless-shell" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$chrome_dir/chrome-headless-shell"
if t3t_cmd_browser test "http://127.0.0.1:${FREE_PORT}/.well-known/t3/environment" >/dev/null 2>&1; then
  printf 'ASSERTION FAILED: browser test <url> should fail on empty Chromium DOM\n' >&2
  exit 1
fi
rm -rf "$SANDBOX_HOME/.t3/tools"

# 5. `open 5173` launches http://127.0.0.1:5173 on Android.
: > "$AM_LOG"
t3t_cmd_open 5173 >/dev/null 2>&1
assert_contains "$(cat "$AM_LOG")" "http://127.0.0.1:5173" "open port launches android url"

# 6. `ports` lists active listening TCP ports.
ports_out="$(t3t_cmd_ports)"
assert_contains "$ports_out" "${FREE_PORT}" "ports output contains listening port"

# 7. `doctor` runs cleanly and reports Android SDK 34 Phantom Process Killer warning + healthy server.
doctor_out="$(t3t_cmd_doctor)"
assert_contains "$doctor_out" "Phantom Process Killer" "doctor warns about Android 12+ PPK"
assert_contains "$doctor_out" "T3 Code server healthy" "doctor verifies live health endpoint"
assert_contains "$doctor_out" "T3 agent browser access enabled" "doctor verifies browser setting"
