// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: CLIConfig.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// CLIConfig.swift — Config model and YAML parser for push-cli

import Foundation

// MARK: - Root config

struct CLIConfig: Codable {
    var compliance: CLIComplianceConfig = .init()
    var entra: CLIEntraConfig = .init()
    var apps: CLIAppsConfig = .init()
    var update:    CLIUpdateConfig    = .init()
    var ui:        CLIUIConfig        = .init()
    var toast:     CLIToastConfig     = .init()
    var preflight: CLIPreflightConfig = .init()
    var auto:      CLIAutoConfig      = .init()
    var schedule:  CLIScheduleConfig  = .init()
    var ddm:       CLIDDMConfig       = .init()
    var jamf:      CLIJamfConfig      = .init()
    var auth:      CLIAuthConfig      = .init()
    var broker:    CLIBrokerConfig    = .init()
    var selfUpdate: CLISelfUpdateConfig = .init()
    var uptime:    CLIUptimeConfig    = .init()
    var debug:     CLIDebugConfig     = .init()
    var logging:   CLILoggingConfig   = .init()
}

struct CLIComplianceConfig: Codable {
    var wallpaperEnabled=false
    var nonCompliantWallpaper="/Library/Management/PUSH/assets/wallpapers/PUSH-NonCompliant.png"
    var compliantWallpaper="" // Empty restores the captured personal image.
}

struct CLIEntraConfig: Codable, Equatable {
    var enabled = false
    var policyID = "876"
    var startHour = 8
    var endHour = 18
    var weekdaysOnly = true
    var skipMeetings = true
    var reconOnRegistration = true
    var selfServicePath = "/Applications/Self Service.app"
    var companyPortalPath = "/Applications/Company Portal.app"
    var jamfBinaryPath = "/usr/local/jamf/bin/jamf"
    var message = ""
}

struct CLIAppsConfig: Codable {
    var enabled = false
    var approved = ""
    var graceDays = 7
    var deadline = ""
    var chromeDeadline = ""
    var firefoxDeadline = ""
    var vscodeDeadline = ""
    var autoUpdateClosed = false
    var notifyHourly = true
    /// Scan /Applications for Sparkle apps outside the catalog and report them.
    var discoverSparkle = true
    /// Off: discovered apps are report-only. On: they may be patched under the discovery rules.
    var autoPatchDiscovered = false
    /// Hard cap per download unless a catalog entry sets a lower maxDownloadMB.
    var maxDownloadMB = 2048
    var downloadTimeoutMinutes = 30
    /// How long a vendor version lookup is reused by scheduled runs.
    var latestCheckHours = 6
    func deadlineOverride(for id: String) -> String {
        let key = AppUpdatePolicy.canonicalAppID(id)
        let perApp = key == "google-chrome" ? chromeDeadline : (key == "firefox" ? firefoxDeadline : (key == "vscode" ? vscodeDeadline : ""))
        return perApp.isEmpty ? deadline : perApp
    }
}

struct CLIUpdateConfig: Codable {
    var deadlineRecoveryEnabled=true
    var retryCountdownMinutes=10
    var retryBackoffMinutes=30
    var maxAutomaticRetriesPerDay=3
    var allowUserUpdateRequests=true
    var targetVersion:               String = ""
    var macOSName:                   String = "macOS"
    var releaseType:                 String = "minor"
    var deadline:                    String = ""  // Explicit admin override, never replaced by discovery
    /// The macOS version the explicit deadline belongs to. Empty: the configured
    /// targetVersion. Discovery records it when it moves to a newer target, so an
    /// override (especially an expired one) never carries over to a newer release.
    var deadlineTarget:              String = ""
    var automaticDeadline:           String = ""
    var automaticDeadlineTarget:     String = ""
    var maxDeferrals:                Int    = 5
    var nudgeIntervalSeconds:        Int    = 3600
    var toastIntervalSeconds:        Int    = 3600   // how often toast appears (default 1 hour)
    var silentInstallAfterDeadline:  Bool   = false
    var autoInstallAfterDeadline:     Bool   = true   // Auto-download+install when deadline passes
    var prepareAtDeadlineWhenLoggedOut: Bool = true
    var forceRestartAfterInstall:    Bool   = false
    var requirePasswordOnAppleSilicon: Bool = true
    var selfUpdateURL: String = ""   // HTTPS GitHub releases API URL for self-update; empty disables
    var teamID: String = ""          // Developer ID Installer Team ID required for self-update; empty disables
}

struct CLIUIConfig: Codable {
    var menuBarEnabled=true
    var appName:                 String = "Software Update Required"
    var orgName:                 String = ""
    var accentColorHex:          String = "#0A84FF"
    var logoPath:                String = ""
    var sfSymbolName:            String = ""
    var popupWidth:              Int    = 540
    var popupBackgroundStyle:    String = "solid"
    var popupOpacityPercent:     Int    = 85
    var itContactEmail:          String = ""
    var itContactPhone:          String = ""
    var helpURL:                 String = ""
    var hardBlockFullscreen:     Bool   = false
    var minorMessage:            String = "A required macOS security update is available."
    var majorMessage:            String = "A major macOS upgrade is required."
    var deadlineMessage:         String = "Your Mac must be updated immediately."
    var downloadHeader: String = DownloadWording.header
    var downloadTitle: String = DownloadWording.title
    var downloadingMessage: String = DownloadWording.message
    var downloadFooter: String = DownloadWording.footer
    var installingMessage:       String = "Installation in progress. This takes 45–60 minutes."
    var alreadyUpToDateMessage:  String = "Your Mac is up to date."
    var forcedInstallMessage:    String = ""
    var forcedInstallNotice:     String = ""
    var installMinorButtonLabel: String = "Install Now"
    var installMajorButtonLabel: String = "Begin Upgrade"
    var deferButtonLabel:        String = "Remind Me Later"
}

struct CLIToastConfig: Codable {
    var position:           String = "topRight"
    var width:              Int    = 420
    var screenMargin:       Int    = 16
    var cornerRadius:       Int    = 16
    var showCloseButton:    Bool   = true
    var showDeferButton:    Bool   = true
    var installButtonLabel: String = "Install Now"
    var deferButtonLabel:   String = "Later"
    var soundName:          String = "Funk"
}

struct CLIPreflightConfig: Codable {
    var powerCheckTimeoutMinutes: Int    = 5
    var minDiskSpaceGB:           Int    = 25
    var diskSpaceLearnMoreURL:    String = ""
    var minBatteryPercent:        Int    = 0       // 0 = disabled
    var checkNetworkReachability: Bool   = true    // skip download if Apple CDN unreachable
    var skipOnVPN:                Bool   = false   // skip popup if VPN is active
}

struct CLIAutoConfig: Codable {
    var trackLatest: Bool = false // Opt-in: keep discovering after the saved target is met
    /// A fixed targetVersion is a minimum: once installed, PUSH keeps the Mac current
    /// within its macOS major. true restores the earlier behaviour (stay on the target).
    var holdAtTarget: Bool = false
    var useMist: Bool = true
    var enabled:              Bool   = true
    var minorOnly:            Bool   = false
    var skipBetas:            Bool   = true
    var minorDeadlineDays:    Int    = 5
    var majorDeadlineDays:    Int    = 7
    var minorMaxDeferrals:    Int    = 5
    var majorMaxDeferrals:    Int    = 7
    var skipVersions:         [String] = []
    var adminWebhookURL:      String = ""
    var notifyAdminOnDetection:   Bool   = false
    // Webhook event triggers
    var notifyOnDeadlineHit:      Bool   = true
    var notifyOnDeferralExhausted:Bool   = true
    var notifyOnInstallComplete:  Bool   = true
    /// Auto-install non-system updates (Safari, XProtect, command-line tools, etc.)
    /// in the background during regular auto-check runs. These don't require reboots
    /// so they're safe to install silently — reduces deadline-day install bloat.
    var autoInstallNonSystemUpdates: Bool = true
    // Set the minimum major version you want to enforce across your fleet.
    // e.g. enforceMinimumMajorVersion: 26
    // Machines on any lower major (15.x, 14.x) → major upgrade nudge
    // Machines already on 26.x but behind on minor → minor update nudge
    // Leave 0 to let auto-check decide purely from softwareupdate output.
    var enforceMinimumMajorVersion: Int = 0
    var maximumMajorVersion:Int = 0 // 0 has no ceiling; scoped workflows can stay on a selected major
}

struct CLIScheduleConfig: Codable {
    var respectAlertWindow: Bool = false
    var alertStartHour:       Int  = 8
    var alertEndHour:         Int  = 18
    var skipWeekends:         Bool = true
    // Skip popups when camera/mic is in use or screen is being shared
    var skipDuringMeetings:   Bool = true
    // Skip nudge/toast popups when on VPN.
    // Separate from preflight.skipOnVPN which blocks downloads/installs.
    var skipOnVPN:            Bool = false
    /// Defer post-deadline forced install if the user is actively screen-sharing
    /// or in a live meeting. Detection only fires on real-time signals (active
    /// screensharingd, mic capturing). Costs at most one hour of enforcement
    /// delay since the daemon will retry on the next run.
    var skipInstallDuringScreenShare: Bool = true
}

struct CLIDDMConfig: Codable {
    var enabled: Bool = true
    /// Days after a DDM declaration's TargetLocalDateTime during which PUSH
    /// still steps aside. After that, a declaration the Mac never satisfied is
    /// treated as stale or failing and PUSH resumes. Clamped to 0...365.
    var graceDays: Int = 3
}

/// Uptime monitoring — prompts the user to restart if their Mac has been
/// running too long. Long uptimes accumulate kernel issues and prevent
/// some security updates from applying.
struct CLIUptimeConfig: Codable {
    var enabled:                 Bool = true
    /// Days of uptime before the friendly "please restart" prompt starts appearing.
    /// Below this, PUSH says nothing about uptime.
    var warningThresholdDays:    Int  = 14
    /// Days of uptime that trigger the forced timer popup.
    /// Reached either via clock-time OR by exhausting maxDeferrals, whichever comes first.
    var forceThresholdDays:      Int  = 20
    /// How many times the user can click "Later" during the warning phase before
    /// being escalated to the forced timer.
    var maxDeferrals:            Int  = 3
    /// Days between repeat prompts during warning phase.
    var promptIntervalDays:      Int  = 1
    /// Seconds the countdown runs in the forced phase before auto-restart.
    var forceTimerSeconds:       Int  = 600
    /// Defer the forced restart if the user is in an active meeting / screen share.
    /// Same detection as install deferral. Costs at most one cycle of delay.
    var skipDuringMeeting:       Bool = true
    /// DEPRECATED — kept for config backward compatibility but no longer used.
    /// Uptime prompts now skip whenever ANY OS update is pending, regardless
    /// of how far the deadline is. The reboot-for-OS-update will cover it.
    var skipIfOSUpdateImminentDays: Int = 3
}

// Client Macs never hold Jamf API credentials (client IDs, secrets, API accounts
// or LAPS access): one compromised Mac could otherwise read every Mac's LAPS
// password. Only the Jamf URL and local jamf binary settings remain here.
struct CLIJamfConfig: Codable {
    var url:              String = ""
    var eaName:           String = "OS Update Compliance"
    var binaryPath:       String = "/usr/local/jamf/bin/jamf"
    var reportEAAfterCheck: Bool = true
}

// CLIAuthConfig — installation authorization for Apple Silicon.
// Passwords are never read from YAML; see CLIConfig.forbiddenCredentialKeys.
struct CLIAuthConfig: Codable {
    var promptUserForInstall:Bool = false // Opt-in existing user login-Keychain authorization
    // Local admin account used with a password stored in the System Keychain
    // (push-cli auth set-password); used only by the systemKeychain source.
    var localAccount:  String = ""
    // Ordered, comma-separated credential sources: userKeychain, userPrompt,
    // brokerURL, systemKeychain. Empty keeps the earlier default behavior.
    var credentialSources: String = ""
}

/// Optional just-in-time credential broker (for example Ordinode). The client
/// authenticates with an MDM-provisioned identity over mTLS and pins the broker CA.
/// Contract: docs/CREDENTIAL-BROKER.md.
struct CLIBrokerConfig: Codable {
    var url:               String = ""   // https://broker.example.com/v1/credentials
    var caCertificatePath: String = ""   // root-owned PEM/DER CA that must anchor the server chain
    var identityLabel:     String = ""   // System Keychain identity label used for the mTLS client certificate
    var campaignID:        String = ""   // Opaque campaign identifier, [A-Za-z0-9._-]{1,64}
    var timeoutSeconds:    Int    = 20
}

/// Self-update is off by default: MDM (or Ordinode) should deliver PUSH updates.
struct CLISelfUpdateConfig: Codable {
    var enabled: Bool = false
}

struct CLIDebugConfig: Codable {
    var dryRun:                   Bool = false
    var testToastIntervalMinutes: Int  = 0
    var testNudgeIntervalMinutes: Int  = 0
}

struct CLILoggingConfig: Codable {
    var maxLogSizeMB:    Int  = 10    // rotate when log exceeds this size
    var maxRotatedLogs:  Int  = 5     // keep this many rotated logs
}

// MARK: - Deferral state

/// A deadline a newer target inherited because the Mac had not installed the
/// previous target. `origin` is the release the deadline was first set for.
struct CLIDeadlineCarry: Codable, Equatable {
    var origin:   String = ""  // e.g. "27.2.1": the release that was not installed
    var target:   String = ""  // the newer target that inherited the deadline
    var deadline: String = ""  // the inherited deadline (ISO 8601)
    var overdue:  Bool   = false  // the deadline had already passed when it was carried
    /// A later update.deadline IT set for `target` after the carried deadline had passed;
    /// it restored the deferral budget once (overdue is then false). nil in older state.
    var extendedTo: String? = nil
}

struct CLIDeferralState: Codable {
    var deferralCount:      Int    = 0
    var nextAlertDate:      Date   = .distantPast   // legacy compat
    var nextNudgeDate:      Date   = .distantPast   // 24h nudge schedule
    var nextToastDate:      Date   = .distantPast   // 1h toast schedule
    var lastSeenVersion:    String = ""
    var deferralTarget:     String? = nil  // target the deferral count belongs to
    /// Set when discovery moved to a newer target before the Mac installed the
    /// previous one, so the newer target kept the earlier deadline. nil in older state.
    var deadlineCarry:      CLIDeadlineCarry? = nil
    var installStarted:     Bool   = false
    var installCompleted:   Bool   = false
    var installStartedAt: Date? = nil
    var installOwnerPID: Int32? = nil
    var lastDiscoveryDate: Date? = nil
    var lastDiscoveryError: String? = nil
    var lastRecoveryMessage: String? = nil
    var installTargetVersion: String? = nil
    var installOrigin: String? = nil
    var installBootTimestamp: Double? = nil
    var lastToastTarget: String? = nil
    var deadlineNoticeTarget: String? = nil
    var lastToastShownAt: Date? = nil
    var notificationPendingSince: Date? = nil
    var deadlineNoticeShownAt: Date? = nil
    var deadlineNotifiedAt: Date?  = nil
    var gracePeriodUntil:   Date?  = nil   // IT-granted extension
    var deferralReasons:    [String] = []  // reasons user gave when deferring

    // Uptime monitoring — tracks the user's reboot deferrals within the
    // current uptime cycle. Reset to zero whenever a real reboot is detected
    // (boot timestamp differs from lastBootTimestamp).
    var uptimeDeferralCount:     Int    = 0
    var uptimeNextPromptDate:    Date   = .distantPast
    var uptimeLastBootTimestamp: Double = 0       // sysctl kern.boottime sec
}

// MARK: - Load

extension CLIConfig {

    static func load(from path: String) throws -> CLIConfig {
        guard let data   = FileManager.default.contents(atPath: path),
              let source = String(data: data, encoding: .utf8)
        else { throw CLIError.configNotFound }
        let forbidden = forbiddenCredentialKeys(in: source)
        guard forbidden.isEmpty else { throw CLIConfigCredentialError(path: path, keys: forbidden) }
        return parse(yaml: source)
    }

    // MARK: - Credential policy
    // Plain-text passwords, secrets and API tokens are never accepted in YAML.
    // Loading fails closed and names the keys (never their values).

    /// Exact key names that are always credential-bearing (normalized: lowercase,
    /// without "_" or "-").
    static let credentialKeyNames: Set<String> = [
        "password", "passwd", "pass", "pwd", "pw", "passcode", "localpassword", "adminpassword", "accountpassword",
        "userpassword", "lapspassword", "adminpw", "userpw", "clientsecret", "secret", "apisecret", "apikey", "apitoken",
        "token", "accesstoken", "refreshtoken", "bearertoken", "authtoken", "bootstraptoken",
        "privatekey", "passphrase", "credential", "credentials", "accesskey", "secretkey", "signingkey"
    ]
    /// Suffixes that make any key credential-bearing. UI wording keys such as
    /// passwordPromptMessage, policy flags such as requirePasswordOnAppleSilicon and
    /// credentialSources do not end with these suffixes and remain allowed.
    static let credentialKeySuffixes = ["password", "passwd", "pw", "passcode", "secret", "token", "apikey", "privatekey",
                                        "passphrase", "credential", "credentials", "accesskey", "secretkey", "signingkey"]
    /// Values that are secrets even though they must live in YAML. Never printed or logged.
    static let secretValueKeys: Set<String> = ["adminwebhookurl"]

    static func normalizedKey(_ key: String) -> String {
        var k = key.trimmingCharacters(in: .whitespaces)
        if k.count >= 2, (k.hasPrefix("\"") && k.hasSuffix("\"")) || (k.hasPrefix("'") && k.hasSuffix("'")) {
            k = String(k.dropFirst().dropLast())
        }
        return k.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
    }

    static func isCredentialKey(_ key: String) -> Bool {
        let k = normalizedKey(key)
        guard !k.isEmpty else { return false }
        return credentialKeyNames.contains(k) || credentialKeySuffixes.contains { k.hasSuffix($0) }
    }

    static func isSecretValueKey(_ key: String) -> Bool {
        let k = normalizedKey(String(key.split(separator: ".").last ?? Substring(key)))
        return isCredentialKey(k) || secretValueKeys.contains(k)
    }

    /// Heuristic for `config show`: bearer tokens, JWTs, URLs with user
    /// information or secret-looking query items, and long opaque strings.
    static func looksLikeSecretValue(_ raw: String) -> Bool {
        var v = raw.trimmingCharacters(in: .whitespaces)
        if v.count >= 2, (v.hasPrefix("\"") && v.hasSuffix("\"")) || (v.hasPrefix("'") && v.hasSuffix("'")) { v = String(v.dropFirst().dropLast()) }
        guard !v.isEmpty else { return false }
        let lower = v.lowercased()
        if lower.hasPrefix("bearer ") || lower.hasPrefix("basic ") { return true }
        if lower.hasPrefix("eyj"), v.split(separator: ".").count == 3 { return true }
        if let url = URLComponents(string: v), url.scheme != nil {
            if url.user != nil || url.password != nil { return true }
            let secretish = ["token", "secret", "key", "sig", "signature", "password", "code", "auth"]
            if (url.queryItems ?? []).contains(where: { item in secretish.contains { item.name.lowercased().contains($0) } }) { return true }
            return false
        }
        if v.hasPrefix("/") || v.contains(" ") || v.count < 24 { return false }
        let opaque = v.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "+/=_.-".unicodeScalars.contains($0) }
        let hasLetter = v.unicodeScalars.contains { CharacterSet.letters.contains($0) }
        let hasDigit = v.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
        return opaque && hasLetter && hasDigit && UUID(uuidString: v) == nil
    }

    /// Strips leading list markers ("- ", "- - ") so keys inside list items are checked.
    private static func stripListMarkers(_ line: String) -> (text: String, indent: Int) {
        var indent = line.prefix(while: { $0 == " " }).count
        var text = String(line.dropFirst(indent))
        while text.hasPrefix("- ") || text == "-" {
            text = String(text.dropFirst(min(2, text.count)))
            let extra = text.prefix(while: { $0 == " " }).count
            text = String(text.dropFirst(extra))
            indent += 2 + extra
        }
        return (text.trimmingCharacters(in: .whitespaces), indent)
    }

    /// Every key line at any depth, as dotted paths ("auth.localPassword").
    /// Keys inside list items are included; comments and block-scalar bodies are skipped.
    static func yamlKeyPaths(_ source: String) -> [String] {
        var paths: [String] = []
        var stack: [(indent: Int, key: String)] = []
        var blockIndent: Int? = nil
        for line in source.components(separatedBy: "\n") {
            let raw = line.trimmingCharacters(in: .whitespaces)
            let rawIndent = line.prefix(while: { $0 == " " }).count
            if let b = blockIndent { if raw.isEmpty || rawIndent > b { continue }; blockIndent = nil }
            let (trimmed, indent) = stripListMarkers(line)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), trimmed != "---",
                  let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !key.contains(" ") || key.hasPrefix("\"") || key.hasPrefix("'") else { continue }
            while let last = stack.last, last.indent >= indent { stack.removeLast() }
            paths.append((stack.map(\.key) + [key]).joined(separator: "."))
            let rest = yamlScalarText(String(trimmed[trimmed.index(after: colon)...]))
            if rest.isEmpty { stack.append((indent, key)) }
            else if rest.hasPrefix("|") || rest.hasPrefix(">") { blockIndent = rawIndent }
        }
        return paths
    }

    /// YAML forms PUSH's line parser cannot read reliably and that could hide a
    /// credential: flow mappings / JSON, merge keys and complex keys.
    static func unsupportedYAMLForms(in source: String) -> [String] {
        var result: [String] = []
        var blockIndent: Int? = nil
        for (index, line) in source.components(separatedBy: "\n").enumerated() {
            let raw = line.trimmingCharacters(in: .whitespaces)
            let rawIndent = line.prefix(while: { $0 == " " }).count
            if let b = blockIndent { if raw.isEmpty || rawIndent > b { continue }; blockIndent = nil }
            let (text, _) = stripListMarkers(line)
            guard !text.isEmpty, !text.hasPrefix("#") else { continue }
            let number = index + 1
            if text.hasPrefix("{") || text.hasPrefix("[") { result.append("line \(number) (flow mapping or JSON)"); continue }
            if text == "?" || text.hasPrefix("? ") { result.append("line \(number) (complex key)"); continue }
            guard let colon = text.firstIndex(of: ":") else { continue }
            let key = text[..<colon].trimmingCharacters(in: .whitespaces)
            if key == "<<" { result.append("line \(number) (merge key)"); continue }
            let value = yamlScalarText(String(text[text.index(after: colon)...]))
            if value.hasPrefix("{") || value.hasPrefix("[{") || value.hasPrefix("*") || value.hasPrefix("&") {
                result.append("line \(number) (flow mapping, anchor or alias)")
            } else if value.hasPrefix("|") || value.hasPrefix(">") { blockIndent = rawIndent }
        }
        return result
    }

    /// Credential-bearing keys present in the YAML, whatever their value (an empty
    /// value is still refused so the key cannot be filled in later), plus any YAML
    /// form that could hide one.
    static func forbiddenCredentialKeys(in source: String) -> [String] {
        var seen = Set<String>(), result: [String] = []
        for path in yamlKeyPaths(source) where isCredentialKey(String(path.split(separator: ".").last ?? "")) {
            if seen.insert(path).inserted { result.append(path) }
        }
        return result + unsupportedYAMLForms(in: source)
    }

    static func redactedForDisplay(_ content: String) -> String {
        // A config with credential keys cannot load, but `config show` must still
        // never print one (including multi-line block values), the webhook URL, or
        // any value that looks like a secret.
        var output: [String] = [], blockIndent: Int? = nil
        for line in content.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix(while: { $0 == " " }).count
            if let block = blockIndent {
                if trimmed.isEmpty || indent > block { continue }
                blockIndent = nil
            }
            if trimmed.hasPrefix("#") {
                let body = trimmed.drop(while: { $0 == "#" || $0 == " " })
                if let colon = body.firstIndex(of: ":"), isSecretValueKey(String(body[..<colon])) || looksLikeSecretValue(String(body[body.index(after: colon)...])) {
                    output.append(String(line.prefix(indent)) + "# (redacted comment)")
                } else { output.append(line) }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else {
                output.append(looksLikeSecretValue(trimmed.hasPrefix("- ") ? String(trimmed.dropFirst(2)) : trimmed) ? String(line.prefix(indent)) + "\"(redacted)\"" : line); continue
            }
            let keyText = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let key = keyText.hasPrefix("- ") ? String(keyText.dropFirst(2)) : keyText
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let secretKey = isSecretValueKey(key)
            guard secretKey || looksLikeSecretValue(value) || value.hasPrefix("{") else { output.append(line); continue }
            if value.hasPrefix("|") || value.hasPrefix(">") { blockIndent = indent }
            output.append(String(line[...colon]) + (value.isEmpty || value == "\"\"" ? " " + value : " \"(redacted)\""))
        }
        return output.joined(separator: "\n")
    }

    /// Jamf API client settings that older releases used on client Macs. They are
    /// ignored (never used) and reported so administrators can remove them.
    static func ignoredJamfAPIKeys(in source: String) -> [String] {
        let jamfAPI: Set<String> = ["jamf.clientid", "jamf.accountname", "jamf.computerid"]
        var result: [String] = []
        for path in yamlKeyPaths(source) {
            let lower = path.lowercased()
            if jamfAPI.contains(lower) || lower.hasPrefix("laps.") || lower.hasPrefix("jamf.laps.") || lower.hasPrefix("jamflaps."),
               !result.contains(path) { result.append(path) }
        }
        return result
    }

    // MARK: - YAML parser

    static func parse(yaml source: String) -> CLIConfig {
        var c = CLIConfig()

        func str(_ d: [String: Any], _ k: String, _ def: String = "") -> String {
            if let v = d[k] as? String   { return v }
            if let n = d[k] as? NSNumber { return n.stringValue }
            return def
        }
        func int(_ d: [String: Any], _ k: String, _ def: Int = 0) -> Int {
            if let n = d[k] as? NSNumber { return n.intValue }
            if let s = d[k] as? String, let i = Int(s) { return i }
            return def
        }
        func boo(_ d: [String: Any], _ k: String, _ def: Bool = false) -> Bool {
            if let b = d[k] as? Bool     { return b }
            if let n = d[k] as? NSNumber { return n.boolValue }
            if let s = d[k] as? String   { return s == "true" || s == "yes" }
            return def
        }

        // skipVersions: "27.3, 27.3.1" or ["27.3", "27.3.1"] (one line).
        func versionList(_ value: Any?) -> [String] {
            var text = ""
            if let v = value as? String { text = v } else if let n = value as? NSNumber { text = n.stringValue }
            text = text.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("["), text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
            return text.split(separator: ",").map { item -> String in
                var v = item.trimmingCharacters(in: .whitespaces)
                if v.count >= 2, (v.hasPrefix("\"") && v.hasSuffix("\"")) || (v.hasPrefix("'") && v.hasSuffix("'")) { v = String(v.dropFirst().dropLast()) }
                return v
            }.filter { !$0.isEmpty }
        }

        let root = parseYAMLDict(source)
        if let wall=root["compliance"] as? [String:Any] {
            c.compliance.wallpaperEnabled=boo(wall,"wallpaperEnabled",false)
            c.compliance.nonCompliantWallpaper=str(wall,"nonCompliantWallpaper",c.compliance.nonCompliantWallpaper)
            c.compliance.compliantWallpaper=str(wall,"compliantWallpaper","")
        }

        if let e = root["entra"] as? [String:Any] {
            c.entra.enabled = boo(e,"enabled",false)
            c.entra.policyID = str(e,"policyID","876")
            c.entra.startHour = int(e,"startHour",8)
            c.entra.endHour = int(e,"endHour",18)
            c.entra.weekdaysOnly = boo(e,"weekdaysOnly",true)
            c.entra.skipMeetings = boo(e,"skipMeetings",true)
            c.entra.reconOnRegistration = boo(e,"reconOnRegistration",true)
            c.entra.selfServicePath = str(e,"selfServicePath",c.entra.selfServicePath)
            c.entra.companyPortalPath = str(e,"companyPortalPath",c.entra.companyPortalPath)
            c.entra.jamfBinaryPath = str(e,"jamfBinaryPath",c.entra.jamfBinaryPath)
            c.entra.message = str(e,"message")
        }
        if let a = root["apps"] as? [String:Any] {
            c.apps.enabled = boo(a,"enabled",false)
            c.apps.approved = str(a,"approved")
            c.apps.graceDays = int(a,"graceDays",7)
            c.apps.deadline = str(a,"deadline")
            c.apps.chromeDeadline = str(a,"chromeDeadline")
            c.apps.firefoxDeadline = str(a,"firefoxDeadline")
            c.apps.vscodeDeadline = str(a,"vscodeDeadline")
            c.apps.autoUpdateClosed = boo(a,"autoUpdateClosed",false)
            c.apps.notifyHourly = boo(a,"notifyHourly",true)
            // apps.installomatorPath from older configs is ignored: PUSH installs apps itself.
            c.apps.discoverSparkle = boo(a,"discoverSparkle",true)
            c.apps.autoPatchDiscovered = boo(a,"autoPatchDiscovered",false)
            c.apps.maxDownloadMB = int(a,"maxDownloadMB",2048)
            c.apps.downloadTimeoutMinutes = int(a,"downloadTimeoutMinutes",30)
            c.apps.latestCheckHours = int(a,"latestCheckHours",6)
        }
        if let u = root["update"] as? [String: Any] {
            c.update.deadlineRecoveryEnabled=boo(u,"deadlineRecoveryEnabled",true)
            c.update.retryCountdownMinutes=int(u,"retryCountdownMinutes",10)
            c.update.retryBackoffMinutes=int(u,"retryBackoffMinutes",30)
            c.update.maxAutomaticRetriesPerDay=int(u,"maxAutomaticRetriesPerDay",3)
            c.update.allowUserUpdateRequests=boo(u,"allowUserUpdateRequests",true)
            c.update.prepareAtDeadlineWhenLoggedOut = boo(u,"prepareAtDeadlineWhenLoggedOut",true)
            c.update.targetVersion                = str(u, "targetVersion")
            c.update.macOSName                    = str(u, "macOSName", "macOS")
            c.update.releaseType                  = str(u, "releaseType", "minor")
            c.update.deadline                     = str(u, "deadline")
            c.update.automaticDeadline            = str(u, "automaticDeadline")
            c.update.automaticDeadlineTarget      = str(u, "automaticDeadlineTarget")
            c.update.deadlineTarget               = str(u, "deadlineTarget")
            c.update.maxDeferrals                 = int(u, "maxDeferrals", 5)
            c.update.nudgeIntervalSeconds         = int(u, "nudgeIntervalSeconds", 3600)
            c.update.toastIntervalSeconds         = int(u, "toastIntervalSeconds", 3600)
            c.update.silentInstallAfterDeadline   = boo(u, "silentInstallAfterDeadline", false)
            c.update.autoInstallAfterDeadline     = boo(u, "autoInstallAfterDeadline",    true)
            c.update.forceRestartAfterInstall     = boo(u, "forceRestartAfterInstall", false)
            c.update.requirePasswordOnAppleSilicon = boo(u, "requirePasswordOnAppleSilicon", true)
            c.update.selfUpdateURL                = str(u, "selfUpdateURL",                "")
            c.update.teamID                       = str(u, "teamID", str(u, "team_id", ""))
        }

        if let u = root["ui"] as? [String: Any] {
            c.ui.menuBarEnabled=boo(u,"menuBarEnabled",true)
            c.ui.appName                  = str(u, "appName",   c.ui.appName)
            c.ui.orgName                  = str(u, "orgName",   "")
            c.ui.accentColorHex           = str(u, "accentColorHex", "#0A84FF")
            c.ui.logoPath                 = str(u, "logoPath",  "")
            c.ui.sfSymbolName             = str(u, "sfSymbolName", "")
            c.ui.popupBackgroundStyle = str(u, "popupBackgroundStyle", "solid")
            c.ui.popupOpacityPercent = min(100, max(55, int(u, "popupOpacityPercent", 85)))
            c.ui.popupWidth               = int(u, "popupWidth", 500)
            c.ui.itContactEmail           = str(u, "itContactEmail", "")
            c.ui.itContactPhone           = str(u, "itContactPhone", "")
            c.ui.helpURL                  = str(u, "helpURL",   "")
            c.ui.hardBlockFullscreen      = boo(u, "hardBlockFullscreen", false)
            c.ui.minorMessage             = str(u, "minorMessage",            c.ui.minorMessage)
            c.ui.majorMessage             = str(u, "majorMessage",            c.ui.majorMessage)
            c.ui.deadlineMessage          = str(u, "deadlineMessage",         c.ui.deadlineMessage)
            c.ui.downloadHeader = str(u, "downloadHeader", c.ui.downloadHeader)
            c.ui.downloadTitle = str(u, "downloadTitle", c.ui.downloadTitle)
            c.ui.downloadingMessage = str(u, "downloadingMessage", c.ui.downloadingMessage)
            c.ui.downloadFooter = str(u, "downloadFooter", c.ui.downloadFooter)
            c.ui.installingMessage        = str(u, "installingMessage",       c.ui.installingMessage)
            c.ui.alreadyUpToDateMessage   = str(u, "alreadyUpToDateMessage",  c.ui.alreadyUpToDateMessage)
            c.ui.forcedInstallMessage     = str(u, "forcedInstallMessage",    c.ui.forcedInstallMessage)
            c.ui.forcedInstallNotice      = str(u, "forcedInstallNotice",     c.ui.forcedInstallNotice)
            c.ui.installMinorButtonLabel  = str(u, "installMinorButtonLabel", c.ui.installMinorButtonLabel)
            c.ui.installMajorButtonLabel  = str(u, "installMajorButtonLabel", c.ui.installMajorButtonLabel)
            c.ui.deferButtonLabel         = str(u, "deferButtonLabel",        c.ui.deferButtonLabel)
        }

        if let t = root["toast"] as? [String: Any] {
            c.toast.position           = str(t, "position",           "topRight")
            c.toast.width              = int(t, "width",              360)
            c.toast.screenMargin       = int(t, "screenMargin",       16)
            c.toast.cornerRadius       = int(t, "cornerRadius",       16)
            c.toast.showCloseButton    = boo(t, "showCloseButton",    true)
            c.toast.showDeferButton    = boo(t, "showDeferButton",    true)
            c.toast.installButtonLabel = str(t, "installButtonLabel", "Install Now")
            c.toast.deferButtonLabel   = str(t, "deferButtonLabel",   "Later")
            c.toast.soundName          = str(t, "soundName",          "Funk")
        }

        if let p = root["preflight"] as? [String: Any] {
            c.preflight.powerCheckTimeoutMinutes = int(p, "powerCheckTimeoutMinutes", 5)
            c.preflight.minDiskSpaceGB           = int(p, "minDiskSpaceGB",           25)
            c.preflight.diskSpaceLearnMoreURL    = str(p, "diskSpaceLearnMoreURL",    "")
            c.preflight.minBatteryPercent        = int(p, "minBatteryPercent",        0)
            c.preflight.checkNetworkReachability = boo(p, "checkNetworkReachability", true)
            c.preflight.skipOnVPN                = boo(p, "skipOnVPN",                false)
        }

        if let a = root["auto"] as? [String: Any] {
            c.auto.trackLatest          = boo(a, "trackLatest", false)
            c.auto.holdAtTarget         = boo(a, "holdAtTarget", false)
            c.auto.skipVersions         = versionList(a["skipVersions"])
            c.auto.useMist              = boo(a, "useMist", true)
            c.auto.enabled              = boo(a, "enabled",   true)
            c.auto.minorOnly            = boo(a, "minorOnly", false)
            c.auto.skipBetas            = boo(a, "skipBetas", true)
            c.auto.minorDeadlineDays    = int(a, "minorDeadlineDays", 5)
            c.auto.majorDeadlineDays    = int(a, "majorDeadlineDays", 7)
            c.auto.minorMaxDeferrals    = int(a, "minorMaxDeferrals", 5)
            c.auto.majorMaxDeferrals    = int(a, "majorMaxDeferrals", 7)
            c.auto.adminWebhookURL      = str(a, "adminWebhookURL",   "")
            c.auto.notifyAdminOnDetection       = boo(a, "notifyAdminOnDetection",    false)
            c.auto.notifyOnDeadlineHit          = boo(a, "notifyOnDeadlineHit",        true)
            c.auto.notifyOnDeferralExhausted    = boo(a, "notifyOnDeferralExhausted",  true)
            c.auto.notifyOnInstallComplete      = boo(a, "notifyOnInstallComplete",    true)
            c.auto.autoInstallNonSystemUpdates  = boo(a, "autoInstallNonSystemUpdates", true)
            c.auto.enforceMinimumMajorVersion   = int(a, "enforceMinimumMajorVersion", 0)
            c.auto.maximumMajorVersion = int(a, "maximumMajorVersion", 0)
        }

        if let s = root["schedule"] as? [String: Any] {
            c.schedule.respectAlertWindow = boo(s,"respectAlertWindow",false)
            c.schedule.alertStartHour                 = int(s, "alertStartHour",                8)
            c.schedule.alertEndHour                   = int(s, "alertEndHour",                  18)
            c.schedule.skipWeekends                   = boo(s, "skipWeekends",                  true)
            c.schedule.skipDuringMeetings             = boo(s, "skipDuringMeetings",            true)
            c.schedule.skipOnVPN                      = boo(s, "skipOnVPN",                     false)
            c.schedule.skipInstallDuringScreenShare   = boo(s, "skipInstallDuringScreenShare",  true)
        }

        if let d = root["ddm"] as? [String: Any] {
            c.ddm.enabled = boo(d, "enabled", true)
            c.ddm.graceDays = min(365, max(0, int(d, "graceDays", 3)))
        }

        if let u = root["uptime"] as? [String: Any] {
            c.uptime.enabled                    = boo(u, "enabled",                    true)
            c.uptime.warningThresholdDays       = int(u, "warningThresholdDays",       14)
            c.uptime.forceThresholdDays         = int(u, "forceThresholdDays",         20)
            c.uptime.maxDeferrals               = int(u, "maxDeferrals",               3)
            c.uptime.promptIntervalDays         = int(u, "promptIntervalDays",         1)
            c.uptime.forceTimerSeconds          = int(u, "forceTimerSeconds",          600)
            c.uptime.skipDuringMeeting          = boo(u, "skipDuringMeeting",          true)
            c.uptime.skipIfOSUpdateImminentDays = int(u, "skipIfOSUpdateImminentDays", 3)
        }

        if let j = root["jamf"] as? [String: Any] {
            c.jamf.url                = str(j, "url",                "")
            c.jamf.eaName             = str(j, "eaName",             "OS Update Compliance")
            c.jamf.binaryPath         = str(j, "binaryPath",         "/usr/local/jamf/bin/jamf")
            c.jamf.reportEAAfterCheck = boo(j, "reportEAAfterCheck", true)
        }
        // Jamf API client settings (jamf.clientId, jamf.accountName, laps:) are
        // deliberately not read. See ignoredJamfAPIKeys.

        if let a = root["auth"] as? [String: Any] {
            c.auth.promptUserForInstall = boo(a, "promptUserForInstall", false)
            c.auth.localAccount  = str(a, "localAccount",  "")
            c.auth.credentialSources = str(a, "credentialSources", "")
        }

        if let b = root["broker"] as? [String: Any] {
            c.broker.url               = str(b, "url", "")
            c.broker.caCertificatePath = str(b, "caCertificatePath", "")
            c.broker.identityLabel     = str(b, "identityLabel", "")
            c.broker.campaignID        = str(b, "campaignID", "")
            c.broker.timeoutSeconds    = int(b, "timeoutSeconds", 20)
        }

        if let s = (root["selfUpdate"] ?? root["self_update"]) as? [String: Any] {
            c.selfUpdate.enabled = boo(s, "enabled", false)
        }

        if let l = root["logging"] as? [String: Any] {
            c.logging.maxLogSizeMB   = int(l, "maxLogSizeMB",   10)
            c.logging.maxRotatedLogs = int(l, "maxRotatedLogs", 5)
        }

        if let d = root["debug"] as? [String: Any] {
            c.debug.dryRun                   = boo(d, "dryRun",                   false)
            c.debug.testToastIntervalMinutes = int(d, "testToastIntervalMinutes", 0)
            c.debug.testNudgeIntervalMinutes = int(d, "testNudgeIntervalMinutes", 0)
        }

        return c
    }

    // MARK: - Minimal YAML dict parser

    /// Strip only YAML comments outside quotes. Keep URL fragments, color hashes,
    /// escaped quotes, and doubled apostrophes inside quoted values intact.
    static func yamlScalarText(_ raw:String)->String {
        let chars=Array(raw);var quote:Character?=nil;var escaped=false;var i=0;var end=chars.count
        while i<chars.count {
            let char=chars[i]
            if let active=quote {
                if active == "\"" {
                    if escaped {escaped=false;i+=1;continue}
                    if char == "\\" {escaped=true;i+=1;continue}
                }
                if char==active {
                    if active == "'",i+1<chars.count,chars[i+1]=="'" {i+=2;continue}
                    quote=nil
                }
            }else if char == "#",i==0 || chars[i-1].isWhitespace {end=i;break}
            else if (char == "\"" || char == "'"),i==0 || chars[i-1].isWhitespace {quote=char}
            i+=1
        }
        return String(chars[..<end]).trimmingCharacters(in:.whitespaces)
    }

    static func parseYAMLDict(_ source: String) -> [String: Any] {
        var root:           [String: Any]           = [:]
        var sections:       [String: [String: Any]] = [:]
        var currentSection: String                  = ""
        var nestedIndent:   Int?                    = nil

        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let indent = line.prefix(while: { $0 == " " }).count
            // A nested block or block list ("  skipVersions:" then "    - 27.3") is not a
            // PUSH setting. Skip it; treating it as a new top-level section silently
            // dropped every later key of the real section (minorOnly, trackLatest, ...).
            if let nested = nestedIndent {
                if indent > nested || (indent == nested && trimmed.hasPrefix("- ")) { continue }
                nestedIndent = nil
            }
            if indent > 0 && trimmed.hasSuffix(":") && !trimmed.contains(": ") { nestedIndent = indent; continue }

            if trimmed.hasSuffix(":") && !trimmed.contains(": ") {
                currentSection = String(trimmed.dropLast())
                if sections[currentSection] == nil { sections[currentSection] = [:] }
                root[currentSection] = sections[currentSection]!
                continue
            }

            guard trimmed.contains(":") else { continue }
            let parts = trimmed.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key   = String(parts[0]).trimmingCharacters(in: .whitespaces)
            var value = String(parts[1]).trimmingCharacters(in: .whitespaces)

            value = yamlScalarText(value)
            if value.hasPrefix("\""),value.hasSuffix("\""),let data=value.data(using:.utf8),let decoded=try? JSONDecoder().decode(String.self,from:data) {
                sections[currentSection,default:[:]][key]=decoded
                if indent>0 && !currentSection.isEmpty {root[currentSection]=sections[currentSection]!}else{root[key]=decoded}
                continue
            }
            if value.count>=2,value.hasPrefix("'"),value.hasSuffix("'") {
                let decoded=String(value.dropFirst().dropLast()).replacingOccurrences(of:"''",with:"'")
                if indent>0 && !currentSection.isEmpty {sections[currentSection,default:[:]][key]=decoded;root[currentSection]=sections[currentSection]!}else{root[key]=decoded}
                continue
            }

            let parsed: Any
            if      value == "true"       { parsed = true  }
            else if value == "false"      { parsed = false }
            else if let i = Int(value)    { parsed = i     }
            else if let d = Double(value) { parsed = d     }
            else                          { parsed = value }

            if indent > 0 && !currentSection.isEmpty {
                sections[currentSection, default: [:]][key] = parsed
                root[currentSection] = sections[currentSection]!
            } else if indent == 0 {
                root[key] = parsed
            }
        }
        return root
    }

    // MARK: - Computed helpers

    var isMajor: Bool { update.releaseType == "major" }

    /// True when the explicit update.deadline governs the current target. An override
    /// belongs to one target (update.deadlineTarget, or the configured target when
    /// that is empty); a newer target discovered later gets its automatic window.
    /// An override that is not a date is ignored (the automatic deadline applies) and
    /// reported by auto-check, status and config validate, so a typo never turns
    /// enforcement off.
    var deadlineOverrideApplies: Bool {
        guard !update.deadline.isEmpty, !invalidDeadlineOverride else { return false }
        return update.deadlineTarget.isEmpty || CLIConfig.sameTargetVersion(update.deadlineTarget, update.targetVersion)
    }

    /// update.deadline is set but is not an ISO 8601 date, time and time zone.
    var invalidDeadlineOverride: Bool {
        !update.deadline.isEmpty && ISO8601DateFormatter().date(from: update.deadline) == nil
    }

    var effectiveDeadline: String {
        if deadlineOverrideApplies { return update.deadline }
        return update.automaticDeadlineTarget == update.targetVersion ? update.automaticDeadline : ""
    }

    /// "27.2" and "27.2.0" name the same release; non-numeric text compares exactly.
    static func sameTargetVersion(_ lhs: String, _ rhs: String) -> Bool {
        func parts(_ text: String) -> [Int]? {
            let pieces = text.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
            var numbers: [Int] = []
            for piece in pieces {
                guard let value = Int(piece), value >= 0 else { return nil }
                numbers.append(value)
            }
            while numbers.count > 1 && numbers.last == 0 { numbers.removeLast() }
            return numbers.isEmpty ? nil : numbers
        }
        guard let a = parts(lhs), let b = parts(rhs) else { return lhs == rhs }
        return a == b
    }

    var isPastDeadline: Bool {
        guard !effectiveDeadline.isEmpty else { return false }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withDashSeparatorInDate,
                             .withColonSeparatorInTime]
        guard let d = fmt.date(from: effectiveDeadline)
               ?? ISO8601DateFormatter().date(from: effectiveDeadline)
        else { return false }
        return Date() > d
    }

    /// Returns seconds for toast interval (test mode override or real 1h)
    var toastIntervalSeconds: TimeInterval {
        if debug.testToastIntervalMinutes > 0 {
            return TimeInterval(debug.testToastIntervalMinutes * 60)
        }
        return TimeInterval(update.toastIntervalSeconds)
    }

    /// Returns seconds for nudge interval (test mode override or real 24h)
    var nudgeIntervalSeconds: TimeInterval {
        if debug.testNudgeIntervalMinutes > 0 {
            return TimeInterval(debug.testNudgeIntervalMinutes * 60)
        }
        return 24 * 3600
    }
}

/// Thrown by CLIConfig.load when YAML contains credential-bearing keys.
/// The message lists key paths only; values are never read into the message.
struct CLIConfigCredentialError: Error, LocalizedError, CustomStringConvertible {
    let path: String
    let keys: [String]
    var description: String {
        "Refusing to load \(path): plain-text credentials are not allowed in PUSH configuration. "
        + "Remove these keys or unsupported YAML forms: \(keys.joined(separator: ", ")). "
        + "Use user authorization (auth.promptUserForInstall / auth.credentialSources) or a credential broker; "
        + "a managed local admin password belongs in the System Keychain (push-cli auth set-password), never in YAML."
    }
    var errorDescription: String? { description }
}
