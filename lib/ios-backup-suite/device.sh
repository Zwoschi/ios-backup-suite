# shellcheck shell=bash
# shellcheck disable=SC2034
# device.sh - device helpers, mappings, and alias management

read_interactive_or_stdin() {
    local prompt="$1"
    local __out_var="$2"
    local answer=""

    if [ -r /dev/tty ]; then
        if ! read -r -p "$prompt" answer < /dev/tty; then
            return 1
        fi
    elif [ -t 0 ]; then
        if ! read -r -p "$prompt" answer; then
            return 1
        fi
    else
        return 1
    fi

    printf -v "$__out_var" '%s' "$answer"
    return 0
}

print_device_connection_help() {
    echo "Device troubleshooting:"
    echo " - Connect the iPhone via USB, unlock it, and tap 'Trust this Computer'."
    echo " - Check pairing: idevicepair validate"
    echo " - If needed: idevicepair pair"
    echo " - List connected devices: idevice_id -l"
}

print_network_connection_help() {
    echo "Network troubleshooting:"
    echo " - Ensure the iPhone is unlocked, trusted, and on the same network."
    echo " - List network-visible devices: idevice_id -n"
    echo " - If none appear, connect once via USB and trust this computer first."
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

        echo "The iOS device appears to be locked. Unlock it to continue."
        if ! read_interactive_or_stdin "Press Enter after unlocking (or type q to cancel): " answer; then
            answer="q"
        fi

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
            echo "Error: No iOS device detected."
            print_device_connection_help
            if ! read_interactive_or_stdin "Press Enter to re-check (or type q to cancel): " answer; then
                answer="q"
            fi
            if [ "$answer" = "q" ] || [ "$answer" = "Q" ]; then
                echo "Operation canceled."
                exit 1
            fi
            continue
        fi

        if [ "${#devices[@]}" -eq 1 ]; then
            printf '%s' "${devices[0]}"
            return 0
        fi

        echo "Warning: Multiple USB iOS devices detected."
        echo "Warning: $purpose requires exactly one connected USB iOS device."
        for dev in "${devices[@]}"; do
            echo " - $(udid_alias_label "$dev")"
        done

        if ! read_interactive_or_stdin "Disconnect additional devices, then press Enter (or q to cancel): " answer; then
            answer="q"
        fi
        if [ "$answer" = "q" ] || [ "$answer" = "Q" ]; then
            echo "Operation canceled."
            exit 1
        fi
    done
}

map_backup_kind() {
    case "$1" in
        media|1) BACKUP_KIND="media" ;;
        iphone|2) BACKUP_KIND="iphone" ;;
        *)
            echo "Error: Invalid backup kind '$1'."
            exit 1
            ;;
    esac
}

map_backup_mode() {
    case "$1" in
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
            echo "Error: Invalid backup mode '$1'. Allowed: 1|2|3."
            exit 1
            ;;
    esac
}

map_detect_mode() {
    case "$1" in
        index|1)
            DETECT_METHOD="index"
            DETECT_LABEL="Index-based"
            ;;
        hash|2)
            DETECT_METHOD="signature"
            DETECT_LABEL="Hash-based (rename-safe)"
            ;;
        *)
            echo "Error: Invalid detection mode '$1'. Allowed: index|hash."
            exit 1
            ;;
    esac
}

map_iphone_mode() {
    case "$1" in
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
            echo "Error: Invalid iOS device mode '$1'. Allowed: full|update|restore."
            exit 1
            ;;
    esac
}

map_iphone_encryption() {
    case "$1" in
        encrypted|1) IPHONE_ENCRYPTION_MODE="encrypted" ;;
        unencrypted|2) IPHONE_ENCRYPTION_MODE="unencrypted" ;;
        *)
            echo "Error: Invalid iOS backup encryption '$1'. Allowed: encrypted|unencrypted."
            exit 1
            ;;
    esac
}

map_media_transport() {
    case "$1" in
        usb|1)
            MEDIA_TRANSPORT="usb"
            MEDIA_TRANSPORT_LABEL="USB"
            ;;
        network|2)
            MEDIA_TRANSPORT="network"
            MEDIA_TRANSPORT_LABEL="Network (Wi-Fi)"
            ;;
        *)
            echo "Error: Invalid media transport '$1'. Allowed: usb|network."
            exit 1
            ;;
    esac
}

is_true_word() {
    case "$1" in
        true|TRUE|True|1|yes|YES|Yes) return 0 ;;
    esac
    return 1
}

udid_matches_supported_format() {
    local udid="$1"
    local hex_compact=""

    if [[ "$udid" =~ ^([0-9A-Fa-f]{40}|[0-9A-Fa-f]{24}|[0-9A-Fa-f]{25}|[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12})$ ]]; then
        return 0
    fi

    if [[ "$udid" =~ ^[0-9A-Fa-f-]+$ ]] && [[ "$udid" != -* ]] && [[ "$udid" != *- ]] && [[ "$udid" != *--* ]]; then
        hex_compact="${udid//-/}"
        if [ "${#hex_compact}" -ge 16 ] && [ "${#hex_compact}" -le 64 ]; then
            return 0
        fi
    fi

    return 1
}

validate_udid_value() {
    if ! udid_matches_supported_format "$1"; then
        echo "Error: Invalid UDID format '$1'."
        exit 1
    fi
}

is_probable_udid() {
    udid_matches_supported_format "$1"
}

normalize_alias_value() {
    local alias="$1"
    alias="${alias//$'\t'/ }"
    alias="$(printf '%s' "$alias" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    printf '%s' "$alias"
}

is_valid_alias_value() {
    [[ "$1" =~ ^[A-Za-z0-9]+$ ]]
}

udid_alias_get() {
    local udid="$1"
    [ -f "$UDID_ALIAS_FILE" ] || return 1

    awk -F '\t' -v u="$udid" '
        $1 == u { print $2; found=1; exit }
        END { if (!found) exit 1 }
    ' "$UDID_ALIAS_FILE"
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

    alias="$(udid_alias_get "$udid" 2>/dev/null || true)"
    if [ -n "$alias" ]; then
        return 0
    fi

    read -r -p "No alias set for $udid. Set alias now? [y/N]: " answer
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

    [ "${#devices[@]}" -gt 0 ] || return 0

    while true; do
        echo ""
        echo "UDID aliases:"
        idx=1
        for target_udid in "${devices[@]}"; do
            echo "  $idx) $(udid_alias_label "$target_udid")"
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

select_network_device_interactive() {
    local __out_var="$1"
    shift
    local devices=("$@")
    local input=""
    local alias_input=""
    local idx=1
    local selected=""

    if [ "${#devices[@]}" -eq 1 ]; then
        printf -v "$__out_var" '%s' "${devices[0]}"
        return 0
    fi

    while true; do
        echo ""
        echo "Network-visible iOS devices:"
        idx=1
        for selected in "${devices[@]}"; do
            echo "  $idx) $(udid_alias_label "$selected")"
            idx=$((idx + 1))
        done
        echo "  a) Add/rename UDID alias"

        read -r -p "Select device [1-${#devices[@]} or a]: " input

        if [ "$input" = "a" ] || [ "$input" = "A" ]; then
            read -r -p "Enter device number to set/rename alias [1-${#devices[@]}]: " alias_input
            if ! [[ "$alias_input" =~ ^[0-9]+$ ]] || [ "$alias_input" -lt 1 ] || [ "$alias_input" -gt "${#devices[@]}" ]; then
                echo "Error: Invalid selection."
                continue
            fi
            prompt_udid_alias_rename "${devices[$((alias_input - 1))]}" || true
            continue
        fi

        if ! [[ "$input" =~ ^[0-9]+$ ]] || [ "$input" -lt 1 ] || [ "$input" -gt "${#devices[@]}" ]; then
            echo "Error: Invalid selection."
            continue
        fi

        selected="${devices[$((input - 1))]}"
        printf -v "$__out_var" '%s' "$selected"
        return 0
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
