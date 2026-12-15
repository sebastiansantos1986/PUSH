// PUSH - Proactive Update Scheduling Helper
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// Asking before app updates: prompt-required decisions, --no-prompt, the no-user
// path, the single-app "Quit & update" flow, new prompt receipt codes, wording,
// catalog entries sharing an install path, and vendor version lookups. Fixtures
// only (fake Acme data). Nothing is shown, quit, downloaded or installed.

import Foundation

func runAppPromptChecks(fixtures: URL, _ check: (Bool, String) -> Void) {
    typealias Plan = AppUpdatePromptPolicy.Plan
    let closedA = AppPromptCandidate(id: "acme-widget", open: false)
    let closedB = AppPromptCandidate(id: "acme-notes", open: false)
    let openC = AppPromptCandidate(id: "acme-sketch", open: true)
    let openD = AppPromptCandidate(id: "acme-draw", open: true)

    // MARK: Prompt-required decisions
    check(AppUpdatePromptPolicy.plan([], noPrompt: false, userLoggedIn: true, manual: true) == .nothingToDo, "no pending app means no prompt")
    check(AppUpdatePromptPolicy.plan([closedA], noPrompt: false, userLoggedIn: true, manual: true) == .grouped([["acme-widget"]]),
          "manual update with a logged-in user always asks first, even for one closed app")
    check(AppUpdatePromptPolicy.plan([closedA, closedB], noPrompt: false, userLoggedIn: true, manual: true) == .grouped([["acme-widget", "acme-notes"]]),
          "the prompt lists exactly the apps about to update")
    let five = (1...5).map { AppPromptCandidate(id: "acme-app-\($0)", open: false) }
    check(AppUpdatePromptPolicy.plan(five, noPrompt: false, userLoggedIn: true, manual: true) == .grouped([five.prefix(3).map(\.id), five.suffix(2).map(\.id)]),
          "more than three apps are asked about in prompts of at most three")
    check(AppUpdatePromptPolicy.plan([openC, closedA], noPrompt: false, userLoggedIn: true, manual: true) == .grouped([["acme-widget", "acme-sketch"]]),
          "closed apps come first and open apps are still listed in the grouped prompt")
    check(AppUpdatePromptPolicy.plan([closedA, closedB, openC, openD], noPrompt: false, userLoggedIn: true, manual: true) == .grouped([["acme-widget", "acme-notes", "acme-sketch"]]),
          "a manual run never shows a prompt made only of open apps")
    check(AppUpdatePromptPolicy.plan([closedA, closedB, openC, openD], noPrompt: false, userLoggedIn: true, manual: false) == .grouped([["acme-widget", "acme-notes", "acme-sketch"], ["acme-draw"]]),
          "reminders may list open apps on their own")

    // MARK: --no-prompt and the no-user path
    check(AppUpdatePromptPolicy.plan([closedA, openC], noPrompt: true, userLoggedIn: true, manual: true) == .silentNoPrompt, "--no-prompt is an explicit silent run")
    check(AppUpdatePromptPolicy.plan([closedA], noPrompt: true, userLoggedIn: true, manual: false) == .grouped([["acme-widget"]]), "--no-prompt never silences scheduled reminders")
    check(AppUpdatePromptPolicy.plan([closedA], noPrompt: false, userLoggedIn: false, manual: true) == .silentNoUser, "no logged-in user: nobody to warn, so the run proceeds")
    check(AppUpdatePromptPolicy.plan([openC], noPrompt: false, userLoggedIn: false, manual: true) == .silentNoUser, "no user and an open app: proceed (the open app is still refused at install time)")
    check(AppUpdateWording.noPrompt.contains("NOT asked"), "the --no-prompt line says plainly that the user was not asked")
    check(AppUpdateWording.noUser.contains("no one to warn"), "the no-user line explains why nobody was asked")

    // MARK: Single open app
    check(AppUpdatePromptPolicy.plan([openC], noPrompt: false, userLoggedIn: true, manual: true) == .quitPrompt("acme-sketch"), "one pending app that is open gets the single-app quit prompt")
    check(AppUpdatePromptPolicy.plan([openC], noPrompt: false, userLoggedIn: true, manual: false) == .quitPrompt("acme-sketch"), "scheduled reminders use the same single-app quit prompt")
    check(AppUpdatePromptPolicy.plan([openC, openD], noPrompt: false, userLoggedIn: true, manual: true) == .openOnly(["acme-sketch", "acme-draw"]), "several open apps on a manual run are reported, not prompted")
    check(AppUpdatePromptPolicy.plan([openC, closedA], noPrompt: false, userLoggedIn: true, manual: true) != .quitPrompt("acme-sketch"), "the quit prompt is only for exactly one pending app")

    // MARK: Responses and what may be installed
    check(AppUpdatePromptPolicy.response(0) == .update && AppUpdatePromptPolicy.response(8) == .quitAndUpdate && AppUpdatePromptPolicy.response(10) == .quitTimedOut,
          "update, quit-and-update and quit-timeout responses are distinct")
    check(AppUpdatePromptPolicy.response(1) == .later && AppUpdatePromptPolicy.response(9) == .remindSoon && AppUpdatePromptPolicy.response(2) == .dismissed,
          "Later, In 5 minutes and close are distinct")
    for code: Int32 in [3, 4, 6, 7, 11, 99, 100, 101, 103, -5] {
        check(AppUpdatePromptPolicy.response(code) == .noAnswer, "response \(code) is never an update choice")
    }
    let mixed = [closedA, openC]
    check(AppUpdatePromptPolicy.approvedForInstall(.update, shown: mixed) == ["acme-widget"], "Update Closed Apps installs only the closed apps that were shown")
    check(AppUpdatePromptPolicy.approvedForInstall(.quitAndUpdate, shown: [openC]) == ["acme-sketch"], "Quit & update installs the one app that quit")
    check(AppUpdatePromptPolicy.approvedForInstall(.quitAndUpdate, shown: mixed).isEmpty, "a quit response for a grouped prompt installs nothing")
    for response in [AppUpdatePromptPolicy.Response.later, .remindSoon, .dismissed, .noAnswer, .quitTimedOut] {
        check(AppUpdatePromptPolicy.approvedForInstall(response, shown: mixed).isEmpty, "no install without an explicit update choice")
    }
    check(AppUpdatePromptPolicy.quitWaitSeconds == 30 && AppUpdatePromptPolicy.remindSoonSeconds == 300, "graceful quit waits 30 seconds; In 5 minutes is five minutes")

    // MARK: Primary button text
    check(AppUpdatePromptPolicy.primaryTitle(total: 2, open: 1) == "Update Closed Apps", "Update Closed Apps stays when some apps are open")
    check(AppUpdatePromptPolicy.primaryTitle(total: 2, open: 0) == "Update Apps" && AppUpdatePromptPolicy.primaryTitle(total: 1, open: 0) == "Update Now", "the button adapts when every app is closed")
    check(AppUpdatePromptPolicy.primaryTitle(total: 2, open: 2) == nil, "no update button when every listed app is open")

    // MARK: Receipt codes
    let session = "push-ui-session-APPS"
    for code: Int32 in [8, 9, 10] {
        let bytes = (try? JSONEncoder().encode(PopupResultReceipt(version: 1, session: session, code: code))) ?? Data()
        check(PopupResultReceipt.decode(bytes, session: session) == code, "app prompt receipt \(code) is accepted")
        check(NotificationHistoryPolicy.result(code, visible: true, state: "appUpdates").0 == "response", "history records app prompt response \(code) as a user choice")
        check(NotificationHistoryPolicy.result(code, visible: true, state: "toast").0 == "failed", "response \(code) from another prompt is not a user choice")
        check(!popupResultMessage(state: "appUpdates", exitCode: code).contains("failed"), "response \(code) has a readable message")
        check(popupResultMessage(state: "softNudge", exitCode: code).contains("failed"), "response \(code) from another prompt is reported as a failure")
    }
    for code: Int32 in [11, 12, 98, 100, -1] {
        let bytes = (try? JSONEncoder().encode(PopupResultReceipt(version: 1, session: session, code: code))) ?? Data()
        check(PopupResultReceipt.decode(bytes, session: session) == nil, "receipt \(code) stays refused")
    }
    check(previewButtonTitle(state: "appUpdates", code: 8) == "Quit & update" && previewButtonTitle(state: "appUpdates", code: 9) == "In 5 minutes", "preview button titles name the new choices")

    // MARK: Wording
    check(AppUpdateWording.openApp("CodeRunner") == "CodeRunner is open — quit it and run this again (PUSH never force-quits apps)", "open-app CLI wording")
    check(AppUpdateWording.quitTitle("CodeRunner") == "CodeRunner needs to close to update", "single-app prompt title")
    check(AppUpdateWording.doneTitle("CodeRunner", "4.6") == "CodeRunner updated to 4.6" && AppUpdateWording.doneQuietDetail == "Ready next time you open it", "completion toast wording")
    check(AppUpdateWording.openLabel == "Open — quit to update", "open apps are labelled in the prompt")
    check(AppRunTally(updated: 1, deferred: 0, open: 1, failed: 0).line == "Summary: 1 updated · 0 deferred · 1 open · 0 failed", "end-of-run summary line")
    check(AppRunTally(updated: 0, deferred: 2, open: 0, failed: 1, current: 1).line.hasSuffix("· 1 already up to date"), "summary mentions apps that were already current")
    var tally = AppRunTally()
    let acme = AppCatalogEntry(id: "acme-widget", name: "Acme Widget", bundleID: "com.acme.widget", installPath: "/Applications/Acme Widget.app",
                               teamID: "ACME123456", verified: true, source: .init(type: .sparkle), packageType: .zip,
                               blockingProcesses: [], minimumOS: "13.0", sha256: nil, maxDownloadMB: nil, sparklePublicEDKey: nil, notes: nil, origin: nil)
    tally.add([.init(entry: acme, result: .updated(from: "1.0", to: "1.1")), .init(entry: acme, result: .open), .init(entry: acme, result: .failed),
               .init(entry: acme, result: .deferred), .init(entry: acme, result: .current)])
    check(tally == AppRunTally(updated: 1, deferred: 1, open: 1, failed: 1, current: 1), "outcomes are counted once each")

    // MARK: Still closed right before replacing (the user may reopen it after Quit & update)
    var reopenedEntry = acme
    reopenedEntry.blockingProcesses = ["logd"]   // always running on macOS and never our ancestor (pgrep skips its own ancestors, e.g. launchd)
    let reopenedInfo = InstalledAppInfo(url: URL(fileURLWithPath: "/Applications/Acme Widget.app"), name: "Acme Widget", bundleID: "com.acme.widget",
                                        version: .init(short: "1.0", build: nil), executable: "Acme Widget", sparkleFeed: nil, sparkleKey: nil, minimumOS: nil,
                                        owner: 0, group: 0, mode: 0o755, isAppStore: false)
    var refusedWhileOpen = false
    do { try AppPatchEngine.requireClosed(reopenedEntry, installed: reopenedInfo) } catch { refusedWhileOpen = true }
    check(refusedWhileOpen, "an app reopened during the download is not replaced")

    // MARK: Prompt payload
    let notice = AppUpdateNotice(id: "acme-sketch", name: "Acme Sketch", installed: "3.0", target: "3.1", deadline: "", open: true, bundleID: "com.acme.Sketch")
    let payload = (try? JSONEncoder().encode([notice]).base64EncodedString()) ?? ""
    check(AppUpdateNotice.decodePayload(payload)?.first?.isOpen == true, "the open flag and bundle ID travel to push-ui")
    let badBundle = AppUpdateNotice(id: "acme-sketch", name: "Acme Sketch", installed: "3.0", target: "3.1", deadline: "", open: true, bundleID: "com.acme sketch;x")
    let badPayload = (try? JSONEncoder().encode([badBundle]).base64EncodedString()) ?? ""
    check(AppUpdateNotice.decodePayload(badPayload) == nil, "a malformed bundle ID is refused")
    let legacy = Data("[{\"id\":\"acme-widget\",\"name\":\"Acme Widget\",\"installed\":\"1.0\",\"target\":\"1.1\",\"deadline\":\"\"}]".utf8).base64EncodedString()
    check(AppUpdateNotice.decodePayload(legacy)?.first?.isOpen == false, "payloads without the new fields still decode")
    check(AppPromptMode.from("quit") == .quit && AppPromptMode.from("doneQuiet") == .doneQuiet && AppPromptMode.from("install") == nil && AppPromptMode.from(nil) == nil,
          "only known prompt modes are accepted")

    // MARK: Report wording
    check(AppPatchStatus.latestUnknown.title == "Can't tell yet" && AppPatchStatus.latestUnknown.rawValue == "latest-unknown", "new status label and stable JSON name")
    check(!AppPatchStatus.latestUnknown.needsAttention, "an unknown latest version is not reported as an update")
    check(AppUpdateWording.latestUnknown == "Latest version unknown until download", "report wording for latest-download sources")
    let unknownItem = AppPatchReportItem(id: "acme-cloud", name: "Acme Cloud", bundleID: "com.acme.cloud", origin: .catalog, installedVersion: "6.3", latestVersion: nil, status: .latestUnknown)
    check(AppReportPrinter.latestColumn(unknownItem) == "unknown", "report shows Latest as unknown, not a dash")
    check(AppReportPrinter.summary([.latestUnknown: 2, .upToDate: 1]) == "1 up to date · 2 can't tell yet", "summary counts apps whose latest version is unknown")
    check(AppPatchState.isPending(.latestUnknown) && AppPatchState.isPending(.updateReady) && !AppPatchState.isPending(.reportOnly), "approved apps with an unknown latest version can still be offered")

    // MARK: Shared install paths
    func entry(_ id: String, _ bundle: String, path: String = "/Applications/Acme Chat.app") -> AppCatalogEntry {
        AppCatalogEntry(id: id, name: "Acme Chat", bundleID: bundle, installPath: path, teamID: "ACME123456", verified: false,
                        source: .init(type: .sparkle), packageType: .dmg, blockingProcesses: [], minimumOS: "14.0",
                        sha256: nil, maxDownloadMB: nil, sparklePublicEDKey: nil, notes: nil, origin: nil)
    }
    let shared = [entry("acme-chat", "com.acme.chat"), entry("acme-chat-code", "com.acme.code"), entry("acme-other", "com.acme.other", path: "/Applications/Acme Other.app")]
    check(AppPathSharing.shadowedIDs(shared, installedBundleID: { _ in "com.acme.code" }) == ["acme-chat"], "the entry whose bundle ID matches the installed app wins; the other is not installed, not a mismatch")
    check(AppPathSharing.shadowedIDs(shared, installedBundleID: { _ in "com.acme.chat" }) == ["acme-chat-code"], "the older bundle ID wins when that copy is installed")
    check(AppPathSharing.shadowedIDs(shared, installedBundleID: { _ in "com.evil.app" }) == ["acme-chat-code"], "with no match, only one entry reports the mismatch")
    check(AppPathSharing.shadowedIDs(shared, installedBundleID: { _ in nil }).isEmpty, "nothing installed: every entry reports not installed")
    check(AppPathSharing.shadowedIDs([shared[2]], installedBundleID: { _ in "com.evil.app" }).isEmpty, "an unshared path still reports its own mismatch")

    // MARK: Version lookups
    if let data = try? Data(contentsOf: fixtures.appendingPathComponent("edge-products.json")) {
        check(AppVersionFeeds.edge(data)?.short == "152.0.4191.53", "Edge: newest Stable MacOS release, ignoring Beta, Windows and malformed versions")
    } else { check(false, "edge fixture reads") }
    check(AppVersionFeeds.edge(Data("{\"Product\":\"Stable\"}".utf8)) == nil && AppVersionFeeds.edge(Data("[]".utf8)) == nil, "Edge: unexpected JSON gives no version")
    check(AppVersionFeeds.edge(Data(repeating: 32, count: AppVersionFeeds.maxBytes + 1)) == nil, "Edge: oversized documents are refused")
    if let data = try? Data(contentsOf: fixtures.appendingPathComponent("mau-acme-word.xml")) {
        check(AppVersionFeeds.microsoftAutoUpdate(data, osVersion: "15.1") == AppBundleVersion(short: "16.115.3", build: nil),
              "MAU: newest update this macOS can run, as the marketing version from its title")
        check(AppVersionFeeds.microsoftAutoUpdate(data, osVersion: "27.1")?.short == "16.116", "MAU: a newer macOS sees the newer update")
    } else { check(false, "MAU fixture reads") }
    check(AppVersionFeeds.microsoftAutoUpdate(Data("<plist><dict/></plist>".utf8), osVersion: "15.1") == nil, "MAU: unexpected XML gives no version")
    check(AppVersionFeeds.marketingVersion(fromTitle: "Acme Writer Update 16.89 (24091630)") == "16.89", "MAU title without a patch number")
    check(AppVersionFeeds.marketingVersion(fromTitle: "Acme Writer Update") == nil && AppVersionFeeds.marketingVersion(fromTitle: "16.1 (x)") == nil, "MAU titles without a version are refused")
    check(AppVersionFeedFormat.edgeProducts.legacyID == nil && AppVersionFeedFormat.chromeVersionHistory.legacyID == "chrome", "new formats do not reuse the legacy parser")
    check([AppVersionFeedFormat.microsoftAutoUpdateVersion, .githubReleaseTag, .downloadRedirect].allSatisfy { $0.legacyID == nil }, "the newest formats have no legacy parser either")

    // MAU manifest whose Update Version is the app's own version (new Teams style).
    if let data = try? Data(contentsOf: fixtures.appendingPathComponent("mau-acme-chat.xml")) {
        check(AppVersionFeeds.microsoftAutoUpdateVersion(data, osVersion: "15.1") == AppBundleVersion(short: "26334.2006.5488.1498", build: nil),
              "MAU Update Version: newest update this macOS can run; deltas agree, malformed versions are ignored")
        check(AppVersionFeeds.microsoftAutoUpdateVersion(data, osVersion: "27.1")?.short == "26340.100.1.1", "MAU Update Version: a newer macOS sees the newer update")
        check(AppVersionFeeds.microsoftAutoUpdate(data, osVersion: "15.1") == nil, "a title without a version is not read as a marketing version")
    } else { check(false, "MAU Update Version fixture reads") }
    check(AppVersionFeeds.microsoftAutoUpdateVersion(Data("<plist><dict/></plist>".utf8), osVersion: "15.1") == nil, "MAU Update Version: unexpected XML gives no version")
    check(AppVersionFeeds.microsoftAutoUpdateVersion(Data(repeating: 32, count: AppVersionFeeds.maxBytes + 1), osVersion: "15.1") == nil, "MAU Update Version: oversized documents are refused")

    // GitHub releases API tag.
    if let data = try? Data(contentsOf: fixtures.appendingPathComponent("github-release-tag.json")) {
        check(AppVersionFeeds.githubReleaseTag(data) == AppBundleVersion(short: "3.6.7", build: nil), "GitHub tag: release- prefix removed")
    } else { check(false, "GitHub tag fixture reads") }
    func tagJSON(_ tag: String, prerelease: Bool = false, draft: Bool = false) -> Data {
        let text = "{\"tag_name\":\"\(tag)\",\"prerelease\":\(prerelease),\"draft\":\(draft)}"
        return Data(text.utf8)
    }
    check(AppVersionFeeds.githubReleaseTag(tagJSON("v2.4.1"))?.short == "2.4.1" && AppVersionFeeds.githubReleaseTag(tagJSON("2.4"))?.short == "2.4", "GitHub tag: v prefix or a bare version")
    check(AppVersionFeeds.githubReleaseTag(tagJSON("release-3.6.8-beta1")) == nil, "GitHub tag: beta suffixes are refused")
    check(AppVersionFeeds.githubReleaseTag(tagJSON("release-3.6.8", prerelease: true)) == nil && AppVersionFeeds.githubReleaseTag(tagJSON("release-3.6.8", draft: true)) == nil,
          "GitHub tag: pre-releases and drafts are refused")
    check(AppVersionFeeds.githubReleaseTag(tagJSON("nightly")) == nil && AppVersionFeeds.githubReleaseTag(Data("[]".utf8)) == nil, "GitHub tag: unexpected tags or JSON give no version")

    // Version from the URL a "latest" download redirects to.
    let latest = "https://downloads.acme.example/client/latest/AcmeMeetIT.pkg"
    check(AppVersionFeeds.redirectVersion(finalURL: "https://cdn.acme.example/prod/6.3.1.45300/AcmeMeetIT.pkg", requested: latest) == AppBundleVersion(short: "6.3.1", build: "6.3.1.45300"),
          "redirect: a four-part version gives the marketing version and the full build")
    check(AppVersionFeeds.redirectVersion(finalURL: "https://cdn.acme.example/releases/2.10.4/Acme.zip", requested: latest) == AppBundleVersion(short: "2.10.4", build: nil),
          "redirect: a three-part version is the marketing version")
    check(AppVersionFeeds.redirectVersion(finalURL: latest, requested: latest) == nil, "redirect: no redirect means no version")
    check(AppVersionFeeds.redirectVersion(finalURL: "http://cdn.acme.example/prod/6.3.1.45300/AcmeMeetIT.pkg", requested: latest) == nil, "redirect: HTTP targets are refused")
    check(AppVersionFeeds.redirectVersion(finalURL: "https://cdn.acme.example/1.2.3/4.5.6/AcmeMeetIT.pkg", requested: latest) == nil, "redirect: two different versions are ambiguous")
    check(AppVersionFeeds.redirectVersion(finalURL: "https://cdn.acme.example/prod/6.3.1-beta/AcmeMeetIT.pkg", requested: latest) == nil
          && AppVersionFeeds.redirectVersion(finalURL: "https://cdn.acme.example/prod/AcmeMeetIT-6.3.1.pkg", requested: latest) == nil,
          "redirect: only a whole path component that is a plain version counts")
    check(AppVersionFeeds.isPlainVersion("1.2.3", parts: 3...4) && !AppVersionFeeds.isPlainVersion("1..3", parts: 3...4) && !AppVersionFeeds.isPlainVersion("1.2", parts: 3...4)
          && !AppVersionFeeds.isPlainVersion("1.2.3.", parts: 2...4) && !AppVersionFeeds.isPlainVersion("\u{0661}.2.3", parts: 3...4), "plain versions are ASCII digits and dots only")

    // A lookup the vendor's download does not serve yet.
    let day: TimeInterval = 86400, six: TimeInterval = 6 * 3600
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let memory = AppServedMemory(lookedUp: "16.116", served: "16.115.3", fingerprint: "https://cdn.acme.example/writer.pkg|\"abc\"||1024", checkedAt: t0)
    check(AppNotNewerPolicy.decide(target: "16.116", memory: memory, now: t0.addingTimeInterval(3600), ttl: six) == .hold, "not newer: the same lookup is not offered again within the check interval")
    check(AppNotNewerPolicy.decide(target: "16.116.0", memory: memory, now: t0.addingTimeInterval(3600), ttl: six) == .hold, "not newer: an equal version spelled differently is the same lookup")
    check(AppNotNewerPolicy.decide(target: "16.117", memory: memory, now: t0.addingTimeInterval(3600), ttl: six) == .offer, "not newer: a new lookup is offered at once")
    check(AppNotNewerPolicy.decide(target: "16.116", memory: nil, now: t0, ttl: six) == .offer && AppNotNewerPolicy.decide(target: "", memory: memory, now: t0, ttl: six) == .offer,
          "not newer: no memory or no looked-up version means offer as before")
    check(AppNotNewerPolicy.decide(target: "16.116", memory: memory, now: t0.addingTimeInterval(six + 60), ttl: six) == .recheckDownload, "not newer: the download is re-checked after the check interval")
    check(AppNotNewerPolicy.decide(target: "16.116", memory: memory, now: t0.addingTimeInterval(-day), ttl: six) == .recheckDownload, "not newer: a memory from the future (clock change) does not hold forever")
    check(AppNotNewerPolicy.downloadUnchanged(memory, currentFingerprint: memory.fingerprint), "not newer: same download fingerprint keeps holding")
    check(!AppNotNewerPolicy.downloadUnchanged(memory, currentFingerprint: "https://cdn.acme.example/writer.pkg|\"def\"||2048"), "not newer: a changed download is offered")
    check(!AppNotNewerPolicy.downloadUnchanged(memory, currentFingerprint: nil), "not newer: an unknown fingerprint is offered (at most once per interval)")
    var blind = memory; blind.fingerprint = nil
    check(!AppNotNewerPolicy.downloadUnchanged(blind, currentFingerprint: memory.fingerprint), "not newer: no remembered fingerprint cannot prove the download is unchanged")
    check(AppNotNewerPolicy.detail(memory).contains("16.116") && AppNotNewerPolicy.detail(memory).contains("16.115.3"), "not newer: the detail names both versions")
    if let encoded = try? JSONEncoder().encode(memory) {
        check((try? JSONDecoder().decode(AppServedMemory.self, from: encoded)) == memory, "not newer: the memory round-trips through the state file")
    } else { check(false, "not newer memory encodes") }
    let githubFeed = "{\"schemaVersion\":1,\"catalogVersion\":\"t\",\"entries\":[{\"id\":\"acme-desktop\",\"name\":\"Acme Desktop\",\"bundleID\":\"com.acme.desktop\",\"installPath\":\"/Applications/Acme Desktop.app\",\"teamID\":\"ACME123456\",\"verified\":true,\"source\":{\"type\":\"latestRedirect\",\"url\":\"https://downloads.acme.example/desktop\",\"versionFeed\":\"https://downloads.acme.example/releases/latest\",\"versionFeedFormat\":\"githubReleaseTag\"},\"packageType\":\"zip\",\"blockingProcesses\":[],\"minimumOS\":\"13.0\"}]}"
    let offGitHub = try? AppCatalog.decode(Data(githubFeed.utf8))
    check(offGitHub.map { !AppCatalogValidator.problems($0).isEmpty } == true, "githubReleaseTag lookups must use api.github.com/repos/<owner>/<repo>/releases/latest")
    let feedEntry = "{\"schemaVersion\":1,\"catalogVersion\":\"t\",\"entries\":[{\"id\":\"acme-office\",\"name\":\"Acme Office\",\"bundleID\":\"com.acme.office\",\"installPath\":\"/Applications/Acme Office.app\",\"teamID\":\"ACME123456\",\"verified\":true,\"source\":{\"type\":\"latestRedirect\",\"url\":\"https://downloads.acme.example/office\",\"versionFeed\":\"http://downloads.acme.example/feed.xml\",\"versionFeedFormat\":\"microsoftAutoUpdate\"},\"packageType\":\"pkg\",\"blockingProcesses\":[],\"minimumOS\":\"13.0\"}]}"
    let insecure = try? AppCatalog.decode(Data(feedEntry.utf8))
    check(insecure.map { !AppCatalogValidator.problems($0).isEmpty } == true, "version lookups must be HTTPS")

    // MARK: Shipped catalog
    if let data = try? Data(contentsOf: URL(fileURLWithPath: "Packaging/resources/app-catalog.json")), let shipped = try? AppCatalog.decode(data) {
        let byID = Dictionary(uniqueKeysWithValues: shipped.entries.map { ($0.id, $0) })
        check(byID["cursor"]?.verified == true, "Cursor's Team ID is verified")
        let codex = byID["openai-codex"]
        check(codex?.bundleID == "com.openai.codex" && codex?.teamID == "2DC432GLL2" && codex?.installPath == "/Applications/ChatGPT.app" && codex?.verified == false,
              "the Codex desktop app entry shares ChatGPT.app and stays unverified")
        check(codex?.installPath == byID["chatgpt"]?.installPath && codex?.bundleID != byID["chatgpt"]?.bundleID, "ChatGPT and Codex entries share a path with different bundle IDs")
        check(byID["microsoft-edge"]?.source.versionFeedFormat == .edgeProducts && byID["microsoft-edge"]?.source.versionFeed == "https://edgeupdates.microsoft.com/api/products", "Edge uses Microsoft's release API")
        for id in ["microsoft-word", "microsoft-excel", "microsoft-powerpoint", "microsoft-outlook", "microsoft-onenote"] {
            let feed = byID[id]?.source.versionFeed ?? ""
            check(byID[id]?.source.versionFeedFormat == .microsoftAutoUpdate && feed.hasPrefix("https://officecdnmac.microsoft.com/pr/C1297A47-86C4-4C1F-97FA-950631F94777/MacAutoupdate/0409"), id + " uses the MAU production channel")
        }
        check(byID["microsoft-teams"]?.source.versionFeedFormat == .microsoftAutoUpdateVersion
              && byID["microsoft-teams"]?.source.versionFeed == "https://officecdnmac.microsoft.com/pr/C1297A47-86C4-4C1F-97FA-950631F94777/MacAutoupdate/0409TEAMS21.xml",
              "new Teams uses the MAU production channel (TEAMS21)")
        check(byID["github-desktop"]?.source.versionFeedFormat == .githubReleaseTag
              && byID["github-desktop"]?.source.versionFeed == "https://api.github.com/repos/desktop/desktop/releases/latest", "GitHub Desktop uses GitHub's releases API")
        check(byID["zoom"]?.source.versionFeedFormat == .downloadRedirect && byID["zoom"]?.source.versionFeed == byID["zoom"]?.source.url,
              "Zoom reads the version from its own latest-download redirect")
        check(byID["microsoft-onedrive"]?.source.versionFeed == nil, "OneDrive has no unconfirmed version lookup")
    } else { check(false, "shipped catalog decodes for prompt checks") }
}
