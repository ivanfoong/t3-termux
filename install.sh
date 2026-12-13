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

log() { printf '[t3-termux install] %s\n' "$*" >&2; }
die() { printf '[t3-termux install] error: %s\n' "$*" >&2; exit 1; }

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
  [ -n "$REPO" ] || die "set T3_TERMUX_REPO=<owner/repo> when running install.sh outside a local checkout"
  command -v curl >/dev/null 2>&1 || die "curl is required"
  command -v tar >/dev/null 2>&1 || die "tar is required"
  tmp_dl="$(mktemp -d)"
  trap 'rm -rf "$tmp_dl"' EXIT
  url="https://github.com/${REPO}/archive/refs/heads/${REF}.tar.gz"
  log "Downloading ${url}..."
  curl -fsSL "$url" | tar -xz -C "$tmp_dl" --strip-components=1
  copy_tree "$tmp_dl"
  rm -rf "$tmp_dl"
  trap - EXIT
fi

mkdir -p "$BIN_DIR"
tmp_launcher="$(mktemp "${BIN_DIR}/.t3-termux.XXXXXX")"
cat > "$tmp_launcher" <<EOF
#!/usr/bin/env bash
exec '${INSTALL_DIR}/bin/t3-termux' "\$@"
EOF
chmod 0755 "$tmp_launcher"
mv -f "$tmp_launcher" "${BIN_DIR}/t3-termux"

log "Installed ${BIN_DIR}/t3-termux"
case ":${PATH}:" in
  *":${BIN_DIR}:"*)
    log "Run 't3-termux setup' to create the Linux sandbox and install T3 Code."
    ;;
  *)
    log "Add ${BIN_DIR} to your PATH, then run 't3-termux setup'."
    ;;
esac
