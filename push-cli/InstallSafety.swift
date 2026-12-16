// PUSH - Proactive Update Scheduling Helper
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS

import Foundation
import Darwin
import Security

/// Validate product OS metadata, never the installer's unrelated bundle version.
enum InstallerValidation {
    /// All install paths use the same search before and after downloading.
    /// Mist writes into the managed cache; softwareupdate writes /Applications.
    static func findForInstall(target:String,managedRoot:String=managedBase,applications:String="/Applications")->String? {
        find(in:[managedRoot+"/downloads",applications],target:target)
    }
    static func productVersion(in plist: URL) -> String? {
        guard let data = try? Data(contentsOf: plist),
              let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = object as? [String: Any] else { return nil }
        if let image = dict["System Image Info"] as? [String: Any],
           let version = image["version"] as? String, numericOSVersion(version) != nil { return version }
        if let assets = dict["Assets"] as? [[String: Any]] {
            let versions = Set(assets.compactMap { $0["OSVersion"] as? String }.filter { numericOSVersion($0) != nil })
            if versions.count == 1 { return versions.first }
        }
        return nil
    }
    static func matches(_ installer: String, target: String) -> Bool {
        guard numericOSVersion(target) != nil,
              FileManager.default.isExecutableFile(atPath: installer + "/Contents/Resources/startosinstall") else { return false }
        let base = URL(fileURLWithPath: installer)
        for name in ["Contents/SharedSupport/InstallInfo.plist", "Contents/Resources/InstallInfo.plist"] {
            if let version = productVersion(in: base.appendingPathComponent(name)) { return sameOSVersion(version, target) }
        }
        // Modern installers hold MobileAsset product metadata in SharedSupport.dmg.
        let dmg = base.appendingPathComponent("Contents/SharedSupport/SharedSupport.dmg").path
        guard FileManager.default.fileExists(atPath: dmg) else { return false }
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("push-metadata-" + UUID().uuidString)
        do { try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700]) } catch { return false }
        defer { try? FileManager.default.removeItem(at: mount) }
        let (_, status) = runDirect("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, dmg])
        guard status == 0 else { return false }
        defer { _ = runDirect("/usr/bin/hdiutil", ["detach", mount.path]) }
        guard let files = FileManager.default.enumerator(at: mount, includingPropertiesForKeys: nil) else { return false }
        var versions = Set<String>()
        for case let file as URL in files where ["xml", "plist"].contains(file.pathExtension) {
            if file.lastPathComponent.contains("MacSoftwareUpdate"), let version = productVersion(in: file) { versions.insert(version) }
        }
        return versions.count == 1 && versions.first.map { sameOSVersion($0, target) } == true
    }
    static func find(in directories: [String], target: String) -> String? {
        for directory in directories {
            guard let files = FileManager.default.enumerator(at: URL(fileURLWithPath: directory),
                includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in files {
                if url.pathExtension == "app" {
                    files.skipDescendants()
                    if url.lastPathComponent.hasPrefix("Install"), matches(url.path, target: target) { return url.path }
                }
            }
        }
        return nil
    }
}

func currentBootTimestamp() -> Double? {
    var boot = timeval(), size = MemoryLayout<timeval>.stride
    guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return nil }
    return Double(boot.tv_sec)
}

extension CLIDeferralState {
    mutating func beginInstallation(target: String, running: String, boot: Double?, origin:String?=nil) {
        installOrigin=origin
        installStartedAt = Date()
        installOwnerPID = getpid()
        lastSeenVersion = running
        installTargetVersion = target
        installBootTimestamp = boot
        installStarted = true
        installCompleted = false
    }
    mutating func failInstallation() {
        installStarted = false
        installCompleted = false
        installTargetVersion = nil
        installBootTimestamp = nil
        installStartedAt = nil
        installOwnerPID = nil
    }
    /// Returns true only for a verified completion; an unsuccessful reboot releases retries.
    mutating func reconcileInstallation(running: String, boot: Double?, fallbackTarget: String) -> Bool {
        guard installStarted, !installCompleted else { return false }
        let rebooted = installBootTimestamp.flatMap { previous in boot.map { abs($0 - previous) > 1 } } ?? (running != lastSeenVersion)
        guard rebooted else { return false }
        let target = installTargetVersion ?? fallbackTarget
        if numericOSVersion(running) != nil, numericOSVersion(target) != nil,
           versionGTE(running, target), running != lastSeenVersion {
            installStarted = false
            installCompleted = true
            return true
        }
        failInstallation()
        return false
    }
}

func preparePushRuntime() -> Bool {
    let path = "/private/var/run/com.push"
    if mkdir(path, 0o755) != 0 && errno != EEXIST { return false }
    var info = stat()
    return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
        && info.st_uid == 0 && (info.st_mode & 0o022) == 0
}

// MARK: - Discovery policy and installation health
// Developer: Sebastian Santos

enum DiscoveryPolicy {
    static func deadline(config: CLIConfig, target: String, isMajor: Bool, firstSeen: Date) -> String {
        if !config.update.deadline.isEmpty { return config.update.deadline }
        if sameOSVersion(config.update.automaticDeadlineTarget, target), ISO8601DateFormatter().date(from: config.update.automaticDeadline) != nil {
            return config.update.automaticDeadline
        }
        let days = max(1, min(365, isMajor ? config.auto.majorDeadlineDays : config.auto.minorDeadlineDays))
        let date = Calendar(identifier: .gregorian).date(byAdding: .day, value: days, to: firstSeen) ?? firstSeen.addingTimeInterval(Double(days) * 86400)
        return ISO8601DateFormatter().string(from: date)
    }
    static func eligible(version: String, beta: Bool, current: String, config: CLIConfig) -> Bool {
        guard numericOSVersion(version) != nil, !versionGTE(current, version),
              !(config.auto.skipBetas && beta), !config.auto.skipVersions.contains(where: { $0 == version || sameOSVersion($0, version) }) else { return false }
        let currentMajor = Int(current.split(separator: ".").first ?? "0") ?? 0
        let targetMajor = Int(version.split(separator: ".").first ?? "0") ?? 0
        if config.auto.maximumMajorVersion>0 && targetMajor>config.auto.maximumMajorVersion {return false}
        if currentMajor < config.auto.enforceMinimumMajorVersion && targetMajor < config.auto.enforceMinimumMajorVersion { return false }
        // Explicit minimum-major enforcement is an exception to the minor-only ceiling.
        let ceiling = max(currentMajor, config.auto.enforceMinimumMajorVersion)
        return !config.auto.minorOnly || targetMajor <= ceiling
    }

    /// How discovery treats update.targetVersion on this Mac.
    enum TargetMode: Equatable {
        /// auto.trackLatest, minimum-major enforcement, or no saved target: pick the best eligible release.
        case discover
        /// The configured target is not installed yet: prompt for it (with its own deadline).
        case fixedTarget(String)
        /// The target is installed and auto.holdAtTarget is set: stay silent while compliant.
        case holding(String)
        /// The target is installed: keep the Mac current within macOS `major` (never a major upgrade).
        case continuing(target: String, major: Int)
    }

    /// A fixed target is a minimum. Once it is installed PUSH keeps discovering newer
    /// releases within the Mac's macOS major, unless auto.holdAtTarget is true.
    /// Major upgrades stay opt-in through auto.trackLatest with auto.minorOnly false
    /// (or auto.enforceMinimumMajorVersion); minorOnly false alone never allows one here.
    static func targetMode(config: CLIConfig, current: String) -> TargetMode {
        let currentMajor = numericOSVersion(current)?.first ?? 0
        let target = config.update.targetVersion
        if config.auto.trackLatest || target.isEmpty || config.auto.enforceMinimumMajorVersion > currentMajor { return .discover }
        guard versionGTE(current, target) else { return .fixedTarget(target) }
        if config.auto.holdAtTarget { return .holding(target) }
        return .continuing(target: target, major: currentMajor)
    }

    /// Policy used to choose the next release after a fixed target was reached:
    /// minor updates within `major`, under any lower generation ceiling, with the
    /// admin's skipVersions, skipBetas and other rules unchanged.
    static func continuationPolicy(_ config: CLIConfig, major: Int) -> CLIConfig {
        var policy = config
        policy.auto.minorOnly = true
        let ceiling = config.auto.maximumMajorVersion
        policy.auto.maximumMajorVersion = ceiling > 0 ? min(ceiling, major) : major
        return policy
    }

    /// The eligibility policy for this mode (continuation narrows it to the major).
    static func eligibilityPolicy(_ config: CLIConfig, current: String) -> CLIConfig {
        if case .continuing(_, let major) = targetMode(config: config, current: current) { return continuationPolicy(config, major: major) }
        return config
    }

    /// What a newer target inherits from the previous target's deadline.
    struct DeadlineCarry: Equatable {
        /// update.deadlineTarget to save (the version the explicit override belongs to).
        var deadlineTarget: String
        /// update.automaticDeadline to save for the new target.
        var automaticDeadline: String
        /// The previous target whose deadline the new target keeps; nil: a fresh window.
        var carriedFrom: String? = nil
        /// The deadline the new target keeps (explicit or automatic); empty: none.
        var carriedDeadline: String = ""
        /// The previous target was not installed and had a valid deadline: the new
        /// target continues its deferral count instead of starting fresh.
        var previousUnmet: Bool = false
        /// That previous deadline had already passed.
        var overdue: Bool = false
    }

    /// Parses a deadline exactly the way the engine enforces it (isPastDeadline,
    /// config set): ISO 8601 with time zone, no fractional seconds. A value the engine
    /// would not enforce is never carried to a newer target.
    static func deadlineDate(_ text: String) -> Date? {
        guard !text.isEmpty else { return nil }
        return ISO8601DateFormatter().date(from: text)
    }

    /// The deadline rule when discovery replaces the configured target with `newTarget`.
    ///
    /// - The previous target was installed, or there was no previous target or no
    ///   valid previous deadline: the new target gets a fresh automatic window
    ///   (`newAutomatic`). An explicit override stays bound to the target it was set
    ///   for; without a previous target a future override applies to the first
    ///   discovered release and an expired one does not.
    /// - The new target is older than the previous target AND the admin's policy now
    ///   excludes the previous target (e.g. a 28.0 requirement dropped to 27.3 with
    ///   minorOnly or maximumMajorVersion, or the release added to skipVersions):
    ///   nothing is carried. The override stays bound to the previous target and the
    ///   new target gets its own automatic window; deferrals start fresh.
    /// - The new target is older but the policy still allows the previous target (it
    ///   left the catalog: a pulled release or a catalog flip-flop 27.4 -> 27.3 -> 27.4):
    ///   discovery, not IT, changed the target, so the unmet-target rule below applies
    ///   and a late Mac never gains a later deadline or fresh deferrals. IT resets on
    ///   purpose with `config set update.targetVersion`, a later update.deadline or a
    ///   policy change that excludes the previous target.
    /// - The previous target was NOT installed: the new target keeps the earlier of
    ///   (previous effective deadline, new automatic deadline). A previous deadline
    ///   that already passed therefore stays in force, so a late Mac stays overdue and
    ///   enforcement now asks for the newest release. An explicit override follows the
    ///   new target (update.deadlineTarget = newTarget); an automatic deadline is
    ///   saved as the new target's automatic deadline.
    static func carryDeadline(config: CLIConfig, newTarget: String, newAutomatic: String, current: String, now: Date = Date()) -> DeadlineCarry {
        let bound = config.update.deadlineTarget
        let previous = config.update.targetVersion
        var fresh = DeadlineCarry(deadlineTarget: bound, automaticDeadline: newAutomatic)
        guard !sameOSVersion(previous, newTarget), !(previous == newTarget) else { return fresh }
        let explicit = config.deadlineOverrideApplies
        // A move to an OLDER target is a fresh window only when the admin's policy now
        // excludes the previous target; a release that merely left the catalog keeps
        // the late state (see above). The beta flag of the previous target is not
        // known here, so a skipBetas change alone keeps the late state (the safe side).
        if !previous.isEmpty, versionGTE(previous, newTarget),
           !eligible(version: previous, beta: false, current: current, config: eligibilityPolicy(config, current: current)) {
            if explicit { fresh.deadlineTarget = previous }
            return fresh
        }
        if previous.isEmpty || versionGTE(current, previous) {
            // Met (or nothing to meet): an override stays with the target it belongs to.
            if explicit {
                let future = deadlineDate(config.update.deadline).map { $0 > now } ?? false
                fresh.deadlineTarget = previous.isEmpty ? (future ? newTarget : current) : previous
            }
            return fresh
        }
        // The previous target is not installed.
        let earlier = config.effectiveDeadline
        guard let earlierDate = deadlineDate(earlier) else {
            // No valid previous deadline: nothing to carry.
            if explicit { fresh.deadlineTarget = previous }
            return fresh
        }
        let overdue = earlierDate <= now
        let newDate = deadlineDate(newAutomatic)
        let keepEarlier = newDate.map { earlierDate <= $0 } ?? true
        var result = fresh
        result.previousUnmet = true
        result.overdue = overdue
        if explicit {
            result.deadlineTarget = keepEarlier ? newTarget : previous
        } else if keepEarlier {
            // Normalized so later checks reuse it instead of generating a new window.
            result.automaticDeadline = ISO8601DateFormatter().string(from: earlierDate)
        }
        if keepEarlier {
            result.carriedFrom = previous
            result.carriedDeadline = explicit ? config.update.deadline : result.automaticDeadline
        }
        return result
    }

    /// The update.deadlineTarget to save when discovery replaces the configured target
    /// with `newTarget` (see carryDeadline). Without `newAutomatic` an explicit
    /// override of an uninstalled target always follows the newer target.
    static func deadlineBinding(config: CLIConfig, newTarget: String, current: String, now: Date = Date(), newAutomatic: String = "") -> String {
        guard !config.update.deadline.isEmpty else { return config.update.deadlineTarget }
        return carryDeadline(config: config, newTarget: newTarget, newAutomatic: newAutomatic, current: current, now: now).deadlineTarget
    }

    /// The configuration discovery saves for `target`: the same fields the YAML writer
    /// updates, with the deadline carried over or freshly generated (see carryDeadline).
    static func adopt(config: CLIConfig, target: String, name: String, isMajor: Bool, current: String,
                      firstSeen: Date, now: Date = Date()) -> (config: CLIConfig, changed: Bool, carry: DeadlineCarry) {
        var cfg = config
        let changed = !sameOSVersion(config.update.targetVersion, target)
        var automatic = config
        automatic.update.deadline = ""
        let generated = deadline(config: automatic, target: target, isMajor: isMajor, firstSeen: firstSeen)
        var carry = DeadlineCarry(deadlineTarget: config.update.deadlineTarget, automaticDeadline: generated)
        if changed {
            carry = carryDeadline(config: config, newTarget: target, newAutomatic: generated, current: current, now: now)
            if !config.update.deadline.isEmpty { cfg.update.deadlineTarget = carry.deadlineTarget }
        }
        cfg.update.targetVersion = target
        cfg.update.macOSName = name
        cfg.update.releaseType = isMajor ? "major" : "minor"
        cfg.update.automaticDeadline = carry.automaticDeadline
        cfg.update.automaticDeadlineTarget = target
        if changed { cfg.update.maxDeferrals = isMajor ? config.auto.majorMaxDeferrals : config.auto.minorMaxDeferrals }
        return (cfg, changed, carry)
    }

    /// The deferral count a newly adopted target starts with. A fresh window starts at
    /// zero. A target that inherited an unmet previous target's deadline keeps the
    /// count; when that deadline had already passed the budget stays exhausted.
    static func deferralsAfterAdoption(carry: DeadlineCarry, previousCount: Int, maxDeferrals: Int) -> Int {
        guard carry.previousUnmet else { return 0 }
        return carry.overdue ? max(previousCount, maxDeferrals) : previousCount
    }

    /// The record status shows for a carried deadline. A chain (27.2.1 -> 27.3 -> 27.4
    /// while still on 27.2) keeps naming the release the deadline was first set for.
    static func carryRecord(carry: DeadlineCarry, newTarget: String, existing: CLIDeadlineCarry?) -> CLIDeadlineCarry? {
        guard let from = carry.carriedFrom else { return nil }
        var origin = from
        if let earlier = existing, sameOSVersion(earlier.target, from) || earlier.target == from,
           deadlineDate(earlier.deadline) == deadlineDate(carry.carriedDeadline) {
            origin = earlier.origin
        }
        return CLIDeadlineCarry(origin: origin, target: newTarget, deadline: carry.carriedDeadline, overdue: carry.overdue)
    }

    /// The carried-deadline record that still describes this configuration, if any.
    static func activeCarry(config: CLIConfig, state: CLIDeferralState) -> CLIDeadlineCarry? {
        guard let carry = state.deadlineCarry, !carry.origin.isEmpty,
              sameOSVersion(carry.target, config.update.targetVersion),
              let carried = deadlineDate(carry.deadline), let effective = deadlineDate(config.effectiveDeadline),
              carried == effective else { return nil }
        return carry
    }

    /// IT extended a late Mac: the configured target inherited an overdue deadline (so
    /// its deferrals were used up), and update.deadline is now a valid date in the
    /// future that applies to that target and differs from the carried deadline, while
    /// the target is still not installed. Returns the updated carry record (no longer
    /// overdue, `extendedTo` set); nil in every other case, where the normal deferral
    /// rules apply (an unchanged redeploy, a past date, a Mac that was not overdue).
    static func lateMacExtension(config: CLIConfig, state: CLIDeferralState, current: String, now: Date = Date()) -> CLIDeadlineCarry? {
        let target = config.update.targetVersion
        guard let carry = state.deadlineCarry, carry.overdue, !target.isEmpty,
              sameOSVersion(carry.target, target) || carry.target == target,
              !versionGTE(current, target), config.deadlineOverrideApplies,
              let extended = deadlineDate(config.update.deadline), extended > now,
              deadlineDate(carry.deadline) != extended else { return nil }
        var restored = carry
        restored.overdue = false
        restored.extendedTo = config.update.deadline
        return restored
    }

    /// The state after IT extended a late Mac (see lateMacExtension): the deferral
    /// count restarts at zero for the configured target. nil when nothing changes.
    static func restoringDeferrals(state: CLIDeferralState, config: CLIConfig, current: String, now: Date = Date()) -> CLIDeferralState? {
        guard let restored = lateMacExtension(config: config, state: state, current: current, now: now) else { return nil }
        var updated = state
        updated.deadlineCarry = restored
        updated.deferralCount = 0
        updated.deferralTarget = config.update.targetVersion
        return updated
    }

    /// The extension record that still describes this configuration, for status.
    static func activeExtension(config: CLIConfig, state: CLIDeferralState) -> CLIDeadlineCarry? {
        guard let carry = state.deadlineCarry, let extended = carry.extendedTo,
              sameOSVersion(carry.target, config.update.targetVersion) || carry.target == config.update.targetVersion,
              config.deadlineOverrideApplies,
              let saved = deadlineDate(extended), let applied = deadlineDate(config.update.deadline),
              saved == applied else { return nil }
        return carry
    }

    /// "(extended by IT — 27.2.1 missed its deadline; deferrals restored)" for status.
    static func extensionNote(_ carry: CLIDeadlineCarry) -> String {
        "extended by IT \u{2014} \(carry.origin) missed its deadline \(carry.deadline); deferrals restored for \(carry.target)"
    }

    /// One line for logs and command output when the deferral budget is restored.
    static func extensionMessage(_ carry: CLIDeadlineCarry, maxDeferrals: Int) -> String {
        "IT set a later deadline \(carry.extendedTo ?? "") for macOS \(carry.target): deferrals restored (0 of \(maxDeferrals) used). "
            + "The deadline carried over from \(carry.origin) (\(carry.deadline)) had passed and its deferrals were used up."
    }

    /// "(carried over — 27.2.1 was not installed by its deadline)" for status and logs.
    static func carryNote(_ carry: CLIDeadlineCarry) -> String {
        carry.overdue
            ? "carried over \u{2014} \(carry.origin) was not installed by its deadline"
            : "carried over from \(carry.origin) \u{2014} it was not installed yet when \(carry.target) arrived"
    }

    /// Deferrals belong to one target: a different target (discovered or set by the
    /// admin) starts with a fresh count. The same target rediscovered after a config
    /// redeploy keeps its count. State without a record resets only on a discovery change.
    static func startsFreshDeferrals(counted: String?, target: String, changed: Bool) -> Bool {
        guard let counted else { return changed }
        return !sameOSVersion(counted, target)
    }

    /// One line for status, validate and logs.
    static func describe(config: CLIConfig, current: String) -> String {
        let currentMajor = numericOSVersion(current)?.first ?? 0
        switch targetMode(config: config, current: current) {
        case .discover:
            if config.auto.enforceMinimumMajorVersion > currentMajor && !config.auto.trackLatest {
                return "Upgrade to macOS \(config.auto.enforceMinimumMajorVersion) (enforceMinimumMajorVersion)"
            }
            if config.auto.trackLatest {
                if config.auto.maximumMajorVersion > 0 { return "Latest within macOS \(config.auto.maximumMajorVersion) (trackLatest)" }
                return config.auto.minorOnly ? "Latest in current major (trackLatest)" : "Latest compatible macOS, including major upgrades (trackLatest)"
            }
            return "No saved target; discovering within policy"
        case .fixedTarget(let target):
            let major = numericOSVersion(target)?.first ?? currentMajor
            return config.auto.holdAtTarget
                ? "Target \(target) not installed yet; then holding at \(target) (holdAtTarget)"
                : "Target \(target) not installed yet; then keeping current within macOS \(major)"
        case .holding(let target):
            return "Holding at \(target) (holdAtTarget)"
        case .continuing(let target, let major):
            return "Fixed target \(target) reached \u{2192} keeping current within macOS \(major)"
        }
    }

    /// Where the effective deadline comes from, for status and discovery output.
    static func deadlineSource(config: CLIConfig, carry: CLIDeadlineCarry? = nil) -> String {
        if let carry {
            let kind = config.deadlineOverrideApplies ? "Explicit YAML override" : "Automatic deadline"
            return kind + " of \(carry.origin), carried over because \(carry.origin) was not installed" + (carry.overdue ? " by its deadline" : " when \(carry.target) arrived")
        }
        if config.deadlineOverrideApplies { return "Explicit YAML override" }
        if config.invalidDeadlineOverride {
            return "Automatic, anchored to first detection (update.deadline is not a date and is ignored until it is fixed)"
        }
        if !config.update.deadline.isEmpty {
            return "Automatic, anchored to first detection (the YAML override belongs to \(config.update.deadlineTarget) and no longer applies)"
        }
        return "Automatic, anchored to first detection"
    }
}

/// Returns nil when activity cannot be established safely. No installer is launched.
func installationIsActive() -> Bool? {
    let path = managedBase + "/install.lock"
    if FileManager.default.fileExists(atPath: path) {
        let fd = open(path, O_RDWR | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 { return errno == EWOULDBLOCK ? true : nil }
        flock(fd, LOCK_UN)
    }
    for name in ["startosinstall", "softwareupdate", "mist", "osinstallersetupd", "installer"] {
        let (_, result) = runDirect("/usr/bin/pgrep", ["-x", name])
        if result == 0 { return true }
        if result != 1 { return nil }
    }
    return false
}

extension CLIDeferralState {
    /// Recover only demonstrably obsolete flags. A modern staged install still waits for a reboot.
    /// A staged installation restarts the Mac within minutes (startosinstall,
    /// softwareupdate --restart). The same boot still running a day later means
    /// the restart never happened.
    static let stalePendingInstallSeconds: TimeInterval = 24 * 3600
    static let stalePendingReleaseMessage = "A staged installation did not restart within 24 hours and no installer is active; reminders and retries resume."
    mutating func recoverInstallation(running: String, boot: Double?, target: String, active: Bool?, now: Date = Date()) -> String? {
        guard installStarted, active == false else { return nil }
        let intended = installTargetVersion ?? target
        if installCompleted && !intended.isEmpty && versionGTE(running, intended) {
            installStarted = false
            lastRecoveryMessage = "Cleared legacy pending flag; macOS already meets the completed target."
            return lastRecoveryMessage
        }
        if reconcileInstallation(running: running, boot: boot, fallbackTarget: target) {
            lastRecoveryMessage = "Verified completed macOS installation after restart."
            return lastRecoveryMessage
        }
        if !installStarted {
            lastRecoveryMessage = "The restart did not reach the target; installation may be retried."
            return lastRecoveryMessage
        }
        // Legacy flags with no target or boot evidence cannot represent a verified staged installation.
        // Only release these when no installer/lock is active and the owning workflow is gone.
        let ownerAlive = installOwnerPID.map { kill($0, 0) == 0 || errno == EPERM } ?? false
        if installTargetVersion == nil && installBootTimestamp == nil && !ownerAlive {
            failInstallation()
            lastRecoveryMessage = "Recovered obsolete installation flags without staging metadata; no installer is active."
            return lastRecoveryMessage
        }
        // Without this, a staging that never restarted kept "awaiting reboot
        // verification" forever: no reminders, no enforcement, no retry.
        // A start time more than a day in the future cannot be measured against
        // (clock reset or damaged state); treat it like an expired one. Smaller
        // forward skews keep waiting.
        if let started = installStartedAt, abs(now.timeIntervalSince(started)) >= Self.stalePendingInstallSeconds, !ownerAlive,
           let previous = installBootTimestamp, let boot, abs(boot - previous) <= 1 {
            failInstallation()
            lastRecoveryMessage = Self.stalePendingReleaseMessage
            return lastRecoveryMessage
        }
        return nil
    }
}

/// A required target is a minimum. Native offers may satisfy it with a newer
/// stable point release in the running generation, never a different major.
struct NativeOSUpdate:Equatable {
    let label:String,title:String,version:String
    let restart:Bool,beta:Bool
    static func parse(_ output:String)->[Self] {
        var result:[Self]=[],label:String?,metadata:[String]=[]
        func append(){
            guard let label,!label.isEmpty,!label.hasPrefix("-"),!label.contains("\u{0}") else{return}
            let fields=metadata.joined(separator:" ").components(separatedBy:",").reduce(into:[String:String]()){values,part in
                guard let colon=part.firstIndex(of:":") else{return}
                let key=part[..<colon].trimmingCharacters(in:.whitespaces).lowercased()
                values[key]=part[part.index(after:colon)...].trimmingCharacters(in:.whitespaces)
            }
            guard let title=fields["title"],title.lowercased().hasPrefix("macos"),let version=fields["version"],numericOSVersion(version) != nil else{return}
            let beta=(title+" "+label).range(of:#"\b(beta|seed|preview|rc)\b|release candidate"#,options:[.regularExpression,.caseInsensitive]) != nil
            result.append(.init(label:label,title:title,version:version,restart:fields["action"]?.lowercased()=="restart",beta:beta))
        }
        for line in output.components(separatedBy:.newlines){
            let text=line.trimmingCharacters(in:.whitespaces)
            if text.hasPrefix("* Label:"){append();label=String(text.dropFirst(8)).trimmingCharacters(in:.whitespaces);metadata=[]}
            else if label != nil {metadata.append(text)}
        }
        append();return result
    }
}
enum MacOSUpdateRoute:Equatable {case compliant,native(NativeOSUpdate),fullInstaller,unavailable(String)}
enum MacOSUpdateRouting {
    static func route(running:String,target:String,listing:String,catalogSucceeded:Bool=true,maximumMajor:Int=0,skipBetas:Bool=true,restartOnly:Bool=true)->MacOSUpdateRoute {
        guard let current=numericOSVersion(running),let required=numericOSVersion(target) else{return .unavailable("The running or target macOS version is invalid.")}
        guard maximumMajor<=0 || required[0]<=maximumMajor else{return .unavailable("The target exceeds the configured macOS generation limit.")}
        if !current.lexicographicallyPrecedes(required){return .compliant}
        if required[0]>current[0]{return .fullInstaller}
        guard catalogSucceeded else{return .unavailable("Apple Software Update could not be checked. No full installer was downloaded for this same-generation update.")}
        let offers=NativeOSUpdate.parse(listing).filter{offer in
            guard let v=numericOSVersion(offer.version) else{return false}
            return v[0]==current[0] && !v.lexicographicallyPrecedes(required) && current.lexicographicallyPrecedes(v) && (maximumMajor<=0 || v[0]<=maximumMajor) && (!skipBetas || !offer.beta) && (!restartOnly || offer.restart)
        }.sorted{lhs,rhs in
            let a=numericOSVersion(lhs.version)!,b=numericOSVersion(rhs.version)!
            return a==b ? lhs.label<rhs.label:b.lexicographicallyPrecedes(a)
        }
        if let offer=offers.first{return .native(offer)}
        return .unavailable("No eligible native macOS update meeting \(target) is currently offered in macOS \(current[0]). PUSH will retry discovery; it will not automatically download a full installer for this same-generation update.")
    }
}

/// Shared bounded catalog lookup. Failure is data, never permission to fetch a
/// full image for a same-generation update.
func nativeOSUpdateCatalog()->(String,Int32) {
    do{return (try discoveryOutput("/usr/sbin/softwareupdate",["--list"],timeout:180),0)}
    catch{cliLog("[Native Update] Apple catalog lookup failed: \(error.localizedDescription)");return ("",1)}
}

/// Isolated, explicitly selected Jamf Self Service offers. No campaign timing.
enum SelfServiceOfferPolicy {
    static let supportedMajors=Set([26,27])
    static let popupStates=Set(["downloading","preflightDisk","preflightPower","rebooting"])
    static func latest(major:Int,running:String,updates:[AutoCheckCommand.DetectedUpdate])->AutoCheckCommand.DetectedUpdate? {
        guard supportedMajors.contains(major),let current=numericOSVersion(running),current[0]<=major else{return nil}
        return updates.filter{item in guard let v=numericOSVersion(item.version) else{return false};return v[0]==major && !item.isBeta && current.lexicographicallyPrecedes(v)}.max{numericOSVersion($0.version)!.lexicographicallyPrecedes(numericOSVersion($1.version)!)}
    }
    static func withManagedAuthorization(_ offer:CLIConfig,installed:CLIConfig)->CLIConfig {
        var result=offer
        result.auth.localAccount=installed.auth.localAccount
        // Authorization sources and broker settings come from the installed policy;
        // YAML never carries a password and clients never hold Jamf API credentials.
        result.auth.credentialSources=installed.auth.credentialSources
        result.broker=installed.broker
        result.jamf=installed.jamf
        result.auth.promptUserForInstall=true
        return result
    }
    static func isolated(_ base:CLIConfig,major:Int,version:String,running:String)->CLIConfig? {
        guard supportedMajors.contains(major),numericOSVersion(version)?.first==major,let current=numericOSVersion(running),current[0]<=major else{return nil}
        var c=base
        c.update.targetVersion=version;c.update.macOSName=base.update.macOSName.isEmpty ? "macOS":base.update.macOSName;c.update.releaseType=current[0]<major ? "major":"minor"
        c.update.deadline="";c.update.automaticDeadline="";c.update.automaticDeadlineTarget="";c.update.autoInstallAfterDeadline=false;c.update.silentInstallAfterDeadline=false
        c.auto.enabled=false;c.auto.trackLatest=false;c.auto.holdAtTarget=true;c.update.deadlineTarget="";c.auto.maximumMajorVersion=major;c.auto.enforceMinimumMajorVersion=major;c.auto.autoInstallNonSystemUpdates=false
        c.apps.enabled=false;c.entra.enabled=false;c.uptime.enabled=false;c.compliance.wallpaperEnabled=false
        c.auth.promptUserForInstall=true;c.debug.dryRun=false
        return c
    }
}

// Observes only the installer's documented prepare-complete signal. The callback
// never starts an installer and cannot run before the associated child exists.
final class PreparedRestartObserver {
    private let queue=DispatchQueue(label:"com.push.prepared-restart")
    private let source:DispatchSourceSignal
    private var process:Process?
    private var received=false,finished=false,announced=false
    private let callback:(Process)->Void
    init(callback:@escaping(Process)->Void){
        self.callback=callback
        signal(SIGUSR1,SIG_IGN)
        source=DispatchSource.makeSignalSource(signal:SIGUSR1,queue:queue)
        source.setEventHandler{[weak self] in self?.receive()}
        source.resume()
    }
    func started(process:Process){queue.async{[weak self] in self?.process=process;self?.announce()}}
    private func receive(){received=true;announce()}
    private func announce(){
        guard received,!finished,!announced,let process,process.isRunning else{return}
        announced=true;callback(process)
    }
    func stop(){queue.async{[weak self] in self?.finished=true;self?.source.cancel()}}
    deinit{source.cancel()}
}

/// Apple InstallAssistant bundles can intentionally omit SharedSupport resources
/// from their outer resource seal. Validate the executable we actually launch
/// with Apple-anchored code-signature checks. Gatekeeper app assessment applies
/// only to ordinary top-level bundles, not embedded command-line tools (TN2206).
/// Never disable Gatekeeper or accept a non-Apple installer on this route.
struct InstallerCodeSignature {
    var status:Int32
    var identifier:String=""
}
struct InstallerTrustResult {
    var accepted:Bool
    var reason:String
}
enum AppleInstallerTrust {
    static func prepareDownloadDirectory()->Bool {
        let path=managedBase+"/downloads"
        do {
            try FileManager.default.createDirectory(atPath:path,withIntermediateDirectories:true,attributes:[.posixPermissions:0o755])
        } catch {cliLog("[InstallerValidation] Cannot create installer cache: \(error.localizedDescription)");return false}
        var cursor=path
        while cursor != "/" {
            var item=stat()
            guard lstat(cursor,&item)==0,item.st_uid==0,item.st_mode&S_IFMT==S_IFDIR,item.st_mode&0o022==0 else {
                cliLog("[InstallerValidation] Unprotected installer cache directory: \(cursor)");return false
            }
            cursor=(cursor as NSString).deletingLastPathComponent
        }
        return true
    }
    static func validate(_ path:String,target:String,
                         protected:(String)->Bool=protectedBundle,
                         matches:(String,String)->Bool=InstallerValidation.matches,
                         signature:(String,Bool)->InstallerCodeSignature=codeSignature,
                         assess:(String)->Int32={runDirect("/usr/sbin/spctl",["--assess","--type","execute",$0]).1},
                         image:(String)->Bool=verifyImage,
                         nested:(String)->Bool=verifyNestedCode)->InstallerTrustResult {
        guard protected(path) else{return .init(accepted:false,reason:"Installer files must be root-owned and protected from modification; no installer was launched.")}
        guard matches(path,target) else{return .init(accepted:false,reason:"Installer product version could not be verified for the requested macOS target.")}
        let outer=signature(path,false)
        // Only this exact Apple resource-format error may use the specialized
        // route. Invalid signatures, old v1 seals and trust failures still stop.
        let customRules=outer.status == errSecCSWeakResourceRules
        let verified=customRules ? signature(path,true):outer
        guard verified.status==errSecSuccess,
              verified.identifier=="com.apple.InstallAssistant" || verified.identifier.hasPrefix("com.apple.InstallAssistant.") else {
            return .init(accepted:false,reason:"The installer app did not pass Apple signature verification (status \(verified.status)); no installer was launched.")
        }
        let executable=path+"/Contents/Resources/startosinstall"
        let tool=signature(executable,false)
        guard tool.status==errSecSuccess else{return .init(accepted:false,reason:"startosinstall did not pass strict Apple signature verification (status \(tool.status)); credentials were not submitted.")}
        if customRules {
            // spctl rejects this Apple installer format's omitted resources and
            // cannot assess its embedded command-line tool as a top-level app.
            // This route requires Apple's cryptographic signature on BOTH app
            // code and helper, the protected cache, target version and image CRC.
            // No Gatekeeper/quarantine policy or system setting is changed.
            guard nested(path) else{return .init(accepted:false,reason:"A nested installer executable did not pass Apple signature verification. The rejected file and status are recorded in the log; credentials were not submitted.")}
            guard image(path+"/Contents/SharedSupport/SharedSupport.dmg") else{return .init(accepted:false,reason:"The installer disk image did not pass integrity verification; credentials were not submitted.")}
        }else{
            let assessment=assess(path)
            guard assessment==0 else{return .init(accepted:false,reason:"Gatekeeper rejected the installer app (exit \(assessment)); credentials were not submitted.")}
        }
        return .init(accepted:true,reason:customRules ? "Apple InstallAssistant and nested code signatures, strict startosinstall signature and disk-image integrity verified; Apple installer resource rules handled.":"Apple installer signatures and top-level app Gatekeeper assessment verified.")
    }
    /// /Applications is normally writable by the admin group. Move a
    /// root-owned downloaded installer into PUSH's protected cache before
    /// validation/execution, so another user cannot swap its path afterwards.
    /// This is a reversible cache move, not an installer launch or redownload.
    static func securedInstaller(_ path:String)->String? {
        if protectedBundle(path){return path}
        let source=URL(fileURLWithPath:path).standardizedFileURL
        let cache=URL(fileURLWithPath:managedBase).appendingPathComponent("downloads")
        if source.deletingLastPathComponent()==cache,prepareDownloadDirectory() {
            guard normalizeCachePermissions(path) else{return nil}
            if let failure=protectionFailure(path) {
                cliLog("[InstallerValidation] Cached installer protection check failed: "+failure)
                return nil
            }
            return path
        }
        var entry=stat()
        guard source.path==path,source.deletingLastPathComponent().path=="/Applications",
              source.pathExtension=="app",source.lastPathComponent.hasPrefix("Install"),
              lstat(path,&entry)==0,entry.st_uid==0,entry.st_mode&S_IFMT==S_IFDIR,entry.st_mode&0o022==0 else{return nil}
        var cursor=cache.path
        while cursor != "/" {
            guard lstat(cursor,&entry)==0,entry.st_uid==0,entry.st_mode&S_IFMT==S_IFDIR,entry.st_mode&0o022==0 else{return nil}
            cursor=(cursor as NSString).deletingLastPathComponent
        }
        let destination=cache.appendingPathComponent("Install macOS Cached-"+UUID().uuidString+".app")
        do {
            try FileManager.default.moveItem(at:source,to:destination)
            cliLog("[InstallerValidation] Moved the cached installer into PUSH's protected downloads folder; no redownload was requested.")
            guard normalizeCachePermissions(destination.path) else{return nil}
            if let failure=protectionFailure(destination.path) {
                cliLog("[InstallerValidation] Cached installer protection check failed: "+failure)
                return nil
            }
            return destination.path
        }catch{cliLog("[InstallerValidation] Installer cache move failed: \(error.localizedDescription)");return nil}
    }
    /// Extraction may preserve group-writable modes in Apple's app. Only remove
    /// write bits from existing root-owned objects after securing the parent.
    /// Never follow symlinks, adopt user-owned content, or change executable bits.
    static func normalizeCachePermissions(_ path:String)->Bool {
        let url=URL(fileURLWithPath:path).standardizedFileURL
        guard url.path==path,url.pathExtension=="app",
              url.deletingLastPathComponent().path==managedBase+"/downloads",
              prepareDownloadDirectory() else{return false}
        guard chmod(managedBase+"/downloads",0o700)==0,repairExtractedPayloadOwnership(url) else{return false}
        return removeWritableModes(url,owner:0)
    }
    /// Apple installer extraction can preserve nobody/_unknown (99) ownership
    /// on these two payload objects. Adopt only that identity and those exact
    /// paths, never an end-user UID or executable. Trust checks still follow.
    static func repairExtractedPayloadOwnership(_ root:URL,
        inspect:(String)->(uid_t,mode_t)?={path in var s=stat();return lstat(path,&s)==0 ? (s.st_uid,s.st_mode&S_IFMT):nil},
        adopt:(String)->Bool=adoptUnknownPayload)->Bool {
        let paths=[("Contents/SharedSupport",mode_t(S_IFDIR)),("Contents/SharedSupport/SharedSupport.dmg",mode_t(S_IFREG))]
        var repairs=[String]()
        for (relative,kind) in paths {
            let path=root.appendingPathComponent(relative).path
            guard let (uid,type)=inspect(path),type==kind,[uid_t(0),uid_t(99)].contains(uid) else {
                cliLog("[InstallerValidation] Unexpected payload ownership or type: "+path);return false
            }
            if uid==99 {repairs.append(path)}
        }
        for path in repairs {
            guard adopt(path) else{cliLog("[InstallerValidation] Could not repair extracted payload ownership: "+path);return false}
            cliLog("[InstallerValidation] Repaired _unknown ownership on cached payload: "+path)
        }
        return true
    }
    static func adoptUnknownPayload(_ path:String)->Bool {
        let fd=open(path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)
        guard fd>=0 else{return false}
        defer{close(fd)}
        var item=stat()
        guard fstat(fd,&item)==0,item.st_uid==99,[S_IFREG,S_IFDIR].contains(item.st_mode&S_IFMT) else{return false}
        return fchown(fd,0,0)==0
    }
    static func removeWritableModes(_ root:URL,owner:uid_t)->Bool {
        var complete=true
        guard let entries=FileManager.default.enumerator(at:root,includingPropertiesForKeys:nil,options:[],errorHandler:{_,_ in complete=false;return false}) else{return false}
        var paths=[root]
        for case let file as URL in entries {
            guard paths.count<100_000 else{return false}
            paths.append(file)
        }
        guard complete else{return false}
        // Inspect the whole tree before changing anything. Reject user-owned
        // files, escaping links and special devices rather than claiming trust.
        for file in paths {
            var item=stat()
            guard lstat(file.path,&item)==0,item.st_uid==owner else {
                cliLog("[InstallerValidation] Cannot secure non-owned/unreadable installer item: "+file.path);return false
            }
            if item.st_mode&S_IFMT==S_IFLNK {
                let target=file.resolvingSymlinksInPath().path
                guard target.hasPrefix(root.path+"/"),stat(target,&item)==0,item.st_uid==owner else {
                    cliLog("[InstallerValidation] Cannot secure installer link: "+file.path+" -> "+target);return false
                }
            }else if ![S_IFREG,S_IFDIR].contains(item.st_mode&S_IFMT) {return false}
        }
        for file in paths {
            var before=stat()
            guard lstat(file.path,&before)==0,before.st_uid==owner else{return false}
            if before.st_mode&S_IFMT==S_IFLNK || before.st_mode&0o022==0 {continue}
            let fd=open(file.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)
            guard fd>=0 else{return false}
            var opened=stat()
            let valid=fstat(fd,&opened)==0 && opened.st_ino==before.st_ino && opened.st_dev==before.st_dev && opened.st_uid==owner
            let changed=valid && fchmod(fd,opened.st_mode&0o7777 & ~mode_t(0o022))==0
            close(fd)
            guard changed else{return false}
        }
        return true
    }
    static func codeSignature(_ path:String,allowInstallerResources:Bool)->InstallerCodeSignature {
        var code:SecStaticCode?,requirement:SecRequirement?
        let created=SecStaticCodeCreateWithPath(URL(fileURLWithPath:path) as CFURL,SecCSFlags(),&code)
        guard created==errSecSuccess,let code else{return .init(status:created)}
        let required=SecRequirementCreateWithString("anchor apple" as CFString,SecCSFlags(),&requirement)
        guard required==errSecSuccess,let requirement else{return .init(status:required)}
        // Resource exclusion is narrowly gated above by the exact custom-rule
        // error. Executable hashes and the Apple signing chain remain required.
        let raw=kSecCSCheckAllArchitectures | (allowInstallerResources ? kSecCSDoNotValidateResources:kSecCSStrictValidate)
        let status=SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:raw),requirement)
        guard status==errSecSuccess else{return .init(status:status)}
        var info:CFDictionary?
        let copied=SecCodeCopySigningInformation(code,SecCSFlags(rawValue:kSecCSSigningInformation),&info)
        guard copied==errSecSuccess,let fields=info as? [String:Any],let identifier=fields[kSecCodeInfoIdentifier as String] as? String else{return .init(status:copied==errSecSuccess ? errSecCSUnsigned:copied)}
        return .init(status:status,identifier:identifier)
    }
    /// The outer Apple resource exception must not hide modified executable
    /// dependencies. Verify every Mach-O slice separately against Apple's anchor.
    static func verifyNestedCode(_ path:String)->Bool {
        checkNestedCode(path,signature:codeSignature)
    }
    /// Called only for the validated Apple InstallAssistant custom-resource
    /// route. Its frameworks/plugins can carry the same legacy omit rules as
    /// the outer app. Only that exact error permits code-only revalidation;
    /// Apple's signing anchor and every architecture's code hashes still apply.
    static func nestedSignature(_ path:String,signature:(String,Bool)->InstallerCodeSignature=codeSignature)->InstallerCodeSignature {
        let strict=signature(path,false)
        guard strict.status==errSecCSWeakResourceRules,
              URL(fileURLWithPath:path).lastPathComponent != "startosinstall" else{return strict}
        let result=signature(path,true)
        if result.status==errSecSuccess {
            cliLog("[InstallerValidation] Apple nested code verified with installer resource rules: "+path)
        }
        return result
    }
    static func checkNestedCode(_ path:String,signature:(String,Bool)->InstallerCodeSignature)->Bool {
        let root=URL(fileURLWithPath:path)
        var complete=true,count=0
        guard let files=FileManager.default.enumerator(at:root,includingPropertiesForKeys:[.isRegularFileKey],options:[],errorHandler:{_,_ in complete=false;return false}) else{return false}
        let magic:Set<Data>=Set([[0xfe,0xed,0xfa,0xce],[0xfe,0xed,0xfa,0xcf],[0xce,0xfa,0xed,0xfe],[0xcf,0xfa,0xed,0xfe],[0xca,0xfe,0xba,0xbe],[0xbe,0xba,0xfe,0xca],[0xca,0xfe,0xba,0xbf],[0xbf,0xba,0xfe,0xca]].map{Data($0.map{UInt8($0)})})
        var seen=Set<String>(),executables=0
        for case let file as URL in files {
            count+=1;guard count<=100_000 else{return false}
            let resolved=file.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(root.path+"/") else{return false}
            guard (try? resolved.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true,seen.insert(resolved.path).inserted else{continue}
            guard let handle=try? FileHandle(forReadingFrom:resolved) else{return false}
            let prefix=try? handle.read(upToCount:4);try? handle.close()
            guard let prefix else{return false}
            if magic.contains(prefix) {
                executables+=1
                let result=nestedSignature(resolved.path,signature:signature)
                guard result.status==errSecSuccess,!result.identifier.isEmpty else {
                    let reason=(SecCopyErrorMessageString(result.status,nil) as String?) ?? "Unknown signature error"
                    cliLog("[InstallerValidation] Rejected nested executable: "+resolved.path+" status="+String(result.status)+" "+reason)
                    return false
                }
            }
        }
        return complete && executables>0
    }
    static func verifyImage(_ path:String)->Bool {
        guard FileManager.default.isReadableFile(atPath:path) else{return false}
        let (output,status)=runDirect("/usr/bin/hdiutil",["verify",path])
        return validImageResult(output,status:status)
    }
    static func validImageResult(_ output:String,status:Int32)->Bool {
        status==0 && output.contains("is VALID") && !output.lowercased().contains("no checksum")
    }
    static func protectedBundle(_ path:String)->Bool {
        protectionFailure(path)==nil
    }
    static func protectionFailure(_ path:String)->String? {
        let bundle=URL(fileURLWithPath:path).standardizedFileURL
        guard bundle.pathExtension=="app",bundle.path==path else{return "Noncanonical installer path: "+path}
        var cursor=bundle.path
        while cursor != "/" {
            var entry=stat()
            guard lstat(cursor,&entry)==0 else{return "Cannot inspect directory: "+cursor}
            guard entry.st_uid==0,entry.st_mode&S_IFMT==S_IFDIR,entry.st_mode&0o022==0 else{return "Unprotected directory: "+cursor+" uid="+String(entry.st_uid)+" mode="+String(entry.st_mode & 0o7777,radix:8)}
            cursor=(cursor as NSString).deletingLastPathComponent
        }
        var complete=true,count=0
        guard let files=FileManager.default.enumerator(at:bundle,includingPropertiesForKeys:nil,options:[],errorHandler:{_,_ in complete=false;return false}) else{return "Cannot enumerate installer: "+path}
        for case let file as URL in files {
            count+=1;guard count<=100_000 else{return "Installer has too many filesystem entries"}
            var entry=stat()
            guard lstat(file.path,&entry)==0 else{return "Cannot inspect installer item: "+file.path}
            guard entry.st_uid==0 else{return "Non-root installer item: "+file.path+" uid="+String(entry.st_uid)}
            if entry.st_mode&S_IFMT==S_IFLNK {
                let target=file.resolvingSymlinksInPath().path
                guard target.hasPrefix(bundle.path+"/"),stat(target,&entry)==0,entry.st_uid==0,entry.st_mode&0o022==0 else{return "Unprotected installer link: "+file.path+" -> "+target}
            }else {
                guard [S_IFREG,S_IFDIR].contains(entry.st_mode&S_IFMT),entry.st_mode&0o022==0 else{return "Unprotected installer item: "+file.path+" mode="+String(entry.st_mode & 0o7777,radix:8)}
            }
        }
        return complete ? nil:"Installer enumeration was incomplete"
    }
}
