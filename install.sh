#!/usr/bin/env bash
# Install t3-termux into Termux (or Linux) from a local checkout or a GitHub tarball.
set -euo pipefail

INSTALL_DIR="${T3_TERMUX_INSTALL_DIR:-$HOME/.local/share/t3-termux}"
if [ -n "${T3_TERMUX_BIN_DIR:-}" ]; then
  BIN_DIR="$T3_TERMUX_BIN_DIR"
elif [ -n "${PREFIX:-}" ] && [ -d "${PREFIX}/bin" ] && [ -w "${PREFIX}/bin" ]; then
  BIN_DIR="${PREFIX}/bin"
else
  BIN_DIR="$HOME/.local/bin"
fi

REPO="${T3_TERMUX_REPO:-ivanfoong/t3-termux}"
REF="${T3_TERMUX_REF:-main}"
EXPECTED_SHA256="${T3_TERMUX_SHA256:-}"
ALLOW_ROOT="${T3_TERMUX_ALLOW_ROOT:-false}"

log() { printf '[t3-termux install] %s\n' "$*" >&2; }
die() { printf '[t3-termux install] error: %s\n' "$*" >&2; exit 1; }

is_termux() {
  [ -n "${TERMUX_VERSION:-}" ] || [ -d "/data/data/com.termux/files/usr" ]
}

has_control_chars() {
  case "$1" in
    *$'\n'* | *$'\r'*) return 0 ;;
  esac
  printf '%s' "$1" | LC_ALL=C grep -q '[[:cntrl:]]'
}

validate_safe_dir() {
  local label="$1"
  local path="$2"
  [ -n "$path" ] || die "${label} must not be empty"
  ! has_control_chars "$path" || die "${label} must not contain control characters"
  case "$path" in
    /*) ;;
    *) die "${label} must be an absolute path: '${path}'" ;;
  esac
  # Strip trailing slashes for comparison.
  local norm="$path"
  while [ "${norm%/}" != "$norm" ] && [ "$norm" != "/" ]; do
    norm="${norm%/}"
  done
  case "$norm" in
    / | */.. | */../*) die "refusing unsafe ${label}: '${path}'" ;;
  esac
  if [ -n "${HOME:-}" ]; then
    local home_norm="${HOME%/}"
    [ "$norm" != "$home_norm" ] || die "refusing to use HOME as ${label}: '${path}'"
  fi
  if [ -n "${PREFIX:-}" ]; then
    local prefix_norm="${PREFIX%/}"
    [ "$norm" != "$prefix_norm" ] || die "refusing to use PREFIX as ${label}: '${path}'"
  fi
}

shell_quote() {
  local value="$1"
  printf "'%s'" "${value//\'/\'\\\'\'}"
}

checksum_file() {
  local file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum < "$file" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 < "$file" | cut -d' ' -f1
  else
    return 1
  fi
}

if ! is_termux && [ "$ALLOW_ROOT" != "true" ] && [ "$(id -u)" -eq 0 ]; then
  die "refusing to install as root outside Termux (set T3_TERMUX_ALLOW_ROOT=true to override)"
fi

validate_safe_dir "T3_TERMUX_INSTALL_DIR" "$INSTALL_DIR"
validate_safe_dir "T3_TERMUX_BIN_DIR" "$BIN_DIR"
[ ! -L "$INSTALL_DIR" ] || die "refusing to overwrite symlink at T3_TERMUX_INSTALL_DIR: '${INSTALL_DIR}'"

copy_tree() {
  local src="$1"
  local staging
  mkdir -p "$(dirname -- "$INSTALL_DIR")"
  staging="$(mktemp -d "${INSTALL_DIR}.staging.XXXXXX")"
  trap 'rm -rf "$staging"' EXIT
  mkdir -p "$staging/bin" "$staging/lib"
  cp "$src/bin/t3-termux" "$staging/bin/t3-termux"
  cp "$src"/lib/*.sh "$staging/lib/"
  chmod 0755 "$staging/bin/t3-termux"
  chmod 0644 "$staging"/lib/*.sh
  rm -rf "$INSTALL_DIR"
  mv "$staging" "$INSTALL_DIR"
  trap - EXIT
}

script_dir=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  script_dir="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
fi

if [ -n "$script_dir" ] && [ -f "${script_dir}/bin/t3-termux" ] && [ -d "${script_dir}/lib" ]; then
  log "Installing from local checkout (${script_dir}) into ${INSTALL_DIR}..."
  copy_tree "$script_dir"
else
  [[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] ||
    die "invalid T3_TERMUX_REPO '${REPO}' (expected owner/repo)"
  [[ "$REF" =~ ^[A-Za-z0-9_./-]+$ ]] && [[ "$REF" != *..* ]] ||
    die "invalid T3_TERMUX_REF '${REF}'"
  command -v curl >/dev/null 2>&1 || die "curl is required"
  command -v tar >/dev/null 2>&1 || die "tar is required"
  tmp_dl="$(mktemp -d)"
  trap 'rm -rf "$tmp_dl"' EXIT
  archive="${tmp_dl}/t3-termux.tar.gz"
  extract_dir="${tmp_dl}/src"
  mkdir -p "$extract_dir"
  url="https://github.com/${REPO}/archive/${REF}.tar.gz"
  log "Downloading ${url}..."
  curl -fsSL -- "$url" -o "$archive"
  if actual_sha="$(checksum_file "$archive" 2>/dev/null)"; then
    log "Archive SHA-256: ${actual_sha}"
    if [ -n "$EXPECTED_SHA256" ] && [ "$actual_sha" != "$EXPECTED_SHA256" ]; then
      die "SHA-256 mismatch: expected ${EXPECTED_SHA256}, got ${actual_sha}"
    fi
  elif [ -n "$EXPECTED_SHA256" ]; then
    die "T3_TERMUX_SHA256 was set, but neither sha256sum nor shasum is installed"
  fi
  if tar --help 2>&1 | grep -q -- '--no-same-owner'; then
    tar -xzf "$archive" -C "$extract_dir" --strip-components=1 --no-same-owner --no-same-permissions
  else
    tar -xzf "$archive" -C "$extract_dir" --strip-components=1
  fi
  copy_tree "$extract_dir"
  rm -rf "$tmp_dl"
  trap - EXIT
fi

mkdir -p "$BIN_DIR"
tmp_launcher="$(mktemp "${BIN_DIR}/.t3-termux.XXXXXX")"
trap 'rm -f "$tmp_launcher"' EXIT
quoted_target="$(shell_quote "${INSTALL_DIR}/bin/t3-termux")"
cat > "$tmp_launcher" <<EOF
#!/usr/bin/env bash
exec ${quoted_target} "\$@"
EOF
chmod 0755 "$tmp_launcher"
mv -f "$tmp_launcher" "${BIN_DIR}/t3-termux"
trap - EXIT

log "Installed ${BIN_DIR}/t3-termux"
case ":${PATH}:" in
  *":${BIN_DIR}:"*)
    log "Run 't3-termux setup' to create the Linux sandbox and install T3 Code."
    ;;
  *)
    log "Add ${BIN_DIR} to your PATH, then run 't3-termux setup'."
    ;;
esac
