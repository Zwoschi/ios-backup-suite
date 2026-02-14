# shellcheck shell=bash
# core.sh — shared foundations: constants, logging, path utils, UI helpers

# ---- Constants ----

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
JSON_OUTPUT=0
DRY_RUN=0
AUTO_INSTALL_DEPS=0
LOG_LEVEL="info"
CLI_LOG_FILE=""
CLI_MOUNT_POINT=""
SUMMARY_TOTAL_FILES=0
SUMMARY_COPIED=0
SUMMARY_SKIPPED=0
SUMMARY_ERRORS=0
SUMMARY_DISK_FULL=0
SUMMARY_METADATA_SET=0
SUMMARY_METADATA_MISSING=0
SUMMARY_METADATA_FAIL=0
SUMMARY_MODE=""
SUMMARY_DETECT=""
SUMMARY_BACKUP_KIND="media"
SUMMARY_DEST=""
SUMMARY_DRY_RUN=0
ORIGINAL_STDOUT_FD=3
BAR_WIDTH=40

# ---- Logging ----

log_level_to_num() {
    case "$1" in
        error) echo 0 ;;
        warn) echo 1 ;;
        info) echo 2 ;;
        debug) echo 3 ;;
        *) echo -1 ;;
    esac
}

log_should_print() {
    local msg_level="$1"
    local msg_num cur_num
    msg_num="$(log_level_to_num "$msg_level")"
    cur_num="$(log_level_to_num "$LOG_LEVEL")"
    [ "$msg_num" -le "$cur_num" ]
}

log_msg() {
    local level="$1"
    shift
    local text="$*"
    local line=""
    line="[$(date '+%F %T')] [$level] $text"
    if [ -n "$ERROR_LOG" ] && { [ "$level" = "error" ] || [ "$level" = "warn" ] || log_should_print "$level"; }; then
        printf '%s\n' "$line" >> "$ERROR_LOG"
    fi
    if log_should_print "$level"; then
        echo "$text"
    fi
}

json_escape() {
    local s="$1"
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\n'/\\n}
    s=${s//$'\r'/\\r}
    s=${s//$'\t'/\\t}
    printf '%s' "$s"
}

emit_json_status() {
    local code="${1:-0}"
    local status="success"
    if [ "$code" -ne 0 ]; then
        status="error"
    fi
    if [ "$SUMMARY_DISK_FULL" -eq 1 ]; then
        status="partial"
    fi

    {
        printf '{'
        printf '"app":"%s",' "$(json_escape "$APP_NAME")"
        printf '"status":"%s",' "$(json_escape "$status")"
        printf '"exit_code":%s,' "$code"
        printf '"backup_kind":"%s",' "$(json_escape "$SUMMARY_BACKUP_KIND")"
        printf '"mode":"%s",' "$(json_escape "$SUMMARY_MODE")"
        printf '"detect":"%s",' "$(json_escape "$SUMMARY_DETECT")"
        printf '"dry_run":%s,' "$SUMMARY_DRY_RUN"
        printf '"destination":"%s",' "$(json_escape "$SUMMARY_DEST")"
        printf '"total_files":%s,' "$SUMMARY_TOTAL_FILES"
        printf '"copied":%s,' "$SUMMARY_COPIED"
        printf '"skipped":%s,' "$SUMMARY_SKIPPED"
        printf '"errors":%s,' "$SUMMARY_ERRORS"
        printf '"disk_full_abort":%s,' "$SUMMARY_DISK_FULL"
        printf '"metadata_mtime_set":%s,' "$SUMMARY_METADATA_SET"
        printf '"metadata_missing":%s,' "$SUMMARY_METADATA_MISSING"
        printf '"metadata_set_failed":%s,' "$SUMMARY_METADATA_FAIL"
        printf '"log_file":"%s"' "$(json_escape "$ERROR_LOG")"
        printf '}\n'
    } >&"$ORIGINAL_STDOUT_FD"
}

# ---- Path utils ----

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

flat_target_name() {
    local rel_path="$1"
    local base_name stem ext rel_hash

    base_name="$(basename "$rel_path")"
    stem="${base_name%.*}"
    ext=""
    if [[ "$base_name" == *.* && "$stem" != "$base_name" ]]; then
        ext=".${base_name##*.}"
    else
        stem="$base_name"
    fi

    rel_hash="$(printf '%s' "$rel_path" | sha256sum | awk '{print substr($1,1,8)}')"
    printf '%s__%s%s' "$stem" "$rel_hash" "$ext"
}

flat_target_name_for_ext() {
    local rel_path="$1"
    local out_ext="$2"
    local base_name stem rel_hash

    base_name="$(basename "$rel_path")"
    stem="${base_name%.*}"
    if [ "$stem" = "$base_name" ]; then
        stem="$base_name"
    fi

    rel_hash="$(printf '%s' "$rel_path" | sha256sum | awk '{print substr($1,1,8)}')"
    printf '%s__%s.%s' "$stem" "$rel_hash" "$out_ext"
}

lower_ext_from_path() {
    local path="$1"
    local base ext
    base="$(basename "$path")"
    if [[ "$base" != *.* ]]; then
        printf ''
        return 0
    fi
    ext="${base##*.}"
    printf '%s' "${ext,,}"
}

replace_extension() {
    local rel_path="$1"
    local new_ext="$2"
    local dir base stem
    dir="$(dirname "$rel_path")"
    base="$(basename "$rel_path")"
    stem="${base%.*}"
    if [ "$stem" = "$base" ]; then
        stem="$base"
    fi
    if [ "$dir" = "." ]; then
        printf '%s.%s' "$stem" "$new_ext"
    else
        printf '%s/%s.%s' "$dir" "$stem" "$new_ext"
    fi
}

# ---- UI helpers ----

confirm_yes_no() {
    local prompt="$1"
    local default_yes="${2:-1}"
    local answer=""

    if [ "$AUTO_YES" -eq 1 ]; then
        return 0
    fi

    if [ "$default_yes" -eq 1 ]; then
        read -r -p "$prompt [Y/n]: " answer
        if [ -z "$answer" ] || [[ "$answer" =~ ^[Yy]$ ]]; then
            return 0
        fi
        return 1
    fi

    read -r -p "$prompt [y/N]: " answer
    if [[ "$answer" =~ ^[Yy]$ ]]; then
        return 0
    fi
    return 1
}

# Returns 0 (true) if the input is a back navigation request.
is_back_request() {
    [[ "${1:-}" =~ ^[Bb]$ ]]
}

print_progress_bar() {
    local processed="$1" total="$2" copied="$3" skipped="$4" errors="$5"
    local percent filled_len i
    percent=$((processed * 100 / total))
    filled_len=$((percent * BAR_WIDTH / 100))
    printf "\r["
    for ((i = 0; i < filled_len; i++)); do printf "#"; done
    for ((i = filled_len; i < BAR_WIDTH; i++)); do printf "-"; done
    printf "] %s%% (%s/%s) copied:%s skipped:%s errors:%s" \
        "$percent" "$processed" "$total" "$copied" "$skipped" "$errors"
}
