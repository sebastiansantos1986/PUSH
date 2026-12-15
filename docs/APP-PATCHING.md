# App patching

Developer: Sebastian Santos · Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS

PUSH keeps third-party Mac apps up to date with its own installer engine. It does not use Installomator, vendor scripts or any other third-party tool: every step is PUSH code that calls built-in macOS tools (`codesign`, `spctl`, `pkgutil`, `hdiutil`, `ditto`, `installer`).

Examples in this guide use the fictitious company Acme and the reserved `acme.example` domain.

## What it does

1. **Finds installed apps.** Each catalog entry names the app's bundle ID and its path in `/Applications`. App Store copies are left to the App Store.
2. **Looks up the latest release** from the entry's source (version feed, Sparkle appcast, GitHub release, or a "latest" download URL).
3. **Downloads, verifies and installs** approved apps that are closed, or asks the user to close them with the usual PUSH app prompt.
4. **Reports** on every app it knows about, in `push-cli apps report` and in a JSON file the PUSH app can show.
5. **Discovers** installed apps that are not in the catalog but update themselves with Sparkle. It proposes an entry for each one and reports it. It patches them only if you allow it.

## Turning it on

Settings are in the `apps:` section of `/Library/Management/PUSH/config.yaml`:

```yaml
apps:
  enabled: true            # master switch for reminders and installs
  approved: "all"          # "all" = every verified catalog entry, or a list: "google-chrome,slack,zoom"
  autoUpdateClosed: true   # scheduled runs update apps that are closed
  notifyHourly: true       # remind users to close apps that need an update
  graceDays: 7             # deadline shown in the reminder
  discoverSparkle: true    # report Sparkle apps that are not in the catalog
  autoPatchDiscovered: false  # true = also patch those discovered apps (see "Discovery")
  maxDownloadMB: 2048      # hard size cap per download
  downloadTimeoutMinutes: 30
  latestCheckHours: 6      # how often scheduled runs ask vendors for the latest version
```

An older config that still contains `installomatorPath` loads normally; the key is ignored. PUSH Admin's App Updates page lists the catalog shipped with it and writes `approved` as catalog IDs or `"all"`; the `chrome` ID written by earlier PUSH Admin builds still means `google-chrome`.

## Commands

| Command | What it does | Needs sudo |
|---|---|---|
| `push-cli apps status` | Policy, catalog version and the last report summary | No |
| `push-cli apps report` | Readable report of every installed app | No |
| `push-cli apps report --json` | The same report as JSON | No |
| `push-cli apps check` | Look up versions and write the report. Nothing is downloaded or installed | Yes |
| `push-cli apps discover` | List Sparkle apps outside the catalog | Yes |
| `push-cli apps catalog list` | Every catalog entry, with its source and whether it is verified | No |
| `push-cli apps catalog validate` | Check the catalog files for mistakes | No |
| `push-cli apps catalog teams` | Compare catalog Team IDs with the apps installed on this Mac | No |
| `push-cli apps notify` | Show the app reminder now | Yes |
| `push-cli apps update <id>` / `update all` | Update approved apps that are closed, now | Yes |
| `push-cli apps preview` | Safe preview of the reminder | No |

Add `--dry-run` to any of these to see what would happen without doing it.

## The catalog

PUSH ships a built-in catalog at `/Library/Management/PUSH/assets/apps/app-catalog.json` (source: `Packaging/resources/app-catalog.json`). You can add a **local catalog** at `/Library/Management/PUSH/app-catalog.json` in the same format. A local entry replaces a built-in entry that has the same `id` or `bundleID`. Both files, and every folder above them, must be owned by root and must not be writable by group or others. If they are not, PUSH ignores the file.

The format is versioned JSON:

```json
{
  "schemaVersion": 1,
  "catalogVersion": "2026.12.0-acme.1",
  "entries": [
    {
      "id": "acme-notes",
      "name": "Acme Notes",
      "bundleID": "com.acme.notes",
      "installPath": "/Applications/Acme Notes.app",
      "teamID": "ACME123456",
      "verified": true,
      "source": { "type": "githubRelease", "repo": "acme/notes", "assetPattern": "AcmeNotes-*-universal.dmg" },
      "packageType": "dmg",
      "blockingProcesses": ["Acme Notes"],
      "minimumOS": "13.0"
    }
  ]
}
```

| Field | Meaning |
|---|---|
| `id` | Lowercase letters, digits and hyphens. Used in `apps.approved` and in commands. |
| `name` | Shown to users and in reports. |
| `bundleID` | `CFBundleIdentifier`. Both the installed app and the download must have it. |
| `installPath` | `/Applications/<Name>.app` (one sub-folder is allowed). PUSH only updates apps that are already installed there. |
| `teamID` | The vendor's Apple Developer Team ID. The installed app, the downloaded app and any installer package must all be signed by this team. |
| `verified` | `false` means nobody has confirmed the Team ID and source yet. PUSH reports the app but never patches it. |
| `source.type` | `direct` (a fixed URL that always serves the current release), `latestRedirect` (a URL that redirects to the current file), `sparkle` (an appcast), `githubRelease` (latest release on GitHub) or `unknown` (report only). |
| `source.url` | HTTPS only. Use `urlArm64` and `urlIntel` instead when the vendor has a separate download for each chip. For `sparkle`, leave `url` out to use the installed app's own `SUFeedURL`. It must also be HTTPS. |
| `source.repo`, `source.assetPattern` | For `githubRelease`. `*` is the only wildcard, and exactly one asset must match. Drafts and pre-releases are ignored. |
| `source.versionFeed`, `source.versionFeedFormat` | Optional version feed for `direct`/`latestRedirect`. Supported formats: `chromeVersionHistory`, `mozillaProductDetails`, `vscodeReleases`. |
| `packageType` | `dmg`, `zip` or `pkg`. A dmg or zip may contain either the app or a single installer package. |
| `blockingProcesses` | Process names that mean the app is open. If you leave this empty, PUSH uses the app's executable name. |
| `minimumOS` | Lowest macOS the app supports. |
| `sha256` | Optional. Use it only with a URL that never changes (a pinned version). The download must match it. |
| `maxDownloadMB` | Optional per-app cap. It can only lower `apps.maxDownloadMB`, never raise it. |
| `sparklePublicEDKey` | Optional. The vendor's Sparkle EdDSA public key (base64). If it is set, every update must carry a valid signature. |
| `notes` | Free text for admins. |

### Adding an app

1. Install the app on a test Mac from the vendor's site.
2. Read its identity:
   ```bash
   defaults read "/Applications/Acme Notes.app/Contents/Info" CFBundleIdentifier
   codesign -dv --verbose=4 "/Applications/Acme Notes.app" 2>&1 | grep TeamIdentifier
   defaults read "/Applications/Acme Notes.app/Contents/Info" SUFeedURL   # Sparkle apps only
   ```
3. Find the vendor's official HTTPS download, appcast or GitHub repository. Do not use mirrors.
4. Add the entry to `/Library/Management/PUSH/app-catalog.json` with `"verified": false`, then make sure the file is owned by root:
   ```bash
   sudo chown root:wheel /Library/Management/PUSH/app-catalog.json
   sudo chmod 644 /Library/Management/PUSH/app-catalog.json
   push-cli apps catalog validate
   push-cli apps catalog teams
   ```
5. When `catalog teams` shows `match` for the app, set `"verified": true` and add its `id` to `apps.approved`, or use `"all"`.
6. Run `sudo push-cli apps check`, then `sudo push-cli apps update acme-notes` on the test Mac before you roll it out.

### Built-in entries that still need review

Every built-in entry has a `notes` field that says what is still open.

- **Unverified (report only)** – PUSH has not yet confirmed the Team ID against a signed copy: notion, vivaldi, arc, box-drive, whatsapp, telegram, anydesk, lastpass, keeper, rectangle, obsidian, chatgpt, grammarly, loom, miro, libreoffice, wireshark, tunnelblick, sourcetree, dbeaver, evernote, audacity, inkscape, blender, cursor, ringcentral, the-unarchiver. To verify one, run `push-cli apps catalog teams` on a Mac that has the app, then override the entry in your local catalog with `"verified": true`.
- **No download source yet** – these are reported but not patched until a source is added: microsoft-defender, company-portal, opera, adobe-acrobat-reader, sublime-text, intellij-idea, pycharm, android-studio, signal, citrix-workspace, teamviewer, bitwarden. Most unverified entries also have no source yet.

A wrong Team ID can never install anything: it fails safely. PUSH sees a mismatch, skips the app and reports why.

## Discovery ("smart" entries)

When `apps.discoverSparkle` is `true`, `apps check` and `apps discover` scan `/Applications` and one folder level below it. They look for apps that are not in the catalog and that:

- are not from the App Store and not from Apple,
- pass `codesign --verify --deep --strict` and have a Developer ID Team ID, and
- set an **HTTPS** `SUFeedURL` in their `Info.plist`.

For each such app PUSH writes a proposed entry to `/Library/Management/PUSH/apps-discovered.json`, which is owned by root. The entry uses the **installed app's own Team ID** and its Sparkle EdDSA key (`SUPublicEDKey`) if the app has one. Proposed entries are shown in reports with an asterisk. Scheduled runs rescan at most once a day.

By default discovered apps are **report only**. If you set `apps.autoPatchDiscovered: true`, PUSH also patches them, and only when all of these are true:

- the downloaded app's Team ID equals the Team ID of the copy installed now,
- the download comes from the app's HTTPS appcast and is a `.zip`, `.dmg` or `.pkg`, and
- if the app publishes an EdDSA key, the appcast item has an EdDSA signature that verifies. If the key is there and the signature is missing, PUSH refuses the update.

All the general safety checks below also apply.

To turn a discovered app into a full catalog entry, copy it from `apps-discovered.json` into your local catalog. Change its `id` so it no longer starts with `disc-`, remove `"origin"`, review it and set `"verified": true`.

## Reporting

After every check or update, PUSH writes `/Library/Management/PUSH/apps-report.json`. The file is owned by root, mode 0644, so the PUSH app can read it but not change it. Each app has:

| Field | Meaning |
|---|---|
| `id`, `name`, `bundleID`, `origin` | Which entry it is. `origin` is `catalog` or `discovered`. |
| `installedVersion`, `latestVersion` | `latestVersion` is empty when the source only reveals the version after downloading. |
| `status` | `up-to-date`, `update-ready`, `updating`, `failed`, `skipped-unverified`, `report-only`, `skipped` or `not-installed` |
| `lastAttempt`, `lastSuccess` | ISO 8601 times. |
| `error`, `detail` | Plain-language reason, for example a Team ID mismatch. |

`push-cli apps report` shows the same data as a table. Apps that need attention are listed first. The status names are stable, so dashboards and future Remediate work can rely on them. The PUSH app reads the file with `AppPatchReport.load()` (in `Shared/AppPatchPolicy.swift`).

## Safety checks

PUSH checks all of the following, in this order. If any check fails, it stops, leaves the installed app untouched and reports the reason.

1. **Policy:** the entry is valid and verified (or discovered with `autoPatchDiscovered`), the app is approved, `apps.enabled` is on, the config is not in dry-run mode, and no macOS installation is in progress. PUSH reads the live config again just before installing.
2. **Installed copy:** it is a real folder (not a link), it is not an App Store copy, its bundle ID matches, and it is signed by the catalog's Team ID.
3. **App is closed:** none of the blocking processes are running. If PUSH cannot tell, it treats the app as open. PUSH never quits or kills an app. It asks the user with the app reminder ("Update Closed Apps") and tries again later.
4. **Transport:** HTTPS only, including every redirect. URLs with embedded credentials are refused. There are no cookies and no cache.
5. **Size and time:** the download is cancelled once it passes the size cap, and it must finish within the time limit.
6. **Integrity:** SHA-256 when the catalog provides one, and Sparkle EdDSA when a key is known.
7. **Unpacking:** downloads go into `/Library/Management/PUSH/apps-work/<random>`, which is owned by root, mode 0700, and is deleted afterwards. Disk images are attached with `-nobrowse -readonly -noautoopen` at a random mount point and always detached. Links inside archives are never followed when PUSH looks for the app.
8. **Apps:** `codesign --verify --deep --strict`, `spctl --assess --type execute`, Team ID equal to the catalog's (and to the installed copy's), the same bundle ID, a strictly newer version (short version first, then build number), and `LSMinimumSystemVersion` no newer than this Mac's macOS.
9. **Packages:** `pkgutil --check-signature` must show a Developer ID Installer certificate from the catalog's team, and `spctl --assess --type install` must pass. The app version is read from the package's `PackageInfo` before anything is installed. If the version is unknown, PUSH refuses the package.
10. **Never downgrade:** an equal or older version is never installed. A "latest" download that turns out not to be newer is recorded as up to date.
11. **Install:**
    - **Apps:** the verified app is copied next to the installed one with the installed copy's owner, group and mode (group/other write removed). PUSH checks it again, swaps the two atomically (`renamex_np` with `RENAME_SWAP`, or two renames as a fallback) and checks the result where it now sits. The old copy is deleted only after that check passes. If anything fails, the swap is reversed.
    - **Packages:** PUSH copies the installed app aside, runs `installer -pkg … -target /`, checks the result and restores the copy if the check fails.
12. **Logging:** each step is written to the PUSH log (`/Library/Management/PUSH/logs/push.log`) and to runtime health.

A failed update is retried no sooner than one hour later by scheduled runs. Running `apps update` yourself retries it at once.

## Deployment notes

- `push-cli` replaces apps in `/Applications`. On macOS 13 and later the **App Management** privacy control can block that. Deploy a PPPC profile for `push-cli` that grants `SystemPolicyAppBundles` (App Management), or Full Disk Access, the same way you would for any other patching agent.
- Disk images that show a licence agreement cannot be attached without a person to accept it. PUSH reports those updates as failed.
- Vendors change download URLs. When an app keeps failing, run `sudo push-cli apps update <id>` and read the error. Then fix the source in your local catalog.
- The UI reads `apps-report.json`. Nothing in the UI accepts queries or filters typed by users.
