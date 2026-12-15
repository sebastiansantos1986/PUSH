# Signed and notarized PUSH releases (GitHub Actions)

Developer: Sebastian Santos · Attribution ID: `PUSH-DEV-SEBASTIAN-SANTOS`

The workflow `.github/workflows/signed-release.yml` builds PUSH on a GitHub macOS runner, signs every binary and app with **Developer ID Application** (hardened runtime, secure timestamp), signs the packages with **Developer ID Installer**, notarizes and staples them, verifies them and uploads them as a workflow artifact for 7 days. The client package and `SHA256SUMS.txt` are exactly what `push-cli self-update` accepts (see `docs/SELF-UPDATE.md`).

You enter every secret yourself in GitHub. Nobody else needs to see them, and the workflow never prints them.

## When it runs (and what it costs)

- **Never** on branch pushes or pull requests.
- Only when you start it by hand (**Actions → Signed release → Run workflow**), or when you push a tag `v<version>` (for example `v1.16.7`; it must equal `cliVersion` in `push-cli/main.swift`).
- The macOS job waits for **your approval** on the `release` environment. Waiting is not billed. Reject it and nothing runs on macOS.
- A short Linux preflight checks the version, the tag and the Team ID variable first, so a mistake fails for a fraction of a cent instead of on macOS.

Estimate per run on `macos-15` (assumptions: GitHub's list price of $0.062 per macOS minute, rounded up per job; times are estimates, the workflow has not been run yet):

| Part | Minutes (estimate) |
| --- | --- |
| Runner start, checkout, toolchain | 1–2 |
| Safe tests (client + Admin suites compile with `swiftc`) | 4–6 |
| `xcodebuild` Release, arm64 + x86_64 | 4–6 |
| PUSH Admin + readiness helper, both architectures | 3–4 |
| Signing and packaging | 1–2 |
| Notarization, 2 submissions (`--wait`) | 2–10 |
| Verification | 1 |
| **Total** | **about 16–30, typically about 22** |

That is roughly **$1.00–$1.90 per run, typically about $1.40**, plus under $0.02 for the two Linux jobs. Untick **Also build PUSH Admin** to skip Admin and its notarization (about 5–8 minutes less). The job is capped at 45 minutes (worst case about $2.80). With a $5 budget and "stop usage" on, plan for **at most 2–3 runs a month**, and don't re-run a failure until you've read its log.

If your plan still counts macOS minutes against included minutes with a 10× multiplier, one run uses about 220 included minutes. For a public repository, standard GitHub-hosted runners are free.

Artifacts are kept 7 days (about 30–60 MB per run) to save storage quota. Download what you keep.

## 1. Export the two certificates (.p12)

On the Mac where you created the certificates (developer.apple.com → Certificates → **Developer ID Application** and **Developer ID Installer**, both with the G2 intermediate):

1. Open **Keychain Access → login → My Certificates**.
2. Find **Developer ID Application: Your Name (TEAMID)**. Expand it and check the private key is under it.
3. Right-click the certificate → **Export…** → format **Personal Information Exchange (.p12)** → save as `developer-id-application.p12` → set a strong export password.
4. Do the same for **Developer ID Installer: Your Name (TEAMID)** → `developer-id-installer.p12`. Use **the same password** (the workflow uses one `P12_PASSWORD` for both).
5. Copy each file to the clipboard as base64, one at a time, and paste it straight into GitHub (step 4 below):

   ```bash
   base64 -i developer-id-application.p12 | pbcopy
   base64 -i developer-id-installer.p12 | pbcopy
   ```

6. Afterwards delete the exported `.p12` files (or store them only in your password manager), and clear the clipboard (copy something else).

The Team ID is the 10 characters in brackets in the certificate name. It is also under developer.apple.com → Membership details.

## 2. Create the App Store Connect API key for notarization

1. Go to [App Store Connect](https://appstoreconnect.apple.com) → **Users and Access → Integrations → App Store Connect API** (Team Keys).
2. Click **+** (Generate API Key). Name it `PUSH notarization`, role **Developer**.
3. **Download** the `AuthKey_XXXXXXXXXX.p8`. Apple lets you download it **once only**.
4. Note the **Key ID** (in the key's row) and the **Issuer ID** (shown above the key list).
5. Copy the key as base64:

   ```bash
   base64 -i AuthKey_XXXXXXXXXX.p8 | pbcopy
   ```

Keep the `.p8` in your password manager or delete it. If it leaks, revoke it on the same page and make a new one.

## 3. Create the protected `release` environment

GitHub → repository **Settings → Environments → New environment** → name it exactly `release`.

- **Required reviewers**: add yourself (`sebastiansantos1986`). Leave **Prevent self-review** off, otherwise you can't approve your own runs.
- **Deployment branches and tags**: choose **Selected branches and tags** and add the branch `main` and the tag pattern `v*`. (While you test before merging, also add `feat/signed-release`; remove it afterwards.)
- **Who may create release tags**: in **Settings → Rules → Rulesets → New tag ruleset**, target tags matching `v*`, enable **Restrict creations**, **Restrict updates** and **Restrict deletions**, and add only yourself to the bypass list. Otherwise anyone with write access could push a `v*` tag from any commit and request a signed build (your approval on the `release` environment is still required, but this closes the gap).
- Optional: **Wait timer** 0.

## 4. Add the secrets and the variable

In **Settings → Environments → release → Environment secrets → Add secret** (environment secrets, not repository secrets, so only approved runs can read them):

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_APPLICATION_P12_BASE64` | base64 of `developer-id-application.p12` |
| `DEVELOPER_ID_INSTALLER_P12_BASE64` | base64 of `developer-id-installer.p12` |
| `P12_PASSWORD` | the export password of both .p12 files |
| `NOTARY_API_KEY_P8_BASE64` | base64 of `AuthKey_XXXXXXXXXX.p8` |
| `NOTARY_API_KEY_ID` | the Key ID |
| `NOTARY_API_ISSUER_ID` | the Issuer ID |

In **Settings → Secrets and variables → Actions → Variables → New repository variable**:

| Variable | Value |
| --- | --- |
| `APPLE_TEAM_ID` | your 10-character Team ID (not secret: it is printed in every signature) |

## 5. Run it

GitHub only offers **Run workflow** for workflows that are on the default branch. So the workflow file has to be merged into `main` first (your decision). Then:

- **Manual test build:** Actions → **Signed release** → **Run workflow** → branch `main` → tick or untick *Also build PUSH Admin* → **Run workflow**. Approve the `release` deployment when GitHub asks (Review deployments → `release` → Approve).
- **Release:** after merging the version bump, `git tag v1.16.7 && git push origin v1.16.7` (use the real version). The tag must equal `cliVersion`. After the approved build, a third (Linux) job creates a **draft** GitHub release with the files. It is never published automatically.

## 6. What the workflow does

1. Linux preflight: reads versions, checks the tag and `APPLE_TEAM_ID`, runs `verify-push-attribution.sh`.
2. macOS (after approval): `Tests/run-safe-tests.sh`, `PUSH-Admin/Tests/run-safe-tests.sh`, `verify-push-attribution.sh`. These run before any secret is imported.
3. Creates a temporary keychain in `$RUNNER_TEMP` with a random password, imports the two `.p12` files (decoded with `umask 077`, deleted right after import) and finds the two identities for your Team ID.
4. Runs `Packaging/build-test-release.sh` in signing mode: `xcodebuild` Release (universal); `push-cli`, `push-ui.app`, *PUSH Major Upgrade Demo.app*, *PUSH Notices.app*, the readiness helper and *PUSH Admin.app* are signed with `--options runtime --timestamp` (no entitlements; the project defines none); the client package is `productsign`ed; the readiness and Admin component packages are signed by `pkgbuild --sign`.
5. `Packaging/notarize-package.sh`: `xcrun notarytool submit --wait` with the API key (written to `$RUNNER_TEMP` with `umask 077`, removed when the step ends), prints Apple's notarization log, then `xcrun stapler staple` and `stapler validate`. The client is notarized and stapled **before** Admin embeds it.
6. `Packaging/verify-signed-release.sh`: `pkgutil --check-signature` (leaf *Developer ID Installer: … (TEAMID)*, Developer ID CA, Apple Root CA), `spctl -a -t install` (*accepted*, *source=Notarized Developer ID*, same Team ID), stapled ticket, and for every binary and app in the payload `codesign --verify --deep --strict`, Developer ID Application with the same Team ID, hardened runtime, timestamp, no `get-task-allow`, and `spctl -a -t execute` for apps. It also checks that Admin embeds the identical client package.
7. Writes `SHA256SUMS.txt` with exactly one line, `<sha256>  PUSH-Client-<version>.pkg`, plus `SHA256SUMS-PUSH-Admin.txt` for Admin, and uploads `PUSH-signed-<version>-run<id>` for 7 days.
8. Always deletes the temporary keychain, restores the keychain search list and removes key files, even when a step fails.

## 7. Check afterwards

On your Mac, from the downloaded artifact folder:

```bash
shasum -a 256 -c SHA256SUMS.txt
pkgutil --check-signature PUSH-Client-1.16.7.pkg      # Developer ID Installer: … (TEAMID), Apple Root CA
spctl -a -vv -t install PUSH-Client-1.16.7.pkg        # accepted, source=Notarized Developer ID
xcrun stapler validate PUSH-Client-1.16.7.pkg
bash Packaging/verify-signed-release.sh TEAMID PUSH-Client-1.16.7.pkg PUSH-Admin-1.16.11.pkg
```

Then:

- Install on a **test Mac** first (not production), and check `codesign -dvv /Library/Management/PUSH/push-cli` shows your Team ID and `flags=0x10000(runtime)`.
- Open PUSH Admin once on a test Mac and use an action that asks for administrator authorization (it uses AppleScript `do shell script … with administrator privileges`). It should work under the hardened runtime without extra entitlements; if macOS refuses it, tell the developer before shipping Admin.
- For a draft release: check its assets are `PUSH-Client-<version>.pkg`, `SHA256SUMS.txt` (and the Admin files), then publish it by hand. A client with `selfUpdate.enabled: true` and `update.teamID: <TEAMID>` will then accept it.
- In **Settings → Billing → Usage**, check the minutes the run used.

## Local builds stay unsigned

Without `PUSH_CODESIGN_IDENTITY` / `PUSH_INSTALLER_IDENTITY`, `bash Packaging/build-test-release.sh` still produces the ad-hoc signed apps and unsigned packages, as before. To sign locally with identities from your login keychain:

```bash
PUSH_CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
PUSH_INSTALLER_IDENTITY="Developer ID Installer: Your Name (TEAMID)" \
bash Packaging/build-test-release.sh
```

Add `PUSH_NOTARIZE=1 PUSH_NOTARY_KEY_PATH=… PUSH_NOTARY_KEY_ID=… PUSH_NOTARY_ISSUER_ID=…` to notarize as well.

## Troubleshooting

- **"No valid Developer ID … identity"**: the `.p12` has no private key, has expired, or belongs to another team than `APPLE_TEAM_ID`. Export again from *My Certificates*.
- **"unable to build chain"**: certificates issued by the old (pre-G2) Developer ID CA need that intermediate. Include the chain in the `.p12` export or renew the certificate.
- **Notarization "Invalid"**: the log printed in the step names the file and the reason. Fix and run again; nothing was uploaded.
- **Notarization timed out** (15 minutes per submission): Apple keeps processing. Check with `xcrun notarytool history` on your Mac before running again, to avoid paying for a second run.
