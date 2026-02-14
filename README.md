# iOS Backup Suite (Linux)

[Deutsche Version](README.de.md)

A Bash-based iOS backup suite for Linux with media export and full device backup workflows.

Creator: `Zwoschi`

## Features

- Interactive and non-interactive runs
- Navigate back to the previous step by typing `b` at any interactive prompt
- Saved default destination for later runs
- Three clear backup modes
- Optional source scope selection (`dcim` or `all`)
- Preflight disk space check with low-space policy (media and iOS device backups)
- Timestamped run logs
- Optional systemd user timer for unattended runs

## Project Structure

- `bin/ios-backup-suite`: entrypoint (CLI parsing, dispatch)
- `lib/ios-backup-suite/`: sourced modules
  - `core.sh`: constants, logging, path utils, UI helpers
  - `deps.sh`: dependency detection and installation
  - `device.sh`: UDID alias management, device connection, mode mapping
  - `runtime.sh`: runtime paths, file locking, exit handler
  - `iphone.sh`: iPhone backup, restore, encryption
  - `media.sh`: media backup workflow, conversion, copy loop
- `install.sh`: installer for local user setup
- `uninstall.sh`: remove installed files and timer
- `systemd/`: service/timer templates

## Requirements

Required for `Media` backup:

- `ifuse`
- `libimobiledevice` (or `libimobiledevice-utils` depending on distro)
- `fuse3` (`fusermount` or `fusermount3`)
- `exiftool`

Required for `iOS device` backup:

- `idevicebackup2`
- `idevice_id`
- `ideviceinfo`
  (usually provided by `libimobiledevice` / `libimobiledevice-utils`)

Additional tools depending on mode/options:

- `ffmpeg`/`ffprobe` (required only with `--convert-compatible`)

Common distro install (example):

```bash
# Debian/Ubuntu
sudo apt-get update
sudo apt-get install -y ifuse libimobiledevice-utils fuse3 ffmpeg libimage-exiftool-perl
```

Dependency handling on startup:

- The script checks required commands before backup starts.
- If commands are missing, it prompts for automatic installation (`[y/N]`).
- If you select `n`, it prints the exact install command for your package manager.
- In non-interactive mode (`--yes`), no automatic install is attempted unless `--auto-install-deps` is set.

## Quick Start

```bash
chmod +x bin/ios-backup-suite
./bin/ios-backup-suite
```

## CLI Options

```text
# Common options
-h, --help
--backup-kind KIND          (media|iphone)
-d, --dest PATH
-y, --yes
--auto-install-deps         (only with --yes: allow automatic dependency installation)
--dry-run
--json
--log-file PATH
--log-level LEVEL           (error|warn|info|debug)
--allow-low-space

# Media mode (--backup-kind media)
-m, --mode MODE             (1|2|3)
--detect-mode MODE          (index|hash, only relevant for mode 2/3)
--convert-compatible        (convert HEIC/HEIF and HEVC)
--media-transport T         (usb|network)
--media-udid ID             (optional device selector for network: UDID or alias)
--mount-point PATH
-s, --source-scope SCOPE    (dcim|all)
--include-photodata

# iOS device mode (--backup-kind iphone)
-d, --dest PATH             Backup root directory (default ~/Backups/iOSDeviceBackups)
--iphone-mode MODE          (full|update|restore)
--iphone-encryption MODE    (encrypted|unencrypted)
--udid ID                   (optional device selector: UDID or alias)
--set-udid-alias SPEC       (set/rename UDID alias: UDID=ALIAS; alias letters/digits only)
--list-udid-aliases         (list connected UDIDs with optional alias; standalone call)
--restore                   (restore iOS device from an existing backup set; only with --restore-dir)
--restore-dir PATH          (backup set path for restore; only with --restore)
```

`--backup-kind iphone` and `--iphone-*` option names are kept for backward compatibility; they refer to iOS device backup mode.

`--allow-low-space` is primarily for unattended runs. Without it, `--yes` will abort on low-space preflight warning.
`--dry-run` performs checks/preflight and reports what would happen without copying media or running iOS device backup writes.
`--json` prints a final machine-readable JSON status line (recommended for automation).
`--log-file` writes logs to a custom path.
`--log-level` controls console verbosity (`error|warn|info|debug`).
`--source-scope all` is equivalent to including all available sources (DCIM + PhotoData originals).
`--include-photodata` enables PhotoData source in addition to DCIM.
`--convert-compatible` converts Apple media formats for compatibility:
- `HEIC/HEIF -> JPEG`
- `HEVC (H.265) video -> H.264 MP4`
- Live Photos: companion video is skipped only when a Live-Photo pair is confirmed via metadata.
When `--convert-compatible` is combined with `--detect-mode hash`, incremental runs can take significantly longer due to per-file conversion/hash checks.
With `--yes` and no explicit `--mode`, the script defaults to `mode 2` (new media only).

## First Selection (Interactive)

At startup, select backup kind first:

1. `Media` (photo/video export)
2. `iOS device` (device backup via `idevicebackup2`)

Path handling:

- `Media`: asks for destination path and suggests the last used path.
- `iOS device`: asks for backup root directory and suggests the last used path (default `~/Backups/iOSDeviceBackups`). Each device is stored in `<backup_root>/<UDID>/`.

## Mode Overview

1. `Backup kind: Media`
- Exports photos/videos from iOS device storage.
- Media sub-modes:
`Mode 1`: Full copy (flat media folder).
`Mode 2`: New media only (flat media folder).
`Mode 3`: Source-like folder structure (new media only).
- For Media mode `2/3`, detection is required:
`index`: faster, path/index-state dependent
`hash`: rename-safe, slower

2. `Backup kind: iOS device`
- Creates device backups via `idevicebackup2`.
- iOS device sub-modes:
`full`: full backup (replaces existing set for same UDID)
`update`: incremental backup update (requires existing set)
`restore`: restore an existing backup set to the iOS device
- For `full/update`: encryption selection:
`encrypted` or `unencrypted`

## Interactive Selection Flow

When running interactively, selection follows this sequence. Type `b` at any prompt to go back to the previous step (at the first step, `b` returns to backup kind selection; at backup kind, `b` exits gracefully):

1. Backup kind (`Media` or `iOS device`)
2. For `Media`:
- Transport (`USB` or `Network/Wi-Fi`)
- Destination directory
- Main mode (`1/2/3`)
- Detection method (`index/hash`) for mode `2` or `3`
- Source scope (`dcim/all`)
- Format handling (keep originals or `--convert-compatible`)
- Start confirmation
3. For `iOS device`:
- Backup directory (pre-filled with last-used or default path, tab-completion supported)
- iOS device mode (`full`, `update` or `restore`)
- For `full/update`: encryption (`encrypted` or `unencrypted`)
- Option: UDID alias management (set/rename) in interactive runs
- Device unlock check (prompts to unlock if device is locked)
- USB safety rule: exactly one iOS device must be connected (if multiple are connected, a warning is shown and the script re-checks after disconnecting extras)
- Disk space pre-flight check (warns if host storage may be insufficient)
- For `full/update`: start backup
- For `restore`: start restore

## Manual Mode Examples

Media mode (`--backup-kind media`):

```bash
# Mode 1: full copy, DCIM only
./bin/ios-backup-suite --mode 1 --source-scope dcim

# Mode 1: full copy, all available sources
./bin/ios-backup-suite --mode 1 --source-scope all

# Mode 2: new media only, flat output, index detection
./bin/ios-backup-suite --mode 2 --detect-mode index --source-scope dcim

# Mode 2: new media only, flat output, hash detection
./bin/ios-backup-suite --mode 2 --detect-mode hash --source-scope all

# Mode 3: source-like output, index detection
./bin/ios-backup-suite --mode 3 --detect-mode index --source-scope dcim

# Mode 3: source-like output, hash detection
./bin/ios-backup-suite --mode 3 --detect-mode hash --source-scope all

# Mode 2 with compatibility conversion
./bin/ios-backup-suite --mode 2 --detect-mode index --convert-compatible --source-scope dcim

# Mode 2 over network (Wi-Fi), interactive device selection
./bin/ios-backup-suite --mode 2 --detect-mode index --media-transport network --source-scope dcim

# Mode 2 over network with fixed UDID
./bin/ios-backup-suite --mode 2 --detect-mode index --media-transport network --media-udid YOUR_DEVICE_UDID --source-scope dcim

# Dry-run preflight only (no copy)
./bin/ios-backup-suite --mode 2 --detect-mode index --source-scope dcim --dry-run

# JSON output + custom log path
./bin/ios-backup-suite --mode 2 --detect-mode hash --json --log-file /tmp/ios-backup-suite.log
```

iOS device mode (`--backup-kind iphone`):

```bash
# iOS device full backup (encrypted)
./bin/ios-backup-suite --backup-kind iphone --iphone-mode full --iphone-encryption encrypted

# iOS device full backup to custom directory
./bin/ios-backup-suite --backup-kind iphone --iphone-mode full --iphone-encryption encrypted --dest /mnt/backup/iphone

# iOS device backup update (incremental)
./bin/ios-backup-suite --backup-kind iphone --iphone-mode update --iphone-encryption encrypted

# iOS device backup dry-run checks only
./bin/ios-backup-suite --backup-kind iphone --iphone-mode update --iphone-encryption encrypted --dry-run

# iOS device restore (explicit backup set path is required)
./bin/ios-backup-suite --backup-kind iphone --restore --restore-dir "$HOME/Backups/iOSDeviceBackups/YOUR_DEVICE_UDID" --udid YOUR_DEVICE_UDID

# iOS device restore alternatively via --iphone-mode
./bin/ios-backup-suite --backup-kind iphone --iphone-mode restore --restore --restore-dir "$HOME/Backups/iOSDeviceBackups/YOUR_DEVICE_UDID" --udid YOUR_DEVICE_UDID

# Set/rename UDID alias (can be done later at any time)
./bin/ios-backup-suite --set-udid-alias YOUR_DEVICE_UDID=Julian

# Print connected UDIDs with aliases
./bin/ios-backup-suite --list-udid-aliases
```

## Rename Behavior

- `index` detection is not fully rename-safe.
- `hash` detection is rename-safe (based on hash+size signature count).

Use `hash` if files may be renamed or moved between runs.

## iOS Device Backup Rules

- Uses `idevicebackup2` backup structure to stay compatible with iTunes/Finder restore workflows.
- Restore can be executed via `--backup-kind iphone --restore`.
- Media transfer can optionally run via `--media-transport network`.
- CLI restore requires `--restore` and `--restore-dir` together.
- USB operation (media via USB, iOS device backup, restore) is only allowed when exactly one iOS device is connected.
- On UDID mismatch between backup folder and target device, a warning is shown and an explicit `y/n` confirmation is required.
- With `--yes`, `--udid` is required for restore unless exactly one backup UDID is available.
- For detected devices without alias, interactive runs ask again whether an alias should be set (`y/n`).
- Device selection shows `Alias (UDID)` and aliases can be set/renamed later via the interactive alias-management option.
- When using `--udid` or `--media-udid`, you can provide either UDID or a saved alias.
- Alias names must contain letters and digits only.
- An alias can only be assigned once (unique per UDID).
- Alias matching is case-insensitive (`Julian` = `julian` = `JuLian`).
- If an alias is provided but not configured, the script aborts with a clear error message.
- Backups are separated per iOS device UDID.
- iOS device backup and restore remain USB-only.
- `update` requires an existing backup set for the same UDID.
- Encryption mode metadata is stored in the backup root (`.<UDID>.mode`) and checked on update when available.
- To switch encryption mode, create a new `full` backup (old set is replaced for that UDID).
- If metadata is missing after moving backups to another computer, update can still proceed (with a warning) based on current device encryption state.

## Install for Current User

```bash
chmod +x install.sh uninstall.sh
./install.sh
```

Installs to:

- `~/.local/bin/ios-backup-suite`
- `~/.local/lib/ios-backup-suite/` (sourced modules)

### Install with systemd timer

```bash
./install.sh --enable-timer --dest /mnt/backup/ios-device --mode 2 --detect-mode index
```

Allow low-space override for daemon usage:

```bash
./install.sh --enable-timer --dest /mnt/backup/ios-device --mode 2 --detect-mode index --allow-low-space
```

With network transport (media) for timer runs:

```bash
./install.sh --enable-timer --dest /mnt/backup/ios-device --mode 2 --detect-mode index --media-transport network --media-udid YOUR_DEVICE_ID_OR_ALIAS
```

## Manual systemd setup

Copy templates from `systemd/` to `~/.config/systemd/user/`.
Edit `~/.config/systemd/user/ios-backup-suite.service` and replace `/ABSOLUTE/DESTINATION/PATH` with your real backup destination.
Then run:

```bash
systemctl --user daemon-reload
systemctl --user enable --now ios-backup-suite.timer
```

## Logs and State

- Logs: `~/.local/state/ios-backup-suite/logs/`
- Last destination: `~/.config/ios-backup-suite/last_destination.txt`

If storage fills during copy, script logs a dedicated low-space abort message and exits with code `2`.

## Exit Codes

- `0`: success
- `1`: general error / invalid arguments / missing dependency / user abort
- `2`: backup aborted due to disk full during copy

## Troubleshooting

- `ERROR: Unable to retrieve device list!`
  - Unlock iOS device and confirm `Trust this Computer`.
  - Run `idevicepair validate` and if needed `idevicepair pair`.
  - Check `idevice_id -l`.
  - Ensure `usbmuxd` is running and USB permissions are correct.
- `iOS device appears to be locked.`
  - Unlock the iOS device (enter passcode or use Face ID/Touch ID).
  - The script will re-check automatically after you press Enter.
- `Error: Failed to mount iOS device.`
  - Verify `ifuse` and `fuse3` are installed.
  - Try a custom mount point via `--mount-point /tmp/ios_device_mount`.
- Missing dependency in non-interactive mode:
  - Add `--auto-install-deps` with `--yes` to permit automatic installation.
- Need strict machine output:
  - Use `--json` (designed for automation-friendly output).

## About Deleted iOS Device Items

By default, the script reads from `DCIM` only. This reduces the chance that internally retained iOS originals are copied.

If you enable all sources, the script also reads:

- `PhotoData/UBF/scopes/syndication/originals`

This can include items not visible as active photos in the Photos app on the iOS device.

## Automation Examples

```bash
~/.local/bin/ios-backup-suite --dest /mnt/backup/ios-device --mode 2 --detect-mode index --source-scope dcim --yes
~/.local/bin/ios-backup-suite --dest /mnt/backup/ios-device --mode 3 --detect-mode hash --source-scope all --yes --allow-low-space
```

## Operator Checklist

- First-time validation (no writes):
  - `./bin/ios-backup-suite --backup-kind media --mode 2 --detect-mode index --source-scope dcim --dry-run`
- Regular daily media run (safe default):
  - `./bin/ios-backup-suite --backup-kind media --mode 2 --detect-mode index --source-scope dcim --yes`
- Rename-safe incremental run:
  - `./bin/ios-backup-suite --backup-kind media --mode 2 --detect-mode hash --source-scope dcim --yes`
- Compatibility conversion run:
  - `./bin/ios-backup-suite --backup-kind media --mode 2 --detect-mode index --convert-compatible --source-scope dcim --yes`
- iOS device backup update:
  - `./bin/ios-backup-suite --backup-kind iphone --iphone-mode update --iphone-encryption encrypted --yes`
- Automation/monitoring output:
  - `./bin/ios-backup-suite --backup-kind media --mode 2 --detect-mode index --source-scope dcim --yes --json --log-file /var/log/ios-backup-suite.log`

Cron example:

```cron
30 22 * * * /home/YOUR_USER/.local/bin/ios-backup-suite --dest /mnt/backup/ios-device --mode 2 --detect-mode index --source-scope dcim --yes >> /home/YOUR_USER/.local/state/ios-backup-suite/cron.log 2>&1
```

## Contributing

See `CONTRIBUTING.md` (English) or `CONTRIBUTING.de.md` (German).

## License

MIT (`LICENSE`)
