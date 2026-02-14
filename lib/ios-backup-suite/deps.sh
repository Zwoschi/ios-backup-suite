# shellcheck shell=bash
# deps.sh — dependency detection, installation, and unmount command selection

_IBS_PKG_MGR=""
_IBS_INSTALL_PKGS=()
_IBS_INSTALL_CMD=""

print_required_install_hint() {
    local missing=("$@")
    local cmd=""
    echo "Error: Missing required commands: ${missing[*]}"
    echo "Installation hint for required tools:"

    cmd="$(build_install_command_for_missing "${missing[@]}")"
    if [ -n "$cmd" ]; then
        echo "  $cmd"
        if command -v brew >/dev/null 2>&1; then
            echo "  Note: FUSE may require separate setup on macOS."
        fi
    else
        echo "  Please install the missing programs via your distribution package manager."
    fi
}

build_install_command_for_missing() {
    local missing=("$@")
    local need_ifuse=0
    local need_imobile=0
    local need_fuse=0
    local need_ffmpeg=0
    local need_exiftool=0
    local need_util_linux=0
    local cmd=""
    local packages=()

    _IBS_PKG_MGR=""
    _IBS_INSTALL_PKGS=()

    for c in "${missing[@]}"; do
        case "$c" in
            ifuse)
                need_ifuse=1
                ;;
            idevicebackup2|idevice_id|ideviceinfo)
                need_imobile=1
                ;;
            fusermount|fusermount3)
                need_fuse=1
                ;;
            ffprobe|ffmpeg)
                need_ffmpeg=1
                ;;
            exiftool)
                need_exiftool=1
                ;;
            flock)
                need_util_linux=1
                ;;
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
        if [ "${#packages[@]}" -gt 0 ]; then
            cmd="sudo apt-get update && sudo apt-get install -y ${packages[*]}"
        fi
    elif command -v dnf >/dev/null 2>&1; then
        _IBS_PKG_MGR="dnf"
        [ "$need_ifuse" -eq 1 ] && packages+=("ifuse")
        [ "$need_imobile" -eq 1 ] && packages+=("libimobiledevice")
        [ "$need_fuse" -eq 1 ] && packages+=("fuse3")
        [ "$need_ffmpeg" -eq 1 ] && packages+=("ffmpeg")
        [ "$need_exiftool" -eq 1 ] && packages+=("perl-Image-ExifTool")
        [ "$need_util_linux" -eq 1 ] && packages+=("util-linux")
        if [ "${#packages[@]}" -gt 0 ]; then
            cmd="sudo dnf install -y ${packages[*]}"
        fi
    elif command -v pacman >/dev/null 2>&1; then
        _IBS_PKG_MGR="pacman"
        [ "$need_ifuse" -eq 1 ] && packages+=("ifuse")
        [ "$need_imobile" -eq 1 ] && packages+=("libimobiledevice")
        [ "$need_fuse" -eq 1 ] && packages+=("fuse3")
        [ "$need_ffmpeg" -eq 1 ] && packages+=("ffmpeg")
        [ "$need_exiftool" -eq 1 ] && packages+=("perl-image-exiftool")
        [ "$need_util_linux" -eq 1 ] && packages+=("util-linux")
        if [ "${#packages[@]}" -gt 0 ]; then
            cmd="sudo pacman -S --needed ${packages[*]}"
        fi
    elif command -v zypper >/dev/null 2>&1; then
        _IBS_PKG_MGR="zypper"
        [ "$need_ifuse" -eq 1 ] && packages+=("ifuse")
        [ "$need_imobile" -eq 1 ] && packages+=("libimobiledevice")
        [ "$need_fuse" -eq 1 ] && packages+=("fuse3")
        [ "$need_ffmpeg" -eq 1 ] && packages+=("ffmpeg")
        [ "$need_exiftool" -eq 1 ] && packages+=("exiftool")
        [ "$need_util_linux" -eq 1 ] && packages+=("util-linux")
        if [ "${#packages[@]}" -gt 0 ]; then
            cmd="sudo zypper install -y ${packages[*]}"
        fi
    elif command -v brew >/dev/null 2>&1; then
        _IBS_PKG_MGR="brew"
        [ "$need_ifuse" -eq 1 ] && packages+=("ifuse")
        [ "$need_imobile" -eq 1 ] && packages+=("libimobiledevice")
        [ "$need_ffmpeg" -eq 1 ] && packages+=("ffmpeg")
        [ "$need_exiftool" -eq 1 ] && packages+=("exiftool")
        if [ "${#packages[@]}" -gt 0 ]; then
            cmd="brew install ${packages[*]}"
        fi
    fi

    _IBS_INSTALL_PKGS=("${packages[@]}")
    _IBS_INSTALL_CMD="$cmd"
    printf '%s' "$cmd"
}

_run_install_command() {
    local mgr="$1"
    shift
    case "$mgr" in
        apt-get) sudo apt-get update && sudo apt-get install -y "$@" ;;
        dnf)     sudo dnf install -y "$@" ;;
        pacman)  sudo pacman -S --needed --noconfirm "$@" ;;
        zypper)  sudo zypper install -y "$@" ;;
        brew)    brew install "$@" ;;
        *)       return 1 ;;
    esac
}

_verify_commands_installed() {
    hash -r 2>/dev/null || true
    local still_missing=()
    local c
    for c in "$@"; do
        if ! command -v "$c" >/dev/null 2>&1; then
            still_missing+=("$c")
        fi
    done
    if [ "${#still_missing[@]}" -eq 0 ]; then
        echo "Dependencies installed successfully."
        return 0
    fi
    echo "Automatic installation finished, but some commands are still missing: ${still_missing[*]}"
    return 1
}

handle_missing_dependencies() {
    local missing=("$@")
    local cmd=""
    local answer=""

    echo "Error: Missing required commands: ${missing[*]}"
    build_install_command_for_missing "${missing[@]}" >/dev/null
    cmd="$_IBS_INSTALL_CMD"

    if [ -z "$cmd" ]; then
        print_required_install_hint "${missing[@]}"
        exit 1
    fi

    if [ "$AUTO_YES" -eq 1 ]; then
        if [ "$AUTO_INSTALL_DEPS" -eq 1 ]; then
            if _run_install_command "$_IBS_PKG_MGR" "${_IBS_INSTALL_PKGS[@]}"; then
                if _verify_commands_installed "${missing[@]}"; then
                    return 0
                fi
                echo "Install command:"
                echo "  $cmd"
                exit 1
            fi
            echo "Automatic installation failed."
            echo "Install command:"
            echo "  $cmd"
            exit 1
        fi
        echo "Non-interactive run: automatic dependency installation is not attempted."
        echo "Use --auto-install-deps with --yes to allow automatic install."
        echo "Install command:"
        echo "  $cmd"
        exit 1
    fi

    read -r -p "Install missing dependencies automatically now? [y/N]: " answer
    if [[ "$answer" =~ ^[Yy]$ ]]; then
        if _run_install_command "$_IBS_PKG_MGR" "${_IBS_INSTALL_PKGS[@]}"; then
            if _verify_commands_installed "${missing[@]}"; then
                return 0
            fi
            echo "Install command:"
            echo "  $cmd"
            exit 1
        fi
        echo "Automatic installation failed."
        echo "Install command:"
        echo "  $cmd"
        exit 1
    fi

    echo "Install command:"
    echo "  $cmd"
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
        echo "Error: Neither 'fusermount' nor 'fusermount3' found."
        echo "Please install FUSE 3 tools (e.g. package 'fuse3')."
        exit 1
    fi
}
