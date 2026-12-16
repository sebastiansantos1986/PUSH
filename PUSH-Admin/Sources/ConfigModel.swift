// PUSH Admin — Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
import Foundation

struct ConfigField: Identifiable {
    enum Kind { case text, multiline, boolean, number(ClosedRange<Int>), choice([String]) }
    let id: String
    let title: String
    let kind: Kind
    let initial: String
    let help: String
    init(_ id: String, _ title: String, _ kind: Kind = .text, _ initial: String = "", _ help: String = "") {
        self.id = id; self.title = title; self.kind = kind; self.initial = initial; self.help = help
    }
}
struct ConfigGroup: Identifiable {
    let id: String, title: String, subtitle: String, icon: String
    let fields: [ConfigField]
}
let configGroups: [ConfigGroup] = [
    .init(id:"wallpaper",title:"Compliance wallpaper",subtitle:"Reapply the managed image while the Mac is below its configured macOS target.",icon:"photo",fields:[
        .init("compliance.wallpaperEnabled","Enable compliance wallpaper",.boolean,"false"),
        .init("compliance.nonCompliantWallpaper","Non-compliant background path",.text,"/Library/Management/PUSH/assets/wallpapers/PUSH-NonCompliant.png"),
        .init("compliance.compliantWallpaper","Compliant background · blank restores personal image")]),
    .init(id:"entra", title:"Entra registration", subtitle:"Opt-in Jamf registration reminders, separate from cloud compliance.", icon:"person.crop.circle.badge.checkmark", fields:[
        .init("entra.enabled","Enable registration reminders",.boolean,"false"),
        .init("entra.policyID","Self Service registration policy ID",.text,"876"),
        .init("entra.startHour","Registration prompt start hour",.number(0...23),"8"),
        .init("entra.endHour","Registration prompt end hour",.number(1...24),"18"),
        .init("entra.weekdaysOnly","Weekdays only",.boolean,"true"),
        .init("entra.skipMeetings","Defer during meetings",.boolean,"true"),
        .init("entra.reconOnRegistration","Refresh inventory after local registration transition",.boolean,"true"),
        .init("entra.selfServicePath","Jamf Self Service app",.text,"/Applications/Self Service.app"),
        .init("entra.companyPortalPath","Microsoft Company Portal app",.text,"/Applications/Company Portal.app"),
        .init("entra.jamfBinaryPath","Trusted Jamf binary",.text,"/usr/local/jamf/bin/jamf"),
        .init("entra.message","Optional registration message",.multiline,"")]),
    .init(id:"apps", title:"App updates", subtitle:"Approve installed apps explicitly. Open apps and App Store copies are left alone.", icon:"square.stack.3d.up", fields:[
        .init("apps.enabled","Enable approved app management",.boolean,"false"),
        .init("apps.approved","Approved catalog apps",.text,"","Choose apps from the PUSH app catalog in App Updates, or approve every verified catalog app."),
        .init("apps.autoUpdateClosed","Update closed apps quietly, then tell the user",.boolean,"false","Scheduled checks only. Approved apps that are closed update without a prompt; each update is followed by a toast such as \"Zoom updated to 6.4.0 · Ready next time you open it\". Off: users are always asked first."),
        .init("apps.notifyHourly","Hourly grouped app reminders",.boolean,"true"),
        .init("apps.graceDays","App deadline · days from detection",.number(1...365),"7"),
        .init("apps.deadline","All-app deadline override · ISO 8601"),
        .init("apps.chromeDeadline","Chrome deadline override · ISO 8601"),
        .init("apps.firefoxDeadline","Firefox deadline override · ISO 8601"),
        .init("apps.vscodeDeadline","VS Code deadline override · ISO 8601"),
        .init("apps.discoverSparkle","Report self-updating apps outside the catalog",.boolean,"true"),
        .init("apps.autoPatchDiscovered","Also update those discovered apps",.boolean,"false","Off keeps discovered apps report-only."),
        .init("apps.maxDownloadMB","Largest app download · MB",.number(1...8192),"2048"),
        .init("apps.downloadTimeoutMinutes","Download time limit · minutes",.number(1...180),"30"),
        .init("apps.latestCheckHours","Check vendors for new versions every · hours",.number(1...168),"6")]),
    .init(id:"identity", title:"Organization & appearance", subtitle:"Make messages recognizable to your users.", icon:"building.2", fields:[
        .init("ui.menuBarEnabled","Show PUSH status in existing JamfCheckIn",.boolean,"true"),
        .init("ui.appName","Application title",.text,"PUSH — Software Update"), .init("ui.orgName","Organization"),
        .init("ui.itContactEmail","Support email"), .init("ui.itContactPhone","Support phone"), .init("ui.helpURL","Support website"),
        .init("ui.accentColorHex","Accent color",.text,"#0A84FF"), .init("ui.popupWidth","Popup width",.number(420...900),"540"),
        .init("ui.popupBackgroundStyle","Popup background",.choice(["solid","frosted"]),"solid"),
        .init("ui.popupOpacityPercent","Background strength · percent",.number(55...100),"85"),
        .init("ui.requireDeferralReason","Ask for a reason when choosing Later",.boolean,"false"),
        .init("ui.logoPath","Deployed logo path"), .init("ui.sfSymbolName","System symbol name"), .init("ui.hardBlockFullscreen","Cover all displays for hard blocks",.boolean,"false")]),
    .init(id:"updates", title:"Update policy", subtitle:"Choose the target explicitly, or let PUSH detect updates after deployment.", icon:"arrow.down.circle", fields:[
        .init("update.targetVersion","Required macOS version",.text,"","Use a full minimum version such as 27.0. Eligible native updates may meet it with a newer stable point release in the same generation. Once it is installed, PUSH keeps Macs current within that macOS generation unless \"Stay on this version\" is chosen. Selecting a catalog release fills this field."),
        .init("update.macOSName","macOS display name",.text,"macOS"), .init("update.releaseType","Update type",.choice(["minor","major"]),"minor"),
        .init("update.deadline","Deadline (ISO 8601)",.text,"","Overrides the automatic deadline for the configured target. After that target is installed, each newer release PUSH finds gets its own automatic deadline; a Mac still behind when a newer release appears keeps the earlier deadline. Clear it to use days from first detection. Example: 2026-12-01T18:00:00Z."),
        .init("update.deadlineRecoveryEnabled","Enable deadline failure recovery",.boolean,"true"),
        .init("update.retryCountdownMinutes","Recovery countdown · minutes",.number(1...60),"10"),
        .init("update.retryBackoffMinutes","Automatic retry spacing · minutes",.number(5...240),"30"),
        .init("update.maxAutomaticRetriesPerDay","Recovery attempts per rolling 24 hours",.number(0...6),"3"),
        .init("update.allowUserUpdateRequests","Allow user update requests",.boolean,"true"),
        .init("update.maxDeferrals","Allowed deferrals",.number(0...100),"5"),
        .init("update.toastIntervalSeconds","Toast interval · seconds",.number(60...604800),"3600"),
        .init("update.nudgeIntervalSeconds","Full reminder interval · seconds",.number(60...604800),"86400"),
        .init("update.autoInstallAfterDeadline","Install automatically after deadline",.boolean,"false"),
        .init("update.silentInstallAfterDeadline","Install silently after deadline",.boolean,"false"),
        .init("update.prepareAtDeadlineWhenLoggedOut","Download at deadline while logged out",.boolean,"true"),
        .init("update.forceRestartAfterInstall","Request restart after installation",.boolean,"false")]),
    .init(id:"detection", title:"Automatic detection", subtitle:"Discovery and enforcement are separate from checking the catalog in this app.", icon:"sparkle.magnifyingglass", fields:[
        .init("auto.enabled","Enable PUSH auto-check policy",.boolean,"false"),
        .init("auto.trackLatest","Follow the latest release instead of a fixed target",.boolean,"false"),
        .init("auto.holdAtTarget","Stay on a fixed target after it is installed",.boolean,"false","Off (recommended): once the required version is installed, PUSH keeps Macs current within that macOS generation. On: Macs stay on the required version and PUSH stays silent while they meet it."),
        .init("auto.useMist","Also discover compatible full installers using mist-cli",.boolean,"true"),
        .init("auto.minorOnly","Limit detection to the current major release",.boolean,"true"),
        .init("auto.skipBetas","Exclude beta releases",.boolean,"true"),
        .init("auto.maximumMajorVersion","Stay within major version · 0 has no limit",.number(0...100),"0"),
        .init("auto.enforceMinimumMajorVersion","Minimum major version · 0 disables",.number(0...100),"0"),
        .init("auto.minorDeadlineDays","Minor update deadline · days",.number(1...365),"7"),
        .init("auto.majorDeadlineDays","Major upgrade deadline · days",.number(1...365),"14"),
        .init("auto.minorMaxDeferrals","Minor update deferrals",.number(0...100),"5"),
        .init("auto.majorMaxDeferrals","Major upgrade deferrals",.number(0...100),"7"),
        .init("auto.autoInstallNonSystemUpdates","Install non-system updates automatically",.boolean,"false"),
        .init("ddm.enabled","Step aside when DDM manages the update",.boolean,"true"),
        .init("ddm.graceDays","Resume after a missed DDM deadline · days",.number(0...365),"3","PUSH steps aside for an Apple declarative update only until its deadline plus this many days. After that a declaration the Mac never met is treated as stale and PUSH resumes.")]),
    .init(id:"schedule", title:"Hours & interruptions", subtitle:"Respect working hours, calls, and screen sharing.", icon:"calendar.badge.clock", fields:[
        .init("schedule.respectAlertWindow","Restrict reminders to working hours",.boolean,"false"),
        .init("schedule.alertStartHour","Start hour · local time",.number(0...23),"8"),
        .init("schedule.alertEndHour","End hour · local time",.number(1...24),"18"),
        .init("schedule.skipWeekends","Skip weekends",.boolean,"true"),
        .init("schedule.skipDuringMeetings","Defer prompts during meetings",.boolean,"true"),
        .init("schedule.skipInstallDuringScreenShare","Defer installation during screen sharing",.boolean,"true"),
        .init("schedule.skipOnVPN","Defer prompts while on VPN",.boolean,"false")]),
    .init(id:"restart", title:"Restart reminders", subtitle:"Use uptime to nudge, then escalate when necessary.", icon:"restart", fields:[
        .init("uptime.enabled","Enable uptime reminders",.boolean,"false"),
        .init("uptime.warningThresholdDays","First reminder after · days",.number(1...365),"14"),
        .init("uptime.forceThresholdDays","Escalate after · days",.number(1...365),"20"),
        .init("uptime.maxDeferrals","Restart deferrals",.number(0...100),"3"),
        .init("uptime.promptIntervalDays","Repeat interval · days",.number(1...30),"1"),
        .init("uptime.forceTimerSeconds","Forced countdown · seconds",.number(60...7200),"600"),
        .init("uptime.skipDuringMeeting","Defer during meetings",.boolean,"true")]),
    .init(id:"preflight", title:"Preflight checks", subtitle:"Check capacity and power before attempting installation.", icon:"checkmark.shield", fields:[
        .init("preflight.minDiskSpaceGB","Required free disk space · GB",.number(15...200),"40"),
        .init("preflight.minBatteryPercent","Minimum battery · 0 disables",.number(0...100),"50"),
        .init("preflight.powerCheckTimeoutMinutes","Wait for power · minutes",.number(1...120),"5"),
        .init("preflight.checkNetworkReachability","Check network reachability",.boolean,"true"),
        .init("preflight.skipOnVPN","Defer installation on VPN",.boolean,"false"),
        .init("preflight.diskSpaceLearnMoreURL","Storage help website")]),
    .init(id:"messages", title:"User messages", subtitle:"Preview these messages in Popup Studio before exporting.", icon:"text.bubble", fields:[
        .init("ui.minorMessage","Minor update",.multiline,"A required macOS security update is available. Please save your work and install the update."),
        .init("ui.majorMessage","Major upgrade",.multiline,"A major macOS upgrade is available. Please save your work before continuing."),
        .init("ui.forcedInstallMessage","Required installation notice",.multiline,""),
        .init("ui.forcedInstallNotice","Required installation guidance",.multiline,""),
        .init("ui.deadlineMessage","Deadline reached",.multiline,"The update deadline has passed. Please save your work."),
        .init("ui.alreadyUpToDateMessage","Already compliant",.multiline,"Your Mac is running the required version of macOS. No action needed."),
        .init("ui.downloadHeader","Download window subtitle",.text,DownloadWording.header),
        .init("ui.downloadTitle","Download heading · supports {macOS} and {version}",.text,DownloadWording.title),
        .init("ui.downloadingMessage","Download message",.multiline,DownloadWording.message),
        .init("ui.downloadFooter","Download footer guidance",.multiline,DownloadWording.footer),
        .init("ui.installingMessage","Installation",.multiline,"macOS is preparing the update. Follow its progress below."),
        .init("ui.installMinorButtonLabel","Install button",.text,"Install Now"),
        .init("ui.installMajorButtonLabel","Upgrade button",.text,"Begin Upgrade"),
        .init("ui.deferButtonLabel","Defer button",.text,"Remind Me Later")]),
    .init(id:"toast", title:"Toast notifications", subtitle:"Set placement, appearance, and optional sound.", icon:"bell.badge", fields:[
        .init("toast.message","Toast message · empty uses the concise default",.multiline,""),
        .init("toast.autoDismissSeconds","Close automatically · seconds, 0 stays open",.number(0...900),"0"),
        .init("toast.position","Corner",.choice(["topRight","topLeft","bottomRight","bottomLeft"]),"topRight"),
        .init("toast.width","Width",.number(300...700),"420"), .init("toast.screenMargin","Screen margin",.number(0...100),"16"),
        .init("toast.showCloseButton","Show close button",.boolean,"true"), .init("toast.showDeferButton","Show Later button",.boolean,"true"),
        .init("toast.soundName","System sound · empty is silent",.text,""),
        .init("toast.installButtonLabel","Install button",.text,"Install Now"), .init("toast.deferButtonLabel","Defer button",.text,"Later")]),
    .init(id:"management", title:"Management & authorization", subtitle:"Choose managed authorization or opt-in local user authorization at installation.", icon:"key.horizontal", fields:[
        .init("auth.promptUserForInstall","Use saved user Keychain credentials; ask when needed",.boolean,"false"),
        .init("auth.credentialSources","Authorization sources · blank uses userKeychain, userPrompt",.text,"","Ordered, comma-separated: userKeychain, userPrompt, brokerURL, systemKeychain. systemKeychain is used only when listed; avoid a password shared across Macs. Client Macs never hold Jamf API or LAPS credentials."),
        .init("auth.localAccount","Managed local admin account · System Keychain source only"), .init("jamf.url","Jamf Pro URL"),
        .init("jamf.reportEAAfterCheck","Report compliance to Jamf",.boolean,"false"),
        .init("jamf.eaName","Extension attribute",.text,"OS Update Compliance"),
        .init("broker.url","Credential broker URL · HTTPS, mTLS"), .init("broker.caCertificatePath","Pinned broker CA certificate path"),
        .init("broker.identityLabel","mTLS client identity label"), .init("broker.campaignID","Broker campaign ID")]),
    .init(id:"testing", title:"Testing & logs", subtitle:"New drafts start in dry-run mode. Exporting never enables a daemon.", icon:"ladybug", fields:[
        .init("debug.dryRun","Dry-run mode",.boolean,"true"),
        .init("debug.testToastIntervalMinutes","Test toast interval · 0 uses policy",.number(0...1440),"0"),
        .init("debug.testNudgeIntervalMinutes","Test nudge interval · 0 uses policy",.number(0...1440),"0"),
        .init("logging.maxLogSizeMB","Maximum log size · MB",.number(1...1000),"10"),
        .init("logging.maxRotatedLogs","Rotated logs to keep",.number(1...50),"5")])
]

struct ConfigDocument: Codable {
    var source = "# PUSH — configured with PUSH Admin\n# Developer: Sebastian Santos\n# Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS\n"
    var edits: [String:String] = [:]
    var sourceName = "New configuration"
    var majorOfferSettings:MajorOfferSettings?=nil
    var selfServiceSettings:SelfServiceSettings?=nil
    var jamfDeploymentID:UUID?=nil
    var jamfObjectBindings:JamfObjectBindings?=nil
    var jamfDeploymentSettings:JamfDeploymentSettings?=nil
    var workflowRecipe:WorkflowRecipe?=nil
    var workflowBaseline:WorkflowBaseline?=nil
    var workflowDraftID:UUID?=UUID()
    var logoImageData: Data? = nil
    var wallpaperAssets: [String:WallpaperAssetReference]? = nil
    var logoImageName: String? = nil
    var omittedCredentials = 0
    var formatIssues: [String] = []
    /// Same rule as the client engine: such keys make the client refuse its YAML.
    static func isSensitive(_ key: String) -> Bool { DashboardConfig.isCredentialKey(key) }
    /// Jamf API client settings are never deployed to client Macs.
    static func isLegacyJamfAPIKey(section: String, key: String) -> Bool {
        section == "laps" || section == "jamfLAPS" || (section == "jamf" && ["clientId","accountName","computerId","laps"].contains(key))
    }
    static func load(_ text: String, name: String) -> ConfigDocument {
        var document = ConfigDocument(); document.sourceName = name
        var clean: [String] = [], blockIndent: Int?, section = ""
        for line in text.components(separatedBy:"\n") {
            let t = line.trimmingCharacters(in:.whitespaces)
            let indent = line.prefix { $0 == " " }.count
            if let b = blockIndent, t.isEmpty || indent > b {
                // Inside a dropped section (e.g. laps:): still count credential
                // values so the admin is told they were omitted.
                if !t.isEmpty, !t.hasPrefix("#"), let colon = t.firstIndex(of:":") {
                    let inner = String(t[..<colon]).trimmingCharacters(in:.whitespaces)
                    let value = DashboardConfig.yamlScalarText(String(t[t.index(after:colon)...]))
                    if isSensitive(inner), !["", "\"\"", "''"].contains(value) { document.omittedCredentials += 1 }
                }
                continue
            }
            blockIndent = nil
            if t.hasPrefix("#") {
                let commented = String(t.dropFirst().trimmingCharacters(in:.whitespaces).prefix { $0 != ":" })
                if t.contains(":"), isSensitive(commented) { clean.append("# Credential-bearing comment omitted by PUSH Admin."); continue }
                clean.append(line); continue
            }
            let key = String(t.prefix { $0 != ":" }).trimmingCharacters(in:.whitespaces)
            if indent == 0, !t.isEmpty { section = key }
            if !t.isEmpty, let colon = line.firstIndex(of:":"), isSensitive(key) || isLegacyJamfAPIKey(section:section, key:indent == 0 ? "" : key) {
                let value = DashboardConfig.yamlScalarText(String(line[line.index(after:colon)...]))
                if isSensitive(key), !["", "\"\"", "''"].contains(value) { document.omittedCredentials += 1 }
                // Drop the key entirely: the client refuses YAML that names a credential
                // key, even with an empty value, and never uses Jamf API settings.
                blockIndent = indent
                continue
            }
            clean.append(line)
        }
        var seenSections = Set<String>()
        var scalarBlock: Int?
        for (index,line) in clean.enumerated() {
            let t = line.trimmingCharacters(in:.whitespaces)
            let indent = line.prefix { $0 == " " }.count
            if t.isEmpty || t.hasPrefix("#") || t == "---" { continue }
            if let block = scalarBlock, indent > block { continue }
            scalarBlock = nil
            if line.contains("\t") { document.formatIssues.append("Line \(index+1): use spaces instead of tabs in PUSH YAML.") }
            if t.hasPrefix("{") || t.hasPrefix("[") { document.formatIssues.append("Use PUSH section-and-field YAML rather than a JSON or flow-style document."); break }
            guard let colon = t.firstIndex(of:":") else {
                if !t.hasPrefix("- ") { document.formatIssues.append("Line \(index+1): expected a YAML field or section.") }
                continue
            }
            if indent == 0, t.hasSuffix(":") {
                if !seenSections.insert(t).inserted { document.formatIssues.append("Duplicate section \(t) must be merged before import.") }
            }
            let raw = DashboardConfig.yamlScalarText(String(t[t.index(after:colon)...]).trimmingCharacters(in:.whitespaces))
            if ["|","|-","|+",">",">-",">+"].contains(raw) { scalarBlock = indent }
            if raw.hasPrefix("&") || raw.hasPrefix("*") || raw.hasPrefix("!") { document.formatIssues.append("YAML anchors and tags are not supported by PUSH’s configuration parser.") }
        }
        document.source = clean.joined(separator:"\n")
        return document
    }
    static var fresh: ConfigDocument {
        var document = ConfigDocument()
        for field in configGroups.flatMap(\.fields) { document.edits[field.id] = field.initial }
        return document
    }
    func value(_ field: ConfigField) -> String { value(field.id) ?? field.initial }
    func value(_ id: String) -> String? {
        if let value = edits[id] { return value }
        let pieces = id.split(separator:".").map(String.init)
        guard pieces.count == 2 else { return nil }
        var section = ""
        let sourceLines = source.components(separatedBy:"\n")
        for (lineIndex,line) in sourceLines.enumerated() {
            let t = line.trimmingCharacters(in:.whitespaces)
            if t.isEmpty || t.hasPrefix("#") { continue }
            let indent = line.prefix { $0 == " " }.count
            if indent == 0, t.hasSuffix(":") { section = String(t.dropLast()); continue }
            guard indent == 2, section == pieces[0], let colon = t.firstIndex(of:":"), String(t[..<colon]) == pieces[1] else { continue }
            let raw = DashboardConfig.yamlScalarText(String(t[t.index(after:colon)...]).trimmingCharacters(in:.whitespaces))
            if ["|","|-","|+",">",">-",">+"].contains(raw) {
                var body: [String] = []
                for continuation in sourceLines.dropFirst(lineIndex+1) {
                    if !continuation.isEmpty && continuation.prefix(while: { $0 == " " }).count <= 2 { break }
                    body.append(String(continuation.dropFirst(min(4,continuation.prefix(while: { $0 == " " }).count))))
                }
                return body.joined(separator:raw.hasPrefix(">") ? " " : "\n")
            }
            if raw.hasPrefix("\""), let data = raw.data(using:.utf8), let decoded = try? JSONDecoder().decode(String.self,from:data) { return decoded }
            if raw.hasPrefix("'"), raw.hasSuffix("'") { return String(raw.dropFirst().dropLast()).replacingOccurrences(of:"''",with:"'") }
            return raw.components(separatedBy:" #").first ?? raw
        }
        return nil
    }
    var yaml: String {
        var lines = source.components(separatedBy:"\n")
        let fields = Dictionary(uniqueKeysWithValues:configGroups.flatMap(\.fields).map { ($0.id,$0) })
        for id in fields.keys.sorted() {
            guard let field = fields[id] else { continue }
            let value = self.value(field)
            let parts = id.split(separator:".").map(String.init)
            var start: Int
            if let header = lines.firstIndex(where:{ $0 == parts[0] + ":" }) { start = header+1 }
            else { if lines.last != "" { lines.append("") }; lines.append(parts[0]+":"); start = lines.count }
            var end = (start..<lines.count).first { index in
                let line = lines[index]; return !line.isEmpty && !line.hasPrefix(" ") && !line.hasPrefix("#")
            } ?? lines.count
            let encoded: String
            switch field.kind {
            case .boolean: encoded = value == "true" ? "true" : "false"
            case .number: encoded = String(Int(value) ?? 0)
            default:
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.withoutEscapingSlashes]
                encoded = String(data:try! encoder.encode(value),encoding:.utf8)!
            }
            var index = start
            while index < end {
                if lines[index].hasPrefix("  " + parts[1] + ":") {
                    var stop = index+1
                    while stop < end && (lines[stop].isEmpty || lines[stop].prefix { $0 == " " }.count > 2) { stop += 1 }
                    lines.removeSubrange(index..<stop); end -= stop-index
                } else { index += 1 }
            }
            lines.insert("  " + parts[1] + ": " + encoded,at:end)
        }
        // update.deadlineTarget is written by the engine to bind an override to one target.
        // A draft that sets a new deadline or target (or clears the binding explicitly)
        // must not carry a binding imported from a Mac's live YAML: the engine would
        // otherwise ignore the admin's new deadline for the target it names.
        if bindingCleared, let header = lines.firstIndex(of:"update:") {
            var index = header+1
            while index < lines.count, lines[index].isEmpty || lines[index].hasPrefix(" ") || lines[index].hasPrefix("#") {
                if lines[index].hasPrefix("  deadlineTarget:") { lines.remove(at:index) } else { index += 1 }
            }
        }
        return lines.joined(separator:"\n") + "\n"
    }
    private var bindingCleared: Bool {
        if edits["update.deadlineTarget"] != nil { return true }
        var imported = self; imported.edits = [:]
        return ["update.deadline","update.targetVersion"].contains { key in
            edits[key].map { $0 != (imported.value(key) ?? "") } ?? false
        }
    }
    var problems: [String] {
        var errors: [String] = formatIssues
        if let maximum=Int(value("auto.maximumMajorVersion") ?? "0"),maximum>0,let minimum=Int(value("auto.enforceMinimumMajorVersion") ?? "0"),minimum>maximum {errors.append("The minimum macOS generation cannot be higher than the selected limit.")}
        for field in configGroups.flatMap(\.fields) {
            let v = value(field)
            if case .number(let range) = field.kind, Int(v).map({range.contains($0)}) != true { errors.append("\(field.title): enter a number in \(range.lowerBound)…\(range.upperBound).") }
            if case .choice(let options) = field.kind, !options.contains(v) { errors.append("\(field.title): choose a supported value.") }
        }
        if EntraPolicy.selfServiceURL(policyID:value("entra.policyID") ?? "876") == nil { errors.append("Entra Self Service policy ID must be a positive number.") }
        if let start = Int(value("entra.startHour") ?? "8"), let end = Int(value("entra.endHour") ?? "18"), start >= end { errors.append("Entra end hour must follow its start hour.") }
        for key in ["entra.selfServicePath","entra.companyPortalPath"] {
            if let path = value(key), !path.hasPrefix("/Applications/") || !path.hasSuffix(".app") { errors.append(key + ": choose an app in /Applications.") }
        }
        if let path = value("entra.jamfBinaryPath"), !path.hasPrefix("/") || !path.hasSuffix("/jamf") { errors.append("Entra Jamf binary path must be absolute and end in /jamf.") }
        if (value("entra.message") ?? "").count > 2000 { errors.append("Keep the Entra message within 2000 characters.") }
        let approved = AppUpdatePolicy.ids(value("apps.approved") ?? "")
        errors += AdminAppCatalog.approvalProblems(value("apps.approved") ?? "")
        if value("apps.enabled") == "true" && approved.isEmpty { errors.append("Approve at least one app before enabling app management.") }
        for key in ["apps.deadline","apps.chromeDeadline","apps.firefoxDeadline","apps.vscodeDeadline"] {
            if let date = value(key), !date.isEmpty, ISO8601DateFormatter().date(from:date) == nil { errors.append(key + ": use an ISO 8601 timestamp with time zone.") }
        }
        if let v = value("update.targetVersion"), !v.isEmpty, versionParts(v) == nil { errors.append("Target macOS version must be numeric, such as 27.0.") }
        if let date = value("update.deadline"), !date.isEmpty, ISO8601DateFormatter().date(from:date) == nil { errors.append("Deadline must include date, time, and time zone in ISO 8601 format.") }
        if let start = Int(value("schedule.alertStartHour") ?? "8"), let end = Int(value("schedule.alertEndHour") ?? "18"), start >= end { errors.append("Alert end hour must be after the start hour.") }
        if let warning = Int(value("uptime.warningThresholdDays") ?? "14"), let force = Int(value("uptime.forceThresholdDays") ?? "20"), force < warning { errors.append("Restart escalation must follow the first reminder.") }
        if let path = value("ui.logoPath"), !path.isEmpty, !path.hasPrefix("/") { errors.append("The deployed logo path must be an absolute path on managed Macs.") }
        let color = value("ui.accentColorHex") ?? "#0A84FF"
        if color.range(of:"^#[0-9a-fA-F]{6}$",options:.regularExpression) == nil { errors.append("Accent color must be a six-digit hex color, such as #0A84FF.") }
        let sourceTokens = (value("auth.credentialSources") ?? "").split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
        if !sourceTokens.allSatisfy({ ["userKeychain","userPrompt","brokerURL","systemKeychain"].contains($0) }) || Set(sourceTokens).count != sourceTokens.count {
            errors.append("Authorization sources: use userKeychain, userPrompt, brokerURL or systemKeychain, each at most once.")
        }
        if sourceTokens.contains("brokerURL") {
            if (value("broker.url") ?? "").isEmpty { errors.append("Credential broker: enter its HTTPS URL.") }
            if !(value("broker.caCertificatePath") ?? "").hasPrefix("/") { errors.append("Credential broker: enter the absolute path of the pinned CA certificate.") }
            if (value("broker.identityLabel") ?? "").isEmpty { errors.append("Credential broker: enter the mTLS client identity label.") }
            if (value("broker.campaignID") ?? "").range(of:"^[A-Za-z0-9._-]{1,64}$",options:.regularExpression) == nil { errors.append("Credential broker: campaign ID must be 1–64 of A–Z, a–z, 0–9, '.', '_' or '-'.") }
        }
        for id in ["jamf.url","ui.helpURL","preflight.diskSpaceLearnMoreURL","broker.url"] {
            if let v = value(id), !v.isEmpty, URL(string:v)?.scheme != "https" { errors.append("\(id): use an HTTPS address.") }
        }
        if value("compliance.wallpaperEnabled") == "true" && value("auto.enabled") != "true" {errors.append("Enable automatic macOS checks before using compliance wallpaper.")}
        for key in ["compliance.nonCompliantWallpaper","compliance.compliantWallpaper"] {
            if let path=value(key),!path.isEmpty,!path.hasPrefix("/Library/Management/PUSH/") {errors.append("Wallpaper paths must be inside /Library/Management/PUSH. Use Wallpaper to stage a custom image.")}
        }
        if let settings=majorOfferSettings {do{_=try settings.validated()}catch{errors.append(error.localizedDescription)}}
        return errors
    }
}

func versionParts(_ text: String) -> [Int]? {
    let pieces = text.split(separator:".",omittingEmptySubsequences:false)
    guard (1...3).contains(pieces.count), pieces.allSatisfy({ !$0.isEmpty && $0.allSatisfy({$0.isASCII && $0.isNumber}) }) else { return nil }
    let numbers = pieces.compactMap { Int($0) }; guard numbers.count == pieces.count else { return nil }
    return numbers + Array(repeating:0,count:3-numbers.count)
}

extension ConfigDocument {
    mutating func followReleases(allowMajorUpgrades: Bool) {
        edits["auto.enabled"] = "true"
        edits["auto.trackLatest"] = "true"
        edits["auto.minorOnly"] = allowMajorUpgrades ? "false" : "true"
        edits["auto.skipBetas"] = "true"
        edits["auto.useMist"] = "true"
        edits["update.targetVersion"] = ""
        // Preserve the admin's deadline override, branding, hours, and enforcement choices.
    }
}


extension ConfigDocument {
    /// Approves or removes one catalog app. Ids from earlier builds ("chrome") are
    /// rewritten to catalog ids. While "all" is approved, single choices do nothing.
    mutating func approveApp(_ id: String, enabled: Bool) {
        let key = AppUpdatePolicy.canonicalAppID(id)
        guard AdminAppCatalog.isValidID(key), AdminAppCatalog.knownIDs.contains(key) else { return }
        let current = AppUpdatePolicy.ids(value("apps.approved") ?? "")
        guard !current.contains(AdminAppCatalog.allKeyword) else { return }
        var selected = Set(current.map(AppUpdatePolicy.canonicalAppID))
        if enabled { selected.insert(key) } else { selected.remove(key) }
        edits["apps.approved"] = selected.sorted().joined(separator:",")
    }
    /// "all" approves every verified catalog app; turning it off clears the selection.
    mutating func approveAllApps(_ enabled: Bool) {
        edits["apps.approved"] = enabled ? AdminAppCatalog.allKeyword : ""
    }
    var approvesAllApps: Bool { AppUpdatePolicy.ids(value("apps.approved") ?? "").contains(AdminAppCatalog.allKeyword) }
    /// Whether one catalog app is approved, directly, through a legacy id or through "all".
    func appApproved(_ id: String) -> Bool {
        let ids = AppUpdatePolicy.ids(value("apps.approved") ?? "")
        return ids.contains(AdminAppCatalog.allKeyword) || ids.map(AppUpdatePolicy.canonicalAppID).contains(AppUpdatePolicy.canonicalAppID(id))
    }
}

extension ConfigDocument {
    func appPreviewNotices(now: Date = Date()) -> [AppUpdateNotice] {
        let selected = AppUpdatePolicy.ids(value("apps.approved") ?? "")
        return AppUpdateNotice.examples.filter { selected.isEmpty || appApproved($0.id) }.map { sample in
            var row = sample
            let perApp = value("apps." + sample.id + "Deadline") ?? ""
            let all = value("apps.deadline") ?? ""
            let date = AppUpdatePolicy.deadline(override:perApp.isEmpty ? all : perApp,firstSeen:now,days:Int(value("apps.graceDays") ?? "7") ?? 7)
            row.deadline = date.map { ISO8601DateFormatter().string(from:$0) } ?? "Invalid draft deadline"
            return row
        }
    }
}

extension ConfigDocument {
    func entraPreviewNotice(stage: Int) -> EntraNotice {
        var notice = EntraNotice.preview(stage:stage)
        if let text = value("entra.message"), !text.isEmpty { notice.message = text }
        return notice
    }
}
