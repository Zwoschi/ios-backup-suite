# shellcheck shell=bash
# runtime.sh — runtime lifecycle: paths, file locking, exit handler, copy failure

cleanup_tmp() { :; }
unmount_ios_device() { :; }

init_runtime_paths() {
    local fallback_log_dir=""
    if ! mkdir -p "$CONFIG_DIR" "$LOG_DIR" >/dev/null 2>&1; then
        CONFIG_DIR="/tmp/$APP_NAME"
        LOG_DIR="/tmp/$APP_NAME/logs"
        LAST_DEST_FILE="$CONFIG_DIR/last_destination.txt"
        DEVICE_BACKUP_ROOT_FILE="$CONFIG_DIR/device_backup_root.txt"
        UDID_ALIAS_FILE="$CONFIG_DIR/udid_aliases.tsv"
        mkdir -p "$CONFIG_DIR" "$LOG_DIR"
        echo "Warning: HOME config path is not writable. Falling back to /tmp."
    fi

    TIMESTAMP="$(date +%Y-%m-%d_%H-%M-%S)"
    if [ -n "$CLI_LOG_FILE" ]; then
        ERROR_LOG="$CLI_LOG_FILE"
        mkdir -p "$(dirname "$ERROR_LOG")" >/dev/null 2>&1 || true
    else
        ERROR_LOG="$LOG_DIR/backup_${TIMESTAMP}.log"
    fi

    if ! touch "$ERROR_LOG" >/dev/null 2>&1; then
        fallback_log_dir="/tmp/$APP_NAME/logs"
        mkdir -p "$fallback_log_dir" >/dev/null 2>&1 || true
        ERROR_LOG="$fallback_log_dir/backup_${TIMESTAMP}.log"
        if ! touch "$ERROR_LOG" >/dev/null 2>&1; then
            echo "Error: Unable to create log file at configured path or fallback path."
            exit 1
        fi
        echo "Warning: Log path not writable. Falling back to $ERROR_LOG."
    fi

    LOCK_FILE="$CONFIG_DIR/.run.lock"
}

acquire_run_lock() {
    local fallback_dir=""
    local fallback_lock=""
    if ! command -v flock >/dev/null 2>&1; then
        handle_missing_dependencies flock
    fi

    if ! ( : >>"$LOCK_FILE" ) 2>/dev/null; then
        fallback_dir="/tmp/$APP_NAME"
        fallback_lock="$fallback_dir/.run.lock"
        mkdir -p "$fallback_dir" >/dev/null 2>&1 || true

        if ! ( : >>"$fallback_lock" ) 2>/dev/null; then
            echo "Error: Unable to create lock file '$LOCK_FILE' (fallback '$fallback_lock' also failed)."
            exit 1
        fi

        LOCK_FILE="$fallback_lock"
        echo "Warning: Lock file path not writable. Falling back to $LOCK_FILE."
    fi

    exec 9>>"$LOCK_FILE"

    if flock -n 9; then
        LOCK_ACQUIRED=1
        printf '%s\n' "$$" 1>&9
        return 0
    fi

    echo "Error: Another backup run is already active."
    exit 1
}

release_run_lock() {
    if [ "$LOCK_ACQUIRED" -eq 1 ]; then
        flock -u 9 >/dev/null 2>&1 || true
        exec 9>&- || true
        LOCK_ACQUIRED=0
    fi
}

run_interruptible() {
    "$@" &
    wait $!
}

on_exit() {
    local code="$?"
    cleanup_tmp || true
    unmount_ios_device || true
    release_run_lock || true
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        emit_json_status "$code"
    fi
    exit "$code"
}

handle_copy_failure() {
    local src="$1"
    local target="$2"
    local needed_bytes="${3:-0}"
    local free_now=0

    ERROR_COUNT=$((ERROR_COUNT + 1))

    free_now="$(df -PB1 "$DEST_DIR" | awk 'NR==2 {print $4}')"
    if [ -n "$free_now" ] && [ "$free_now" -lt "$needed_bytes" ]; then
        DISK_FULL_ABORTED=1
        printf 'Error: Aborting due to insufficient disk space during backup. src=%s target=%s required=%s available=%s\n' \
            "$src" "$target" "$(human_bytes "$needed_bytes")" "$(human_bytes "$free_now")" >> "$ERROR_LOG"
        echo "Error: Disk space ran out during backup. Stopping run."
    fi
}
