#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_SCRIPT="$REPO_DIR/bin/ios-backup-suite"
SRC_LIB_DIR="$REPO_DIR/lib/ios-backup-suite"
INSTALL_DIR="$HOME/.local/bin"
INSTALL_LIB_DIR="$HOME/.local/lib/ios-backup-suite"
TARGET_SCRIPT="$INSTALL_DIR/ios-backup-suite"

usage() {
  cat <<USAGE
Usage: ./install.sh
       ./install.sh --help

This installer copies the script and libraries to ~/.local.
Scheduled background execution is not installed because the app is interactive-only.
USAGE
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing command: $1"; exit 1; }
}

if [ "$(uname -s 2>/dev/null || true)" != "Linux" ]; then
  echo "Error: This program currently supports Linux only."
  exit 1
fi

if [ "$#" -gt 0 ]; then
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1"
      usage
      exit 1
      ;;
  esac
fi

need_cmd install
mkdir -p "$INSTALL_DIR" "$INSTALL_LIB_DIR"
install -m 0755 "$SRC_SCRIPT" "$TARGET_SCRIPT"
for _mod in "$SRC_LIB_DIR"/*.sh; do
  install -m 0644 "$_mod" "$INSTALL_LIB_DIR/$(basename "$_mod")"
done

echo "Installed: $TARGET_SCRIPT"
echo "Libraries: $INSTALL_LIB_DIR/"
echo "Done. Start '$TARGET_SCRIPT' without options to run the interactive wizard."
