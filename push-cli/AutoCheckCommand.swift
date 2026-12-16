// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: AutoCheckCommand.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// AutoCheckCommand.swift — Update detection and nudge scheduling
//
// Schedule:
//   First detection  → softNudge immediately
//   Every hour       → toast (never counts deferral)
//   Every 24h        → softNudge or hardBlock (Later = +1 deferral)
//
// Alert window: schedule.alertStartHour–alertEndHour, skips weekends if configured.
// Test overrides: debug.testToastIntervalMinutes / testNudgeIntervalMinutes

import Foundation
import Darwin

struct AutoCheckCommand {
    let args: [String]
    var isDryRun: Bool { args.contains("--dry-run") }
    var checkOnly: Bool { args.contains("--check-only") }
    var notifyOnly: Bool { args.contains("--notify-only") }
    var installNow: Bool { args.contains("--install-now") }
    var isForced: Bool { args.contains("--force") || checkOnly || notifyOnly || installNow }

    struct DetectedUpdate {
        let version: String
        let name:    String
        let isMajor: Bool
        let isBeta:  Bool
    }

    func run() {
        if isDryRun {
            cliPrint("Dry run: would discover updates and evaluate policy. No state changes, prompts, downloads, installation, or restart.")
            return
        }
        guard let config = try? loadConfig() else { cliError("Cannot load config. Run: push-cli config show"); return }
        if config.debug.dryRun {
            cliPrint("Dry run: would discover updates and evaluate policy. No state changes, prompts, downloads, installation, or restart.")
            return
        }
        guard [checkOnly, notifyOnly, installNow].filter({ $0 }).count <= 1 else {
            cliError("Choose exactly one action: check, notify, or install."); return
        }
        guard getuid() == 0 else { cliError("Run this command with sudo to save discovery results."); return }
        let runOSChecks=config.auto.enabled || isForced
        guard runOSChecks || config.uptime.enabled else { cliPrint("Auto-detection is disabled."); return }
        let audit = RuntimeHealthScope(module:"macos",scheduled:args.contains("--scheduled"))
        defer { audit.finish() }
        // A typo in update.deadline must never switch macOS enforcement off: the
        // override is ignored (automatic deadline applies) and reported on every run.
        if runOSChecks, let invalid = ConfigValueCheck.invalidDeadlineNote(config.update.deadline) {
            cliError(invalid + ". Fix: " + ConfigValueCheck.deadlineExample)
        }
        try? FileManager.default.createDirectory(atPath: managedBase, withIntermediateDirectories: true)
        let lock = open(managedBase + "/auto-check.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { cliError("Cannot open discovery lock."); return }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { cliPrint("Another PUSH check is running; no duplicate action started."); return }
        defer { flock(lock, LOCK_UN) }
        LogRotation.rotateIfNeeded(config: config)
        cliLog("[AutoCheck] Starting checkOnly:\(checkOnly) notifyOnly:\(notifyOnly) installNow:\(installNow) force:\(isForced)")

        if !runOSChecks {performUptimeCheck(config:config);return}
        let current = currentMacOSVersion()
        guard var health = try? loadStateForAction() else {
            cliError("Saved installation state is unreadable. Restore its backup before running update actions."); return
        }
        if !checkOnly {WallpaperEnforcement(config:config).run(running:current)}
        if !checkOnly {InstallRecoveryStore.resolve(running:current)}
        let oldState = health
        let observedBoot=currentBootTimestamp()
        let activity = installationIsActive()
        if let recovery = health.recoverInstallation(running: current, boot: observedBoot,
            target: config.update.targetVersion, active: activity) {
            do { try saveState(health); cliPrint(recovery) }
            catch { cliError("Could not save recovered installation state; no new action started."); return }
            if !checkOnly,oldState.installStarted,!health.installStarted,!health.installCompleted,
               let previousBoot=oldState.installBootTimestamp,let observedBoot,abs(previousBoot-observedBoot)>1,
               RetryPolicy.same(oldState.installTargetVersion ?? "",config.update.targetVersion),!versionGTE(current,config.update.targetVersion) {
                InstallRecoveryStore.failure(config:config,message:"The Mac restarted but did not reach the required macOS version. The update needs another installation attempt.")
            }
            // The 24-hour release must be visible to admins, not only in push.log.
            if recovery == CLIDeferralState.stalePendingReleaseMessage {
                cliLog("[Install] " + recovery)
                if !checkOnly && config.isPastDeadline && config.update.deadlineRecoveryEnabled && !config.debug.dryRun {
                    InstallRecoveryStore.failure(config:config,message:recovery)
                } else {
                    RuntimeHealthScope.note(recovery,error:true)
                    NotificationHistory.record(state:"macOS",outcome:"failed",reason:recovery)
                }
            }
            if !checkOnly && health.installCompleted && !oldState.installCompleted {
                if oldState.installOrigin != "selfService" {NotificationManager(config:config).notifyInstallComplete(version:current,previousVersion:oldState.lastSeenVersion)}
                // Same rule as the EA report: only a root-protected jamf binary runs as root.
                if trustedEntraBinary(config.jamf.binaryPath) {
                    _ = runDirect(config.jamf.binaryPath, ["recon"], discardStderr: true)
                } else if !config.jamf.binaryPath.isEmpty {
                    cliLog("[Jamf] Inventory update skipped: jamf.binaryPath is not a root-protected jamf binary")
                }
            }
        }
        guard activity == false else {
            NotificationHistory.record(state:"macOS",outcome:"delayed",reason:"Competing installer activity is active or cannot be verified",retry:Date().addingTimeInterval(300))
            if let request=UserRequests.take(config:config){UserRequests.result(request,"Another installer is active or cannot be verified. No competing update was started.")}
            cliPrint("An installer or update process is active, or its activity cannot be verified. No competing action was started."); return
        }
        guard !health.installStarted else {
            NotificationHistory.record(state:"macOS",outcome:"delayed",reason:"Installation awaits reboot verification; no duplicate workflow started",retry:Date().addingTimeInterval(300))
            if let request=UserRequests.take(config:config){UserRequests.result(request,"Installation awaits reboot verification. No duplicate update was started.")}
            cliPrint("An installation is awaiting reboot verification; no duplicate installation or new target will be scheduled."); return
        }
        // IT extended a late Mac: a new future update.deadline (config set or a redeployed
        // YAML) for a target whose carried deadline had passed restores the deferral
        // budget once. An unchanged redeploy or a past date changes nothing.
        if let known = try? loadStateForAction(),
           let restored = DiscoveryPolicy.restoringDeferrals(state: known, config: config, current: current),
           let record = restored.deadlineCarry {
            do {
                try saveState(restored)
                let message = DiscoveryPolicy.extensionMessage(record, maxDeferrals: config.update.maxDeferrals)
                cliLog("[AutoCheck] " + message)
                cliPrint(message)
            } catch { cliError("Could not save the restored deferrals; the next check retries.") }
        }
        if config.ddm.enabled, !checkOnly, let version = detectDDMVersion(config: config) {
            NotificationHistory.record(state:"macOS",outcome:"delayed",reason:"Apple DDM manages the update; PUSH stepped aside")
            if let request=UserRequests.take(config:config){UserRequests.result(request,"MDM manages this update. PUSH did not start a competing workflow.")}
            cliPrint("Apple DDM is managing macOS \(version). PUSH will step aside."); return
        }
        cliSection("Checking for macOS updates")
        cliInfo("Current macOS:", current)
        let available = detectAvailableUpdates(config: config)
        let best: DetectedUpdate?
        let currentMajor = Int(current.split(separator: ".").first ?? "0") ?? 0
        let mode = DiscoveryPolicy.targetMode(config: config, current: current)
        cliInfo("Discovery policy:", DiscoveryPolicy.describe(config: config, current: current))
        switch mode {
        case .holding(let target):
            // auto.holdAtTarget: the configured target is also the ceiling.
            cliSuccess("Already compliant with configured target \(target). Holding at \(target) (auto.holdAtTarget).")
            if !checkOnly && !notifyOnly && !installNow {
                if config.auto.autoInstallNonSystemUpdates && (isForced || isWithinAlertWindow(config: config)) { installNonSystemUpdatesQuietly() }
                performUptimeCheck(config: config)
            }
            return
        case .fixedTarget(let target):
            best = available.first { sameOSVersion($0.version, target) }
                ?? DetectedUpdate(version: target, name: config.update.macOSName,
                    isMajor: (Int(target.split(separator:".").first ?? "0") ?? 0)>currentMajor, isBeta: false)
        case .continuing(let target, let major):
            // The fixed target is a minimum: keep this Mac current within its macOS major.
            cliLog("[AutoCheck] Fixed target \(target) is installed (running \(current)); continuing discovery within macOS \(major)")
            best = pickBestUpdate(from: available, config: DiscoveryPolicy.continuationPolicy(config, major: major), current: current)
            if best == nil { cliLog("[AutoCheck] Fixed target \(target) met; no newer eligible macOS \(major) release was found") }
        case .discover:
            best = pickBestUpdate(from: available, config: config, current: current)
        }
        guard let best else {
            if let issue = loadState().lastDiscoveryError, !issue.isEmpty { cliWarning("Discovery incomplete: \(issue)") }
            else { cliSuccess("No newer eligible macOS update was found for this Mac and policy.") }
            if !checkOnly && !notifyOnly && !installNow {
                if config.auto.autoInstallNonSystemUpdates && (isForced || isWithinAlertWindow(config: config)) { installNonSystemUpdatesQuietly() }
                performUptimeCheck(config: config)
            }
            return
        }
        DetectionLog.record(version: best.version)
        handleDetectedUpdate(best, config: config, current: current)
    }

    private func handleDetectedUpdate(_ best: DetectedUpdate, config: CLIConfig, current: String) {
        guard let cfgPath = resolvedConfigPath, let original = try? String(contentsOfFile: cfgPath, encoding: .utf8) else {
            cliError("Cannot reload config; no changes were made."); return
        }
        var cfg = CLIConfig.parse(yaml: original)
        guard DiscoveryPolicy.eligible(version: best.version, beta: best.isBeta, current: current, config: DiscoveryPolicy.eligibilityPolicy(cfg, current: current)) else {
            cliPrint("The selected target is excluded by the current update policy."); return
        }
        let previous = cfg
        let adoption = DiscoveryPolicy.adopt(config: cfg, target: best.version, name: best.name, isMajor: best.isMajor,
            current: current, firstSeen: DetectionLog.firstSeen(version: best.version) ?? Date())
        let changed = adoption.changed
        cfg = adoption.config
        let carry = adoption.carry
        if changed && cfg.update.deadlineTarget != previous.update.deadlineTarget {
            let binding = cfg.update.deadlineTarget
            cliLog("[AutoCheck] Deadline override \(cfg.update.deadline) belongs to macOS \(binding)" + (sameOSVersion(binding, best.version) ? "; it still applies to \(best.version)" : "; \(best.version) uses its own automatic deadline \(cfg.update.automaticDeadline)"))
        }
        if changed, let from = carry.carriedFrom {
            if carry.overdue {
                cliLog("[AutoCheck] macOS \(from) was not installed by its deadline \(carry.carriedDeadline) (running \(current)); \(best.version) keeps that deadline, so this Mac stays overdue and enforcement now asks for \(best.version). Deferrals stay used.")
            } else {
                cliLog("[AutoCheck] macOS \(from) is not installed yet (running \(current)); \(best.version) keeps the earlier deadline \(carry.carriedDeadline) instead of a new automatic window. Deferrals already used still count.")
            }
        } else if changed && carry.previousUnmet {
            cliLog("[AutoCheck] macOS \(previous.update.targetVersion) is not installed yet (running \(current)); \(best.version)'s automatic deadline \(cfg.effectiveDeadline) is earlier and applies. Deferrals already used still count.")
        } else if changed {
            cliLog("[AutoCheck] New target \(best.version) gets a fresh automatic deadline window: \(cfg.effectiveDeadline)")
        }
        guard (try? String(contentsOfFile: cfgPath, encoding: .utf8)) == original else {
            cliError("Configuration changed during discovery; retry to use the new policy."); return
        }
        do { try cfg.updatingDetectionYAML(original).write(toFile: cfgPath, atomically: true, encoding: .utf8) }
        catch { cliError("Could not save detected update; no action started."); return }
        var known = loadState()
        // IT extended a late Mac in a redeployed YAML that also replaced the saved target
        // (the check in run() saw the pre-discovery target): compare the adopted
        // configuration with the carry record discovery is about to replace.
        let extended = DiscoveryPolicy.restoringDeferrals(state: known, config: cfg, current: current)
        if let extended, let record = extended.deadlineCarry {
            known = extended
            do { try saveState(known) } catch { cliError("Could not save the restored deferrals; no action started."); return }
            let message = DiscoveryPolicy.extensionMessage(record, maxDeferrals: cfg.update.maxDeferrals)
            cliLog("[AutoCheck] " + message)
            cliPrint(message)
        }
        // Deferrals belong to one target: a different target (discovered here or set by
        // the admin) starts with a fresh count. The same target rediscovered after a
        // configuration redeploy keeps its count. Older state without a record resets
        // only when discovery changed the target.
        let freshTarget = DiscoveryPolicy.startsFreshDeferrals(counted: known.deferralTarget, target: best.version, changed: changed)
        if !freshTarget && known.deferralTarget == nil {
            known.deferralTarget = best.version
            try? saveState(known)
        }
        if changed && extended == nil {
            known.deadlineCarry = DiscoveryPolicy.carryRecord(carry: carry, newTarget: best.version, existing: known.deadlineCarry)
            if !freshTarget {
                do { try saveState(known) } catch { cliError("Could not save discovery state; no action started."); return }
            }
        }
        if freshTarget {
            var state = known
            state.deferralTarget = best.version
            // A target that inherited an unmet target's deadline does not get a new
            // deferral budget; an overdue one keeps its budget exhausted.
            state.deferralCount = changed ? DiscoveryPolicy.deferralsAfterAdoption(carry: carry, previousCount: known.deferralCount, maxDeferrals: cfg.update.maxDeferrals) : 0
            if state.deferralCount > 0 {
                cliLog("[AutoCheck] New target \(best.version) (deferrals were counted for \(known.deferralTarget ?? "an earlier target")); \(state.deferralCount) of \(cfg.update.maxDeferrals) deferrals stay used because \(previous.update.targetVersion) was not installed")
            } else {
                cliLog("[AutoCheck] New target \(best.version) (deferrals were counted for \(known.deferralTarget ?? "an earlier target")); deferrals start fresh")
            }
            state.nextNudgeDate = .distantPast
            state.nextToastDate = .distantPast
            state.lastToastShownAt = nil
            state.lastToastTarget = nil
            state.deadlineNoticeTarget = nil
            state.notificationPendingSince = Date()
            state.deadlineNoticeShownAt = nil
            state.lastSeenVersion = best.version
            state.installCompleted = false
            do { try saveState(state) } catch { cliError("Could not save discovery state; no action started."); return }
            if changed && !checkOnly && cfg.auto.notifyAdminOnDetection && !cfg.auto.adminWebhookURL.isEmpty {
                sendWebhook(config: cfg, update: best, deadline: cfg.effectiveDeadline)
            }
        }
        cliInfo("Target:", best.version)
        let activeCarry = DiscoveryPolicy.activeCarry(config: cfg, state: loadState())
        cliInfo("Deadline:", cfg.effectiveDeadline + (activeCarry.map { " (" + DiscoveryPolicy.carryNote($0) + ")" } ?? ""))
        cliInfo("Deadline source:", DiscoveryPolicy.deadlineSource(config: cfg, carry: activeCarry))
        if !checkOnly {WallpaperEnforcement(config:cfg).run(running:current)}
        if checkOnly { cliPrint("Check complete. No popup, download, or installation was started."); return }
        if !checkOnly,!installNow,let request=UserRequests.take(config:cfg) {
            switch request.action {
            case .install:
                guard let live=try? loadConfig(),live.auto.enabled,!live.debug.dryRun,live.update.allowUserUpdateRequests,RetryPolicy.same(live.update.targetVersion,request.target),installationIsActive()==false,let pending=try? loadStateForAction(),!pending.installStarted else {UserRequests.result(request,"Live policy or installation state changed; no update was started.");return}
                if live.ddm.enabled,detectDDMVersion(config:live) != nil {UserRequests.result(request,"MDM manages this update; PUSH did not start a competing workflow.");return}
                if live.schedule.skipInstallDuringScreenShare && isUserInMeeting() {UserRequests.result(request,"A meeting or screen share is active; retry after it ends.");return}
                UserRequests.result(request,"Update request accepted. Installation preflight will recheck the configured target and authorization.")
                InstallWorkflow(config:live,skipInitialPrompt:true).run();return
            case .remindOneHour:
                guard !cfg.isPastDeadline else {UserRequests.result(request,"The deadline has passed; reminder scheduling cannot postpone enforcement.");break}
                var reminder=loadState()
                let requested=Date().addingTimeInterval(3600)
                reminder.nextNudgeDate=min(requested,ISO8601DateFormatter().date(from:cfg.effectiveDeadline) ?? requested)
                do {try saveState(reminder);UserRequests.result(request,"The full reminder was scheduled within the deadline. Hourly toasts remain independent.")}catch{UserRequests.result(request,"The reminder could not be saved.")}
                return
            }
        }
        if installNow {
            RuntimeHealthScope.phase("updating","A macOS installation was requested; authorization and preflight checks still apply")
            InstallWorkflow(config: cfg, skipInitialPrompt: true).run()
            return
        }
        if notifyOnly {
            showNudge(config: cfg)
            return
        }
        if !userIsLoggedIn() {runNudgeSchedule(config:cfg);return}
        if !isForced && !cfg.isPastDeadline && !isWithinAlertWindow(config: cfg) {
            NotificationHistory.record(state:"toast",outcome:"delayed",reason:"Outside the explicitly enabled working-hour restriction",retry:Date().addingTimeInterval(300))
            cliPrint("Discovery saved. Outside the alert window; notifications will resume during working hours."); return
        }
        let awareness=loadState()
        if cfg.auto.autoInstallNonSystemUpdates && awareness.notificationPendingSince == nil && awareness.lastToastShownAt != nil { installNonSystemUpdatesQuietly() }
        runNudgeSchedule(config: cfg)
    }

    // MARK: - Nudge schedule

    private func runNudgeSchedule(config: CLIConfig) {
        // Re-read config from disk in case OS detection above wrote new
        // target/deadline values. Fall back to the parameter if reload fails.
        let config = (try? loadConfig()) ?? config
        var state = loadState()
        if !sameOSVersion(state.lastToastTarget ?? "",config.update.targetVersion) {state.queueAwareness();try? saveState(state)}
        guard userIsLoggedIn() else {
            state.queueAwareness();try? saveState(state)
            NotificationHistory.record(state:"toast",outcome:"delayed",reason:"No desktop session; awareness remains queued",retry:Date().addingTimeInterval(300))
            cliPrint("No desktop session: awareness is queued. Deadline preparation can download without installing.")
            BackgroundPreparation(config:config).run()
            return
        }
        if ReminderDeliveryPolicy.ordinaryAwarenessFirst(pending:state.notificationPendingSince != nil,pastDeadline:config.isPastDeadline,automaticInstall:config.update.autoInstallAfterDeadline || config.update.silentInstallAfterDeadline) {
            _ = showToast(config:config)
            return
        }

        cliLog("[AutoCheck] Checking schedule — nextNudge: \(state.nextNudgeDate), nextToast: \(state.nextToastDate)")

        // Uptime check — runs HERE (not earlier in the flow) because we need
        // the post-detection target version to know whether to skip. If an
        // OS update is pending, the uptime evaluator will return .quiet.
        if !isDryRun {
            performUptimeCheck(config: config)
        }

        // ── Deadline enforcement — always checked first ───────────────────────────
        if config.isPastDeadline {
            // Don't start a new install if one is already in progress
            guard !state.installStarted else {
                cliLog("[AutoCheck] Deadline passed but install already in progress — skipping")
                return
            }

            // Defer post-deadline install during active screen share or live meeting.
            // Detection only fires for genuinely-live signals (screensharingd
            // running, mic actively capturing audio) — not for "Zoom is open."
            // This protects users in customer demos / presentations from a
            // forced install at the worst possible moment. Costs at most one
            // hour of enforcement delay (next daemon run will retry).
            if config.schedule.skipInstallDuringScreenShare && isUserInMeeting() {
                cliLog("[AutoCheck] Deadline passed but user is in a meeting/screen share — deferring install one cycle")
                cliPrint("Deadline passed, but a meeting or screen share is active. Will retry next run.")
                return
            }

            switch DeadlineRecoveryController(config:config).review() {
            case .wait:return
            case .retry(let automatic,let failureID):
                guard let live=try? loadConfig(),!live.debug.dryRun,live.auto.enabled,live.isPastDeadline,RetryPolicy.same(live.update.targetVersion,config.update.targetVersion),live.update.deadlineRecoveryEnabled,userIsLoggedIn(),installationIsActive()==false,let pending=try? loadStateForAction(),!pending.installStarted else {cliPrint("Retry deferred: live policy, session or installation safety state changed.");return}
                if live.ddm.enabled,detectDDMVersion(config:live) != nil {cliPrint("Retry deferred to active DDM management.");return}
                if live.schedule.skipInstallDuringScreenShare && isUserInMeeting() {cliPrint("Retry deferred during a meeting or screen share.");return}
                if automatic {
                    guard let failure=try? InstallRecoveryStore.load(),failure.id==failureID,RetryPolicy.automaticAllowed(failure,enabled:live.update.deadlineRecoveryEnabled,pastDeadline:live.isPastDeadline,dryRun:live.debug.dryRun,automaticInstall:live.update.autoInstallAfterDeadline || live.update.silentInstallAfterDeadline,limit:live.update.maxAutomaticRetriesPerDay,now:Date()),RetryPolicy.canRetryNow(failure,automatic:true,now:Date()) else {cliPrint("Automatic retry is no longer eligible.");return}
                    guard InstallRecoveryStore.update(expectedID:failureID,{record in if record?.id==failureID {record?.automaticAttempts=RetryPolicy.attempts(failure,now:Date())+[Date()];record?.phase="retrying"}}) else{return}
                }
                NotificationHistory.record(state:"updateRecovery",outcome:"completed",reason:automatic ? "Recovery countdown became eligible; a guarded automatic retry was requested":"User requested a guarded recovery retry")
                InstallWorkflow(config:live,skipInitialPrompt:true).run();return
            case .none:break
            }
            if config.update.silentInstallAfterDeadline || config.update.autoInstallAfterDeadline {
                let shown=showDeadlineNotice(config:config)
                if !shown && !config.update.silentInstallAfterDeadline {
                    cliPrint("Deadline enforcement is waiting: the awareness notice could not be displayed. It remains queued for retry.")
                    return
                }
            }
            guard userIsLoggedIn() else {
                var queued=loadState();queued.queueAwareness();try? saveState(queued)
                BackgroundPreparation(config:config).run();return
            }
            if config.update.silentInstallAfterDeadline {
                cliLog("[AutoCheck] Deadline passed + silentInstallAfterDeadline=true — silent install")
                cliPrint("Deadline passed. Running silent install (no UI prompt).")
                RuntimeHealthScope.phase("updating","A macOS installation was requested; authorization and preflight checks still apply")
                InstallWorkflow(config: config, skipInitialPrompt: true).run()
                return
            }

            if config.update.autoInstallAfterDeadline {
                cliLog("[AutoCheck] Deadline passed + autoInstallAfterDeadline=true — forced install with UI")
                cliPrint("Deadline passed. Starting forced install with UI.")

                let uiPath = resolveUIBinary()
                if FileManager.default.fileExists(atPath: uiPath),
                   let cfgPath = resolvedConfigPath {
                    // Kill existing push-ui and wait for it to fully exit
                    // before launching new instance — open -a reuses running
                    // instances and ignores new --args, so we must launch directly
                    closePopupWindows()
                    Thread.sleep(forTimeInterval: 1.0)
                    // Launch directly (not via open -a) so --forced flag is always received
                    if let user = consoleUser() {
                        // Argument vector, no shell: user name and paths are never parsed.
                        let launcher = Process()
                        launcher.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                        launcher.arguments = ["asuser", String(user.uid), "/usr/bin/sudo", "-n", "-u", user.name, "--",
                                              uiPath, "--state", "hardBlock", "--config", cfgPath, "--deferrals", String(state.deferralCount), "--forced"]
                        launcher.standardInput = FileHandle.nullDevice
                        launcher.standardOutput = FileHandle.nullDevice
                        launcher.standardError = FileHandle.nullDevice
                        if (try? launcher.run()) != nil { cliLog("[AutoCheck] Forced hardBlock launched directly (uid \(user.uid))") }
                        else { cliLog("[AutoCheck] Forced hardBlock launch failed") }
                    }
                    Thread.sleep(forTimeInterval: 2.0)
                }

                RuntimeHealthScope.phase("updating","A macOS installation was requested; authorization and preflight checks still apply")
                InstallWorkflow(config: config, skipInitialPrompt: true).run()
                return
            }

            // Default: show hardBlock and wait for user to click
        }

        if isForced || state.nextNudgeDate <= Date() {
            // The auto-check lock already prevents duplicate scheduling. Only
            // advance reminder dates after the window actually returns a response.
            showNudge(config:config)
        } else if state.nextToastDate <= Date() {
            cliLog("[AutoCheck] Hourly toast due")
            showToast(config: config)
        } else {
            let nextEvent = min(state.nextNudgeDate, state.nextToastDate)
            let label     = state.nextToastDate < state.nextNudgeDate ? "toast" : "nudge"
            cliSuccess("Nothing due. Next \(label): \(RelativeDateTimeFormatter().localizedString(for: nextEvent, relativeTo: Date()))")
        }
    }

    // MARK: - Show toast (never counts deferral)

    @discardableResult private func showToast(config: CLIConfig) -> Bool {
        guard userIsLoggedIn() else {return false}
        if config.schedule.skipDuringMeetings && isUserInMeeting() {
            NotificationHistory.record(state:"toast",outcome:"delayed",reason:"Meeting restriction deferred the toast; it remains due",retry:Date().addingTimeInterval(300))
            cliPrint("Skipped: user appears to be in a meeting. Toast remains due.");return false
        }
        let uiPath=resolveUIBinary()
        guard FileManager.default.fileExists(atPath:uiPath),let cfgPath=resolvedConfigPath else {
            NotificationHistory.record(state:"toast",outcome:"failed",reason:"Popup app or configuration is missing; no delivery was confirmed",retry:Date().addingTimeInterval(300))
            cliError("The PUSH popup app or configuration is missing. Toast remains due.");return false
        }
        closePopupWindows()
        Thread.sleep(forTimeInterval:0.4)
        let status=runUIBlocking(shellArgument(uiPath)+" --state toast --config "+shellArgument(cfgPath)+" --deferrals "+String(loadState().deferralCount))
        var next=loadState()
        guard next.recordToastResult(status,interval:config.toastIntervalSeconds,target:config.update.targetVersion) else {
            cliWarning("Toast was not confirmed displayed. Its due time has not advanced.");return false
        }
        do {try saveState(next)}catch {cliError("Toast was displayed but its schedule could not be saved.");return false}
        cliLog("[AutoCheck] "+popupResultMessage(state:"toast",exitCode:status))
        if toastRequestedInstall(exitCode:status) {
            RuntimeHealthScope.phase("updating","User requested installation from a live toast")
            InstallWorkflow(config:config,skipInitialPrompt:true).run()
        }
        return true
    }

    private func showDeadlineNotice(config:CLIConfig)->Bool {
        var state=loadState()
        if let shown=state.deadlineNoticeShownAt,sameOSVersion(state.deadlineNoticeTarget ?? "",config.update.targetVersion),Date().timeIntervalSince(shown)<config.toastIntervalSeconds {return true}
        guard let cfgPath=resolvedConfigPath,FileManager.default.fileExists(atPath:resolveUIBinary()) else {return false}
        closePopupWindows()
        let response=runUIBlocking(shellArgument(resolveUIBinary())+" --state toast --deadline-notice --config "+shellArgument(cfgPath),timeoutMinutes:1)
        guard state.recordToastResult(response,interval:config.toastIntervalSeconds,target:config.update.targetVersion) else {state.queueAwareness();try? saveState(state);return false}
        state.deadlineNoticeShownAt=Date();state.deadlineNoticeTarget=config.update.targetVersion
        do {try saveState(state);return true}catch {cliError("Could not save deadline-notice evidence.");return false}
    }

    // MARK: - Show softNudge or hardBlock (Later counts deferral)

    private func showNudge(config: CLIConfig) {
        // Skip if no user is logged in — cannot show UI at login window.
        // Log clearly so IT knows why the nudge was skipped.
        guard userIsLoggedIn() else {
            RuntimeHealthScope.note("No console user is available for the update prompt")
            cliLog("[AutoCheck] No console user logged in — skipping nudge, will retry next run")
            cliPrint("No user logged in. Will retry when a user is at the console.")
            return
        }

        // Skip if user is in a meeting — but NOT if deadline has passed and
        // no deferrals remain (hardBlock still fires in that case)
        let state0        = loadState()
        let noDeferrals0  = state0.deferralCount >= config.update.maxDeferrals
        let isHardBlock   = config.isPastDeadline || noDeferrals0

        if !isForced && !isHardBlock && config.schedule.skipDuringMeetings && isUserInMeeting() {
            cliLog("[AutoCheck] Meeting/presentation detected — skipping nudge, will retry next run")
            cliPrint("Skipped: user appears to be in a meeting.")
            return
        }

        let uiPath = resolveUIBinary()
        guard FileManager.default.fileExists(atPath: uiPath) else {
            cliLog("[AutoCheck] push-ui not found — skipping nudge"); return
        }
        guard let cfgPath = resolvedConfigPath else { return }

        var state = loadState()
        closePopupWindows()
        Thread.sleep(forTimeInterval: 0.4)

        let noDeferrals = state.deferralCount >= config.update.maxDeferrals
        let uiState     = (config.isPastDeadline || noDeferrals) ? "hardBlock" : "softNudge"

        cliLog("[AutoCheck] Showing \(uiState) (deferrals: \(state.deferralCount)/\(config.update.maxDeferrals), pastDeadline: \(config.isPastDeadline))")

        let status = runUIBlocking("\"\(uiPath)\" --state \(uiState) --config \"\(cfgPath)\" --deferrals \(state.deferralCount)")

        guard [0,1,2,3,100].contains(status) else {
            cliWarning("Full prompt was not confirmed displayed; reminder dates remain due.");return
        }
        state.notificationPendingSince=nil
        state.nextToastDate=Date().addingTimeInterval(config.toastIntervalSeconds)
        // Default: push next nudge date forward by one nudge interval.
        // The scheduledDefer case below overrides this with the user-chosen date.
        state.nextNudgeDate = Date().addingTimeInterval(config.nudgeIntervalSeconds)

        let notifier = NotificationManager(config: config)

        switch Int(status) {
        case 0:
            // User clicked Install Now
            cliLog("[AutoCheck] User accepted — starting install workflow")
            try? saveState(state)
            // skipInitialPrompt=true because user already confirmed in this nudge popup
            RuntimeHealthScope.phase("updating","A macOS installation was requested; authorization and preflight checks still apply")
            InstallWorkflow(config: config, skipInitialPrompt: true).run()
            return
        case 1:
            // User clicked Later — ONLY action that costs a deferral
            state.deferralCount += 1

            // Capture deferral reason if user provided one
            let reasonFile = "/tmp/push-deferral-reason"
            if let reason = readConsoleUserSidecar(reasonFile).map({ TextSafety.singleLine($0) }),
               !reason.isEmpty {
                state.deferralReasons.append(reason)
                cliLog("[AutoCheck] Deferral reason: \(reason)")
            }
            try? FileManager.default.removeItem(atPath: reasonFile)

            cliLog("[AutoCheck] Deferred — count \(state.deferralCount)/\(config.update.maxDeferrals)")
            cliPrint("Deferral recorded (\(state.deferralCount)/\(config.update.maxDeferrals)). Next nudge in \(formatInterval(Int(config.nudgeIntervalSeconds)))")

            // Notify if deferrals just exhausted
            if state.deferralCount >= config.update.maxDeferrals {
                notifier.notifyDeferralsExhausted(version: config.update.targetVersion,
                                                   deferrals: state.deferralCount)
            }
        case 3:
            // User picked a specific date/time — no deferral cost.
            // push-ui wrote the chosen ISO date to /tmp/push-scheduled-until.
            let scheduledFile = "/tmp/push-scheduled-until"
            if let iso = readConsoleUserSidecar(scheduledFile)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let scheduledDate = ISO8601DateFormatter().date(from: iso) {
                // Cap to deadline as a safety net (UI also caps, this is defense-in-depth)
                let cappedDate: Date
                if let deadlineDate = ISO8601DateFormatter().date(from: config.effectiveDeadline),
                   scheduledDate > deadlineDate {
                    cappedDate = deadlineDate.addingTimeInterval(-3600)
                    cliLog("[AutoCheck] User picked \(iso) but capped to deadline-1h")
                } else {
                    cappedDate = scheduledDate
                }
                state.nextNudgeDate = cappedDate
                // Don't touch nextToastDate — toasts should keep firing on their
                // normal interval until the scheduled nudge time arrives. The user
                // asked for the *nudge* to be silenced until then, not all activity.
                try? FileManager.default.removeItem(atPath: scheduledFile)

                let f = DateFormatter()
                f.dateStyle = .medium
                f.timeStyle = .short
                cliLog("[AutoCheck] User scheduled reminder for \(f.string(from: cappedDate)) — no deferral counted")
                cliPrint("Reminder scheduled for \(f.string(from: cappedDate)).")
            } else {
                // Couldn't parse the date file — fall back to standard nudge interval
                cliLog("[AutoCheck] Schedule exit code 3 but no valid date found at \(scheduledFile)")
            }
        default:
            // Dismiss (X/ESC) — no deferral cost
            cliLog("[AutoCheck] Dismissed (exit \(status)) — no deferral counted")
        }

        // Notify if deadline just passed
        if config.isPastDeadline && state.deadlineNotifiedAt == nil {
            notifier.notifyDeadlineHit(version: config.update.targetVersion)
            state.deadlineNotifiedAt = Date()
        }

        // Jamf EA report
        let current = currentMacOSVersion()
        notifier.reportJamfEA(
            compliant:  versionGTE(current, config.update.targetVersion),
            current:    current,
            target:     config.update.targetVersion,
            deferrals:  state.deferralCount
        )

        try? saveState(state)
    }

    // MARK: - Alert window

    func isWithinAlertWindow(config: CLIConfig) -> Bool {
        // Use schedule.skipOnVPN — suppresses nudge/toast popups on VPN.
        // preflight.skipOnVPN is a separate flag that blocks downloads/installs
        // and must not be conflated with the alert-window decision.
        if config.schedule.skipOnVPN && PreflightChecks(config: config).isOnVPN() {
            cliLog("[AutoCheck] VPN detected and schedule.skipOnVPN: true — skipping alert window")
            return false
        }

        return ReminderDeliveryPolicy.withinHours(restricted:config.schedule.respectAlertWindow,start:config.schedule.alertStartHour,end:config.schedule.alertEndHour,weekdays:config.schedule.skipWeekends,now:Date())
    }

    // MARK: - Update detection

    private func detectAvailableUpdates(config: CLIConfig) -> [DetectedUpdate] {
        var updates: [DetectedUpdate] = []
        var issues: [String] = []
        var succeeded = false
        do {
            let output = try discoveryOutput("/usr/sbin/softwareupdate", ["--list"], timeout: 180)
            updates = parseUpdates(output: output, config: config)
            succeeded = true
        } catch { issues.append("Apple Software Update: \(error.localizedDescription)") }
        if config.auto.useMist {
            if let binary = trustedMistBinary() {
                do {
                    updates += try compatibleMistUpdates(binary: binary, current: currentMacOSVersion())
                    succeeded = true
                } catch { issues.append("Mist: \(error.localizedDescription)") }
            } else { issues.append("Optional mist-cli is missing or not root-protected; only Apple Software Update was checked.") }
        }
        var state = loadState()
        if succeeded { state.lastDiscoveryDate = Date() }
        state.lastDiscoveryError = issues.isEmpty ? nil : issues.joined(separator: " ")
        do { try saveState(state) } catch { cliError("Could not save discovery health.") }
        for issue in issues { cliLog("[Discovery] \(issue)") }
        return updates
    }

    private func parseUpdates(output: String, config: CLIConfig) -> [DetectedUpdate] {
        var updates: [DetectedUpdate] = []
        let current      = currentMacOSVersion()
        let currentMajor = Int(current.split(separator: ".").first ?? "0") ?? 0
        let lines        = output.components(separatedBy: "\n")

        for line in lines {
            guard line.contains("Title:") && line.contains("Version:") else { continue }
            let title   = field("Title",   from: line)
            let version = field("Version", from: line)
            guard title.lowercased().hasPrefix("macos"), !version.isEmpty, isValidVersion(version),
                  !versionGTE(current, version) else { continue }

            let targetMajor = Int(version.split(separator: ".").first ?? "0") ?? 0
            let isMajor     = targetMajor != currentMajor
            let isBeta      = line.lowercased().contains("beta") || line.lowercased().contains("rc")
            let name        = cleanName(title: title, version: version)
            updates.append(DetectedUpdate(version: version, name: name,
                                          isMajor: isMajor, isBeta: isBeta))
        }

        return updates
    }

    private func field(_ name: String, from line: String) -> String {
        guard let r = line.range(of: "\(name): ") else { return "" }
        return String(line[r.upperBound...]).components(separatedBy: ",").first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func cleanName(title: String, version: String) -> String {
        let stripped = title.replacingOccurrences(of: version, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? "macOS" : stripped
    }

    private func pickBestUpdate(from updates: [DetectedUpdate],
                                config: CLIConfig, current: String) -> DetectedUpdate? {
        updates.filter { DiscoveryPolicy.eligible(version: $0.version, beta: $0.isBeta, current: current, config: config) }
            .sorted { !versionGTE($0.version, $1.version) }.last
    }

    /// Target of an active Apple declarative (DDM) software-update enforcement
    /// that this Mac has not reached yet. A stale declaration for a version
    /// already installed does not make PUSH step aside.
    private func detectDDMVersion(config: CLIConfig) -> String? {
        let decision = ddmStepAside(running: currentMacOSVersion(), graceDays: config.ddm.graceDays)
        let stamp = ISO8601DateFormatter()
        for item in decision.expired {
            cliLog("[DDM] Declaration for macOS \(item.version) had deadline \(item.deadline.map { stamp.string(from: $0) } ?? "?") and the \(config.ddm.graceDays)-day grace has passed; PUSH resumes managing this update")
        }
        for item in decision.undated {
            cliLog("[DDM] Declaration for macOS \(item.version) has no parseable TargetLocalDateTime (\(item.rawDeadline ?? "missing")); stepping aside without a cutoff")
        }
        if let target = decision.target { cliLog("[DDM] Active declaration for macOS \(target); PUSH steps aside") }
        return decision.target
    }

    private func sendWebhook(config: CLIConfig, update: DetectedUpdate, deadline: String) {
        // The webhook URL is a secret (it authorizes posting): never logged; HTTPS only.
        guard let url = URL(string: config.auto.adminWebhookURL), url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { return }
        let type = update.isMajor ? "Major Upgrade" : "Minor Update"
        let body = try? JSONSerialization.data(withJSONObject: [
            "text": "🔔 *PUSH Auto-Detection*\n*Host:* \(ProcessInfo.processInfo.hostName)\n*Update:* \(update.name) \(update.version) (\(type))\n*Deadline:* \(deadline)"
        ])
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let sema = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { _,_,_ in sema.signal() }.resume()
        sema.wait()
    }
}

/// `softwareupdate --list` items that may be installed silently in the
/// background: no restart, shutdown or halt action, and never a macOS item.
/// Firmware/OS items that need a shutdown were previously treated as
/// "non-system" because only "Action: restart" was excluded.
func quietInstallableLabels(_ output: String) -> [String] {
    var labels: [String] = []
    var current = ""
    var disruptive = false
    func flush() {
        if !current.isEmpty && !disruptive && !current.hasPrefix("-") && !current.lowercased().hasPrefix("macos") { labels.append(current) }
    }
    for line in output.components(separatedBy: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("* Label:") {
            flush()
            current = String(trimmed.dropFirst("* Label:".count)).trimmingCharacters(in: .whitespaces)
            disruptive = false
        } else if !current.isEmpty {
            let lower = trimmed.lowercased()
            if lower.contains("action: restart") || lower.contains("action: shut down") || lower.contains("action: shutdown")
                || lower.contains("action: halt") || lower.hasPrefix("title: macos") {
                disruptive = true
            }
        }
    }
    flush()
    return labels
}

// MARK: - Declarative software-update enforcement (DDM)

/// Where macOS keeps declarative software-update enforcement state. The first
/// path is the one macOS 14+ writes (SUCorePersistedStatePolicyFields →
/// Declarations → … → TargetOSVersion); the second is the path earlier PUSH
/// builds read and is kept as a fallback.
let ddmSoftwareUpdateStatePaths = [
    "/private/var/db/softwareupdate/SoftwareUpdateDDMStatePersistence.plist",
    "/Library/Updates/declarative/softwareupdate.plist",
]

/// One software-update declaration found in DDM state: its TargetOSVersion and,
/// when the same dictionary carries one, its TargetLocalDateTime enforcement
/// deadline (local wall-clock time, as Apple's declaration defines it).
struct DDMDeclarationInfo: Equatable {
    let version: String
    let deadline: Date?
    /// The raw deadline value, kept for logging when it could not be parsed.
    let rawDeadline: String?
}

/// Parses a DDM TargetLocalDateTime. Apple's declaration uses a local time
/// without a zone ("2026-12-20T17:00:00"); a value with a zone or fractional
/// seconds, or a plist date, is accepted too. Anything else is nil.
func ddmParseDeadline(_ value: Any?, timeZone: TimeZone = .current) -> Date? {
    if let date = value as? Date { return date }
    guard let raw = value as? String else { return nil }
    let text = raw.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty, text.count <= 64 else { return nil }
    let local = DateFormatter()
    local.locale = Locale(identifier: "en_US_POSIX")
    local.calendar = Calendar(identifier: .gregorian)
    local.timeZone = timeZone
    for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss"] {
        local.dateFormat = format
        if let date = local.date(from: text) { return date }
    }
    let iso = ISO8601DateFormatter()
    if let date = iso.date(from: text) { return date }
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return iso.date(from: text)
}

/// Every valid TargetOSVersion anywhere in a DDM state property list (nested
/// dictionaries, arrays, embedded property-list data, and embedded
/// NSKeyedArchiver archives made only of Foundation collection/value classes),
/// each paired with the TargetLocalDateTime of the same declaration.
///
/// Limitation: an NSKeyedArchiver archive that contains Apple-private classes
/// cannot be decoded with secure coding and is skipped (it then contributes no
/// declaration, so PUSH does not step aside for it).
func ddmDeclarations(plist data: Data) -> [DDMDeclarationInfo] {
    guard data.count <= 4_194_304,
          let root = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return [] }
    var found: [DDMDeclarationInfo] = []
    func walk(_ value: Any, depth: Int, source: Data? = nil) {
        guard depth < 16, found.count < 256 else { return }
        if let dict = value as? [String: Any] {
            if (dict["$archiver"] as? String) == "NSKeyedArchiver" {
                // Decode from the original bytes; the parsed form holds
                // archiver UIDs that cannot be walked directly.
                if let source, let decoded = ddmUnarchive(source) { walk(decoded, depth: depth + 1) }
                return
            }
            if let text = dict["TargetOSVersion"] as? String {
                let version = text.trimmingCharacters(in: .whitespaces)
                if numericOSVersion(version) != nil {
                    let rawDate = dict["TargetLocalDateTime"]
                    let rawText = (rawDate as? String) ?? (rawDate as? Date).map { ISO8601DateFormatter().string(from: $0) }
                    found.append(DDMDeclarationInfo(version: version, deadline: ddmParseDeadline(rawDate), rawDeadline: rawText))
                }
            }
            for (key, item) in dict where key != "TargetOSVersion" && key != "TargetLocalDateTime" {
                walk(item, depth: depth + 1)
            }
        } else if let list = value as? [Any] {
            for item in list { walk(item, depth: depth + 1) }
        } else if let nested = value as? Data, nested.count <= 1_048_576,
                  let inner = try? PropertyListSerialization.propertyList(from: nested, format: nil) {
            walk(inner, depth: depth + 1, source: nested)
        }
    }
    walk(root, depth: 0, source: data)
    return found
}

/// Securely decodes an embedded keyed archive that holds only Foundation
/// dictionaries, arrays, strings, numbers, dates and data. Returns nil (never
/// throws) for anything else, including archives with private classes.
private func ddmUnarchive(_ bytes: Data) -> Any? {
    guard bytes.count <= 4_194_304 else { return nil }
    let allowed: [AnyClass] = [NSDictionary.self, NSArray.self, NSString.self, NSNumber.self, NSDate.self, NSData.self]
    return try? NSKeyedUnarchiver.unarchivedObject(ofClasses: allowed, from: bytes)
}

/// Highest valid TargetOSVersion anywhere in a DDM state property list.
func ddmTargetVersion(plist data: Data) -> String? {
    ddmDeclarations(plist: data).map(\.version).max { !versionGTE($0, $1) }
}

/// Whether PUSH should step aside for Apple declarative software-update
/// enforcement, and why.
struct DDMStepAsideDecision: Equatable {
    /// Highest pending target still inside its deadline + grace (or undated).
    var target: String?
    /// Pending declarations whose deadline + grace has passed: PUSH resumes.
    var expired: [DDMDeclarationInfo] = []
    /// Pending declarations without a parseable deadline (old behaviour: step aside).
    var undated: [DDMDeclarationInfo] = []
}

/// Decides the DDM step-aside from root-owned regular files (no symlinks).
/// A declaration counts while the Mac is below its target AND now is on or
/// before its TargetLocalDateTime + graceDays; a declaration with no parseable
/// deadline keeps the earlier behaviour (step aside) and is reported so it can
/// be logged. The first path holding any pending declaration decides.
func ddmStepAside(running: String, now: Date = Date(), graceDays: Int,
                  paths: [String] = ddmSoftwareUpdateStatePaths,
                  read: (String) -> Data? = { OwnedFileRead.read($0, ownerUID: 0, maxBytes: 4_194_304) }) -> DDMStepAsideDecision {
    let grace = TimeInterval(max(0, min(graceDays, 365))) * 86_400
    for path in paths {
        guard let data = read(path) else { continue }
        let pending = ddmDeclarations(plist: data).filter { !versionGTE(running, $0.version) }
        guard !pending.isEmpty else { continue }
        var decision = DDMStepAsideDecision()
        var active: [String] = []
        for item in pending {
            if let deadline = item.deadline {
                if now <= deadline.addingTimeInterval(grace) { active.append(item.version) }
                else { decision.expired.append(item) }
            } else {
                decision.undated.append(item)
                active.append(item.version)
            }
        }
        decision.target = active.max { !versionGTE($0, $1) }
        return decision
    }
    return DDMStepAsideDecision()
}

/// DDM target that is newer than the running macOS and still inside its
/// deadline + grace.
func ddmPendingTarget(running: String, now: Date = Date(), graceDays: Int = CLIDDMConfig().graceDays,
                      paths: [String] = ddmSoftwareUpdateStatePaths,
                      read: (String) -> Data? = { OwnedFileRead.read($0, ownerUID: 0, maxBytes: 4_194_304) }) -> String? {
    ddmStepAside(running: running, now: now, graceDays: graceDays, paths: paths, read: read).target
}

// MARK: - CLIConfig YAML serializer (minimal, only fields we need to update)

extension CLIConfig {
    func updatingDetectionYAML(_ source: String) -> String {
        var yaml = source
        for (key, value) in [
            ("targetVersion", update.targetVersion), ("macOSName", update.macOSName),
            ("releaseType", update.releaseType), ("deadline", update.deadline),
            ("automaticDeadline", update.automaticDeadline), ("automaticDeadlineTarget", update.automaticDeadlineTarget),
            ("maxDeferrals", String(update.maxDeferrals))
        ] { yaml = updatingYAMLString(yaml, section: ["update"], field: key, value: value) }
        // Only written when it records something, so ordinary configs stay unchanged.
        if !update.deadlineTarget.isEmpty || CLIConfig.parse(yaml: source).update.deadlineTarget != update.deadlineTarget {
            yaml = updatingYAMLString(yaml, section: ["update"], field: "deadlineTarget", value: update.deadlineTarget)
        }

        return yaml
    }

}

// MARK: - Meeting / presentation detection

extension AutoCheckCommand {

    /// Returns true if the user appears to be in a meeting or presenting.
    /// Checks running conferencing apps, active camera/mic, and screen sharing.
    func isUserInMeeting() -> Bool {

        // Check 1: Screen sharing — screensharingd ONLY runs during active screen share.
        // This is 100% accurate, no false positives possible.
        let (screenshared, _) = shell("pgrep -x screensharingd 2>/dev/null")
        if !screenshared.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cliLog("[MeetingCheck] screensharingd active — skipping popup")
            return true
        }

        // Check 2: Microphone actively capturing.
        // ioreg IOAudioEngine only reports "running" when audio is ACTUALLY flowing
        // through an input engine. Returns nothing when mic is idle.
        // Verified accurate on your machine — returned empty when not in a call.
        if isMicrophoneActivelyCapturing() {
            cliLog("[MeetingCheck] Microphone actively capturing — skipping popup")
            return true
        }

        // NOTE: Camera checks removed — every method (lsof, ioreg, avconferenced)
        // produces false positives because Teams/Slack/Zoom keep camera-related
        // background processes running at all times even when not in a call.
        // Screenshare + mic are the reliable signals.

        return false
    }

    /// Returns true only when audio is actively flowing through a mic input engine.
    private func isMicrophoneActivelyCapturing() -> Bool {
        let (result, _) = shell("ioreg -r -c IOAudioEngine -d 4 2>/dev/null | grep -iE 'input.*running|capturing'")
        return !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Run the uptime monitoring check. May launch a popup; never blocks the
    /// rest of auto-check. The popup runs in the user's session via launchctl
    /// asuser so we don't gate on its result here — user's response is handled
    /// by a small follow-up exit-code switch below.
    private func performUptimeCheck(config: CLIConfig) {
        let decision = UptimeCheck(config: config).evaluate()
        switch decision {
        case .quiet:
            return

        case .showWarning(let days, let remaining):
            // Need a console user to show UI to
            guard consoleUser() != nil else {
                cliLog("[Uptime] Warning needed but no console user — will retry next run")
                return
            }
            guard let cfgPath = resolvedConfigPath else { return }
            let uiPath = resolveUIBinary()
            guard FileManager.default.fileExists(atPath: uiPath) else { return }

            cliLog("[Uptime] Showing warning popup (uptime=\(days)d, deferrals remaining=\(remaining))")
            // Block on the popup — exit code 0 = restart now, 1 = later.
            // runUIBlocking adds the launchctl/sudo/open wrapper itself; the command
            // must start with the popup binary or PopupLaunchProtocol refuses it.
            let cmd = UptimePopupCommand.nudge(uiPath: uiPath, configPath: cfgPath, days: days, remaining: remaining)
            let status = runUIBlocking(cmd)

            switch Int(status) {
            case 0:  // Restart Now
                cliLog("[Uptime] User chose Restart Now from warning popup")
                UptimeCheck.performRestart()
            case 1:  // Later
                UptimeCheck.recordDeferral(config: config)
            default: // Dismissed (no Esc/X allowed but defensive)
                cliLog("[Uptime] Warning popup exited with code \(status) — treating as dismissal")
            }

        case .showForce(let days, let timer):
            guard consoleUser() != nil else {
                cliLog("[Uptime] Force needed but no console user — will retry next run")
                return
            }
            guard let cfgPath = resolvedConfigPath else { return }
            let uiPath = resolveUIBinary()
            guard FileManager.default.fileExists(atPath: uiPath) else { return }

            cliLog("[Uptime] Showing FORCE popup (uptime=\(days)d, timer=\(timer)s)")
            let cmd = UptimePopupCommand.force(uiPath: uiPath, configPath: cfgPath, days: days, timerSeconds: timer)
            let status = runUIBlocking(cmd, timeoutMinutes: UptimePopupCommand.forceTimeoutMinutes(timerSeconds: timer))

            // The force popup returns 0 when the user clicks Restart Now or its
            // countdown reaches zero, and the controller returns 100 when the
            // countdown was confirmed visible but push-ui then ended without a
            // receipt (quit/killed after the warning): both restart. Any other
            // result means the countdown was never confirmed visible (launch
            // refused, no window): do not restart a Mac whose user was never
            // warned; retry on the next run.
            guard UptimePopupCommand.restartAllowed(forceResult: status) else {
                cliWarning("[Uptime] Force popup was not confirmed (exit \(status)); no restart. Will retry next run.")
                return
            }
            if status == PopupSessionPolicy.visibleWithoutReceipt {
                cliLog("[Uptime] Force countdown was shown, then the popup ended without a response — enforcing the restart")
            } else {
                cliLog("[Uptime] Force popup completed (exit \(status)) — triggering restart")
            }
            UptimeCheck.performRestart()
        }
    }

    /// Install all non-system updates silently in the background.
    ///
    /// "Non-system" here means anything `softwareupdate --list` flags as NOT
    /// requiring a restart — typically Safari, XProtect, MRT, command-line
    /// tools, Gatekeeper config updates. These can install at any time
    /// without disrupting the user.
    ///
    /// We log all activity but never surface UI for these — they should be
    /// invisible. If install fails, we log it; the next auto-check run will
    /// retry. We never block the rest of auto-check on this — bad failure
    /// mode would be "non-system update fails → user never sees nudges."
    private func installNonSystemUpdatesQuietly() {
        let (listFull, _) = runDirect("/usr/sbin/softwareupdate", ["--list"])
        let listOut = listFull.components(separatedBy: "\n").prefix(200).joined(separator: "\n")
        let labels = parseNonSystemLabels(listOut)
        guard !labels.isEmpty else { return }

        cliLog("[AutoCheck] Non-system updates available: \(labels.count) — installing silently")
        for label in labels {
            // Argument vector: the label is never parsed by a shell.
            let (out, status) = runDirect("/usr/sbin/softwareupdate", ["--install", label, "--no-scan", "--agree-to-license"])
            if status == 0 {
                cliLog("[AutoCheck] Installed non-system update: \(label)")
            } else {
                // Log first 200 chars of output for diagnostics, no popup
                let snippet = out.prefix(200).replacingOccurrences(of: "\n", with: " ")
                cliLog("[AutoCheck] Non-system update '\(label)' failed (exit \(status)): \(snippet)")
            }
        }
    }

    /// Labels safe to install silently; see quietInstallableLabels.
    private func parseNonSystemLabels(_ output: String) -> [String] {
        quietInstallableLabels(output)
    }
}


// MARK: - Read-only catalog access (no download or install commands)
// Developer: Sebastian Santos
struct DiscoveryError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func discoveryOutput(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> String {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent("push-discovery-" + UUID().uuidString)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: folder) }
    let file = folder.appendingPathComponent("output")
    guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
          let output = FileHandle(forWritingAtPath: file.path) else { throw DiscoveryError(message: "Cannot prepare catalog output.") }
    defer { try? output.close() }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output; process.standardError = output
    try process.run()
    let end = Date().addingTimeInterval(timeout)
    while process.isRunning {
        let size = (try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
        if Date() >= end || size > 8_388_608 {
            process.terminate(); kill(process.processIdentifier, SIGKILL); process.waitUntilExit()
            throw DiscoveryError(message: "Catalog query timed out or exceeded the output limit.")
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
    process.waitUntilExit()
    guard process.terminationReason == .exit && process.terminationStatus == 0 else {
        throw DiscoveryError(message: "Catalog query failed (exit \(process.terminationStatus)).")
    }
    guard let size = try fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber, size.intValue <= 8_388_608 else {
        throw DiscoveryError(message: "Catalog output exceeded the size limit.")
    }
    return String(decoding: try Data(contentsOf: file), as: UTF8.self)
}

func parseMistUpdates(_ data: Data, current: String) throws -> [AutoCheckCommand.DetectedUpdate] {
    let object = try JSONSerialization.jsonObject(with: data)
    let items: [[String: Any]]
    if let list = object as? [[String: Any]] { items = list }
    else if let dict = object as? [String: Any], let list = (dict["installers"] ?? dict["items"]) as? [[String: Any]] { items = list }
    else { throw DiscoveryError(message: "Unrecognized catalog format.") }
    return items.compactMap { item in
        let dict = Dictionary(item.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        func text(_ key: String) -> String { dict[key].map { String(describing: $0) } ?? "" }
        let version = text("version"), name = text("name")
        guard numericOSVersion(version) != nil, !versionGTE(current, version) else { return nil }
        if ["false", "no", "0"].contains(text("compatible").lowercased()) { return nil }
        let beta = name.lowercased().contains("beta") || name.lowercased().contains("release candidate")
            || name.lowercased().contains("developer preview") || ["beta", "isbeta"].contains { ["true", "yes", "1"].contains(text($0).lowercased()) }
        return AutoCheckCommand.DetectedUpdate(version: version, name: name.isEmpty ? "macOS" : name,
            isMajor: version.split(separator: ".").first != current.split(separator: ".").first, isBeta: beta)
    }
}

func compatibleMistUpdates(binary: String, current: String) throws -> [AutoCheckCommand.DetectedUpdate] {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("push-mist-list-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    let export = folder.appendingPathComponent("catalog.json")
    _ = try discoveryOutput(binary, ["list", "installer", "--compatible", "--export", export.path], timeout: 180)
    let values = try export.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? Int.max) <= 16_777_216 else {
        throw DiscoveryError(message: "Invalid or oversized catalog export.")
    }
    return try parseMistUpdates(Data(contentsOf: export), current: current)
}

/// push-ui (running as the desktop user) leaves the deferral reason and chosen
/// reminder time in fixed /tmp files. Root reads them only if the file is a
/// regular file owned by the current console user, opened without following
/// links and at most 4 KiB. A symlink planted by another account can no longer
/// make root copy an arbitrary file into state, logs or Jamf inventory.
func readConsoleUserSidecar(_ path: String) -> String? {
    guard let user = consoleUser(), let data = OwnedFileRead.read(path, ownerUID: UInt32(user.uid), maxBytes: 4096) else { return nil }
    return String(data: data, encoding: .utf8)
}
