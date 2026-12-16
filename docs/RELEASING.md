# Releasing

Every push and pull request runs tests and builds a DMG, kept as a workflow
artifact for 14 days. To publish a release, update `CHANGELOG.md`, then:

```bash
git tag v0.1.0
git push origin v0.1.0
```

The Release workflow tests, builds, and publishes the DMG and its checksum.

## Signing and notarization

Without these repository secrets the DMG is ad hoc signed and macOS warns on first
launch. With an Apple Developer ID, add all of them:

| Secret | Contents |
|---|---|
| `MACOS_CERTIFICATE` | Developer ID Application certificate (.p12), base64 |
| `MACOS_CERTIFICATE_PASSWORD` | Its password |
| `SIGN_IDENTITY` | `Developer ID Application: Name (TEAMID)` |
| `APPLE_ID`, `APPLE_TEAM_ID`, `APPLE_APP_PASSWORD` | For `notarytool` |
