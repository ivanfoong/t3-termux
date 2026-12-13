#!/usr/bin/env bash
# Security regression tests covering all findings from the security audit.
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

TMP_DIR="$(mktemp -d)"
BG_PIDS=()
cleanup() {
  for p in "${BG_PIDS[@]:-}"; do
    kill "$p" 2>/dev/null || true
  done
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

assert_fails() {
  local label="$1"
  shift
  if ( "$@" ) >/dev/null 2>&1; then
    printf 'ASSERTION FAILED (%s): command unexpectedly succeeded\n' "$label" >&2
    exit 1
  fi
}

# 1. install.sh escapes single quotes in INSTALL_DIR and refuses HOME, /, and symlinks.
pwn_marker="$TMP_DIR/pwned"
evil_dir="${TMP_DIR}/dir';touch ${pwn_marker};'"
bin_dir="$TMP_DIR/inst-bin"
T3_TERMUX_INSTALL_DIR="$evil_dir" T3_TERMUX_BIN_DIR="$bin_dir" bash "$ROOT_DIR/install.sh" >/dev/null 2>&1
ver="$("$bin_dir/t3-termux" version)"
assert_eq "t3-termux 0.1.0" "$ver" "quoted launcher runs safely"
[ ! -e "$pwn_marker" ] || { printf 'ASSERTION FAILED: launcher executed injected command\n' >&2; exit 1; }

assert_fails "install refuses HOME" env HOME="$TMP_DIR/home" T3_TERMUX_INSTALL_DIR="$TMP_DIR/home" T3_TERMUX_BIN_DIR="$bin_dir" bash "$ROOT_DIR/install.sh"
assert_fails "install refuses /" env T3_TERMUX_INSTALL_DIR="/" T3_TERMUX_BIN_DIR="$bin_dir" bash "$ROOT_DIR/install.sh"
ln -s "$TMP_DIR/real-target" "$TMP_DIR/sym-install"
assert_fails "install refuses symlink target" env T3_TERMUX_INSTALL_DIR="$TMP_DIR/sym-install" T3_TERMUX_BIN_DIR="$bin_dir" bash "$ROOT_DIR/install.sh"

# Standalone install.sh (outside repo checkout) rejects bad REPO / REF.
cp "$ROOT_DIR/install.sh" "$TMP_DIR/standalone-install.sh"
assert_fails "install rejects bad REPO" env T3_TERMUX_INSTALL_DIR="$TMP_DIR/s1" T3_TERMUX_BIN_DIR="$bin_dir" T3_TERMUX_REPO="bad/repo/extra" bash "$TMP_DIR/standalone-install.sh"
assert_fails "install rejects REF with .." env T3_TERMUX_INSTALL_DIR="$TMP_DIR/s2" T3_TERMUX_BIN_DIR="$bin_dir" T3_TERMUX_REF="../evil" bash "$TMP_DIR/standalone-install.sh"

# 2. T3_TERMUX_INSTALL_URL requires https:// with no whitespace.
assert_fails "install url rejects http" bash -c "source '$ROOT_DIR/lib/common.sh'; T3_TERMUX_INSTALL_URL='http://evil.test/x'; t3t_load_config '$TMP_DIR/none'; t3t_validate_config"
assert_fails "install url rejects file" bash -c "source '$ROOT_DIR/lib/common.sh'; T3_TERMUX_INSTALL_URL='file:///etc/passwd'; t3t_load_config '$TMP_DIR/none'; t3t_validate_config"
assert_fails "install url rejects space" bash -c "source '$ROOT_DIR/lib/common.sh'; T3_TERMUX_INSTALL_URL='https://t3.codes/install.sh extra'; t3t_load_config '$TMP_DIR/none'; t3t_validate_config"

# 3. T3_TERMUX_STATE_DIR validation blocks HOME, /, .., and symlink purge.
assert_fails "state dir rejects HOME" bash -c "export HOME='$TMP_DIR/h'; source '$ROOT_DIR/lib/common.sh'; T3_TERMUX_STATE_DIR='$TMP_DIR/h'; t3t_load_config '$TMP_DIR/none'; t3t_validate_config"
assert_fails "state dir rejects /" bash -c "source '$ROOT_DIR/lib/common.sh'; T3_TERMUX_STATE_DIR='/'; t3t_load_config '$TMP_DIR/none'; t3t_validate_config"
assert_fails "state dir rejects .." bash -c "source '$ROOT_DIR/lib/common.sh'; T3_TERMUX_STATE_DIR='/tmp/a/../b'; t3t_load_config '$TMP_DIR/none'; t3t_validate_config"

# 4. Name, host, extra binds (no globbing), env name, and webapp URL hardening.
for bad_name in "." ".." ".hidden" "-dash" "Debian" "a/b"; do
  assert_fails "safe_name rejects ${bad_name}" t3t_is_safe_name "$bad_name"
done
t3t_is_safe_name "debian"
t3t_is_safe_name "t3_user-1"

assert_fails "safe_host rejects leading dash" t3t_is_safe_host "--lan"
t3t_is_safe_host "127.0.0.1"
t3t_is_safe_host "::1"

assert_fails "extra binds rejects >1 colon" bash -c "source '$ROOT_DIR/lib/common.sh'; T3_TERMUX_EXTRA_BINDS='/a:/b:/c'; t3t_load_config '$TMP_DIR/none'; t3t_validate_config"
assert_fails "extra binds rejects whitespace" bash -c "source '$ROOT_DIR/lib/common.sh'; T3_TERMUX_EXTRA_BINDS='/a b:/mnt/a'; t3t_load_config '$TMP_DIR/none'; t3t_validate_config"

# Ensure glob in EXTRA_BINDS is NOT expanded.
mkdir -p "$TMP_DIR/globtest/a" "$TMP_DIR/globtest/b"
(
  unset T3_TERMUX_EXTRA_BINDS
  T3_TERMUX_STATE_DIR="$TMP_DIR/state-glob"
  T3_TERMUX_EXTRA_BINDS="${TMP_DIR}/globtest/*:/mnt/g"
  t3t_load_config "$TMP_DIR/none"
  t3t_validate_config
  t3t_sandbox_prepare_binds
  assert_eq "${TMP_DIR}/globtest/*:/mnt/g" "${T3T_BIND_ARGS[-1]}" "extra binds does not glob-expand"
)

assert_fails "env name rejects newline" bash -c "source '$ROOT_DIR/lib/common.sh'; T3_TERMUX_ENV_NAME=\$'a\nb'; t3t_load_config '$TMP_DIR/none'; t3t_validate_config"
assert_fails "env name rejects double quote" bash -c "source '$ROOT_DIR/lib/common.sh'; T3_TERMUX_ENV_NAME='a\"b'; t3t_load_config '$TMP_DIR/none'; t3t_validate_config"
assert_fails "env name rejects trailing backslash" bash -c "source '$ROOT_DIR/lib/common.sh'; T3_TERMUX_ENV_NAME='abc\\'; t3t_load_config '$TMP_DIR/none'; t3t_validate_config"

assert_fails "webapp url rejects 127.evil.example" t3t_resolve_webapp_url "127.evil.example:80"
assert_fails "webapp url rejects file://" t3t_resolve_webapp_url "file:///etc/passwd"
assert_fails "webapp url rejects space" t3t_resolve_webapp_url "http://127.0.0.1:3000/a b"
assert_eq "http://127.0.0.1:5173/app" "$(t3t_resolve_webapp_url "127.0.0.1:5173/app")" "valid 127.0.0.1 shorthand"

# 5. Pure awk JSON fallback only matches top-level keys (ignores nested keys).
awk_only_bin="$TMP_DIR/awk-only"
mkdir -p "$awk_only_bin"
ln -s "$(command -v awk)" "$awk_only_bin/awk"
nested_json='{"meta":{"credential":"evil","inner":{"credential":"worse"}},"credential":"real_top"}'
top_val="$(PATH="$awk_only_bin" t3t_json_string_field "$nested_json" credential)"
assert_eq "real_top" "$top_val" "awk json fallback ignores nested key"

# 6. Recycled PID protection + server.meta validation + symlinked log refusal.
export T3_TERMUX_STATE_DIR="$TMP_DIR/sec-state"
export T3_TERMUX_CONFIG="$TMP_DIR/sec-config.env"
export T3_TERMUX_PROOT_ROOTFS_BASE="$TMP_DIR/sec-rootfs"
mkdir -p "$T3_TERMUX_STATE_DIR" "$T3_TERMUX_PROOT_ROOTFS_BASE/debian/etc"
printf 'ID=debian\n' > "$T3_TERMUX_PROOT_ROOTFS_BASE/debian/etc/os-release"
t3t_load_config "$T3_TERMUX_CONFIG"
t3t_validate_config

sleep 60 &
innocent_pid=$!
BG_PIDS+=("$innocent_pid")
printf '%s\n' "$innocent_pid" > "$(t3t_pid_file)"
cat > "$(t3t_meta_file)" <<EOF
PID=${innocent_pid}
START_TIME=1
HOST=--evil
PORT=99999
LAN=true,"inject":1
EOF
# Meta readers reject tampered values and fall back to safe defaults.
assert_eq "127.0.0.1" "$(t3t_read_meta_host)" "tampered meta host falls back"
assert_eq "3773" "$(t3t_read_meta_port)" "tampered meta port falls back"
assert_eq "false" "$(t3t_read_meta_lan)" "tampered meta lan falls back"

# Reconcile detects mismatched START_TIME and cleans state without killing innocent_pid.
assert_fails "recycled pid rejected" t3t_reconcile_running_pid
kill -0 "$innocent_pid" 2>/dev/null || { printf 'ASSERTION FAILED: innocent process was killed\n' >&2; exit 1; }
t3t_lifecycle_stop >/dev/null 2>&1
kill -0 "$innocent_pid" 2>/dev/null || { printf 'ASSERTION FAILED: stop killed innocent process\n' >&2; exit 1; }

# Symlinked server.log is refused by start.
ln -s "$TMP_DIR/victim" "$(t3t_log_file)"
assert_fails "start refuses symlinked server.log" t3t_lifecycle_start
[ ! -e "$TMP_DIR/victim" ] || { printf 'ASSERTION FAILED: symlinked log target was created\n' >&2; exit 1; }
rm -f "$(t3t_log_file)"

# 7. Pinned android intent must NOT fall back to unpinned am start or termux-open-url.
INTENT_BIN="$TMP_DIR/intent-bin"
INTENT_LOG="$TMP_DIR/intent.log"
mkdir -p "$INTENT_BIN"
cat > "$INTENT_BIN/am" <<EOF
#!/usr/bin/env bash
printf 'am %s\n' "\$*" >> "$INTENT_LOG"
exit 1
EOF
cat > "$INTENT_BIN/termux-open-url" <<EOF
#!/usr/bin/env bash
printf 'open-url %s\n' "\$*" >> "$INTENT_LOG"
exit 0
EOF
chmod +x "$INTENT_BIN/am" "$INTENT_BIN/termux-open-url"
(
  export PATH="$INTENT_BIN:$PATH"
  assert_fails "pinned intent does not fallback" t3t_open_android_url "t3code://connections/new?mode=direct" "com.t3tools.t3code"
  line_count="$(wc -l < "$INTENT_LOG")"
  assert_eq "1" "$line_count" "only pinned am start attempted"
)

# 8. CLI flag validators (--lines, --ttl, --label, browser test remote guard).
assert_fails "logs rejects +1" t3t_lifecycle_logs -n "+1"
assert_fails "pair rejects bad ttl" t3t_cmd_pair --ttl "99999"
assert_fails "pair rejects control char label" t3t_cmd_pair --label $'bad\nlabel'
assert_fails "browser test refuses remote URL without --allow-remote" t3t_cmd_browser test "https://example.com"
