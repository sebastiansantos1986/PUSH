# App patching

Developer: Sebastian Santos · Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS

PUSH keeps third-party Mac apps up to date with its own installer engine. It does not use Installomator, vendor scripts or any other third-party tool: every step is PUSH code that calls built-in macOS tools (`codesign`, `spctl`, `pkgutil`, `hdiutil`, `ditto`, `installer`).

Examples in this guide use the fictitious company Acme and the reserved `acme.example` domain.

## What it does

1. **Finds installed apps.** Each catalog entry names the app's bundle ID and its path in `/Applications`. App Store copies are left to the App Store.
2. **Looks up the latest release** from the entry's source (version feed, Sparkle appcast, GitHub release, or a "latest" download URL).
3. **Asks the user first, then downloads, verifies and installs** approved apps that are closed. An open app is never force-quit: the user can quit it from the PUSH prompt ("Quit & update") or later.
4. **Reports** on every app it knows about, in `push-cli apps report` and in a JSON file the PUSH app can show.
5. **Discovers** installed apps that are not in the catalog but update themselves with Sparkle. It proposes an entry for each one and reports it. It patches them only if you allow it.

## Turning it on

Settings are in the `apps:` section of `/Library/Management/PUSH/config.yaml`:

```yaml
apps:
  enabled: true            # master switch for reminders and installs
  approved: "all"          # "all" = every verified catalog entry, or a list: "google-chrome,slack,zoom"
  autoUpdateClosed: false  # true = scheduled runs update closed apps quietly, then tell the user with a toast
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
| `push-cli apps update <id>` / `update all` | Ask the logged-in user, then update the approved apps they agreed to | Yes |
| `push-cli apps update <id> --no-prompt` | Update without asking the user (prints that the user was not asked) | Yes |
| `push-cli apps preview [prompt\|quit\|done\|doneQuiet]` | Safe preview of the prompt, the single-app quit prompt or the completion toasts. Choosing Update / Quit & update in the preview continues into a simulated progress run | No |
| `push-cli apps preview progress [--stalled]` | The progress window on a simulated run (fake timings, nothing installed). `--stalled` shows the "PUSH stopped responding" state after about 10 seconds | No |

Add `--dry-run` to any of these to see what would happen without doing it.

## Asking the user before updating

PUSH never installs an app update the user did not see coming.

- **`apps update <id|all>`** – when someone is logged in, PUSH first shows them the app-updates prompt listing exactly the apps about to update. It installs only after they press the update button. **Later** installs nothing, and the command prints that the user deferred. More than three apps are asked about in prompts of at most three; after a Later, the remaining apps are not asked about in that run.
- **`--no-prompt`** – for an administrator who explicitly wants a silent run. The command prints `--no-prompt: the logged-in user was NOT asked before these updates.` and a completion toast still appears afterwards.
- **Nobody logged in** – there is no one to warn, so closed apps are updated and the command says so.
- **Open apps** – PUSH never force-quits an app. In the prompt, open apps are marked **Open — quit to update** and the button stays **Update Closed Apps** (it becomes **Update Now** / **Update Apps** when every listed app is closed, and is hidden when every listed app is open). On the command line PUSH prints `CodeRunner is open — quit it and run this again (PUSH never force-quits apps)`.
- **One open app** – when exactly one approved app has an update and it is open, the user sees `<App> needs to close to update` with **In 5 minutes** and **Quit & update**. Quit & update asks the app to quit the normal way (like choosing Quit in its menu: `NSRunningApplication.terminate`, never a force quit) and waits up to 30 seconds. If the app quits, PUSH updates it and reopens it. If it does not (for example because it is asking to save), PUSH leaves it open, installs nothing and reports that. **In 5 minutes** asks again five minutes later on a manual run (at most three times), or at the first scheduled check after five minutes.
- **Progress window** – after **Update** / **Update Apps** / **Update Closed Apps** / **Quit & update** the prompt does not close: the same window shows the update until every app is patched (see [The progress window](#the-progress-window)). There is no separate completion toast then.
- **Completion toast** – only when no progress window showed the result: `--no-prompt`, nobody logged in, quiet updates, or an older push-ui that cannot show progress. It says `CodeRunner updated to 4.6`.
- **Quiet updates** – with `apps.autoUpdateClosed: true` (default `false`), *scheduled* runs update approved apps that are closed without a prompt and then show a toast: `Zoom updated to 6.4.0 · Ready next time you open it`. Manual `apps update` always asks.

`apps update` ends with one summary line, for example `Summary: 1 updated · 0 deferred · 1 open · 0 failed`.

### Prompt exit codes

`push-ui --state appUpdates` returns these codes through the attempt-bound result receipt (receipts accept 0–10 and 99):

| Code | Meaning |
|---|---|
| 0 | Update Closed Apps / Update Now / Update Apps |
| 1 | Later |
| 2 | Closed or dismissed |
| 5 | Completion toast closed by itself |
| 8 | Quit & update; the app quit |
| 9 | In 5 minutes |
| 10 | Quit & update; the app did not quit within 30 seconds and was left open |

Only 0 and 8 can lead to an install, and push-cli checks again that the app is closed before it installs.

After 0 or 8, push-ui writes the receipt **and keeps running** (the window turns into the progress view). push-cli acts on the receipt, not on push-ui exiting: the popup controller (`runUIBlocking`) has always finished as soon as a valid receipt exists, so nothing about its visibility check, its timeout, codes 100/103 or the forced-restart logic changes for any popup. Once the choice is recorded, closing the window, **Done**, Esc, Cmd-Q or the controller folder disappearing never writes another receipt.

## The progress window

Approved design, in the same toast-style window as the prompt:

- **Header** `Updating N apps` (or `Updating Microsoft Outlook` for one), `One app at a time · 1 of 2 finished` (one app: `This usually takes a few minutes`). The header always uses the PUSH tile; each app's own icon is in its row.
- **One row per app** with its own icon, name, `old → new` and a live state: `Waiting` · `Quitting…` · `Downloading 42%` with a bar (an indeterminate bar when the server gives no size) · `Verifying` · `Installing` · `Done ✓` (or `Already up to date`) · `Open — skipped` · `Not updated — PUSH tries again later` · `Failed — <short reason>`.
- **Final state** `All done`, or `Updated 1 of 2` with a summary (`1 updated · 1 failed — left as they were`) and a single **Done** button. After Quit & update the app is reopened (as the user) before the final state, which then adds `Microsoft Outlook is open again.`
- **Hiding.** While the run is going, the X button, Esc, Cmd-W and Cmd-Q only *hide* the window: the update keeps going and the window comes back by itself with the final state. The footnote says so: "You can keep working. Hide this window if you like — it comes back when the updates finish."
- **Mid-swap.** While an app is in `Installing` (from the last "is it still closed?" check until the new copy is in place and verified) the X is disabled with the tooltip **Finishing the update…** and Esc/Cmd-W/Cmd-Q do nothing.
- **Stalled.** If push-cli stops writing progress for more than 3 minutes (it dies, or hangs), the window says **PUSH stopped responding — Your apps were left as they were.** with a **Close** button. If an app was in `Installing` at that moment the text is instead `PUSH stopped while installing <App>. If <App> doesn't open, contact IT.` (PUSH can only promise the rollback when it was still running to do it.) A writer that comes back clears the stall.
- **Batches.** A prompt lists at most three apps; the progress window shows exactly the apps of that prompt (open ones as `Open — skipped`). With more than three apps the next batch gets its own prompt as before, which then turns into its own progress window. One window for the whole run was not chosen: the user still decides per batch, and each window ends with its own result.

### How push-ui gets progress (security)

push-ui runs as the user; push-cli runs as root. The channel is one way, root → user, and read only:

1. push-cli creates `/Library/Management/PUSH/progress` (root:wheel, 0755; every folder up to `/` must be root-owned and not group/other-writable) and picks a random session ID (a UUID). It passes only that ID to push-ui (`--progress-session <UUID>`).
2. The user's choice still travels through the per-attempt receipt in the user-owned 0700 `push-ui-session-…` folder, as before. After Update / Quit & update the receipt also echoes the progress session; that is how push-cli knows the window will show the result (and skips the toast). A receipt from an older push-ui has no such field and everything behaves as before.
3. push-cli writes `/Library/Management/PUSH/progress/<UUID>.json` (root:wheel, 0644): each write goes to a new temporary file in the same folder (`O_CREAT|O_EXCL|O_NOFOLLOW`, `fchmod 0644`, `fsync`) and is renamed over the old one, so the reader only ever sees a whole document. Every write has a higher `sequence`; push-cli rewrites the file every 15 seconds even when nothing changed (heartbeat), so long installer steps are never mistaken for a stall. Download percentages come from the URLSession delegate (bytes written / expected) and are written at most twice a second, only when the shown percentage changes.
4. push-ui reads the file about twice a second with `OwnedFileRead` (`O_NOFOLLOW|O_NONBLOCK`, then `fstat`: regular file, owner root, one link, not group/other-writable, at most 16 KB) after checking that the folder is a real root-owned folder not writable by others. It ignores anything malformed, oversized, from another session, with a sequence that does not go up, with rows other than the prompt's apps, or with a row moving backwards (rows only move forward and a final state never changes).
5. The document holds only app ids, names, versions, states, a percentage and short messages, for example:

   ```json
   {"version":1,"session":"0F1E2D3C-4B5A-4978-8695-A4B3C2D1E0F9","sequence":12,"finished":false,
    "rows":[{"id":"acme-notes","name":"Acme Notes","from":"2.3.0","to":"2.4.0","state":"downloading","percent":42}]}
   ```

   No paths or commands: failure messages that look like a path become `Couldn't finish — details are in the PUSH log`. push-ui never acts on the contents; it only displays them.
6. push-cli still checks, as root, that the app is closed right before it replaces it (`requireClosed`), and reopens an app after Quit & update in the user's session, never as root. Progress files older than an hour are removed at the next prompt.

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

- **Unverified (report only)** – PUSH has not yet confirmed the Team ID against a signed copy, or has not reviewed the source: notion, vivaldi, arc, box-drive, whatsapp, telegram, anydesk, lastpass, keeper, rectangle, obsidian, chatgpt, openai-codex (Team ID confirmed; source not reviewed), grammarly, loom, miro, libreoffice, wireshark, tunnelblick, sourcetree, dbeaver, evernote, audacity, inkscape, blender, ringcentral, the-unarchiver. To verify one, run `push-cli apps catalog teams` on a Mac that has the app, then override the entry in your local catalog with `"verified": true`.
- **No download source yet** – these are reported but not patched until a source is added: microsoft-defender, company-portal, opera, adobe-acrobat-reader, sublime-text, intellij-idea, pycharm, android-studio, signal, citrix-workspace, teamviewer, bitwarden, cursor (Team ID verified). Most unverified entries also have no source yet.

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
| `status` | `up-to-date`, `update-ready`, `latest-unknown`, `updating`, `failed`, `skipped-unverified`, `report-only`, `skipped` or `not-installed` |
| `lastAttempt`, `lastSuccess` | ISO 8601 times. |
| `error`, `detail` | Plain-language reason, for example a Team ID mismatch. |

`latest-unknown` (shown as **Can't tell yet**, detail *Latest version unknown until download*) means the source only offers a "latest download" with no version, so PUSH cannot say whether the installed app is current without downloading it. Approved apps in this state can still be offered; the downloaded file's version is checked before anything is installed, and a download that is not newer is recorded as up to date.

### Version lookups

Where a vendor publishes an official version document, the catalog entry has a `versionFeed` so the report shows the real latest version without a download. The downloaded file's own version is still verified before installing. Lookups are HTTPS only (redirects too), size-capped at 2 MB and parsed defensively; a lookup that fails leaves the version unknown.

| `versionFeedFormat` | Source | Used by |
|---|---|---|
| `chromeVersionHistory`, `mozillaProductDetails`, `vscodeReleases` | Google, Mozilla and Microsoft release JSON | google-chrome, firefox, vscode |
| `edgeProducts` | `https://edgeupdates.microsoft.com/api/products` (Stable, MacOS) | microsoft-edge |
| `microsoftAutoUpdate` | Microsoft AutoUpdate production channel on `officecdnmac.microsoft.com` (`…/MacAutoupdate/0409<AppID>.xml`). The newest "Update Version" this macOS can run wins; the marketing version comes from its title | microsoft-word, -excel, -powerpoint, -outlook, -onenote |
| `microsoftAutoUpdateVersion` | The same MAU production channel, for apps whose "Update Version" is their own version (`0409TEAMS21.xml`; TEAMS21 is Microsoft's documented MAU ID for new Teams). Only plain 3- or 4-part numeric versions are accepted | microsoft-teams |
| `githubReleaseTag` | GitHub's REST API, `https://api.github.com/repos/<owner>/<repo>/releases/latest` (drafts and pre-releases refused; `release-`/`v` prefixes removed). The validator only accepts that URL shape. Unauthenticated calls are limited to 60 an hour per IP address; PUSH asks once per `latestCheckHours` per app, plus once just before an approved update | github-desktop (`desktop/desktop`, tags like `release-3.6.7`) |
| `downloadRedirect` | No document: PUSH sends a HEAD request to the vendor's own HTTPS "latest" download URL and reads the version from the URL it finally redirects to. Exactly one path component must be a plain 3- or 4-part version (`…/prod/6.3.1.45300/…` gives 6.3.1, build 6.3.1.45300); anything else leaves the version unknown | zoom |

Which source each app uses:

| App | Latest version from |
|---|---|
| Google Chrome, Firefox, VS Code, Edge | The vendor release JSON above |
| Word, Excel, PowerPoint, Outlook, OneNote | MAU production channel (MSWD2019, XCEL2019, PPT32019, OPIM2019, ONMC2019) |
| Microsoft Teams (new, `com.microsoft.teams2`) | MAU production channel, TEAMS21 |
| GitHub Desktop | GitHub releases API for `desktop/desktop` |
| Zoom | Redirect target of `https://zoom.us/client/latest/ZoomInstallerIT.pkg` |
| Sparkle and GitHub-release entries | Their appcast or release (the download comes from the same document) |
| OneDrive, Slack, Dropbox, Notion and other "latest download" entries | Nothing yet: shown as Can't tell yet |

OneDrive has no lookup: Microsoft documents that the standalone app updates from `g.live.com` and `oneclient.sfx.ms`, but not the feed itself, and that feed rolls releases out in stages, so it often names a build the public download does not serve yet.

### When the lookup is ahead of the download

A vendor can publish a version in its lookup before its "latest" download serves it. PUSH then downloads, finds the file is not newer than the installed app and installs nothing. It remembers the looked-up version, the version the download served and the download's fingerprint (final URL, ETag, Last-Modified and length from a HEAD request), and reports the app as up to date with the detail *Latest X is not in the vendor's download yet (it still serves Y)*. The app is not offered again (no hourly prompt) until:

- the lookup names a different version, or
- the download changes: PUSH re-checks its fingerprint at most once every `latestCheckHours`. If the server gives no fingerprint, the update is offered again at most once per `latestCheckHours`.

### Entries that share an install path

Two catalog entries may name the same path with different bundle IDs. Newer ChatGPT builds (merged with Codex) install as `/Applications/ChatGPT.app` with the bundle ID `com.openai.codex`, while older ones use `com.openai.chat`. PUSH uses the entry whose bundle ID matches the installed app (`openai-codex` or `chatgpt`) and reports the other as not installed instead of "Skipped — mismatch". Bundle IDs must still be unique in the catalog.

`push-cli apps report` shows the same data as a table. Apps that need attention are listed first. The status names are stable, so dashboards and future Remediate work can rely on them. The PUSH app reads the file with `AppPatchReport.load()` (in `Shared/AppPatchPolicy.swift`).

## Safety checks

PUSH checks all of the following, in this order. If any check fails, it stops, leaves the installed app untouched and reports the reason.

1. **Policy:** the entry is valid and verified (or discovered with `autoPatchDiscovered`), the app is approved, `apps.enabled` is on, the config is not in dry-run mode, and no macOS installation is in progress. PUSH reads the live config again just before installing.
2. **Installed copy:** it is a real folder (not a link), it is not an App Store copy, its bundle ID matches, and it is signed by the catalog's Team ID.
3. **App is closed:** none of the blocking processes are running. If PUSH cannot tell, it treats the app as open. PUSH never force-quits or kills an app. It asks the user with the app reminder ("Update Closed Apps"), or, for a single open app, offers "Quit & update", which asks the app to quit normally and waits up to 30 seconds. Otherwise it tries again later.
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
