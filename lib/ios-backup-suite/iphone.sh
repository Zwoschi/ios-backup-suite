# shellcheck shell=bash
# iphone.sh - interactive iOS device backup and restore workflow

ensure_device_encryption_mode() {
    local udid="$1"
    local desired="$2"
    local current=""
    local password=""
    local password_confirm=""

    current="$(ideviceinfo -u "$udid" -k WillEncrypt 2>>"$ERROR_LOG" || true)"

    if [ "$desired" = "encrypted" ]; then
        if is_true_word "$current"; then
            return 0
        fi

        password="${IPHONE_BACKUP_PASSWORD:-}"
        if [ -z "$password" ]; then
            while true; do
                read -r -s -p "Set backup password: " password
                echo ""
                if [ -z "$password" ]; then
                    echo "Password must not be empty."
                    continue
                fi

                read -r -s -p "Confirm backup password: " password_confirm
                echo ""
                if [ "$password" != "$password_confirm" ]; then
                    echo "Passwords do not match."
                    continue
                fi
                break
            done
        fi

        echo "Enabling encrypted backup on device..."
        run_interruptible idevicebackup2 -u "$udid" encryption on "$password" >>"$ERROR_LOG" 2>&1 || {
            log_error "Failed to enable encrypted backup on device."
            exit 1
        }
    else
        if ! is_true_word "$current"; then
            return 0
        fi

        password="${IPHONE_BACKUP_PASSWORD:-}"
        if [ -z "$password" ]; then
            while true; do
                read -r -s -p "Current backup password to disable encryption: " password
                echo ""
                [ -n "$password" ] && break
                echo "Password must not be empty."
            done
        fi

        echo "Disabling encrypted backup on device..."
        run_interruptible idevicebackup2 -u "$udid" encryption off "$password" >>"$ERROR_LOG" 2>&1 || {
            log_error "Failed to disable backup encryption on device."
            exit 1
        }
    fi
}

_step_iphone_backup_dir() {
    local backup_root=""
    local backup_root_input=""

    if [ -f "$DEVICE_BACKUP_ROOT_FILE" ]; then
        backup_root="$(sed -n '1p' "$DEVICE_BACKUP_ROOT_FILE")"
    else
        backup_root="$DEVICE_BACKUP_ROOT_DEFAULT"
    fi
    backup_root="$(expand_user_path "$backup_root")"

    echo ""
    read -r -e -i "$backup_root" -p "Backup directory (b=back): " backup_root_input
    if is_back_request "${backup_root_input:-}"; then
        return 1
    fi

    BACKUP_ROOT="${backup_root_input:-$backup_root}"
    BACKUP_ROOT="${BACKUP_ROOT%/}"
    BACKUP_ROOT="$(expand_user_path "$BACKUP_ROOT")"

    map_backup_kind "iphone"
    return 0
}

_step_iphone_device_mode() {
    local input=""

    while true; do
        echo ""
        echo "Select iOS device mode:"
        echo "  1) Full backup (create/replace local backup set)"
        echo "  2) Backup update (incremental, requires existing full backup)"
        echo "  3) Restore from local backup set"

        read_choice "Choose [1/2/3] (Enter=2, b=back): " "2" input
        if is_back_request "$input"; then
            return 1
        fi

        case "$input" in
            1|2|3)
                map_iphone_mode "$input"
                return 0
                ;;
            *)
                echo "Invalid selection. Please enter 1, 2, 3, or b."
                ;;
        esac
    done
}

_step_iphone_encryption() {
    local input=""

    while true; do
        echo ""
        echo "Select iOS backup encryption:"
        echo "  1) Encrypted (recommended, protects sensitive data)"
        echo "  2) Unencrypted (faster, less secure)"

        read_choice "Choose [1/2] (Enter=1, b=back): " "1" input
        if is_back_request "$input"; then
            return 1
        fi

        case "$input" in
            1|2)
                map_iphone_encryption "$input"
                return 0
                ;;
            *)
                echo "Invalid selection. Please enter 1, 2, or b."
                ;;
        esac
    done
}

run_ios_device_backup() {
    local required=(idevicebackup2 idevice_id ideviceinfo mkdir rm sed find date du)
    local missing=()
    local cmd=""

    local devices=()
    local line=""
    local dev=""
    local selected_udid=""
    local selected_alias=""
    local device_name=""

    local backup_dir=""
    local mode_file=""
    local existing_mode=""
    local known_mode=0

    local device_total=""
    local device_avail=""
    local device_used=0
    local host_df_target=""
    local host_free=0
    local estimated_bytes=0
    local estimated_human=""
    local host_free_human=""
    local existing_backup_size=0

    local wizard_state="backup_dir"

    for cmd in "${required[@]}"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
        fi
    done
    if [ "${#missing[@]}" -gt 0 ]; then
        handle_missing_dependencies "${missing[@]}"
    fi

    while true; do
        case "$wizard_state" in
            backup_dir)
                if _step_iphone_backup_dir; then
                    wizard_state="device_mode"
                else
                    return 42
                fi
                ;;
            device_mode)
                if _step_iphone_device_mode; then
                    if [ "$IPHONE_BACKUP_MODE" = "restore" ]; then
                        run_ios_device_restore
                    fi
                    wizard_state="encryption"
                else
                    wizard_state="backup_dir"
                fi
                ;;
            encryption)
                if _step_iphone_encryption; then
                    break
                else
                    wizard_state="device_mode"
                fi
                ;;
        esac
    done

    while IFS= read -r line; do
        [ -n "$line" ] && devices+=("$line")
    done < <(idevice_id -l 2>>"$ERROR_LOG" || true)

    for dev in "${devices[@]}"; do
        prompt_udid_alias_for_missing "$dev"
    done
    if [ "${#devices[@]}" -gt 0 ] && confirm_yes_no "Open device alias manager (optional)?" 0; then
        manage_udid_aliases_interactive "${devices[@]}"
    fi

    selected_udid="$(require_single_usb_device "iOS device backup")"
    validate_udid_value "$selected_udid"
    require_device_unlocked "$selected_udid"

    device_name="$(ideviceinfo -u "$selected_udid" -k DeviceName 2>>"$ERROR_LOG" || echo "Unknown iOS device")"
    backup_dir="$BACKUP_ROOT/$selected_udid"
    mode_file="$BACKUP_ROOT/.${selected_udid}.mode"

    echo "Selected iOS device: $device_name"
    selected_alias="$(udid_alias_get "$selected_udid" 2>/dev/null || true)"
    [ -n "$selected_alias" ] && echo "Alias: $selected_alias"
    echo "UDID: $selected_udid"
    echo "Backup root: $BACKUP_ROOT"
    echo "Backup set: $backup_dir"
    echo "Mode: $IPHONE_MODE_LABEL"
    echo "Encryption: $IPHONE_ENCRYPTION_MODE"

    if [ "$IPHONE_BACKUP_MODE" = "update" ]; then
        if [ ! -f "$backup_dir/Manifest.db" ] && [ ! -f "$backup_dir/Manifest.mbdb" ]; then
            if ! idevicebackup2 -u "$selected_udid" info "$backup_dir" >>"$ERROR_LOG" 2>&1; then
                log_error "No existing full backup for this device. Update is not possible."
                echo "Run a full backup first, then use update mode."
                exit 1
            fi
        fi

        if [ -f "$mode_file" ]; then
            existing_mode="$(sed -n '1p' "$mode_file")"
            known_mode=1
            if [ "$existing_mode" != "encrypted" ] && [ "$existing_mode" != "unencrypted" ]; then
                known_mode=0
            fi
        fi

        if [ "$known_mode" -eq 1 ] && [ "$existing_mode" != "$IPHONE_ENCRYPTION_MODE" ]; then
            log_error "Existing backup uses '$existing_mode' but requested '$IPHONE_ENCRYPTION_MODE'."
            echo "Create a new full backup to switch encryption mode."
            exit 1
        fi
    fi

    if ! mkdir -p "$BACKUP_ROOT" >/dev/null 2>&1; then
        BACKUP_ROOT="/tmp/$APP_NAME-device-backups"
        mkdir -p "$BACKUP_ROOT"
        log_warn "Backup root not writable. Falling back to $BACKUP_ROOT."
    fi

    echo "$BACKUP_ROOT" > "$DEVICE_BACKUP_ROOT_FILE"
    backup_dir="$BACKUP_ROOT/$selected_udid"
    mode_file="$BACKUP_ROOT/.${selected_udid}.mode"

    device_total="$(ideviceinfo -u "$selected_udid" -q com.apple.disk_usage -k TotalDataCapacity 2>/dev/null || true)"
    device_avail="$(ideviceinfo -u "$selected_udid" -q com.apple.disk_usage -k TotalDataAvailable 2>/dev/null || true)"

    if [ -n "$device_total" ] && [ -n "$device_avail" ] && [ "$device_total" -gt 0 ] 2>/dev/null; then
        device_used=$((device_total - device_avail))

        host_df_target="$BACKUP_ROOT"
        while [ ! -d "$host_df_target" ]; do
            host_df_target="$(dirname "$host_df_target")"
            [ "$host_df_target" = "/" ] && break
        done
        host_free="$(df -PB1 "$host_df_target" | awk 'NR==2 {print $4}')"

        if [ "$IPHONE_BACKUP_MODE" = "update" ] && [ -d "$backup_dir" ]; then
            existing_backup_size="$(du -sb "$backup_dir" 2>/dev/null | awk '{print $1}')"
            existing_backup_size="${existing_backup_size:-0}"
            estimated_bytes=$((device_used / 10))
            [ "$estimated_bytes" -lt 1073741824 ] && estimated_bytes=1073741824
        else
            estimated_bytes="$device_used"
        fi

        estimated_human="$(human_bytes "$estimated_bytes")"
        host_free_human="$(human_bytes "$host_free")"

        echo ""
        echo "Disk space check:"
        echo " - Estimated need:    $estimated_human"
        echo " - Available on host: $host_free_human"

        if [ "$host_free" -lt "$estimated_bytes" ]; then
            log_warn "Available disk space may be insufficient for this backup."
            if ! confirm_yes_no "Continue anyway?" 0; then
                echo "Operation canceled."
                exit 1
            fi
        fi
    else
        log_warn "Could not query device storage info. Skipping preflight disk check."
    fi

    ensure_device_encryption_mode "$selected_udid" "$IPHONE_ENCRYPTION_MODE"

    if [ "$IPHONE_BACKUP_MODE" = "full" ]; then
        if [ -d "$backup_dir" ]; then
            echo "Replacing existing full backup for this iOS device..."
            rm -rf "$backup_dir"
        fi
        mkdir -p "$backup_dir"
        echo "Starting full iOS backup..."
        run_interruptible idevicebackup2 -u "$selected_udid" backup --full "$backup_dir" 2>>"$ERROR_LOG"
    else
        echo "Starting incremental iOS backup update..."
        run_interruptible idevicebackup2 -u "$selected_udid" backup "$backup_dir" 2>>"$ERROR_LOG"
    fi

    echo "$IPHONE_ENCRYPTION_MODE" > "$mode_file"

    echo "iOS device backup completed."
    echo "Backup folder: $backup_dir"
    echo "Log file: $ERROR_LOG"
    exit 0
}

run_ios_device_restore() {
    local required=(idevicebackup2 idevice_id ideviceinfo sed date find)
    local missing=()
    local cmd=""

    local devices=()
    local line=""
    local dev=""
    local selected_udid=""
    local selected_alias=""
    local device_name=""

    local backup_root=""
    local restore_dir=""
    local maybe_udid=""
    local answer=""
    local info_ok=0

    for cmd in "${required[@]}"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
        fi
    done
    if [ "${#missing[@]}" -gt 0 ]; then
        handle_missing_dependencies "${missing[@]}"
    fi

    if [ -f "$DEVICE_BACKUP_ROOT_FILE" ]; then
        backup_root="$(sed -n '1p' "$DEVICE_BACKUP_ROOT_FILE")"
    else
        backup_root="$DEVICE_BACKUP_ROOT_DEFAULT"
    fi
    backup_root="$(expand_user_path "$backup_root")"

    while IFS= read -r line; do
        [ -n "$line" ] && devices+=("$line")
    done < <(idevice_id -l 2>>"$ERROR_LOG" || true)

    for dev in "${devices[@]}"; do
        prompt_udid_alias_for_missing "$dev"
    done
    if [ "${#devices[@]}" -gt 0 ] && confirm_yes_no "Open device alias manager (optional)?" 0; then
        manage_udid_aliases_interactive "${devices[@]}"
    fi

    selected_udid="$(require_single_usb_device "iOS device restore")"
    validate_udid_value "$selected_udid"

    read -r -e -p "Restore source directory path: " restore_dir
    restore_dir="${restore_dir%/}"
    restore_dir="$(expand_user_path "$restore_dir")"

    if [ -z "$restore_dir" ]; then
        log_error "Restore directory is required."
        exit 1
    fi

    if [ ! -d "$restore_dir" ]; then
        log_error "Restore directory not found: $restore_dir"
        exit 1
    fi

    maybe_udid="$(basename "$restore_dir")"
    if is_probable_udid "$maybe_udid" && [ "$maybe_udid" != "$selected_udid" ]; then
        log_warn "Restore set appears to be for UDID '$maybe_udid', target is '$selected_udid'."
        if ! confirm_yes_no "Continue restore despite UDID mismatch?" 0; then
            echo "Operation canceled."
            exit 1
        fi
    fi

    if [ -f "$restore_dir/Manifest.db" ] || [ -f "$restore_dir/Manifest.mbdb" ]; then
        info_ok=1
    elif idevicebackup2 -u "$selected_udid" info "$restore_dir" >>"$ERROR_LOG" 2>&1; then
        info_ok=1
    fi

    if [ "$info_ok" -ne 1 ]; then
        log_error "'$restore_dir' does not look like a valid idevicebackup2 backup set."
        echo "Select a directory that contains Manifest.db or Manifest.mbdb."
        exit 1
    fi

    require_device_unlocked "$selected_udid"

    device_name="$(ideviceinfo -u "$selected_udid" -k DeviceName 2>>"$ERROR_LOG" || echo "Unknown iOS device")"
    selected_alias="$(udid_alias_get "$selected_udid" 2>/dev/null || true)"

    echo "Selected iOS device: $device_name"
    [ -n "$selected_alias" ] && echo "Alias: $selected_alias"
    echo "UDID: $selected_udid"
    echo "Restore set: $restore_dir"

    read -r -p "Start restore now? This can overwrite data on the iOS device. [y/N]: " answer
    if [[ ! "$answer" =~ ^[Yy]$ ]]; then
        echo "Operation canceled."
        exit 0
    fi

    echo "Starting iOS device restore..."
    if [ -n "${IPHONE_BACKUP_PASSWORD:-}" ]; then
        run_interruptible idevicebackup2 -u "$selected_udid" restore --password "$IPHONE_BACKUP_PASSWORD" "$restore_dir" 2>>"$ERROR_LOG"
    else
        run_interruptible idevicebackup2 -u "$selected_udid" restore "$restore_dir" 2>>"$ERROR_LOG"
    fi

    echo "iOS device restore completed."
    echo "Restore source: $restore_dir"
    echo "Log file: $ERROR_LOG"
    exit 0
}
