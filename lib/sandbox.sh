#!/usr/bin/env bash
# proot-distro Linux sandbox driver for t3-termux.
# Requires lib/common.sh to be sourced first.

t3t_is_termux() {
  [ -n "${TERMUX_VERSION:-}" ] || [ -d "/data/data/com.termux/files/usr" ]
}

t3t_proot_runtime_dir() {
  if [ -n "${T3_TERMUX_PROOT_RUNTIME_DIR:-}" ]; then
    printf '%s' "$T3_TERMUX_PROOT_RUNTIME_DIR"
  elif t3t_is_termux; then
    printf '%s/var/lib/proot-distro' "${PREFIX:-/data/data/com.termux/files/usr}"
  else
    printf '%s/proot-distro' "${XDG_DATA_HOME:-$HOME/.local/share}"
  fi
}

t3t_sandbox_modern_rootfs_dir() {
  printf '%s/containers/%s/rootfs' "$(t3t_proot_runtime_dir)" "$T3_TERMUX_DISTRO"
}

t3t_sandbox_legacy_rootfs_dir() {
  local base="${T3_TERMUX_PROOT_ROOTFS_BASE:-$(t3t_proot_runtime_dir)/installed-rootfs}"
  printf '%s/%s' "$base" "$T3_TERMUX_DISTRO"
}

t3t_sandbox_is_modern_proot() {
  [ -d "$(t3t_sandbox_modern_rootfs_dir)" ]
}

t3t_sandbox_rootfs_dir() {
  local modern
  modern="$(t3t_sandbox_modern_rootfs_dir)"
  if [ -d "$modern" ]; then
    printf '%s' "$modern"
  else
    t3t_sandbox_legacy_rootfs_dir
  fi
}

t3t_sandbox_is_installed() {
  if [ -z "${T3_TERMUX_PROOT_ROOTFS_BASE:-}" ] && command -v proot-distro >/dev/null 2>&1; then
    local listed=""
    if listed="$(proot-distro list --quiet 2>/dev/null)"; then
      if printf '%s\n' "$listed" | grep -qxF "$T3_TERMUX_DISTRO"; then
        return 0
      fi
    fi
  fi
  if t3t_sandbox_is_modern_proot; then
    return 0
  fi
  local legacy
  legacy="$(t3t_sandbox_legacy_rootfs_dir)"
  [ -d "$legacy" ] && { [ -d "$legacy/etc" ] || [ -d "$legacy/bin" ] || [ -d "$legacy/usr" ]; }
}

t3t_sandbox_prepare_binds() {
  T3T_BIND_ARGS=()
  # Modern proot-distro automatically binds containers/<name>/shm to /dev/shm;
  # only add our own /dev/shm bind on legacy proot-distro to avoid overlap warnings.
  if [ "$T3_TERMUX_BROWSER_ENABLED" = "true" ] && ! t3t_sandbox_is_modern_proot; then
    local shm_dir="${T3_TERMUX_STATE_DIR}/shm"
    mkdir -p "$shm_dir"
    chmod 0700 "$shm_dir" 2>/dev/null || true
    T3T_BIND_ARGS+=(--bind "${shm_dir}:/dev/shm")
  fi
  if [ "$T3_TERMUX_BIND_STORAGE" = "true" ]; then
    local shared_dir="${T3_TERMUX_ANDROID_STORAGE:-$HOME/storage/shared}"
    if [ -d "$shared_dir" ]; then
      T3T_BIND_ARGS+=(--bind "${shared_dir}:/mnt/sdcard")
    else
      t3t_warn "T3_TERMUX_BIND_STORAGE=true, but ${shared_dir} does not exist (run termux-setup-storage)"
    fi
  fi
  if [ "$T3_TERMUX_BIND_TERMUX_HOME" = "true" ]; then
    T3T_BIND_ARGS+=(--bind "${HOME}:/mnt/termux-home")
  fi
  if [ -n "$T3_TERMUX_EXTRA_BINDS" ]; then
    local -a extra_binds=()
    local entry
    IFS=',' read -r -a extra_binds <<< "$T3_TERMUX_EXTRA_BINDS"
    for entry in "${extra_binds[@]}"; do
      [ -n "$entry" ] || continue
      T3T_BIND_ARGS+=(--bind "$entry")
    done
  fi
}

t3t_sandbox_prepare_login_args() {
  T3T_LOGIN_ARGS=(login "$T3_TERMUX_DISTRO")
  if t3t_is_termux; then
    T3T_LOGIN_ARGS+=(--isolated)
  elif command -v proot-distro >/dev/null 2>&1 &&
    proot-distro login --help 2>&1 | grep -q -- '--isolated'; then
    T3T_LOGIN_ARGS+=(--isolated)
  fi
}

t3t_sandbox_env_block() {
  local home_dir="/home/${T3_TERMUX_USER}"
  local browser_sandbox_line=""
  if [ "$T3_TERMUX_BROWSER_ENABLED" = "true" ]; then
    browser_sandbox_line="export T3CODE_SERVER_BROWSER_SANDBOX=0"
  fi
  cat <<EOF
export HOME=$(t3t_shell_quote "$home_dir")
export USER=$(t3t_shell_quote "$T3_TERMUX_USER")
export LOGNAME=$(t3t_shell_quote "$T3_TERMUX_USER")
export LANG=C.UTF-8
export LC_ALL=C.UTF-8
export UV_USE_IO_URING=0
export T3CODE_HOME=$(t3t_shell_quote "${home_dir}/.t3")
export T3CODE_PORT_DISCOVERY=1
${browser_sandbox_line}
export PATH=$(t3t_shell_quote "${home_dir}/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")
EOF
}

t3t_require_proot_distro() {
  command -v proot-distro >/dev/null 2>&1 ||
    t3t_die "proot-distro is not installed. Run 'pkg install -y proot-distro' in Termux first."
}

t3t_sandbox_exec_root() {
  local script="$1"
  shift
  t3t_require_proot_distro
  t3t_sandbox_prepare_login_args
  t3t_sandbox_prepare_binds
  proot-distro "${T3T_LOGIN_ARGS[@]}" "${T3T_BIND_ARGS[@]}" -- /bin/bash -euo pipefail -c "$script" _ "$@"
}

t3t_sandbox_exec_user() {
  local script="$1"
  shift
  t3t_require_proot_distro
  t3t_sandbox_prepare_login_args
  t3t_sandbox_prepare_binds
  local env_block
  env_block="$(t3t_sandbox_env_block)"
  proot-distro "${T3T_LOGIN_ARGS[@]}" --user "$T3_TERMUX_USER" "${T3T_BIND_ARGS[@]}" \
    -- /bin/bash -euo pipefail -c "${env_block}"$'\n'"${script}" _ "$@"
}

t3t_sandbox_open_shell() {
  t3t_require_proot_distro
  t3t_sandbox_is_installed || t3t_die "sandbox '${T3_TERMUX_DISTRO}' is not installed. Run 't3-termux setup' first."
  t3t_sandbox_prepare_login_args
  t3t_sandbox_prepare_binds
  local env_block
  env_block="$(t3t_sandbox_env_block)"
  exec proot-distro "${T3T_LOGIN_ARGS[@]}" --user "$T3_TERMUX_USER" "${T3T_BIND_ARGS[@]}" \
    -- /bin/bash -lc "${env_block}"$'\n'"cd $(t3t_shell_quote "$T3_TERMUX_WORKSPACE") 2>/dev/null || cd \"\$HOME\"; exec /bin/bash -i"
}

t3t_sandbox_install_browser_deps() {
  t3t_log "Installing headless Chromium shared libraries and fonts inside sandbox..."
  t3t_sandbox_exec_root '
    export DEBIAN_FRONTEND=noninteractive
    if ! command -v apt-get >/dev/null 2>&1; then
      echo "Skipping apt browser deps: apt-get not found in this distro" >&2
      exit 0
    fi
    apt-get update -qq
    pick_pkg() {
      for candidate in "$@"; do
        cand="$(LC_ALL=C apt-cache policy "$candidate" 2>/dev/null | awk "/Candidate:/ {print \$2; exit}")"
        if [ -n "$cand" ] && [ "$cand" != "(none)" ]; then
          printf "%s" "$candidate"
          return 0
        fi
      done
      return 1
    }
    pkgs=()
    for group in \
      "libnss3" \
      "libnspr4" \
      "libglib2.0-0t64 libglib2.0-0" \
      "libatk1.0-0t64 libatk1.0-0" \
      "libatk-bridge2.0-0t64 libatk-bridge2.0-0" \
      "libatspi2.0-0t64 libatspi2.0-0" \
      "libdbus-1-3" \
      "libx11-6" \
      "libxcb1" \
      "libxcomposite1" \
      "libxdamage1" \
      "libxext6" \
      "libxfixes3" \
      "libxrandr2" \
      "libxkbcommon0" \
      "libgbm1" \
      "libdrm2" \
      "libcairo2" \
      "libpango-1.0-0" \
      "libcups2t64 libcups2" \
      "libasound2t64 libasound2" \
      "libexpat1" \
      "fontconfig" \
      "fonts-liberation"
    do
      read -r -a candidates <<< "$group"
      chosen="$(pick_pkg "${candidates[@]}" || true)"
      [ -n "$chosen" ] && pkgs+=("$chosen")
    done
    if [ "${#pkgs[@]}" -gt 0 ]; then
      apt-get install -y --no-install-recommends "${pkgs[@]}"
    fi
    if command -v fc-cache >/dev/null 2>&1; then
      fc-cache -f >/dev/null 2>&1 || true
    fi
  '
}

t3t_sandbox_configure_t3_settings() {
  t3t_log "Configuring T3 Code sandbox settings..."
  t3t_sandbox_exec_user '
    browser_enabled="$1"
    env_name="$2"
    settings_dir="${T3CODE_HOME}/userdata"
    settings_file="${settings_dir}/settings.json"
    mkdir -p "$settings_dir"
    if command -v python3 >/dev/null 2>&1; then
      python3 - "$settings_file" "$browser_enabled" "$env_name" <<'"'"'PY'"'"'
import json, os, sys, tempfile
path, browser_flag, env_name = sys.argv[1], sys.argv[2] == "true", sys.argv[3]
data = {}
if os.path.exists(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            loaded = json.load(f)
            if isinstance(loaded, dict):
                data = loaded
    except Exception:
        data = {}
if browser_flag and "enableAgentBrowserAccess" not in data:
    data["enableAgentBrowserAccess"] = True
if env_name and not data.get("environmentName"):
    data["environmentName"] = env_name
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".settings.")
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)
except Exception:
    try:
        os.unlink(tmp)
    except OSError:
        pass
    raise
PY
    elif [ ! -f "$settings_file" ]; then
      esc_name="${env_name//\\/\\\\}"
      esc_name="${esc_name//\"/\\\"}"
      tmp="$(mktemp "${settings_dir}/.settings.XXXXXX")"
      if [ "$browser_enabled" = "true" ]; then
        printf "{\n  \"enableAgentBrowserAccess\": true,\n  \"environmentName\": \"%s\"\n}\n" "$esc_name" > "$tmp"
      else
        printf "{\n  \"environmentName\": \"%s\"\n}\n" "$esc_name" > "$tmp"
      fi
      chmod 0600 "$tmp"
      mv -f "$tmp" "$settings_file"
    fi
  ' "$T3_TERMUX_BROWSER_ENABLED" "$T3_TERMUX_ENV_NAME"
}

t3t_sandbox_install_t3() {
  local force="${1:-false}"
  t3t_log "Installing T3 Code CLI (${T3_TERMUX_T3_CHANNEL}) inside sandbox..."
  t3t_sandbox_exec_user '
    install_url="$1"
    channel="$2"
    version="$3"
    force="$4"
    if [ "$force" != "true" ] && command -v t3 >/dev/null 2>&1; then
      echo "t3 already installed: $(t3 --version 2>/dev/null || echo unknown)"
      exit 0
    fi
    export T3CODE_CHANNEL="$channel"
    if [ -n "$version" ]; then
      export T3CODE_VERSION="$version"
    fi
    installer_tmp="$(mktemp)"
    trap '\''rm -f "$installer_tmp"'\'' EXIT
    curl -fsSL -- "$install_url" -o "$installer_tmp"
    [ -s "$installer_tmp" ] || { echo "Downloaded T3 installer was empty" >&2; exit 1; }
    sh "$installer_tmp"
    t3 --version
  ' "$T3_TERMUX_INSTALL_URL" "$T3_TERMUX_T3_CHANNEL" "$T3_TERMUX_T3_VERSION" "$force"
}

t3t_sandbox_setup() {
  local force_t3="false"
  while [ $# -gt 0 ]; do
    case "$1" in
      --force-t3) force_t3="true"; shift ;;
      --distro) shift; [ $# -gt 0 ] || t3t_die "--distro requires a value"; T3_TERMUX_DISTRO="$1"; shift ;;
      --user) shift; [ $# -gt 0 ] || t3t_die "--user requires a value"; T3_TERMUX_USER="$1"; T3_TERMUX_WORKSPACE="/home/${T3_TERMUX_USER}/workspace"; shift ;;
      --port) shift; [ $# -gt 0 ] || t3t_die "--port requires a value"; T3_TERMUX_PORT="$1"; shift ;;
      --name) shift; [ $# -gt 0 ] || t3t_die "--name requires a value"; T3_TERMUX_ENV_NAME="$1"; shift ;;
      --no-browser) T3_TERMUX_BROWSER_ENABLED="false"; shift ;;
      --no-webapp-tools) T3_TERMUX_WEBAPP_TOOLS="false"; shift ;;
      --bind-storage) T3_TERMUX_BIND_STORAGE="true"; shift ;;
      --bind-termux-home) T3_TERMUX_BIND_TERMUX_HOME="true"; shift ;;
      *) t3t_die "unknown setup option: $1" ;;
    esac
  done
  t3t_validate_config

  if ! command -v proot-distro >/dev/null 2>&1; then
    if t3t_is_termux && command -v pkg >/dev/null 2>&1; then
      t3t_log "Installing proot-distro and curl in Termux..."
      pkg install -y proot-distro curl
    else
      t3t_require_proot_distro
    fi
  fi

  if t3t_sandbox_is_installed; then
    t3t_log "Sandbox distro '${T3_TERMUX_DISTRO}' is already installed."
  else
    t3t_log "Installing Linux sandbox distro '${T3_TERMUX_DISTRO}' via proot-distro..."
    proot-distro install "$T3_TERMUX_DISTRO"
  fi

  t3t_log "Bootstrapping base packages and non-root user '${T3_TERMUX_USER}'..."
  t3t_sandbox_exec_root '
    sandbox_user="$1"
    workspace_dir="$2"
    webapp_tools="$3"
    export DEBIAN_FRONTEND=noninteractive
    if command -v apt-get >/dev/null 2>&1; then
      apt-get update -qq
      base_pkgs=(ca-certificates curl git bash openssh-client procps tar xz-utils)
      if [ "$webapp_tools" = "true" ]; then
        base_pkgs+=(nodejs npm python3 lsof iproute2)
      fi
      apt-get install -y --no-install-recommends "${base_pkgs[@]}"
    fi
    if ! id -u "$sandbox_user" >/dev/null 2>&1; then
      useradd -m -s /bin/bash "$sandbox_user"
    fi
    mkdir -p "/home/${sandbox_user}/.local/bin" "/home/${sandbox_user}/.t3" "$workspace_dir"
    chown -R "${sandbox_user}:${sandbox_user}" "/home/${sandbox_user}" "$workspace_dir" 2>/dev/null || true
  ' "$T3_TERMUX_USER" "$T3_TERMUX_WORKSPACE" "$T3_TERMUX_WEBAPP_TOOLS"

  if [ "$T3_TERMUX_BROWSER_ENABLED" = "true" ]; then
    t3t_sandbox_install_browser_deps
  fi

  t3t_sandbox_install_t3 "$force_t3"
  t3t_sandbox_configure_t3_settings
  t3t_save_config "$T3_TERMUX_CONFIG"

  t3t_log "Setup complete. Config saved to ${T3_TERMUX_CONFIG}."
  t3t_log "Next: run 't3-termux start' and 't3-termux pair'."
}

t3t_sandbox_probe_health() {
  local host="${1:-$T3_TERMUX_HOST}"
  local port="${2:-$T3_TERMUX_PORT}"
  local url body
  url="$(t3t_base_url "$host" "$port")/.well-known/t3/environment"
  body="$(curl -fsS --max-time 2 -- "$url" 2>/dev/null)" || return 1
  case "$body" in
    *'"environmentId"'*) printf '%s' "$body"; return 0 ;;
    *) return 1 ;;
  esac
}
