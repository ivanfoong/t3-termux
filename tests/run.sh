#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)"
PASS_COUNT=0
FAIL_COUNT=0

run_test_file() {
  local test_file="$1"
  printf '  %s ... ' "$(basename -- "$test_file")"
  local output
  if output="$(bash "$test_file" 2>&1)"; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf 'PASS\n'
  else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL\n'
    printf '%s\n' "$output" | sed 's/^/    /'
  fi
}

for test_file in "$ROOT_DIR"/tests/test_*.sh; do
  [ -f "$test_file" ] || continue
  run_test_file "$test_file"
done

printf '\nTests passed: %d, failed: %d\n' "$PASS_COUNT" "$FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
