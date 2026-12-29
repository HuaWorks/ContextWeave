# Branches and releases

`main` is the shared branch for integration and testing. Create short-lived feature or fix branches and merge through a pull request after macOS CI passes. Administrators should follow the same workflow.

1. **Merge changes.** Each merge to `main` runs macOS CI to build and test the app. Release packaging and public Sparkle updates have separate triggers.
2. **Build a test DMG when needed.** In GitHub Actions, open **Release draft → Run workflow**, select `main`, and leave the inputs at their defaults. Download `unsigned-macos-package` from that run. Record the commit SHA shown on the run page and verify the changes using that DMG.
3. **Push a release tag.** When a group of changes is ready to ship, tag the exact tested commit, even if more changes have since landed on `main`. The tag triggers the signed DMG build and Apple notarization submission. After Apple accepts it, resume the workflow to staple the ticket and create the GitHub Release draft.
4. **Publish the stable release.** Review the draft and publish it as the latest stable release. The draft must include the signed appcast before publication. Manual installation and Sparkle updates use the same final, notarized DMG from GitHub Releases.

Stable tags use `vMAJOR.MINOR.PATCH` and must point to a commit reachable from `main`. Pushing a tag builds and tests the app on macOS, signs the arm64 DMG, and submits it to Apple. Resume that submission to generate the notarized package and create its draft GitHub Release.

In GitHub repository settings, create the `macos-release` environment and configure its secrets:

| Secret | Value |
| --- | --- |
| `MACOS_CERTIFICATE_BASE64` | Base64-encoded password-protected PKCS#12 export of the Developer ID Application identity |
| `MACOS_CERTIFICATE_PASSWORD` | Password for the PKCS#12 export |
| `APPLE_ID` | Apple Account used for notarization |
| `APPLE_TEAM_ID` | Developer ID signing team |
| `APPLE_APP_SPECIFIC_PASSWORD` | App-specific password for notarization |
| `SPARKLE_PRIVATE_KEY` | Sparkle EdDSA private key matching the public key in the tagged app |

Restrict the release environment to the trusted `main` branch and release tags.

1. To test signing and submission, run **Release draft → Run workflow** on `main` and enable **Sign and submit a test DMG to Apple**. A release tag runs this phase automatically. The run summary records the Apple submission ID and the GitHub run ID. The `notarization-pending` artifact holds the original signed DMG, its checksum, and submission metadata.
2. Run the same workflow on `main` with `resume_run_id` set to the original submission run ID. While Apple reports **In Progress**, the check exits and the original artifact remains available for another check. If Apple accepts the submission, the workflow staples and verifies the ticket, generates the final SHA-256 checksum, and uploads `signed-macos-package`. A submission originally built from a release tag also creates a draft GitHub Release if one does not exist. Resume before the original artifact expires.

The default manual run with neither input set produces an unsigned development package, which Gatekeeper may block. Manual test packages use the local Sparkle feed.

If GitHub cannot assign a hosted ARM runner and the package job never starts, run **Release draft** on main with only the existing tag in **retry_tag**. This uses an Intel runner to build both executables for arm64, checks their architecture, and follows the same signing and notarization steps. Recovery requires the tagged sources, tests and package files to match main. Do not move the tag. Use the recovery run ID for the resume step, leaving retry_tag empty. The resume and legacy feed jobs run on Intel and verify the arm64 package without launching it.

To start a release, replace `<tested-commit-sha>` with the commit SHA from the test DMG run and choose the version:

```sh
git fetch origin main
git tag -a v0.1.0 -m "v0.1.0" <tested-commit-sha>
git push origin v0.1.0
```

A published tag should not be moved or reused. If packaging fails before the draft is created, correct the problem and create a new version tag; check existing drafts and assets before rerunning.

## Public Sparkle updates

Tagged builds read [appcast.xml from the latest stable release](https://github.com/HuaWorks/ContextWeave/releases/latest/download/appcast.xml). Automatic checks remain opt-in. Development builds use the local test feed.

After Apple accepts the DMG, the resume job verifies the stapled ticket, Developer ID, embedded update settings and version. It signs the final DMG with Sparkle, verifies the signature against the public key embedded in the app, then signs and verifies the XML. The enclosure points to the versioned DMG in HuaWorks/ContextWeave. Preserve the existing Sparkle key pair and keep the private key out of Git.

Before publishing, check that the draft contains the notarized arm64 DMG, its SHA-256 checksum and the signed appcast.xml. Keep the build number increasing. Publish as Latest only when all three assets are present. Do not edit the signed XML or replace the DMG. For an existing partial draft, check the matching workflow artifact and restore the complete matching set before publication. Never promote an older release without an appcast to Latest.

### Migration for installed versions

Versions through 0.1.3 read the raw appcast from the sparkle-feed branch. The first stable release using the new URL must support the previous macOS minimum and architecture, retain the same signing key and have a build above 19. Publishing triggers **Bridge legacy Sparkle installations**. It verifies the signed release asset and checks its version, download URL, size and compatibility before copying it unchanged to the old branch. The release-asset-bridge marker records the migration tag. Later runs skip the copy. Retry a failed migration from the workflow on main while the compatible release is Latest.

Keep the branch, migration release and its DMG available for late upgrades. After the marker is present, the bridge workflow can be disabled. New releases need only the release assets. Verify that both the original raw URL embedded in 0.1.3 and the current owner’s raw URL still serve the migration feed. Older clients depend on GitHub continuing to resolve the former owner’s URL. If that stops working, install the latest signed DMG manually.

Test an installed 0.1.3 with Check for Updates, install the migration build, then check again for the latest version. A user several releases behind may need two updates. Local development packages do not follow the public channel.
