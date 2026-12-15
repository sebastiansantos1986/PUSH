// PUSH — Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// `push-cli apps …`: checks, reminders, updates and reporting for third-party
// apps, using PUSH's own engine (AppInstaller.swift). No third-party tool runs.
import Foundation
import Darwin

struct ManagedAppRecord: Codable {
    var installed = ""
    var target = ""
    var firstSeen: Date?
    var deadline: Date?
    var retryAfter: Date?
    var checked: Date?
    var result = "Not checked"
    // App-patching engine. Optional so state files from earlier releases still decode.
    var status: AppPatchStatus?
    var detail: String?
    var lastAttempt: Date?
    var lastSuccess: Date?
    var lastError: String?
    var latestCheckedAt: Date?
    /// Latest-file fingerprint seen for sources without a version feed, and the one
    /// whose download was last compared or installed.
    var sourceFingerprint: String?
    var comparedFingerprint: String?
    var comparedAt: Date?
    /// A looked-up version whose download was not newer (see AppNotNewerPolicy).
    var notNewer: AppServedMemory?
}
struct ManagedAppsState: Codable {
    var apps: [String:ManagedAppRecord] = [:]
    var nextToast: Date = .distantPast
}

/// An installed, eligible app with a newer release.
struct PendingAppUpdate {
    let entry: AppCatalogEntry
    let running: [String]
}

/// What happened to one app in an update run.
enum AppUpdateResult: Equatable {
    case updated(from: String, to: String)
    case current      // the download was not newer: nothing changed
    case open         // the app is open; PUSH never force-quits apps
    case failed
    case deferred     // policy changed, retry delay, or the app could not be read
}
struct AppUpdateOutcome {
    let entry: AppCatalogEntry
    let result: AppUpdateResult
}
/// The user's answer to an app prompt, and the progress writer push-ui follows
/// when its window stayed open to show the update.
struct AppPromptAnswer {
    let code: Int32
    let progress: AppProgressWriter?
}
extension AppRunTally {
    mutating func add(_ outcomes: [AppUpdateOutcome]) {
        for outcome in outcomes {
            switch outcome.result {
            case .updated: updated += 1
            case .current: current += 1
            case .open: open += 1
            case .failed: failed += 1
            case .deferred: deferred += 1
            }
        }
    }
}

enum AppPatchState {
    static func mark(_ record: inout ManagedAppRecord, _ status: AppPatchStatus, _ detail: String?) {
        record.status = status
        record.detail = detail
        record.result = status.title + (detail.map { " — " + $0 } ?? "")
    }
    static func displayVersion(_ version: AppBundleVersion) -> String { version.short ?? version.build ?? "" }
    static func sameVersion(_ a: String, _ b: String) -> Bool {
        guard let x = AppVersion(a), let y = AppVersion(b) else { return false }
        return x == y
    }
    static func blockers(_ entry: AppCatalogEntry, executable: String?) -> [String] {
        if !entry.blockingProcesses.isEmpty { return entry.blockingProcesses }
        return [executable].compactMap { $0 }.filter(AppCatalogValidator.isValidProcessName)
    }
    /// "all" approves every verified catalog entry; otherwise a comma list of ids.
    /// Ids written by earlier PUSH Admin builds ("chrome") map to catalog ids.
    static func approvedIDs(_ config: CLIConfig, _ entries: [AppCatalogEntry]) -> Set<String> {
        let ids = AppUpdatePolicy.ids(config.apps.approved)
        if ids.contains("all") { return Set(entries.filter { !$0.isDiscovered && $0.verified }.map(\.id)) }
        return Set(ids.map(AppUpdatePolicy.canonicalAppID))
    }
    static func reportItems(_ entries: [AppCatalogEntry], _ state: ManagedAppsState) -> [AppPatchReportItem] {
        entries.map { (entry: AppCatalogEntry) -> AppPatchReportItem in
            let record = state.apps[entry.id] ?? ManagedAppRecord()
            return AppPatchReportItem(id: entry.id, name: entry.name, bundleID: entry.bundleID, origin: entry.origin ?? .catalog,
                                      installedVersion: record.installed.isEmpty ? nil : record.installed,
                                      latestVersion: record.target.isEmpty ? nil : record.target,
                                      status: record.status ?? .skipped, lastAttempt: record.lastAttempt, lastSuccess: record.lastSuccess,
                                      error: record.lastError, detail: record.detail, teamID: entry.teamID)
        }
    }
    /// Statuses of an approved app that still has an update to offer.
    static func isPending(_ status: AppPatchStatus?) -> Bool {
        status == .updateReady || status == .failed || status == .latestUnknown
    }
    /// Prompt rows for `apps`; an app whose installed version cannot be shown is left out
    /// (and therefore never updated by that prompt).
    static func notices(_ apps: [PendingAppUpdate], state: ManagedAppsState) -> [AppUpdateNotice] {
        apps.compactMap { app -> AppUpdateNotice? in
            guard let record = state.apps[app.entry.id], AppVersion(record.installed) != nil else { return nil }
            return AppUpdateNotice(id:app.entry.id, name:app.entry.name, installed:record.installed,
                                   target:AppVersion(record.target) != nil ? record.target : "latest",
                                   deadline:record.deadline.map { ISO8601DateFormatter().string(from:$0) } ?? "",
                                   open:!app.running.isEmpty, bundleID:app.entry.bundleID)
        }
    }
    /// Shows the app-updates window to the logged-in user and waits for the answer:
    /// the receipt, not the window closing. After Update / Quit & update push-ui keeps
    /// the same window open as a progress view; `progress` is then the writer it
    /// follows (nil when push-ui did not confirm it, e.g. an older push-ui).
    static func showPrompt(_ notices: [AppUpdateNotice], mode: AppPromptMode) -> AppPromptAnswer {
        guard !notices.isEmpty, notices.count <= AppUpdatePromptPolicy.maxPerPrompt,
              let payload = try? JSONEncoder().encode(notices).base64EncodedString() else { return AppPromptAnswer(code: 99, progress: nil) }
        var command = shellArgument(resolveUIBinary()) + " --state appUpdates --apps-mode " + mode.rawValue + " --config " + shellArgument(resolvedConfigPath ?? "") + " --apps-payload " + shellArgument(payload)
        let writer = AppProgressWriter(rows: AppProgressWriter.initialRows(notices, mode: mode))
        if let writer { command += " --progress-session " + writer.session }
        else { cliLog("[Apps] The progress folder could not be prepared; the prompt closes after the choice and a toast follows") }
        var followed = false
        let code = runUIBlocking(command, onReceipt: { receipt in
            followed = AppProgressHandoff.windowShowsResult(receipt: receipt, session: writer?.session)
        })
        guard followed, let writer else { writer?.discard(); return AppPromptAnswer(code: code, progress: nil) }
        writer.begin()
        cliLog("[Apps] The prompt stays open and shows progress (session " + writer.session + ")")
        return AppPromptAnswer(code: code, progress: writer)
    }
    /// Unknown process state counts as open.
    static func isOpen(_ entry: AppCatalogEntry) -> Bool {
        let installed = try? AppBundleInspector.read(URL(fileURLWithPath:entry.installPath))
        let names = blockers(entry, executable:installed?.executable)
        return !(AppBundleInspector.running(names) ?? names).isEmpty
    }
    /// Reopens an app PUSH asked to quit, in the logged-in user's session (no shell).
    @discardableResult
    static func reopenForUser(_ entry: AppCatalogEntry) -> Bool {
        guard let user = consoleUser(), AppCatalogValidator.isValidInstallPath(entry.installPath) else { return false }
        let result = runTool("/bin/launchctl", ["asuser", String(user.uid), "/usr/bin/sudo", "-n", "-u", user.name, "--", "/usr/bin/open", entry.installPath], timeout:30)
        if result.status == 0 { cliPrint("Reopened " + entry.name + " for the user."); return true }
        cliWarning("Could not reopen " + entry.name + "; the user can open it from Applications.")
        return false
    }
    static func writeReport(_ entries: [AppCatalogEntry], _ state: ManagedAppsState, catalogVersion: String) {
        let report = AppPatchReport(generatedAt: Date(), catalogVersion: catalogVersion, apps: reportItems(entries, state))
        do { try writeProtectedFile(AppPatchReport.encoder.encode(report), to: AppPatchPaths.report) }
        catch { cliWarning("App report could not be written: " + error.localizedDescription) }
    }
}

struct AppUpdatesCommand {
    let args: [String]
    static let usage = "Usage: push-cli apps status|report [--json]|check|discover|catalog [list|validate|teams]|notify|preview [prompt|quit|progress [--stalled]|done|doneQuiet]|update <id|all> [--no-prompt] [--dry-run] [--force]"
    private var file: String { managedBase + "/apps-state.json" }
    /// `apps update <id|all>`: the first word after "update" that is not a flag.
    private var updateTarget: String? {
        args.dropFirst().first(where: { !$0.hasPrefix("-") }).map(AppUpdatePolicy.canonicalAppID)
    }
    private func load() throws -> ManagedAppsState {
        guard FileManager.default.fileExists(atPath:file) else { return .init() }
        return try JSONDecoder().decode(ManagedAppsState.self,from:Data(contentsOf:URL(fileURLWithPath:file)))
    }
    private func save(_ state: ManagedAppsState) throws {
        try JSONEncoder().encode(state).write(to:URL(fileURLWithPath:file),options:.atomic)
    }

    func run() {
        let action = args.first ?? "status"
        switch action {
        case "preview":
            let mode = args.dropFirst().first ?? "prompt"
            guard AppPromptMode.from(mode) != nil else { cliError(Self.usage); return }
            // progress: a simulated run on fake timings; nothing is downloaded or installed.
            let simulate = mode == AppPromptMode.progress.rawValue && args.contains("--stalled") ? ["--apps-simulate","stalled"] : []
            PopupCommand(args:["appUpdates","--apps-mode",mode] + simulate).run(); return
        case "report": AppReportPrinter.run(json:args.contains("--json")); return
        case "catalog": AppCatalogCommand(args:Array(args.dropFirst())).run(); return
        default: break
        }
        guard ["status","check","discover","notify","update","scheduled"].contains(action) else { cliError(Self.usage); return }
        guard let config = try? loadConfig() else { cliError("Cannot load app update policy."); return }
        if action == "status" { status(config); return }
        if action == "scheduled" && !config.apps.enabled { return }
        if args.contains("--dry-run") || config.debug.dryRun {
            cliPrint("Dry run: would evaluate app updates. No vendor query, popup, download, or installation."); return
        }
        guard getuid() == 0 else { cliError("Use sudo for app discovery and update actions."); return }
        let audit = RuntimeHealthScope(module:"apps",scheduled:action == "scheduled" && args.contains("--from-daemon"))
        defer { audit.finish() }
        let catalog = AppCatalogStore.load()
        for problem in catalog.problems { cliWarning(problem) }

        if action == "discover" {
            let found = config.apps.discoverSparkle ? AppDiscovery.refresh(catalog:catalog.entries) : []
            cliSection("Apps discovered outside the catalog")
            if !config.apps.discoverSparkle { cliPrint("Discovery is off (apps.discoverSparkle: false).") }
            else if found.isEmpty { cliPrint("No signed Sparkle apps outside the catalog were found.") }
            for entry in found {
                cliInfo(entry.name + ":", entry.bundleID + " · Team " + entry.teamID + (entry.sparklePublicEDKey == nil ? " · no EdDSA key" : " · EdDSA key"))
            }
            cliPrint(config.apps.autoPatchDiscovered ? "Discovered apps may be patched (apps.autoPatchDiscovered: true)." : "Discovered apps are report only. Set apps.autoPatchDiscovered: true to patch them.")
            return
        }

        let approved = AppPatchState.approvedIDs(config, catalog.entries)
        guard (1...365).contains(config.apps.graceDays), approved.allSatisfy({ id in
            let value = config.apps.deadlineOverride(for:id)
            return value.isEmpty || ISO8601DateFormatter().date(from:value) != nil
        }) else { cliError("App grace days or deadline override is invalid."); return }
        guard action == "check" || config.apps.enabled else { cliPrint("App management is paused. Enable apps.enabled before update or notification actions."); return }
        guard installationIsActive() == false else { cliPrint("An installer is active; app work will retry later."); return }
        guard let osState = try? loadStateForAction(), !osState.installStarted else { cliPrint("macOS installation is pending or state is unreadable; app work deferred."); return }
        try? FileManager.default.createDirectory(atPath:managedBase,withIntermediateDirectories:true)
        let lock = open(managedBase + "/apps.lock",O_CREAT|O_RDWR|O_NOFOLLOW,0o600)
        guard lock >= 0 else { cliError("Cannot prepare app update lock."); return }
        defer { close(lock) }
        guard flock(lock,LOCK_EX|LOCK_NB) == 0 else { cliPrint("Another app check is running."); return }
        defer { flock(lock,LOCK_UN) }

        // Discovery is local only. Scheduled runs reuse the saved scan for a day.
        var discovered: [AppCatalogEntry] = []
        if config.apps.discoverSparkle {
            let age = (try? FileManager.default.attributesOfItem(atPath:AppPatchPaths.discovered))?[.modificationDate] as? Date
            if action == "scheduled", let age, Date().timeIntervalSince(age) < 86400 { discovered = DiscoveredAppStore.load() }
            else { AppDiscovery.refresh(catalog:catalog.entries); discovered = DiscoveredAppStore.load() }
        }
        let entries = catalog.entries + discovered.filter { found in !catalog.entries.contains { $0.bundleID.lowercased() == found.bundleID.lowercased() } }

        do {
            var state = try load()
            var pending: [PendingAppUpdate] = []
            let forceLookup = action != "scheduled"
            // Entries that share an install path: only the one matching the installed bundle ID applies.
            let shadowed = AppPathSharing.shadowedIDs(entries) { path in (try? AppBundleInspector.read(URL(fileURLWithPath:path)))?.bundleID }
            for entry in entries {
                var record = state.apps[entry.id] ?? .init()
                if shadowed.contains(entry.id) {
                    record.checked = Date(); record.installed = ""
                    AppPatchState.mark(&record, .notInstalled, "The app at " + entry.installPath + " matches another catalog entry")
                    state.apps[entry.id] = record
                    continue
                }
                if let found = evaluate(entry, record:&record, config:config, approved:approved, forceLookup:forceLookup) { pending.append(found) }
                state.apps[entry.id] = record
                if record.status != .notInstalled { cliInfo(entry.name + ":", record.result) }
            }
            try save(state)
            AppPatchState.writeReport(entries, state, catalogVersion:catalog.version)
            if action == "check" { cliPrint("App check complete. No app was downloaded or installed. See: push-cli apps report"); return }

            if action == "update" {
                guard let target = updateTarget, target == "all" || pending.contains(where: { $0.entry.id == target }) || approved.contains(target) else {
                    cliError("Specify an approved app ID or all. Unapproved or report-only apps cannot be updated."); return
                }
            }
            let withinHours = AutoCheckCommand(args:[]).isWithinAlertWindow(config:config)
            let force = args.contains("--force") || action != "scheduled"
            guard force || withinHours else { cliPrint("App discovery saved; waiting for working hours."); return }
            if !force && config.schedule.skipDuringMeetings && AutoCheckCommand(args:[]).isUserInMeeting() { RuntimeHealthScope.note("Meeting or screen sharing detected; app reminders are waiting"); return }
            if action == "update" {
                let target = updateTarget ?? ""
                manualUpdate(pending.filter { target == "all" || $0.entry.id == target }, entries:entries, catalogVersion:catalog.version, state:&state)
            } else if action == "scheduled" && config.apps.autoUpdateClosed {
                // Quiet closed-app updates (administrator opt-in), each followed by a toast.
                let outcomes = update(pending.filter { $0.running.isEmpty }, entries:entries, catalogVersion:catalog.version, state:&state, automatically:true)
                showDoneToast(outcomes, quiet:true)
            }
            if action == "notify" || (action == "scheduled" && config.apps.notifyHourly && AppUpdatePolicy.toastDue(state.nextToast)) {
                let remaining = pending.filter { AppPatchState.isPending(state.apps[$0.entry.id]?.status) }
                if !remaining.isEmpty && userIsLoggedIn() {
                    // One reminder at a time: the grouped prompt shows at most three apps,
                    // or the single-app prompt when the only pending app is open.
                    let ordered = remaining.sorted { (state.apps[$0.entry.id]?.deadline ?? .distantFuture) < (state.apps[$1.entry.id]?.deadline ?? .distantFuture) }
                    let plan = AppUpdatePromptPolicy.plan(ordered.map { AppPromptCandidate(id:$0.entry.id, open:!$0.running.isEmpty) }, noPrompt:false, userLoggedIn:true, manual:false)
                    var tally = AppRunTally()
                    state.nextToast = Date().addingTimeInterval(3600)
                    try save(state)
                    switch plan {
                    case .quitPrompt(let id):
                        if let app = ordered.first(where: { $0.entry.id == id }) {
                            quitFlow(app, manual:false, entries:entries, catalogVersion:catalog.version, state:&state, tally:&tally)
                        }
                    case .grouped(let batches):
                        let shown = (batches.first ?? []).compactMap { id in ordered.first { $0.entry.id == id } }
                        if !promptGroup(shown, entries:entries, catalogVersion:catalog.version, state:&state, tally:&tally) {
                            cliPrint("App updates deferred; next reminder in one hour.")
                        }
                    default: break
                    }
                }
            }
            let unresolved = pending.filter { AppPatchState.isPending(state.apps[$0.entry.id]?.status) }
            if unresolved.isEmpty { RuntimeHealthScope.note("App checks finished; no pending updates in saved results") }
            else if action == "scheduled", config.apps.notifyHourly, state.nextToast > Date() { RuntimeHealthScope.note("Waiting for the next app reminder") }
            else if action == "scheduled", !config.apps.notifyHourly { RuntimeHealthScope.note("Hourly app reminders are disabled; pending updates require an explicit request or closed-app update policy") }
            try save(state)
            AppPatchState.writeReport(entries, state, catalogVersion:catalog.version)
        } catch { cliError("App state could not be read or saved: " + error.localizedDescription) }
    }

    // MARK: Asking the user first

    /// `push-cli apps update <id|all>`: a logged-in user sees the app-updates prompt
    /// listing exactly the apps about to update, and nothing is installed unless they
    /// choose to update. `--no-prompt` is an explicit, logged administrator choice.
    private func manualUpdate(_ selected: [PendingAppUpdate], entries: [AppCatalogEntry], catalogVersion: String, state: inout ManagedAppsState) {
        var tally = AppRunTally()
        let candidates = selected.map { AppPromptCandidate(id:$0.entry.id, open:!$0.running.isEmpty) }
        let plan = AppUpdatePromptPolicy.plan(candidates, noPrompt:args.contains("--no-prompt"), userLoggedIn:consoleUser() != nil, manual:true)
        switch plan {
        case .nothingToDo:
            cliPrint("No approved installed apps need an update.")
        case .silentNoPrompt, .silentNoUser:
            if plan == .silentNoPrompt { cliWarning(AppUpdateWording.noPrompt) } else { cliPrint(AppUpdateWording.noUser) }
            let outcomes = update(selected, entries:entries, catalogVersion:catalogVersion, state:&state)
            tally.add(outcomes)
            showDoneToast(outcomes, quiet:false)
        case .openOnly(let ids):
            for app in selected where ids.contains(app.entry.id) {
                cliPrint(AppUpdateWording.openApp(app.entry.name))
                tally.open += 1
            }
        case .quitPrompt(let id):
            if let app = selected.first(where: { $0.entry.id == id }) {
                quitFlow(app, manual:true, entries:entries, catalogVersion:catalogVersion, state:&state, tally:&tally)
            }
        case .grouped(let batches):
            var asking = true
            for batch in batches {
                let shown = batch.compactMap { id in selected.first { $0.entry.id == id } }
                if !asking { tally.deferred += shown.count; continue }
                asking = promptGroup(shown, entries:entries, catalogVersion:catalogVersion, state:&state, tally:&tally)
            }
            // Open apps that never fit in a prompt (a manual run never shows a prompt that can update nothing).
            let listed = Set(batches.flatMap { $0 })
            for app in selected where !listed.contains(app.entry.id) {
                cliPrint(AppUpdateWording.openApp(app.entry.name))
                tally.open += 1
            }
        }
        cliPrint(tally.line)
    }

    /// Shows the grouped prompt for `shown` (at most three apps; open ones are listed
    /// as "Open — quit to update") and updates the closed ones only after the user
    /// chooses to. Returns false when the user did not choose to update.
    @discardableResult
    private func promptGroup(_ shown: [PendingAppUpdate], entries: [AppCatalogEntry], catalogVersion: String, state: inout ManagedAppsState, tally: inout AppRunTally) -> Bool {
        let notices = AppPatchState.notices(shown, state:state)
        let listed = shown.filter { app in notices.contains { $0.id == app.entry.id } }
        for app in shown where !listed.contains(where: { $0.entry.id == app.entry.id }) {
            cliWarning(app.entry.name + ": its installed version could not be shown to the user; not updated.")
            tally.deferred += 1
        }
        guard !listed.isEmpty else { return false }
        cliPrint("Asking the logged-in user before updating: " + listed.map(\.entry.name).joined(separator:", "))
        let answer = AppPatchState.showPrompt(notices, mode:.prompt)
        let code = answer.code
        let response = AppUpdatePromptPolicy.response(code)
        let ids = AppUpdatePromptPolicy.approvedForInstall(response, shown:listed.map { AppPromptCandidate(id:$0.entry.id, open:!$0.running.isEmpty) })
        guard response == .update else {
            answer.progress?.discard()
            cliPrint(AppUpdateWording.deferred(popupResultMessage(state:"appUpdates", exitCode:code)))
            tally.deferred += listed.count
            return false
        }
        let title = AppUpdatePromptPolicy.primaryTitle(total:listed.count, open:listed.filter { !$0.running.isEmpty }.count) ?? "Update"
        cliPrint("The user chose " + title + ".")
        for app in listed where !app.running.isEmpty {
            cliPrint(AppUpdateWording.openApp(app.entry.name))
            answer.progress?.set(app.entry.id, .skippedOpen)
            tally.open += 1
        }
        let outcomes = update(listed.filter { ids.contains($0.entry.id) }, entries:entries, catalogVersion:catalogVersion, state:&state, progress:answer.progress)
        answer.progress?.finish()
        tally.add(outcomes)
        finishedToast(outcomes, progressWindowShown:answer.progress != nil)
        return true
    }

    /// The separate "updated" toast only when no progress window showed the result.
    private func finishedToast(_ outcomes: [AppUpdateOutcome], progressWindowShown: Bool) {
        if AppProgressHandoff.showDoneToast(progressWindowShown:progressWindowShown) { showDoneToast(outcomes, quiet:false) }
        else { cliLog("[Apps] The progress window showed the result; no separate toast") }
    }

    /// One pending app, and it is open: "<App> needs to close to update" with
    /// "In 5 minutes" / "Quit & update". push-ui asks the app to quit gracefully and
    /// waits up to 30 seconds; PUSH never force-quits. Manual runs wait here for
    /// "In 5 minutes" (at most three times); scheduled runs ask again at the next check.
    private func quitFlow(_ app: PendingAppUpdate, manual: Bool, entries: [AppCatalogEntry], catalogVersion: String, state: inout ManagedAppsState, tally: inout AppRunTally) {
        var snoozes = 0
        while true {
            guard var notice = AppPatchState.notices([app], state:state).first else {
                cliWarning(app.entry.name + ": its installed version could not be shown to the user; not updated.")
                tally.deferred += 1; return
            }
            notice.open = true
            cliPrint("Asking the logged-in user to quit " + app.entry.name + " so it can update.")
            let answer = AppPatchState.showPrompt([notice], mode:.quit)
            let code = answer.code
            let response = AppUpdatePromptPolicy.response(code)
            if response != .quitAndUpdate { answer.progress?.discard() }
            switch response {
            case .quitAndUpdate:
                cliPrint("The user chose Quit & update; " + app.entry.name + " quit.")
                let outcomes = update([PendingAppUpdate(entry:app.entry, running:[])], entries:entries, catalogVersion:catalogVersion, state:&state, progress:answer.progress)
                tally.add(outcomes)
                // PUSH closed it at the user's request, so it reopens it either way
                // (as the user, never as root), then the window shows the result.
                var reopened = false
                if !AppPatchState.isOpen(app.entry) { reopened = AppPatchState.reopenForUser(app.entry) }
                answer.progress?.finish(note: reopened ? app.entry.name + " is open again." : nil)
                finishedToast(outcomes, progressWindowShown:answer.progress != nil)
                return
            case .quitTimedOut:
                cliPrint(AppUpdateWording.quitTimedOut(app.entry.name))
                if var record = state.apps[app.entry.id] {
                    AppPatchState.mark(&record, .updateReady, "Deferred — " + app.entry.name + " did not quit within 30 seconds; PUSH never force-quits apps")
                    state.apps[app.entry.id] = record
                }
                tally.open += 1
                return
            case .remindSoon:
                let next = Date().addingTimeInterval(AppUpdatePromptPolicy.remindSoonSeconds)
                let clock = DateFormatter(); clock.timeStyle = .short; clock.dateStyle = .none
                if manual && snoozes < AppUpdatePromptPolicy.maxRemindSoon {
                    snoozes += 1
                    cliPrint("The user chose In 5 minutes. Asking again at " + clock.string(from:next) + " (Control-C stops this run; nothing is installed meanwhile).")
                    Thread.sleep(forTimeInterval:AppUpdatePromptPolicy.remindSoonSeconds)
                    if !AppPatchState.isOpen(app.entry) {
                        // The user quit it in the meantime: confirm once more before installing.
                        _ = promptGroup([PendingAppUpdate(entry:app.entry, running:[])], entries:entries, catalogVersion:catalogVersion, state:&state, tally:&tally)
                        return
                    }
                    continue
                }
                if manual {
                    cliPrint(AppUpdateWording.deferred("In 5 minutes chosen \(snoozes + 1) times"))
                } else {
                    state.nextToast = next
                    cliPrint("The user chose In 5 minutes; PUSH asks again at the first scheduled check after " + clock.string(from:next) + ".")
                }
                tally.deferred += 1
                return
            default:
                cliPrint(AppUpdateWording.deferred(popupResultMessage(state:"appUpdates", exitCode:code)))
                tally.deferred += 1
                return
            }
        }
    }

    /// A notification-style toast after updates finished ("Zoom updated to 6.4.0").
    /// Non-blocking; at most three apps per toast.
    private func showDoneToast(_ outcomes: [AppUpdateOutcome], quiet: Bool) {
        let done = outcomes.compactMap { outcome -> AppUpdateNotice? in
            guard case let .updated(from, to) = outcome.result, AppVersion(to) != nil else { return nil }
            return AppUpdateNotice(id:outcome.entry.id, name:outcome.entry.name, installed:AppVersion(from) != nil ? from : to, target:to, deadline:"", open:false, bundleID:outcome.entry.bundleID)
        }
        guard !done.isEmpty, consoleUser() != nil else { return }
        if done.count > AppUpdatePromptPolicy.maxPerPrompt { cliLog("[Apps] \(done.count) apps updated; the toast lists the first three") }
        guard let payload = try? JSONEncoder().encode(Array(done.prefix(AppUpdatePromptPolicy.maxPerPrompt))).base64EncodedString() else { return }
        let mode: AppPromptMode = quiet ? .doneQuiet : .done
        launchUIAsUser(shellArgument(resolveUIBinary()) + " --state appUpdates --apps-mode " + mode.rawValue + " --config " + shellArgument(resolvedConfigPath ?? "") + " --apps-payload " + shellArgument(payload))
    }

    private func status(_ config: CLIConfig) {
        cliSection("Application updates (PUSH app engine)")
        cliInfo("Enabled:",String(config.apps.enabled))
        cliInfo("Approved:",config.apps.approved.isEmpty ? "None" : config.apps.approved)
        cliInfo("Quiet closed-app updates:",String(config.apps.autoUpdateClosed) + (config.apps.autoUpdateClosed ? " (scheduled only; the user gets a toast after each update)" : " (users are asked before every update)"))
        cliInfo("Sparkle discovery:",String(config.apps.discoverSparkle))
        cliInfo("Patch discovered apps:",String(config.apps.autoPatchDiscovered))
        let catalog = AppCatalogStore.load()
        cliInfo("Catalog:",catalog.version + " · \(catalog.entries.count) entries · \(catalog.entries.filter(\.verified).count) verified")
        for problem in catalog.problems.prefix(10) { cliWarning(problem) }
        if let report = AppPatchReport.load(path:AppPatchPaths.report) {
            let counts = report.counts
            cliInfo("Last report:",ISO8601DateFormatter().string(from:report.generatedAt))
            cliInfo("Summary:",AppReportPrinter.summary(counts))
        } else { cliInfo("Last report:","None yet — run sudo push-cli apps check") }
    }

    /// Updates `record` for one entry and returns it when an update should be offered.
    private func evaluate(_ entry: AppCatalogEntry, record: inout ManagedAppRecord, config: CLIConfig, approved: Set<String>, forceLookup: Bool) -> PendingAppUpdate? {
        record.checked = Date()
        let url = URL(fileURLWithPath:entry.installPath)
        let installed: InstalledAppInfo
        do {
            guard let found = try AppBundleInspector.read(url) else {
                record.installed = ""; AppPatchState.mark(&record, .notInstalled, nil); return nil
            }
            installed = found
        } catch { AppPatchState.mark(&record, .skipped, error.localizedDescription); return nil }
        record.installed = AppPatchState.displayVersion(installed.version)
        if installed.isAppStore { AppPatchState.mark(&record, .skipped, AppPatchRefusal.appStoreCopy.localizedDescription); return nil }
        guard installed.bundleID == entry.bundleID else {
            AppPatchState.mark(&record, .skipped, AppPatchRefusal.bundleMismatch(expected:entry.bundleID, found:installed.bundleID).localizedDescription); return nil
        }
        if entry.bundleID == "org.mozilla.firefox" {
            guard let channel = try? String(contentsOf:url.appendingPathComponent("Contents/Resources/defaults/pref/channel-prefs.js"),encoding:.utf8), AppUpdatePolicy.firefoxReleaseChannel(channel) else {
                AppPatchState.mark(&record, .skipped, "Only the Firefox release channel is supported; ESR/custom channels are excluded."); return nil
            }
        }
        if let refusal = AppPatchGate.eligibility(entry, autoPatchDiscovered:config.apps.autoPatchDiscovered) {
            switch refusal {
            case .unverifiedEntry: AppPatchState.mark(&record, .skippedUnverified, refusal.localizedDescription); return nil
            case .discoveredNotEnabled: break  // still look up the latest version for the report
            default: AppPatchState.mark(&record, .skipped, refusal.localizedDescription); return nil
            }
        }
        let installedTeam = AppBundleInspector.teamID(url.path)
        guard AppPatchGate.teamIDsMatch(expected:entry.teamID, found:installedTeam) else {
            AppPatchState.mark(&record, .skipped, AppPatchRefusal.teamMismatch(expected:entry.teamID, found:installedTeam ?? "").localizedDescription); return nil
        }

        let ttl = TimeInterval(max(1, min(config.apps.latestCheckHours, 168)) * 3600)
        if forceLookup || (record.latestCheckedAt ?? .distantPast).addingTimeInterval(ttl) < Date() {
            do {
                let release = try AppReleaseResolver.resolve(entry, osVersion:currentMacOSVersion(), arm64:machineIsAppleSilicon(), installedFeed:installed.sparkleFeed)
                record.latestCheckedAt = Date()
                let latest = release.version.map(AppPatchState.displayVersion) ?? ""
                if !latest.isEmpty && !AppPatchState.sameVersion(record.target, latest) { record.firstSeen = Date() }
                record.target = latest
                record.sourceFingerprint = release.fingerprint
            } catch {
                AppPatchState.mark(&record, .skipped, "Could not check for updates: " + error.localizedDescription); return nil
            }
        }

        // The lookup named a version the vendor's download did not deliver last time:
        // do not offer it again until the lookup or the download changes.
        if let memory = record.notNewer {
            var hold = false
            var decision = AppNotNewerPolicy.decide(target:record.target, memory:memory, now:Date(), ttl:ttl)
            // A manual check looks at the download again (HEAD only) instead of waiting.
            if forceLookup && decision == .hold { decision = .recheckDownload }
            switch decision {
            case .offer: record.notNewer = nil
            case .hold: hold = true
            case .recheckDownload:
                let current = entry.source.downloadURL(arm64:machineIsAppleSilicon()).flatMap { AppNetwork.fingerprint($0) }
                if AppNotNewerPolicy.downloadUnchanged(memory, currentFingerprint:current) {
                    record.notNewer?.checkedAt = Date(); hold = true
                } else { record.notNewer = nil }
            }
            if hold && AppBundleVersion.isUpgrade(.init(short:record.target, build:nil), over:installed.version) {
                AppPatchState.mark(&record, .upToDate, AppNotNewerPolicy.detail(memory)); return nil
            }
        }

        let available: Bool
        if AppVersion(record.target) != nil {
            available = AppBundleVersion.isUpgrade(.init(short:record.target, build:nil), over:installed.version)
        } else if let seen = record.sourceFingerprint {
            available = seen != record.comparedFingerprint
        } else {
            // No version and no fingerprint: download-and-compare at most weekly.
            available = (record.comparedAt ?? .distantPast).addingTimeInterval(7 * 86400) < Date()
        }
        guard available else { AppPatchState.mark(&record, .upToDate, nil); return nil }
        if record.firstSeen == nil { record.firstSeen = Date() }
        record.deadline = AppUpdatePolicy.deadline(override:config.apps.deadlineOverride(for:entry.id), firstSeen:record.firstSeen ?? Date(), days:config.apps.graceDays)
        // Sources that only offer a "latest download" cannot say whether the app is current.
        let knownLatest = AppVersion(record.target) != nil
        let newer = knownLatest ? "Update to " + record.target + " available" : AppUpdateWording.latestUnknown
        if entry.isDiscovered && !config.apps.autoPatchDiscovered {
            AppPatchState.mark(&record, knownLatest ? .reportOnly : .latestUnknown, newer + "; discovered apps are report only"); return nil
        }
        if !entry.isDiscovered && !approved.contains(entry.id) {
            AppPatchState.mark(&record, knownLatest ? .reportOnly : .latestUnknown, newer + "; not approved in apps.approved"); return nil
        }
        let blockers = AppPatchState.blockers(entry, executable:installed.executable)
        // Unknown process state counts as open: never replace an app that may be running.
        let running = AppBundleInspector.running(blockers) ?? blockers
        if let retry = record.retryAfter, retry > Date(), let error = record.lastError {
            AppPatchState.mark(&record, .failed, error)
        } else {
            let openNote = running.isEmpty ? " — app is closed" : " — open; quit " + running.joined(separator:", ") + " to update"
            AppPatchState.mark(&record, knownLatest ? .updateReady : .latestUnknown, newer + (knownLatest ? "" : "; PUSH confirms the version when it downloads") + openNote)
        }
        return PendingAppUpdate(entry:entry, running:running)
    }

    /// Installs `apps` (already approved by the user, an explicit --no-prompt run, or
    /// quiet closed-app policy). Open apps are never touched.
    @discardableResult
    private func update(_ apps: [PendingAppUpdate], entries: [AppCatalogEntry], catalogVersion: String, state: inout ManagedAppsState, automatically: Bool = false, progress: AppProgressWriter? = nil) -> [AppUpdateOutcome] {
        let deferredAll = apps.map { AppUpdateOutcome(entry:$0.entry, result:.deferred) }
        guard !apps.isEmpty else { if !automatically { cliPrint("No approved installed apps need an update.") }; return [] }
        guard installationIsActive() == false, let os = try? loadStateForAction(), !os.installStarted else { cliPrint("Installation activity changed; app updates deferred."); return deferredAll }
        let lock = open(managedBase + "/install.lock",O_CREAT|O_RDWR|O_NOFOLLOW,0o600)
        guard lock >= 0 else { cliError("Cannot prepare installation lock."); return deferredAll }
        defer { close(lock) }
        guard flock(lock,LOCK_EX|LOCK_NB) == 0 else { cliPrint("Another installation owns the update lock."); return deferredAll }
        defer { flock(lock,LOCK_UN) }
        guard let lockedState = try? loadStateForAction(), !lockedState.installStarted else { cliPrint("macOS staging changed; app updates deferred."); return deferredAll }
        let osVersion = currentMacOSVersion(), arm64 = machineIsAppleSilicon()
        var outcomes: [AppUpdateOutcome] = []
        for app in apps {
            let entry = app.entry
            var record = state.apps[entry.id] ?? .init()
            var result: AppUpdateResult = .deferred
            defer {
                state.apps[entry.id] = record; try? save(state); outcomes.append(AppUpdateOutcome(entry:entry, result:result))
                progress?.record(entry.id, result:result, detail:record.lastError ?? record.detail)
            }
            // Live policy is re-read immediately before any download or change.
            guard let live = try? loadConfig(), !live.debug.dryRun, live.apps.enabled,
                  entry.isDiscovered ? live.apps.autoPatchDiscovered : AppPatchState.approvedIDs(live, entries).contains(entry.id),
                  !automatically || (live.apps.autoUpdateClosed && (record.retryAfter ?? .distantPast) <= Date()) else {
                record.detail = "Deferred — live policy changed or retry delay is active"; continue
            }
            if AppPatchGate.eligibility(entry, autoPatchDiscovered:live.apps.autoPatchDiscovered) != nil { continue }
            guard let installed = try? AppBundleInspector.read(URL(fileURLWithPath:entry.installPath)), installed.bundleID == entry.bundleID, !installed.isAppStore else { continue }
            let blockers = AppPatchState.blockers(entry, executable:installed.executable)
            guard let running = AppBundleInspector.running(blockers), running.isEmpty else {
                AppPatchState.mark(&record, .updateReady, "Deferred — " + entry.name + " is open; PUSH never force-quits apps")
                if !automatically { cliPrint(AppUpdateWording.openApp(entry.name)) }
                result = .open
                continue
            }
            let previous = AppPatchState.displayVersion(installed.version)
            let installedTeam = AppBundleInspector.teamID(installed.url.path)
            record.lastAttempt = Date()
            AppPatchState.mark(&record, .updating, nil)
            state.apps[entry.id] = record
            AppPatchState.writeReport(entries, state, catalogVersion:catalogVersion)
            RuntimeHealthScope.phase("updating","Updating closed app: " + entry.name)
            var release: ResolvedRelease?
            var servedBefore: String?
            do {
                progress?.set(entry.id, .downloading)
                let resolved = try AppReleaseResolver.resolve(entry, osVersion:osVersion, arm64:arm64, installedFeed:installed.sparkleFeed)
                release = resolved
                // Fingerprint the download before fetching it: a file the vendor swaps while a
                // large package downloads then reads as changed (offered again), never as unchanged.
                servedBefore = resolved.fingerprint ?? AppNetwork.fingerprint(resolved.url)
                var onStep: AppPatchProgress? = nil
                if let progress {
                    let id = entry.id
                    onStep = { step in progress.step(id, step) }
                }
                let new = try AppPatchEngine.update(entry:entry, installed:installed, installedTeam:installedTeam, release:resolved,
                                                    limits:AppPatchLimits.make(config:live.apps, entry:entry), osVersion:osVersion, progress:onStep)
                record.installed = AppPatchState.displayVersion(new)
                record.lastSuccess = Date(); record.retryAfter = nil; record.lastError = nil; record.firstSeen = nil; record.deadline = nil; record.notNewer = nil
                record.comparedFingerprint = resolved.fingerprint ?? record.sourceFingerprint; record.comparedAt = Date()
                if AppVersion(record.target) == nil || AppBundleVersion.isUpgrade(new, over:.init(short:record.target, build:nil)) { record.target = record.installed }
                AppPatchState.mark(&record, .upToDate, "Updated and publisher verified")
                result = .updated(from:previous, to:record.installed)
                cliSuccess(entry.name + " updated to " + new.display)
            } catch let refusal as AppPatchRefusal {
                if case .notNewer = refusal {
                    // Nothing changed: the "latest" download is not newer than what is installed.
                    record.comparedFingerprint = release?.fingerprint ?? record.sourceFingerprint; record.comparedAt = Date()
                    record.lastError = nil; record.retryAfter = nil
                    if AppVersion(record.target) == nil { record.target = record.installed }
                    AppPatchState.mark(&record, .upToDate, refusal.localizedDescription)
                    // Only a refusal of the downloaded file counts: when the update-time lookup itself was
                    // not newer, nothing was downloaded and the download may already serve the target.
                    let fromDownload = release.map { r in r.version.map { v in AppBundleVersion.isUpgrade(v, over:installed.version) } ?? true } ?? false
                    if case let .notNewer(candidate, _) = refusal, fromDownload, AppVersion(record.target) != nil,
                       AppBundleVersion.isUpgrade(.init(short:record.target, build:nil), over:installed.version) {
                        // The lookup is ahead of the download: remember both so PUSH stops re-offering it.
                        let memory = AppServedMemory(lookedUp:record.target, served:candidate, fingerprint:servedBefore, checkedAt:Date())
                        record.notNewer = memory
                        AppPatchState.mark(&record, .upToDate, AppNotNewerPolicy.detail(memory))
                    }
                    result = .current
                    cliInfo(entry.name + ":", refusal.localizedDescription)
                } else {
                    record.retryAfter = Date().addingTimeInterval(3600); record.lastError = refusal.localizedDescription
                    AppPatchState.mark(&record, .failed, refusal.localizedDescription)
                    result = .failed
                    cliError(entry.name + ": " + refusal.localizedDescription)
                }
            } catch {
                record.retryAfter = Date().addingTimeInterval(3600); record.lastError = error.localizedDescription
                AppPatchState.mark(&record, .failed, error.localizedDescription)
                result = .failed
                cliError(entry.name + ": " + error.localizedDescription)
            }
        }
        AppPatchState.writeReport(entries, state, catalogVersion:catalogVersion)
        return outcomes
    }
}

// MARK: - push-cli apps report

enum AppReportPrinter {
    static func summary(_ counts: [AppPatchStatus: Int]) -> String {
        let order: [AppPatchStatus] = [.upToDate, .updateReady, .latestUnknown, .updating, .failed, .skippedUnverified, .reportOnly, .skipped]
        let parts = order.compactMap { status -> String? in
            guard let count = counts[status], count > 0 else { return nil }
            return "\(count) " + status.title.lowercased()
        }
        return parts.isEmpty ? "No installed catalog apps" : parts.joined(separator:" · ")
    }

    /// "Latest" in the report: the known version, "unknown" when the source cannot tell.
    static func latestColumn(_ item: AppPatchReportItem) -> String {
        if let latest = item.latestVersion, !latest.isEmpty { return latest }
        return item.status == .latestUnknown ? "unknown" : "—"
    }

    static func column(_ text: String, _ width: Int) -> String {
        let clipped = text.count > width ? String(text.prefix(width - 1)) + "…" : text
        return clipped.padding(toLength:width, withPad:" ", startingAt:0)
    }

    static func run(json: Bool, path: String = AppPatchPaths.report) {
        guard let report = AppPatchReport.load(path:path) else {
            cliPrint("No app report yet. Run: sudo push-cli apps check"); return
        }
        if json {
            if let data = try? AppPatchReport.encoder.encode(report), let text = String(data:data, encoding:.utf8) { print(text) }
            return
        }
        let dates = DateFormatter(); dates.dateStyle = .medium; dates.timeStyle = .short
        let installed = report.installed
        print("\nApps on this Mac — report from " + dates.string(from:report.generatedAt) + " (catalog " + report.catalogVersion + ")")
        print("  " + summary(report.counts))
        print("")
        print("  " + column("App", 28) + column("Installed", 16) + column("Latest", 16) + column("Status", 20) + "Last update")
        print("  " + String(repeating:"─", count:96))
        for item in installed {
            let last = item.lastSuccess.map { dates.string(from:$0) } ?? "—"
            print("  " + column(item.name + (item.origin == .discovered ? " *" : ""), 28) + column(item.installedVersion ?? "—", 16)
                  + column(latestColumn(item), 16) + column(item.status.title, 20) + last)
        }
        if installed.contains(where: { $0.status == .latestUnknown }) {
            print("\n  Can't tell yet: " + AppUpdateWording.latestUnknown.lowercased() + ". These sources only offer a")
            print("  \"latest download\"; PUSH confirms the version when it downloads, before installing anything.")
        }
        let problems = installed.filter { $0.status == .failed || $0.status == .skipped || $0.status == .skippedUnverified }
        if !problems.isEmpty {
            print("\n  Details")
            for item in problems { print("  · " + item.name + ": " + (item.error ?? item.detail ?? item.status.title)) }
        }
        if installed.contains(where: { $0.origin == .discovered }) { print("\n  * Discovered from the app's own Sparkle feed (not in the catalog).") }
        print("\n  JSON for tools and the PUSH app: push-cli apps report --json  (" + path + ")")
    }
}

// MARK: - push-cli apps catalog

struct AppCatalogCommand {
    let args: [String]
    func run() {
        let action = args.first ?? "list"
        let catalog = AppCatalogStore.load()
        switch action {
        case "list":
            cliSection("App catalog " + catalog.version)
            for entry in catalog.entries {
                let source = entry.source.type == .unknown ? "no source yet" : entry.source.type.rawValue + " · " + entry.packageType.rawValue
                cliInfo(entry.id, entry.name + " · Team " + entry.teamID + " · " + source + (entry.verified ? "" : " · UNVERIFIED (report only)"))
            }
            for problem in catalog.problems { cliWarning(problem) }
        case "validate":
            if catalog.problems.isEmpty { cliSuccess("Catalog " + catalog.version + ": \(catalog.entries.count) entries are valid (\(catalog.entries.filter(\.verified).count) verified).") }
            else { for problem in catalog.problems { cliError(problem) } }
        case "teams":
            // Compares the catalog with apps installed on this Mac: a quick way to confirm
            // Team IDs before setting verified: true. Read-only.
            cliSection("Catalog Team IDs compared with installed apps")
            var checked = 0
            let shadowed = AppPathSharing.shadowedIDs(catalog.entries) { path in (try? AppBundleInspector.read(URL(fileURLWithPath:path)))?.bundleID }
            for entry in catalog.entries where !shadowed.contains(entry.id) {
                guard let app = try? AppBundleInspector.read(URL(fileURLWithPath:entry.installPath)) else { continue }
                checked += 1
                let team = AppBundleInspector.teamID(entry.installPath) ?? "none"
                let bundleOK = app.bundleID == entry.bundleID
                let verdict = team == entry.teamID && bundleOK ? "match" : "MISMATCH (installed " + team + ", " + app.bundleID + ")"
                cliInfo(entry.id, verdict + (entry.verified ? "" : " · unverified"))
            }
            if checked == 0 { cliPrint("No catalog apps are installed on this Mac.") }
        default:
            cliError("Usage: push-cli apps catalog list|validate|teams")
        }
    }
}
