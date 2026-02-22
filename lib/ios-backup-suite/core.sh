# shellcheck shell=bash
# shellcheck disable=SC2034
# core.sh - shared helpers and global defaults

APP_NAME="ios-backup-suite"
CONFIG_DIR="$HOME/.config/$APP_NAME"
STATE_DIR="$HOME/.local/state/$APP_NAME"
LOG_DIR="$STATE_DIR/logs"
LAST_DEST_FILE="$CONFIG_DIR/last_destination.txt"
DEVICE_BACKUP_ROOT_DEFAULT="$HOME/Backups/iOSDeviceBackups"
DEVICE_BACKUP_ROOT_FILE="$CONFIG_DIR/device_backup_root.txt"
UDID_ALIAS_FILE="$CONFIG_DIR/udid_aliases.tsv"

LOCK_FILE=""
LOCK_ACQUIRED=0
TIMESTAMP=""
ERROR_LOG=""

MOUNT_POINT_DEFAULT="$HOME/ios_device_mount"
MOUNT_POINT=""
TMP_LIST=""
SORTED_LIST=""

BACKUP_KIND="media"
INCLUDE_PHOTODATA=0
CONVERT_COMPATIBLE=0
CONVERT_ACCEL_MODE="cpu"

BAR_WIDTH=40

log_line() {
    local level="$1"
    shift
    local text="$*"
    local line=""

    line="[$(date '+%F %T')] [$level] $text"
    if [ -n "$ERROR_LOG" ]; then
        printf '%s\n' "$line" >> "$ERROR_LOG"
    fi
}

log_info() {
    echo "$*"
    log_line info "$*"
}

log_warn() {
    echo "Warning: $*"
    log_line warn "$*"
}

log_error() {
    echo "Error: $*"
    log_line error "$*"
}

human_bytes() {
    local bytes="$1"
    local units=(B KiB MiB GiB TiB)
    local idx=0
    local value="$bytes"

    while [ "$value" -ge 1024 ] && [ "$idx" -lt 4 ]; do
        value=$((value / 1024))
        idx=$((idx + 1))
    done

    printf '%s %s' "$value" "${units[$idx]}"
}

expand_user_path() {
    local path_input="$1"

    if [ "$path_input" = "~" ]; then
        printf '%s' "$HOME"
        return 0
    fi
    if [ "${path_input#~/}" != "$path_input" ]; then
        printf '%s/%s' "$HOME" "${path_input#~/}"
        return 0
    fi

    printf '%s' "$path_input"
}

is_back_request() {
    [[ "${1:-}" =~ ^[Bb]$ ]]
}

confirm_yes_no() {
    local prompt="$1"
    local default_yes="${2:-1}"
    local answer=""

    if [ "$default_yes" -eq 1 ]; then
        read -r -p "$prompt [Y/n]: " answer
        [ -z "$answer" ] && return 0
        [[ "$answer" =~ ^[Yy]$ ]]
        return $?
    fi

    read -r -p "$prompt [y/N]: " answer
    [[ "$answer" =~ ^[Yy]$ ]]
}

read_choice() {
    local prompt="$1"
    local default_value="$2"
    local __out_var="$3"
    local answer=""

    read -r -p "$prompt" answer
    if is_back_request "${answer:-}"; then
        printf -v "$__out_var" 'b'
        return 0
    fi
    answer="${answer:-$default_value}"
    printf -v "$__out_var" '%s' "$answer"
    return 0
}

print_progress_bar() {
    local processed="$1"
    local total="$2"
    local skipped="$4"
    local errors="$5"
    local percent=0
    local filled_len=0
    local i=0

    if [ "$total" -gt 0 ]; then
        percent=$((processed * 100 / total))
    fi
    filled_len=$((percent * BAR_WIDTH / 100))

    printf "\r["
    for ((i = 0; i < filled_len; i++)); do printf "#"; done
    for ((i = filled_len; i < BAR_WIDTH; i++)); do printf "-"; done
    printf "] %s%% (%s/%s) skipped:%s errors:%s" \
        "$percent" "$processed" "$total" "$skipped" "$errors"
}
