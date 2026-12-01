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

## CI (GitHub Actions): exactly what the owner must add
Settings > Secrets and variables > Actions. **Four repository secrets** (all four are required; a missing or empty one fails the run):

| Secret | Value |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | `base64 -w0 your-release.jks` (one line, no newline) |
| `ANDROID_KEYSTORE_PASSWORD` | the keystore (store) password |
| `ANDROID_KEY_ALIAS` | the key alias inside that keystore (the sandbox key uses `curbwatch`) |
| `ANDROID_KEY_PASSWORD` | the key password |

**Two repository variables** (not secrets; they are public values baked into the APK; empty is allowed but switches the feature off):

| Variable | Value | If empty |
|---|---|---|
| `CURBWATCH_API` | `https://<your hosted backend>` | the APK is offline-only (no server calls) |
| `CURBWATCH_MANIFEST_PUBKEY` | base64 public key from `python -m api.manifest_signing keygen` | the app verifies no manifest signature |

Optional, not needed for the APK: secret `SOCRATA_APP_TOKEN` (reliable ETL runs), secret `CURBWATCH_MANIFEST_SIGNING_KEY` (private key; signs the weekly pack manifest in `etl-refresh`), variable `ETL_PUBLISH_RELEASE=true` (publish the weekly pack as a GitHub Release).

Behaviour (read from `.github/workflows/build.yml`, never run on GitHub): pushes to `main`, pushes of `v*` tags and manual runs REQUIRE all four secrets: the `Decode release keystore` step exits 1 with an `::error::` annotation naming them, so `android-apk` (and `android-smoke`) fail closed by design. A pull request never receives the secrets (the workflow passes empty values for `pull_request`, and GitHub withholds them from fork PRs anyway); it builds with `ALLOW_DEBUG_SIGNING=1` and uploads `bronx-curbwatch-apk-DEBUGSIGNED-NOT-FOR-RELEASE`. With the secrets set, the job signs, then runs `tools/signing/verify_apk.sh`, which compares the APK certificate with `release-cert.sha256`.

**The pinned fingerprint must match the key you upload.** `release-cert.sha256` holds the certificate of the sandbox-generated key. If you put your own keystore in the secrets, `Verify signing (pinned certificate)` fails until you replace the fingerprint (`keytool -list -v -keystore your-release.jks -alias <alias>`, copy the `SHA256:` line, update the file in the same commit). Conversely, if you upload the sandbox key, the pin matches but that key lives beside its password in the sandbox: see the custody checklist.

Recommended repository settings (not enforceable from the repo): protect `main` and `v*` tags, and put the four secrets in a GitHub Environment (for example `release`) with a required reviewer so that `workflow_dispatch` on an arbitrary branch cannot read them. Actions are pinned to major tags (`@v4`), not commit SHAs; pin SHAs (or enable Dependabot for `github-actions`) before relying on the secrets with third-party actions (`subosito/flutter-action`, `reactivecircus/android-emulator-runner`).

## Key custody checklist (owner)
1. Keep at least two encrypted copies of the keystore in different places (for example a password manager attachment
   and an offline drive). Store the passwords separately from the file.
2. Never commit the keystore or `key.properties` (both are git-ignored; `tools/verify_all.sh` scans for them).
3. For Google Play use **Play App Signing**: upload with a separate *upload key*, so Google holds the app signing key
   and a lost upload key can be reset. The current keystore was generated in an automated sandbox: generate your own
   long-term key on a machine you control before a Play release, then update `release-cert.sha256` (key rotation).
4. Rotation: ship an APK signed by the new key only through Play App Signing, or accept a reinstall for sideloaders.
