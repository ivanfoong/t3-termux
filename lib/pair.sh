#!/usr/bin/env bash
# Pairing with T3 Code Android mobile and optional T3 Connect remote setup.
# Requires lib/common.sh, lib/sandbox.sh, and lib/lifecycle.sh.

t3t_open_android_url() {
  local url="$1"
  local android_pkg="${2:-}"
  if command -v am >/dev/null 2>&1; then
    if [ -n "$android_pkg" ]; then
      if am start -a android.intent.action.VIEW -d "$url" -p "$android_pkg" >/dev/null 2>&1; then
        return 0
      fi
    fi
    if am start -a android.intent.action.VIEW -d "$url" >/dev/null 2>&1; then
      return 0
    fi
  fi
  if command -v termux-open-url >/dev/null 2>&1; then
    if termux-open-url "$url" >/dev/null 2>&1; then
      return 0
    fi
  fi
  return 1
}

t3t_copy_clipboard() {
  local text="$1"
  if command -v termux-clipboard-set >/dev/null 2>&1; then
    printf '%s' "$text" | termux-clipboard-set >/dev/null 2>&1 && return 0
  fi
  if [ -t 1 ] && command -v base64 >/dev/null 2>&1; then
    local b64
    b64="$(printf '%s' "$text" | base64 | tr -d '\r\n')"
    if [ -n "$b64" ]; then
      printf '\033]52;c;%s\a' "$b64"
      return 0
    fi
  fi
  return 1
}

t3t_pair_build_app_link() {
  local pair_url="$1"
  local variant="${2:-$T3_TERMUX_APP_VARIANT}"
  local scheme
  scheme="$(t3t_app_scheme_for_variant "$variant")" ||
    t3t_die "invalid app variant '${variant}' (expected production, preview, or development)"
  # T3 Code Android routes Add Environment at `connections/new` (not `pair`, which is desktop-only).
  # Store builds intentionally ignore `pairingUrl` query params for security, so only dev builds include it.
  if [ "$variant" = "development" ]; then
    local encoded
    encoded="$(t3t_urlencode "$pair_url")"
    printf '%s://connections/new?mode=direct&pairingUrl=%s' "$scheme" "$encoded"
  else
    printf '%s://connections/new?mode=direct' "$scheme"
  fi
}

t3t_cmd_pair() {
  local ttl="10m"
  local label="T3 Android (Termux)"
  local variant="$T3_TERMUX_APP_VARIANT"
  local override_host=""
  local auto_open="true"
  local json_mode="false"

  while [ $# -gt 0 ]; do
    case "$1" in
      --ttl) shift; [ $# -gt 0 ] || t3t_die "--ttl requires a value"; ttl="$1"; shift ;;
      --label) shift; [ $# -gt 0 ] || t3t_die "--label requires a value"; label="$1"; shift ;;
      --variant) shift; [ $# -gt 0 ] || t3t_die "--variant requires a value"; variant="$1"; shift ;;
      --host) shift; [ $# -gt 0 ] || t3t_die "--host requires a value"; override_host="$1"; shift ;;
      --no-open) auto_open="false"; shift ;;
      --json) json_mode="true"; auto_open="false"; shift ;;
      *) t3t_die "unknown pair option: $1" ;;
    esac
  done

  local android_pkg
  android_pkg="$(t3t_android_package_for_variant "$variant")" ||
    t3t_die "invalid --variant '${variant}' (expected production, preview, or development)"

  t3t_sandbox_is_installed || t3t_die "sandbox '${T3_TERMUX_DISTRO}' is not installed. Run 't3-termux setup' first."

  local host="$T3_TERMUX_HOST"
  local port="$T3_TERMUX_PORT"
  if t3t_reconcile_running_pid >/dev/null 2>&1; then
    host="$(t3t_read_meta_field HOST || printf '%s' "$T3_TERMUX_HOST")"
    port="$(t3t_read_meta_field PORT || printf '%s' "$T3_TERMUX_PORT")"
  fi

  local probe_base_url
  probe_base_url="$(t3t_base_url "$host" "$port")"

  if ! t3t_sandbox_probe_health "$host" "$port" >/dev/null 2>&1; then
    t3t_die "no healthy T3 Code server at ${probe_base_url}. Run 't3-termux start' first."
  fi

  local base_url="$probe_base_url"
  if [ -n "$override_host" ]; then
    t3t_is_safe_host "$override_host" || t3t_die "invalid --host '${override_host}'"
    base_url="$(t3t_base_url "$override_host" "$port")"
  fi

  local issued_json
  issued_json="$(t3t_sandbox_exec_user '
    t3 auth pairing create --base-url "$1" --ttl "$2" --label "$3" --json
  ' "$base_url" "$ttl" "$label")"

  local token pair_url expires_at app_link
  token="$(t3t_json_string_field "$issued_json" credential)"
  pair_url="$(t3t_json_string_field "$issued_json" pairUrl)"
  expires_at="$(t3t_json_string_field "$issued_json" expiresAt)"

  [ -n "$token" ] || t3t_die "failed to parse pairing token from t3 auth pairing create"
  if [ -z "$pair_url" ]; then
    pair_url="${base_url}/pair#token=${token}"
  fi
  app_link="$(t3t_pair_build_app_link "$pair_url" "$variant")"

  if [ "$json_mode" = "true" ]; then
    printf '{"host":"%s","token":"%s","pairUrl":"%s","appLink":"%s","expiresAt":"%s","variant":"%s"}\n' \
      "$(t3t_json_escape "$base_url")" "$(t3t_json_escape "$token")" \
      "$(t3t_json_escape "$pair_url")" "$(t3t_json_escape "$app_link")" \
      "$(t3t_json_escape "$expires_at")" "$(t3t_json_escape "$variant")"
    return 0
  fi

  local copied="false"
  if t3t_copy_clipboard "$pair_url"; then
    copied="true"
  fi

  local opened="false"
  if [ "$auto_open" = "true" ]; then
    if t3t_open_android_url "$app_link" "$android_pkg"; then
      opened="true"
    fi
  fi

  if [ "$opened" = "true" ]; then
    t3t_log "Opened Add environment in T3 Code Android (${android_pkg})."
  fi
  if [ "$copied" = "true" ]; then
    t3t_log "Copied Pairing URL to clipboard. Paste it into the Address field (fills Address and Code), then tap the checkmark."
  else
    t3t_log "Copy the Pairing URL below and paste it into the Address field in T3 Code Android (fills Address and Code), then tap the checkmark."
  fi

  printf '\n'
  printf 'Address:      %s\n' "$base_url"
  printf 'Code:         %s\n' "$token"
  printf 'Pairing URL:  %s\n' "$pair_url"
  printf 'App link:     %s\n' "$app_link"
  if [ -n "$expires_at" ]; then
    printf 'Expires:      %s\n' "$expires_at"
  fi
  printf '\n'
}

t3t_cmd_connect() {
  t3t_sandbox_is_installed || t3t_die "sandbox '${T3_TERMUX_DISTRO}' is not installed. Run 't3-termux setup' first."
  t3t_sandbox_exec_user 'exec t3 connect "$@"' "$@"
}
