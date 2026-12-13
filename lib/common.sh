#!/usr/bin/env bash
# Shared utilities, config boundary parser, and validators for t3-termux.
# Sourced by bin/t3-termux and lib/*.sh; do not execute directly.

# Default configuration values. Environment variables override config.env,
# and CLI flags override both.
t3t_defaults() {
  T3_TERMUX_CONFIG="${T3_TERMUX_CONFIG:-$HOME/.config/t3-termux/config.env}"
  T3_TERMUX_STATE_DIR="${T3_TERMUX_STATE_DIR:-$HOME/.local/state/t3-termux}"
  T3_TERMUX_DISTRO="${T3_TERMUX_DISTRO:-debian}"
  T3_TERMUX_USER="${T3_TERMUX_USER:-t3}"
  T3_TERMUX_HOST="${T3_TERMUX_HOST:-127.0.0.1}"
  T3_TERMUX_PORT="${T3_TERMUX_PORT:-3773}"
  T3_TERMUX_LAN="${T3_TERMUX_LAN:-false}"
  T3_TERMUX_ENV_NAME="${T3_TERMUX_ENV_NAME:-Termux Sandbox}"
  T3_TERMUX_T3_CHANNEL="${T3_TERMUX_T3_CHANNEL:-stable}"
  T3_TERMUX_T3_VERSION="${T3_TERMUX_T3_VERSION:-}"
  T3_TERMUX_APP_VARIANT="${T3_TERMUX_APP_VARIANT:-production}"
  T3_TERMUX_WAKE_LOCK="${T3_TERMUX_WAKE_LOCK:-true}"
  T3_TERMUX_BIND_STORAGE="${T3_TERMUX_BIND_STORAGE:-false}"
  T3_TERMUX_BIND_TERMUX_HOME="${T3_TERMUX_BIND_TERMUX_HOME:-false}"
  T3_TERMUX_EXTRA_BINDS="${T3_TERMUX_EXTRA_BINDS:-}"
  T3_TERMUX_WORKSPACE="${T3_TERMUX_WORKSPACE:-}"
  T3_TERMUX_INSTALL_URL="${T3_TERMUX_INSTALL_URL:-https://t3.codes/install.sh}"
  T3_TERMUX_BROWSER_ENABLED="${T3_TERMUX_BROWSER_ENABLED:-true}"
  T3_TERMUX_WEBAPP_TOOLS="${T3_TERMUX_WEBAPP_TOOLS:-true}"
}

t3t_log() {
  printf '[t3-termux] %s\n' "$*" >&2
}

t3t_warn() {
  printf '[t3-termux] warning: %s\n' "$*" >&2
}

t3t_die() {
  printf '[t3-termux] error: %s\n' "$*" >&2
  exit 1
}

t3t_is_bool() {
  case "$1" in
    true | false) return 0 ;;
    *) return 1 ;;
  esac
}

t3t_is_port() {
  case "$1" in
    '' | *[!0-9]*) return 1 ;;
  esac
  [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

t3t_has_control_chars() {
  case "$1" in
    *$'\n'* | *$'\r'*) return 0 ;;
  esac
  printf '%s' "$1" | LC_ALL=C grep -q '[[:cntrl:]]'
}

t3t_is_safe_name() {
  # POSIX portable lowercase distro/user token; rejects '.', '..', leading '-', and uppercase.
  [[ "$1" =~ ^[a-z0-9][a-z0-9_-]*$ ]]
}

t3t_is_safe_host() {
  case "$1" in
    '' | -* | *[!a-zA-Z0-9.:_-]*) return 1 ;;
    *) return 0 ;;
  esac
}

t3t_is_safe_https_url() {
  local u="$1"
  ! t3t_has_control_chars "$u" || return 1
  case "$u" in
    https://*[[:space:]]* | https://) return 1 ;;
    https://*) return 0 ;;
    *) return 1 ;;
  esac
}

t3t_is_safe_managed_dir() {
  local path="$1"
  [ -n "$path" ] || return 1
  ! t3t_has_control_chars "$path" || return 1
  case "$path" in
    /*) ;;
    *) return 1 ;;
  esac
  local norm="$path"
  while [ "${norm%/}" != "$norm" ] && [ "$norm" != "/" ]; do
    norm="${norm%/}"
  done
  case "$norm" in
    / | */.. | */../*) return 1 ;;
  esac
  if [ -n "${HOME:-}" ] && [ "$norm" = "${HOME%/}" ]; then
    return 1
  fi
  if [ -n "${PREFIX:-}" ] && [ "$norm" = "${PREFIX%/}" ]; then
    return 1
  fi
  return 0
}

t3t_is_positive_int() {
  [[ "$1" =~ ^[1-9][0-9]*$ ]]
}

t3t_is_valid_ttl() {
  [[ "$1" =~ ^[1-9][0-9]*[smhd]$ ]]
}

t3t_is_loopback_host() {
  local h="${1#[}"
  h="${h%]}"
  case "$h" in
    localhost | ::1 | 127.*)
      if [[ "$h" == 127.* ]]; then
        [[ "$h" =~ ^127\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]
      else
        return 0
      fi
      ;;
    *) return 1 ;;
  esac
}

t3t_is_loopback_url() {
  local url="$1"
  local rest="${url#http://}"
  if [ "$rest" = "$url" ]; then
    rest="${url#https://}"
    [ "$rest" != "$url" ] || return 1
  fi
  local authority="${rest%%/*}"
  authority="${authority%%\?*}"
  authority="${authority%%#*}"
  local host="$authority"
  if [[ "$authority" == \[*\]* ]]; then
    host="${authority%%]*}]"
  else
    host="${authority%%:*}"
  fi
  t3t_is_loopback_host "$host"
}

t3t_app_scheme_for_variant() {
  case "$1" in
    production) printf '%s' "t3code" ;;
    preview) printf '%s' "t3code-preview" ;;
    development) printf '%s' "t3code-dev" ;;
    *) return 1 ;;
  esac
}

t3t_android_package_for_variant() {
  case "$1" in
    production) printf '%s' "com.t3tools.t3code" ;;
    preview) printf '%s' "com.t3tools.t3code.preview" ;;
    development) printf '%s' "com.t3tools.t3code.dev" ;;
    *) return 1 ;;
  esac
}

# Parse a KEY=VALUE config file without executing it in the shell.
# Environment variables that were already set before load take precedence.
t3t_load_config() {
  local config_file="${1:-${T3_TERMUX_CONFIG:-$HOME/.config/t3-termux/config.env}}"
  local -A env_locked=()
  local allowed_keys=(
    T3_TERMUX_STATE_DIR
    T3_TERMUX_DISTRO
    T3_TERMUX_USER
    T3_TERMUX_HOST
    T3_TERMUX_PORT
    T3_TERMUX_LAN
    T3_TERMUX_ENV_NAME
    T3_TERMUX_T3_CHANNEL
    T3_TERMUX_T3_VERSION
    T3_TERMUX_APP_VARIANT
    T3_TERMUX_WAKE_LOCK
    T3_TERMUX_BIND_STORAGE
    T3_TERMUX_BIND_TERMUX_HOME
    T3_TERMUX_EXTRA_BINDS
    T3_TERMUX_WORKSPACE
    T3_TERMUX_INSTALL_URL
    T3_TERMUX_BROWSER_ENABLED
    T3_TERMUX_WEBAPP_TOOLS
  )
  local k
  for k in "${allowed_keys[@]}"; do
    if [ "${!k+set}" = "set" ]; then
      env_locked["$k"]=1
    fi
  done

  t3t_defaults
  T3_TERMUX_CONFIG="$config_file"

  if [ -f "$config_file" ]; then
    local line_no=0 line key val first_char last_char is_allowed
    while IFS= read -r line || [ -n "$line" ]; do
      line_no=$((line_no + 1))
      # Strip trailing carriage return from Windows-edited files.
      line="${line%$'\r'}"
      # Skip blank lines and comments.
      case "$line" in
        '' | [[:space:]]*\#* | \#*) continue ;;
      esac
      if [[ "$line" != *=* ]]; then
        t3t_die "invalid config line ${line_no} in ${config_file}: expected KEY=VALUE"
      fi
      key="${line%%=*}"
      val="${line#*=}"
      # Trim whitespace around key.
      key="${key#"${key%%[![:space:]]*}"}"
      key="${key%"${key##*[![:space:]]}"}"
      # Unwrap matching single or double quotes around value.
      if [ "${#val}" -ge 2 ]; then
        first_char="${val:0:1}"
        last_char="${val: -1}"
        if { [ "$first_char" = '"' ] && [ "$last_char" = '"' ]; } ||
          { [ "$first_char" = "'" ] && [ "$last_char" = "'" ]; }; then
          val="${val:1:${#val}-2}"
        fi
      fi

      is_allowed=0
      for k in "${allowed_keys[@]}"; do
        if [ "$k" = "$key" ]; then
          is_allowed=1
          break
        fi
      done
      if [ "$is_allowed" -ne 1 ]; then
        t3t_die "unknown config key '${key}' on line ${line_no} in ${config_file}"
      fi
      if [ -z "${env_locked[$key]:-}" ]; then
        printf -v "$key" '%s' "$val"
      fi
    done < "$config_file"
  fi

  if [ -z "$T3_TERMUX_WORKSPACE" ]; then
    T3_TERMUX_WORKSPACE="/home/${T3_TERMUX_USER}/workspace"
  fi
}

t3t_validate_config() {
  t3t_is_safe_managed_dir "$T3_TERMUX_STATE_DIR" ||
    t3t_die "invalid or unsafe T3_TERMUX_STATE_DIR: '${T3_TERMUX_STATE_DIR}'"
  ! t3t_has_control_chars "$T3_TERMUX_CONFIG" && [ -n "$T3_TERMUX_CONFIG" ] && [ "$T3_TERMUX_CONFIG" != "/" ] ||
    t3t_die "invalid T3_TERMUX_CONFIG: '${T3_TERMUX_CONFIG}'"
  t3t_is_safe_name "$T3_TERMUX_DISTRO" || t3t_die "invalid T3_TERMUX_DISTRO: '${T3_TERMUX_DISTRO}'"
  t3t_is_safe_name "$T3_TERMUX_USER" || t3t_die "invalid T3_TERMUX_USER: '${T3_TERMUX_USER}'"
  [ "$T3_TERMUX_USER" != "root" ] || t3t_die "T3_TERMUX_USER must be a non-root user"
  t3t_is_safe_host "$T3_TERMUX_HOST" || t3t_die "invalid T3_TERMUX_HOST: '${T3_TERMUX_HOST}'"
  t3t_is_port "$T3_TERMUX_PORT" || t3t_die "invalid T3_TERMUX_PORT: '${T3_TERMUX_PORT}' (expected 1-65535)"
  t3t_is_bool "$T3_TERMUX_LAN" || t3t_die "invalid T3_TERMUX_LAN: '${T3_TERMUX_LAN}' (expected true or false)"
  t3t_is_bool "$T3_TERMUX_WAKE_LOCK" || t3t_die "invalid T3_TERMUX_WAKE_LOCK: '${T3_TERMUX_WAKE_LOCK}' (expected true or false)"
  t3t_is_bool "$T3_TERMUX_BIND_STORAGE" || t3t_die "invalid T3_TERMUX_BIND_STORAGE: '${T3_TERMUX_BIND_STORAGE}' (expected true or false)"
  t3t_is_bool "$T3_TERMUX_BIND_TERMUX_HOME" || t3t_die "invalid T3_TERMUX_BIND_TERMUX_HOME: '${T3_TERMUX_BIND_TERMUX_HOME}' (expected true or false)"
  t3t_is_bool "$T3_TERMUX_BROWSER_ENABLED" || t3t_die "invalid T3_TERMUX_BROWSER_ENABLED: '${T3_TERMUX_BROWSER_ENABLED}' (expected true or false)"
  t3t_is_bool "$T3_TERMUX_WEBAPP_TOOLS" || t3t_die "invalid T3_TERMUX_WEBAPP_TOOLS: '${T3_TERMUX_WEBAPP_TOOLS}' (expected true or false)"
  ! t3t_has_control_chars "$T3_TERMUX_ENV_NAME" ||
    t3t_die "T3_TERMUX_ENV_NAME must not contain control characters"
  case "$T3_TERMUX_ENV_NAME" in
    *'"'* | *'\') t3t_die "T3_TERMUX_ENV_NAME must not contain double quotes or a trailing backslash" ;;
  esac
  if [ -n "$T3_TERMUX_T3_VERSION" ]; then
    [[ "$T3_TERMUX_T3_VERSION" =~ ^[A-Za-z0-9._+-]+$ ]] ||
      t3t_die "invalid T3_TERMUX_T3_VERSION: '${T3_TERMUX_T3_VERSION}'"
  fi
  t3t_is_safe_https_url "$T3_TERMUX_INSTALL_URL" ||
    t3t_die "invalid T3_TERMUX_INSTALL_URL: '${T3_TERMUX_INSTALL_URL}' (must be an https:// URL with no whitespace)"
  case "$T3_TERMUX_T3_CHANNEL" in
    stable | nightly | preview) ;;
    *) t3t_die "invalid T3_TERMUX_T3_CHANNEL: '${T3_TERMUX_T3_CHANNEL}' (expected stable, nightly, or preview)" ;;
  esac
  t3t_app_scheme_for_variant "$T3_TERMUX_APP_VARIANT" >/dev/null ||
    t3t_die "invalid T3_TERMUX_APP_VARIANT: '${T3_TERMUX_APP_VARIANT}' (expected production, preview, or development)"
  ! t3t_has_control_chars "$T3_TERMUX_WORKSPACE" ||
    t3t_die "T3_TERMUX_WORKSPACE must not contain control characters"
  case "$T3_TERMUX_WORKSPACE" in
    /*) ;;
    *) t3t_die "T3_TERMUX_WORKSPACE must be an absolute sandbox path: '${T3_TERMUX_WORKSPACE}'" ;;
  esac
  case "$T3_TERMUX_WORKSPACE" in
    */.. | */../*) t3t_die "T3_TERMUX_WORKSPACE must not contain '..' segments: '${T3_TERMUX_WORKSPACE}'" ;;
  esac
  if [ -n "$T3_TERMUX_EXTRA_BINDS" ]; then
    ! t3t_has_control_chars "$T3_TERMUX_EXTRA_BINDS" ||
      t3t_die "T3_TERMUX_EXTRA_BINDS must not contain control characters"
    local -a bind_entries=()
    local entry host_path guest_path
    IFS=',' read -r -a bind_entries <<< "$T3_TERMUX_EXTRA_BINDS"
    for entry in "${bind_entries[@]}"; do
      [ -n "$entry" ] || continue
      case "$entry" in
        *[[:space:]]*) t3t_die "invalid T3_TERMUX_EXTRA_BINDS entry '${entry}': whitespace is not allowed" ;;
      esac
      if [[ "$entry" != *:* ]]; then
        t3t_die "invalid T3_TERMUX_EXTRA_BINDS entry '${entry}': expected host_path:guest_path"
      fi
      host_path="${entry%%:*}"
      guest_path="${entry#*:}"
      if [[ "$guest_path" == *:* ]]; then
        t3t_die "invalid T3_TERMUX_EXTRA_BINDS entry '${entry}': too many colons"
      fi
      case "$host_path:$guest_path" in
        /*:/*) ;;
        *) t3t_die "invalid T3_TERMUX_EXTRA_BINDS entry '${entry}': both paths must be absolute" ;;
      esac
    done
  fi
}

t3t_write_file_atomic() {
  local target="$1"
  local content="$2"
  local mode="${3:-0644}"
  local dir_mode="${4:-0700}"
  local dir tmp
  dir="$(dirname -- "$target")"
  mkdir -p "$dir"
  chmod "$dir_mode" "$dir" 2>/dev/null || true
  tmp="$(mktemp "${dir}/.tmp.XXXXXX")"
  if ! printf '%s' "$content" > "$tmp" || ! chmod "$mode" "$tmp" || ! mv -f "$tmp" "$target"; then
    rm -f "$tmp"
    return 1
  fi
}

t3t_save_config() {
  local config_file="${1:-$T3_TERMUX_CONFIG}"
  local body
  body="$(cat <<EOF
# t3-termux configuration (KEY=VALUE, no shell expansion)
T3_TERMUX_STATE_DIR=${T3_TERMUX_STATE_DIR}
T3_TERMUX_DISTRO=${T3_TERMUX_DISTRO}
T3_TERMUX_USER=${T3_TERMUX_USER}
T3_TERMUX_HOST=${T3_TERMUX_HOST}
T3_TERMUX_PORT=${T3_TERMUX_PORT}
T3_TERMUX_LAN=${T3_TERMUX_LAN}
T3_TERMUX_ENV_NAME="${T3_TERMUX_ENV_NAME}"
T3_TERMUX_T3_CHANNEL=${T3_TERMUX_T3_CHANNEL}
T3_TERMUX_T3_VERSION=${T3_TERMUX_T3_VERSION}
T3_TERMUX_APP_VARIANT=${T3_TERMUX_APP_VARIANT}
T3_TERMUX_WAKE_LOCK=${T3_TERMUX_WAKE_LOCK}
T3_TERMUX_BIND_STORAGE=${T3_TERMUX_BIND_STORAGE}
T3_TERMUX_BIND_TERMUX_HOME=${T3_TERMUX_BIND_TERMUX_HOME}
T3_TERMUX_EXTRA_BINDS=${T3_TERMUX_EXTRA_BINDS}
T3_TERMUX_WORKSPACE=${T3_TERMUX_WORKSPACE}
T3_TERMUX_BROWSER_ENABLED=${T3_TERMUX_BROWSER_ENABLED}
T3_TERMUX_WEBAPP_TOOLS=${T3_TERMUX_WEBAPP_TOOLS}
EOF
)"
  t3t_write_file_atomic "$config_file" "${body}"$'\n' 0600
}

# RFC 3986 percent-encoding in pure bash (no python/jq dependency on fresh Termux).
t3t_urlencode() {
  local raw="$1"
  local LC_ALL=C
  local i len ch hex out=""
  len="${#raw}"
  for ((i = 0; i < len; i++)); do
    ch="${raw:i:1}"
    case "$ch" in
      [a-zA-Z0-9.~_-]) out+="$ch" ;;
      *)
        printf -v hex '%%%02X' "'$ch"
        out+="$hex"
        ;;
    esac
  done
  printf '%s' "$out"
}

t3t_shell_quote() {
  local value="$1"
  printf "'%s'" "${value//\'/\'\\\'\'}"
}

# Extract a top-level JSON string value without requiring jq or python3.
# Works for flat JSON fields like credential, pairUrl, expiresAt, environmentId, label.
t3t_json_string_field() {
  local json="$1"
  local key="$2"
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$json" | jq -r --arg k "$key" '.[$k] // empty' 2>/dev/null
    return 0
  fi
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); v=d.get(sys.argv[1]); print(v if isinstance(v,str) else "", end="")' "$key" <<<"$json" 2>/dev/null
    return 0
  fi
  # Pure awk fallback that tracks brace depth and matches top-level keys only.
  printf '%s' "$json" | awk -v target="$key" '
    BEGIN {
      RS = "\0"
    }
    {
      s = $0
      n = length(s)
      depth = 0
      i = 1
      while (i <= n) {
        c = substr(s, i, 1)
        if (c == "{" || c == "[") {
          depth++
          i++
          continue
        }
        if (c == "}" || c == "]") {
          depth--
          i++
          continue
        }
        if (c == "\"") {
          # Parse JSON string literal.
          i++
          str = ""
          while (i <= n) {
            ch = substr(s, i, 1)
            if (ch == "\\" && i < n) {
              i++
              nxt = substr(s, i, 1)
              if (nxt == "\"" || nxt == "\\" || nxt == "/") str = str nxt
              else if (nxt == "n") str = str "\n"
              else if (nxt == "r") str = str "\r"
              else if (nxt == "t") str = str "\t"
              else str = str "\\" nxt
              i++
            } else if (ch == "\"") {
              i++
              break
            } else {
              str = str ch
              i++
            }
          }
          # Look ahead past whitespace to see if this string is an object key.
          j = i
          while (j <= n && substr(s, j, 1) ~ /[ \t\r\n]/) j++
          if (depth == 1 && substr(s, j, 1) == ":") {
            k = j + 1
            while (k <= n && substr(s, k, 1) ~ /[ \t\r\n]/) k++
            if (str == target && substr(s, k, 1) == "\"") {
              k++
              val = ""
              while (k <= n) {
                vc = substr(s, k, 1)
                if (vc == "\\" && k < n) {
                  k++
                  vn = substr(s, k, 1)
                  if (vn == "\"" || vn == "\\" || vn == "/") val = val vn
                  else if (vn == "n") val = val "\n"
                  else if (vn == "r") val = val "\r"
                  else if (vn == "t") val = val "\t"
                  else val = val "\\" vn
                  k++
                } else if (vc == "\"") {
                  break
                } else {
                  val = val vc
                  k++
                }
              }
              printf "%s", val
              exit 0
            }
          }
          continue
        }
        i++
      }
    }
  '
}

t3t_json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf '%s' "$s"
}

t3t_base_url() {
  local host="${1:-$T3_TERMUX_HOST}"
  local port="${2:-$T3_TERMUX_PORT}"
  case "$host" in
    0.0.0.0) host="127.0.0.1" ;;
    :: | '[::]') host="::1" ;;
  esac
  case "$host" in
    *:*)
      host="${host#[}"
      host="${host%]}"
      printf 'http://[%s]:%s' "$host" "$port"
      ;;
    *) printf 'http://%s:%s' "$host" "$port" ;;
  esac
}

# Normalize a port number or URL into an HTTP(S) URL for WebApp open/test commands.
t3t_resolve_webapp_url() {
  local target="$1"
  [ -n "$target" ] || return 1
  ! t3t_has_control_chars "$target" || return 1
  case "$target" in
    *[[:space:]]*) return 1 ;;
  esac
  if t3t_is_port "$target"; then
    printf 'http://127.0.0.1:%s' "$target"
    return 0
  fi
  case "$target" in
    http://?*)
      printf '%s' "$target"
      return 0
      ;;
    https://?*)
      printf '%s' "$target"
      return 0
      ;;
    localhost:* | '[::1]':*)
      printf 'http://%s' "$target"
      return 0
      ;;
    *)
      if [[ "$target" =~ ^127\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}:[0-9]{1,5}(/.*)?$ ]]; then
        printf 'http://%s' "$target"
        return 0
      fi
      return 1
      ;;
  esac
}
