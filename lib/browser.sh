#!/usr/bin/env bash
# WebApp hosting, port inspection, Android browser opening, and T3 headless browser debugging/testing.
# Requires lib/common.sh, lib/sandbox.sh, and lib/pair.sh.

t3t_cmd_browser() {
  local sub="${1:-status}"
  shift || true

  case "$sub" in
    setup)
      t3t_sandbox_is_installed || t3t_die "sandbox '${T3_TERMUX_DISTRO}' is not installed. Run 't3-termux setup' first."
      T3_TERMUX_BROWSER_ENABLED="true"
      t3t_sandbox_prepare_binds
      t3t_sandbox_install_browser_deps
      t3t_sandbox_configure_t3_settings
      t3t_save_config "$T3_TERMUX_CONFIG"
      t3t_log "Browser dependencies and agent browser access are configured."
      t3t_log "Restart the server ('t3-termux restart') if it is already running so settings take effect."
      ;;
    status)
      t3t_sandbox_is_installed || t3t_die "sandbox '${T3_TERMUX_DISTRO}' is not installed. Run 't3-termux setup' first."
      t3t_sandbox_exec_user '
        settings_file="${T3CODE_HOME}/userdata/settings.json"
        agent_access="unknown"
        if [ -f "$settings_file" ]; then
          if grep -q "\"enableAgentBrowserAccess\"[[:space:]]*:[[:space:]]*true" "$settings_file"; then
            agent_access="enabled"
          elif grep -q "\"enableAgentBrowserAccess\"[[:space:]]*:[[:space:]]*false" "$settings_file"; then
            agent_access="disabled"
          else
            agent_access="default (disabled)"
          fi
        else
          agent_access="not configured"
        fi

        shm_status="not writable"
        if [ -d /dev/shm ] && probe="$(mktemp /dev/shm/.t3t.XXXXXX 2>/dev/null)"; then
          rm -f "$probe"
          shm_status="writable"
        fi

        font_status="missing (install fontconfig and fonts-liberation)"
        if command -v fc-match >/dev/null 2>&1; then
          matched="$(fc-match --format="%{file}" sans-serif 2>/dev/null || true)"
          if [ -n "$matched" ]; then
            font_status="ok (${matched})"
          fi
        fi

        chrome_bin=""
        if [ -d "${T3CODE_HOME}/tools/chrome-headless-shell" ]; then
          chrome_bin="$(find "${T3CODE_HOME}/tools/chrome-headless-shell" -maxdepth 4 -type f -name chrome-headless-shell 2>/dev/null | head -n 1 || true)"
        fi
        chrome_status="not downloaded yet (T3 auto-downloads on first browser tab)"
        missing_libs=""
        if [ -n "$chrome_bin" ] && [ -x "$chrome_bin" ]; then
          chrome_status="installed (${chrome_bin})"
          if command -v ldd >/dev/null 2>&1; then
            missing_libs="$(ldd "$chrome_bin" 2>/dev/null | awk "/=> not found/ {print \$1}" | paste -sd ", " - || true)"
          fi
        fi

        printf "Browser sandbox env:  T3CODE_SERVER_BROWSER_SANDBOX=%s\n" "${T3CODE_SERVER_BROWSER_SANDBOX:-unset}"
        printf "Agent browser access: %s\n" "$agent_access"
        printf "/dev/shm:             %s\n" "$shm_status"
        printf "Sans-serif font:      %s\n" "$font_status"
        printf "Headless Chromium:    %s\n" "$chrome_status"
        if [ -n "$missing_libs" ]; then
          printf "Missing libraries:    %s\n" "$missing_libs"
        fi
        printf "Node.js:              %s\n" "$(node --version 2>/dev/null || printf missing)"
        printf "Python 3:             %s\n" "$(python3 --version 2>/dev/null || printf missing)"
      '
      ;;
    test)
      t3t_sandbox_is_installed || t3t_die "sandbox '${T3_TERMUX_DISTRO}' is not installed. Run 't3-termux setup' first."
      local target_url=""
      local allow_remote="false"
      while [ $# -gt 0 ]; do
        case "$1" in
          --allow-remote) allow_remote="true"; shift ;;
          -*) t3t_die "unknown browser test option: $1" ;;
          *)
            [ -z "$target_url" ] || t3t_die "usage: t3-termux browser test [--allow-remote] [port-or-url]"
            target_url="$(t3t_resolve_webapp_url "$1")" ||
              t3t_die "invalid port or URL '$1' (pass a port like 5173 or an http(s):// URL)"
            shift
            ;;
        esac
      done
      if [ -n "$target_url" ] && [ "$allow_remote" != "true" ] && ! t3t_is_loopback_url "$target_url"; then
        t3t_die "refusing to load non-loopback URL '${target_url}' in --no-sandbox Chromium without --allow-remote"
      fi
      t3t_sandbox_exec_user '
        target_url="$1"
        server_pid=""
        cleanup() {
          if [ -n "$server_pid" ]; then
            kill "$server_pid" 2>/dev/null || true
            wait "$server_pid" 2>/dev/null || true
          fi
        }
        trap cleanup EXIT

        if [ -z "$target_url" ]; then
          port_file="$(mktemp)"
          if command -v python3 >/dev/null 2>&1; then
            python3 - "$port_file" <<'"'"'PY'"'"' &
import http.server, socketserver, sys
HTML = b"<!doctype html><html><head><title>t3-termux-smoke</title></head><body><h1>t3-termux webapp ok</h1><div id=\"js\">pending</div><script>document.getElementById(\"js\").textContent=\"js-ok\";</script></body></html>"
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(HTML)))
        self.end_headers()
        self.wfile.write(HTML)
    def log_message(self, *args):
        pass
srv = socketserver.TCPServer(("127.0.0.1", 0), H)
with open(sys.argv[1], "w") as f:
    f.write(str(srv.server_address[1]))
srv.serve_forever()
PY
            server_pid=$!
          elif command -v node >/dev/null 2>&1; then
            node - "$port_file" <<'"'"'JS'"'"' &
const fs = require("node:fs");
const http = require("node:http");
const html = "<!doctype html><html><head><title>t3-termux-smoke</title></head><body><h1>t3-termux webapp ok</h1><div id=\"js\">pending</div><script>document.getElementById(\"js\").textContent=\"js-ok\";</script></body></html>";
const srv = http.createServer((_req, res) => {
  res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
  res.end(html);
});
srv.listen(0, "127.0.0.1", () => {
  fs.writeFileSync(process.argv[1], String(srv.address().port));
});
JS
            server_pid=$!
          else
            rm -f "$port_file"
            echo "Need python3 or node inside the sandbox to run the built-in WebApp smoke test." >&2
            exit 1
          fi
          for _ in $(seq 1 40); do
            [ -s "$port_file" ] && break
            sleep 0.05
          done
          test_port="$(cat "$port_file")"
          rm -f "$port_file"
          [ -n "$test_port" ] || { echo "Smoke test HTTP server failed to bind a port." >&2; exit 1; }
          target_url="http://127.0.0.1:${test_port}/"
        fi

        http_body="$(curl -fsS --max-time 5 -- "$target_url")"
        printf "HTTP probe:     PASS (%s, %d bytes)\n" "$target_url" "${#http_body}"

        chrome_bin=""
        if [ -d "${T3CODE_HOME}/tools/chrome-headless-shell" ]; then
          chrome_bin="$(find "${T3CODE_HOME}/tools/chrome-headless-shell" -maxdepth 4 -type f -name chrome-headless-shell 2>/dev/null | head -n 1 || true)"
        fi
        if [ -z "$chrome_bin" ]; then
          for candidate in chromium chromium-browser google-chrome; do
            if command -v "$candidate" >/dev/null 2>&1; then
              chrome_bin="$(command -v "$candidate")"
              break
            fi
          done
        fi

        if [ -n "$chrome_bin" ]; then
          dom="$("$chrome_bin" --headless --no-sandbox --disable-gpu --dump-dom -- "$target_url" 2>/dev/null)"
          if [ -n "$server_pid" ]; then
            if printf "%s" "$dom" | grep -q "js-ok"; then
              printf "Browser render: PASS (%s)\n" "$chrome_bin"
            else
              printf "Browser render: FAIL (JS did not execute in %s)\n" "$chrome_bin" >&2
              exit 1
            fi
          else
            if [ -n "$dom" ] && printf "%s" "$dom" | grep -qiE "<html|<body"; then
              printf "Browser render: PASS (%s, %d bytes DOM)\n" "$chrome_bin" "${#dom}"
            else
              printf "Browser render: FAIL (empty or non-HTML DOM from %s)\n" "$chrome_bin" >&2
              exit 1
            fi
          fi
        else
          printf "Browser render: SKIP (chrome-headless-shell downloads automatically on first T3 browser tab)\n"
        fi
      ' "$target_url"
      ;;
    *)
      t3t_die "usage: t3-termux browser <setup|status|test [port-or-url]>"
      ;;
  esac
}

t3t_cmd_ports() {
  t3t_sandbox_is_installed || t3t_die "sandbox '${T3_TERMUX_DISTRO}' is not installed. Run 't3-termux setup' first."
  t3t_sandbox_exec_user '
    if command -v ss >/dev/null 2>&1; then
      ss -tlnp 2>/dev/null && exit 0
    fi
    if command -v lsof >/dev/null 2>&1; then
      lsof -iTCP -sTCP:LISTEN -P -n 2>/dev/null && exit 0
    fi
    if command -v python3 >/dev/null 2>&1; then
      python3 - <<'"'"'PY'"'"'
import os
print("PROTO  LOCAL_ADDRESS")
for name, path in [("tcp", "/proc/net/tcp"), ("tcp6", "/proc/net/tcp6")]:
    if not os.path.exists(path):
        continue
    try:
        lines = open(path).read().splitlines()[1:]
    except OSError:
        continue
    for line in lines:
        parts = line.split()
        if len(parts) < 4 or parts[3] != "0A":
            continue
        addr_hex, port_hex = parts[1].split(":")
        port = int(port_hex, 16)
        print(f"{name:<6} *:{port}")
PY
      exit 0
    fi
    echo "Install iproute2 (ss) or lsof in the sandbox to inspect listening ports." >&2
    exit 1
  '
}

t3t_cmd_open() {
  [ $# -ge 1 ] || t3t_die "usage: t3-termux open <port-or-url>"
  local url
  url="$(t3t_resolve_webapp_url "$1")" ||
    t3t_die "invalid port or URL '$1' (examples: 5173, localhost:3000, http://127.0.0.1:8080)"
  if t3t_open_android_url "$url"; then
    t3t_log "Opened ${url} on Android."
  else
    t3t_log "Open this URL in your Android browser: ${url}"
  fi
}
