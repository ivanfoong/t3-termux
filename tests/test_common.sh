#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT_DIR/lib/common.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

assert_eq() {
  local expected="$1" actual="$2" label="$3"
  if [ "$expected" != "$actual" ]; then
    printf 'ASSERTION FAILED (%s): expected [%s], got [%s]\n' "$label" "$expected" "$actual" >&2
    exit 1
  fi
}

# 1. Strict config parsing: comments, quotes, env override precedence, no shell execution.
sentinel="$TMP_DIR/pwned"
cat > "$TMP_DIR/config.env" <<EOF
# comment line
T3_TERMUX_DISTRO=ubuntu
T3_TERMUX_PORT=4111
T3_TERMUX_ENV_NAME="Pixel 9 Sandbox"
T3_TERMUX_EXTRA_BINDS=/data/a:/mnt/a,/data/b:/mnt/b
EOF

(
  unset T3_TERMUX_DISTRO T3_TERMUX_PORT T3_TERMUX_ENV_NAME T3_TERMUX_EXTRA_BINDS
  T3_TERMUX_PORT=4222
  export T3_TERMUX_PORT
  t3t_load_config "$TMP_DIR/config.env"
  t3t_validate_config
  assert_eq "ubuntu" "$T3_TERMUX_DISTRO" "distro from config"
  assert_eq "4222" "$T3_TERMUX_PORT" "env overrides config"
  assert_eq "Pixel 9 Sandbox" "$T3_TERMUX_ENV_NAME" "quoted value"
  assert_eq "/home/t3/workspace" "$T3_TERMUX_WORKSPACE" "default workspace derived from user"
  assert_eq "true" "$T3_TERMUX_BROWSER_ENABLED" "browser enabled default"
  assert_eq "true" "$T3_TERMUX_WEBAPP_TOOLS" "webapp tools default"
)

# 2. Shell command injection in config value must NOT execute.
cat > "$TMP_DIR/evil.env" <<EOF
T3_TERMUX_ENV_NAME="\$(touch ${sentinel})"
EOF
(
  unset T3_TERMUX_ENV_NAME
  t3t_load_config "$TMP_DIR/evil.env"
  t3t_validate_config
  if [ -e "$sentinel" ]; then
    printf 'ASSERTION FAILED: config parser executed shell substitution\n' >&2
    exit 1
  fi
)

# 3. Reject unknown keys, root user, invalid port, relative binds.
cat > "$TMP_DIR/unknown.env" <<'EOF'
UNKNOWN_KEY=1
EOF
if (t3t_load_config "$TMP_DIR/unknown.env" >/dev/null 2>&1); then
  printf 'ASSERTION FAILED: unknown key should fail\n' >&2
  exit 1
fi

if (T3_TERMUX_USER=root t3t_load_config "$TMP_DIR/missing.env" && t3t_validate_config) >/dev/null 2>&1; then
  printf 'ASSERTION FAILED: root user should be rejected\n' >&2
  exit 1
fi

if (T3_TERMUX_PORT=70000 t3t_load_config "$TMP_DIR/missing.env" && t3t_validate_config) >/dev/null 2>&1; then
  printf 'ASSERTION FAILED: out-of-range port should be rejected\n' >&2
  exit 1
fi

if (T3_TERMUX_EXTRA_BINDS="rel:/mnt/x" t3t_load_config "$TMP_DIR/missing.env" && t3t_validate_config) >/dev/null 2>&1; then
  printf 'ASSERTION FAILED: relative bind path should be rejected\n' >&2
  exit 1
fi

# 4. Save + reload round-trip.
(
  unset T3_TERMUX_DISTRO T3_TERMUX_USER T3_TERMUX_PORT T3_TERMUX_ENV_NAME
  t3t_load_config "$TMP_DIR/missing.env"
  T3_TERMUX_USER="sandbox"
  T3_TERMUX_PORT="3888"
  T3_TERMUX_ENV_NAME="Phone Dev"
  T3_TERMUX_WORKSPACE="/home/sandbox/workspace"
  t3t_save_config "$TMP_DIR/saved.env"
)
(
  unset T3_TERMUX_DISTRO T3_TERMUX_USER T3_TERMUX_PORT T3_TERMUX_ENV_NAME T3_TERMUX_WORKSPACE
  t3t_load_config "$TMP_DIR/saved.env"
  t3t_validate_config
  assert_eq "sandbox" "$T3_TERMUX_USER" "saved user"
  assert_eq "3888" "$T3_TERMUX_PORT" "saved port"
  assert_eq "Phone Dev" "$T3_TERMUX_ENV_NAME" "saved env name"
)

# 5. URL percent-encoding matches RFC 3986 for pairingUrl deep links.
encoded="$(t3t_urlencode "http://127.0.0.1:3773/pair#token=abc+123/=")"
assert_eq "http%3A%2F%2F127.0.0.1%3A3773%2Fpair%23token%3Dabc%2B123%2F%3D" "$encoded" "urlencode"

# 6. JSON string field extraction (both default and pure-awk path).
sample_json='{"id":"p_1","credential":"tok_abc123","pairUrl":"http://127.0.0.1:3773/pair#token=tok_abc123","expiresAt":"2026-12-13T05:00:00Z"}'
assert_eq "tok_abc123" "$(t3t_json_string_field "$sample_json" credential)" "json credential"
assert_eq "http://127.0.0.1:3773/pair#token=tok_abc123" "$(t3t_json_string_field "$sample_json" pairUrl)" "json pairUrl"

# Exercise the pure-awk fallback by hiding jq and python3.
awk_only_bin="$TMP_DIR/awk-only"
mkdir -p "$awk_only_bin"
ln -s "$(command -v awk)" "$awk_only_bin/awk"
fallback_url="$(PATH="$awk_only_bin" t3t_json_string_field "$sample_json" pairUrl)"
assert_eq "http://127.0.0.1:3773/pair#token=tok_abc123" "$fallback_url" "json awk fallback"

# 7. Base URL formatting for IPv4, wildcard, IPv6.
assert_eq "http://127.0.0.1:3773" "$(t3t_base_url 127.0.0.1 3773)" "ipv4 base url"
assert_eq "http://127.0.0.1:3773" "$(t3t_base_url 0.0.0.0 3773)" "wildcard ipv4 base url"
assert_eq "http://[::1]:3773" "$(t3t_base_url :: 3773)" "wildcard ipv6 base url"
assert_eq "http://[::1]:3773" "$(t3t_base_url ::1 3773)" "ipv6 base url"
assert_eq 'a\"b\\c' "$(t3t_json_escape 'a"b\c')" "json escape"
escaped_json='{"val":"a\"b\\c"}'
awk_only_bin2="$TMP_DIR/awk-only-2"
mkdir -p "$awk_only_bin2"
ln -s "$(command -v awk)" "$awk_only_bin2/awk"
assert_eq 'a"b\c' "$(PATH="$awk_only_bin2" t3t_json_string_field "$escaped_json" val)" "awk single-pass escape decode"
assert_eq "t3code" "$(t3t_app_scheme_for_variant production)" "prod scheme"
assert_eq "t3code-preview" "$(t3t_app_scheme_for_variant preview)" "preview scheme"
assert_eq "t3code-dev" "$(t3t_app_scheme_for_variant development)" "dev scheme"

# 8. WebApp URL / port normalization.
assert_eq "http://127.0.0.1:5173" "$(t3t_resolve_webapp_url 5173)" "port to url"
assert_eq "http://localhost:3000/app" "$(t3t_resolve_webapp_url localhost:3000/app)" "localhost shorthand"
assert_eq "https://example.test/x" "$(t3t_resolve_webapp_url https://example.test/x)" "full https url"
if t3t_resolve_webapp_url "not-a-url" >/dev/null 2>&1; then
  printf 'ASSERTION FAILED: invalid webapp target should fail\n' >&2
  exit 1
fi
