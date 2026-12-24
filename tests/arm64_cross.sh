#!/usr/bin/env bash
# Cross-build for Linux AArch64 and (when qemu-aarch64 is present) run
# tests/cli_smoke.sh: -m6 (default), -m3, -m5, -dup, stdin/stdout, the pinned
# v6 and v7 archives and the exit codes. The AArch64 binary uses the portable
# C paths (no SSE4.2).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/osrep-arm64.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

echo "== cross-build =="
bash "$ROOT/scripts/build_arm64.sh" "$TMP/arm64" || fail "scripts/build_arm64.sh"
BIN="$TMP/arm64/osrep"
[ -f "$BIN" ] || fail "missing aarch64 binary"
file "$BIN" | grep -q 'ARM aarch64' || fail "not an aarch64 ELF"

if ! command -v qemu-aarch64 >/dev/null 2>&1 || [ ! -d /usr/aarch64-linux-gnu ]; then
  echo "qemu-aarch64 or /usr/aarch64-linux-gnu not found; build only"
  exit 0
fi

echo "== qemu: round trips, pinned v6 and v7 archives, exit codes =="
bash "$ROOT/tests/cli_smoke.sh" "$BIN" qemu-aarch64 -L /usr/aarch64-linux-gnu || \
  fail "tests/cli_smoke.sh"
echo "aarch64: all checks passed"
