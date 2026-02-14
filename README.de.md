# iOS Backup Suite (Linux)

[English version](README.md)

Eine Bash-basierte iOS-Backup-Suite fuer Linux mit Workflows fuer Medienexporte und vollstaendige Geraetebackups.

Ersteller: `Zwoschi`

## Funktionen

- Interaktive und nicht-interaktive Ausfuehrung
- Zurueck zum vorherigen Schritt durch Eingabe von `b` bei jeder interaktiven Abfrage
- Gespeicherter Standard-Zielordner fuer Folgelaeufe
- Drei klare Backup-Modi
- Optionale Quellbereich-Auswahl (`dcim` oder `all`)
- Preflight-Speicherplatzpruefung mit Low-Space-Policy (Media- und iOS device-Backups)
- Logdateien pro Lauf mit Zeitstempel
- Optionaler `systemd` User-Timer fuer unbeaufsichtigte Laeufe

## Projektstruktur

- `bin/ios-backup-suite`: Einstiegspunkt (CLI-Parsing, Dispatch)
- `lib/ios-backup-suite/`: gesourcte Module
  - `core.sh`: Konstanten, Logging, Pfad-Hilfsfunktionen, UI-Helfer
  - `deps.sh`: Dependency-Erkennung und -Installation
  - `device.sh`: UDID-Alias-Verwaltung, Geraeteverbindung, Modus-Mapping
  - `runtime.sh`: Laufzeitpfade, Dateisperren, Exit-Handler
  - `iphone.sh`: iPhone-Backup, -Restore, Verschluesselung
  - `media.sh`: Media-Backup-Workflow, Konvertierung, Kopierschleife
- `install.sh`: Installer fuer Benutzer-Setup
- `uninstall.sh`: Entfernt installierte Dateien und Timer
- `systemd/`: Service-/Timer-Vorlagen

## Voraussetzungen

Erforderlich fuer `Media`-Backup:

- `ifuse`
- `libimobiledevice` (oder `libimobiledevice-utils`, je nach Distribution)
- `fuse3` (`fusermount` oder `fusermount3`)
- `exiftool`

Erforderlich fuer `iOS device`-Backup:

- `idevicebackup2`
- `idevice_id`
- `ideviceinfo`
  (in der Regel ueber `libimobiledevice` / `libimobiledevice-utils`)

Zusaetzliche Tools je nach Modus/Option:

- `ffmpeg`/`ffprobe` (nur erforderlich bei Nutzung von `--convert-compatible`)

Beispielinstallation (Debian/Ubuntu):

```bash
sudo apt-get update
sudo apt-get install -y ifuse libimobiledevice-utils fuse3 ffmpeg libimage-exiftool-perl
```

Dependency-Verhalten beim Start:

- Das Script prueft erforderliche Kommandos vor dem Backup-Start.
- Bei fehlenden Kommandos wird eine automatische Installation angeboten (`[y/N]`).
- Bei `n` wird der passende Installationsbefehl fuer den Paketmanager angezeigt.
- Im nicht-interaktiven Modus (`--yes`) wird keine automatische Installation ausgefuehrt, ausser `--auto-install-deps` ist gesetzt.

## Schnellstart

```bash
chmod +x bin/ios-backup-suite
./bin/ios-backup-suite
```

## CLI-Optionen

```text
# Gemeinsame Optionen
-h, --help
--backup-kind KIND          (media|iphone)
-d, --dest PATH
-y, --yes
--auto-install-deps         (nur mit --yes: automatische Dependency-Installation erlauben)
--dry-run
--json
--log-file PATH
--log-level LEVEL           (error|warn|info|debug)
--allow-low-space

# Media-Modus (--backup-kind media)
-m, --mode MODE             (1|2|3)
--detect-mode MODE          (index|hash, nur relevant fuer Modus 2/3)
--convert-compatible        (konvertiert HEIC/HEIF und HEVC)
--media-transport T         (usb|network)
--media-udid ID             (optionale Geraeteauswahl fuer network: UDID oder Alias)
--mount-point PATH
-s, --source-scope SCOPE    (dcim|all)
--include-photodata

# iOS device-Modus (--backup-kind iphone)
-d, --dest PATH             Backup-Stammverzeichnis (Standard ~/Backups/iOSDeviceBackups)
--iphone-mode MODE          (full|update|restore)
--iphone-encryption MODE    (encrypted|unencrypted)
--udid ID                   (optionale Geraeteauswahl: UDID oder Alias)
--set-udid-alias SPEC       (UDID-Alias setzen/umbenennen: UDID=ALIAS; Alias nur Buchstaben/Zahlen)
--list-udid-aliases         (verbundene UDIDs mit optionalem Alias ausgeben; eigenstaendiger Aufruf)
--restore                   (iOS device aus vorhandenem Backup-Set wiederherstellen; nur mit --restore-dir)
--restore-dir PATH          (Pfad zum Backup-Set fuer Restore; nur mit --restore)
```

`--backup-kind iphone` und `--iphone-*` bleiben aus Kompatibilitaetsgruenden unveraendert; gemeint ist der iOS device-Backupmodus.

`--allow-low-space` ist vor allem fuer unbeaufsichtigte Laeufe gedacht. Ohne diese Option bricht ein Lauf mit `--yes` bei einer Low-Space-Preflight-Warnung ab.
`--dry-run` fuehrt Checks/Preflight aus und zeigt das erwartete Verhalten, ohne Medien zu kopieren oder iOS device-Backup-Schreibvorgaenge auszufuehren.
`--json` gibt eine finale maschinenlesbare JSON-Statuszeile aus (fuer Automatisierung empfohlen).
`--log-file` schreibt Logs in einen benutzerdefinierten Pfad.
`--log-level` steuert die Ausfuehrlichkeit der Konsolenausgabe (`error|warn|info|debug`).
`--source-scope all` entspricht dem Einbeziehen aller verfuegbaren Quellen (DCIM + PhotoData originals).
`--include-photodata` aktiviert PhotoData zusaetzlich zu DCIM.
`--convert-compatible` konvertiert Apple-Medienformate fuer bessere Kompatibilitaet:
- `HEIC/HEIF -> JPEG`
- `HEVC (H.265) Video -> H.264 MP4`
- Live Photos: das Begleitvideo wird nur dann uebersprungen, wenn ein Live-Photo-Paar per Metadaten bestaetigt ist.
Wenn `--convert-compatible` mit `--detect-mode hash` kombiniert wird, dauern inkrementelle Laeufe deutlich laenger, da pro Datei Konvertierung und Hash-Pruefung erfolgen.
Bei `--yes` ohne explizites `--mode` nutzt das Script standardmaessig `Modus 2` (nur neue Medien).

## Erste Auswahl (interaktiv)

Beim Start erfolgt zuerst die Auswahl des Backup-Typs:

1. `Media` (Foto-/Video-Export)
2. `iOS device` (Geraetebackup via `idevicebackup2`)

Pfadlogik:

- `Media`: fragt Zielpfad ab und schlaegt den zuletzt genutzten Pfad vor.
- `iOS device`: fragt Backup-Stammordner ab und schlaegt den zuletzt genutzten Pfad vor (Standard `~/Backups/iOSDeviceBackups`). Jedes Geraet wird unter `<Backup-Stammordner>/<UDID>/` gespeichert.

## Modus-Uebersicht

1. `Backup-Typ: Media`
- Exportiert Fotos/Videos aus dem iOS device-Dateisystem.
- Media-Untermodi:
`Modus 1`: Vollstaendige Kopie (flacher Medienordner).
`Modus 2`: Nur neue Medien (flacher Medienordner).
`Modus 3`: Quellnahe Ordnerstruktur (nur neue Medien).
- Fuer Media-Modus `2/3` ist eine Erkennungsmethode erforderlich:
`index`: schneller, pfad-/indexzustandsabhaengig
`hash`: umbenennungssicher, langsamer

2. `Backup-Typ: iOS device`
- Erstellt Geraetebackups via `idevicebackup2`.
- iOS device-Untermodi:
`full`: Vollbackup (ersetzt vorhandenes Set derselben UDID)
`update`: inkrementelle Backup-Aktualisierung (benoetigt vorhandenes Set)
`restore`: Backup-Set auf das iOS device wiederherstellen
- Bei `full/update`: Verschluesselungsauswahl:
`encrypted` oder `unencrypted`

## Interaktive Auswahlabfolge

Im interaktiven Lauf erfolgt die Auswahl in dieser Reihenfolge. Durch Eingabe von `b` bei jeder Abfrage gelangt man zum vorherigen Schritt zurueck (beim ersten Schritt fuehrt `b` zurueck zur Backup-Typ-Auswahl; bei der Backup-Typ-Auswahl beendet `b` das Programm):

1. Backup-Typ (`Media` oder `iOS device`)
2. Fuer `Media`:
- Transport (`USB` oder `Network/Wi-Fi`)
- Zielordner
- Hauptmodus (`1/2/3`)
- Erkennungsmethode (`index/hash`) fuer Modus `2` oder `3`
- Quellbereich (`dcim/all`)
- Formatbehandlung (Original behalten oder `--convert-compatible`)
- Startbestaetigung
3. Fuer `iOS device`:
- Backup-Verzeichnis (vorausgefuellt mit zuletzt genutztem oder Standard-Pfad, Tab-Vervollstaendigung unterstuetzt)
- iOS device-Modus (`full`, `update` oder `restore`)
- Bei `full/update`: Verschluesselung (`encrypted` oder `unencrypted`)
- Option: UDID-Alias-Verwaltung (setzen/umbenennen) im interaktiven Lauf
- Entsperrpruefung (fordert zum Entsperren auf, wenn das Geraet gesperrt ist)
- USB-Sicherheitsregel: Es muss genau ein iOS device angeschlossen sein (bei mehreren: Warnung, nach Abstecken erneute Pruefung)
- Speicherplatz-Vorabpruefung (warnt, wenn der Host-Speicher moeglicherweise nicht ausreicht)
- Bei `full/update`: Backup-Start
- Bei `restore`: Restore-Start

## Beispiele fuer manuellen Modus

Media-Modus (`--backup-kind media`):

```bash
# Modus 1: Vollkopie, nur DCIM
./bin/ios-backup-suite --mode 1 --source-scope dcim

# Modus 1: Vollkopie, alle verfuegbaren Quellen
./bin/ios-backup-suite --mode 1 --source-scope all

# Modus 2: nur neue Medien, flache Ausgabe, Index-Erkennung
./bin/ios-backup-suite --mode 2 --detect-mode index --source-scope dcim

# Modus 2: nur neue Medien, flache Ausgabe, Hash-Erkennung
./bin/ios-backup-suite --mode 2 --detect-mode hash --source-scope all

# Modus 3: quellnahe Ausgabe, Index-Erkennung
./bin/ios-backup-suite --mode 3 --detect-mode index --source-scope dcim

# Modus 3: quellnahe Ausgabe, Hash-Erkennung
./bin/ios-backup-suite --mode 3 --detect-mode hash --source-scope all

# Modus 2 mit Kompatibilitaets-Konvertierung
./bin/ios-backup-suite --mode 2 --detect-mode index --convert-compatible --source-scope dcim

# Modus 2 ueber Netzwerk (Wi-Fi), interaktive Geraeteauswahl
./bin/ios-backup-suite --mode 2 --detect-mode index --media-transport network --source-scope dcim

# Modus 2 ueber Netzwerk mit fixer UDID
./bin/ios-backup-suite --mode 2 --detect-mode index --media-transport network --media-udid YOUR_DEVICE_UDID --source-scope dcim

# Dry-run nur mit Preflight (keine Kopie)
./bin/ios-backup-suite --mode 2 --detect-mode index --source-scope dcim --dry-run

# JSON-Ausgabe + eigener Log-Pfad
./bin/ios-backup-suite --mode 2 --detect-mode hash --json --log-file /tmp/ios-backup-suite.log
```

iOS device-Modus (`--backup-kind iphone`):

```bash
# iOS device Vollbackup (verschluesselt)
./bin/ios-backup-suite --backup-kind iphone --iphone-mode full --iphone-encryption encrypted

# iOS device Vollbackup in benutzerdefiniertes Verzeichnis
./bin/ios-backup-suite --backup-kind iphone --iphone-mode full --iphone-encryption encrypted --dest /mnt/backup/iphone

# iOS device Backup-Aktualisierung (inkrementell)
./bin/ios-backup-suite --backup-kind iphone --iphone-mode update --iphone-encryption encrypted

# iOS device-Backup Dry-run nur mit Pruefungen
./bin/ios-backup-suite --backup-kind iphone --iphone-mode update --iphone-encryption encrypted --dry-run

# iOS device-Restore (explizites Backup-Set ist Pflicht)
./bin/ios-backup-suite --backup-kind iphone --restore --restore-dir "$HOME/Backups/iOSDeviceBackups/YOUR_DEVICE_UDID" --udid YOUR_DEVICE_UDID

# iOS device-Restore alternativ ueber --iphone-mode
./bin/ios-backup-suite --backup-kind iphone --iphone-mode restore --restore --restore-dir "$HOME/Backups/iOSDeviceBackups/YOUR_DEVICE_UDID" --udid YOUR_DEVICE_UDID

# UDID-Alias setzen/umbenennen (spaeter jederzeit moeglich)
./bin/ios-backup-suite --set-udid-alias YOUR_DEVICE_UDID=Julian

# Verbundene UDIDs mit Alias-Liste ausgeben
./bin/ios-backup-suite --list-udid-aliases
```

## Verhalten bei Umbenennungen

- `index` ist nicht vollstaendig umbenennungssicher.
- `hash` ist umbenennungssicher (auf Basis von Hash+Groesse-Signaturzaehlung).

Wenn Dateien zwischen Laeufen umbenannt oder verschoben werden, ist `hash` die robustere Wahl.

## Regeln fuer iOS-Device-Backups

- Verwendet die `idevicebackup2`-Backupstruktur, um mit iTunes/Finder-Restore-Workflows kompatibel zu bleiben.
- Restore ist ueber `--backup-kind iphone --restore` moeglich.
- Media-Transfer kann optional ueber `--media-transport network` laufen.
- CLI-Restore erfordert `--restore` und `--restore-dir` zusammen.
- USB-Betrieb (Media via USB, iOS device-Backup, Restore) ist nur erlaubt, wenn genau ein iOS device am Rechner angeschlossen ist.
- Bei UDID-Mismatch zwischen Backup-Ordner und Zielgeraet gibt es eine Warnung mit verpflichtender Bestaetigung (`y/n`).
- Mit `--yes` ist `--udid` fuer Restore Pflicht, ausser es existiert genau eine verfuegbare Backup-UDID.
- Erkanntes Geraet ohne Alias fragt bei interaktivem Lauf erneut: Alias jetzt setzen? (`y/n`).
- In der Geraeteauswahl wird `Alias (UDID)` angezeigt; Alias kann auch spaeter im interaktiven Modus ueber die Alias-Verwaltungsoption gesetzt/umbenannt werden.
- Wenn `--udid` oder `--media-udid` genutzt wird, kann statt UDID auch ein hinterlegter Alias angegeben werden.
- Aliasnamen duerfen nur aus Buchstaben und Zahlen bestehen.
- Ein Alias darf nur einmal vergeben sein (eindeutig pro UDID).
- Alias-Vergleich ist nicht case-sensitive (`Julian` = `julian` = `JuLian`).
- Ist ein angegebener Alias nicht hinterlegt, bricht das Script mit einer klaren Fehlermeldung ab.
- Backups werden pro iOS device-UDID getrennt gespeichert.
- iOS device-Geraetebackup und Restore bleiben USB-only.
- `update` benoetigt ein bestehendes Backup-Set derselben UDID.
- Metadaten zum Verschluesselungsmodus liegen im Backup-Stammordner (`.<UDID>.mode`) und werden bei `update` geprueft, sofern vorhanden.
- Ein Wechsel des Verschluesselungsmodus erfordert ein neues `full`-Backup (altes Set derselben UDID wird ersetzt).
- Wenn die Metadatei nach dem Kopieren auf einen anderen Rechner fehlt, kann `update` trotzdem mit Warnung fortgesetzt werden (basierend auf dem aktuellen Geraetestatus).

## Installation fuer den aktuellen Benutzer

```bash
chmod +x install.sh uninstall.sh
./install.sh
```

Installiert nach:

- `~/.local/bin/ios-backup-suite`
- `~/.local/lib/ios-backup-suite/` (gesourcte Module)

### Installation mit systemd-Timer

```bash
./install.sh --enable-timer --dest /mnt/backup/ios-device --mode 2 --detect-mode index
```

Mit Low-Space-Override:

```bash
./install.sh --enable-timer --dest /mnt/backup/ios-device --mode 2 --detect-mode index --allow-low-space
```

Mit Netzwerk-Transport (Media) fuer den Timer:

```bash
./install.sh --enable-timer --dest /mnt/backup/ios-device --mode 2 --detect-mode index --media-transport network --media-udid YOUR_DEVICE_ID_ODER_ALIAS
```

## Manuelles systemd-Setup

Vorlagen aus `systemd/` nach `~/.config/systemd/user/` kopieren.
In `~/.config/systemd/user/ios-backup-suite.service` den Platzhalter `/ABSOLUTE/DESTINATION/PATH` durch deinen echten Zielpfad ersetzen.
Dann ausfuehren:

```bash
systemctl --user daemon-reload
systemctl --user enable --now ios-backup-suite.timer
```

## Logs und Status

- Logs: `~/.local/state/ios-backup-suite/logs/`
- Letztes Ziel: `~/.config/ios-backup-suite/last_destination.txt`

Wenn waehrend des Kopierens der Speicherplatz ausgeht, wird ein eigener Low-Space-Abbruch ins Log geschrieben und das Script endet mit Exit-Code `2`.

## Exit-Codes

- `0`: erfolgreich
- `1`: allgemeiner Fehler / ungueltige Argumente / fehlende Dependency / Benutzerabbruch
- `2`: Backup wegen vollem Speicher waehrend des Kopierens abgebrochen

## Troubleshooting

- `ERROR: Unable to retrieve device list!`
  - iOS device entsperren und `Diesem Computer vertrauen` bestaetigen.
  - `idevicepair validate` ausfuehren und falls noetig `idevicepair pair`.
  - `idevice_id -l` pruefen.
  - Sicherstellen, dass `usbmuxd` laeuft und USB-Rechte korrekt sind.
- `iOS device appears to be locked.`
  - iOS device entsperren (Code eingeben oder Face ID/Touch ID verwenden).
  - Das Script prueft nach Druecken von Enter automatisch erneut.
- `Error: Failed to mount iOS device.`
  - Pruefen, ob `ifuse` und `fuse3` installiert sind.
  - Optional einen eigenen Mount-Pfad setzen: `--mount-point /tmp/ios_device_mount`.
- Fehlende Dependency im nicht-interaktiven Modus:
  - `--auto-install-deps` zusammen mit `--yes` setzen, um automatische Installation zu erlauben.
- Strikt maschinenlesbare Ausgabe:
  - `--json` nutzen (fuer Automatisierung vorgesehen).

## Zu geloeschten iOS device-Elementen

Standardmaessig liest das Script nur aus `DCIM`. Das reduziert die Wahrscheinlichkeit, dass intern von iOS vorgehaltene Originaldateien mitkopiert werden.

Wenn du alle Quellen aktivierst, wird zusaetzlich gelesen aus:

- `PhotoData/UBF/scopes/syndication/originals`

Dort koennen Dateien enthalten sein, die in der Fotos-App nicht als aktive Elemente sichtbar sind.

## Automatisierungsbeispiele

```bash
~/.local/bin/ios-backup-suite --dest /mnt/backup/ios-device --mode 2 --detect-mode index --source-scope dcim --yes
~/.local/bin/ios-backup-suite --dest /mnt/backup/ios-device --mode 3 --detect-mode hash --source-scope all --yes --allow-low-space
```

## Operator-Checkliste

- Erstpruefung ohne Schreibvorgaenge:
  - `./bin/ios-backup-suite --backup-kind media --mode 2 --detect-mode index --source-scope dcim --dry-run`
- Regulärer taeglicher Medienlauf (sicherer Standard):
  - `./bin/ios-backup-suite --backup-kind media --mode 2 --detect-mode index --source-scope dcim --yes`
- Umbenennungssicherer inkrementeller Lauf:
  - `./bin/ios-backup-suite --backup-kind media --mode 2 --detect-mode hash --source-scope dcim --yes`
- Lauf mit Kompatibilitaets-Konvertierung:
  - `./bin/ios-backup-suite --backup-kind media --mode 2 --detect-mode index --convert-compatible --source-scope dcim --yes`
- iOS device-Geraetebackup aktualisieren:
  - `./bin/ios-backup-suite --backup-kind iphone --iphone-mode update --iphone-encryption encrypted --yes`
- Ausgabe fuer Automatisierung/Monitoring:
  - `./bin/ios-backup-suite --backup-kind media --mode 2 --detect-mode index --source-scope dcim --yes --json --log-file /var/log/ios-backup-suite.log`

Cron-Beispiel:

```cron
30 22 * * * /home/YOUR_USER/.local/bin/ios-backup-suite --dest /mnt/backup/ios-device --mode 2 --detect-mode index --source-scope dcim --yes >> /home/YOUR_USER/.local/state/ios-backup-suite/cron.log 2>&1
```

## Mitwirken

Siehe `CONTRIBUTING.md` (Englisch) oder `CONTRIBUTING.de.md` (Deutsch).

## Lizenz

MIT (`LICENSE`)
