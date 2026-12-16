// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: ConfigCommand.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// ConfigCommand.swift — Config inspection and modification

import Foundation
import CoreFoundation
import Darwin

struct ConfigCommand {
    let args: [String]

    func run() {
        guard let sub = args.first else {
            cliError("Usage: push-cli config <show|get|set|validate>")
            exit(1)
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "show":     showConfig()
        case "get":      getKey(rest)
        case "set":      setKey(rest)
        case "validate": validateConfig()
        default:
            cliError("Unknown config subcommand '\(sub)'")
            exit(1)
        }
    }

    // MARK: - Show

    private func showConfig() {
        guard let path = resolvedConfigPath else {
            cliError("No config found at \(managedBase)/config.yaml")
            exit(1)
        }
        let content = (try? String(contentsOfFile: path, encoding: .utf8)) ?? "(empty)"
        cliPrint(redactConfigContent(content))
    }

    // MARK: - Get

    private func getKey(_ args: [String]) {
        guard let key = args.first else {
            cliError("Usage: push-cli config get <key>  (e.g. update.targetVersion)")
            exit(1)
        }
        guard let config = try? loadConfig() else {
            cliError("Cannot load config"); exit(1)
        }
        guard let value = getValue(key: key, config: config) else {
            cliError("Unknown key: '\(key)'"); exit(1)
        }
        cliPrint(value)
    }

    private func getValue(key: String, config: CLIConfig) -> String? {
        switch key {
        case "update.targetVersion":               return config.update.targetVersion
        case "update.macOSName":                   return config.update.macOSName
        case "update.releaseType":                 return config.update.releaseType
        case "update.deadline":                    return config.update.deadline
        case "update.maxDeferrals":                return "\(config.update.maxDeferrals)"
        case "update.nudgeIntervalSeconds":        return "\(config.update.nudgeIntervalSeconds)"
        case "update.silentInstallAfterDeadline":  return "\(config.update.silentInstallAfterDeadline)"
        case "update.forceRestartAfterInstall":    return "\(config.update.forceRestartAfterInstall)"
        case "ui.appName":                         return config.ui.appName
        case "ui.orgName":                         return config.ui.orgName
        case "ui.accentColorHex":                  return config.ui.accentColorHex
        case "ui.itContactEmail":                  return config.ui.itContactEmail
        case "ui.itContactPhone":                  return config.ui.itContactPhone
        case "ui.hardBlockFullscreen":             return "\(config.ui.hardBlockFullscreen)"
        case "preflight.powerCheckTimeoutMinutes": return "\(config.preflight.powerCheckTimeoutMinutes)"
        case "preflight.minDiskSpaceGB":           return "\(config.preflight.minDiskSpaceGB)"
        case "entra.enabled": return "\(config.entra.enabled)"
        case "entra.policyID": return config.entra.policyID
        case "entra.startHour": return "\(config.entra.startHour)"
        case "entra.endHour": return "\(config.entra.endHour)"
        case "entra.weekdaysOnly": return "\(config.entra.weekdaysOnly)"
        case "entra.skipMeetings": return "\(config.entra.skipMeetings)"
        case "entra.reconOnRegistration": return "\(config.entra.reconOnRegistration)"
        case "entra.selfServicePath": return config.entra.selfServicePath
        case "entra.companyPortalPath": return config.entra.companyPortalPath
        case "entra.jamfBinaryPath": return config.entra.jamfBinaryPath
        case "entra.message": return config.entra.message
        case "apps.enabled": return "\(config.apps.enabled)"
        case "apps.approved": return config.apps.approved
        case "apps.graceDays": return "\(config.apps.graceDays)"
        case "apps.deadline": return config.apps.deadline
        case "apps.chromeDeadline": return config.apps.chromeDeadline
        case "apps.firefoxDeadline": return config.apps.firefoxDeadline
        case "apps.vscodeDeadline": return config.apps.vscodeDeadline
        case "apps.autoUpdateClosed": return "\(config.apps.autoUpdateClosed)"
        case "apps.notifyHourly": return "\(config.apps.notifyHourly)"
        case "apps.discoverSparkle": return "\(config.apps.discoverSparkle)"
        case "apps.autoPatchDiscovered": return "\(config.apps.autoPatchDiscovered)"
        case "apps.maxDownloadMB": return "\(config.apps.maxDownloadMB)"
        case "apps.downloadTimeoutMinutes": return "\(config.apps.downloadTimeoutMinutes)"
        case "apps.latestCheckHours": return "\(config.apps.latestCheckHours)"
        case "auto.trackLatest": return "\(config.auto.trackLatest)"
        case "auto.holdAtTarget": return "\(config.auto.holdAtTarget)"
        case "auto.skipVersions": return config.auto.skipVersions.joined(separator: ", ")
        case "update.deadlineTarget": return config.update.deadlineTarget
        case "auto.useMist": return "\(config.auto.useMist)"
        case "update.automaticDeadline": return config.update.automaticDeadline
        case "update.automaticDeadlineTarget": return config.update.automaticDeadlineTarget
        case "update.effectiveDeadline": return config.effectiveDeadline
        case "auto.enabled":                       return "\(config.auto.enabled)"
        case "auto.minorOnly":                     return "\(config.auto.minorOnly)"
        case "auto.minorDeadlineDays":             return "\(config.auto.minorDeadlineDays)"
        case "auto.majorDeadlineDays":             return "\(config.auto.majorDeadlineDays)"
        case "auto.minorMaxDeferrals":             return "\(config.auto.minorMaxDeferrals)"
        case "auto.majorMaxDeferrals":             return "\(config.auto.majorMaxDeferrals)"
        case "auto.adminWebhookURL":               return redactedValue(config.auto.adminWebhookURL)
        case "auto.notifyAdminOnDetection":        return "\(config.auto.notifyAdminOnDetection)"
        case "auto.notifyOnDeadlineHit":           return "\(config.auto.notifyOnDeadlineHit)"
        case "auto.notifyOnDeferralExhausted":     return "\(config.auto.notifyOnDeferralExhausted)"
        case "auto.notifyOnInstallComplete":       return "\(config.auto.notifyOnInstallComplete)"
        case "auto.maximumMajorVersion": return "\(config.auto.maximumMajorVersion)"
        case "auto.enforceMinimumMajorVersion":    return "\(config.auto.enforceMinimumMajorVersion)"
        case "auto.skipBetas":                     return "\(config.auto.skipBetas)"
        case "jamf.binaryPath":                   return config.jamf.binaryPath
        case "jamf.eaName":                       return config.jamf.eaName
        case "jamf.url":                          return config.jamf.url
        case "jamf.reportEAAfterCheck":           return "\(config.jamf.reportEAAfterCheck)"
        case "auth.promptUserForInstall": return "\(config.auth.promptUserForInstall)"
        case "auth.localAccount":                 return config.auth.localAccount
        case "auth.credentialSources":            return config.auth.credentialSources
        case "broker.url":                        return config.broker.url
        case "broker.caCertificatePath":          return config.broker.caCertificatePath
        case "broker.identityLabel":              return config.broker.identityLabel
        case "broker.campaignID":                 return config.broker.campaignID
        case "broker.timeoutSeconds":             return "\(config.broker.timeoutSeconds)"
        case "selfUpdate.enabled":                return "\(config.selfUpdate.enabled)"
        case "update.teamID":                     return config.update.teamID
        case "update.selfUpdateURL":              return config.update.selfUpdateURL
        case "preflight.minBatteryPercent":       return "\(config.preflight.minBatteryPercent)"
        case "preflight.checkNetworkReachability":return "\(config.preflight.checkNetworkReachability)"
        case "preflight.skipOnVPN":               return "\(config.preflight.skipOnVPN)"
        case "update.deadlineRecoveryEnabled": return "\(config.update.deadlineRecoveryEnabled)"
        case "update.retryCountdownMinutes": return "\(config.update.retryCountdownMinutes)"
        case "update.retryBackoffMinutes": return "\(config.update.retryBackoffMinutes)"
        case "update.maxAutomaticRetriesPerDay": return "\(config.update.maxAutomaticRetriesPerDay)"
        case "update.allowUserUpdateRequests": return "\(config.update.allowUserUpdateRequests)"
        case "ui.menuBarEnabled": return "\(config.ui.menuBarEnabled)"
        case "compliance.wallpaperEnabled": return "\(config.compliance.wallpaperEnabled)"
        case "compliance.nonCompliantWallpaper": return config.compliance.nonCompliantWallpaper
        case "compliance.compliantWallpaper": return config.compliance.compliantWallpaper
        case "schedule.respectAlertWindow": return "\(config.schedule.respectAlertWindow)"
        case "update.prepareAtDeadlineWhenLoggedOut": return "\(config.update.prepareAtDeadlineWhenLoggedOut)"
        case "schedule.skipDuringMeetings":       return "\(config.schedule.skipDuringMeetings)"
        case "logging.maxLogSizeMB":              return "\(config.logging.maxLogSizeMB)"
        case "logging.maxRotatedLogs":            return "\(config.logging.maxRotatedLogs)"
        case "uptime.enabled":                    return "\(config.uptime.enabled)"
        case "uptime.warningThresholdDays":       return "\(config.uptime.warningThresholdDays)"
        case "uptime.forceThresholdDays":         return "\(config.uptime.forceThresholdDays)"
        case "uptime.maxDeferrals":               return "\(config.uptime.maxDeferrals)"
        case "uptime.promptIntervalDays":         return "\(config.uptime.promptIntervalDays)"
        case "uptime.forceTimerSeconds":          return "\(config.uptime.forceTimerSeconds)"
        case "uptime.skipDuringMeeting":          return "\(config.uptime.skipDuringMeeting)"
        case "schedule.alertStartHour":            return "\(config.schedule.alertStartHour)"
        case "schedule.alertEndHour":              return "\(config.schedule.alertEndHour)"
        case "schedule.skipWeekends":              return "\(config.schedule.skipWeekends)"
        case "debug.dryRun":                       return "\(config.debug.dryRun)"
        case "debug.testToastIntervalMinutes":     return "\(config.debug.testToastIntervalMinutes)"
        case "debug.testNudgeIntervalMinutes":     return "\(config.debug.testNudgeIntervalMinutes)"
        case "schedule.skipDuringMeetings":        return "\(config.schedule.skipDuringMeetings)"
        case "toast.position":                     return config.toast.position
        case "toast.width":                        return "\(config.toast.width)"
        case "toast.showCloseButton":              return "\(config.toast.showCloseButton)"
        case "toast.showDeferButton":              return "\(config.toast.showDeferButton)"
        case "toast.soundName":                    return config.toast.soundName
        case "toast.installButtonLabel":           return config.toast.installButtonLabel
        case "toast.deferButtonLabel":             return config.toast.deferButtonLabel
        case "update.toastIntervalSeconds":        return "\(config.update.toastIntervalSeconds)"
        default: return nil
        }
    }

    // MARK: - Set

    private func setKey(_ rawArgs: [String]) {
        // `--config <path>` chooses the file (see resolvedConfigPath); it is not part of the key or value.
        var args = rawArgs
        if let index = args.firstIndex(of: "--config") {
            args.removeSubrange(index ..< min(index + 2, args.count))
        }
        guard args.count >= 2 else {
            cliError("Usage: push-cli config set <key> <value>")
            exit(1)
        }
        guard getuid() == 0 else {
            cliError("config set requires root. Run: sudo push-cli config set ..."); exit(1)
        }
        guard let cfgPath = resolvedConfigPath else {
            cliError("No config found"); exit(1)
        }

        if args.count > 2 {
            cliWarning("config set uses only the first value after the key; ignored: " + ConfigValueCheck.shown(args.dropFirst(2).joined(separator: " ")) + ". Quote a value that contains spaces.")
        }
        let key   = args[0]
        let value = args[1]

        do {
            let source = try String(contentsOfFile:cfgPath,encoding:.utf8)
            let edited = try Self.upsertingConfig(source,key:key,value:value)
            guard (try String(contentsOfFile:cfgPath,encoding:.utf8)) == source else {
                throw CLIError.invalidValue("Configuration changed while editing. Retry with the latest file.")
            }
            let original = URL(fileURLWithPath:cfgPath)
            let attributes = try FileManager.default.attributesOfItem(atPath:cfgPath)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CLIError.invalidValue("Edit the managed configuration source rather than a linked file.") }
            let backups = original.deletingLastPathComponent().appendingPathComponent("config-backups")
            if FileManager.default.fileExists(atPath:backups.path) {
                let info = try FileManager.default.attributesOfItem(atPath:backups.path)
                guard info[.type] as? FileAttributeType == .typeDirectory, (info[.ownerAccountID] as? NSNumber)?.intValue == 0,
                      ((info[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o022 == 0 else { throw CLIError.invalidValue("Configuration backup folder is not protected.") }
            } else { try FileManager.default.createDirectory(at:backups,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]) }
            let backup = backups.appendingPathComponent(original.lastPathComponent + "." + UUID().uuidString + ".bak")
            guard FileManager.default.createFile(atPath:backup.path,contents:Data(source.utf8),attributes:[.posixPermissions:0o600]) else { throw CLIError.invalidValue("Could not back up the existing configuration.") }
            let staged = original.deletingLastPathComponent().appendingPathComponent(".push-config-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:staged) }
            guard FileManager.default.createFile(atPath:staged.path,contents:Data(edited.utf8),attributes:[.posixPermissions:0o600]) else { throw CLIError.invalidValue("Could not stage the configuration change.") }
            var retained: [FileAttributeKey:Any] = [:]
            for key in [FileAttributeKey.posixPermissions,.ownerAccountID,.groupOwnerAccountID] { retained[key] = attributes[key] }
            try FileManager.default.setAttributes(retained,ofItemAtPath:staged.path)
            guard (try String(contentsOfFile:cfgPath,encoding:.utf8)) == source else { throw CLIError.invalidValue("Configuration changed; retry the edit.") }
            guard rename(staged.path,cfgPath) == 0 else { throw CLIError.invalidValue("Could not commit the configuration change.") }
            let loggedValue = isSensitiveConfigKey(key) ? redactedValue(value) : value
            cliSuccess("Set \(key) = \(loggedValue)")
            cliInfo("Previous config backup:",backup.path)
            if key == "update.deadline" && cfgPath == managedBase + "/config.yaml" { restoreLateMacDeferrals() }
        } catch let rejection as ConfigValueRejection {
            cliError("Configuration was not updated: " + rejection.reason)
            for line in rejection.guidance { cliPrint("  " + line) }
            exit(1)
        } catch { cliError("Configuration was not updated: \(error.localizedDescription)"); exit(1) }
    }

    /// IT extended a late Mac with `config set update.deadline <future date>`: restore
    /// the deferral budget now (see DiscoveryPolicy.lateMacExtension). Auto-check does
    /// the same on its next run, so a busy check only delays it.
    private func restoreLateMacDeferrals() {
        guard let config = try? loadConfig(), let state = try? loadStateForAction() else { return }
        let current = currentMacOSVersion()
        guard DiscoveryPolicy.lateMacExtension(config: config, state: state, current: current) != nil else { return }
        let lock = open(managedBase + "/auto-check.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if lock >= 0 { close(lock) }
            cliPrint("A PUSH check is running; the deferrals are restored at the next auto-check.")
            return
        }
        defer { flock(lock, LOCK_UN); close(lock) }
        // Re-read both under the lock: an auto-check that just finished may have
        // adopted another target or saved new state.
        guard let live = try? loadConfig(), let locked = try? loadStateForAction(),
              let restored = DiscoveryPolicy.restoringDeferrals(state: locked, config: live, current: current),
              let record = restored.deadlineCarry else { return }
        do {
            try saveState(restored)
            let message = DiscoveryPolicy.extensionMessage(record, maxDeferrals: live.update.maxDeferrals)
            cliLog("[Config] " + message)
            cliSuccess(message)
        } catch { cliWarning("The deferrals could not be restored now; the next auto-check retries.") }
    }

    /// A missing supported field is an upsert, including in an older installed YAML.
    /// Values for known typed keys are validated first (see ConfigValueCheck); a rejected
    /// value throws ConfigValueRejection and nothing is written.
    static func upsertingConfig(_ source: String, key: String, value: String, catalogIDs: Set<String>? = nil) throws -> String {
        let parts = key.split(separator:".",omittingEmptySubsequences:false).map(String.init)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }) else { throw CLIError.invalidKey(key) }
        guard !CLIConfig.isCredentialKey(parts[1]) else {
            throw CLIError.invalidValue("\(key) is a credential. Passwords and secrets are never stored in PUSH YAML.")
        }
        let schema = try JSONSerialization.jsonObject(with:JSONEncoder().encode(CLIConfig())) as! [String:Any]
        let fields = schema[parts[0]] as? [String:Any]
        guard let sample = fields?[parts[1]] else { throw CLIError.invalidKey(key) }
        let encoded: String
        if sample is String {
            try ConfigValueCheck.checkText(key: key, value: value, catalogIDs: catalogIDs)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.withoutEscapingSlashes]
            encoded = String(decoding:try encoder.encode(value),as:UTF8.self)
        } else if let number = sample as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                try ConfigValueCheck.checkBool(key: key, value: value)
                encoded = value
            } else {
                encoded = String(try ConfigValueCheck.checkInteger(key: key, value: value))
            }
        } else { throw CLIError.invalidValue("\(key) is not a scalar setting") }
        guard !source.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("{"), !source.contains("\t") else { throw CLIError.invalidValue("Use PUSH block YAML with spaces before editing this configuration") }
        var headers = 0
        for line in source.components(separatedBy:"\n") where !line.hasPrefix(" ") {
            let text = line.components(separatedBy:"#")[0].trimmingCharacters(in:.whitespaces)
            if text.hasPrefix(parts[0] + ":") {
                guard text == parts[0] + ":" else { throw CLIError.invalidValue("\(parts[0]) must be a block YAML section") }
                headers += 1
            }
        }
        guard headers <= 1 else { throw CLIError.invalidValue("Merge duplicate \(parts[0]) sections before editing") }
        var result = updatingYAMLScalar(source,section:[parts[0]],field:parts[1],encoded:encoded)
        // A new explicit deadline, or a new target set by the admin, belongs to the
        // configured target, not to the target an earlier override was recorded for.
        if key == "update.deadline" || key == "update.targetVersion", !CLIConfig.parse(yaml:result).update.deadlineTarget.isEmpty {
            result = updatingYAMLScalar(result,section:["update"],field:"deadlineTarget",encoded:"\"\"")
        }
        let forbidden = CLIConfig.forbiddenCredentialKeys(in:result)
        guard forbidden.isEmpty else { throw CLIError.invalidValue("Remove credential keys first: " + forbidden.joined(separator:", ")) }
        let parsed = CLIConfig.parse(yaml:result)
        if parts[0] == "entra", !EntraNudgeCommand.valid(parsed.entra) { throw CLIError.invalidValue("Invalid Entra policy settings") }
        return result
    }

    // MARK: - Validate

    private func validateConfig() {
        let config: CLIConfig
        do { config = try loadConfig() } catch let refusal as CLIConfigCredentialError {
            cliError(refusal.description); exit(1)
        } catch {
            cliError("Cannot load config — check YAML syntax at \(resolvedConfigPath ?? managedBase + "/config.yaml")")
            exit(1)
        }

        var issues: [String] = []
        let sourceCheck = CredentialSourcePolicy.parse(config.auth.credentialSources)
        if !sourceCheck.invalid.isEmpty { issues.append("auth.credentialSources has unknown or repeated entries: " + sourceCheck.invalid.joined(separator: ", ")) }
        if CredentialSourcePolicy.effective(configured: config.auth.credentialSources, promptUserForInstall: config.auth.promptUserForInstall).contains(.brokerURL) {
            issues += config.broker.settings.problems()
        }
        if CredentialSourcePolicy.parse(config.auth.credentialSources).sources.contains(.systemKeychain) {
            cliWarning(CredentialSourcePolicy.systemKeychainWarning)
        }
        if config.selfUpdate.enabled {
            issues += SelfUpdatePolicy.settingsProblems(enabled: true, teamID: config.update.teamID, releaseURL: config.update.selfUpdateURL)
        }
        if config.auto.maximumMajorVersion>0 && config.auto.enforceMinimumMajorVersion>config.auto.maximumMajorVersion {issues.append("The minimum OS major is above the selected maximum.")}

        if !EntraNudgeCommand.valid(config.entra) { issues.append("Invalid Entra registration policy ID, app paths, message, or working hours") }
        let approved = AppUpdatePolicy.ids(config.apps.approved)
        let catalogIDs = Set(AppCatalogStore.load().entries.map(\.id))
        // Ids written by earlier PUSH Admin builds ("chrome") validate as their catalog id.
        if !approved.allSatisfy({ id in id == "all" || catalogIDs.contains(AppUpdatePolicy.canonicalAppID(id)) }) || (config.apps.enabled && approved.isEmpty) { issues.append("apps.approved must contain supported, explicitly approved app IDs") }
        for id in approved {
            let deadline = config.apps.deadlineOverride(for:id)
            if !deadline.isEmpty && ISO8601DateFormatter().date(from:deadline) == nil { issues.append("Invalid app deadline for " + id) }
        }
        if !(1...365).contains(config.apps.graceDays) { issues.append("apps.graceDays must be between 1 and 365") }
        if config.update.targetVersion.isEmpty && !config.auto.trackLatest {
            issues.append("update.targetVersion is not set — run: sudo push-cli auto-check")
        }
        if let invalid = ConfigValueCheck.invalidDeadlineNote(config.update.deadline) {
            issues.append(invalid + ". Use " + ConfigValueCheck.dateFormat + ", for example: " + ConfigValueCheck.deadlineExample)
        }
        if !(1...365).contains(config.auto.minorDeadlineDays) || !(1...365).contains(config.auto.majorDeadlineDays) {
            issues.append("Automatic deadline days must be between 1 and 365")
        }
        if !config.update.deadlineTarget.isEmpty && !isValidVersion(config.update.deadlineTarget) {
            issues.append("update.deadlineTarget '\(config.update.deadlineTarget)' is not a valid version")
        }
        let invalidSkips = config.auto.skipVersions.filter { !isValidVersion($0) }
        if !invalidSkips.isEmpty {
            issues.append("auto.skipVersions contains invalid versions: " + invalidSkips.joined(separator: ", "))
        }
        if config.auto.holdAtTarget && config.auto.trackLatest {
            cliWarning("auto.holdAtTarget has no effect while auto.trackLatest is true.")
        }
        if !config.update.targetVersion.isEmpty && !isValidVersion(config.update.targetVersion) {
            issues.append("update.targetVersion '\(config.update.targetVersion)' is not a valid version")
        }
        if config.update.maxDeferrals < 0 {
            issues.append("update.maxDeferrals must be >= 0")
        }
        if config.preflight.minDiskSpaceGB < 15 {
            issues.append("preflight.minDiskSpaceGB should be at least 15 GB")
        }
        if config.schedule.alertStartHour >= config.schedule.alertEndHour {
            issues.append("schedule.alertStartHour must be less than alertEndHour")
        }
        let uiPath = resolveUIBinary()
        if !FileManager.default.fileExists(atPath: uiPath) {
            issues.append("push-ui not found at \(uiPath)")
        }

        if issues.isEmpty {
            cliSuccess("Config is valid")
            cliInfo("Target:", config.update.targetVersion.isEmpty ? "(not set)" : config.update.targetVersion)
            cliInfo("Deadline:", config.update.deadline.isEmpty ? "(auto)" : config.update.deadline)
            cliInfo("Discovery policy:", DiscoveryPolicy.describe(config: config, current: currentMacOSVersion()))
            cliInfo("Deadline source:", DiscoveryPolicy.deadlineSource(config: config))
        } else {
            cliWarning("Config has \(issues.count) issue\(issues.count == 1 ? "" : "s"):")
            for issue in issues { cliPrint("  • \(issue)") }
            exit(1)
        }
    }
}

private func isSensitiveConfigKey(_ key: String) -> Bool {
    CLIConfig.isSecretValueKey(key)
}

private func redactedValue(_ value: String) -> String {
    value.isEmpty ? "" : "(redacted)"
}

func redactConfigContent(_ content: String) -> String { CLIConfig.redactedForDisplay(content) }

// MARK: - Value checks for config set

/// A value config set refused. Nothing was written.
struct ConfigValueRejection: Error, LocalizedError {
    let key: String
    let reason: String
    let format: String
    let example: String
    var errorDescription: String? { reason }
    var guidance: [String] { ["Accepted: " + format, "Example: " + example] }
}

/// Checks config set runs for known typed keys before anything is written. Keys
/// without a rule keep the plain string/boolean/integer handling.
enum ConfigValueCheck {
    static let dateFormat = "an ISO 8601 date, time and time zone (2026-12-20T17:00:00-06:00 or 2026-12-20T23:00:00Z), or \"\" to clear it"
    static let deadlineExample = "sudo push-cli config set update.deadline \"2026-12-20T17:00:00-06:00\""
    /// Date settings, checked with the parser the engine enforces them with.
    static let dateKeys: Set<String> = ["update.deadline", "update.automaticDeadline", "apps.deadline",
                                        "apps.chromeDeadline", "apps.firefoxDeadline", "apps.vscodeDeadline"]
    /// macOS version settings: empty, or 2–3 numeric parts.
    static let versionKeys: Set<String> = ["update.targetVersion", "update.deadlineTarget", "update.automaticDeadlineTarget"]
    /// The ranges the engine accepts or clamps to.
    static let integerRanges: [String: ClosedRange<Int>] = [
        "auto.minorDeadlineDays": 1...365, "auto.majorDeadlineDays": 1...365,
        "ddm.graceDays": 0...365, "apps.graceDays": 1...365,
        "apps.maxDownloadMB": 1...8192, "apps.downloadTimeoutMinutes": 1...180, "apps.latestCheckHours": 1...168,
        "update.maxDeferrals": 0...Int.max, "auto.minorMaxDeferrals": 0...Int.max, "auto.majorMaxDeferrals": 0...Int.max,
        "ui.popupOpacityPercent": 55...100
    ]

    /// A pasted command line or note is shown shortened.
    static func shown(_ value: String, limit: Int = 60) -> String {
        let flat = value.replacingOccurrences(of: "\n", with: " ")
        return flat.count > limit ? String(flat.prefix(limit)) + "\u{2026}" : flat
    }

    static func isEngineDate(_ value: String) -> Bool {
        guard !value.contains(where: { $0.isWhitespace || $0.isNewline }) else { return false }
        return ISO8601DateFormatter().date(from: value) != nil
    }

    /// "update.deadline is not a date: '…' — it is ignored" for auto-check, status and
    /// validate; nil when the value is empty or a date. The engine then enforces the
    /// automatic deadline (CLIConfig.deadlineOverrideApplies), so a typo never turns
    /// macOS enforcement off.
    static func invalidDeadlineNote(_ value: String) -> String? {
        guard !value.isEmpty, ISO8601DateFormatter().date(from: value) == nil else { return nil }
        return "update.deadline is not a date: '" + shown(value) + "' \u{2014} it is ignored and the automatic deadline applies until it is fixed"
    }

    static func example(_ key: String, _ value: String) -> String {
        "sudo push-cli config set " + key + " \"" + value + "\""
    }

    static func checkText(key: String, value: String, catalogIDs: Set<String>?) throws {
        if dateKeys.contains(key) {
            guard value.isEmpty || isEngineDate(value) else {
                throw ConfigValueRejection(key: key, reason: key + " is not a date: '" + shown(value) + "'",
                                           format: dateFormat, example: example(key, "2026-12-20T17:00:00-06:00"))
            }
        } else if versionKeys.contains(key) {
            guard value.isEmpty || numericOSVersion(value) != nil else {
                throw ConfigValueRejection(key: key, reason: key + " is not a macOS version: '" + shown(value) + "'",
                                           format: "a numeric macOS version such as 27.3 or 27.2.1, or \"\" to clear it", example: example(key, "27.3"))
            }
        } else if key == "apps.approved" {
            let known = catalogIDs ?? Set(AppCatalogStore.load().entries.map(\.id))
            let unknown = AppUpdatePolicy.ids(value).filter { $0 != "all" && !known.contains(AppUpdatePolicy.canonicalAppID($0)) }
            guard unknown.isEmpty else {
                let sample = known.sorted().prefix(3).joined(separator: ",")
                throw ConfigValueRejection(key: key, reason: "apps.approved has ids that are not in the app catalog: " + shown(unknown.joined(separator: ", ")),
                                           format: "comma-separated app catalog ids, \"all\", or \"\" for none" + (known.isEmpty ? " (no app catalog could be loaded on this Mac)" : ""),
                                           example: example(key, sample.isEmpty ? "all" : sample))
            }
        }
    }

    static func checkBool(key: String, value: String) throws {
        guard value == "true" || value == "false" else {
            throw ConfigValueRejection(key: key, reason: key + " requires true or false, not '" + shown(value) + "'",
                                       format: "true or false", example: "sudo push-cli config set " + key + " true")
        }
    }

    static func checkInteger(key: String, value: String) throws -> Int {
        let range = integerRanges[key]
        let format: String
        if let range {
            format = range.upperBound == Int.max ? "a whole number, \(range.lowerBound) or more" : "a whole number from \(range.lowerBound) to \(range.upperBound)"
        } else { format = "a whole number" }
        let sample = range.map { $0.upperBound == Int.max ? $0.lowerBound + 3 : min($0.upperBound, max($0.lowerBound, 7)) } ?? 7
        guard let integer = Int(value), range.map({ $0.contains(integer) }) ?? true else {
            throw ConfigValueRejection(key: key, reason: key + " requires " + format + ", not '" + shown(value) + "'",
                                       format: format, example: "sudo push-cli config set " + key + " \(sample)")
        }
        return integer
    }
}
