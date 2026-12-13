#!/usr/bin/env bash
# Rerunnable verification script: syntax check, optional shellcheck, and tests.
set -euo pipefail

ROOT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)"
cd "$ROOT_DIR"

scripts=()
while IFS= read -r path; do
  scripts+=("$path")
done < <(find bin lib scripts tests -maxdepth 2 -type f \( -name '*.sh' -o -path 'bin/*' \) 2>/dev/null | sort)
if [ -f install.sh ]; then
  scripts+=(install.sh)
fi

printf '==> Checking bash syntax (%d files)\n' "${#scripts[@]}"
for file in "${scripts[@]}"; do
  bash -n "$file"
done

if command -v shellcheck >/dev/null 2>&1; then
  printf '==> Running shellcheck\n'
  shellcheck -x -S warning "${scripts[@]}"
else
  printf '==> Skipping shellcheck (not installed)\n'
fi

printf '==> Running test suite\n'
bash tests/run.sh
