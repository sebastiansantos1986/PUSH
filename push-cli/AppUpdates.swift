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
    static func writeReport(_ entries: [AppCatalogEntry], _ state: ManagedAppsState, catalogVersion: String) {
        let report = AppPatchReport(generatedAt: Date(), catalogVersion: catalogVersion, apps: reportItems(entries, state))
        do { try writeProtectedFile(AppPatchReport.encoder.encode(report), to: AppPatchPaths.report) }
        catch { cliWarning("App report could not be written: " + error.localizedDescription) }
    }
}

struct AppUpdatesCommand {
    let args: [String]
    static let usage = "Usage: push-cli apps status|report [--json]|check|discover|catalog [list|validate|teams]|notify|preview|update <id|all> [--dry-run] [--force]"
    private var file: String { managedBase + "/apps-state.json" }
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
        case "preview": PopupCommand(args:["appUpdates"]).run(); return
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
            for entry in entries {
                var record = state.apps[entry.id] ?? .init()
                if let found = evaluate(entry, record:&record, config:config, approved:approved, forceLookup:forceLookup) { pending.append(found) }
                state.apps[entry.id] = record
                if record.status != .notInstalled { cliInfo(entry.name + ":", record.result) }
            }
            try save(state)
            AppPatchState.writeReport(entries, state, catalogVersion:catalog.version)
            if action == "check" { cliPrint("App check complete. No app was downloaded or installed. See: push-cli apps report"); return }

            if action == "update" {
                guard let target = args.dropFirst().first.map(AppUpdatePolicy.canonicalAppID), target == "all" || pending.contains(where: { $0.entry.id == target }) || approved.contains(target) else {
                    cliError("Specify an approved app ID or all. Unapproved or report-only apps cannot be updated."); return
                }
            }
            let withinHours = AutoCheckCommand(args:[]).isWithinAlertWindow(config:config)
            let force = args.contains("--force") || action != "scheduled"
            guard force || withinHours else { cliPrint("App discovery saved; waiting for working hours."); return }
            if !force && config.schedule.skipDuringMeetings && AutoCheckCommand(args:[]).isUserInMeeting() { RuntimeHealthScope.note("Meeting or screen sharing detected; app reminders are waiting"); return }
            if action == "update" {
                let target = AppUpdatePolicy.canonicalAppID(args.dropFirst().first!)
                update(pending.filter { target == "all" || $0.entry.id == target }, entries:entries, catalogVersion:catalog.version, state:&state)
            } else if action == "scheduled" && config.apps.autoUpdateClosed {
                update(pending.filter { $0.running.isEmpty }, entries:entries, catalogVersion:catalog.version, state:&state, automatically:true)
            }
            if action == "notify" || (action == "scheduled" && config.apps.notifyHourly && AppUpdatePolicy.toastDue(state.nextToast)) {
                let remaining = pending.filter { state.apps[$0.entry.id]?.status == .updateReady || state.apps[$0.entry.id]?.status == .failed }
                if !remaining.isEmpty && userIsLoggedIn() {
                    // The existing grouped prompt shows at most three apps; the rest follow next time.
                    let shown = Array(remaining.sorted { (state.apps[$0.entry.id]?.deadline ?? .distantFuture) < (state.apps[$1.entry.id]?.deadline ?? .distantFuture) }.prefix(3))
                    let notices = shown.compactMap { app -> AppUpdateNotice? in
                        guard let record = state.apps[app.entry.id], AppVersion(record.installed) != nil else { return nil }
                        return .init(id:app.entry.id,name:app.entry.name,installed:record.installed,target:AppVersion(record.target) != nil ? record.target : "latest",deadline:record.deadline.map { ISO8601DateFormatter().string(from:$0) } ?? "")
                    }
                    if !notices.isEmpty {
                        let payload = try JSONEncoder().encode(notices).base64EncodedString()
                        state.nextToast = Date().addingTimeInterval(3600)
                        try save(state)
                        let command = shellArgument(resolveUIBinary()) + " --state appUpdates --config " + shellArgument(resolvedConfigPath ?? "") + " --apps-payload " + shellArgument(payload)
                        let response = runUIBlocking(command)
                        let ids = Set(notices.map(\.id))
                        if response == 0 { update(shown.filter { ids.contains($0.entry.id) }, entries:entries, catalogVersion:catalog.version, state:&state) }
                        else { cliPrint(response == 1 ? "App updates deferred; next toast in one hour." : "App notification closed without starting an update.") }
                    }
                }
            }
            let unresolved = state.apps.values.filter { $0.status == .updateReady || $0.status == .failed }
            if unresolved.isEmpty { RuntimeHealthScope.note("App checks finished; no pending updates in saved results") }
            else if action == "scheduled", config.apps.notifyHourly, state.nextToast > Date() { RuntimeHealthScope.note("Waiting for the next hourly app reminder") }
            else if action == "scheduled", !config.apps.notifyHourly { RuntimeHealthScope.note("Hourly app reminders are disabled; pending updates require an explicit request or closed-app update policy") }
            try save(state)
            AppPatchState.writeReport(entries, state, catalogVersion:catalog.version)
        } catch { cliError("App state could not be read or saved: " + error.localizedDescription) }
    }

    private func status(_ config: CLIConfig) {
        cliSection("Application updates (PUSH app engine)")
        cliInfo("Enabled:",String(config.apps.enabled))
        cliInfo("Approved:",config.apps.approved.isEmpty ? "None" : config.apps.approved)
        cliInfo("Closed-app updates:",String(config.apps.autoUpdateClosed))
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
        let newer = AppVersion(record.target) != nil ? "Update to " + record.target + " available" : "A new download is available; its version is confirmed before installing"
        if entry.isDiscovered && !config.apps.autoPatchDiscovered {
            AppPatchState.mark(&record, .reportOnly, newer + "; discovered apps are report only"); return nil
        }
        if !entry.isDiscovered && !approved.contains(entry.id) {
            AppPatchState.mark(&record, .reportOnly, newer + "; not approved in apps.approved"); return nil
        }
        let blockers = AppPatchState.blockers(entry, executable:installed.executable)
        // Unknown process state counts as open: never replace an app that may be running.
        let running = AppBundleInspector.running(blockers) ?? blockers
        if let retry = record.retryAfter, retry > Date(), let error = record.lastError {
            AppPatchState.mark(&record, .failed, error)
        } else {
            AppPatchState.mark(&record, .updateReady, running.isEmpty ? newer + " — app is closed" : newer + " — close " + running.joined(separator:", ") + " when ready")
        }
        return PendingAppUpdate(entry:entry, running:running)
    }

    private func update(_ apps: [PendingAppUpdate], entries: [AppCatalogEntry], catalogVersion: String, state: inout ManagedAppsState, automatically: Bool = false) {
        guard !apps.isEmpty else { cliPrint("No approved installed apps need an update."); return }
        guard installationIsActive() == false, let os = try? loadStateForAction(), !os.installStarted else { cliPrint("Installation activity changed; app updates deferred."); return }
        let lock = open(managedBase + "/install.lock",O_CREAT|O_RDWR|O_NOFOLLOW,0o600)
        guard lock >= 0 else { cliError("Cannot prepare installation lock."); return }
        defer { close(lock) }
        guard flock(lock,LOCK_EX|LOCK_NB) == 0 else { cliPrint("Another installation owns the update lock."); return }
        defer { flock(lock,LOCK_UN) }
        guard let lockedState = try? loadStateForAction(), !lockedState.installStarted else { cliPrint("macOS staging changed; app updates deferred."); return }
        let osVersion = currentMacOSVersion(), arm64 = machineIsAppleSilicon()
        for app in apps {
            let entry = app.entry
            var record = state.apps[entry.id] ?? .init()
            defer { state.apps[entry.id] = record; try? save(state) }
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
                AppPatchState.mark(&record, .updateReady, "Deferred — " + entry.name + " is open; save work and close it"); continue
            }
            let installedTeam = AppBundleInspector.teamID(installed.url.path)
            record.lastAttempt = Date()
            AppPatchState.mark(&record, .updating, nil)
            state.apps[entry.id] = record
            AppPatchState.writeReport(entries, state, catalogVersion:catalogVersion)
            RuntimeHealthScope.phase("updating","Updating closed app: " + entry.name)
            var release: ResolvedRelease?
            do {
                let resolved = try AppReleaseResolver.resolve(entry, osVersion:osVersion, arm64:arm64, installedFeed:installed.sparkleFeed)
                release = resolved
                let new = try AppPatchEngine.update(entry:entry, installed:installed, installedTeam:installedTeam, release:resolved,
                                                    limits:AppPatchLimits.make(config:live.apps, entry:entry), osVersion:osVersion)
                record.installed = AppPatchState.displayVersion(new)
                record.lastSuccess = Date(); record.retryAfter = nil; record.lastError = nil; record.firstSeen = nil; record.deadline = nil
                record.comparedFingerprint = resolved.fingerprint ?? record.sourceFingerprint; record.comparedAt = Date()
                if AppVersion(record.target) == nil || AppBundleVersion.isUpgrade(new, over:.init(short:record.target, build:nil)) { record.target = record.installed }
                AppPatchState.mark(&record, .upToDate, "Updated and publisher verified")
                cliSuccess(entry.name + " updated to " + new.display)
            } catch let refusal as AppPatchRefusal {
                if case .notNewer = refusal {
                    // Nothing changed: the "latest" download is not newer than what is installed.
                    record.comparedFingerprint = release?.fingerprint ?? record.sourceFingerprint; record.comparedAt = Date()
                    record.lastError = nil; record.retryAfter = nil
                    if AppVersion(record.target) == nil { record.target = record.installed }
                    AppPatchState.mark(&record, .upToDate, refusal.localizedDescription)
                    cliInfo(entry.name + ":", refusal.localizedDescription)
                } else {
                    record.retryAfter = Date().addingTimeInterval(3600); record.lastError = refusal.localizedDescription
                    AppPatchState.mark(&record, .failed, refusal.localizedDescription)
                    cliError(entry.name + ": " + refusal.localizedDescription)
                }
            } catch {
                record.retryAfter = Date().addingTimeInterval(3600); record.lastError = error.localizedDescription
                AppPatchState.mark(&record, .failed, error.localizedDescription)
                cliError(entry.name + ": " + error.localizedDescription)
            }
        }
        AppPatchState.writeReport(entries, state, catalogVersion:catalogVersion)
    }
}

// MARK: - push-cli apps report

enum AppReportPrinter {
    static func summary(_ counts: [AppPatchStatus: Int]) -> String {
        let order: [AppPatchStatus] = [.upToDate, .updateReady, .updating, .failed, .skippedUnverified, .reportOnly, .skipped]
        let parts = order.compactMap { status -> String? in
            guard let count = counts[status], count > 0 else { return nil }
            return "\(count) " + status.title.lowercased()
        }
        return parts.isEmpty ? "No installed catalog apps" : parts.joined(separator:" · ")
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
                  + column(item.latestVersion ?? "—", 16) + column(item.status.title, 20) + last)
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
            for entry in catalog.entries {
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
