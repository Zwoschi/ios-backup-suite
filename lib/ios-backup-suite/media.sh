# shellcheck shell=bash
# media.sh - interactive media backup workflow

EFFECTIVE_TRANSCODE_BACKEND="cpu"
MEDIA_TRANSPORT="usb"
MEDIA_TRANSPORT_LABEL="USB"
MEDIA_SELECTED_UDID=""
MEDIA_TRANSFER_SOURCE_UDID=""
MEDIA_TRANSFER_PAUSED=0
MEDIA_TRANSFER_ABORT=0
MEDIA_TRANSFER_PENDING_PAUSE=0
MEDIA_TRANSFER_PENDING_ABORT=0
LIVE_PHOTO_COMPANION_COUNT=0
LIVE_PHOTO_FALLBACK_COUNT=0
MEDIA_AUX_EXCLUDED_COUNT=0
declare -A LIVE_PHOTO_IMAGE_IDS
declare -A LIVE_PHOTO_IMAGE_STEMS
declare -A LIVE_PHOTO_VIDEO_REL_PATHS

cleanup_tmp() {
    [ -n "${TMP_LIST:-}" ] && rm -f "$TMP_LIST"
    [ -n "${SORTED_LIST:-}" ] && rm -f "$SORTED_LIST"
}

unmount_ios_device() {
    if [ -n "${MOUNT_POINT:-}" ] && mountpoint -q "$MOUNT_POINT" 2>/dev/null; then
        "$UNMOUNT_CMD" "${UNMOUNT_ARGS[@]}" "$MOUNT_POINT" 2>>"$ERROR_LOG" || true
    fi
}

media_prepare_mount_point() {
    local fallback_mount=""

    if [ -z "${MOUNT_POINT:-}" ]; then
        MOUNT_POINT="$MOUNT_POINT_DEFAULT"
    fi

    if mountpoint -q "$MOUNT_POINT" 2>/dev/null; then
        "$UNMOUNT_CMD" "${UNMOUNT_ARGS[@]}" "$MOUNT_POINT" 2>>"$ERROR_LOG" || true
    fi

    if mkdir -p "$MOUNT_POINT" 2>>"$ERROR_LOG"; then
        return 0
    fi

    log_warn "Primary mount point is not usable: $MOUNT_POINT"
    "$UNMOUNT_CMD" "${UNMOUNT_ARGS[@]}" -z "$MOUNT_POINT" 2>>"$ERROR_LOG" || true
    if mkdir -p "$MOUNT_POINT" 2>>"$ERROR_LOG"; then
        return 0
    fi

    fallback_mount="/tmp/$APP_NAME/media_mount"
    if [ "$MOUNT_POINT" != "$fallback_mount" ]; then
        log_warn "Switching to fallback mount point: $fallback_mount"
    fi
    MOUNT_POINT="$fallback_mount"

    if mountpoint -q "$MOUNT_POINT" 2>/dev/null; then
        "$UNMOUNT_CMD" "${UNMOUNT_ARGS[@]}" "$MOUNT_POINT" 2>>"$ERROR_LOG" || true
    fi

    if ! mkdir -p "$MOUNT_POINT" 2>>"$ERROR_LOG"; then
        log_error "Failed to prepare fallback mount point: $MOUNT_POINT"
        return 1
    fi

    return 0
}

lower_ext_from_path() {
    local path="$1"
    local base=""
    local ext=""

    base="$(basename "$path")"
    if [[ "$base" != *.* ]]; then
        printf ''
        return 0
    fi

    ext="${base##*.}"
    printf '%s' "${ext,,}"
}

media_should_exclude_aux_file() {
    local path="$1"
    local ext=""

    ext="$(lower_ext_from_path "$path")"
    case "$ext" in
        aae|plist) return 0 ;;
    esac
    return 1
}

replace_extension() {
    local rel_path="$1"
    local new_ext="$2"
    local dir=""
    local base=""
    local stem=""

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

flat_target_name() {
    local rel_path="$1"
    local base_name=""
    local stem=""
    local ext=""
    local rel_hash=""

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
    local base_name=""
    local stem=""
    local rel_hash=""

    base_name="$(basename "$rel_path")"
    stem="${base_name%.*}"
    if [ "$stem" = "$base_name" ]; then
        stem="$base_name"
    fi

    rel_hash="$(printf '%s' "$rel_path" | sha256sum | awk '{print substr($1,1,8)}')"
    printf '%s__%s.%s' "$stem" "$rel_hash" "$out_ext"
}

video_needs_transcode() {
    local abs_file="$1"
    local codec=""

    codec="$(ffprobe -v error -select_streams v:0 -show_entries stream=codec_name -of default=noprint_wrappers=1:nokey=1 "$abs_file" 2>>"$ERROR_LOG" | sed -n '1p')"
    case "${codec,,}" in
        hevc|h265) return 0 ;;
        *) return 1 ;;
    esac
}

detect_vaapi_render_device() {
    local device=""
    for device in /dev/dri/renderD*; do
        [ -e "$device" ] || continue
        [ -r "$device" ] || continue
        printf '%s' "$device"
        return 0
    done
    return 1
}

ffmpeg_encoder_available() {
    local encoder="$1"
    ffmpeg -hide_banner -loglevel error -encoders 2>>"$ERROR_LOG" | awk '{print $2}' | grep -Fxq "$encoder"
}

probe_conversion_backend() {
    case "$1" in
        vaapi)
            ffmpeg_encoder_available "h264_vaapi" || return 1
            detect_vaapi_render_device >/dev/null || return 1
            ;;
        nvenc) ffmpeg_encoder_available "h264_nvenc" || return 1 ;;
        qsv)   ffmpeg_encoder_available "h264_qsv" || return 1 ;;
        amf)   ffmpeg_encoder_available "h264_amf" || return 1 ;;
        *) return 1 ;;
    esac
    return 0
}

resolve_effective_transcode_backend() {
    local requested="${CONVERT_ACCEL_MODE:-cpu}"
    local backend=""

    EFFECTIVE_TRANSCODE_BACKEND="cpu"

    case "$requested" in
        cpu)
            EFFECTIVE_TRANSCODE_BACKEND="cpu"
            ;;
        gpu)
            for backend in vaapi nvenc qsv amf; do
                if probe_conversion_backend "$backend"; then
                    EFFECTIVE_TRANSCODE_BACKEND="$backend"
                    return 0
                fi
            done
            log_warn "No GPU backend detected. Falling back to CPU conversion."
            ;;
        vaapi|nvenc|qsv|amf)
            if probe_conversion_backend "$requested"; then
                EFFECTIVE_TRANSCODE_BACKEND="$requested"
            else
                log_warn "Requested backend '$requested' is unavailable. Falling back to CPU conversion."
            fi
            ;;
        *)
            EFFECTIVE_TRANSCODE_BACKEND="cpu"
            ;;
    esac
}

run_ffmpeg_logged() {
    local context="$1"
    shift
    local ff_log=""

    ff_log="$(mktemp)"
    if "$@" >"$ff_log" 2>&1; then
        [ -s "$ff_log" ] && cat "$ff_log" >> "$ERROR_LOG"
        rm -f "$ff_log"
        return 0
    fi

    log_warn "ffmpeg failed ($context)."
    [ -s "$ff_log" ] && sed 's/^/ffmpeg: /' "$ff_log" >> "$ERROR_LOG"
    rm -f "$ff_log"
    return 1
}

convert_media_payload() {
    local src="$1"
    local out_file="$2"
    local kind="$3"
    local backend="${EFFECTIVE_TRANSCODE_BACKEND:-cpu}"
    local vaapi_device=""

    case "$backend" in
        cpu)
            case "$kind" in
                image)
                    run_ffmpeg_logged "cpu-image:$src" \
                        ffmpeg -y -loglevel error -i "$src" -frames:v 1 -q:v 2 "$out_file"
                    ;;
                video)
                    run_ffmpeg_logged "cpu-video:$src" \
                        ffmpeg -y -loglevel error -i "$src" \
                        -map 0:v:0 -map 0:a? -c:v libx264 -preset medium -crf 18 \
                        -c:a aac -b:a 192k -movflags +faststart "$out_file"
                    ;;
            esac
            return $?
            ;;
        vaapi)
            vaapi_device="$(detect_vaapi_render_device || true)"
            [ -n "$vaapi_device" ] || return 1
            case "$kind" in
                image)
                    run_ffmpeg_logged "gpu-vaapi-image:$src" \
                        ffmpeg -y -loglevel error -hwaccel vaapi -vaapi_device "$vaapi_device" \
                        -i "$src" -frames:v 1 -q:v 2 "$out_file"
                    ;;
                video)
                    run_ffmpeg_logged "gpu-vaapi-video:$src" \
                        ffmpeg -y -loglevel error -vaapi_device "$vaapi_device" -i "$src" \
                        -map 0:v:0 -map 0:a? -vf "format=nv12,hwupload" \
                        -c:v h264_vaapi -qp 19 -c:a aac -b:a 192k -movflags +faststart "$out_file"
                    ;;
            esac
            return $?
            ;;
        nvenc)
            case "$kind" in
                image)
                    run_ffmpeg_logged "gpu-nvenc-image:$src" \
                        ffmpeg -y -loglevel error -hwaccel cuda -i "$src" -frames:v 1 -q:v 2 "$out_file"
                    ;;
                video)
                    run_ffmpeg_logged "gpu-nvenc-video:$src" \
                        ffmpeg -y -loglevel error -hwaccel cuda -i "$src" \
                        -map 0:v:0 -map 0:a? -c:v h264_nvenc -preset p5 -cq 19 \
                        -c:a aac -b:a 192k -movflags +faststart "$out_file"
                    ;;
            esac
            return $?
            ;;
        qsv)
            case "$kind" in
                image)
                    run_ffmpeg_logged "gpu-qsv-image:$src" \
                        ffmpeg -y -loglevel error -hwaccel qsv -i "$src" -frames:v 1 -q:v 2 "$out_file"
                    ;;
                video)
                    run_ffmpeg_logged "gpu-qsv-video:$src" \
                        ffmpeg -y -loglevel error -hwaccel qsv -i "$src" \
                        -map 0:v:0 -map 0:a? -c:v h264_qsv -global_quality 21 \
                        -c:a aac -b:a 192k -movflags +faststart "$out_file"
                    ;;
            esac
            return $?
            ;;
        amf)
            case "$kind" in
                image)
                    run_ffmpeg_logged "gpu-amf-image:$src" \
                        ffmpeg -y -loglevel error -hwaccel auto -i "$src" -frames:v 1 -q:v 2 "$out_file"
                    ;;
                video)
                    run_ffmpeg_logged "gpu-amf-video:$src" \
                        ffmpeg -y -loglevel error -hwaccel auto -i "$src" \
                        -map 0:v:0 -map 0:a? -c:v h264_amf -quality quality \
                        -c:a aac -b:a 192k -movflags +faststart "$out_file"
                    ;;
            esac
            return $?
            ;;
    esac

    return 1
}

converted_rel_path() {
    local abs_file="$1"
    local rel_path="$2"
    local ext=""

    if [ "$CONVERT_COMPATIBLE" -ne 1 ]; then
        printf '%s' "$rel_path"
        return 0
    fi

    ext="$(lower_ext_from_path "$rel_path")"
    case "$ext" in
        heic|heif)
            replace_extension "$rel_path" "jpg"
            ;;
        mov|mp4|m4v)
            if video_needs_transcode "$abs_file"; then
                replace_extension "$rel_path" "mp4"
            else
                printf '%s' "$rel_path"
            fi
            ;;
        *)
            printf '%s' "$rel_path"
            ;;
    esac
}

copy_or_convert_media_payload() {
    local src="$1"
    local out_file="$2"
    local rel_out="$3"
    local src_ext=""
    local out_dir=""
    local out_base=""
    local tmp_out=""
    local copy_ok=0
    local payload_pid=0

    out_dir="$(dirname "$out_file")"
    out_base="$(basename "$out_file")"
    mkdir -p "$out_dir"

    tmp_out="$(mktemp "$out_dir/.${out_base}.part.XXXXXX")" || return 1

    _run_media_payload_to_tmp() {
        if [ "$CONVERT_COMPATIBLE" -ne 1 ]; then
            cp -p "$src" "$tmp_out"
            return $?
        fi

        src_ext="$(lower_ext_from_path "$src")"
        case "$src_ext" in
            heic|heif)
                convert_media_payload "$src" "$tmp_out" "image"
                ;;
            mov|mp4|m4v)
                if [ "$(lower_ext_from_path "$rel_out")" = "mp4" ] && video_needs_transcode "$src"; then
                    convert_media_payload "$src" "$tmp_out" "video"
                else
                    cp -p "$src" "$tmp_out"
                fi
                ;;
            *)
                cp -p "$src" "$tmp_out"
                ;;
        esac
    }

    if [ -r /dev/tty ]; then
        _run_media_payload_to_tmp &
        payload_pid=$!
        while kill -0 "$payload_pid" 2>/dev/null; do
            media_transfer_poll_controls_during_file
        done
        if wait "$payload_pid"; then
            copy_ok=1
        fi
    else
        if _run_media_payload_to_tmp; then
            copy_ok=1
        fi
    fi

    if [ "$copy_ok" -ne 1 ]; then
        rm -f "$tmp_out" 2>/dev/null || true
        return 1
    fi

    if ! mv -f "$tmp_out" "$out_file" 2>>"$ERROR_LOG"; then
        rm -f "$tmp_out" 2>/dev/null || true
        return 1
    fi

    return 0
}

media_transfer_poll_controls_during_file() {
    local answer=""

    if [ ! -r /dev/tty ]; then
        return 0
    fi

    if ! read -r -t 0.05 answer < /dev/tty; then
        return 0
    fi

    case "$answer" in
        p|P)
            if [ "$MEDIA_TRANSFER_PENDING_PAUSE" -eq 0 ]; then
                MEDIA_TRANSFER_PENDING_PAUSE=1
                echo "Pause requested. Current file will finish first."
            fi
            ;;
        q|Q)
            if [ "$MEDIA_TRANSFER_PENDING_ABORT" -eq 0 ]; then
                MEDIA_TRANSFER_PENDING_ABORT=1
                echo "Cancel requested. Current file will finish first."
            fi
            ;;
        *)
            ;;
    esac
}

media_transfer_apply_pending_controls() {
    if [ "$MEDIA_TRANSFER_PENDING_ABORT" -eq 1 ]; then
        MEDIA_TRANSFER_ABORT=1
        MEDIA_TRANSFER_PENDING_ABORT=0
    fi

    if [ "$MEDIA_TRANSFER_PENDING_PAUSE" -eq 1 ] && [ "$MEDIA_TRANSFER_ABORT" -eq 0 ]; then
        MEDIA_TRANSFER_PENDING_PAUSE=0
        MEDIA_TRANSFER_PAUSED=1
        echo "Transfer paused after finishing the current file."
        echo "Reconnect and unlock the device, then press Enter to continue, or q + Enter to cancel."
        media_transfer_wait_for_resume
    fi
}

media_content_identifier() {
    local src="$1"
    exiftool -s3 -ContentIdentifier -Keys:ContentIdentifier "$src" 2>>"$ERROR_LOG" | awk 'NF {print; exit}'
}

media_rel_stem_key() {
    local rel_path="$1"
    local dir=""
    local base=""
    local stem=""

    dir="$(dirname "$rel_path")"
    base="$(basename "$rel_path")"
    stem="${base%.*}"
    if [ "$stem" = "$base" ]; then
        printf ''
        return 1
    fi

    if [ "$dir" = "." ]; then
        printf '%s' "$stem"
    else
        printf '%s/%s' "$dir" "$stem"
    fi
}

build_live_photo_companion_index() {
    local MTIME=""
    local SIZE=""
    local FILE=""
    local REL_PATH=""
    local STEM_KEY=""
    local EXT=""
    local CID=""
    local source_mount="${SOURCE_MOUNT_POINT:-$MOUNT_POINT}"
    local phase_total=0
    local phase_processed=0
    local progress_interval=100

    LIVE_PHOTO_IMAGE_IDS=()
    LIVE_PHOTO_IMAGE_STEMS=()
    LIVE_PHOTO_VIDEO_REL_PATHS=()
    LIVE_PHOTO_COMPANION_COUNT=0
    LIVE_PHOTO_FALLBACK_COUNT=0

    if [ "$CONVERT_COMPATIBLE" -ne 1 ]; then
        return 0
    fi

    phase_total="${TOTAL_FILES:-0}"
    if ! [ -t 1 ]; then
        progress_interval=1000
    fi

    echo "Analyzing Live Photos (phase 1/2)..."
    phase_processed=0
    while IFS=$'\t' read -r -d '' MTIME SIZE FILE; do
        [ -z "${FILE:-}" ] && continue
        phase_processed=$((phase_processed + 1))
        if [ $((phase_processed % progress_interval)) -eq 0 ] || [ "$phase_processed" -eq "$phase_total" ]; then
            print_live_photo_scan_progress "1/2" "$phase_processed" "$phase_total"
        fi

        REL_PATH="${FILE#"${source_mount}/"}"
        if [ "$REL_PATH" = "$FILE" ]; then
            REL_PATH="${FILE#"${MOUNT_POINT}/"}"
        fi
        EXT="$(lower_ext_from_path "$REL_PATH")"
        case "$EXT" in
            heic|heif|jpg|jpeg)
                CID="$(media_content_identifier "$FILE")"
                if [ -n "$CID" ]; then
                    LIVE_PHOTO_IMAGE_IDS["$CID"]=1
                fi
                STEM_KEY="$(media_rel_stem_key "$REL_PATH" || true)"
                if [ -n "$STEM_KEY" ]; then
                    LIVE_PHOTO_IMAGE_STEMS["$STEM_KEY"]=1
                fi
                ;;
        esac
    done < "$TMP_LIST"
    [ -t 1 ] && printf "\n"

    if [ "${#LIVE_PHOTO_IMAGE_STEMS[@]}" -eq 0 ]; then
        return 0
    fi

    echo "Analyzing Live Photos (phase 2/2)..."
    phase_processed=0
    while IFS=$'\t' read -r -d '' MTIME SIZE FILE; do
        [ -z "${FILE:-}" ] && continue
        phase_processed=$((phase_processed + 1))
        if [ $((phase_processed % progress_interval)) -eq 0 ] || [ "$phase_processed" -eq "$phase_total" ]; then
            print_live_photo_scan_progress "2/2" "$phase_processed" "$phase_total"
        fi

        REL_PATH="${FILE#"${source_mount}/"}"
        if [ "$REL_PATH" = "$FILE" ]; then
            REL_PATH="${FILE#"${MOUNT_POINT}/"}"
        fi
        EXT="$(lower_ext_from_path "$REL_PATH")"
        case "$EXT" in
            mov|mp4|m4v)
                CID="$(media_content_identifier "$FILE")"
                if [ -n "$CID" ] && [ -n "${LIVE_PHOTO_IMAGE_IDS[$CID]+x}" ]; then
                    LIVE_PHOTO_VIDEO_REL_PATHS["$REL_PATH"]=1
                elif [ -z "$CID" ] || [ -z "${LIVE_PHOTO_IMAGE_IDS[$CID]+x}" ]; then
                    STEM_KEY="$(media_rel_stem_key "$REL_PATH" || true)"
                    if [ -n "$STEM_KEY" ] && [ -n "${LIVE_PHOTO_IMAGE_STEMS[$STEM_KEY]+x}" ]; then
                        if [ -z "${LIVE_PHOTO_VIDEO_REL_PATHS[$REL_PATH]+x}" ]; then
                            LIVE_PHOTO_FALLBACK_COUNT=$((LIVE_PHOTO_FALLBACK_COUNT + 1))
                        fi
                        LIVE_PHOTO_VIDEO_REL_PATHS["$REL_PATH"]=1
                    fi
                fi
                ;;
        esac
    done < "$TMP_LIST"
    [ -t 1 ] && printf "\n"

    LIVE_PHOTO_COMPANION_COUNT="${#LIVE_PHOTO_VIDEO_REL_PATHS[@]}"
}

is_live_photo_companion_video() {
    local rel_path="$1"

    if [ "$CONVERT_COMPATIBLE" -ne 1 ]; then
        return 1
    fi

    if [ -n "${LIVE_PHOTO_VIDEO_REL_PATHS[$rel_path]+x}" ]; then
        return 0
    fi

    return 1
}

media_transfer_wait_for_resume() {
    local answer=""

    while [ "$MEDIA_TRANSFER_PAUSED" -eq 1 ] && [ "$MEDIA_TRANSFER_ABORT" -eq 0 ]; do
        if ! read -r answer < /dev/tty; then
            MEDIA_TRANSFER_ABORT=1
            echo "Input unavailable. Canceling transfer."
            break
        fi

        case "$answer" in
            q|Q)
                MEDIA_TRANSFER_ABORT=1
                echo "Cancel requested. Transfer will stop safely."
                ;;
            ""|p|P)
                echo "Reconnecting device and validating mount..."
                if _mount_media_device; then
                    if media_transfer_validate_resume_device; then
                        MEDIA_TRANSFER_PAUSED=0
                        echo "Transfer resumed."
                    else
                        MEDIA_SELECTED_UDID="$MEDIA_TRANSFER_SOURCE_UDID"
                        echo "Transfer stays paused. Reconnect the original device and press Enter."
                    fi
                else
                    MEDIA_TRANSFER_ABORT=1
                    echo "Operation canceled."
                fi
                ;;
            *)
                echo "Transfer paused."
                echo "Reconnect and unlock the device, then press Enter to continue, or q + Enter to cancel."
                ;;
        esac
    done
}

media_transfer_validate_resume_device() {
    if [ -z "${MEDIA_TRANSFER_SOURCE_UDID:-}" ] || [ -z "${MEDIA_SELECTED_UDID:-}" ]; then
        return 0
    fi

    if [ "$MEDIA_SELECTED_UDID" = "$MEDIA_TRANSFER_SOURCE_UDID" ]; then
        return 0
    fi

    log_error "Connected device does not match paused transfer source."
    echo "Expected device: $(udid_alias_label "$MEDIA_TRANSFER_SOURCE_UDID")"
    echo "Connected device: $(udid_alias_label "$MEDIA_SELECTED_UDID")"

    if mountpoint -q "$MOUNT_POINT" 2>/dev/null; then
        "$UNMOUNT_CMD" "${UNMOUNT_ARGS[@]}" "$MOUNT_POINT" 2>>"$ERROR_LOG" || true
    fi

    return 1
}

media_transfer_wait_for_source_ready() {
    local rel_path="$1"
    local __file_var="$2"
    local file=""

    while true; do
        file="$MOUNT_POINT/$rel_path"
        if mountpoint -q "$MOUNT_POINT" 2>/dev/null && [ -r "$file" ]; then
            if [ -n "$__file_var" ]; then
                printf -v "$__file_var" '%s' "$file"
            fi
            return 0
        fi

        if [ "$MEDIA_TRANSFER_ABORT" -eq 1 ]; then
            return 1
        fi

        echo "Transfer cannot continue yet."
        if ! mountpoint -q "$MOUNT_POINT" 2>/dev/null; then
            echo "Device is not mounted."
        elif [ ! -e "$file" ]; then
            echo "Source file is not available yet: $rel_path"
        else
            echo "Source file is not readable yet: $rel_path"
        fi
        echo "Reconnect and unlock the iPhone, then press Enter to retry, or q + Enter to cancel."

        MEDIA_TRANSFER_PAUSED=1
        media_transfer_wait_for_resume
        if [ "$MEDIA_TRANSFER_ABORT" -eq 1 ]; then
            return 1
        fi
    done
}

media_directory_has_entries() {
    local dir="$1"
    local had_dotglob=0
    local had_nullglob=0
    local entries=()

    if [ ! -d "$dir" ]; then
        return 1
    fi

    shopt -q dotglob && had_dotglob=1
    shopt -q nullglob && had_nullglob=1
    shopt -s dotglob nullglob
    entries=("$dir"/*)
    [ "$had_dotglob" -eq 1 ] || shopt -u dotglob
    [ "$had_nullglob" -eq 1 ] || shopt -u nullglob

    [ "${#entries[@]}" -gt 0 ]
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
        touch -m -d "@$epoch" "$target" 2>>"$ERROR_LOG" || true
    fi
}

print_preflight_source_scan_progress() {
    local processed="$1"
    local total_bytes="$2"
    local total_human=""

    total_human="$(human_bytes "$total_bytes")"
    if [ -t 1 ]; then
        printf "\rPreflight scan: files=%s total=%s" "$processed" "$total_human"
    else
        printf "Preflight scan: files=%s total=%s\n" "$processed" "$total_human"
    fi
}

print_preflight_estimate_progress() {
    local processed="$1"
    local total="$2"
    local expected_files="$3"
    local expected_bytes="$4"
    local expected_human=""
    local percent=0

    expected_human="$(human_bytes "$expected_bytes")"
    if [ "$total" -gt 0 ]; then
        percent=$((processed * 100 / total))
    fi

    if [ -t 1 ]; then
        printf "\rPreflight estimate: %s%% (%s/%s) expected=%s (%s)" \
            "$percent" "$processed" "$total" "$expected_files" "$expected_human"
    else
        printf "Preflight estimate: %s%% (%s/%s) expected=%s (%s)\n" \
            "$percent" "$processed" "$total" "$expected_files" "$expected_human"
    fi
}

print_live_photo_scan_progress() {
    local phase="$1"
    local processed="$2"
    local total="$3"
    local percent=0

    if [ "$total" -gt 0 ]; then
        percent=$((processed * 100 / total))
    fi

    if [ -t 1 ]; then
        printf "\rLive Photo analysis %s: %s%% (%s/%s)" \
            "$phase" "$percent" "$processed" "$total"
    else
        printf "Live Photo analysis %s: %s%% (%s/%s)\n" \
            "$phase" "$percent" "$processed" "$total"
    fi
}

media_transfer_poll_controls() {
    local answer=""

    if [ ! -r /dev/tty ]; then
        return 0
    fi

    if read -r -t 0.001 answer < /dev/tty; then
        case "$answer" in
            p|P)
                if [ "$MEDIA_TRANSFER_PAUSED" -eq 0 ]; then
                    MEDIA_TRANSFER_PAUSED=1
                    echo "Transfer paused after the current file."
                    echo "Reconnect and unlock the device, then press Enter to continue, or q + Enter to cancel."
                else
                    echo "Transfer is already paused."
                    echo "Press Enter to continue after reconnect, or q + Enter to cancel."
                fi
                ;;
            q|Q)
                MEDIA_TRANSFER_ABORT=1
                echo "Cancel requested. Transfer will stop safely."
                ;;
        esac
    fi

    media_transfer_wait_for_resume
}

_step_media_transport() {
    local input=""

    while true; do
        echo ""
        echo "Select media transport:"
        echo "  1) USB (recommended, most stable)"
        echo "  2) Network (Wi-Fi, requires trusted pairing)"

        read_choice "Choose [1/2] (Enter=1, b=back): " "1" input
        if is_back_request "$input"; then
            return 1
        fi

        case "$input" in
            1|2)
                map_media_transport "$input"
                return 0
                ;;
            *)
                echo "Invalid selection. Please enter 1, 2, or b."
                ;;
        esac
    done
}

_step_media_dest_dir() {
    local last_dest=""
    local input=""

    if [ -f "$LAST_DEST_FILE" ]; then
        last_dest="$(sed -n '1p' "$LAST_DEST_FILE")"
        last_dest="$(expand_user_path "$last_dest")"
    fi

    if [ -n "$last_dest" ]; then
        read -r -e -i "$last_dest" -p "Destination directory (b=back): " input
        if is_back_request "${input:-}"; then
            return 1
        fi
        DEST_DIR="${input:-$last_dest}"
    else
        read -r -e -p "Destination directory (b=back): " DEST_DIR
        if is_back_request "${DEST_DIR:-}"; then
            return 1
        fi
    fi

    DEST_DIR="${DEST_DIR%/}"
    DEST_DIR="$(expand_user_path "$DEST_DIR")"

    if [ -z "$DEST_DIR" ]; then
        log_error "No destination directory provided."
        echo "Please enter a destination folder path."
        exit 1
    fi

    if [ ! -d "$DEST_DIR" ]; then
        echo "Destination directory does not exist: '$DEST_DIR'"
        if confirm_yes_no "Create this directory now?" 1; then
            mkdir -p "$DEST_DIR"
        else
            return 1
        fi
    fi

    SOURCE_INDEX_FILE="$DEST_DIR/.ios-backup-suite.source.index"
    return 0
}

_step_media_backup_mode() {
    local input=""

    while true; do
        echo ""
        echo "Select backup mode:"
        echo "  1) Full copy (copy all media to a flat folder)"
        echo "  2) New media only (flat folder)"
        echo "  3) New media only (keep source folder structure)"

        read_choice "Choose [1/2/3] (Enter=1, b=back): " "1" input
        if is_back_request "$input"; then
            return 1
        fi

        case "$input" in
            1|2|3)
                map_backup_mode "$input"
                return 0
                ;;
            *)
                echo "Invalid selection. Please enter 1, 2, 3, or b."
                ;;
        esac
    done
}

_step_media_detect_method() {
    local input=""

    while true; do
        echo ""
        echo "Select detection method for new media:"
        echo "  1) Fast index check (default; may miss renamed files)"
        echo "  2) Hash comparison (slower; robust for renamed files)"

        read_choice "Choose [1/2] (Enter=1, b=back): " "1" input
        if is_back_request "$input"; then
            return 1
        fi

        case "$input" in
            1|2)
                map_detect_mode "$input"
                return 0
                ;;
            *)
                echo "Invalid selection. Please enter 1, 2, or b."
                ;;
        esac
    done
}

_step_media_source_scope() {
    local input=""

    while true; do
        echo ""
        echo "Select source scope:"
        echo "  1) All known sources (DCIM + PhotoData originals)"
        echo "  2) DCIM only"

        read_choice "Choose [1/2] (Enter=1, b=back): " "1" input
        if is_back_request "$input"; then
            return 1
        fi

        case "$input" in
            1)
                INCLUDE_PHOTODATA=1
                return 0
                ;;
            2)
                INCLUDE_PHOTODATA=0
                return 0
                ;;
            *)
                echo "Invalid selection. Please enter 1, 2, or b."
                ;;
        esac
    done
}

_step_media_format_handling() {
    local input=""
    local accel_input=""

    while true; do
        echo ""
        echo "Select format handling:"
        echo "  1) Keep original formats (HEIC/HEVC unchanged)"
        echo "  2) Convert to compatibility formats (JPEG/H.264 MP4)"

        read_choice "Choose [1/2] (Enter=1, b=back): " "1" input
        if is_back_request "$input"; then
            return 1
        fi

        case "$input" in
            1)
                CONVERT_COMPATIBLE=0
                CONVERT_ACCEL_MODE="cpu"
                return 0
                ;;
            2)
                CONVERT_COMPATIBLE=1
                while true; do
                    echo ""
                    echo "Select conversion acceleration:"
                    echo "  1) CPU (most compatible)"
                    echo "  2) GPU auto (faster if supported)"
                    read_choice "Choose [1/2] (Enter=1, b=back): " "1" accel_input
                    if is_back_request "$accel_input"; then
                        return 1
                    fi
                    case "$accel_input" in
                        1)
                            CONVERT_ACCEL_MODE="cpu"
                            return 0
                            ;;
                        2)
                            CONVERT_ACCEL_MODE="gpu"
                            return 0
                            ;;
                        *)
                            echo "Invalid selection. Please enter 1, 2, or b."
                            ;;
                    esac
                done
                ;;
            *)
                echo "Invalid selection. Please enter 1, 2, or b."
                ;;
        esac
    done
}

_mount_media_device() {
    local answer=""
    local network_devices=()
    local line=""
    local dev=""
    local selected=""

    while true; do
        if ! media_prepare_mount_point; then
            log_error "Failed to prepare mount point."
            if ! read_interactive_or_stdin "Press Enter to retry (or q to cancel): " answer; then
                answer="q"
            fi
            if [ "$answer" = "q" ] || [ "$answer" = "Q" ]; then
                return 1
            fi
            continue
        fi

        if [ "$MEDIA_TRANSPORT" = "network" ]; then
            network_devices=()
            while IFS= read -r line; do
                [ -n "$line" ] && network_devices+=("$line")
            done < <(idevice_id -n 2>>"$ERROR_LOG" || true)

            if [ "${#network_devices[@]}" -eq 0 ]; then
                log_error "No iOS device found over network."
                print_network_connection_help
                if ! read_interactive_or_stdin "Press Enter to retry (or q to cancel): " answer; then
                    answer="q"
                fi
                if [ "$answer" = "q" ] || [ "$answer" = "Q" ]; then
                    return 1
                fi
                continue
            fi

            for dev in "${network_devices[@]}"; do
                prompt_udid_alias_for_missing "$dev"
            done

            if [ "${#network_devices[@]}" -gt 0 ] && confirm_yes_no "Open UDID alias management?" 0; then
                manage_udid_aliases_interactive "${network_devices[@]}"
            fi

            select_network_device_interactive selected "${network_devices[@]}"
            MEDIA_SELECTED_UDID="$selected"

            echo "Connecting network device: $(udid_alias_label "$MEDIA_SELECTED_UDID")"
            ifuse --network --udid "$MEDIA_SELECTED_UDID" "$MOUNT_POINT" 2>>"$ERROR_LOG" || true
        else
            MEDIA_SELECTED_UDID="$(require_single_usb_device "USB media transfer")"
            prompt_udid_alias_for_missing "$MEDIA_SELECTED_UDID"
            require_device_unlocked "$MEDIA_SELECTED_UDID"

            echo "Connecting USB device: $(udid_alias_label "$MEDIA_SELECTED_UDID")"
            ifuse "$MOUNT_POINT" 2>>"$ERROR_LOG" || true
        fi

        if mountpoint -q "$MOUNT_POINT"; then
            return 0
        fi

        log_error "Failed to mount iOS device."
        if [ "$MEDIA_TRANSPORT" = "network" ]; then
            print_network_connection_help
        else
            print_device_connection_help
        fi
        if ! read_interactive_or_stdin "Press Enter to retry (or q to cancel): " answer; then
            answer="q"
        fi
        if [ "$answer" = "q" ] || [ "$answer" = "Q" ]; then
            return 1
        fi
    done
}

_prepare_media_source_list() {
    local source_candidates=("$MOUNT_POINT/DCIM")
    local source_dirs=()
    local dir=""
    local progress_interval=250
    local file=""
    local mtime=0
    local size=0
    local rel_path=""
    local rel_path_out=""
    local target=""
    local out_ext=""

    if [ "$INCLUDE_PHOTODATA" -eq 1 ]; then
        source_candidates+=("$MOUNT_POINT/PhotoData/Mutations")
        source_candidates+=("$MOUNT_POINT/PhotoData/CPLAssets")
        source_candidates+=("$MOUNT_POINT/PhotoData/UBF/scopes/syndication/originals")
    fi

    for dir in "${source_candidates[@]}"; do
        [ -d "$dir" ] && source_dirs+=("$dir")
    done

    if [ "${#source_dirs[@]}" -eq 0 ]; then
        log_error "No known media directories found on mounted device."
        echo "Tip: If iCloud Photos optimization is enabled, originals may not be stored locally on the device."
        return 1
    fi

    : > "$TMP_LIST"
    TOTAL_FILES=0
    TOTAL_SIZE_BYTES=0
    EXPECTED_COPY_BYTES=0
    EXPECTED_COPY_FILES=0
    MEDIA_AUX_EXCLUDED_COUNT=0
    EXPECTED_REL_SIZE=()

    echo "Scanning source media files (preflight)..."
    while IFS= read -r -d '' file; do
        if media_should_exclude_aux_file "$file"; then
            MEDIA_AUX_EXCLUDED_COUNT=$((MEDIA_AUX_EXCLUDED_COUNT + 1))
            continue
        fi
        mtime="$(stat -c %Y "$file" 2>>"$ERROR_LOG" || echo 0)"
        size="$(stat -c %s "$file" 2>>"$ERROR_LOG" || echo 0)"
        TOTAL_FILES=$((TOTAL_FILES + 1))
        TOTAL_SIZE_BYTES=$((TOTAL_SIZE_BYTES + size))
        printf '%s\t%s\t%s\0' "$mtime" "$size" "$file" >> "$TMP_LIST"

        rel_path="${file#"${MOUNT_POINT}/"}"
        rel_path_out="$(converted_rel_path "$file" "$rel_path")"

        if [ "$OUTPUT_LAYOUT" = "flat" ]; then
            if [ "$rel_path_out" != "$rel_path" ]; then
                out_ext="$(lower_ext_from_path "$rel_path_out")"
                target="$DEST_DIR/$(flat_target_name_for_ext "$rel_path" "$out_ext")"
            else
                target="$DEST_DIR/$(flat_target_name "$rel_path")"
            fi
        else
            target="$DEST_DIR/$rel_path_out"
        fi

        if [ ! -e "$target" ]; then
            EXPECTED_COPY_BYTES=$((EXPECTED_COPY_BYTES + size))
            EXPECTED_COPY_FILES=$((EXPECTED_COPY_FILES + 1))
            EXPECTED_REL_SIZE["$rel_path"]="$size"
        fi

        if [ $((TOTAL_FILES % progress_interval)) -eq 0 ]; then
            print_preflight_source_scan_progress "$TOTAL_FILES" "$TOTAL_SIZE_BYTES"
        fi
    done < <(find "${source_dirs[@]}" -type f -print0)

    print_preflight_source_scan_progress "$TOTAL_FILES" "$TOTAL_SIZE_BYTES"
    [ -t 1 ] && printf "\n"

    return 0
}

_build_destination_signature_map() {
    declare -gA DEST_SIG_COUNT
    local dest_file=""
    local dest_size=""
    local dest_hash=""
    local sig_key=""

    DEST_SIG_COUNT=()

    while IFS= read -r -d '' dest_file; do
        [ "$dest_file" = "$SOURCE_INDEX_FILE" ] && continue
        dest_size="$(stat -c %s "$dest_file" 2>>"$ERROR_LOG" || true)"
        [ -n "$dest_size" ] || continue
        dest_hash="$(sha256sum "$dest_file" 2>>"$ERROR_LOG" | awk '{print $1}')"
        [ -n "$dest_hash" ] || continue
        sig_key="${dest_hash}|${dest_size}"
        DEST_SIG_COUNT["$sig_key"]=$(( ${DEST_SIG_COUNT["$sig_key"]:-0} + 1 ))
    done < <(find "$DEST_DIR" -type f -print0)
}

_load_known_index_paths() {
    declare -gA KNOWN_REL_PATHS
    local c1=""

    KNOWN_REL_PATHS=()
    touch "$SOURCE_INDEX_FILE"

    while IFS=$'\t' read -r c1 _; do
        [ -z "${c1:-}" ] && continue
        KNOWN_REL_PATHS["$c1"]=1
    done < "$SOURCE_INDEX_FILE"
}

make_signature_part_target_path() {
    local target="$1"
    local target_dir=""
    local target_name=""

    target_dir="$(dirname "$target")"
    target_name="$(basename "$target")"
    mktemp "$target_dir/.${target_name}.sigpart.XXXXXX"
}

prepare_signature_material() {
    local file="$1"
    local rel_path="$2"
    local rel_path_out="$3"
    local target="$4"
    local __hash_var="$5"
    local __size_var="$6"
    local __prepared_part_var="$7"

    local src_hash=""
    local src_size=""
    local prepared_part=""

    if [ "$CONVERT_COMPATIBLE" -eq 1 ] && [ "$rel_path_out" != "$rel_path" ]; then
        prepared_part="$(make_signature_part_target_path "$target")" || return 1
        if ! copy_or_convert_media_payload "$file" "$prepared_part" "$rel_path_out"; then
            rm -f "$prepared_part" 2>/dev/null || true
            return 1
        fi

        src_size="$(stat -c %s "$prepared_part" 2>>"$ERROR_LOG" || true)"
        src_hash="$(sha256sum "$prepared_part" 2>>"$ERROR_LOG" | awk '{print $1}')"
        if [ -z "$src_size" ] || [ -z "$src_hash" ]; then
            rm -f "$prepared_part" 2>/dev/null || true
            return 1
        fi

        printf -v "$__hash_var" '%s' "$src_hash"
        printf -v "$__size_var" '%s' "$src_size"
        printf -v "$__prepared_part_var" '%s' "$prepared_part"
        return 0
    fi

    src_size="$(stat -c %s "$file" 2>>"$ERROR_LOG" || true)"
    src_hash="$(sha256sum "$file" 2>>"$ERROR_LOG" | awk '{print $1}')"
    if [ -z "$src_size" ] || [ -z "$src_hash" ]; then
        return 1
    fi

    printf -v "$__hash_var" '%s' "$src_hash"
    printf -v "$__size_var" '%s' "$src_size"
    printf -v "$__prepared_part_var" '%s' ""
    return 0
}

run_media_backup() {
    local wizard_state="transport"
    local SOURCE_INDEX_FILE=""
    local DEST_DIR=""

    local TOTAL_FILES=0
    local TOTAL_SIZE_BYTES=0
    local TOTAL_SIZE_HUMAN=""
    local FREE_BYTES=0
    local FREE_HUMAN=""
    local EXPECTED_COPY_BYTES=0
    local EXPECTED_COPY_FILES=0
    local EXPECTED_COPY_HUMAN=""

    local COPIED_COUNT=0
    local SKIPPED_COUNT=0
    local ERROR_COUNT=0
    local PROCESSED_COUNT=0

    local MTIME=""
    local SIZE=""
    local FILE=""
    local SRC_FILE=""
    local REL_PATH=""
    local REL_PATH_OUT=""
    local TARGET=""
    local OUT_EXT=""
    local SOURCE_MOUNT_POINT=""

    local SRC_HASH=""
    local SRC_SIZE=""
    local SIG_KEY=""
    local HAVE_COUNT=0
    local USED_COUNT=0
    local PREPARED_PART=""
    local MEDIA_ABORTED_BY_USER=0
    local FILTERED_LIVE_PHOTO_COUNT=0

    declare -A USED_SIG_COUNT
    declare -A EXPECTED_REL_SIZE

    ensure_commands_available \
        flock ifuse idevice_id ideviceinfo exiftool ffmpeg ffprobe \
        find mountpoint stat sort mktemp sha256sum awk touch cp df dirname basename date sed
    pick_unmount_cmd

    while true; do
        case "$wizard_state" in
            transport)
                if _step_media_transport; then
                    wizard_state="dest_dir"
                else
                    return 42
                fi
                ;;
            dest_dir)
                if _step_media_dest_dir; then
                    wizard_state="backup_mode"
                else
                    wizard_state="transport"
                fi
                ;;
            backup_mode)
                if _step_media_backup_mode; then
                    if [ "$BACKUP_MODE" = "full" ]; then
                        DETECT_METHOD="none"
                        DETECT_LABEL="None"
                        wizard_state="source_scope"
                    else
                        wizard_state="detect_method"
                    fi
                else
                    wizard_state="dest_dir"
                fi
                ;;
            detect_method)
                if _step_media_detect_method; then
                    wizard_state="source_scope"
                else
                    wizard_state="backup_mode"
                fi
                ;;
            source_scope)
                if _step_media_source_scope; then
                    wizard_state="format_handling"
                else
                    if [ "$BACKUP_MODE" = "full" ]; then
                        wizard_state="backup_mode"
                    else
                        wizard_state="detect_method"
                    fi
                fi
                ;;
            format_handling)
                if _step_media_format_handling; then
                    break
                else
                    wizard_state="source_scope"
                fi
                ;;
        esac
    done

    if [ "$CONVERT_COMPATIBLE" -eq 1 ]; then
        resolve_effective_transcode_backend
    else
        EFFECTIVE_TRANSCODE_BACKEND="cpu"
    fi

    if [ "$BACKUP_MODE" = "full" ]; then
        if media_directory_has_entries "$DEST_DIR"; then
            log_warn "Destination is not empty. Existing files may be skipped or overwritten depending on mode."
            if ! confirm_yes_no "Continue anyway?" 1; then
                echo "Operation canceled."
                exit 0
            fi
        fi
    fi

    MOUNT_POINT="$MOUNT_POINT_DEFAULT"
    mkdir -p "$MOUNT_POINT"

    TMP_LIST="$(mktemp)"
    SORTED_LIST="$(mktemp)"

    if ! _mount_media_device; then
        echo "Operation canceled."
        exit 1
    fi
    SOURCE_MOUNT_POINT="$MOUNT_POINT"

    if ! _prepare_media_source_list; then
        exit 1
    fi

    if [ "$CONVERT_COMPATIBLE" -eq 1 ]; then
        echo "Preparing conversion metadata: Live Photo analysis will run next."
    fi
    build_live_photo_companion_index
    FILTERED_LIVE_PHOTO_COUNT=0
    if [ "$CONVERT_COMPATIBLE" -eq 1 ] && [ "${#LIVE_PHOTO_VIDEO_REL_PATHS[@]}" -gt 0 ]; then
        for REL_PATH in "${!LIVE_PHOTO_VIDEO_REL_PATHS[@]}"; do
            if [ -n "${EXPECTED_REL_SIZE[$REL_PATH]+x}" ]; then
                SIZE="${EXPECTED_REL_SIZE[$REL_PATH]}"
                EXPECTED_COPY_BYTES=$((EXPECTED_COPY_BYTES - SIZE))
                EXPECTED_COPY_FILES=$((EXPECTED_COPY_FILES - 1))
                unset "EXPECTED_REL_SIZE[$REL_PATH]"
                FILTERED_LIVE_PHOTO_COUNT=$((FILTERED_LIVE_PHOTO_COUNT + 1))
            fi
        done
    fi

    if [ "$TOTAL_FILES" -eq 0 ]; then
        echo "No media files found."
        exit 0
    fi

    TOTAL_SIZE_HUMAN="$(human_bytes "$TOTAL_SIZE_BYTES")"
    FREE_BYTES="$(df -PB1 "$DEST_DIR" | awk 'NR==2 {print $4}')"
    FREE_HUMAN="$(human_bytes "$FREE_BYTES")"

    EXPECTED_COPY_HUMAN="$(human_bytes "$EXPECTED_COPY_BYTES")"

    echo ""
    echo "Preflight summary (review before backup starts):"
    echo " - Total files:       $TOTAL_FILES"
    if [ "$MEDIA_AUX_EXCLUDED_COUNT" -gt 0 ]; then
        echo " - Aux files skipped: $MEDIA_AUX_EXCLUDED_COUNT (.aae/.plist)"
    fi
    echo " - Total data size:   $TOTAL_SIZE_HUMAN"
    echo " - Expected copy:     $EXPECTED_COPY_HUMAN ($EXPECTED_COPY_FILES files)"
    if [ "$FILTERED_LIVE_PHOTO_COUNT" -gt 0 ]; then
        echo " - Live Photo vids:   excluded in convert mode ($FILTERED_LIVE_PHOTO_COUNT files)"
        if [ "$LIVE_PHOTO_FALLBACK_COUNT" -gt 0 ]; then
            echo "                     fallback by filename used for $LIVE_PHOTO_FALLBACK_COUNT files"
        fi
    fi
    echo " - Free space:        $FREE_HUMAN"
    echo " - Destination:       $DEST_DIR"
    echo " - Mode:              $MODE_LABEL"
    [ "$BACKUP_MODE" != "full" ] && echo " - Detection:         $DETECT_LABEL"
    echo " - Transport:         $MEDIA_TRANSPORT_LABEL"
    if [ "$CONVERT_COMPATIBLE" -eq 1 ]; then
        echo " - Conversion accel:  requested=${CONVERT_ACCEL_MODE}, effective=${EFFECTIVE_TRANSCODE_BACKEND}"
    fi
    echo " - Log file:          $ERROR_LOG"

    if [ "$FREE_BYTES" -lt "$EXPECTED_COPY_BYTES" ]; then
        log_warn "Estimated copy size may exceed available free space."
        if ! confirm_yes_no "Continue anyway?" 0; then
            echo "Operation canceled."
            exit 1
        fi
    fi

    if ! confirm_yes_no "Start backup now?" 1; then
        echo "Operation canceled."
        exit 0
    fi

    sort -z -n -t $'\t' -k1,1 "$TMP_LIST" > "$SORTED_LIST"

    if [ "$DETECT_METHOD" = "index" ]; then
        _load_known_index_paths
    fi

    if [ "$DETECT_METHOD" = "signature" ]; then
        _build_destination_signature_map
        USED_SIG_COUNT=()
    fi

    COPIED_COUNT=0
    SKIPPED_COUNT=0
    ERROR_COUNT=0
    PROCESSED_COUNT=0

    MEDIA_TRANSFER_PAUSED=0
    MEDIA_TRANSFER_ABORT=0
    MEDIA_TRANSFER_PENDING_PAUSE=0
    MEDIA_TRANSFER_PENDING_ABORT=0
    MEDIA_TRANSFER_SOURCE_UDID="$MEDIA_SELECTED_UDID"
    if [ -r /dev/tty ]; then
        echo "Transfer controls: type 'p' + Enter to pause after current file, 'q' + Enter to cancel."
    fi

    while IFS=$'\t' read -r -d '' MTIME SIZE FILE; do
        [ -z "${FILE:-}" ] && continue

        media_transfer_poll_controls
        if [ "$MEDIA_TRANSFER_ABORT" -eq 1 ]; then
            MEDIA_ABORTED_BY_USER=1
            break
        fi

        REL_PATH="${FILE#"${SOURCE_MOUNT_POINT}/"}"
        if [ "$REL_PATH" = "$FILE" ]; then
            REL_PATH="${FILE#"${MOUNT_POINT}/"}"
        fi
        if is_live_photo_companion_video "$REL_PATH"; then
            SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
            PROCESSED_COUNT=$((PROCESSED_COUNT + 1))
            print_progress_bar "$PROCESSED_COUNT" "$TOTAL_FILES" "$COPIED_COUNT" "$SKIPPED_COUNT" "$ERROR_COUNT"
            continue
        fi

        if ! media_transfer_wait_for_source_ready "$REL_PATH" SRC_FILE; then
            MEDIA_ABORTED_BY_USER=1
            break
        fi
        REL_PATH_OUT="$(converted_rel_path "$SRC_FILE" "$REL_PATH")"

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
            none)
                if [ -e "$TARGET" ]; then
                    SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
                else
                    if copy_or_convert_media_payload "$SRC_FILE" "$TARGET" "$REL_PATH_OUT"; then
                        COPIED_COUNT=$((COPIED_COUNT + 1))
                        apply_metadata_mtime "$SRC_FILE" "$TARGET"
                    else
                        ERROR_COUNT=$((ERROR_COUNT + 1))
                        log_warn "Copy failed: $SRC_FILE"
                    fi
                fi
                ;;
            index)
                if [ -n "${KNOWN_REL_PATHS[$REL_PATH]+x}" ] && [ -e "$TARGET" ]; then
                    SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
                elif [ -e "$TARGET" ]; then
                    SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
                else
                    if copy_or_convert_media_payload "$SRC_FILE" "$TARGET" "$REL_PATH_OUT"; then
                        COPIED_COUNT=$((COPIED_COUNT + 1))
                        KNOWN_REL_PATHS["$REL_PATH"]=1
                        apply_metadata_mtime "$SRC_FILE" "$TARGET"
                        SRC_SIZE="$(stat -c %s "$SRC_FILE" 2>>"$ERROR_LOG" || true)"
                        SRC_HASH="$(sha256sum "$SRC_FILE" 2>>"$ERROR_LOG" | awk '{print $1}')"
                        if [ -n "$SRC_SIZE" ] && [ -n "$SRC_HASH" ]; then
                            printf '%s\t%s\t%s\n' "$REL_PATH" "$SRC_HASH" "$SRC_SIZE" >> "$SOURCE_INDEX_FILE"
                        fi
                    else
                        ERROR_COUNT=$((ERROR_COUNT + 1))
                        log_warn "Copy failed: $SRC_FILE"
                    fi
                fi
                ;;
            signature)
                PREPARED_PART=""
                if ! prepare_signature_material "$SRC_FILE" "$REL_PATH" "$REL_PATH_OUT" "$TARGET" \
                    SRC_HASH SRC_SIZE PREPARED_PART; then
                    ERROR_COUNT=$((ERROR_COUNT + 1))
                else
                    SIG_KEY="${SRC_HASH}|${SRC_SIZE}"
                    HAVE_COUNT=${DEST_SIG_COUNT[$SIG_KEY]:-0}
                    USED_COUNT=${USED_SIG_COUNT[$SIG_KEY]:-0}

                    if [ "$USED_COUNT" -lt "$HAVE_COUNT" ]; then
                        SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
                        if [ -n "$PREPARED_PART" ]; then
                            rm -f "$PREPARED_PART" 2>/dev/null || true
                        fi
                    elif [ -e "$TARGET" ]; then
                        SKIPPED_COUNT=$((SKIPPED_COUNT + 1))
                        if [ -n "$PREPARED_PART" ]; then
                            rm -f "$PREPARED_PART" 2>/dev/null || true
                        fi
                    else
                        if [ -n "$PREPARED_PART" ]; then
                            if mv -f "$PREPARED_PART" "$TARGET" 2>>"$ERROR_LOG"; then
                                COPIED_COUNT=$((COPIED_COUNT + 1))
                                apply_metadata_mtime "$SRC_FILE" "$TARGET"
                            else
                                rm -f "$PREPARED_PART" 2>/dev/null || true
                                ERROR_COUNT=$((ERROR_COUNT + 1))
                                log_warn "Move failed after prepared conversion: $SRC_FILE"
                            fi
                        elif copy_or_convert_media_payload "$SRC_FILE" "$TARGET" "$REL_PATH_OUT"; then
                            COPIED_COUNT=$((COPIED_COUNT + 1))
                            apply_metadata_mtime "$SRC_FILE" "$TARGET"
                        else
                            ERROR_COUNT=$((ERROR_COUNT + 1))
                            log_warn "Copy failed: $SRC_FILE"
                        fi
                    fi

                    USED_SIG_COUNT[$SIG_KEY]=$((USED_COUNT + 1))
                fi
                ;;
        esac

        media_transfer_apply_pending_controls
        PROCESSED_COUNT=$((PROCESSED_COUNT + 1))
        print_progress_bar "$PROCESSED_COUNT" "$TOTAL_FILES" "$COPIED_COUNT" "$SKIPPED_COUNT" "$ERROR_COUNT"
    done < "$SORTED_LIST"

    if [ "$MEDIA_ABORTED_BY_USER" -eq 1 ]; then
        echo ""
        echo "Backup canceled by user."
        echo "Partial results may exist in: $DEST_DIR"
        echo "To continue, run media backup again with the same destination."
        echo "Already copied files in the destination will be skipped."
        echo "Log file: $ERROR_LOG"
        exit 130
    fi

    echo ""
    echo "Backup completed."
    echo "Summary:"
    echo " - Found:        $TOTAL_FILES"
    echo " - Copied:       $COPIED_COUNT"
    echo " - Skipped:      $SKIPPED_COUNT"
    echo " - Errors:       $ERROR_COUNT"
    echo " - Destination:  $DEST_DIR"
    echo " - Log file:     $ERROR_LOG"

    echo "$DEST_DIR" > "$LAST_DEST_FILE"

    if [ "$ERROR_COUNT" -gt 0 ]; then
        exit 1
    fi
    exit 0
}
