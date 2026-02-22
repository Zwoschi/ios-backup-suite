# iOS Backup Suite (Linux)

Interactive terminal app for backing up media from iPhone and iPad devices and creating/restoring full iOS/iPadOS device backups on Linux.

## Warning

- Not all features are currently fully tested.
- Use this software at your own risk.
- Always validate backups and restores with your own test routine before relying on them.

## Current Status

- The main app is interactive.
- Start it without arguments.
- Supported runtime flag: `--help` (prints usage and a README reference).
- Any other runtime argument is rejected.
- Device scope: works with USB/network-connected Apple mobile devices supported by `libimobiledevice` (including iPhone and iPad).

## What It Does

- Media backup workflow (photos/videos) from iPhone/iPad storage.
- Full iOS/iPadOS device backup workflow (Apple-compatible backup set via `idevicebackup2`):
  - Full backup
  - Incremental update
  - Restore

## Requirements

### Platform

- Linux only
- Bash runtime

### Required external tools

Core tools checked at runtime include:

- `flock`
- `ifuse`
- `idevice_id`
- `ideviceinfo`
- `idevicebackup2`
- `exiftool`
- `ffmpeg`
- `ffprobe`

The app also relies on common system utilities such as `find`, `mountpoint`, `stat`, `sort`, `mktemp`, `sha256sum`, `awk`, `touch`, `cp`, `df`, `dirname`, `basename`, `date`, `sed`, `mkdir`, `rm`, `du`, and `mv`.

### Missing dependency handling

- On startup, missing required tools are detected.
- The app can offer automatic installation through detected package managers:
  - `apt-get`
  - `apt`
  - `dnf`
  - `pacman`
  - `zypper`
- Installation requires root privileges (`sudo` or root user).
- If automatic installation is unavailable, the app aborts and asks for manual installation.

## Installation

Install for current user:

```bash
chmod +x install.sh uninstall.sh
./install.sh
```

Installed paths:

- `~/.local/bin/ios-backup-suite`
- `~/.local/lib/ios-backup-suite/`

Installer help:

```bash
./install.sh --help
```

Uninstall:

```bash
./uninstall.sh
```

## Running the App

From repository:

```bash
chmod +x bin/ios-backup-suite
./bin/ios-backup-suite
```

From user install:

```bash
~/.local/bin/ios-backup-suite
```

Argument behavior (current implementation):

```bash
./bin/ios-backup-suite --help
# Usage: ios-backup-suite [--help]
# ...
# Documentation: /path/to/README.md

./bin/ios-backup-suite --invalid
# Error: Unknown option '--invalid'.
# Run 'ios-backup-suite --help' for usage.
```

## Interactive Flows

Start screen:

1. Media backup (photos/videos)
2. Full iOS/iPadOS device backup workflow

Navigation:

- At prompts that support it, type `b` to go back.
- At backup type selection, `b` exits the program gracefully.

## Media Backup Details

### Step flow

1. Select transport:
   - USB (recommended)
   - Network (Wi-Fi, trusted pairing required)
2. Select destination directory.
3. Select backup mode:
   - `1` Full copy, flat output
   - `2` New media only, flat output
   - `3` New media only, source-like folder structure
4. For modes `2/3`, select detection method:
   - `index` (faster, path/index-state dependent)
   - `signature` (hash+size based, rename-safe, slower)
5. Select source scope:
   - All known sources (`DCIM` + selected PhotoData original locations)
   - `DCIM` only
6. Select format handling:
   - Keep original formats
   - Convert to compatibility formats (`HEIC/HEIF -> JPG`, HEVC video -> H.264 MP4 when needed)
7. Confirm and start.

### Source handling

- Aux files are excluded: `.aae`, `.plist`.
- Source scan computes preflight totals and expected copy size.
- If no known media directories are found on mounted device, backup aborts with guidance.

### Output behavior

- Flat layout uses collision-resistant names:
  - `<stem>__<hash8>.<ext>`
- Structured layout keeps source-like relative paths.
- Metadata-based mtime preservation is applied where available (`exiftool` date tags).

### Incremental tracking

- Index-based mode stores source records in destination:
  - `DEST/.ios-backup-suite.source.index`
- Signature mode compares hash+size signatures against destination files.

### Conversion and acceleration

- Conversion uses `ffmpeg`.
- Backend selection:
  - CPU
  - GPU auto-detect (tries `vaapi`, `nvenc`, `qsv`, `amf`)
- If requested GPU backend is unavailable, conversion falls back to CPU.

### Live Photo handling in conversion mode

- Two-phase analysis identifies Live Photo still/video pairs.
- Confirmed companion videos are skipped in convert mode to avoid duplicate payload.
- Fallback matching by filename stem is used when metadata is incomplete.

### Transfer controls

- During media transfer:
  - `p` requests pause (after current file)
  - `q` requests safe cancel
- Resume flow validates that the original source device is reconnected.

## iOS Device Backup Details

### Step flow

1. Select backup root directory (default from saved config, fallback default: `~/Backups/iOSDeviceBackups`).
2. Select mode:
   - Full backup
   - Backup update (incremental)
   - Restore from local backup set
3. Select encryption mode for backup/update:
   - Encrypted (default/recommended)
   - Unencrypted

### Device and safety checks

- Requires exactly one connected USB iOS/iPadOS device.
- Device unlock is required; app re-prompts until unlocked or canceled.
- Optional alias management for connected UDIDs.
- Preflight disk-space warning is shown when host free space may be insufficient.

### Backup/update behavior

- Backup set path:
  - `<backup_root>/<UDID>/`
- Full backup replaces existing set for that UDID.
- Update requires an existing valid backup set.
- Encryption mode metadata file:
  - `<backup_root>/.<UDID>.mode`
- Update checks encryption compatibility when metadata is available.

### Restore behavior

- Restore source directory must look like a valid `idevicebackup2` set (`Manifest.db` or `Manifest.mbdb`, or `idevicebackup2 info` success).
- If restore path basename looks like a different UDID, explicit confirmation is required.
- Final confirmation is required before restore starts.

### Password handling

- If needed, backup encryption password is prompted securely.
- Optional environment variable for backup/restore password injection:
  - `IPHONE_BACKUP_PASSWORD`

## UDID Alias Handling

- Alias storage file: `~/.config/ios-backup-suite/udid_aliases.tsv` (or `/tmp` fallback config path).
- Alias rules:
  - Letters and digits only
  - Non-empty
  - Unique across devices (case-insensitive uniqueness check)
- Aliases are used in interactive device listings.

## Data, Logs, and State

Default persistent paths:

- Config directory: `~/.config/ios-backup-suite`
- State directory: `~/.local/state/ios-backup-suite`
- Logs: `~/.local/state/ios-backup-suite/logs`
- Last media destination: `~/.config/ios-backup-suite/last_destination.txt`
- Last iOS backup root: `~/.config/ios-backup-suite/device_backup_root.txt`
- UDID aliases: `~/.config/ios-backup-suite/udid_aliases.tsv`

Fallback behavior:

- If config/state paths are not writable, runtime falls back to `/tmp/ios-backup-suite/...`.

## Safety and Reliability

- Single-run lock prevents concurrent active runs:
  - lock file under config dir (or `/tmp` fallback)
- Exit cleanup always attempts:
  - temp file cleanup
  - iOS mount unmount
  - lock release
- Long-running operations support interactive pause/resume/cancel controls.

## Exit Behavior

Current behavior summary:

- `0`: successful completion or graceful exit from top selection.
- `1`: general failure (dependency issues, invalid state, user decline in guarded paths, runtime errors).
- `130`: interrupt/cancel during active transfer or interruptible operation.

## Troubleshooting

- Missing tools at startup:
  - Install required dependencies manually, or allow prompted auto-install.
- No iOS/iPadOS device detected:
  - Connect via USB, unlock device, tap Trust.
  - Validate pairing with `idevicepair validate` and pair if required.
- Failed mount:
  - Check `ifuse` and FUSE setup.
  - Retry after reconnect/unlock.
- Network mode cannot find device:
  - Device must be trusted and visible via `idevice_id -n`.
  - Initial USB trust pairing may be required.
- Another run already active:
  - Close the other active run (lock protection).
- Low free space warning:
  - Free up space or explicitly confirm continue when prompted.

## Repository Layout

- `bin/ios-backup-suite`: app entrypoint, module loading, top-level interactive selection
- `lib/ios-backup-suite/core.sh`: shared constants, logging, path helpers, progress helpers
- `lib/ios-backup-suite/deps.sh`: dependency checks and package manager install logic
- `lib/ios-backup-suite/device.sh`: device detection, UDID validation, alias management, mode mapping
- `lib/ios-backup-suite/runtime.sh`: runtime path init, lock lifecycle, interruptible command wrapper, cleanup hooks
- `lib/ios-backup-suite/media.sh`: media backup workflow, conversion, preflight, copy/skip logic, transfer controls
- `lib/ios-backup-suite/iphone.sh`: iOS/iPadOS device backup/update/restore workflow and encryption handling
- `install.sh`: user-local installer
- `uninstall.sh`: remove user-local installation
- `tests/manual_regression.sh`: lightweight manual regression checks

## Manual Validation

Syntax checks:

```bash
bash -n bin/ios-backup-suite lib/ios-backup-suite/*.sh install.sh uninstall.sh tests/manual_regression.sh
```

Manual regression script:

```bash
./tests/manual_regression.sh
```

Behavior spot-checks:

```bash
./bin/ios-backup-suite --help
./install.sh --help
```

## License

MIT. See `LICENSE`.
