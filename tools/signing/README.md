# Release signing for Bronx CurbWatch

**Why this matters.** Android only installs an update over an existing app if the new APK is signed with the *same* key.
If the release key is lost, every installed copy is stranded: users must uninstall (losing local vault data) to update.
If the key leaks, anyone can ship a malicious "update". Treat the keystore like a password manager master key.

## How the build behaves (mobile/android/app/build.gradle)
| Situation | Result |
|---|---|
| `android/key.properties` present (local) | Signed with the release key |
| `CURBWATCH_KEYSTORE_FILE/_PASSWORD`, `CURBWATCH_KEY_ALIAS/_PASSWORD` env vars set (CI) | Signed with the release key |
| Neither present | **Release build FAILS** (no silent debug-key fallback) |
| `-PallowDebugSigning=true` or `ALLOW_DEBUG_SIGNING=1` | Debug-signed, version name gets `-debugsigned`; for throwaway tests and fork PRs only |

## Verify any APK
`tools/signing/verify_apk.sh app-release.apk` checks the signature and compares the certificate SHA-256 with
`release-cert.sha256` (pinned, public). A debug-signed or wrongly-signed APK fails.

## CI (GitHub Actions)
Add repository secrets: `ANDROID_KEYSTORE_BASE64` (`base64 -w0 curbwatch.jks`), `ANDROID_KEYSTORE_PASSWORD`,
`ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. Pushes to `main`, tags and manual runs REQUIRE the secrets (the job fails without them) and produce a release-signed APK that is
verified against the pinned fingerprint. Pull requests from forks have no secrets, so they build with
`allowDebugSigning` and the artifact is named `...-DEBUGSIGNED-NOT-FOR-RELEASE`.

## Key custody checklist (owner)
1. Keep at least two encrypted copies of the keystore in different places (for example a password manager attachment
   and an offline drive). Store the passwords separately from the file.
2. Never commit the keystore or `key.properties` (both are git-ignored; `tools/verify_all.sh` scans for them).
3. For Google Play use **Play App Signing**: upload with a separate *upload key*, so Google holds the app signing key
   and a lost upload key can be reset. The current keystore was generated in an automated sandbox: generate your own
   long-term key on a machine you control before a Play release, then update `release-cert.sha256` (key rotation).
4. Rotation: ship an APK signed by the new key only through Play App Signing, or accept a reinstall for sideloaders.
