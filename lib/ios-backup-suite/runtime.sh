# shellcheck shell=bash
# shellcheck disable=SC2034
# runtime.sh - runtime lifecycle and locking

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
        echo "Warning: Config directory under HOME is not writable."
        echo "Warning: Using temporary paths under /tmp (settings are not persistent)."
    fi

    TIMESTAMP="$(date +%Y-%m-%d_%H-%M-%S)"
    ERROR_LOG="$LOG_DIR/backup_${TIMESTAMP}.log"

    if ! touch "$ERROR_LOG" >/dev/null 2>&1; then
        fallback_log_dir="/tmp/$APP_NAME/logs"
        mkdir -p "$fallback_log_dir" >/dev/null 2>&1 || true
        ERROR_LOG="$fallback_log_dir/backup_${TIMESTAMP}.log"
        if ! touch "$ERROR_LOG" >/dev/null 2>&1; then
            echo "Error: Unable to create log file."
            exit 1
        fi
        echo "Warning: Default log path is not writable. Using: $ERROR_LOG"
    fi

    LOCK_FILE="$CONFIG_DIR/.run.lock"
}

acquire_run_lock() {
    local fallback_dir=""
    local fallback_lock=""

    if ! command -v flock >/dev/null 2>&1; then
        echo "Error: Missing required command: flock"
        exit 1
    fi

    if ! ( : >>"$LOCK_FILE" ) 2>/dev/null; then
        fallback_dir="/tmp/$APP_NAME"
        fallback_lock="$fallback_dir/.run.lock"
        mkdir -p "$fallback_dir" >/dev/null 2>&1 || true

        if ! ( : >>"$fallback_lock" ) 2>/dev/null; then
            echo "Error: Unable to create lock file '$LOCK_FILE'."
            exit 1
        fi

        LOCK_FILE="$fallback_lock"
        echo "Warning: Default lock path is not writable. Using: $LOCK_FILE"
    fi

    exec 9>>"$LOCK_FILE"

    if flock -n 9; then
        LOCK_ACQUIRED=1
        printf '%s\n' "$$" 1>&9
        return 0
    fi

    echo "Error: Another backup run is already active."
    echo "Close the other run first, then try again."
    exit 1
}

release_run_lock() {
    if [ "$LOCK_ACQUIRED" -eq 1 ]; then
        flock -u 9 >/dev/null 2>&1 || true
        exec 9>&- || true
        LOCK_ACQUIRED=0
    fi
}

terminate_interruptible_child() {
    local child_pid="$1"
    local was_paused="${2:-0}"
    local i=0

    if [ "$was_paused" -eq 1 ]; then
        # A stopped process will not react to TERM until it is continued.
        kill -CONT "$child_pid" 2>/dev/null || true
    fi

    kill "$child_pid" 2>/dev/null || true

    for ((i = 0; i < 20; i++)); do
        if ! kill -0 "$child_pid" 2>/dev/null; then
            return 0
        fi
        sleep 0.1
    done

    kill -KILL "$child_pid" 2>/dev/null || true
    return 0
}

run_interruptible() {
    local child_pid=""
    local answer=""
    local paused=0

    "$@" &
    child_pid=$!

    if [ -t 0 ] && [ -r /dev/tty ]; then
        echo "Transfer controls: type 'p' + Enter to pause/resume, 'q' + Enter to cancel."
        while kill -0 "$child_pid" 2>/dev/null; do
            if read -r -t 0.2 answer < /dev/tty; then
                case "$answer" in
                    p|P)
                        if [ "$paused" -eq 0 ]; then
                            kill -STOP "$child_pid" 2>/dev/null || true
                            paused=1
                            echo "Transfer paused. Type 'p' + Enter to resume, or 'q' + Enter to cancel."
                        else
                            kill -CONT "$child_pid" 2>/dev/null || true
                            paused=0
                            echo "Transfer resumed."
                        fi
                        ;;
                    q|Q)
                        terminate_interruptible_child "$child_pid" "$paused"
                        wait "$child_pid" 2>/dev/null || true
                        echo "Operation canceled by user."
                        echo "To continue, start the same operation again."
                        return 130
                        ;;
                esac
            fi
        done
    fi

    wait "$child_pid"
}

on_exit() {
    local code="$?"
    cleanup_tmp || true
    unmount_ios_device || true
    release_run_lock || true
    exit "$code"
}
