# shellcheck shell=bash
# iphone.sh — iPhone backup, restore, and encryption management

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
        if [ "$AUTO_YES" -eq 1 ]; then
            password="${IPHONE_BACKUP_PASSWORD:-}"
            if [ -z "$password" ]; then
                echo "Error: Encryption requires IPHONE_BACKUP_PASSWORD in non-interactive mode."
                exit 1
            fi
        else
            while true; do
                read -r -s -p "Set backup password: " password
                echo ""
                if [ -z "$password" ]; then
                    echo "Password must not be empty. Try again."
                    continue
                fi
                read -r -s -p "Confirm backup password: " password_confirm
                echo ""
                if [ "$password" != "$password_confirm" ]; then
                    echo "Passwords do not match. Try again."
                    continue
                fi
                break
            done
        fi
        echo "Enabling encrypted iOS device backup on device..."
        run_interruptible idevicebackup2 -u "$udid" encryption on "$password" >>"$ERROR_LOG" 2>&1 || {
            echo "Error: Failed to enable encrypted backup on device."
            exit 1
        }
    else
        if ! is_true_word "$current"; then
            return 0
        fi
        if [ "$AUTO_YES" -eq 1 ]; then
            password="${IPHONE_BACKUP_PASSWORD:-}"
            if [ -z "$password" ]; then
                echo "Error: Disabling encryption requires IPHONE_BACKUP_PASSWORD in non-interactive mode."
                exit 1
            fi
        else
            while true; do
                read -r -s -p "Current backup password to disable encryption: " password
                echo ""
                if [ -n "$password" ]; then
                    break
                fi
                echo "Password must not be empty. Try again."
            done
        fi
        echo "Disabling encrypted iOS device backup on device..."
        run_interruptible idevicebackup2 -u "$udid" encryption off "$password" >>"$ERROR_LOG" 2>&1 || {
            echo "Error: Failed to disable backup encryption on device."
            exit 1
        }
    fi
}

# ---- Wizard step functions (return 0=forward, 1=back) ----

_step_iphone_backup_dir() {
    if [ -f "$DEVICE_BACKUP_ROOT_FILE" ]; then
        backup_root="$(sed -n '1p' "$DEVICE_BACKUP_ROOT_FILE")"
    else
        backup_root="$DEVICE_BACKUP_ROOT_DEFAULT"
    fi

    if [ -n "$CLI_DEST_DIR" ]; then
        backup_root="$CLI_DEST_DIR"
    elif [ "$AUTO_YES" -eq 1 ]; then
        : # use saved or default backup_root
    else
        local backup_root_input=""
        echo ""
        read -r -e -i "$backup_root" -p "Backup directory (b=back): " backup_root_input
        if is_back_request "${backup_root_input:-}"; then
            return 1
        fi
        backup_root="${backup_root_input:-$backup_root}"
    fi
    backup_root="${backup_root%/}"

    map_backup_kind "iphone"
    SUMMARY_BACKUP_KIND="iphone"
    return 0
}

_step_iphone_device_mode() {
    if [ -n "$CLI_IPHONE_MODE" ]; then
        map_iphone_mode "$CLI_IPHONE_MODE"
    elif [ "$AUTO_YES" -eq 1 ]; then
        map_iphone_mode "update"
    else
        echo ""
        echo "Select iOS device mode:"
        echo "  1) Full backup (replaces old backup for this iOS device)"
        echo "  2) Backup update (incremental)"
        echo "  3) Restore from an existing backup set"
        read -r -p "Please choose [1/2/3/b, default 2]: " IPHONE_MODE_INPUT
        if is_back_request "${IPHONE_MODE_INPUT:-}"; then
            return 1
        fi
        IPHONE_MODE_INPUT=${IPHONE_MODE_INPUT:-2}
        map_iphone_mode "$IPHONE_MODE_INPUT"
    fi
    return 0
}

_step_iphone_encryption() {
    if [ -n "$CLI_IPHONE_ENCRYPTION" ]; then
        map_iphone_encryption "$CLI_IPHONE_ENCRYPTION"
    elif [ "$AUTO_YES" -eq 1 ]; then
        map_iphone_encryption "encrypted"
    else
        echo ""
        echo "Select iOS device backup encryption:"
        echo "  1) Encrypted (recommended)"
        echo "  2) Unencrypted"
        read -r -p "Please choose [1/2/b, default 1]: " IPHONE_ENC_INPUT
        if is_back_request "${IPHONE_ENC_INPUT:-}"; then
            return 1
        fi
        IPHONE_ENC_INPUT=${IPHONE_ENC_INPUT:-1}
        map_iphone_encryption "$IPHONE_ENC_INPUT"
    fi
    return 0
}

run_ios_device_backup() {
    local required=(idevicebackup2 idevice_id ideviceinfo mkdir rm sed find date)
    local missing=()
    local cmd=""
    local devices=()
    local selected_udid=""
    local device_name=""
    local backup_root=""
    local backup_dir=""
    local mode_file=""
    local existing_mode=""
    local known_mode=0
    local selected_alias=""

    for cmd in "${required[@]}"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
        fi
    done

    if [ "${#missing[@]}" -gt 0 ]; then
        handle_missing_dependencies "${missing[@]}"
    fi

    local wizard_state="backup_dir"
    while true; do
        case "$wizard_state" in
            backup_dir)
                if _step_iphone_backup_dir; then
                    wizard_state="device_mode"
                else
                    return 42  # back to backup-kind
                fi ;;
            device_mode)
                if _step_iphone_device_mode; then
                    if [ "$IPHONE_BACKUP_MODE" = "restore" ]; then
                        if [ -n "$CLI_IPHONE_ENCRYPTION" ]; then
                            echo "Error: --iphone-encryption cannot be combined with restore mode."
                            exit 1
                        fi
                        run_ios_device_restore
                    fi
                    wizard_state="encryption"
                else
                    wizard_state="backup_dir"
                fi ;;
            encryption)
                if _step_iphone_encryption; then
                    break  # wizard done
                else
                    wizard_state="device_mode"
                fi ;;
        esac
    done

    while IFS= read -r line; do
        [ -n "$line" ] && devices+=("$line")
    done < <(idevice_id -l 2>>"$ERROR_LOG" || true)

    if [ "$AUTO_YES" -ne 1 ]; then
        for dev in "${devices[@]}"; do
            prompt_udid_alias_for_missing "$dev"
        done
        if [ "${#devices[@]}" -gt 0 ] && confirm_yes_no "Open UDID alias management?" 0; then
            manage_udid_aliases_interactive "${devices[@]}"
        fi
    fi

    selected_udid="$(require_single_usb_device "iOS device backup")"
    if [ -n "$CLI_UDID" ]; then
        validate_udid_value "$CLI_UDID"
        if [ "$CLI_UDID" != "$selected_udid" ]; then
            echo "Error: --udid '$CLI_UDID' does not match the only connected USB device '$selected_udid'."
            exit 1
        fi
    fi

    validate_udid_value "$selected_udid"
    require_device_unlocked "$selected_udid"

    device_name="$(ideviceinfo -u "$selected_udid" -k DeviceName 2>>"$ERROR_LOG" || echo "Unknown iOS device")"
    backup_dir="$backup_root/$selected_udid"
    mode_file="$backup_root/.${selected_udid}.mode"

    echo "Selected iOS device: $device_name"
    selected_alias="$(udid_alias_get "$selected_udid" 2>/dev/null || true)"
    if [ -n "$selected_alias" ]; then
        echo "Alias: $selected_alias"
    fi
    echo "UDID: $selected_udid"
    echo "Backup root: $backup_root"
    echo "Backup set: $backup_dir"
    echo "Mode: $IPHONE_MODE_LABEL"
    echo "Encryption: $IPHONE_ENCRYPTION_MODE"
    echo "Note: iOS device backup data is stored in idevicebackup2 format for iTunes/Finder compatibility."
    SUMMARY_MODE="$IPHONE_BACKUP_MODE"
    SUMMARY_DETECT="none"
    SUMMARY_DEST="$backup_dir"

    if [ "$IPHONE_BACKUP_MODE" = "update" ]; then
        if [ ! -f "$backup_dir/Manifest.db" ] && [ ! -f "$backup_dir/Manifest.mbdb" ]; then
            if idevicebackup2 -u "$selected_udid" info "$backup_dir" >>"$ERROR_LOG" 2>&1; then
                echo "Note: Existing backup validated via idevicebackup2 info."
            else
                echo "Error: No existing full backup for this iOS device. Incremental update is not possible."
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
            echo "Error: Existing backup is '$existing_mode' but requested '$IPHONE_ENCRYPTION_MODE'."
            echo "Create a new full backup to switch encryption mode."
            exit 1
        elif [ "$known_mode" -eq 0 ]; then
            echo "Warning: Existing encryption metadata not found. Proceeding based on current device encryption state."
            printf 'Warning: Missing/invalid encryption metadata for %s\n' "$selected_udid" >> "$ERROR_LOG"
        fi
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "Dry-run: iOS device backup checks completed. No backup/encryption changes were executed."
        exit 0
    fi

    if ! mkdir -p "$backup_root" >/dev/null 2>&1; then
        backup_root="/tmp/$APP_NAME-device-backups"
        mkdir -p "$backup_root"
        echo "Warning: Backup root not writable. Falling back to $backup_root."
    fi
    echo "$backup_root" > "$DEVICE_BACKUP_ROOT_FILE"
    backup_dir="$backup_root/$selected_udid"
    mode_file="$backup_root/.${selected_udid}.mode"

    # Pre-flight disk space check
    local device_total=""
    local device_avail=""
    local device_used=0
    local host_free=0
    local existing_backup_size=0
    local estimated_bytes=0
    local estimated_human=""
    local host_free_human=""

    device_total="$(ideviceinfo -u "$selected_udid" -q com.apple.disk_usage -k TotalDataCapacity 2>/dev/null || true)"
    device_avail="$(ideviceinfo -u "$selected_udid" -q com.apple.disk_usage -k TotalDataAvailable 2>/dev/null || true)"

    if [ -n "$device_total" ] && [ -n "$device_avail" ] && [ "$device_total" -gt 0 ] 2>/dev/null; then
        device_used=$((device_total - device_avail))
        host_free="$(df -PB1 "$backup_root" | awk 'NR==2 {print $4}')"

        if [ "$IPHONE_BACKUP_MODE" = "update" ] && [ -d "$backup_dir" ]; then
            existing_backup_size="$(du -sb "$backup_dir" 2>/dev/null | awk '{print $1}')"
            existing_backup_size="${existing_backup_size:-0}"
            # Incremental: estimate 10% of device data as delta, minimum 1 GiB
            estimated_bytes=$((device_used / 10))
            if [ "$estimated_bytes" -lt 1073741824 ]; then
                estimated_bytes=1073741824
            fi
        else
            # Full backup: estimate device used data (backup is typically smaller
            # due to excluded system files, but this is a safe upper bound)
            estimated_bytes="$device_used"
        fi

        estimated_human="$(human_bytes "$estimated_bytes")"
        host_free_human="$(human_bytes "$host_free")"

        echo ""
        echo "Disk space check:"
        echo " - Device data used:  $(human_bytes "$device_used")"
        if [ "$IPHONE_BACKUP_MODE" = "update" ] && [ "$existing_backup_size" -gt 0 ]; then
            echo " - Existing backup:   $(human_bytes "$existing_backup_size")"
        fi
        echo " - Estimated need:    $estimated_human"
        echo " - Available on host: $host_free_human"

        if [ "$host_free" -lt "$estimated_bytes" ]; then
            echo ""
            echo "Warning: Available disk space may be insufficient for this backup."
            echo " - Estimated:  $estimated_human"
            echo " - Available:  $host_free_human"
            printf 'Warning: Preflight low-space for device backup. estimated=%s available=%s\n' \
                "$estimated_human" "$host_free_human" >> "$ERROR_LOG"

            if [ "$ALLOW_LOW_SPACE" -eq 1 ]; then
                echo "Continuing despite low-space warning due to --allow-low-space."
            elif [ "$AUTO_YES" -eq 1 ]; then
                echo "Error: Non-interactive run hit low-space warning. Use --allow-low-space to continue."
                printf 'Error: Non-interactive abort due to low-space without --allow-low-space.\n' >> "$ERROR_LOG"
                exit 1
            elif ! confirm_yes_no "Continue anyway?" 0; then
                echo "Operation canceled."
                exit 1
            fi
        fi
    else
        echo "Note: Could not query device storage info. Skipping disk space pre-check."
        printf 'Note: disk_usage query returned empty (total=%s avail=%s)\n' \
            "${device_total:-empty}" "${device_avail:-empty}" >> "$ERROR_LOG"
    fi

    ensure_device_encryption_mode "$selected_udid" "$IPHONE_ENCRYPTION_MODE"

    if [ "$IPHONE_BACKUP_MODE" = "full" ]; then
        if [ -d "$backup_dir" ]; then
            echo "Replacing existing full backup for this iOS device..."
            rm -rf "$backup_dir"
        fi
        mkdir -p "$backup_dir"
        echo "Starting full iOS device backup..."
        run_interruptible idevicebackup2 -u "$selected_udid" backup --full "$backup_dir" 2>>"$ERROR_LOG"
    else
        echo "Starting incremental iOS device backup update..."
        run_interruptible idevicebackup2 -u "$selected_udid" backup "$backup_dir" 2>>"$ERROR_LOG"
    fi

    echo "$IPHONE_ENCRYPTION_MODE" > "$mode_file"
    echo "iOS device backup completed."
    echo "Backup folder: $backup_dir"
    echo "Error details/warnings: $ERROR_LOG"
    SUMMARY_TOTAL_FILES=0
    SUMMARY_COPIED=0
    SUMMARY_SKIPPED=0
    SUMMARY_ERRORS=0
    SUMMARY_DISK_FULL=0
    SUMMARY_METADATA_SET=0
    SUMMARY_METADATA_MISSING=0
    SUMMARY_METADATA_FAIL=0
    exit 0
}

run_ios_device_restore() {
    local required=(idevicebackup2 idevice_id ideviceinfo sed date find)
    local missing=()
    local cmd=""
    local devices=()
    local backup_udids=()
    local selected_udid=""
    local device_name=""
    local backup_root=""
    local restore_dir=""
    local maybe_udid=""
    local dev=""
    local answer=""
    local info_ok=0
    local selected_alias=""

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

    map_backup_kind "iphone"
    SUMMARY_BACKUP_KIND="iphone"
    SUMMARY_MODE="restore"
    SUMMARY_DETECT="none"

    while IFS= read -r line; do
        [ -n "$line" ] && devices+=("$line")
    done < <(idevice_id -l 2>>"$ERROR_LOG" || true)

    if [ "$AUTO_YES" -ne 1 ]; then
        for dev in "${devices[@]}"; do
            prompt_udid_alias_for_missing "$dev"
        done
        if confirm_yes_no "Open UDID alias management?" 0; then
            manage_udid_aliases_interactive "${devices[@]}"
        fi
    fi

    if [ -n "$CLI_RESTORE_DIR" ]; then
        restore_dir="${CLI_RESTORE_DIR%/}"
        maybe_udid="$(basename "$restore_dir")"
        if is_probable_udid "$maybe_udid"; then
            backup_udids+=("$maybe_udid")
        fi
    else
        while IFS= read -r line; do
            [ -n "$line" ] && backup_udids+=("$line")
        done < <(list_backup_udids "$backup_root")
    fi

    selected_udid="$(require_single_usb_device "iOS device restore")"
    if [ -n "$CLI_UDID" ]; then
        validate_udid_value "$CLI_UDID"
        if [ "$CLI_UDID" != "$selected_udid" ]; then
            echo "Error: --udid '$CLI_UDID' does not match the only connected device '$selected_udid'."
            exit 1
        fi
    elif [ "$AUTO_YES" -eq 1 ]; then
        if [ "${#backup_udids[@]}" -eq 1 ]; then
            echo "Note: --yes without --udid accepted because exactly one backup UDID is available: ${backup_udids[0]}"
        else
            echo "Error: --yes restore requires --udid unless exactly one backup UDID is available."
            exit 1
        fi
    fi

    if [ -z "$CLI_RESTORE_DIR" ]; then
        if [ "$AUTO_YES" -eq 1 ]; then
            echo "Error: Non-interactive restore requires --restore-dir."
            exit 1
        fi
        read -r -e -p "Please enter restore directory path: " restore_dir
        restore_dir="${restore_dir%/}"
    fi

    if [ -z "$restore_dir" ]; then
        echo "Error: Restore directory is required."
        exit 1
    fi

    if [ ! -d "$restore_dir" ]; then
        echo "Error: Restore directory not found: $restore_dir"
        exit 1
    fi

    maybe_udid="$(basename "$restore_dir")"
    if is_probable_udid "$maybe_udid" && [ "$maybe_udid" != "$selected_udid" ]; then
        echo "Warning: Restore set appears to be for UDID '$maybe_udid', target device is '$selected_udid'."
        if [ "$AUTO_YES" -eq 1 ]; then
            echo "Error: UDID mismatch requires interactive confirmation. Re-run without --yes to confirm."
            exit 1
        fi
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
        echo "Error: '$restore_dir' does not look like a valid idevicebackup2 backup set."
        exit 1
    fi

    require_device_unlocked "$selected_udid"

    device_name="$(ideviceinfo -u "$selected_udid" -k DeviceName 2>>"$ERROR_LOG" || echo "Unknown iOS device")"
    echo "Selected iOS device: $device_name"
    selected_alias="$(udid_alias_get "$selected_udid" 2>/dev/null || true)"
    if [ -n "$selected_alias" ]; then
        echo "Alias: $selected_alias"
    fi
    echo "UDID: $selected_udid"
    echo "Restore set: $restore_dir"
    echo "Note: Restore uses idevicebackup2."
    SUMMARY_DEST="$restore_dir"

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "Dry-run: iOS device restore checks completed. No restore was executed."
        exit 0
    fi

    if [ "$AUTO_YES" -ne 1 ]; then
        read -r -p "Start restore now? This can overwrite data on the iOS device. [y/N]: " answer
        if [[ ! "$answer" =~ ^[Yy]$ ]]; then
            echo "Operation canceled."
            exit 0
        fi
    fi

    echo "Starting iOS device restore..."
    if [ -n "${IPHONE_BACKUP_PASSWORD:-}" ]; then
        run_interruptible idevicebackup2 -u "$selected_udid" restore --password "$IPHONE_BACKUP_PASSWORD" "$restore_dir" 2>>"$ERROR_LOG"
    else
        run_interruptible idevicebackup2 -u "$selected_udid" restore "$restore_dir" 2>>"$ERROR_LOG"
    fi

    echo "iOS device restore completed."
    echo "Restore source: $restore_dir"
    echo "Error details/warnings: $ERROR_LOG"
    SUMMARY_TOTAL_FILES=0
    SUMMARY_COPIED=0
    SUMMARY_SKIPPED=0
    SUMMARY_ERRORS=0
    SUMMARY_DISK_FULL=0
    SUMMARY_METADATA_SET=0
    SUMMARY_METADATA_MISSING=0
    SUMMARY_METADATA_FAIL=0
    exit 0
}
