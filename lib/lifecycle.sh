#!/usr/bin/env bash
# Server lifecycle, wake-lock ownership, runit (termux-services), and Termux:Boot management.
# Requires lib/common.sh and lib/sandbox.sh to be sourced first.

t3t_pid_file() { printf '%s/server.pid' "$T3_TERMUX_STATE_DIR"; }
t3t_meta_file() { printf '%s/server.meta' "$T3_TERMUX_STATE_DIR"; }
t3t_log_file() { printf '%s/server.log' "$T3_TERMUX_STATE_DIR"; }
t3t_wakelock_marker() { printf '%s/wakelock.owned' "$T3_TERMUX_STATE_DIR"; }

t3t_pid_alive() {
  local pid="$1"
  case "$pid" in
    '' | *[!0-9]*) return 1 ;;
  esac
  kill -0 "$pid" 2>/dev/null
}

t3t_acquire_wakelock() {
  [ "$T3_TERMUX_WAKE_LOCK" = "true" ] || return 0
  if command -v termux-wake-lock >/dev/null 2>&1; then
    if termux-wake-lock >/dev/null 2>&1; then
      t3t_write_file_atomic "$(t3t_wakelock_marker)" "1"$'\n' 0600
    fi
  fi
}

t3t_release_wakelock() {
  local marker
  marker="$(t3t_wakelock_marker)"
  if [ -f "$marker" ]; then
    if command -v termux-wake-unlock >/dev/null 2>&1; then
      termux-wake-unlock >/dev/null 2>&1 || true
    fi
    rm -f "$marker"
  fi
}

t3t_read_pid() {
  local pid_file
  pid_file="$(t3t_pid_file)"
  [ -f "$pid_file" ] || return 1
  local pid
  pid="$(tr -dc '0-9' < "$pid_file" 2>/dev/null || true)"
  [ -n "$pid" ] || return 1
  printf '%s' "$pid"
}

t3t_read_meta_field() {
  local key="$1"
  local meta_file
  meta_file="$(t3t_meta_file)"
  [ -f "$meta_file" ] || return 1
  awk -F= -v k="$key" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$meta_file"
}

t3t_pid_start_time() {
  local pid="$1"
  [ -r "/proc/${pid}/stat" ] || return 1
  # Field 22 of /proc/<pid>/stat is starttime in clock ticks (after the closing ')' of comm).
  awk '{ sub(/^[^)]*\) /, ""); print $20 }' "/proc/${pid}/stat" 2>/dev/null
}

t3t_read_meta_host() {
  local val
  val="$(t3t_read_meta_field HOST 2>/dev/null || true)"
  if [ -n "$val" ] && t3t_is_safe_host "$val"; then
    printf '%s' "$val"
  else
    printf '%s' "$T3_TERMUX_HOST"
  fi
}

t3t_read_meta_port() {
  local val
  val="$(t3t_read_meta_field PORT 2>/dev/null || true)"
  if [ -n "$val" ] && t3t_is_port "$val"; then
    printf '%s' "$val"
  else
    printf '%s' "$T3_TERMUX_PORT"
  fi
}

t3t_read_meta_lan() {
  local val
  val="$(t3t_read_meta_field LAN 2>/dev/null || true)"
  if [ -n "$val" ] && t3t_is_bool "$val"; then
    printf '%s' "$val"
  else
    printf '%s' "$T3_TERMUX_LAN"
  fi
}

# Reconcile stale PID/meta files left by crashes or Android process kills.
# Verifies /proc/<pid>/stat start time when recorded to guard against PID recycling.
# Prints live PID and returns 0 if running; cleans up stale state and returns 1 otherwise.
t3t_reconcile_running_pid() {
  local pid_file meta_file pid recorded_start actual_start
  pid_file="$(t3t_pid_file)"
  meta_file="$(t3t_meta_file)"
  if ! pid="$(t3t_read_pid)"; then
    rm -f "$pid_file" "$meta_file"
    return 1
  fi
  if t3t_pid_alive "$pid"; then
    recorded_start="$(t3t_read_meta_field START_TIME 2>/dev/null || true)"
    if [ -n "$recorded_start" ]; then
      actual_start="$(t3t_pid_start_time "$pid" 2>/dev/null || true)"
      if [ -n "$actual_start" ] && [ "$actual_start" != "$recorded_start" ]; then
        t3t_warn "Stale PID ${pid} was recycled by another process; cleaning PID state without signaling."
        rm -f "$pid_file" "$meta_file"
        t3t_release_wakelock
        return 1
      fi
    fi
    printf '%s' "$pid"
    return 0
  fi
  rm -f "$pid_file" "$meta_file"
  t3t_release_wakelock
  return 1
}

t3t_serve_args() {
  local host="$1"
  local port="$2"
  local lan="$3"
  T3T_SERVE_ARGS=(serve --host "$host" --port "$port")
  if [ "$lan" = "true" ]; then
    T3T_SERVE_ARGS+=(--lan)
  fi
  T3T_SERVE_ARGS+=("$T3_TERMUX_WORKSPACE")
}

t3t_run_server_command() {
  local host="$1"
  local port="$2"
  local lan="$3"
  local use_exec="${4:-true}"
  t3t_require_proot_distro
  t3t_sandbox_prepare_login_args
  t3t_sandbox_prepare_binds
  t3t_serve_args "$host" "$port" "$lan"
  local env_block
  env_block="$(t3t_sandbox_env_block)"
  if [ "$use_exec" = "true" ]; then
    exec proot-distro "${T3T_LOGIN_ARGS[@]}" --user "$T3_TERMUX_USER" "${T3T_BIND_ARGS[@]}" \
      -- /bin/bash -euo pipefail -c "${env_block}"$'\n''exec t3 "$@"' _ "${T3T_SERVE_ARGS[@]}"
  else
    proot-distro "${T3T_LOGIN_ARGS[@]}" --user "$T3_TERMUX_USER" "${T3T_BIND_ARGS[@]}" \
      -- /bin/bash -euo pipefail -c "${env_block}"$'\n''exec t3 "$@"' _ "${T3T_SERVE_ARGS[@]}"
  fi
}

t3t_lifecycle_start() {
  local foreground="false"
  local host="$T3_TERMUX_HOST"
  local port="$T3_TERMUX_PORT"
  local lan="$T3_TERMUX_LAN"
  local timeout_secs="${T3_TERMUX_START_TIMEOUT_SECS:-25}"

  while [ $# -gt 0 ]; do
    case "$1" in
      --foreground | -f) foreground="true"; shift ;;
      --lan) lan="true"; shift ;;
      --no-lan) lan="false"; shift ;;
      --host) shift; [ $# -gt 0 ] || t3t_die "--host requires a value"; host="$1"; shift ;;
      --port) shift; [ $# -gt 0 ] || t3t_die "--port requires a value"; port="$1"; shift ;;
      *) t3t_die "unknown start option: $1" ;;
    esac
  done

  t3t_is_safe_host "$host" || t3t_die "invalid host: '${host}'"
  t3t_is_port "$port" || t3t_die "invalid port: '${port}'"
  t3t_sandbox_is_installed || t3t_die "sandbox '${T3_TERMUX_DISTRO}' is not installed. Run 't3-termux setup' first."

  local existing_pid
  if existing_pid="$(t3t_reconcile_running_pid)"; then
    if t3t_sandbox_probe_health "$host" "$port" >/dev/null 2>&1; then
      t3t_log "T3 Code sandbox server is already running (pid ${existing_pid}) at $(t3t_base_url "$host" "$port")."
      return 0
    fi
    t3t_die "server process (pid ${existing_pid}) is running but did not respond at $(t3t_base_url "$host" "$port"). Run 't3-termux restart' or check 't3-termux logs'."
  fi

  if [ "$lan" = "true" ] || ! t3t_is_loopback_host "$host"; then
    t3t_warn "Exposing cleartext HTTP on non-loopback network (${host}:${port}, lan=${lan}). Prefer Tailscale or 't3-termux connect' on untrusted Wi-Fi."
  fi

  mkdir -p "$T3_TERMUX_STATE_DIR"
  chmod 0700 "$T3_TERMUX_STATE_DIR" 2>/dev/null || true

  if [ "$foreground" = "true" ]; then
    t3t_acquire_wakelock
    local fg_rc=0
    local fg_child=""
    fg_cleanup() {
      if [ -n "$fg_child" ]; then
        kill -TERM "$fg_child" 2>/dev/null || true
        wait "$fg_child" 2>/dev/null || true
      fi
      t3t_release_wakelock
    }
    trap 'fg_cleanup; exit 130' INT
    trap 'fg_cleanup; exit 143' TERM
    trap 'fg_cleanup' EXIT
    t3t_log "Starting T3 Code sandbox server in foreground at $(t3t_base_url "$host" "$port")..."
    t3t_run_server_command "$host" "$port" "$lan" "false" &
    fg_child=$!
    wait "$fg_child" || fg_rc=$?
    fg_child=""
    trap - EXIT INT TERM
    t3t_release_wakelock
    return "$fg_rc"
  fi

  local log_file pid_file meta_file
  log_file="$(t3t_log_file)"
  pid_file="$(t3t_pid_file)"
  meta_file="$(t3t_meta_file)"

  # Refuse to follow a symlinked log file and enforce 0600 permissions before appending.
  [ ! -L "$log_file" ] || t3t_die "refusing to append to symlinked log file: ${log_file}"
  [ ! -L "${log_file}.1" ] || t3t_die "refusing to rotate over symlinked log file: ${log_file}.1"
  if [ -f "$log_file" ]; then
    local log_bytes
    log_bytes="$(wc -c < "$log_file" 2>/dev/null || printf 0)"
    if [ "$log_bytes" -gt 5242880 ]; then
      mv -f "$log_file" "${log_file}.1"
    fi
  fi
  (umask 077; : >> "$log_file")
  chmod 0600 "$log_file" 2>/dev/null || true

  t3t_acquire_wakelock

  local child_pid
  if command -v setsid >/dev/null 2>&1; then
    setsid bash -c '
      set -euo pipefail
      source "$1"
      source "$2"
      source "$3"
      t3t_load_config "$4"
      t3t_validate_config
      t3t_run_server_command "$5" "$6" "$7"
    ' _ "$T3T_LIB_DIR/common.sh" "$T3T_LIB_DIR/sandbox.sh" "$T3T_LIB_DIR/lifecycle.sh" \
      "$T3_TERMUX_CONFIG" "$host" "$port" "$lan" </dev/null >>"$log_file" 2>&1 &
    child_pid=$!
  else
    nohup bash -c '
      set -euo pipefail
      source "$1"
      source "$2"
      source "$3"
      t3t_load_config "$4"
      t3t_validate_config
      t3t_run_server_command "$5" "$6" "$7"
    ' _ "$T3T_LIB_DIR/common.sh" "$T3T_LIB_DIR/sandbox.sh" "$T3T_LIB_DIR/lifecycle.sh" \
      "$T3_TERMUX_CONFIG" "$host" "$port" "$lan" </dev/null >>"$log_file" 2>&1 &
    child_pid=$!
  fi

  t3t_write_file_atomic "$pid_file" "${child_pid}"$'\n' 0600
  local started_at start_time
  started_at="$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || printf unknown)"
  start_time="$(t3t_pid_start_time "$child_pid" 2>/dev/null || true)"
  t3t_write_file_atomic "$meta_file" "$(cat <<EOF
PID=${child_pid}
START_TIME=${start_time}
HOST=${host}
PORT=${port}
LAN=${lan}
DISTRO=${T3_TERMUX_DISTRO}
USER=${T3_TERMUX_USER}
STARTED_AT=${started_at}
EOF
)"$'\n' 0600

  t3t_log "Starting T3 Code sandbox server (pid ${child_pid}) at $(t3t_base_url "$host" "$port")..."

  local deadline=$((SECONDS + timeout_secs))
  while [ "$SECONDS" -lt "$deadline" ]; do
    if ! t3t_pid_alive "$child_pid"; then
      rm -f "$pid_file" "$meta_file"
      t3t_release_wakelock
      t3t_warn "Server exited before becoming ready. Recent log output:"
      tail -n 30 "$log_file" >&2 || true
      exit 1
    fi
    if t3t_sandbox_probe_health "$host" "$port" >/dev/null 2>&1; then
      t3t_log "Server is ready at $(t3t_base_url "$host" "$port")."
      return 0
    fi
    sleep 0.25
  done

  t3t_warn "Server (pid ${child_pid}) started, but health probe timed out after ${timeout_secs}s."
  t3t_warn "Check 't3-termux logs' and 't3-termux status'."
  return 1
}

t3t_lifecycle_stop() {
  local pid
  if ! pid="$(t3t_reconcile_running_pid)"; then
    t3t_log "T3 Code sandbox server is not running."
    return 0
  fi

  t3t_log "Stopping T3 Code sandbox server (pid ${pid})..."
  kill -TERM -- "-${pid}" 2>/dev/null || true
  kill -TERM "$pid" 2>/dev/null || true

  local waited=0
  while [ "$waited" -lt 80 ]; do
    if ! t3t_pid_alive "$pid"; then
      break
    fi
    sleep 0.1
    waited=$((waited + 1))
  done

  if t3t_pid_alive "$pid"; then
    t3t_warn "Server did not stop gracefully; sending SIGKILL."
    kill -KILL -- "-${pid}" 2>/dev/null || true
    kill -KILL "$pid" 2>/dev/null || true
    sleep 0.2
  fi

  rm -f "$(t3t_pid_file)" "$(t3t_meta_file)"
  t3t_release_wakelock
  t3t_log "Server stopped."
}

t3t_lifecycle_restart() {
  t3t_lifecycle_stop
  t3t_lifecycle_start "$@"
}

t3t_lifecycle_status() {
  local json_mode="false"
  while [ $# -gt 0 ]; do
    case "$1" in
      --json) json_mode="true"; shift ;;
      *) t3t_die "unknown status option: $1" ;;
    esac
  done

  local pid="" running="false" healthy="false"
  local host="$T3_TERMUX_HOST" port="$T3_TERMUX_PORT" lan="$T3_TERMUX_LAN"
  local env_id="" env_label="" probe_json=""
  local installed="false"
  if t3t_sandbox_is_installed; then
    installed="true"
  fi

  if pid="$(t3t_reconcile_running_pid)"; then
    running="true"
    host="$(t3t_read_meta_host)"
    port="$(t3t_read_meta_port)"
    lan="$(t3t_read_meta_lan)"
  fi

  if probe_json="$(t3t_sandbox_probe_health "$host" "$port" 2>/dev/null)"; then
    healthy="true"
    env_id="$(t3t_json_string_field "$probe_json" environmentId)"
    env_label="$(t3t_json_string_field "$probe_json" label)"
  fi

  local base_url
  base_url="$(t3t_base_url "$host" "$port")"

  if [ "$json_mode" = "true" ]; then
    printf '{"installed":%s,"running":%s,"healthy":%s,"pid":%s,"distro":"%s","user":"%s","url":"%s","lan":%s,"browserEnabled":%s,"environmentId":"%s","label":"%s","logFile":"%s"}\n' \
      "$installed" "$running" "$healthy" "${pid:-null}" \
      "$(t3t_json_escape "$T3_TERMUX_DISTRO")" "$(t3t_json_escape "$T3_TERMUX_USER")" \
      "$(t3t_json_escape "$base_url")" "$lan" "$T3_TERMUX_BROWSER_ENABLED" \
      "$(t3t_json_escape "$env_id")" "$(t3t_json_escape "$env_label")" \
      "$(t3t_json_escape "$(t3t_log_file)")"
    return 0
  fi

  printf 'Sandbox distro:   %s (%s)\n' "$T3_TERMUX_DISTRO" "$([ "$installed" = "true" ] && printf installed || printf 'not installed')"
  printf 'Sandbox user:     %s\n' "$T3_TERMUX_USER"
  printf 'Server process:   %s\n' "$([ "$running" = "true" ] && printf 'running (pid %s)' "$pid" || printf stopped)"
  printf 'Health endpoint:  %s (%s)\n' "$([ "$healthy" = "true" ] && printf ready || printf unreachable)" "$base_url"
  if [ -n "$env_id" ]; then
    printf 'Environment:      %s (%s)\n' "${env_label:-$T3_TERMUX_ENV_NAME}" "$env_id"
  fi
  printf 'LAN access:       %s\n' "$lan"
  printf 'Browser support:  %s\n' "$T3_TERMUX_BROWSER_ENABLED"
  printf 'Log file:         %s\n' "$(t3t_log_file)"
}

t3t_lifecycle_logs() {
  local follow="false"
  local lines="100"
  while [ $# -gt 0 ]; do
    case "$1" in
      -f | --follow) follow="true"; shift ;;
      -n | --lines) shift; [ $# -gt 0 ] || t3t_die "--lines requires a number"; lines="$1"; shift ;;
      *) t3t_die "unknown logs option: $1" ;;
    esac
  done
  t3t_is_positive_int "$lines" || t3t_die "invalid --lines '${lines}' (expected positive integer)"
  local log_file
  log_file="$(t3t_log_file)"
  [ -f "$log_file" ] || t3t_die "no log file yet at ${log_file}"
  if [ "$follow" = "true" ]; then
    exec tail -n "$lines" -f "$log_file"
  fi
  tail -n "$lines" "$log_file"
}

t3t_service_dir() {
  local base="${T3_TERMUX_SERVICE_BASE:-${PREFIX:-/data/data/com.termux/files/usr}/var/service}"
  printf '%s/t3-termux' "$base"
}

t3t_lifecycle_service() {
  local action="${1:-status}"
  shift || true
  local svc_dir
  svc_dir="$(t3t_service_dir)"

  case "$action" in
    install)
      local bin_path="${T3T_BIN_PATH:-$(command -v t3-termux || printf '%s' "$0")}"
      mkdir -p "${svc_dir}/log"
      chmod 0700 "$svc_dir" "${svc_dir}/log" 2>/dev/null || true
      t3t_write_file_atomic "${svc_dir}/run" "$(cat <<EOF
#!/usr/bin/env bash
exec 2>&1
export T3_TERMUX_CONFIG=$(t3t_shell_quote "$T3_TERMUX_CONFIG")
exec $(t3t_shell_quote "$bin_path") start --foreground
EOF
)"$'\n' 0700
      t3t_write_file_atomic "${svc_dir}/log/run" "$(cat <<EOF
#!/usr/bin/env sh
exec svlogd -tt $(t3t_shell_quote "${T3_TERMUX_STATE_DIR}/svlog")
EOF
)"$'\n' 0700
      mkdir -p "${T3_TERMUX_STATE_DIR}/svlog"
      chmod 0700 "${T3_TERMUX_STATE_DIR}/svlog" 2>/dev/null || true
      if command -v sv-enable >/dev/null 2>&1; then
        sv-enable t3-termux >/dev/null 2>&1 || true
      fi
      t3t_log "Installed termux-services (runit) service at ${svc_dir}."
      t3t_log "Manage with: sv up t3-termux | sv down t3-termux | sv status t3-termux"
      ;;
    uninstall)
      if command -v sv >/dev/null 2>&1; then
        sv down t3-termux >/dev/null 2>&1 || true
      fi
      rm -rf "$svc_dir"
      t3t_log "Removed termux-services entry at ${svc_dir}."
      ;;
    status)
      if [ -x "${svc_dir}/run" ]; then
        printf 'Service script:   installed (%s)\n' "${svc_dir}/run"
        if command -v sv >/dev/null 2>&1; then
          sv status t3-termux 2>&1 || true
        fi
      else
        printf 'Service script:   not installed\n'
      fi
      ;;
    *)
      t3t_die "usage: t3-termux service <install|uninstall|status>"
      ;;
  esac
}

t3t_boot_script_path() {
  printf '%s/.termux/boot/t3-termux' "$HOME"
}

t3t_lifecycle_boot() {
  local action="${1:-status}"
  shift || true
  local boot_file
  boot_file="$(t3t_boot_script_path)"

  case "$action" in
    install)
      local bin_path="${T3T_BIN_PATH:-$(command -v t3-termux || printf '%s' "$0")}"
      t3t_write_file_atomic "$boot_file" "$(cat <<EOF
#!/data/data/com.termux/files/usr/bin/bash
termux-wake-lock >/dev/null 2>&1 || true
export T3_TERMUX_CONFIG=$(t3t_shell_quote "$T3_TERMUX_CONFIG")
$(t3t_shell_quote "$bin_path") start
EOF
)"$'\n' 0700 0700
      t3t_log "Installed Termux:Boot startup script at ${boot_file}."
      ;;
    uninstall)
      rm -f "$boot_file"
      t3t_log "Removed Termux:Boot startup script at ${boot_file}."
      ;;
    status)
      if [ -x "$boot_file" ]; then
        printf 'Termux:Boot hook: installed (%s)\n' "$boot_file"
      else
        printf 'Termux:Boot hook: not installed\n'
      fi
      ;;
    *)
      t3t_die "usage: t3-termux boot <install|uninstall|status>"
      ;;
  esac
}
