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

t3t_pair_build_app_link() {
  local pair_url="$1"
  local variant="${2:-$T3_TERMUX_APP_VARIANT}"
  local scheme encoded
  scheme="$(t3t_app_scheme_for_variant "$variant")" ||
    t3t_die "invalid app variant '${variant}' (expected production, preview, or development)"
  encoded="$(t3t_urlencode "$pair_url")"
  printf '%s://pair?pairingUrl=%s' "$scheme" "$encoded"
}

t3t_cmd_pair() {
  local ttl="10m"
  local label="T3 Android (Termux)"
  local variant="$T3_TERMUX_APP_VARIANT"
  local auto_open="true"
  local json_mode="false"

  while [ $# -gt 0 ]; do
    case "$1" in
      --ttl) shift; [ $# -gt 0 ] || t3t_die "--ttl requires a value"; ttl="$1"; shift ;;
      --label) shift; [ $# -gt 0 ] || t3t_die "--label requires a value"; label="$1"; shift ;;
      --variant) shift; [ $# -gt 0 ] || t3t_die "--variant requires a value"; variant="$1"; shift ;;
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

  local base_url
  base_url="$(t3t_base_url "$host" "$port")"

  if ! t3t_sandbox_probe_health "$host" "$port" >/dev/null 2>&1; then
    t3t_die "no healthy T3 Code server at ${base_url}. Run 't3-termux start' first."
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

  local opened="false"
  if [ "$auto_open" = "true" ]; then
    if t3t_open_android_url "$app_link" "$android_pkg"; then
      opened="true"
    fi
  fi

  if [ "$opened" = "true" ]; then
    t3t_log "Opened T3 Code Android (${android_pkg}) to complete pairing."
  else
    t3t_log "Copy the App link or enter Host and Token manually in T3 Code Android."
  fi

  printf '\n'
  printf 'Host:         %s\n' "$base_url"
  printf 'Token:        %s\n' "$token"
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
