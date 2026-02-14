# shellcheck shell=bash
# device.sh — device connection, UDID alias management, mode mapping

# ---- Device helpers ----

print_device_connection_help() {
    echo "Device troubleshooting:"
    echo " - Connect iOS device via USB, unlock it, and tap 'Trust this Computer'."
    echo " - Pairing check: idevicepair validate"
    echo " - If needed: idevicepair pair"
    echo " - Device list: idevice_id -l"
    echo " - Linux permissions: ensure usbmuxd service is running and user has USB access."
}

require_device_unlocked() {
    local udid="$1"
    local answer=""
    local test_result=""

    while true; do
        test_result="$(ideviceinfo -u "$udid" -q com.apple.disk_usage -k TotalDataCapacity 2>/dev/null || true)"
        if [ -n "$test_result" ]; then
            return 0
        fi

        echo "iOS device appears to be locked. Please unlock it to continue."
        if [ "$AUTO_YES" -eq 1 ]; then
            echo "Error: Device must be unlocked for backup operations."
            exit 1
        fi
        read -r -p "Press Enter after unlocking (or type q to cancel): " answer
        if [ "$answer" = "q" ] || [ "$answer" = "Q" ]; then
            echo "Operation canceled."
            exit 1
        fi
    done
}

require_single_usb_device() {
    local purpose="$1"
    local devices=()
    local line=""
    local answer=""
    local dev=""

    while true; do
        devices=()
        while IFS= read -r line; do
            [ -n "$line" ] && devices+=("$line")
        done < <(idevice_id -l 2>>"$ERROR_LOG" || true)

        if [ "${#devices[@]}" -eq 0 ]; then
            echo "Error: No iOS device detected. Connect, unlock, and trust this computer."
            print_device_connection_help
            if [ "$AUTO_YES" -eq 1 ]; then
                exit 1
            fi
            read -r -p "Press Enter to re-check (or type q to cancel): " answer
            if [ "$answer" = "q" ] || [ "$answer" = "Q" ]; then
                echo "Operation canceled."
                exit 1
            fi
            echo "Scanning for USB devices..."
            continue
        fi

        if [ "${#devices[@]}" -eq 1 ]; then
            printf '%s' "${devices[0]}"
            return 0
        fi

        echo "Warning: Multiple iOS devices detected over USB. $purpose requires exactly one connected device."
        echo "Connected devices:"
        for dev in "${devices[@]}"; do
            echo " - $(udid_alias_label "$dev")"
        done
        if [ "$AUTO_YES" -eq 1 ]; then
            echo "Error: Non-interactive run cannot continue with multiple connected iOS devices."
            exit 1
        fi

        read -r -p "Disconnect additional iOS devices, then press Enter to re-check (or type q to cancel): " answer
        if [ "$answer" = "q" ] || [ "$answer" = "Q" ]; then
            echo "Operation canceled."
            exit 1
        fi
    done
}

print_network_connection_help() {
    echo "Network device troubleshooting:"
    echo " - Ensure iOS device is unlocked, trusted, and on the same network."
    echo " - Check network-visible devices: idevice_id -n"
    echo " - If no device appears, connect once via USB and trust this computer first."
    echo " - Wi-Fi discovery requires 'Sync this iPhone over Wi-Fi' to be enabled"
    echo "   in Finder (macOS) or iTunes. This cannot be configured on Linux."
    echo "   If unavailable, use USB transport instead."
}

configure_output_behavior() {
    if [ "$JSON_OUTPUT" -eq 1 ]; then
        exec 1>/dev/null
        return 0
    fi

    case "$LOG_LEVEL" in
        error)
            exec > >(awk '/^Error:|^\{/{print; fflush()}')
            ;;
        warn)
            exec > >(awk '/^Warning:|^Error:|^\{/{print; fflush()}')
            ;;
    esac
}

# ---- Mode mapping ----

map_backup_mode() {
    local input="$1"
    case "$input" in
        1)
            BACKUP_MODE="full"
            OUTPUT_LAYOUT="flat"
            MODE_LABEL="Full copy (flat media folder)"
            ;;
        2)
            BACKUP_MODE="incremental-flat"
            OUTPUT_LAYOUT="flat"
            MODE_LABEL="New media only (flat media folder)"
            ;;
        3)
            BACKUP_MODE="structured"
            OUTPUT_LAYOUT="structured"
            MODE_LABEL="Source-like folder structure (new media only)"
            ;;
        *)
            echo "Error: Invalid mode '$input'. Allowed: 1|2|3."
            exit 1
            ;;
    esac
}

map_detect_mode() {
    local input="$1"
    case "$input" in
        index)
            DETECT_METHOD="index"
            DETECT_LABEL="Index-based"
            ;;
        hash)
            DETECT_METHOD="signature"
            DETECT_LABEL="Hash-based (rename-safe)"
            ;;
        *)
            echo "Error: Invalid --detect-mode '$input'. Allowed: index|hash."
            exit 1
            ;;
    esac
}

map_backup_kind() {
    local input="$1"
    case "$input" in
        media)
            BACKUP_KIND="media"
            ;;
        iphone)
            BACKUP_KIND="iphone"
            ;;
        *)
            echo "Error: Invalid --backup-kind '$input'. Allowed: media|iphone."
            exit 1
            ;;
    esac
}

map_iphone_mode() {
    local input="$1"
    case "$input" in
        full|1)
            IPHONE_BACKUP_MODE="full"
            IPHONE_MODE_LABEL="Full backup"
            ;;
        update|2)
            IPHONE_BACKUP_MODE="update"
            IPHONE_MODE_LABEL="Backup update"
            ;;
        restore|3)
            IPHONE_BACKUP_MODE="restore"
            IPHONE_MODE_LABEL="Restore"
            ;;
        *)
            echo "Error: Invalid --iphone-mode '$input'. Allowed: full|update|restore."
            exit 1
            ;;
    esac
}

map_iphone_encryption() {
    local input="$1"
    case "$input" in
        encrypted|1)
            IPHONE_ENCRYPTION_MODE="encrypted"
            ;;
        unencrypted|2)
            IPHONE_ENCRYPTION_MODE="unencrypted"
            ;;
        *)
            echo "Error: Invalid --iphone-encryption '$input'. Allowed: encrypted|unencrypted."
            exit 1
            ;;
    esac
}

map_media_transport() {
    local input="$1"
    case "$input" in
        usb|1)
            MEDIA_TRANSPORT="usb"
            MEDIA_TRANSPORT_LABEL="USB"
            ;;
        network|2)
            MEDIA_TRANSPORT="network"
            MEDIA_TRANSPORT_LABEL="Network (Wi-Fi)"
            ;;
        *)
            echo "Error: Invalid --media-transport '$input'. Allowed: usb|network."
            exit 1
            ;;
    esac
}

is_true_word() {
    case "$1" in
        true|TRUE|True|1|yes|YES|Yes)
            return 0
            ;;
    esac
    return 1
}

validate_udid_value() {
    local udid="$1"
    # 40 hex: older devices (iPhone X and earlier)
    # 8-16 with dash: newer devices (iPhone XS+), current usbmuxd
    # 24 hex no dash: newer devices, older usbmuxd on Linux
    if [[ ! "$udid" =~ ^([0-9A-Fa-f]{40}|[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{24})$ ]]; then
        echo "Error: Invalid UDID format '$udid'."
        exit 1
    fi
}

is_probable_udid() {
    local value="$1"
    if [[ "$value" =~ ^([0-9A-Fa-f]{40}|[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{24})$ ]]; then
        return 0
    fi
    return 1
}

# ---- UDID alias management ----

normalize_alias_value() {
    local alias="$1"
    alias="${alias//$'\t'/ }"
    alias="$(printf '%s' "$alias" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    printf '%s' "$alias"
}

is_valid_alias_value() {
    local alias="$1"
    [[ "$alias" =~ ^[A-Za-z0-9]+$ ]]
}

udid_alias_get() {
    local udid="$1"
    [ -f "$UDID_ALIAS_FILE" ] || return 1
    awk -F '\t' -v u="$udid" '
        $1 == u { print $2; found=1; exit }
        END { if (!found) exit 1 }
    ' "$UDID_ALIAS_FILE"
}

udid_alias_lookup_by_name() {
    local alias_input="$1"
    local alias=""
    local matches=()
    local line_udid=""
    local line_alias=""
    local line_alias_norm=""

    alias="$(normalize_alias_value "$alias_input")"
    [ -n "$alias" ] || return 1
    [ -f "$UDID_ALIAS_FILE" ] || return 1

    while IFS=$'\t' read -r line_udid line_alias; do
        [ -n "${line_udid:-}" ] || continue
        line_alias_norm="$(normalize_alias_value "$line_alias")"
        if [ "${line_alias_norm,,}" = "${alias,,}" ]; then
            matches+=("$line_udid")
        fi
    done < "$UDID_ALIAS_FILE"

    if [ "${#matches[@]}" -eq 1 ]; then
        printf '%s' "${matches[0]}"
        return 0
    fi
    if [ "${#matches[@]}" -gt 1 ]; then
        echo "Error: Alias '$alias' is ambiguous (multiple UDIDs configured)." >&2
        for line_udid in "${matches[@]}"; do
            echo " - $(udid_alias_label "$line_udid")" >&2
        done
        return 2
    fi
    return 1
}

resolve_udid_or_alias() {
    local input="$1"
    local option_name="$2"
    local resolved=""

    if ! is_probable_udid "$input" && ! is_valid_alias_value "$input"; then
        echo "Error: $option_name alias must contain only letters and digits."
        return 1
    fi

    if resolved="$(udid_alias_lookup_by_name "$input" 2>/dev/null)"; then
        printf '%s' "$resolved"
        return 0
    else
        case "$?" in
            2)
                udid_alias_lookup_by_name "$input" >/dev/null
                return 2
                ;;
        esac
    fi

    if is_probable_udid "$input"; then
        printf '%s' "$input"
        return 0
    fi

    echo "Error: $option_name expects a UDID or a known alias. Alias '$input' was not found." >&2
    echo "Use --set-udid-alias UDID=ALIAS to define one." >&2
    return 1
}

print_udid_alias_list() {
    local devices=()
    local line=""
    local alias=""

    if ! command -v idevice_id >/dev/null 2>&1; then
        echo "Error: Missing required command: idevice_id"
        return 1
    fi

    while IFS= read -r line; do
        [ -n "$line" ] && devices+=("$line")
    done < <(idevice_id -l 2>>"$ERROR_LOG" || true)

    if [ "${#devices[@]}" -eq 0 ]; then
        echo "No connected iOS device UDIDs found."
        return 0
    fi

    for line in "${devices[@]}"; do
        alias="$(udid_alias_get "$line" 2>/dev/null || true)"
        if [ -n "$alias" ]; then
            echo "$line - $alias"
        else
            echo "$line"
        fi
    done
}

udid_alias_set() {
    local udid="$1"
    local alias_raw="$2"
    local alias=""
    local tmp_file=""
    local dir=""
    local existing_udid=""

    alias="$(normalize_alias_value "$alias_raw")"
    if [ -z "$alias" ]; then
        echo "Error: Alias must not be empty."
        return 1
    fi
    if ! is_valid_alias_value "$alias"; then
        echo "Error: Alias must contain only letters and digits."
        return 1
    fi

    existing_udid="$(
        awk -F '\t' -v a="${alias,,}" -v u="$udid" '
            NF >= 2 {
                line_alias=$2
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", line_alias)
                if (tolower(line_alias) == a && $1 != u) {
                    print $1
                    exit
                }
            }
        ' "$UDID_ALIAS_FILE" 2>/dev/null || true
    )"
    if [ -n "$existing_udid" ]; then
        echo "Error: Alias '$alias' is already assigned to UDID '$existing_udid'."
        return 1
    fi

    dir="$(dirname "$UDID_ALIAS_FILE")"
    mkdir -p "$dir" >/dev/null 2>&1 || true
    tmp_file="$(mktemp)"

    if [ -f "$UDID_ALIAS_FILE" ]; then
        awk -F '\t' -v u="$udid" '$1 != u { print $0 }' "$UDID_ALIAS_FILE" > "$tmp_file"
    fi
    printf '%s\t%s\n' "$udid" "$alias" >> "$tmp_file"
    mv "$tmp_file" "$UDID_ALIAS_FILE"
}

udid_alias_label() {
    local udid="$1"
    local alias=""

    alias="$(udid_alias_get "$udid" 2>/dev/null || true)"
    if [ -n "$alias" ]; then
        printf '%s (%s)' "$alias" "$udid"
    else
        printf '%s' "$udid"
    fi
}

prompt_udid_alias_for_missing() {
    local udid="$1"
    local alias=""
    local answer=""
    local entered=""

    if [ "$AUTO_YES" -eq 1 ]; then
        return 0
    fi

    alias="$(udid_alias_get "$udid" 2>/dev/null || true)"
    if [ -n "$alias" ]; then
        return 0
    fi

    read -r -p "No alias set for $(udid_alias_label "$udid"). Set alias now? [y/N]: " answer
    if [[ ! "$answer" =~ ^[Yy]$ ]]; then
        return 0
    fi

    while true; do
        read -r -p "Enter alias for $udid: " entered
        entered="$(normalize_alias_value "$entered")"
        if [ -z "$entered" ]; then
            echo "Alias must not be empty."
            continue
        fi
        if ! is_valid_alias_value "$entered"; then
            echo "Alias must contain only letters and digits."
            continue
        fi
        udid_alias_set "$udid" "$entered" || return 1
        echo "Alias saved: $(udid_alias_label "$udid")"
        return 0
    done
}

prompt_udid_alias_rename() {
    local udid="$1"
    local current=""
    local entered=""

    if [ "$AUTO_YES" -eq 1 ]; then
        echo "Error: Alias rename is interactive only. Use --set-udid-alias UDID=ALIAS."
        return 1
    fi

    current="$(udid_alias_get "$udid" 2>/dev/null || true)"
    if [ -n "$current" ]; then
        echo "Current alias for $udid: $current"
    else
        echo "No alias currently set for $udid."
    fi

    while true; do
        read -r -p "Enter new alias for $udid: " entered
        entered="$(normalize_alias_value "$entered")"
        if [ -z "$entered" ]; then
            echo "Alias must not be empty."
            continue
        fi
        if ! is_valid_alias_value "$entered"; then
            echo "Alias must contain only letters and digits."
            continue
        fi
        udid_alias_set "$udid" "$entered" || return 1
        echo "Alias updated: $(udid_alias_label "$udid")"
        return 0
    done
}

manage_udid_aliases_interactive() {
    local devices=("$@")
    local input=""
    local idx=1
    local target_udid=""

    if [ "$AUTO_YES" -eq 1 ] || [ "${#devices[@]}" -eq 0 ]; then
        return 0
    fi

    while true; do
        echo ""
        echo "UDID aliases:"
        idx=1
        for dev in "${devices[@]}"; do
            echo "  $idx) $(udid_alias_label "$dev")"
            idx=$((idx + 1))
        done
        echo "  q) Continue"
        read -r -p "Select device to set/rename alias [1-${#devices[@]} or q]: " input

        if [ -z "$input" ] || [ "$input" = "q" ] || [ "$input" = "Q" ]; then
            break
        fi
        if ! [[ "$input" =~ ^[0-9]+$ ]] || [ "$input" -lt 1 ] || [ "$input" -gt "${#devices[@]}" ]; then
            echo "Error: Invalid selection."
            continue
        fi

        target_udid="${devices[$((input - 1))]}"
        prompt_udid_alias_rename "$target_udid" || true
    done
}

list_backup_udids() {
    local root="$1"
    local dir=""
    local udid=""

    [ -d "$root" ] || return 0

    while IFS= read -r dir; do
        [ -d "$dir" ] || continue
        if [ ! -f "$dir/Manifest.db" ] && [ ! -f "$dir/Manifest.mbdb" ]; then
            continue
        fi
        udid="$(basename "$dir")"
        if [[ "$udid" =~ ^[A-Za-z0-9-]+$ ]]; then
            printf '%s\n' "$udid"
        fi
    done < <(find "$root" -mindepth 1 -maxdepth 1 -type d -print 2>>"$ERROR_LOG" | sort)
}
