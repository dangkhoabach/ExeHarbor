# Releasing ExeHarbor

Everything runs locally on this Mac: no CI secrets. Build and sign here, upload by hand to
admin.dangkhoabach.vn, and Sparkle inside the installed app picks the new version up from
`updates.dangkhoabach.vn/exeharbor/appcast.xml`.

Builds are signed with an **Apple Development** certificate (a free Personal Team, Team ID
`83829K9Z69`), not Developer ID, and are not notarized. On another Mac the first launch needs
System Settings › Privacy & Security › **Open Anyway**.

ExeHarbor asks for no permission of its own accord (no Accessibility, Screen Recording or Keychain
item). macOS may ask whether it can read another app's data when the user looks for the bottles of
Whisky; `NSAppDataUsageDescription` says why. The certificate matters for one more thing: every
release carries the same Team ID, which keeps the embedded Sparkle framework's library validation
and Sparkle's own checks consistent.
`release.sh` refuses any other identity and checks the Team ID of the result.

## One-time setup

1. **Signing:** `Local.xcconfig` (gitignored) with `CODE_SIGN_IDENTITY = Apple Development: …`
   and `DEVELOPMENT_TEAM = 83829K9Z69`; see `Local.xcconfig.example`.
2. **Sparkle EdDSA key pair** under the `exeharbor` Keychain account; `SUPublicEDKey` in
   `ExeHarborApp/Info.plist` is its public half. To create it (the first `release.sh` run
   downloads the tools):
   ```bash
   .sparkle-tools/2.11.1/bin/generate_keys --account exeharbor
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
(gitignored): `ExeHarbor-<version>-AppleSilicon.dmg`, its `.sig` and the `.app` for
`scripts/install-local.sh`. There is no Intel build: the engine runs on Apple silicon only.

The version must be `MAJOR.MINOR.PATCH` and not lower than the current one, since Sparkle never
offers a lower one. If anything fails after the version was written, `Info.plist` is restored.
Commit the version change afterwards (`+ Release +`), and tag that commit.

## The engine

The engines are pinned in `ExeHarborCore/Sources/ExeHarborCore/Engine/EngineDescriptor.swift`:
URL, SHA-256, size, the Developer ID team of the loader and the first macOS each runs on. A Mac
gets the newest one its macOS runs (0.9.1 from macOS 27, 0.4.0 on macOS 26). Moving to a new
engine release is a release of ExeHarbor:

1. Download the new `wine-v*-macos-arm64.tar.xz`, compute its SHA-256, check the loader with
   `codesign -dvvv` and `spctl -a -vv` (team, notarization, entitlements, provisioning profile).
2. Add its descriptor in front of the list (keep the last one for each macOS still supported),
   run the Core tests, and try the programs in `compat-rules.json` again. A rule the new engine
   no longer needs gets `engineBelow` in its `match`.
3. On a Mac whose macOS runs the new engine, ExeHarbor asks for the download at its next start,
   then stops what still runs, points the shortcuts at the new engine, removes the old engine and
   its template, makes a new template and updates each environment before a program runs in it.
   Try that on a copy of a real library, and say in the release notes what changed for existing
   programs.

After unpacking an engine, the installer has macOS check each of its libraries once. A library
that was never loaded costs its first program 0.1–1 s, and Steam's web helper locked up when it
paid that during its first start. Mach9 0.7.0 fixed that lock in the engine; 0.4.0, the engine of
macOS 26, still has it. To see the difference there, start Steam on a fresh copy of the 0.4.0
folder: without that pass the first start usually hangs, the second never does.

## Upload

Go to **admin.dangkhoabach.vn → Apps**, use "Publish new app" for the first release (slug
`exeharbor`) or "Republish" afterwards, tick **macOS (Apple Silicon)** only, then upload:

| Platform | Installer file | Sparkle signature (.sig) |
|---|---|---|
| macOS (Apple Silicon) | `ExeHarbor-<version>-AppleSilicon.dmg` | `ExeHarbor-<version>-AppleSilicon.dmg.sig` |

The admin panel writes `updates.dangkhoabach.vn/exeharbor/appcast.xml`, which `SUFeedURL` points
at, with `sparkle:hardwareRequirements` arm64. Compare the SHA-256 the script printed with the
uploaded file.

Then tag the commit that set the version and publish a GitHub release from that tag, titled
`ExeHarbor <version>`, with the English release notes, an Install paragraph (**Open Anyway** on
first launch, **Check for Updates…** for an installed copy) and the DMG's SHA-256. Attach the same
DMG that went to the admin panel, not a rebuild.
