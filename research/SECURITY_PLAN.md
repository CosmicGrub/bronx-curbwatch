# Security and data-protection plan: protect users, share only anonymous aggregates

Date: 2026-12-01. Source: three read-only expert reviews of the real code (backend and API, mobile app, data protection and IP). Nothing here is fixed in the app yet; this is the ranked work list. I am not a lawyer; the data-protection part needs one real legal review.

## 1. The principle you set

1. **User data stays protected.** Plates, tickets, photos, parking sessions, saved places, location history and any per-person trail never leave the phone in identifiable form, and are encrypted at rest on it.
2. **Only anonymous aggregate data points are shared.** Things like "this block face had a confirmed sign problem this week, from at least N different people" can feed the open and public datasets. Never a person, a device, a route or a time trail.
3. **What the app creates is protected by law, contract and detection, not secrecy.** Anything shipped in the app or served openly can be copied. Real protection is licence terms, a separated proprietary layer, planted canary records and a private repo.

## 2. Three data classes

| Class | Examples | Rule |
|---|---|---|
| Public (open in, open out) | NYC Open Data, the 17 secured datasets, anonymous aggregate contributions | Attribute sources; publish aggregates under a licence you choose (see section 4) |
| Proprietary | Rule engine, ticket-risk model, ETL heuristics, spot-likelihood model, cleaned and joined packs, app code | Private repo, all-rights-reserved LICENSE, ToS, canary records, server-side only where possible |
| User-private | Plate, photos, tickets, sessions, locations, vault, device ids | On-device, encrypted, wiped on request, never uploaded raw, never sold |

Secrets (signing keys, keystore, tokens) are kept apart from all three.

## 3. Findings, ranked (merged from the three reviews)

| # | Severity | Finding | Fix |
|---|---|---|---|
| 1 | High | Manifest and override signatures are not checked unless a public key is pinned at build time. A swapped pack or forged "no suspensions today" overrides would be accepted | Make an empty key a failed release build; refuse prod start without the signing key |
| 2 | High | User database and native location queues are plaintext on the phone (plate, lat/lng, OCR text, photo geotags) | SQLCipher with a keystore-held key; encrypted native preferences with a short TTL |
| 3 | High | Release keystore generated in a sandbox, stored beside its password | New key on a machine you control; Play App Signing with a separate upload key |
| 4 | Med-High | Crowd reports need no identity; the per-IP limit resets on restart; `/v1/reports/flagged` exports up to 1,000 segments per call | Per-install token (or Play Integrity / App Attest), accept only real segment ids, cap and gate `/flagged` |
| 5 | Medium | A device's movement trail can be rebuilt from stored reports (unsalted hash, exact timestamps, persistent install id) | Per-day salted hash with a secret pepper, hour-rounded time, rotate the on-device reporter id daily |
| 6 | Medium | Junk segment ids can fill the report tables and block real users | Validate ids against the Bronx pack |
| 7 | Medium | iOS "Delete all my data" skips native data but reports success | Add the missing wipe case and clear the four `cw.*` keys; add file protection |
| 8 | Medium | Wipe uses plain DELETE, so rows linger in free pages | `secure_delete` on, `VACUUM` or recreate after a wipe |
| 9 | Medium | Photos silently fall back to plaintext if the keystore fails | Fail closed and tell the user |
| 10 | Medium | No screen-capture protection on plate, ticket and photo screens | `FLAG_SECURE`, recents blanking, iOS snapshot blur |
| 11 | Medium | Dart code not obfuscated | `--obfuscate --split-debug-info`, archive the symbols |
| 12 | Med-Low | `/metrics`, `/docs`, `/openapi.json` open by default | Require a metrics token; disable docs in production |
| 13 | Low-Med | Pack download is unauthenticated, about 340 MB per minute per IP possible | Daily caps, CDN, signed expiring URLs (deterrence only) |
| 14 | Low | Background-location permission declared but never requested | Remove it, or request it properly with a rationale |
| 15 | Low | Unsigned delta endpoint (dead code today) | Sign before wiring it up |
| 16 | Low | Base image not pinned; no dependency audit; stray `opencc_python_reimplemented` wheel at repo root | Pin by digest, hash-pinned requirements, Dependabot and `pip-audit`; confirm where the wheel came from |
| 17 | Low | Manifest `download_path` trusts the Host header | Use a configured public base URL |

Already good (confirmed in code): parameterised SQL, 8 KB body cap, no access log and no stored IPs, per-client rate limits, strict security headers, Ed25519 signing machinery, non-root container, no secrets in code or git history, `allowBackup=false`, only two exported Android components, Android Auto host validation, AES-256-GCM photo vault, scrubbed crash logs.

## 4. The anonymous-contribution pipeline (answers your latest message)

How a contribution leaves a phone without identifying anyone:

1. **Decide on the device.** The app turns a confirmed observation into one record: block-face id, kind (for example sign missing or rule mismatch), and a coarse week. No GPS trace, no plate, no photo, no device id.
2. **Rotate the identity.** The on-device reporter id changes daily. The server stores only a salted hash with a secret pepper, kept separate from the data, so a leaked database cannot be reversed to a device.
3. **Round and delay.** Time is rounded to the hour at the server and the public release is delayed, so a person cannot be matched to a moment.
4. **Aggregate before release.** Publish a block-face fact only when at least **k = 5** different daily-distinct reporters from different networks agree (3 is today's threshold for the internal flag; raise it for public release). Below k, nothing leaves.
5. **Add noise to counts.** Publish bands ("1 to 5", "6 to 20") or add small calibrated noise to counts (differential privacy). This protects against someone learning one person's input from a before-and-after comparison.
6. **Never publish small areas with few reporters**, and suppress any block with a single local user.
7. **Separate the stores.** Raw reports (14-day retention, already in place) are never published. A separate `public_aggregates` table is the only thing exported.
8. **Publish with a licence you pick.** Choices: CC0 or CC BY for the aggregates only. Keep the proprietary models and packs out of that licence. Do not mix ODbL or CC BY-SA sources into the same table, because share-alike could then reach it (see section 5).
9. **Test the privacy claim.** Before release, run a linkage test: can the published table plus the public pack reveal a single reporter? Repeat after every format change.

Wording for users: "We only ever share counts that at least five different people agree on. We never share who, when or where you were."

## 5. Protecting what the app creates

- **Separate packs by provenance:** `nyc_open`, `mta`, `osm_odbl`, `proprietary_model`, `community_aggregates`. Each gets its own manifest entry, licence id and attribution. Join at runtime on `segment_id`; never write OpenStreetMap, Overture or Mapillary rows into a proprietary table. Add a CI check that fails the build if one appears.
- **Mapillary-derived content** (images, splats trained from them) stays out of proprietary packs until a lawyer answers the share-alike question.
- **Legal layers:** LICENSE (all rights reserved) and NOTICE with every source and its licence; terms of service and API terms (no scraping, redistribution or resale; revocable keys); a trade-secret register (what is confidential and who can see it). Facts and thin compilations get weak copyright in the US, so the code, ETL, UI and documentation are your strongest protected assets.
- **Detection:** per-pack-version canary records, kept in a private ledger and never in verdict-affecting fields (a fake row must never change a real parking answer).
- **Technical friction:** signed expiring pack URLs, per-install tokens, rate limits, daily caps, no bulk export endpoints. These deter; they cannot make shipped data secret.
- **Durable moat:** accuracy, freshness, community signal and brand. Open data can be rebuilt by anyone, so invest there.

## 6. Privacy-policy fixes (must match the code)

- Say reports are **pseudonymous**, not anonymous, until the salted-hash fix lands; then say what is true after it.
- State that platform edge logs (Fly or Render) may record IPs, or set their retention.
- Describe how deletion works: wait for the 14-day expiry, or add a delete-by-install endpoint.
- Fill the `[date]`, `[email]`, `[operator]` placeholders; publish the policy before Play submission; complete Play's Data Safety form and the prominent background-location disclosure if that permission stays.
- Verify against the built APK whether any data reaches Google services through ML Kit or the play-services permission.
- Decide on shared geotag contribution before building it, and update the policy first.

## 7. Future 3D and offline-pack security

- **Signed packs:** per-file SHA-256 in an Ed25519-signed manifest; verify the signature, then each file, before extraction. Reject serials below the stored value. Extract to a temp directory with path and size limits; install atomically with rollback, as `PackInstaller` does today.
- **Encrypt licensed packs at rest** with a per-install keystore key.
- **WebView hardening for the 3D prototype:** serve three.js and packs through `WebViewAssetLoader` (not `file://`); `allowFileAccess=false`, `allowContentAccess=false`; no JavaScript bridge; CSP `default-src 'self'`; navigation limited to your own origin; bundle three.js locally and load no remote scripts.
- **Keep imagery and 3D out of verdicts.** A parking answer must never depend on the visual layer.
- **Per-install watermark and licence id** in pack metadata; short-lived signed download tokens.

## 8. Operations

- **Secrets:** CI secrets only; push protection and secret scanning on; rotate anything ever on the sandbox.
- **Backups:** nightly `VACUUM INTO` of the reports database, restore test, signing key backed up out of band on two encrypted offline copies, passwords stored separately. The 17-dataset lake is rebuildable with `secure_data.py`; keep a second copy anyway (3 copies, 2 media, 1 offsite).
- **Incident response (outline):** detect (metrics, 429 spikes, secret-scanning alerts) → triage by data class → contain (rotate key, pull endpoint, revoke tokens, make repo private) → preserve evidence → assess users and jurisdictions → notify (lawyer first) → recover with a new signed manifest → post-mortem into the Masterfile. Special cases: pack clone (compare canaries, takedown for code and original expression), licence complaint (drop the layer, rebuild), wrong-verdict harm (pull the layer, tell users).
- **Add:** Dependabot, `pip-audit`, `pub` lockfile enforcement, Gradle dependency verification; Play Integrity and App Attest as an optional proof-of-genuine-app for reports.

## 9. Top 12 actions in order

1. Confirm the GitHub repo is private; turn on secret scanning and push protection.
2. Rotate the release keystore and signing key; use Play App Signing.
3. Make signing and the pinned public key mandatory for any release.
4. Encrypt the on-device database and native location queues.
5. Add a per-install token and segment-id validation to reports; gate `/flagged`.
6. Salt and round report identity and time; rotate the on-device reporter id daily.
7. Build the aggregate-only public pipeline with k ≥ 5 and noise (section 4).
8. Add LICENSE, NOTICE and the in-app attribution page; archive the NYC, MTA and ODbL terms with the review date.
9. Split packs by provenance and add the CI contamination check.
10. Fix the iOS wipe, secure delete, screen-capture protection, obfuscation and photo fail-closed behaviour.
11. Fix the privacy policy and complete Play's Data Safety form.
12. Hire a privacy and IP lawyer once for state privacy law, breach-notice triggers, share-alike scope and terms of service.

## 10. Not verified

Whether any server is deployed and how it is configured; Fly and Render proxy and log behaviour; iOS and CarPlay behaviour (Swift never compiled here); dependency CVEs (no network audit); ML Kit telemetry; Play policy outcomes; the legal points above (general, not legal advice). The k = 5 and noise settings are recommendations; the right values need a privacy test on real data.

## 11. Decisions for you

1. Approve the aggregate-only publishing rule and k = 5.
2. Which licence the public aggregates carry (CC0 or CC BY).
3. Approve starting the fixes (items 1 to 6 are code changes I can make next).
4. Whether to hire a lawyer now or before the first public release.
