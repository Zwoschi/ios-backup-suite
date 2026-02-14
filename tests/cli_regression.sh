#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SCRIPT="$REPO_DIR/bin/ios-backup-suite"
TEST_HOME="$(mktemp -d)"

cleanup() {
  rm -rf "$TEST_HOME"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*"
  exit 1
}

run_cmd() {
  HOME="$TEST_HOME" "$@"
}

assert_fail_contains() {
  local name="$1"
  local expected="$2"
  shift 2
  local output=""
  local status=0

  set +e
  output="$(run_cmd "$@" 2>&1)"
  status=$?
  set -e

  if [ "$status" -eq 0 ]; then
    echo "$output"
    fail "$name expected non-zero exit status"
  fi
  if ! printf '%s' "$output" | grep -Fq "$expected"; then
    echo "$output"
    fail "$name expected output to contain: $expected"
  fi
}

assert_ok_contains() {
  local name="$1"
  local expected="$2"
  shift 2
  local output=""
  local status=0

  set +e
  output="$(run_cmd "$@" 2>&1)"
  status=$?
  set -e

  if [ "$status" -ne 0 ]; then
    echo "$output"
    fail "$name expected zero exit status"
  fi
  if ! printf '%s' "$output" | grep -Fq "$expected"; then
    echo "$output"
    fail "$name expected output to contain: $expected"
  fi
}

assert_fail_not_contains() {
  local name="$1"
  local forbidden="$2"
  shift 2
  local output=""
  local status=0

  set +e
  output="$(run_cmd "$@" 2>&1)"
  status=$?
  set -e

  if [ "$status" -eq 0 ]; then
    echo "$output"
    fail "$name expected non-zero exit status"
  fi
  if printf '%s' "$output" | grep -Fq "$forbidden"; then
    echo "$output"
    fail "$name output must not contain: $forbidden"
  fi
}

echo "Running CLI regression checks..."

assert_fail_contains \
  "context-before-alias-resolution" \
  "iOS device options (--iphone-mode, --iphone-encryption, --udid, --restore, --restore-dir) require --backup-kind iphone." \
  "$SCRIPT" --backup-kind media --udid AliasDoesNotMatter123

assert_fail_contains \
  "alias-format-restricted" \
  "Error: Alias must contain only letters and digits." \
  "$SCRIPT" --set-udid-alias 0000000000000000000000000000000000000000=Julian-1

assert_ok_contains \
  "alias-first-assignment" \
  "Alias updated:" \
  "$SCRIPT" --set-udid-alias 0000000000000000000000000000000000000000=Julian1

assert_fail_contains \
  "alias-must-be-unique" \
  "is already assigned to UDID" \
  "$SCRIPT" --set-udid-alias 1111111111111111111111111111111111111111=julian1

assert_fail_not_contains \
  "alias-lookup-case-insensitive" \
  "Alias 'julian1' was not found." \
  "$SCRIPT" --backup-kind iphone --udid julian1 --yes

assert_fail_contains \
  "restore-requires-dir" \
  "Error: --restore requires --restore-dir." \
  "$SCRIPT" --restore

assert_fail_contains \
  "restore-dir-requires-restore" \
  "Error: --restore-dir requires --restore." \
  "$SCRIPT" --restore-dir /tmp/nonexistent

assert_fail_contains \
  "unknown-alias-ios-device" \
  "expects a UDID or a known alias" \
  "$SCRIPT" --backup-kind iphone --iphone-mode full --iphone-encryption encrypted --udid UnknownAlias999

assert_fail_contains \
  "media-udid-requires-network" \
  "Error: --media-udid requires --media-transport network." \
  "$SCRIPT" --backup-kind media --media-udid FooAlias --yes

echo "CLI regression checks passed."
