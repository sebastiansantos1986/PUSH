// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: StatusCommand.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// StatusCommand.swift — Compliance status, check, and reset

import Foundation

// MARK: - Status

struct StatusCommand {
    let args: [String]

    /// The "Deadline:" value. An unparseable update.deadline is named next to the
    /// automatic deadline that applies instead; a carried deadline says where it came from.
    static func deadlineLine(config: CLIConfig, carry: CLIDeadlineCarry?, extended: CLIDeadlineCarry? = nil) -> String {
        if let invalid = ConfigValueCheck.invalidDeadlineNote(config.update.deadline) {
            return (config.effectiveDeadline.isEmpty ? "(none yet)" : config.effectiveDeadline) + " \u{2014} " + invalid
        }
        guard !config.effectiveDeadline.isEmpty else { return "(none)" }
        if carry == nil, let extended { return config.effectiveDeadline + " (" + DiscoveryPolicy.extensionNote(extended) + ")" }
        guard let carry else { return config.effectiveDeadline }
        return config.effectiveDeadline + " (" + DiscoveryPolicy.carryNote(carry) + ")"
    }

    func run() {
        let current  = currentMacOSVersion()
        let state    = loadState()
        let config   = try? loadConfig()
        let target   = config?.update.targetVersion ?? ""
        let maxDef   = config?.update.maxDeferrals ?? 3
        let compliant = target.isEmpty ? true : versionGTE(current, target)

        cliSection("PUSH v\(cliVersion) — Compliance Status")
        cliDivider()
        cliInfo("Current macOS:", current)
        cliInfo("Target macOS:",  target.isEmpty ? "(not set)" : target)
        cliInfo("Status:", compliant
            ? "\u{001B}[32mCOMPLIANT ✓\u{001B}[0m"
            : "\u{001B}[31mNON-COMPLIANT ✗\u{001B}[0m")

        cliSection("Deferrals")
        cliDivider()
        cliInfo("Used:",              "\(state.deferralCount) / \(maxDef)")
        let extended = config.flatMap { DiscoveryPolicy.activeExtension(config: $0, state: state) }
        if let extended {
            cliInfo("Deferrals restored:", "Yes \u{2014} IT set a later deadline " + (extended.extendedTo ?? "") + " after " + extended.origin + "'s carried deadline had passed")
        }
        cliInfo("Last seen target:",  state.lastSeenVersion.isEmpty ? "(none)" : state.lastSeenVersion)
        if let counted = state.deferralTarget, !target.isEmpty, !sameOSVersion(counted, target) {
            cliInfo("Deferrals counted for:", counted + " (a new target starts with a fresh count)")
        }
        cliInfo("Awareness queued:", state.notificationPendingSince == nil ? "No":"Yes — waiting for an eligible desktop session")
        cliInfo("Last toast shown:", state.lastToastShownAt.map {ISO8601DateFormatter().string(from:$0)} ?? "Not recorded")
        cliInfo("Next toast:",        describeDate(state.nextToastDate))
        cliInfo("Next nudge:",        describeDate(state.nextNudgeDate))
        cliInfo("Install started:",   state.installStarted   ? "Yes" : "No")
        cliInfo("Install completed:", state.installCompleted ? "Yes" : "No")

        if let data=FileManager.default.contents(atPath:managedBase+"/preparation.json"),let preparation=try? JSONDecoder().decode(PreparationState.self,from:data) {
            cliInfo("Last preparation:",preparation.target+" · "+preparation.phase)
            cliInfo("Preparation detail:",preparation.reason)
        }
        if let recovery=try? InstallRecoveryStore.load() {
            cliInfo("Recovery phase:",recovery.phase)
            cliInfo("Previous issue:",recovery.reason)
            cliInfo("Saved retry time:",recovery.retryAt.map{ISO8601DateFormatter().string(from:$0)} ?? "Not scheduled")
        }
        if let c = config {
            cliSection("Config")
            cliDivider()
            cliInfo("Discovery policy:", DiscoveryPolicy.describe(config: c, current: current))
            let carried = DiscoveryPolicy.activeCarry(config: c, state: state)
            let invalidDeadline = ConfigValueCheck.invalidDeadlineNote(c.update.deadline)
            cliInfo("Deadline source:", DiscoveryPolicy.deadlineSource(config: c, carry: carried))
            cliInfo("Last discovery:", state.lastDiscoveryDate.map(describeDate) ?? "Not yet checked")
            if let error = state.lastDiscoveryError, !error.isEmpty { cliInfo("Discovery issue:", error) }
            if let recovery = state.lastRecoveryMessage { cliInfo("State recovery:", recovery) }
            cliInfo("Release type:",    c.update.releaseType)
            cliInfo("Deadline:",        StatusCommand.deadlineLine(config: c, carry: carried, extended: extended))
            cliInfo("Past deadline:",   c.isPastDeadline ? (compliant ? "Yes, but this Mac already runs the target (nothing to enforce)" : "\u{001B}[31mYES\u{001B}[0m") : "No")
            if invalidDeadline != nil { cliInfo("Fix:", ConfigValueCheck.deadlineExample) }
            cliInfo("Toast interval:",  "\(formatInterval(Int(c.toastIntervalSeconds))) (every \(c.update.toastIntervalSeconds)s)")
            cliInfo("Nudge interval:",  "\(formatInterval(Int(c.nudgeIntervalSeconds))) (every \(Int(c.nudgeIntervalSeconds))s)")
            cliInfo("Hard block mode:", c.ui.hardBlockFullscreen ? "Fullscreen lockout" : "Standard popup")
            cliInfo("Auto install after deadline:", c.update.autoInstallAfterDeadline ? "✅ Enabled — forces install when deadline passes" : "Disabled — hard block only")
            cliInfo("Compliance wallpaper:", c.compliance.wallpaperEnabled ? "Enabled — rechecked each macOS run":"Disabled")
            cliInfo("Alert window:", c.schedule.respectAlertWindow ? "\(c.schedule.alertStartHour):00–\(c.schedule.alertEndHour):00\(c.schedule.skipWeekends ? " (weekdays only)" : "")" : "Disabled — reminders allowed 24/7")
            cliInfo("Logged-out preparation:", c.update.prepareAtDeadlineWhenLoggedOut ? "Download only at deadline; notify after login":"Disabled")
            cliInfo("Skip meetings:",    c.schedule.skipDuringMeetings ? "Yes" : "No")
            cliInfo("DDM detection:",   c.ddm.enabled ? "Enabled" : "Disabled")
            cliInfo("Auto-check:",      c.auto.enabled ? "Enabled" : "Disabled")
            if c.debug.dryRun {
                cliInfo("Dry run:", "\u{001B}[33mYES — disable before deploying\u{001B}[0m")
            }
            if c.debug.testToastIntervalMinutes > 0 {
                cliInfo("Test toast interval:", "\(c.debug.testToastIntervalMinutes) minutes")
            }
            if c.debug.testNudgeIntervalMinutes > 0 {
                cliInfo("Test nudge interval:", "\(c.debug.testNudgeIntervalMinutes) minutes")
            }
        }

        if let c = config {
            cliSection("Approved app updates")
            cliInfo("Enabled:", String(c.apps.enabled))
            cliInfo("Approved apps:", c.apps.approved.isEmpty ? "None" : c.apps.approved)
            cliInfo("Quiet closed-app updates:", String(c.apps.autoUpdateClosed))
            cliInfo("App report:", managedBase + "/apps-state.json")
        }

        if let c = config {
            cliSection("Entra registration")
            cliInfo("Reminders enabled:",String(c.entra.enabled))
            cliInfo("Registration monitor:",FileManager.default.fileExists(atPath:EntraNudgeCommand.plist) ? "Installed — 5-minute checks with per-stage prompt limits" : "Not installed")
            cliInfo("Details:","push-cli entra status (local evidence; cloud compliance not assessed)")
        }

        // Daemon status
        cliSection("Daemon")
        cliDivider()
        let plistPath = "/Library/LaunchDaemons/com.push.autoupdate.plist"
        if FileManager.default.fileExists(atPath: plistPath) {
            // Read StartInterval from the plist
            if let plistData = FileManager.default.contents(atPath: plistPath),
               let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
               let interval = plist["StartInterval"] as? Int {
                cliInfo("Status:", "✅ Installed")
                cliInfo("Interval:", formatInterval(interval) + " (every \(interval)s)")
            } else {
                cliInfo("Status:", "✅ Installed")
            }
            // Check if actually running
            let (runOut, _) = shell("launchctl print system/com.push.autoupdate 2>/dev/null | grep state")
            let running = runOut.lowercased().contains("running")
            cliInfo("Running:", running ? "Yes" : "Waiting for next interval")
        } else {
            cliInfo("Status:", "❌ Not installed — run: sudo push-cli install-daemon")
        }

        // Auth credentials
        cliSection("Auth")
        cliDivider()
        if let cfg = config {
            let account = cfg.auth.localAccount
            let sources = CredentialSourcePolicy.effective(configured: cfg.auth.credentialSources, promptUserForInstall: cfg.auth.promptUserForInstall)
            cliInfo("Authorization sources:", sources.isEmpty ? "⚠️  none — auth.credentialSources is invalid" : sources.map(\.rawValue).joined(separator: " → "))
            if sources.contains(.systemKeychain) {
                cliInfo("Account:", account.isEmpty ? "(not set — IT authorization needs configuration)" : account)
                cliInfo("Keychain:", keychainPasswordExists() ? "✅ Password stored" : "Unavailable without interaction — IT setup needed")
            }
            if sources.contains(.brokerURL) {
                let problems = cfg.broker.settings.problems()
                cliInfo("Credential broker:", problems.isEmpty ? "Configured (transport not available in this build)" : "⚠️  " + problems.joined(separator: "; "))
            }

            // Apple Silicon auth status
            if isAppleSilicon() {
                let btEscrowed = isBootstrapTokenEscrowed()
                cliInfo("Bootstrap Token:", btEscrowed ? "✅ Escrowed to MDM" : "Not detected — IT must provision unattended authorization")
                let stEnabled = consoleUserHasSecureToken()
                cliInfo("Secure Token:", stEnabled ? "✅ Enabled for console user" : "⚠️  Not enabled — install may fail")
            }
        }

        cliSection("Files")
        cliDivider()
        let cfgPath    = resolvedConfigPath ?? "(not found)"
        let stateFound = FileManager.default.fileExists(atPath: statePath)
        let logFound   = FileManager.default.fileExists(atPath: logPath)
        cliInfo("Config:", cfgPath)
        cliInfo("State:",  stateFound ? statePath : "(not found)")
        cliInfo("Log:",    logFound   ? logPath   : "(not found)")
        cliPrint("")
    }

    /// Human-friendly relative date string. Rounds to nearest unit instead of
    /// truncating like RelativeDateTimeFormatter, so 1h 51m reads as "in 2 hours"
    /// not "in 1 hour".
    private func describeDate(_ date: Date) -> String {
        if date <= Date() || date == .distantPast { return "Now (due)" }
        let interval = date.timeIntervalSince(Date())

        // Round up to nearest unit so we don't undersell time remaining.
        let mins  = Int(interval / 60.0)
        let hours = Int((interval / 3600.0).rounded())
        let days  = Int((interval / 86400.0).rounded())

        if interval < 60 {
            return "in less than a minute"
        } else if interval < 3600 {
            return "in \(mins) minute\(mins == 1 ? "" : "s")"
        } else if interval < 86400 {
            return "in \(hours) hour\(hours == 1 ? "" : "s")"
        } else if days < 30 {
            return "in \(days) day\(days == 1 ? "" : "s")"
        } else {
            // Far future — fall back to formatter for "in X months" etc.
            return RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
        }
    }
}

// MARK: - Check (silent exit code)

struct CheckCommand {
    let args: [String]

    func run() {
        guard let config = try? loadConfig() else {
            cliError("Cannot load config"); exit(2)
        }
        let current   = currentMacOSVersion()
        let target    = config.update.targetVersion
        let compliant = target.isEmpty ? true : versionGTE(current, target)
        cliPrint(compliant ? "compliant" : "non-compliant (running \(current), target \(target))")
        exit(compliant ? 0 : 1)
    }
}

// MARK: - Reset

struct ResetCommand {
    let args: [String]
    var deferralsOnly: Bool { args.contains("--deferrals-only") }
    var installOnly:   Bool { args.contains("--install") }

    func run() {
        guard getuid() == 0 else {
            cliError("Reset requires root. Run: sudo push-cli reset"); exit(1)
        }

        var state = loadState()
        let prev  = state.deferralCount

        // Clear install flags only — no python3 needed, no Xcode CLT required
        if installOnly {
            state.failInstallation()
            try? saveState(state)
            cliSuccess("Install state cleared (installStarted=false, installCompleted=false)")
            return
        }

        if deferralsOnly {
            state.deferralCount = 0
            state.nextAlertDate = .distantPast
            state.nextNudgeDate = .distantPast
            state.nextToastDate = .distantPast
        } else {
            let ver = state.lastSeenVersion
            state = CLIDeferralState()
            state.lastSeenVersion = ver
            if !ver.isEmpty { DetectionLog.remove(version: ver) }
        }

        do {
            try saveState(state)
            cliSuccess("Deferrals reset (\(prev) → 0)")
            if !deferralsOnly { cliSuccess("All state cleared") }
            cliLog("[Reset] Deferrals reset (was \(prev))")
        } catch {
            cliError("Failed to save state: \(error.localizedDescription)"); exit(1)
        }
    }
}
