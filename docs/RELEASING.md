# Releasing Ulna

## What a release contains

| File | Purpose |
| --- | --- |
| `Ulna-<version>.dmg` | The download: drag Ulna to Applications. |
| `Ulna-<version>-macOS.zip` | What the in-app updater downloads (Sparkle). |
| `appcast.xml` | The update feed, signed with the EdDSA key. The app reads it from `releases/latest/download/appcast.xml`. |
| `SHA256SUMS` | Checksums of the above. |

## Cutting one

1. Bump `MARKETING_VERSION` (user-visible) and `CURRENT_PROJECT_VERSION` (must only go up: the updater compares it) in `project.yml`.
2. `scripts/release.sh` builds, signs, verifies, makes the DMG and zip, and writes the appcast into `dist/`.
3. Tag and publish: `gh release create vX.Y.Z dist/* --title "Ulna X.Y.Z"`. Releases are built on a Mac with this script; there is no CI.

When versions were skipped between releases, `NOTES_SINCE=<last released version> scripts/release.sh` puts the notes of every
version after it into the update, newest first, so people updating see everything they're getting.

## Signing and notarization

Out of the box the app is **ad-hoc signed**. It runs on the Mac that built it; on other Macs Gatekeeper blocks the first launch
(System Settings → Privacy & Security → "Open Anyway", or `xattr -dr com.apple.quarantine /Applications/Ulna.app`).

To ship without that warning you need a paid Apple Developer Program membership:

1. Create a **Developer ID Application** certificate (Xcode → Settings → Accounts → Manage Certificates).
2. Store notary credentials once: `xcrun notarytool store-credentials ulna-notary --apple-id … --team-id … --password <app-specific password>`.
3. `ULNA_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=ulna-notary scripts/release.sh`

The script re-signs Sparkle's helpers and the bundled Node with the hardened runtime and a timestamp, submits the app and the DMG to
Apple, and staples the tickets.

## Updates (Sparkle)

* The public key is `SUPublicEDKey` in `project.yml`. The private key lives in the login keychain of the Mac that ran
  `generate_keys`. **Back it up**: `generate_keys -x ulna-sparkle-private.key` (path inside `build/dd/SourcePackages/artifacts/sparkle/Sparkle/bin/`),
  store the file somewhere safe, and never commit it. Lose it and installed copies can't verify future updates.
* Development (Debug) builds never check for updates.

## Crash reports

macOS hands crash and hang reports to the app through MetricKit; Ulna saves them in `~/Library/Application Support/Ulna/Diagnostics`.
Nothing is uploaded. Settings → General → Diagnostics shows them and opens a prefilled GitHub issue.
