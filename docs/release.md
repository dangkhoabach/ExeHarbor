# Releasing ExeHarbor

Everything runs locally on this Mac: no CI secrets. Build and sign here, upload by hand to
admin.dangkhoabach.vn, and Sparkle inside the installed app picks the new version up from
`updates.dangkhoabach.vn/exeharbor/appcast.xml`.

Builds are signed with an **Apple Development** certificate (a free Personal Team, Team ID
`83829K9Z69`), not Developer ID, and are not notarized. On another Mac the first launch needs
System Settings › Privacy & Security › **Open Anyway**.

ExeHarbor asks for no permission (no Accessibility, Screen Recording or Keychain item), so the
certificate matters for one thing: every release carries the same Team ID, which keeps the
embedded Sparkle framework's library validation and Sparkle's own checks consistent.
`release.sh` refuses any other identity and checks the Team ID of the result.

## One-time setup

1. **Signing:** `Local.xcconfig` (gitignored) with `CODE_SIGN_IDENTITY = Apple Development: …`
   and `DEVELOPMENT_TEAM = 83829K9Z69`; see `Local.xcconfig.example`.
2. **Sparkle EdDSA key pair** under the `exeharbor` Keychain account; `SUPublicEDKey` in
   `ExeHarborApp/Info.plist` is its public half. To create it (the first `release.sh` run
   downloads the tools):
   ```bash
   .sparkle-tools/2.10.0/bin/generate_keys --account exeharbor
   ```
   `--account` is required: without it the tools fall back to the default account and sign with
   another app's key. A new key pair means every installed copy rejects the next update.
3. **`create-dmg`:** `brew install create-dmg`.

## Cutting a release

```bash
./scripts/release.sh
```

It prompts for the version (Enter keeps the current one), writes it into
`CFBundleShortVersionString`, `CFBundleVersion` and `AppReleaseDate`, then runs: `swift test`
(Core) → app tests → Release build (arm64, temporary DerivedData) → verify the signature,
Hardened Runtime, Team ID, entitlements, architecture and the bundled launcher and rules → DMG →
Sparkle signature under the `exeharbor` account. Output lands in `release-output/<version>/`
(gitignored): the `.dmg`, its `.sig` and the `.app` for `scripts/install-local.sh`.

The version must be `MAJOR.MINOR.PATCH` and not lower than the current one, since Sparkle never
offers a lower one. If anything fails after the version was written, `Info.plist` is restored.
Commit the version change afterwards (`+ Release +`), and tag that commit.

## The engine

The engine is pinned in `ExeHarborCore/Sources/ExeHarborCore/Engine/EngineDescriptor.swift`:
URL, SHA-256, size and the Developer ID team of its loader. Moving to a new engine release is a
release of ExeHarbor:

1. Download the new `wine-v*-macos-arm64.tar.xz`, compute its SHA-256, check the loader with
   `codesign -dvvv` and `spctl -a -vv` (team, notarization, entitlements, provisioning profile).
2. Update the descriptor, run the Core tests, and try the programs in `compat-rules.json` again.
3. Environments made for the old engine keep working with it; a new template is made for the new
   one. Say in the release notes what changed for existing programs.

## Upload

At admin.dangkhoabach.vn › App Releases (`exeharbor`): the DMG and the content of its `.sig`
file. Publish the same DMG as a GitHub Release with the tag.
