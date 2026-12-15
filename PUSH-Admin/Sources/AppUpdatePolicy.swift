// Developer: Sebastian Santos
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
import Foundation

// MARK: - Approved application updates
// Developer: Sebastian Santos
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
struct ApprovedApp: Identifiable {
    let id: String, name: String, bundleID: String, filename: String, process: String
    let label: String, teamID: String, feed: String
    static let catalog: [ApprovedApp] = [
        .init(id:"chrome", name:"Google Chrome", bundleID:"com.google.Chrome", filename:"Google Chrome.app", process:"Google Chrome", label:"googlechromepkg", teamID:"EQHXZ8M8AV", feed:"https://versionhistory.googleapis.com/v1/chrome/platforms/mac/channels/stable/versions/all/releases?filter=fraction%3E0.01,endtime=none&order_by=version%20desc"),
        .init(id:"firefox", name:"Firefox", bundleID:"org.mozilla.firefox", filename:"Firefox.app", process:"firefox", label:"firefoxpkg_intl", teamID:"43AQ936H96", feed:"https://product-details.mozilla.org/1.0/firefox_versions.json"),
        .init(id:"vscode", name:"Visual Studio Code", bundleID:"com.microsoft.VSCode", filename:"Visual Studio Code.app", process:"Code", label:"visualstudiocode", teamID:"UBF8T346G9", feed:"https://update.code.visualstudio.com/api/releases/stable")
    ]
}
enum AppUpdatePolicy {
    /// App ids written by earlier PUSH Admin builds, mapped to catalog ids.
    static let legacyAppIDs = ["chrome": "google-chrome"]
    static func canonicalAppID(_ id: String) -> String { legacyAppIDs[id] ?? id }
    static func ids(_ text: String) -> [String] {
        Array(Set(text.split(separator:",").map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
    }
    static func version(_ text: String) -> [Int]? {
        let pieces = text.split(separator:".", omittingEmptySubsequences:false)
        guard (1...6).contains(pieces.count), pieces.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let values = pieces.compactMap { Int($0) }
        return values.count == pieces.count ? values : nil
    }
    static func newer(_ candidate: String, than installed: String) -> Bool {
        guard let a = version(candidate), let b = version(installed) else { return false }
        for i in 0..<max(a.count,b.count) {
            let left = i < a.count ? a[i] : 0, right = i < b.count ? b[i] : 0
            if left != right { return left > right }
        }
        return false
    }
    static func latest(appID: String, data: Data) throws -> String {
        let json = try JSONSerialization.jsonObject(with:data)
        let result: String?
        switch appID {
        case "chrome": result = ((json as? [String:Any])?["releases"] as? [[String:Any]])?.first?["version"] as? String
        case "firefox": result = (json as? [String:Any])?["LATEST_FIREFOX_VERSION"] as? String
        case "vscode": result = (json as? [String])?.first
        default: result = nil
        }
        guard let value = result, version(value) != nil else { throw NSError(domain:"PUSH.Apps",code:1,userInfo:[NSLocalizedDescriptionKey:"Unrecognized stable app version feed."]) }
        return value
    }
    static func same(_ a: String, _ b: String) -> Bool {
        version(a) != nil && version(b) != nil && !newer(a,than:b) && !newer(b,than:a)
    }
    static func deadline(override: String, firstSeen: Date, days: Int) -> Date? {
        if !override.isEmpty { return ISO8601DateFormatter().date(from:override) }
        return firstSeen.addingTimeInterval(Double(max(1,min(365,days))) * 86400)
    }
    static func firefoxReleaseChannel(_ source: String) -> Bool {
        let pattern = #"(?m)^\s*(?:pref|user_pref)\(\s*["']app\.update\.channel["']\s*,\s*["']([^"']+)["']\s*\)"#
        guard let regex = try? NSRegularExpression(pattern:pattern) else { return false }
        let channels = regex.matches(in:source,range:NSRange(source.startIndex...,in:source)).compactMap { match -> String? in
            guard let range = Range(match.range(at:1),in:source) else { return nil }
            return String(source[range])
        }
        return channels == ["release"]
    }
    static func shouldInstall(id: String, approved: String, enabled: Bool, installed: String, target: String, running: Bool) -> Bool {
        enabled && ids(approved).contains(id) && ApprovedApp.catalog.contains(where: { $0.id == id }) && !running && newer(target,than:installed)
    }
    static func toastDue(_ next: Date, now: Date = Date()) -> Bool {
        // Allow small catalog-duration differences when the daemon itself polls hourly.
        next.timeIntervalSince(now) <= 60
    }
}
struct AppUpdateNotice: Codable, Identifiable {
    var id: String
    var name: String
    var installed: String
    var target: String
    var deadline: String
    /// The app is running right now: the prompt shows "Open — quit to update".
    /// Optional so payloads from earlier builds still decode.
    var open: Bool?
    /// Used by push-ui to find the running app for "Quit & update" (graceful quit only).
    /// PUSH Admin previews never look it up.
    var bundleID: String?
    static let examples: [AppUpdateNotice] = [
        .init(id:"chrome",name:"Google Chrome",installed:"140.0.1.1",target:"140.0.2.1",deadline:"Preview"),
        .init(id:"firefox",name:"Firefox",installed:"143.0",target:"143.0.1",deadline:"Preview",open:true),
        .init(id:"vscode",name:"Visual Studio Code",installed:"1.104.0",target:"1.105.0",deadline:"Preview")
    ]
    var isOpen: Bool { open == true }
    static func decodePayload(_ value: String) -> [AppUpdateNotice]? {
        guard value.utf8.count <= 8192, let data = Data(base64Encoded:value),
              let result = try? JSONDecoder().decode([AppUpdateNotice].self,from:data), !result.isEmpty, result.count <= 3,
              result.allSatisfy({ ApprovedApp.catalog.map(\.id).contains($0.id) && $0.name.count <= 80 && AppUpdatePolicy.version($0.installed) != nil && AppUpdatePolicy.version($0.target) != nil && $0.deadline.count <= 80 }) else { return nil }
        return result
    }
}

// Copied verbatim from Shared/SecureSupport.swift (app prompt section); keep in step.
// MARK: - Asking before app updates
// Developer: Sebastian Santos
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// PUSH never installs an app update the user did not see coming. A logged-in user
// is asked first (grouped prompt, or the single-app "needs to close" prompt), unless
// an administrator explicitly runs `apps update --no-prompt` or turns on quiet
// closed-app updates (apps.autoUpdateClosed), which are followed by a toast.

/// What the app-updates window shows. Passed to push-ui as `--apps-mode`.
enum AppPromptMode: String, CaseIterable {
    case prompt     // grouped prompt: Later / Update…
    case quit       // one open app: "In 5 minutes" / "Quit & update"
    case done       // completion toast after a prompted or manual update
    case doneQuiet  // completion toast after a quiet closed-app update
    /// Preview only (`push-cli apps preview progress`): the progress window on a
    /// simulated run. Real runs reach the progress view from `prompt` / `quit`
    /// after the user's choice; push-ui refuses this mode without --manual-test.
    case progress
    static func from(_ text: String?) -> AppPromptMode? { text.flatMap { AppPromptMode(rawValue:$0) } }
}

/// push-ui exit codes for the app prompts (see PushExitCode). 0 and 1 keep their meaning.
enum AppPromptCode {
    static let update: Int32 = 0          // Update Closed Apps / Update Now
    static let later: Int32 = 1
    static let dismissed: Int32 = 2
    static let toastTimeout: Int32 = 5
    static let quitAndUpdate: Int32 = 8   // the app quit after a graceful request
    static let remindSoon: Int32 = 9      // "In 5 minutes"
    static let quitTimedOut: Int32 = 10   // Quit & update chosen; the app did not quit within 30 s
}

struct AppPromptCandidate: Equatable {
    var id: String
    var open: Bool
}

enum AppUpdatePromptPolicy {
    static let maxPerPrompt = 3
    static let quitWaitSeconds: TimeInterval = 30
    static let remindSoonSeconds: TimeInterval = 300
    static let maxRemindSoon = 3

    enum Plan: Equatable {
        case nothingToDo
        case silentNoPrompt          // --no-prompt: an administrator chose a silent run
        case silentNoUser            // nobody is logged in: there is no one to warn
        case openOnly([String])      // manual run, every app is open: nothing can update now
        case quitPrompt(String)      // exactly one app, and it is open
        case grouped([[String]])     // prompts of at most three apps, closed apps first
    }

    /// Decides how PUSH asks before updating `apps` (already filtered to approved,
    /// installed apps with an update). `manual` is `push-cli apps update`.
    static func plan(_ apps: [AppPromptCandidate], noPrompt: Bool, userLoggedIn: Bool, manual: Bool) -> Plan {
        guard !apps.isEmpty else { return .nothingToDo }
        if !userLoggedIn { return .silentNoUser }
        if noPrompt && manual { return .silentNoPrompt }
        if apps.count == 1 && apps[0].open { return .quitPrompt(apps[0].id) }
        if manual && apps.allSatisfy(\.open) { return .openOnly(apps.map(\.id)) }
        let ordered = apps.filter { !$0.open } + apps.filter(\.open)
        var batches: [[String]] = []
        var index = 0
        while index < ordered.count {
            let batch = Array(ordered[index..<min(ordered.count, index + maxPerPrompt)])
            // A manual run never shows a prompt that could update nothing.
            if !(manual && batch.allSatisfy(\.open)) { batches.append(batch.map(\.id)) }
            index += maxPerPrompt
        }
        return batches.isEmpty ? .openOnly(apps.map(\.id)) : .grouped(batches)
    }

    /// Primary button of the grouped prompt; nil hides it (every listed app is open).
    static func primaryTitle(total: Int, open: Int) -> String? {
        if total <= 0 || open >= total { return nil }
        if open > 0 { return "Update Closed Apps" }
        return total == 1 ? "Update Now" : "Update Apps"
    }

    enum Response: Equatable { case update, quitAndUpdate, quitTimedOut, later, remindSoon, dismissed, noAnswer }
    static func response(_ code: Int32) -> Response {
        switch code {
        case AppPromptCode.update: return .update
        case AppPromptCode.quitAndUpdate: return .quitAndUpdate
        case AppPromptCode.quitTimedOut: return .quitTimedOut
        case AppPromptCode.later: return .later
        case AppPromptCode.remindSoon: return .remindSoon
        case AppPromptCode.dismissed, AppPromptCode.toastTimeout: return .dismissed
        default: return .noAnswer
        }
    }

    /// Ids that may be installed after a response. Only an explicit update choice
    /// installs anything; open apps are never in the list (push-cli re-checks too).
    static func approvedForInstall(_ response: Response, shown: [AppPromptCandidate]) -> [String] {
        switch response {
        case .update: return shown.filter { !$0.open }.map(\.id)
        case .quitAndUpdate: return shown.count == 1 ? [shown[0].id] : []
        default: return []
        }
    }
}

/// Wording shared by push-cli, push-ui and the tests.
enum AppUpdateWording {
    static func openApp(_ name: String) -> String { name + " is open — quit it and run this again (PUSH never force-quits apps)" }
    static let noPrompt = "--no-prompt: the logged-in user was NOT asked before these updates."
    static let noUser = "No one is logged in, so there is no one to warn; updating closed apps now."
    static func deferred(_ how: String) -> String { "The user deferred (" + how + "); nothing was installed." }
    static func quitTimedOut(_ name: String) -> String {
        name + " did not quit within 30 seconds (it may be asking to save); PUSH left it open and installed nothing."
    }
    static let openLabel = "Open — quit to update"
    static func quitTitle(_ name: String) -> String { name + " needs to close to update" }
    static func quitDetail(_ name: String) -> String { "Takes a few minutes · " + name + " reopens when it's done" }
    static func doneTitle(_ name: String, _ version: String) -> String { name + " updated to " + version }
    static let doneQuietDetail = "Ready next time you open it"
    static let latestUnknown = "Latest version unknown until download"
}

/// The one-line end-of-run summary of `push-cli apps update`.
struct AppRunTally: Equatable {
    var updated = 0, deferred = 0, open = 0, failed = 0, current = 0
    var line: String {
        "Summary: \(updated) updated · \(deferred) deferred · \(open) open · \(failed) failed" + (current > 0 ? " · \(current) already up to date" : "")
    }
}
