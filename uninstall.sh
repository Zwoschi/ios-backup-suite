#!/usr/bin/env bash
set -euo pipefail

TARGET_SCRIPT="$HOME/.local/bin/ios-backup-suite"
INSTALL_LIB_DIR="$HOME/.local/lib/ios-backup-suite"

rm -f "$TARGET_SCRIPT"
rm -rf "$INSTALL_LIB_DIR"

echo "Uninstalled user files."
