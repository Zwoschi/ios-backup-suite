#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_SCRIPT="$REPO_DIR/bin/ios-backup-suite"
SRC_LIB_DIR="$REPO_DIR/lib/ios-backup-suite"
INSTALL_DIR="$HOME/.local/bin"
INSTALL_LIB_DIR="$HOME/.local/lib/ios-backup-suite"
TARGET_SCRIPT="$INSTALL_DIR/ios-backup-suite"
SYSTEMD_DIR="$HOME/.config/systemd/user"
SERVICE_FILE="$SYSTEMD_DIR/ios-backup-suite.service"
TIMER_FILE="$SYSTEMD_DIR/ios-backup-suite.timer"

DEST=""
MODE="2"
DETECT_MODE="index"
DETECT_MODE_SET=0
ENABLE_TIMER=0
ALLOW_LOW_SPACE=0
MEDIA_TRANSPORT="usb"
MEDIA_UDID=""

usage() {
  cat <<USAGE
Usage: ./install.sh [options]

Options:
  --dest PATH           Default destination for systemd service
  --mode MODE           Backup mode for service (default: 2)
  --detect-mode MODE    Detection mode for --mode 2/3: index|hash (default: index)
  --enable-timer        Install and enable user timer
  --media-transport T   Media transport for service: usb|network (default: usb)
  --media-udid ID       Device selector for network media transport (UDID or alias; recommended for unattended runs)
  --allow-low-space     Add --allow-low-space to systemd ExecStart
  -h, --help            Show help
USAGE
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing command: $1"; exit 1; }
}

validate_mode() {
  case "$1" in
    1|2|3) return 0 ;;
    *)
      echo "Invalid mode: $1"
      echo "Allowed: 1|2|3"
      exit 1
      ;;
  esac
}

validate_detect_mode() {
  case "$1" in
    index|hash) return 0 ;;
    *)
      echo "Invalid detect mode: $1"
      echo "Allowed: index|hash"
      exit 1
      ;;
  esac
}

validate_media_transport() {
  case "$1" in
    usb|network) return 0 ;;
    *)
      echo "Invalid media transport: $1"
      echo "Allowed: usb|network"
      exit 1
      ;;
  esac
}

validate_udid_or_alias() {
  local input="$1"

  case "$input" in
    '') echo "Invalid ID format: empty value"; exit 1 ;;
  esac

  if [[ "$input" =~ ^([0-9A-Fa-f]{40}|[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12})$ ]]; then
    return 0
  fi

  if [[ "$input" =~ ^[A-Za-z0-9]+$ ]]; then
    return 0
  fi

  echo "Invalid ID format: $input"
  echo "Expected UDID or alias (alias: letters and digits only)."
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dest)
      DEST="${2:-}"
      [ -n "$DEST" ] || { echo "--dest requires a value"; exit 1; }
      shift 2
      ;;
    --mode)
      MODE="${2:-}"
      [ -n "$MODE" ] || { echo "--mode requires a value"; exit 1; }
      shift 2
      ;;
    --detect-mode)
      DETECT_MODE="${2:-}"
      [ -n "$DETECT_MODE" ] || { echo "--detect-mode requires a value"; exit 1; }
      DETECT_MODE_SET=1
      shift 2
      ;;
    --enable-timer)
      ENABLE_TIMER=1
      shift
      ;;
    --media-transport)
      MEDIA_TRANSPORT="${2:-}"
      [ -n "$MEDIA_TRANSPORT" ] || { echo "--media-transport requires a value (usb|network)"; exit 1; }
      shift 2
      ;;
    --media-udid)
      MEDIA_UDID="${2:-}"
      [ -n "$MEDIA_UDID" ] || { echo "--media-udid requires a value"; exit 1; }
      shift 2
      ;;
    --allow-low-space)
      ALLOW_LOW_SPACE=1
      shift
      ;;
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
done

need_cmd install
validate_mode "$MODE"
validate_media_transport "$MEDIA_TRANSPORT"
if [ -n "$MEDIA_UDID" ]; then
  validate_udid_or_alias "$MEDIA_UDID"
fi
if [ "$MEDIA_TRANSPORT" != "network" ] && [ -n "$MEDIA_UDID" ]; then
  echo "Error: --media-udid requires --media-transport network."
  exit 1
fi

case "$MODE" in
  2|3)
    validate_detect_mode "$DETECT_MODE"
    ;;
  *)
    if [ "$DETECT_MODE_SET" -eq 1 ]; then
      echo "Error: --detect-mode is only valid for --mode 2/3."
      exit 1
    fi
    ;;
esac

if [ "$ENABLE_TIMER" -eq 1 ]; then
  [ -n "$DEST" ] || { echo "--dest is required with --enable-timer"; exit 1; }
  need_cmd systemctl
fi

mkdir -p "$INSTALL_DIR" "$INSTALL_LIB_DIR"
install -m 0755 "$SRC_SCRIPT" "$TARGET_SCRIPT"
for _mod in "$SRC_LIB_DIR"/*.sh; do
  install -m 0644 "$_mod" "$INSTALL_LIB_DIR/$(basename "$_mod")"
done
echo "Installed: $TARGET_SCRIPT"
echo "Libraries: $INSTALL_LIB_DIR/"

if [ "$ENABLE_TIMER" -eq 1 ]; then
  mkdir -p "$SYSTEMD_DIR"

  EXTRA_ARGS=""
  if [ "$ALLOW_LOW_SPACE" -eq 1 ]; then
    EXTRA_ARGS=" --allow-low-space"
  fi

  DETECT_ARG=""
  case "$MODE" in
    2|3)
      DETECT_ARG=" --detect-mode \"$DETECT_MODE\""
      ;;
  esac

  TRANSPORT_ARG=""
  if [ "$MEDIA_TRANSPORT" = "network" ]; then
    TRANSPORT_ARG=" --media-transport network"
    if [ -n "$MEDIA_UDID" ]; then
      TRANSPORT_ARG="$TRANSPORT_ARG --media-udid \"$MEDIA_UDID\""
    fi
  fi

  cat > "$SERVICE_FILE" <<SERVICE
[Unit]
Description=iOS Backup Suite

[Service]
Type=oneshot
ExecStart=%h/.local/bin/ios-backup-suite --backup-kind media --dest "$DEST" --mode "$MODE"$DETECT_ARG$TRANSPORT_ARG --yes$EXTRA_ARGS
SERVICE

  cat > "$TIMER_FILE" <<TIMER
[Unit]
Description=Run iOS Backup Suite daily

[Timer]
OnCalendar=*-*-* 22:30:00
Persistent=true

[Install]
WantedBy=timers.target
TIMER

  systemctl --user daemon-reload
  systemctl --user enable --now ios-backup-suite.timer
  echo "Installed and enabled user timer: ios-backup-suite.timer"
fi

echo "Done. Run '$TARGET_SCRIPT --help' to get started."
