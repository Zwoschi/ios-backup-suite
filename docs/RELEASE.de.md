# Release-Checkliste

1. Lokale Validierung ausfuehren:
   ```bash
   bash -n bin/ios-backup-suite
   ./bin/ios-backup-suite --help
   ```
2. Pruefen, dass README-Beispiele zu den aktuellen Flags passen.
3. Release taggen:
   ```bash
   git tag -a vX.Y.Z -m "Release vX.Y.Z"
   git push origin vX.Y.Z
   ```
4. GitHub-Release-Notes erstellen.
