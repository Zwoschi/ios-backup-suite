#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SCRIPT="$REPO_DIR/bin/ios-backup-suite"
TEST_HOME="$(mktemp -d)"
TEST_BIN="$(mktemp -d)"

cleanup() {
  rm -rf "$TEST_HOME"
  rm -rf "$TEST_BIN"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*"
  exit 1
}

run_cmd() {
  PATH="$TEST_BIN:$PATH" HOME="$TEST_HOME" "$@"
}

make_stub_cmd() {
  local name="$1"
  cat > "$TEST_BIN/$name" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
  chmod +x "$TEST_BIN/$name"
}

for _stub in ifuse idevice_id ideviceinfo idevicebackup2 exiftool ffmpeg ffprobe fusermount fusermount3; do
  make_stub_cmd "$_stub"
done
unset _stub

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

echo "Running manual regression checks..."

assert_ok_contains \
  "help-output" \
  "Documentation:" \
  "$SCRIPT" --help

assert_fail_contains \
  "options-rejected" \
  "Error: Unknown option '--invalid'." \
  "$SCRIPT" --invalid

assert_ok_contains \
  "interactive-start" \
  "Select backup type:" \
  sh -c "printf 'b\\n' | HOME=\"$TEST_HOME\" \"$SCRIPT\""

echo "Manual regression checks passed."
