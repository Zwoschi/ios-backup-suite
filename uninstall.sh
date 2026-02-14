#!/usr/bin/env bash
set -euo pipefail

TARGET_SCRIPT="$HOME/.local/bin/ios-backup-suite"
INSTALL_LIB_DIR="$HOME/.local/lib/ios-backup-suite"
SERVICE_FILE="$HOME/.config/systemd/user/ios-backup-suite.service"
TIMER_FILE="$HOME/.config/systemd/user/ios-backup-suite.timer"

if command -v systemctl >/dev/null 2>&1; then
  systemctl --user disable --now ios-backup-suite.timer >/dev/null 2>&1 || true
fi

rm -f "$TARGET_SCRIPT" "$SERVICE_FILE" "$TIMER_FILE"
rm -rf "$INSTALL_LIB_DIR"

if command -v systemctl >/dev/null 2>&1; then
  systemctl --user daemon-reload >/dev/null 2>&1 || true
fi

echo "Uninstalled user files."
