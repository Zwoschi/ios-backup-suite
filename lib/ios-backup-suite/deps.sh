# shellcheck shell=bash
# shellcheck disable=SC2034
# deps.sh - dependency detection and optional install helpers

UNMOUNT_CMD=""
UNMOUNT_ARGS=()

_IBS_PKG_MGR=""
_IBS_INSTALL_PKGS=()
_IBS_INSTALL_CMD=""

_root_exec() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
        return $?
    fi

    if command -v sudo >/dev/null 2>&1; then
        sudo "$@"
        return $?
    fi

    echo "Error: Root privileges are required to install missing tools, but 'sudo' is not available."
    return 1
}

build_install_command_for_missing() {
    local missing=("$@")
    local need_ifuse=0
    local need_imobile=0
    local need_fuse=0
    local need_ffmpeg=0
    local need_exiftool=0
    local need_util_linux=0
    local packages=()
    local cmd=""
    local c=""

    _IBS_PKG_MGR=""
    _IBS_INSTALL_PKGS=()

    for c in "${missing[@]}"; do
        case "$c" in
            ifuse) need_ifuse=1 ;;
            idevicebackup2|idevice_id|ideviceinfo|idevicepair) need_imobile=1 ;;
            fusermount|fusermount3) need_fuse=1 ;;
            ffprobe|ffmpeg) need_ffmpeg=1 ;;
            exiftool) need_exiftool=1 ;;
            flock) need_util_linux=1 ;;
        esac
    done

    if command -v apt-get >/dev/null 2>&1; then
        _IBS_PKG_MGR="apt-get"
        [ "$need_ifuse" -eq 1 ] && packages+=("ifuse")
        [ "$need_imobile" -eq 1 ] && packages+=("libimobiledevice-utils")
        [ "$need_fuse" -eq 1 ] && packages+=("fuse3")
        [ "$need_ffmpeg" -eq 1 ] && packages+=("ffmpeg")
        [ "$need_exiftool" -eq 1 ] && packages+=("libimage-exiftool-perl")
        [ "$need_util_linux" -eq 1 ] && packages+=("util-linux")
        [ "${#packages[@]}" -gt 0 ] && cmd="sudo apt-get update && sudo apt-get install -y ${packages[*]}"
    elif command -v apt >/dev/null 2>&1; then
        _IBS_PKG_MGR="apt"
        [ "$need_ifuse" -eq 1 ] && packages+=("ifuse")
        [ "$need_imobile" -eq 1 ] && packages+=("libimobiledevice-utils")
        [ "$need_fuse" -eq 1 ] && packages+=("fuse3")
        [ "$need_ffmpeg" -eq 1 ] && packages+=("ffmpeg")
        [ "$need_exiftool" -eq 1 ] && packages+=("libimage-exiftool-perl")
        [ "$need_util_linux" -eq 1 ] && packages+=("util-linux")
        [ "${#packages[@]}" -gt 0 ] && cmd="sudo apt update && sudo apt install -y ${packages[*]}"
    elif command -v dnf >/dev/null 2>&1; then
        _IBS_PKG_MGR="dnf"
        [ "$need_ifuse" -eq 1 ] && packages+=("ifuse")
        [ "$need_imobile" -eq 1 ] && packages+=("libimobiledevice")
        [ "$need_fuse" -eq 1 ] && packages+=("fuse3")
        [ "$need_ffmpeg" -eq 1 ] && packages+=("ffmpeg")
        [ "$need_exiftool" -eq 1 ] && packages+=("perl-Image-ExifTool")
        [ "$need_util_linux" -eq 1 ] && packages+=("util-linux")
        [ "${#packages[@]}" -gt 0 ] && cmd="sudo dnf install -y ${packages[*]}"
    elif command -v pacman >/dev/null 2>&1; then
        _IBS_PKG_MGR="pacman"
        [ "$need_ifuse" -eq 1 ] && packages+=("ifuse")
        [ "$need_imobile" -eq 1 ] && packages+=("libimobiledevice")
        [ "$need_fuse" -eq 1 ] && packages+=("fuse3")
        [ "$need_ffmpeg" -eq 1 ] && packages+=("ffmpeg")
        [ "$need_exiftool" -eq 1 ] && packages+=("perl-image-exiftool")
        [ "$need_util_linux" -eq 1 ] && packages+=("util-linux")
        [ "${#packages[@]}" -gt 0 ] && cmd="sudo pacman -S --needed ${packages[*]}"
    elif command -v zypper >/dev/null 2>&1; then
        _IBS_PKG_MGR="zypper"
        [ "$need_ifuse" -eq 1 ] && packages+=("ifuse")
        [ "$need_imobile" -eq 1 ] && packages+=("libimobiledevice")
        [ "$need_fuse" -eq 1 ] && packages+=("fuse3")
        [ "$need_ffmpeg" -eq 1 ] && packages+=("ffmpeg")
        [ "$need_exiftool" -eq 1 ] && packages+=("exiftool")
        [ "$need_util_linux" -eq 1 ] && packages+=("util-linux")
        [ "${#packages[@]}" -gt 0 ] && cmd="sudo zypper install -y ${packages[*]}"
    fi

    _IBS_INSTALL_PKGS=("${packages[@]}")
    _IBS_INSTALL_CMD="$cmd"
    printf '%s' "$cmd"
}

_run_install_command() {
    local mgr="$1"
    shift
    case "$mgr" in
        apt-get) _root_exec apt-get update && _root_exec apt-get install -y "$@" ;;
        apt)     _root_exec apt update && _root_exec apt install -y "$@" ;;
        dnf)     _root_exec dnf install -y "$@" ;;
        pacman)  _root_exec pacman -S --needed --noconfirm "$@" ;;
        zypper)  _root_exec zypper install -y "$@" ;;
        *)       return 1 ;;
    esac
}

_verify_commands_installed() {
    local still_missing=()
    local c=""

    hash -r 2>/dev/null || true
    for c in "$@"; do
        if ! command -v "$c" >/dev/null 2>&1; then
            still_missing+=("$c")
        fi
    done

    if [ "${#still_missing[@]}" -eq 0 ]; then
        return 0
    fi

    echo "Still missing after installation: ${still_missing[*]}"
    return 1
}

handle_missing_dependencies() {
    local missing=("$@")
    local cmd=""
    local answer=""

    echo "Error: Required tools are missing: ${missing[*]}"
    build_install_command_for_missing "${missing[@]}" >/dev/null
    cmd="$_IBS_INSTALL_CMD"

    if [ -z "$cmd" ]; then
        echo "Automatic installation is not available for this system."
        echo "Install the missing tools manually with your package manager."
        exit 1
    fi

    echo "Suggested install command:"
    echo "  $cmd"

    if ! read -r -p "Install missing tools automatically now? (requires root) [y/N]: " answer; then
        answer="n"
    fi

    if [[ "$answer" =~ ^[Yy]$ ]]; then
        if _run_install_command "$_IBS_PKG_MGR" "${_IBS_INSTALL_PKGS[@]}"; then
            if _verify_commands_installed "${missing[@]}"; then
                echo "All required tools were installed successfully."
                return 0
            fi
        fi
        echo "Automatic installation failed."
    fi

    exit 1
}

pick_unmount_cmd() {
    if command -v fusermount >/dev/null 2>&1; then
        UNMOUNT_CMD="fusermount"
        UNMOUNT_ARGS=(-u)
    elif command -v fusermount3 >/dev/null 2>&1; then
        UNMOUNT_CMD="fusermount3"
        UNMOUNT_ARGS=(-u)
    else
        handle_missing_dependencies fusermount
        if command -v fusermount >/dev/null 2>&1; then
            UNMOUNT_CMD="fusermount"
            UNMOUNT_ARGS=(-u)
        elif command -v fusermount3 >/dev/null 2>&1; then
            UNMOUNT_CMD="fusermount3"
            UNMOUNT_ARGS=(-u)
        else
            echo "Error: FUSE unmount tool not found ('fusermount' or 'fusermount3')."
            exit 1
        fi
    fi
}

ensure_commands_available() {
    local required=("$@")
    local missing=()
    local cmd=""

    for cmd in "${required[@]}"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
        fi
    done

    if [ "${#missing[@]}" -gt 0 ]; then
        handle_missing_dependencies "${missing[@]}"
    fi
}

ensure_linux_only() {
    local kernel=""

    kernel="$(uname -s 2>/dev/null || true)"
    if [ "$kernel" != "Linux" ]; then
        echo "Error: This program currently supports Linux only."
        echo "Detected platform: ${kernel:-unknown}"
        exit 1
    fi
}

ensure_all_dependencies_loaded() {
    ensure_commands_available \
        flock ifuse idevice_id ideviceinfo idevicebackup2 exiftool ffmpeg ffprobe \
        find mountpoint stat sort mktemp sha256sum awk touch cp df dirname basename \
        date sed mkdir rm du mv
    pick_unmount_cmd
}
