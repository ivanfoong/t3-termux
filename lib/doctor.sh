#!/usr/bin/env bash
# Diagnostics for Termux, Android, proot-distro sandbox, T3 Code server, WebApps, and Browser.
# Requires lib/common.sh, lib/sandbox.sh, and lib/lifecycle.sh.

t3t_cmd_doctor() {
  local fail_count=0
  local warn_count=0

  doc_ok() { printf '  [OK]   %s\n' "$1"; }
  doc_warn() { printf '  [WARN] %s\n' "$1"; warn_count=$((warn_count + 1)); }
  doc_fail() { printf '  [FAIL] %s\n' "$1"; fail_count=$((fail_count + 1)); }
  doc_hint() { printf '         %s\n' "$1"; }

  printf 't3-termux doctor\n\n'

  # 1. Architecture
  local arch
  arch="$(uname -m 2>/dev/null || printf unknown)"
  case "$arch" in
    aarch64 | arm64 | x86_64 | amd64)
      doc_ok "CPU architecture: ${arch}"
      ;;
    *)
      doc_fail "Unsupported CPU architecture: ${arch} (T3 Code requires arm64 or x86_64)"
      ;;
  esac

  # 2. Termux environment and host tools
  if t3t_is_termux; then
    doc_ok "Termux environment detected (${TERMUX_VERSION:-prefix})"
  else
    doc_warn "Not running inside Termux (continuing in host mode)"
  fi

  if command -v proot-distro >/dev/null 2>&1; then
    doc_ok "proot-distro installed"
  else
    doc_fail "proot-distro not found"
    doc_hint "Fix: pkg install -y proot-distro"
  fi

  if command -v curl >/dev/null 2>&1; then
    doc_ok "curl installed"
  else
    doc_fail "curl not found"
    doc_hint "Fix: pkg install -y curl"
  fi

  # 3. Android SDK and Phantom Process Killer guidance
  if command -v getprop >/dev/null 2>&1; then
    local sdk model
    sdk="$(getprop ro.build.version.sdk 2>/dev/null || true)"
    model="$(getprop ro.product.model 2>/dev/null || true)"
    if [ -n "$sdk" ]; then
      if [ "$sdk" -ge 31 ] 2>/dev/null; then
        doc_warn "Android SDK ${sdk} (${model:-device}): Phantom Process Killer can terminate agents after 32 child processes"
        doc_hint "Disable in Developer Options -> Disable child process restrictions, or via ADB:"
        doc_hint "adb shell settings put global settings_enable_monitor_phantom_procs false"
      else
        doc_ok "Android SDK ${sdk} (${model:-device})"
      fi
    fi
  fi

  # 4. Wake lock tool
  if command -v termux-wake-lock >/dev/null 2>&1; then
    doc_ok "termux-wake-lock available"
  else
    doc_warn "termux-wake-lock not found (Android may throttle background agents when screen locks)"
  fi

  # 5. Sandbox rootfs and T3 CLI
  if t3t_sandbox_is_installed; then
    doc_ok "Sandbox distro '${T3_TERMUX_DISTRO}' installed"
    local t3_ver
    if t3_ver="$(t3t_sandbox_exec_user 't3 --version' 2>/dev/null)"; then
      doc_ok "T3 Code CLI inside sandbox: ${t3_ver}"
    else
      doc_fail "t3 CLI not found inside sandbox"
      doc_hint "Fix: t3-termux setup"
    fi

    # 6. WebApp tools and Browser readiness inside sandbox
    local sandbox_diag
    if sandbox_diag="$(t3t_sandbox_exec_user '
      node_ok=no; command -v node >/dev/null 2>&1 && node_ok="$(node --version 2>/dev/null || echo yes)"
      py_ok=no; command -v python3 >/dev/null 2>&1 && py_ok="$(python3 --version 2>/dev/null || echo yes)"
      port_tool=no
      if command -v ss >/dev/null 2>&1; then port_tool=ss
      elif command -v lsof >/dev/null 2>&1; then port_tool=lsof
      fi
      shm_ok=no
      if [ -d /dev/shm ] && p="$(mktemp /dev/shm/.t3t.XXXXXX 2>/dev/null)"; then rm -f "$p"; shm_ok=yes; fi
      font_ok=no
      if command -v fc-match >/dev/null 2>&1 && [ -n "$(fc-match --format="%{file}" sans-serif 2>/dev/null || true)" ]; then
        font_ok=yes
      fi
      browser_setting=no
      if [ -f "${T3CODE_HOME}/userdata/settings.json" ] && grep -q "\"enableAgentBrowserAccess\"[[:space:]]*:[[:space:]]*true" "${T3CODE_HOME}/userdata/settings.json"; then
        browser_setting=yes
      fi
      providers=""
      for pbin in claude codex pi opencode kiro-cli muse fx; do
        if command -v "$pbin" >/dev/null 2>&1; then
          providers="${providers}${providers:+, }${pbin}"
        fi
      done
      printf "NODE=%s\nPYTHON=%s\nPORT_TOOL=%s\nSHM=%s\nFONT=%s\nBROWSER_SETTING=%s\nPROVIDERS=%s\n" \
        "$node_ok" "$py_ok" "$port_tool" "$shm_ok" "$font_ok" "$browser_setting" "$providers"
    ' 2>/dev/null)"; then
      local node_v py_v port_tool shm_ok font_ok browser_setting providers
      node_v="$(awk -F= '$1=="NODE"{print $2}' <<<"$sandbox_diag")"
      py_v="$(awk -F= '$1=="PYTHON"{print $2}' <<<"$sandbox_diag")"
      port_tool="$(awk -F= '$1=="PORT_TOOL"{print $2}' <<<"$sandbox_diag")"
      shm_ok="$(awk -F= '$1=="SHM"{print $2}' <<<"$sandbox_diag")"
      font_ok="$(awk -F= '$1=="FONT"{print $2}' <<<"$sandbox_diag")"
      browser_setting="$(awk -F= '$1=="BROWSER_SETTING"{print $2}' <<<"$sandbox_diag")"
      providers="$(awk -F= '$1=="PROVIDERS"{sub(/^PROVIDERS=/,""); print}' <<<"$sandbox_diag")"

      if [ "$node_v" != "no" ] || [ "$py_v" != "no" ]; then
        doc_ok "WebApp runtimes: node=${node_v}, python=${py_v}"
      else
        doc_warn "No Node.js or Python 3 in sandbox (needed to run local WebApps)"
      fi

      if [ "$port_tool" != "no" ]; then
        doc_ok "Port discovery helper installed (${port_tool})"
      else
        doc_warn "Neither ss nor lsof installed in sandbox (install iproute2 or lsof for WebApp port discovery)"
      fi

      if [ "$T3_TERMUX_BROWSER_ENABLED" = "true" ]; then
        if [ "$shm_ok" = "yes" ]; then
          doc_ok "Browser shared memory (/dev/shm) writable"
        else
          doc_fail "Browser shared memory (/dev/shm) not writable"
          doc_hint "Fix: t3-termux browser setup"
        fi
        if [ "$font_ok" = "yes" ]; then
          doc_ok "Browser fonts available (fc-match sans-serif)"
        else
          doc_warn "No sans-serif font in sandbox (web pages will render blank text)"
          doc_hint "Fix: t3-termux browser setup"
        fi
        if [ "$browser_setting" = "yes" ]; then
          doc_ok "T3 agent browser access enabled in settings.json"
        else
          doc_warn "T3 agent browser access not enabled in settings.json"
          doc_hint "Fix: t3-termux browser setup"
        fi
      fi

      if [ -n "$providers" ]; then
        doc_ok "Coding agent CLIs found: ${providers}"
      else
        doc_warn "No coding agent CLI found on sandbox PATH (claude, codex, pi, opencode, etc.)"
        doc_hint "Install one inside 't3-termux shell', for example: npm install -g @anthropic-ai/claude-code"
      fi
    fi
  else
    doc_fail "Sandbox distro '${T3_TERMUX_DISTRO}' is not installed"
    doc_hint "Fix: t3-termux setup"
  fi

  # 7. Running server check
  local host="$T3_TERMUX_HOST" port="$T3_TERMUX_PORT"
  if t3t_reconcile_running_pid >/dev/null 2>&1; then
    host="$(t3t_read_meta_field HOST || printf '%s' "$T3_TERMUX_HOST")"
    port="$(t3t_read_meta_field PORT || printf '%s' "$T3_TERMUX_PORT")"
  fi
  if t3t_sandbox_probe_health "$host" "$port" >/dev/null 2>&1; then
    doc_ok "T3 Code server healthy at $(t3t_base_url "$host" "$port")"
  else
    doc_warn "T3 Code server is not currently running at $(t3t_base_url "$host" "$port")"
    doc_hint "Start it with: t3-termux start"
  fi

  printf '\nSummary: %d failure(s), %d warning(s)\n' "$fail_count" "$warn_count"
  [ "$fail_count" -eq 0 ]
}
