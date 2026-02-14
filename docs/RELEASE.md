# Release Checklist

German version: `docs/RELEASE.de.md`

1. Run local validation:
   ```bash
   bash -n bin/ios-backup-suite
   ./bin/ios-backup-suite --help
   ```
2. Verify README examples still match script flags.
3. Tag release:
   ```bash
   git tag -a vX.Y.Z -m "Release vX.Y.Z"
   git push origin vX.Y.Z
   ```
4. Create GitHub release notes.
