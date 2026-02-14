# shellcheck shell=bash
# media.sh — media backup workflow: conversion, Live Photo, copy loop

# ---- Conversion helpers ----

build_live_photo_still_index() {
    local entry file rel_path ext cid

    LIVE_PHOTO_IMAGE_IDS=()
    LIVE_PHOTO_VIDEO_PATHS=()

    while IFS= read -r -d '' entry; do
        file="${entry#*$'\t'}"
        rel_path="${file#${MOUNT_POINT}/}"
        ext="$(lower_ext_from_path "$rel_path")"
        case "$ext" in
            heic|heif|jpg|jpeg)
                if [ "$CONVERT_COMPATIBLE" -eq 1 ] && [ "$LIVE_PHOTO_JPEG_ONLY" -eq 1 ]; then
                    cid="$(exiftool -s3 -ContentIdentifier -Keys:ContentIdentifier "$file" 2>>"$ERROR_LOG" | awk 'NF {print; exit}')"
                    if [ -n "$cid" ]; then
                        LIVE_PHOTO_IMAGE_IDS["$cid"]=1
                    fi
                fi
                ;;
        esac
    done < "$TMP_LIST"

    if [ "$CONVERT_COMPATIBLE" -eq 1 ] && [ "$LIVE_PHOTO_JPEG_ONLY" -eq 1 ] && [ "${#LIVE_PHOTO_IMAGE_IDS[@]}" -gt 0 ]; then
        while IFS= read -r -d '' entry; do
            file="${entry#*$'\t'}"
            rel_path="${file#${MOUNT_POINT}/}"
            ext="$(lower_ext_from_path "$rel_path")"
            case "$ext" in
                mov|mp4|m4v)
                    cid="$(exiftool -s3 -ContentIdentifier -Keys:ContentIdentifier "$file" 2>>"$ERROR_LOG" | awk 'NF {print; exit}')"
                    if [ -n "$cid" ] && [ "${LIVE_PHOTO_IMAGE_IDS[$cid]+x}" = "x" ]; then
                        LIVE_PHOTO_VIDEO_PATHS["$rel_path"]=1
                    fi
                    ;;
            esac
        done < "$TMP_LIST"
    fi
}

video_needs_transcode() {
    local abs_file="$1"
    local codec=""
    if [ "${VIDEO_TRANSCODE_CACHE[$abs_file]+x}" = "x" ]; then
        [ "${VIDEO_TRANSCODE_CACHE[$abs_file]}" = "1" ] && return 0
        return 1
    fi

    codec="$(ffprobe -v error -select_streams v:0 -show_entries stream=codec_name -of default=noprint_wrappers=1:nokey=1 "$abs_file" 2>>"$ERROR_LOG" | sed -n '1p')"
    case "${codec,,}" in
        hevc|h265)
            VIDEO_TRANSCODE_CACHE["$abs_file"]=1
            return 0
            ;;
        *)
            VIDEO_TRANSCODE_CACHE["$abs_file"]=0
            return 1
            ;;
    esac
}

converted_rel_path_or_skip() {
    local abs_file="$1"
    local rel_path="$2"
    local ext

    if [ "$CONVERT_COMPATIBLE" -ne 1 ]; then
        printf '%s' "$rel_path"
        return 0
    fi

    ext="$(lower_ext_from_path "$rel_path")"
    case "$ext" in
        heic|heif)
            replace_extension "$rel_path" "jpg"
            return 0
            ;;
        mov|mp4|m4v)
            if [ "$LIVE_PHOTO_JPEG_ONLY" -eq 1 ]; then
                if [ "${LIVE_PHOTO_VIDEO_PATHS[$rel_path]+x}" = "x" ]; then
                    printf '__SKIP__'
                    return 0
                fi
            fi
            if video_needs_transcode "$abs_file"; then
                replace_extension "$rel_path" "mp4"
            else
                printf '%s' "$rel_path"
            fi
            return 0
            ;;
        *)
            printf '%s' "$rel_path"
            return 0
            ;;
    esac
}

copy_or_convert_media() {
    local src="$1"
    local target="$2"
    local rel_out="$3"
    local src_ext

    if [ "$CONVERT_COMPATIBLE" -ne 1 ]; then
        cp -p "$src" "$target"
        return $?
    fi

    src_ext="$(lower_ext_from_path "$src")"
    case "$src_ext" in
        heic|heif)
            ffmpeg -y -loglevel error -i "$src" -frames:v 1 -q:v 2 "$target" >>"$ERROR_LOG" 2>&1
            return $?
            ;;
        mov|mp4|m4v)
            if video_needs_transcode "$src"; then
                ffmpeg -y -loglevel error -i "$src" -map 0:v:0 -map 0:a? -c:v libx264 -preset medium -crf 18 -c:a aac -b:a 192k -movflags +faststart "$target" >>"$ERROR_LOG" 2>&1
                return $?
            fi
            cp -p "$src" "$target"
            return $?
            ;;
        *)
            cp -p "$src" "$target"
            return $?
            ;;
    esac
}

get_media_epoch() {
    local src="$1"
    local epoch=""

    epoch="$(exiftool -s3 -d '%s' \
        -DateTimeOriginal \
        -CreateDate \
        -MediaCreateDate \
        -TrackCreateDate \
        "$src" 2>>"$ERROR_LOG" | awk 'NF {print; exit}')"

    if [[ "$epoch" =~ ^[0-9]+$ ]]; then
        printf '%s' "$epoch"
        return 0
    fi
    return 1
}

apply_metadata_mtime() {
    local src="$1"
    local target="$2"
    local epoch=""

    if epoch="$(get_media_epoch "$src")"; then
        if touch -m -d "@$epoch" "$target" 2>>"$ERROR_LOG"; then
            METADATA_MTIME_SET=$((METADATA_MTIME_SET + 1))
        else
            METADATA_MTIME_FAIL=$((METADATA_MTIME_FAIL + 1))
            printf 'Warning: failed to set mtime from metadata: %s\n' "$target" >> "$ERROR_LOG"
        fi
    else
        METADATA_MTIME_MISSING=$((METADATA_MTIME_MISSING + 1))
    fi
}

# ---- Copy loop branch functions ----

_process_file_none() {
    local file="$1" target="$2" src_size_hint="$3"

    if [ -e "$target" ]; then
        SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
    else
        if copy_or_convert_media "$file" "$target" "$REL_PATH_OUT"; then
            COPIED_COUNT=$((COPIED_COUNT + 1))
            apply_metadata_mtime "$file" "$target"
        else
            handle_copy_failure "$file" "$target" "$src_size_hint"
        fi
    fi
}

_process_file_index() {
    local file="$1" target="$2" rel_path="$3" rel_path_out="$4" src_size_hint="$5"

    if [ -n "${KNOWN_REL_PATHS[$rel_path]+x}" ] && [ -e "$target" ]; then
        SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
    elif [ -e "$target" ]; then
        SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
        printf 'Warning: destination exists without matching index state, skipped: %s\n' "$target" >> "$ERROR_LOG"
    else
        if copy_or_convert_media "$file" "$target" "$rel_path_out"; then
            COPIED_COUNT=$((COPIED_COUNT + 1))
            KNOWN_REL_PATHS["$rel_path"]=1
            apply_metadata_mtime "$file" "$target"

            if SRC_SIZE=$(stat -c %s "$file" 2>>"$ERROR_LOG") && \
               SRC_HASH=$(sha256sum "$file" 2>>"$ERROR_LOG" | awk '{print $1}'); then
                printf '%s\t%s\t%s\n' "$rel_path" "$SRC_HASH" "$SRC_SIZE" >> "$SOURCE_INDEX_FILE"
            else
                ERROR_COUNT=$((ERROR_COUNT + 1))
            fi
        else
            handle_copy_failure "$file" "$target" "$src_size_hint"
        fi
    fi
}

_process_file_signature() {
    local file="$1" target="$2" rel_path="$3" rel_path_out="$4" src_size_hint="$5"

    if [ "$CONVERT_COMPATIBLE" -eq 1 ]; then
        _process_file_signature_converted "$file" "$target" "$rel_path" "$rel_path_out" "$src_size_hint"
        return
    fi

    if ! SRC_SIZE=$(stat -c %s "$file" 2>>"$ERROR_LOG"); then
        ERROR_COUNT=$((ERROR_COUNT + 1))
        return
    fi
    if ! SRC_HASH=$(sha256sum "$file" 2>>"$ERROR_LOG" | awk '{print $1}'); then
        ERROR_COUNT=$((ERROR_COUNT + 1))
        return
    fi

    SIG_KEY="${SRC_HASH}|${SRC_SIZE}"
    USED_COUNT=${USED_SIG_COUNT["$SIG_KEY"]:-0}
    HAVE_COUNT=${DEST_SIG_COUNT["$SIG_KEY"]:-0}

    if [ "$USED_COUNT" -lt "$HAVE_COUNT" ]; then
        SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
    elif [ -e "$target" ]; then
        SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
        printf 'Warning: destination path occupied although signature is newly required: %s\n' "$target" >> "$ERROR_LOG"
    else
        if copy_or_convert_media "$file" "$target" "$rel_path_out"; then
            COPIED_COUNT=$((COPIED_COUNT + 1))
            apply_metadata_mtime "$file" "$target"
        else
            handle_copy_failure "$file" "$target" "$src_size_hint"
        fi
    fi

    USED_SIG_COUNT["$SIG_KEY"]=$(( ${USED_SIG_COUNT["$SIG_KEY"]:-0} + 1 ))
}

_process_file_signature_converted() {
    local file="$1" target="$2" rel_path="$3" rel_path_out="$4" src_size_hint="$5"
    local TMP_SIG_FILE=""
    local SIG_SOURCE_FILE="$file"

    case "$(lower_ext_from_path "$file")" in
        heic|heif)
            TMP_SIG_FILE="$(mktemp "/tmp/${APP_NAME}.sig.XXXXXX.jpg")"
            if ! ffmpeg -y -loglevel error -i "$file" -frames:v 1 -q:v 2 "$TMP_SIG_FILE" >>"$ERROR_LOG" 2>&1; then
                rm -f "$TMP_SIG_FILE"
                ERROR_COUNT=$((ERROR_COUNT + 1))
                return
            fi
            SIG_SOURCE_FILE="$TMP_SIG_FILE"
            ;;
        mov|mp4|m4v)
            if video_needs_transcode "$file"; then
                TMP_SIG_FILE="$(mktemp "/tmp/${APP_NAME}.sig.XXXXXX.mp4")"
                if ! ffmpeg -y -loglevel error -i "$file" -map 0:v:0 -map 0:a? -c:v libx264 -preset medium -crf 18 -c:a aac -b:a 192k -movflags +faststart "$TMP_SIG_FILE" >>"$ERROR_LOG" 2>&1; then
                    rm -f "$TMP_SIG_FILE"
                    ERROR_COUNT=$((ERROR_COUNT + 1))
                    return
                fi
                SIG_SOURCE_FILE="$TMP_SIG_FILE"
            fi
            ;;
    esac

    if ! SRC_SIZE=$(stat -c %s "$SIG_SOURCE_FILE" 2>>"$ERROR_LOG"); then
        [ -n "$TMP_SIG_FILE" ] && rm -f "$TMP_SIG_FILE"
        ERROR_COUNT=$((ERROR_COUNT + 1))
        return
    fi
    if ! SRC_HASH=$(sha256sum "$SIG_SOURCE_FILE" 2>>"$ERROR_LOG" | awk '{print $1}'); then
        [ -n "$TMP_SIG_FILE" ] && rm -f "$TMP_SIG_FILE"
        ERROR_COUNT=$((ERROR_COUNT + 1))
        return
    fi

    SIG_KEY="${SRC_HASH}|${SRC_SIZE}"
    USED_COUNT=${USED_SIG_COUNT["$SIG_KEY"]:-0}
    HAVE_COUNT=${DEST_SIG_COUNT["$SIG_KEY"]:-0}

    if [ "$USED_COUNT" -lt "$HAVE_COUNT" ]; then
        SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
        [ -n "$TMP_SIG_FILE" ] && rm -f "$TMP_SIG_FILE"
    elif [ -e "$target" ]; then
        SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
        printf 'Warning: destination path occupied although converted signature is newly required: %s\n' "$target" >> "$ERROR_LOG"
        [ -n "$TMP_SIG_FILE" ] && rm -f "$TMP_SIG_FILE"
    else
        if [ -n "$TMP_SIG_FILE" ]; then
            if mv "$TMP_SIG_FILE" "$target" 2>>"$ERROR_LOG"; then
                COPIED_COUNT=$((COPIED_COUNT + 1))
                apply_metadata_mtime "$file" "$target"
            else
                rm -f "$TMP_SIG_FILE"
                handle_copy_failure "$file" "$target" "$src_size_hint"
            fi
        elif cp -p "$file" "$target" 2>>"$ERROR_LOG"; then
            COPIED_COUNT=$((COPIED_COUNT + 1))
            apply_metadata_mtime "$file" "$target"
        else
            handle_copy_failure "$file" "$target" "$src_size_hint"
        fi
    fi

    USED_SIG_COUNT["$SIG_KEY"]=$(( ${USED_SIG_COUNT["$SIG_KEY"]:-0} + 1 ))
}

# ---- Wizard step functions (return 0=forward, 1=back) ----

_step_media_transport() {
    if [ -n "$CLI_MEDIA_TRANSPORT" ]; then
        map_media_transport "$CLI_MEDIA_TRANSPORT"
    elif [ "$AUTO_YES" -eq 1 ]; then
        map_media_transport "usb"
    else
        echo ""
        echo "Select media transport:"
        echo "  1) USB (recommended)"
        echo "  2) Network (Wi-Fi)"
        read -r -p "Please choose [1/2/b, default 1]: " MEDIA_TRANSPORT_INPUT
        if is_back_request "${MEDIA_TRANSPORT_INPUT:-}"; then
            return 1
        fi
        MEDIA_TRANSPORT_INPUT=${MEDIA_TRANSPORT_INPUT:-1}
        map_media_transport "$MEDIA_TRANSPORT_INPUT"
    fi

    if [ -n "$CLI_MEDIA_UDID" ]; then
        if [ "$MEDIA_TRANSPORT" != "network" ]; then
            echo "Error: --media-udid requires --media-transport network."
            exit 1
        fi
        if ! CLI_MEDIA_UDID="$(resolve_udid_or_alias "$CLI_MEDIA_UDID" "--media-udid")"; then
            exit 1
        fi
        validate_udid_value "$CLI_MEDIA_UDID"
    fi

    local REQUIRED_CMDS=(ifuse idevice_id find mountpoint stat sort mktemp sha256sum awk touch cp df dirname basename date sed exiftool)
    if [ "$CONVERT_COMPATIBLE" -eq 1 ]; then
        REQUIRED_CMDS+=(ffmpeg ffprobe)
    fi
    local MISSING_CMDS=()
    local cmd
    for cmd in "${REQUIRED_CMDS[@]}"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            MISSING_CMDS+=("$cmd")
        fi
    done

    if [ "${#MISSING_CMDS[@]}" -gt 0 ]; then
        handle_missing_dependencies "${MISSING_CMDS[@]}"
    fi

    pick_unmount_cmd
    return 0
}

_step_media_dest_dir() {
    local LAST_DEST=""
    if [ -f "$LAST_DEST_FILE" ]; then
        LAST_DEST="$(sed -n '1p' "$LAST_DEST_FILE")"
    fi

    DEST_DIR=""
    if [ -n "$CLI_DEST_DIR" ]; then
        DEST_DIR="$CLI_DEST_DIR"
    elif [ "$AUTO_YES" -eq 1 ] && [ -n "$LAST_DEST" ]; then
        DEST_DIR="$LAST_DEST"
    elif [ "$AUTO_YES" -eq 1 ] && [ -z "$LAST_DEST" ]; then
        echo "Error: No saved destination found. Please pass --dest on first run."
        exit 1
    else
        if [ -n "$LAST_DEST" ]; then
            read -r -e -i "$LAST_DEST" -p "Destination directory (b=back): " DEST_INPUT
            if is_back_request "${DEST_INPUT:-}"; then
                return 1
            fi
            DEST_DIR="${DEST_INPUT:-$LAST_DEST}"
        else
            read -r -e -p "Please enter the full destination directory path (b=back): " DEST_DIR
            if is_back_request "${DEST_DIR:-}"; then
                return 1
            fi
        fi
    fi

    DEST_DIR=${DEST_DIR%/}
    if [ -z "$DEST_DIR" ]; then
        echo "Error: No destination directory provided."
        exit 1
    fi

    if [ ! -d "$DEST_DIR" ]; then
        if [ "$AUTO_YES" -eq 1 ]; then
            mkdir -p "$DEST_DIR"
            echo "Directory '$DEST_DIR' was created."
        else
            echo "Directory '$DEST_DIR' does not exist."
            if confirm_yes_no "Create it?" 1; then
                mkdir -p "$DEST_DIR"
                echo "Directory '$DEST_DIR' was created."
            else
                echo "Directory not created. Please enter a different path."
                return 1
            fi
        fi
    fi

    SOURCE_INDEX_FILE="$DEST_DIR/.ios-backup-suite.source.index"

    BACKUP_MODE="full"
    OUTPUT_LAYOUT="flat"
    MODE_LABEL="Full copy (flat media folder)"
    DETECT_METHOD="none"
    DETECT_LABEL="None (full copy)"

    return 0
}

_step_media_backup_mode() {
    if [ -n "$CLI_MODE_INPUT" ]; then
        map_backup_mode "$CLI_MODE_INPUT"
    elif [ "$AUTO_YES" -eq 1 ]; then
        map_backup_mode "2"
        echo "Note: Non-interactive run without --mode defaults to mode 2 (new media only)."
    else
        echo ""
        echo "Select main mode:"
        echo "  1) Full copy (one-time, no index/hash)"
        echo "  2) New media only (flat media folder)"
        echo "  3) Source-like folder structure (new media only)"
        read -r -p "Please choose [1/2/3/b, default 1]: " MODE_INPUT
        if is_back_request "${MODE_INPUT:-}"; then
            return 1
        fi
        MODE_INPUT=${MODE_INPUT:-1}
        map_backup_mode "$MODE_INPUT"
    fi
    return 0
}

_step_media_detect_method() {
    # Only called when BACKUP_MODE is not "full"
    if [ -n "$CLI_DETECT_INPUT" ]; then
        map_detect_mode "$CLI_DETECT_INPUT"
    elif [ "$AUTO_YES" -eq 1 ]; then
        map_detect_mode "index"
    else
        echo ""
        echo "Select detection method for new media:"
        echo "  1) Index-based (faster, not fully rename-safe)"
        echo "  2) Hash-based (rename-safe, slower)"
        read -r -p "Please choose [1/2/b, default 1]: " DETECT_INPUT
        if is_back_request "${DETECT_INPUT:-}"; then
            return 1
        fi
        DETECT_INPUT=${DETECT_INPUT:-1}
        case "$DETECT_INPUT" in
            2) map_detect_mode "hash" ;;
            *) map_detect_mode "index" ;;
        esac
    fi
    return 0
}

_step_media_source_scope() {
    # Reset to initial value for re-entry
    INCLUDE_PHOTODATA="$cli_include_photodata"

    SOURCE_SCOPE_LABEL="DCIM only"
    if [ -n "$CLI_SOURCE_SCOPE" ]; then
        case "$CLI_SOURCE_SCOPE" in
            dcim)
                INCLUDE_PHOTODATA=0
                SOURCE_SCOPE_LABEL="DCIM only"
                ;;
            all)
                INCLUDE_PHOTODATA=1
                SOURCE_SCOPE_LABEL="All available sources (DCIM + PhotoData originals)"
                ;;
            *)
                echo "Error: Invalid --source-scope '$CLI_SOURCE_SCOPE'. Allowed: dcim|all."
                exit 1
                ;;
        esac
    elif [ "$cli_include_photodata" -eq 1 ]; then
        INCLUDE_PHOTODATA=1
        SOURCE_SCOPE_LABEL="All available sources (DCIM + PhotoData originals)"
    elif [ "$AUTO_YES" -eq 1 ]; then
        INCLUDE_PHOTODATA=1
        SOURCE_SCOPE_LABEL="All available sources (DCIM + PhotoData originals)"
    else
        echo ""
        echo "Select source scope:"
        echo "  1) All available sources (DCIM + PhotoData originals) (recommended)"
        echo "  2) DCIM only"
        read -r -p "Please choose [1/2/b, default 1]: " SOURCE_SCOPE_INPUT
        if is_back_request "${SOURCE_SCOPE_INPUT:-}"; then
            return 1
        fi
        SOURCE_SCOPE_INPUT=${SOURCE_SCOPE_INPUT:-1}
        case "$SOURCE_SCOPE_INPUT" in
            2)
                INCLUDE_PHOTODATA=0
                SOURCE_SCOPE_LABEL="DCIM only"
                ;;
            *)
                INCLUDE_PHOTODATA=1
                SOURCE_SCOPE_LABEL="All available sources (DCIM + PhotoData originals)"
                ;;
        esac
    fi

    echo "Selected source scope: $SOURCE_SCOPE_LABEL"
    return 0
}

_step_media_format_handling() {
    if [ "$AUTO_YES" -ne 1 ] && [ "$cli_convert_compat" -ne 1 ]; then
        # Reset for re-entry (user may have previously selected convert)
        CONVERT_COMPATIBLE=0

        echo ""
        echo "Select format handling:"
        echo "  1) Keep original formats (recommended for lossless backup)"
        echo "  2) Convert Apple formats for compatibility (HEIC/HEIF -> JPEG, HEVC video -> H.264 MP4)"
        echo "     Live Photos: companion video is skipped when pair metadata confirms it."
        read -r -p "Please choose [1/2/b, default 1]: " CONVERT_INPUT
        if is_back_request "${CONVERT_INPUT:-}"; then
            return 1
        fi
        CONVERT_INPUT=${CONVERT_INPUT:-1}
        if [ "$CONVERT_INPUT" = "2" ]; then
            CONVERT_COMPATIBLE=1
        fi
    fi

    if [ "$CONVERT_COMPATIBLE" -eq 1 ]; then
        if ! command -v ffmpeg >/dev/null 2>&1 || ! command -v ffprobe >/dev/null 2>&1; then
            echo "Error: --convert-compatible requires 'ffmpeg' and 'ffprobe'."
            exit 1
        fi
        if [ "$DETECT_METHOD" = "signature" ]; then
            echo "Note: Hash detection with conversion enabled performs per-file conversion/hash checks."
            echo "      Incremental runs can take significantly longer in this mode."
        fi
        echo "Selected format handling: Convert compatible (Live Photos: companion video skipped when metadata confirms a pair)"
    else
        echo "Selected format handling: Keep original formats"
    fi

    return 0
}

# ---- Main media backup entry point ----

run_media_backup() {
    SUMMARY_BACKUP_KIND="media"
    MEDIA_TRANSPORT="usb"
    MEDIA_TRANSPORT_LABEL="USB"
    MEDIA_SELECTED_UDID=""

    # Capture CLI-set values for skip detection during back navigation
    local cli_convert_compat=$CONVERT_COMPATIBLE
    local cli_include_photodata=$INCLUDE_PHOTODATA
    local wizard_state="transport"

    while true; do
        case "$wizard_state" in
            transport)
                if _step_media_transport; then
                    wizard_state="dest_dir"
                else
                    return 42  # back to backup-kind
                fi ;;
            dest_dir)
                if _step_media_dest_dir; then
                    wizard_state="backup_mode"
                else
                    wizard_state="transport"
                fi ;;
            backup_mode)
                if _step_media_backup_mode; then
                    wizard_state="detect_method"
                else
                    wizard_state="dest_dir"
                fi ;;
            detect_method)
                if [ "$BACKUP_MODE" = "full" ]; then
                    if [ -n "$CLI_DETECT_INPUT" ]; then
                        echo "Error: --detect-mode is only valid for mode 2/3."
                        exit 1
                    fi
                    DETECT_METHOD="none"
                    DETECT_LABEL="None (full copy)"
                    SUMMARY_MODE="$BACKUP_MODE"
                    SUMMARY_DETECT="$DETECT_METHOD"
                    echo "Selected mode: $MODE_LABEL"
                    wizard_state="source_scope"
                    continue
                fi
                if _step_media_detect_method; then
                    SUMMARY_MODE="$BACKUP_MODE"
                    SUMMARY_DETECT="$DETECT_METHOD"
                    echo "Selected mode: $MODE_LABEL"
                    echo "Selected detection: $DETECT_LABEL"
                    wizard_state="source_scope"
                else
                    wizard_state="backup_mode"
                fi ;;
            source_scope)
                if _step_media_source_scope; then
                    wizard_state="format_handling"
                else
                    if [ "$BACKUP_MODE" = "full" ]; then
                        wizard_state="backup_mode"
                    else
                        wizard_state="detect_method"
                    fi
                fi ;;
            format_handling)
                if _step_media_format_handling; then
                    break  # wizard done
                else
                    wizard_state="source_scope"
                fi ;;
        esac
    done

    if [ "$BACKUP_MODE" = "full" ]; then
        if [ -n "$(find "$DEST_DIR" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
            echo "Warning: Destination directory is not empty. Full media copy will be added to existing content."
            printf 'Warning: Non-empty destination for full media copy: %s\n' "$DEST_DIR" >> "$ERROR_LOG"
            if [ "$AUTO_YES" -ne 1 ] && ! confirm_yes_no "Continue anyway?" 1; then
                echo "Operation canceled."
                exit 0
            fi
        fi
    fi

    if [ -n "$CLI_MOUNT_POINT" ]; then
        MOUNT_POINT="${CLI_MOUNT_POINT%/}"
    else
        MOUNT_POINT="$MOUNT_POINT_DEFAULT"
    fi
    if [ -z "$MOUNT_POINT" ]; then
        echo "Error: Invalid mount point."
        exit 1
    fi
    # Clear stale FUSE mount if mkdir fails (e.g. I/O error from dead mount)
    if ! mkdir -p "$MOUNT_POINT" 2>/dev/null; then
        echo "Mount point inaccessible, attempting to clear stale mount..."
        "$UNMOUNT_CMD" -uz "$MOUNT_POINT" 2>>"$ERROR_LOG" \
            || umount -l "$MOUNT_POINT" 2>>"$ERROR_LOG" || true
        mkdir -p "$MOUNT_POINT"
    fi

    TMP_LIST="$(mktemp)"
    SORTED_LIST="$(mktemp)"

    cleanup_tmp() {
        [ -n "${TMP_LIST:-}" ] && rm -f "$TMP_LIST"
        [ -n "${SORTED_LIST:-}" ] && rm -f "$SORTED_LIST"
    }

    unmount_ios_device() {
        if [ -z "${MOUNT_POINT:-}" ]; then
            return 0
        fi
        echo "Attempting to unmount iOS device..."
        if mountpoint -q "$MOUNT_POINT" 2>/dev/null; then
            if "$UNMOUNT_CMD" "${UNMOUNT_ARGS[@]}" "$MOUNT_POINT" 2>>"$ERROR_LOG"; then
                echo "iOS device was unmounted from '$MOUNT_POINT'."
            else
                echo "Warning: Regular unmount failed, trying lazy unmount..."
                "$UNMOUNT_CMD" -uz "$MOUNT_POINT" 2>>"$ERROR_LOG" \
                    || umount -l "$MOUNT_POINT" 2>>"$ERROR_LOG" || true
            fi
        elif ! stat "$MOUNT_POINT" >/dev/null 2>&1; then
            echo "Stale mount detected, attempting lazy unmount..."
            "$UNMOUNT_CMD" -uz "$MOUNT_POINT" 2>>"$ERROR_LOG" \
                || umount -l "$MOUNT_POINT" 2>>"$ERROR_LOG" || true
        else
            echo "Mount point was not active."
        fi
        return 0
    }

    local mount_retry_answer=""
    while true; do
        # Clean up active or stale mount before (re)attempting
        if mountpoint -q "$MOUNT_POINT" 2>/dev/null; then
            echo "Previous mount detected, attempting unmount..."
            "$UNMOUNT_CMD" "${UNMOUNT_ARGS[@]}" "$MOUNT_POINT" || true
        elif ! stat "$MOUNT_POINT" >/dev/null 2>&1; then
            echo "Stale mount detected, attempting unmount..."
            "$UNMOUNT_CMD" -uz "$MOUNT_POINT" 2>>"$ERROR_LOG" \
                || umount -l "$MOUNT_POINT" 2>>"$ERROR_LOG" || true
        fi
        mkdir -p "$MOUNT_POINT"

        if [ "$MEDIA_TRANSPORT" = "network" ]; then
            local MEDIA_NETWORK_DEVICES=()
            while IFS= read -r line; do
                [ -n "$line" ] && MEDIA_NETWORK_DEVICES+=("$line")
            done < <(idevice_id -n 2>>"$ERROR_LOG" || true)

            if [ "$AUTO_YES" -ne 1 ]; then
                for dev in "${MEDIA_NETWORK_DEVICES[@]}"; do
                    prompt_udid_alias_for_missing "$dev"
                done
                if [ "${#MEDIA_NETWORK_DEVICES[@]}" -gt 0 ] && confirm_yes_no "Open UDID alias management?" 0; then
                    manage_udid_aliases_interactive "${MEDIA_NETWORK_DEVICES[@]}"
                fi
            fi

            if [ "${#MEDIA_NETWORK_DEVICES[@]}" -eq 0 ]; then
                echo "Error: No iOS device found over network."
                print_network_connection_help
                # Hint if a USB device is available instead
                local usb_check_count=0
                usb_check_count="$(idevice_id -l 2>/dev/null | grep -c . || true)"
                if [ "$usb_check_count" -gt 0 ]; then
                    echo ""
                    echo "Note: $usb_check_count iOS device(s) detected over USB."
                    echo "Restart with USB transport if network discovery is not available."
                fi
                if [ "$AUTO_YES" -eq 1 ]; then
                    exit 1
                fi
                read -r -p "Press Enter to retry (or type q to cancel): " mount_retry_answer
                if [ "$mount_retry_answer" = "q" ] || [ "$mount_retry_answer" = "Q" ]; then
                    echo "Operation canceled."
                    exit 1
                fi
                echo "Scanning for network devices..."
                continue
            fi

            if [ -n "$CLI_MEDIA_UDID" ]; then
                MEDIA_SELECTED_UDID="$CLI_MEDIA_UDID"
                local MEDIA_FOUND_UDID=0
                for dev in "${MEDIA_NETWORK_DEVICES[@]}"; do
                    if [ "$dev" = "$MEDIA_SELECTED_UDID" ]; then
                        MEDIA_FOUND_UDID=1
                        break
                    fi
                done
                if [ "$MEDIA_FOUND_UDID" -ne 1 ]; then
                    echo "Error: --media-udid '$MEDIA_SELECTED_UDID' is not currently visible over network."
                    print_network_connection_help
                    if [ "$AUTO_YES" -eq 1 ]; then
                        exit 1
                    fi
                    read -r -p "Press Enter to retry (or type q to cancel): " mount_retry_answer
                    if [ "$mount_retry_answer" = "q" ] || [ "$mount_retry_answer" = "Q" ]; then
                        echo "Operation canceled."
                        exit 1
                    fi
                    echo "Scanning for network devices..."
                    continue
                fi
            elif [ "${#MEDIA_NETWORK_DEVICES[@]}" -eq 1 ]; then
                MEDIA_SELECTED_UDID="${MEDIA_NETWORK_DEVICES[0]}"
            elif [ "$AUTO_YES" -eq 1 ]; then
                echo "Error: Non-interactive network media transfer requires --media-udid when multiple devices are visible."
                exit 1
            else
                while true; do
                    echo ""
                    echo "Network-visible iOS devices:"
                    local idx=1
                    for dev in "${MEDIA_NETWORK_DEVICES[@]}"; do
                        echo "  $idx) $(udid_alias_label "$dev")"
                        idx=$((idx + 1))
                    done
                    echo "  a) Add/rename UDID alias"
                    read -r -p "Select device [1-${#MEDIA_NETWORK_DEVICES[@]} or a]: " MEDIA_DEVICE_INPUT
                    if [ "$MEDIA_DEVICE_INPUT" = "a" ] || [ "$MEDIA_DEVICE_INPUT" = "A" ]; then
                        read -r -p "Enter device number to set/rename alias [1-${#MEDIA_NETWORK_DEVICES[@]}]: " MEDIA_ALIAS_INPUT
                        if ! [[ "$MEDIA_ALIAS_INPUT" =~ ^[0-9]+$ ]] || [ "$MEDIA_ALIAS_INPUT" -lt 1 ] || [ "$MEDIA_ALIAS_INPUT" -gt "${#MEDIA_NETWORK_DEVICES[@]}" ]; then
                            echo "Error: Invalid selection."
                            continue
                        fi
                        local MEDIA_ALIAS_UDID="${MEDIA_NETWORK_DEVICES[$((MEDIA_ALIAS_INPUT - 1))]}"
                        prompt_udid_alias_rename "$MEDIA_ALIAS_UDID" || true
                        continue
                    fi
                    if ! [[ "$MEDIA_DEVICE_INPUT" =~ ^[0-9]+$ ]] || [ "$MEDIA_DEVICE_INPUT" -lt 1 ] || [ "$MEDIA_DEVICE_INPUT" -gt "${#MEDIA_NETWORK_DEVICES[@]}" ]; then
                        echo "Error: Invalid selection."
                        continue
                    fi
                    MEDIA_SELECTED_UDID="${MEDIA_NETWORK_DEVICES[$((MEDIA_DEVICE_INPUT - 1))]}"
                    break
                done
            fi

            echo "Connecting iOS device over network..."
            echo "Transport: $MEDIA_TRANSPORT_LABEL"
            echo "Device: $(udid_alias_label "$MEDIA_SELECTED_UDID")"
            ifuse --network --udid "$MEDIA_SELECTED_UDID" "$MOUNT_POINT" 2>>"$ERROR_LOG" || true
        else
            local MEDIA_USB_UDID=""
            MEDIA_USB_UDID="$(require_single_usb_device "USB media transfer")"
            if [ "$AUTO_YES" -ne 1 ]; then
                prompt_udid_alias_for_missing "$MEDIA_USB_UDID"
            fi
            echo "Connecting iOS device..."
            echo "Transport: $MEDIA_TRANSPORT_LABEL"
            echo "Device: $(udid_alias_label "$MEDIA_USB_UDID")"
            echo "Please ensure your iOS device is unlocked and trusted on this computer."
            ifuse "$MOUNT_POINT" 2>>"$ERROR_LOG" || true
        fi

        if mountpoint -q "$MOUNT_POINT"; then
            break
        fi

        echo "Error: Failed to mount iOS device."
        if [ "$AUTO_YES" -eq 1 ]; then
            exit 1
        fi
        echo "Ensure the device is unlocked and has trusted this computer, then try again."
        read -r -p "Press Enter to retry (or type q to cancel): " mount_retry_answer
        if [ "$mount_retry_answer" = "q" ] || [ "$mount_retry_answer" = "Q" ]; then
            echo "Operation canceled."
            exit 1
        fi
        echo "Retrying mount..."
    done

    echo "iOS device successfully mounted at '$MOUNT_POINT'."

    local SOURCE_CANDIDATES=("$MOUNT_POINT/DCIM")
    if [ "$INCLUDE_PHOTODATA" -eq 1 ]; then
        SOURCE_CANDIDATES+=("$MOUNT_POINT/PhotoData/Mutations")
        SOURCE_CANDIDATES+=("$MOUNT_POINT/PhotoData/CPLAssets")
        SOURCE_CANDIDATES+=("$MOUNT_POINT/PhotoData/UBF/scopes/syndication/originals")
    fi

    local SOURCE_DIRS=()
    local PHOTODATA_MISSING=0
    local dir
    for dir in "${SOURCE_CANDIDATES[@]}"; do
        if [ -d "$dir" ]; then
            SOURCE_DIRS+=("$dir")
        elif [[ "$dir" == *PhotoData* ]]; then
            PHOTODATA_MISSING=$((PHOTODATA_MISSING + 1))
            log_msg debug "PhotoData source not found on device: $dir"
        fi
    done

    if [ ${#SOURCE_DIRS[@]} -eq 0 ]; then
        echo "Error: No known media directories found."
        exit 1
    fi

    echo "Preparing photo and video backup..."
    echo "Sources:"
    for dir in "${SOURCE_DIRS[@]}"; do
        echo " - $dir"
    done
    echo "Destination: $DEST_DIR"
    SUMMARY_DEST="$DEST_DIR"

    echo "Calculating total file count and size..."
    local TOTAL_FILES=0
    local TOTAL_SIZE_BYTES=0
    while IFS= read -r -d '' FILE; do
        MTIME=$(stat -c %Y "$FILE" 2>>"$ERROR_LOG" || echo 0)
        SIZE=$(stat -c %s "$FILE" 2>>"$ERROR_LOG" || echo 0)
        TOTAL_FILES=$((TOTAL_FILES + 1))
        TOTAL_SIZE_BYTES=$((TOTAL_SIZE_BYTES + SIZE))
        printf '%s\t%s\0' "$MTIME" "$FILE"
    done < <(find "${SOURCE_DIRS[@]}" -type f -print0) > "$TMP_LIST"

    echo "$TOTAL_FILES files found."

    if [ "$INCLUDE_PHOTODATA" -eq 1 ] && [ "$PHOTODATA_MISSING" -gt 0 ]; then
        echo "Note: Some PhotoData directories were not found on this device."
        echo "      This is normal — not all directories exist on every iOS version."
    fi

    local THUMB_DIR="$MOUNT_POINT/PhotoData/Thumbnails"
    if [ -d "$THUMB_DIR" ]; then
        local THUMB_COUNT=0
        THUMB_COUNT="$(find "$THUMB_DIR" -type f 2>>"$ERROR_LOG" | wc -l)"
        if [ "$THUMB_COUNT" -gt $((TOTAL_FILES * 3)) ]; then
            echo ""
            echo "Warning: The device has ~$THUMB_COUNT thumbnails but only $TOTAL_FILES full-size files."
            echo "         This suggests 'Optimize iPhone Storage' is enabled for iCloud Photos."
            echo "         Photos stored only in iCloud cannot be backed up via USB."
            echo "         To include all photos: Settings > Apple ID > iCloud > Photos > 'Download and Keep Originals'"
            printf 'Warning: Possible iCloud optimization detected. thumbnails=%s files=%s\n' "$THUMB_COUNT" "$TOTAL_FILES" >> "$ERROR_LOG"
        fi
    fi

    if [ "$TOTAL_FILES" -eq 0 ]; then
        echo "No files found."
        exit 0
    fi

    declare -A LIVE_PHOTO_IMAGE_IDS
    declare -A LIVE_PHOTO_VIDEO_PATHS
    declare -A VIDEO_TRANSCODE_CACHE

    build_live_photo_still_index

    local TOTAL_SIZE_HUMAN=""
    TOTAL_SIZE_HUMAN="$(human_bytes "$TOTAL_SIZE_BYTES")"
    local FREE_BYTES=""
    FREE_BYTES="$(df -PB1 "$DEST_DIR" | awk 'NR==2 {print $4}')"
    local FREE_HUMAN=""
    FREE_HUMAN="$(human_bytes "$FREE_BYTES")"
    local EXPECTED_COPY_BYTES=0
    local EXPECTED_COPY_FILES=0
    local EXPECTED_KIND="Estimated copy size"

    while IFS= read -r -d '' ENTRY; do
        FILE="${ENTRY#*$'\t'}"
        SIZE="$(stat -c %s "$FILE" 2>>"$ERROR_LOG" || echo 0)"
        REL_PATH="${FILE#${MOUNT_POINT}/}"
        REL_PATH_OUT="$(converted_rel_path_or_skip "$FILE" "$REL_PATH")"

        if [ "$REL_PATH_OUT" = "__SKIP__" ]; then
            continue
        fi

        if [ "$OUTPUT_LAYOUT" = "flat" ]; then
            if [ "$REL_PATH_OUT" != "$REL_PATH" ]; then
                OUT_EXT="$(lower_ext_from_path "$REL_PATH_OUT")"
                TARGET="$DEST_DIR/$(flat_target_name_for_ext "$REL_PATH" "$OUT_EXT")"
            else
                TARGET="$DEST_DIR/$(flat_target_name "$REL_PATH")"
            fi
        else
            TARGET="$DEST_DIR/$REL_PATH_OUT"
        fi

        if [ "$DETECT_METHOD" = "signature" ]; then
            if [ ! -e "$TARGET" ]; then
                EXPECTED_COPY_BYTES=$((EXPECTED_COPY_BYTES + SIZE))
                EXPECTED_COPY_FILES=$((EXPECTED_COPY_FILES + 1))
            fi
            EXPECTED_KIND="Estimated copy size (upper bound)"
        else
            if [ ! -e "$TARGET" ]; then
                EXPECTED_COPY_BYTES=$((EXPECTED_COPY_BYTES + SIZE))
                EXPECTED_COPY_FILES=$((EXPECTED_COPY_FILES + 1))
            fi
        fi
    done < "$TMP_LIST"

    local EXPECTED_COPY_HUMAN=""
    EXPECTED_COPY_HUMAN="$(human_bytes "$EXPECTED_COPY_BYTES")"

    echo ""
    echo "Preflight summary:"
    echo " - Total files:      $TOTAL_FILES"
    echo " - Total data size:   $TOTAL_SIZE_HUMAN"
    echo " - $EXPECTED_KIND: $EXPECTED_COPY_HUMAN ($EXPECTED_COPY_FILES files)"
    echo " - Free space:     $FREE_HUMAN"
    echo " - Destination:          $DEST_DIR"
    echo " - Mode:               $MODE_LABEL"
    if [ "$BACKUP_MODE" != "full" ]; then
        echo " - Detection:          $DETECT_LABEL"
    fi
    echo " - Transport:          $MEDIA_TRANSPORT_LABEL"
    echo " - Error log:           $ERROR_LOG"

    if [ "$FREE_BYTES" -lt "$EXPECTED_COPY_BYTES" ]; then
        echo ""
        echo "Warning: Estimated copy size may exceed available disk space."
        echo " - Estimated:   $EXPECTED_COPY_HUMAN"
        echo " - Available: $FREE_HUMAN"
        printf 'Warning: Preflight low-space. estimated=%s available=%s\n' \
            "$EXPECTED_COPY_HUMAN" "$FREE_HUMAN" >> "$ERROR_LOG"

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

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "Dry-run: preflight complete. No files were copied."
        SUMMARY_TOTAL_FILES="$TOTAL_FILES"
        SUMMARY_COPIED=0
        SUMMARY_SKIPPED=0
        SUMMARY_ERRORS=0
        SUMMARY_DISK_FULL=0
        exit 0
    fi

    if ! confirm_yes_no "Start backup now?" 1; then
        echo "Operation canceled."
        exit 0
    fi

    echo "Building chronologically sorted file list..."
    sort -z -n -t $'\t' -k1,1 "$TMP_LIST" > "$SORTED_LIST"

    declare -A KNOWN_REL_PATHS
    declare -A DEST_SIG_COUNT
    declare -A USED_SIG_COUNT

    if [ "$DETECT_METHOD" = "index" ]; then
        touch "$SOURCE_INDEX_FILE"

        if [ ! -s "$SOURCE_INDEX_FILE" ] && [ "$OUTPUT_LAYOUT" = "structured" ]; then
            echo "Source index missing/empty. Building index from destination (note: not rename-safe)..."
            local TMP_INDEX=""
            TMP_INDEX="$(mktemp)"

            while IFS= read -r -d '' DEST_FILE; do
                REL_DEST="${DEST_FILE#${DEST_DIR}/}"

                if ! DEST_SIZE=$(stat -c %s "$DEST_FILE" 2>>"$ERROR_LOG"); then
                    continue
                fi
                if ! DEST_HASH=$(sha256sum "$DEST_FILE" 2>>"$ERROR_LOG" | awk '{print $1}'); then
                    continue
                fi

                printf '%s\t%s\t%s\n' "$REL_DEST" "$DEST_HASH" "$DEST_SIZE" >> "$TMP_INDEX"
            done < <(find "$DEST_DIR" -type f ! -path "$SOURCE_INDEX_FILE" -print0)

            sort -u "$TMP_INDEX" > "$SOURCE_INDEX_FILE"
            rm -f "$TMP_INDEX"
            echo "Index rebuilt: $SOURCE_INDEX_FILE"
        elif [ ! -s "$SOURCE_INDEX_FILE" ]; then
            echo "Source index missing/empty. Starting with new index (flat mode)."
        fi

        while IFS=$'\t' read -r C1 C2 C3; do
            [ -z "${C1:-}" ] && continue

            # Accept both current and older index row formats.
            if [[ "$C1" =~ ^[0-9a-fA-F]{64}$ ]]; then
                REL_PATH_OLD="${C2:-}"
                [ -n "$REL_PATH_OLD" ] && KNOWN_REL_PATHS["$REL_PATH_OLD"]=1
            else
                KNOWN_REL_PATHS["$C1"]=1
            fi
        done < "$SOURCE_INDEX_FILE"
    fi

    if [ "$DETECT_METHOD" = "signature" ]; then
        echo "Building signature overview from destination (rename-safe)..."
        while IFS= read -r -d '' DEST_FILE; do
            if ! DEST_SIZE=$(stat -c %s "$DEST_FILE" 2>>"$ERROR_LOG"); then
                continue
            fi
            if ! DEST_HASH=$(sha256sum "$DEST_FILE" 2>>"$ERROR_LOG" | awk '{print $1}'); then
                continue
            fi

            SIG_KEY="${DEST_HASH}|${DEST_SIZE}"
            DEST_SIG_COUNT["$SIG_KEY"]=$(( ${DEST_SIG_COUNT["$SIG_KEY"]:-0} + 1 ))
        done < <(find "$DEST_DIR" -type f ! -path "$SOURCE_INDEX_FILE" -print0)
    fi

    local COPIED_COUNT=0
    local SKIPPED_COUNT=0
    local ERROR_COUNT=0
    local PROCESSED_COUNT=0
    local METADATA_MTIME_SET=0
    local METADATA_MTIME_MISSING=0
    local METADATA_MTIME_FAIL=0
    local DISK_FULL_ABORTED=0

    while IFS= read -r -d '' ENTRY; do
        FILE="${ENTRY#*$'\t'}"
        SRC_SIZE_HINT="$(stat -c %s "$FILE" 2>>"$ERROR_LOG" || echo 0)"

        REL_PATH="${FILE#${MOUNT_POINT}/}"
        REL_PATH_OUT="$(converted_rel_path_or_skip "$FILE" "$REL_PATH")"
        if [ "$REL_PATH_OUT" = "__SKIP__" ]; then
            SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
            PROCESSED_COUNT=$((PROCESSED_COUNT + 1))
            print_progress_bar "$PROCESSED_COUNT" "$TOTAL_FILES" "$COPIED_COUNT" "$SKIPPED_COUNT" "$ERROR_COUNT"
            continue
        fi

        if [ "$OUTPUT_LAYOUT" = "flat" ]; then
            if [ "$REL_PATH_OUT" != "$REL_PATH" ]; then
                OUT_EXT="$(lower_ext_from_path "$REL_PATH_OUT")"
                TARGET="$DEST_DIR/$(flat_target_name_for_ext "$REL_PATH" "$OUT_EXT")"
            else
                TARGET="$DEST_DIR/$(flat_target_name "$REL_PATH")"
            fi
        else
            TARGET="$DEST_DIR/$REL_PATH_OUT"
            mkdir -p "$(dirname "$TARGET")"
        fi

        case "$DETECT_METHOD" in
            none)      _process_file_none "$FILE" "$TARGET" "$SRC_SIZE_HINT" ;;
            index)     _process_file_index "$FILE" "$TARGET" "$REL_PATH" "$REL_PATH_OUT" "$SRC_SIZE_HINT" ;;
            signature) _process_file_signature "$FILE" "$TARGET" "$REL_PATH" "$REL_PATH_OUT" "$SRC_SIZE_HINT" ;;
        esac
        [ "$DISK_FULL_ABORTED" -eq 1 ] && break

        PROCESSED_COUNT=$((PROCESSED_COUNT + 1))
        print_progress_bar "$PROCESSED_COUNT" "$TOTAL_FILES" "$COPIED_COUNT" "$SKIPPED_COUNT" "$ERROR_COUNT"
    done < "$SORTED_LIST"

    echo ""
    if [ "$DISK_FULL_ABORTED" -eq 1 ]; then
        echo "Backup ended early (disk space exhausted)."
    else
        echo "Backup completed."
    fi
    echo "Summary:"
    echo " - Found:      $TOTAL_FILES"
    echo " - Newly copied: $COPIED_COUNT"
    echo " - Skipped: $SKIPPED_COUNT"
    echo " - Errors:        $ERROR_COUNT"
    echo " - Metadata mtime set: $METADATA_MTIME_SET"
    echo " - Missing metadata:   $METADATA_MTIME_MISSING"
    echo " - Metadata set failed: $METADATA_MTIME_FAIL"

    if [ "$DETECT_METHOD" = "index" ]; then
        echo " - Source index:   $SOURCE_INDEX_FILE"
    fi

    echo "Error details/warnings: $ERROR_LOG"

    echo "$DEST_DIR" > "$LAST_DEST_FILE"

    SUMMARY_TOTAL_FILES="$TOTAL_FILES"
    SUMMARY_COPIED="$COPIED_COUNT"
    SUMMARY_SKIPPED="$SKIPPED_COUNT"
    SUMMARY_ERRORS="$ERROR_COUNT"
    SUMMARY_DISK_FULL="$DISK_FULL_ABORTED"
    SUMMARY_METADATA_SET="$METADATA_MTIME_SET"
    SUMMARY_METADATA_MISSING="$METADATA_MTIME_MISSING"
    SUMMARY_METADATA_FAIL="$METADATA_MTIME_FAIL"
    SUMMARY_MODE="$BACKUP_MODE"
    SUMMARY_DETECT="$DETECT_METHOD"
    SUMMARY_DEST="$DEST_DIR"

    echo "Note: The iOS device photo library counts 'items'. One item can contain multiple files (e.g. Live Photo)."
    echo "Done."
    if [ "$DISK_FULL_ABORTED" -eq 1 ]; then
        exit 2
    fi
    exit 0
}
