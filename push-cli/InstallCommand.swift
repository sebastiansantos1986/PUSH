// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: InstallCommand.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// InstallCommand.swift — Full macOS install workflow
//
// Download chain:
//   1. Native pending update check (softwareupdate --list, Action: restart)
//   2. softwareupdate --fetch-full-installer
//   3. mist-cli fallback
//
// Restart flow: user-friendly prompt → preflight → download → install → reboot

import Foundation
import Darwin

/// Carries the authorizing account and its password through the install path.
/// The secret lives in SecretBytes and is overwritten when the credentials are
/// released; `password` creates a short-lived String only for installer stdin
/// and local validation. Never log, persist or pass it in argv.
struct InstallCredentials {
    let username: String
    let secret: SecretBytes
    let source: CredentialSourceKind
    /// True if these credentials are the user's own saved or prompted password.
    /// If the installer rejects them, the failure handler deletes a stale saved
    /// entry so the user is asked again on the next attempt.
    let fromSavedUserPassword: Bool

    init(username: String, password: String, source: CredentialSourceKind, fromSavedUserPassword: Bool = false) {
        self.username = username
        self.secret = SecretBytes(password)
        self.source = source
        self.fromSavedUserPassword = fromSavedUserPassword
    }
    init(_ sourced: SourcedCredential) {
        username = sourced.account
        secret = sourced.secret
        source = sourced.source
        fromSavedUserPassword = sourced.fromUserPassword
    }
    var password: String { secret.stringValue() }
}

final class SelfServiceInstallContext {
    var credentials:InstallCredentials?
    var failure:String?
    var staged=false
}
struct InstallWorkflow {
    let config: CLIConfig
    var selfService:SelfServiceInstallContext?=nil
    var configPathOverride:String?=nil
    private var popupSuffix:String {selfService == nil ? "":" --self-service-offer"}
    // Set true when called from AutoCheck after user already clicked Install —
    // avoids showing a second confirmation popup.
    var skipInitialPrompt: Bool = false

    func run() {
        guard numericOSVersion(config.update.targetVersion) != nil else {
            cliError("A complete numeric macOS target version is required (for example 26.1).")
            return
        }
        if config.auto.maximumMajorVersion>0,let target=numericOSVersion(config.update.targetVersion)?.first,target>config.auto.maximumMajorVersion {
            cliError("The target exceeds the selected macOS generation limit. No installation was started.");return
        }
        // Dry run exits before UI, downloads, credentials, state writes, or installer execution.
        if config.debug.dryRun {
            cliPrint("Dry run: would install macOS \(config.update.targetVersion). No actions performed.")
            return
        }
        guard getuid() == 0 else { cliError("Installation requires root."); return }
        guard installationIsActive() == false else {
            cliError("Another installer/update is active, or activity cannot be verified. Installation was not started."); return
        }
        guard preparePushRuntime() else { cliError("Cannot prepare secure runtime directory."); return }
        // Kernel-held lock prevents concurrent workflows, and is released after a crash.
        try? FileManager.default.createDirectory(atPath: managedBase, withIntermediateDirectories: true)
        let lock = open(managedBase + "/install.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { cliError("Cannot open installation lock."); return }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { cliInfo("Installation:", "Already running"); return }
        defer { flock(lock, LOCK_UN) }
        guard let pending = try? loadStateForAction() else {
            cliError("Saved installation state is unreadable. No installation was started."); return
        }
        guard !pending.installStarted else {
            cliInfo("Installation:", "Awaiting reboot verification. Run auto-check after restarting.")
            return
        }
        if versionGTE(currentMacOSVersion(), config.update.targetVersion) {
            cliSuccess("This Mac already meets the requested macOS version.")
            return
        }
        if let requested=AppleHardwareCatalog.major(config.update.targetVersion),let current=AppleHardwareCatalog.major(currentMacOSVersion()),requested>current {
            let support=AppleHardwareReader.assessment(target:config.update.targetVersion)
            if support.state == .unsupported {
                let message="Hardware is not supported for the selected macOS major. "+support.reason
                if selfService != nil {showError(message,uiPath:resolveUIBinary(),cfgPath:configPathOverride ?? resolvedConfigPath ?? "");return}
                cliError(message);InstallRecoveryStore.failure(config:config,message:message)
                _=StandalonePopupLauncher.show(support.notice());return
            }
            if support.state == .unknown {cliLog("[Hardware] Compatibility not verified; no support claim made. Existing installer/platform checks remain required.")}
        }
        cliLog("[Install] Starting for \(config.update.targetVersion)")

        // Prevent sleep for the entire install workflow — download + install can
        // take 20-30 min and we cannot have the machine sleep mid-way.
        // Redirect stdout/stderr to /dev/null so caffeinate doesn't inherit the
        // shell pipe file descriptors — otherwise shell() blocks indefinitely.
        let caffeinatePID = ProcessInfo.processInfo.processIdentifier
        shell("caffeinate -d -i -s -w \(caffeinatePID) >/dev/null 2>&1 &")
        cliLog("[Install] caffeinate started (attached to PID \(caffeinatePID)) — sleep prevented")

        let uiPath  = resolveUIBinary()
        let cfgPath = configPathOverride ?? resolvedConfigPath ?? ""
        if selfService != nil {
            guard offerPreflight(uiPath:uiPath,cfgPath:cfgPath) else{return}
            if isAppleSilicon(){selfService?.credentials=resolveInstallCredentials(uiPath:uiPath,cfgPath:cfgPath,skipInitialPrompt:true,contextLabel:"Self Service")}
            guard credentialsAreUsable(selfService?.credentials,uiPath:uiPath,cfgPath:cfgPath) else{return}
            cliLog("[Auth] Self Service authorization accepted; credentials remain in memory until installer handoff.")
        }

        // Select by actual running/target generations, not a stale releaseType label.
        let running=currentMacOSVersion()
        let sameGeneration=numericOSVersion(running)?.first==numericOSVersion(config.update.targetVersion)?.first
        let listing=sameGeneration ? nativeOSUpdateCatalog():("",Int32(0))
        switch MacOSUpdateRouting.route(running:running,target:config.update.targetVersion,listing:listing.0,catalogSucceeded:listing.1==0,maximumMajor:config.auto.maximumMajorVersion,skipBetas:config.auto.skipBetas) {
        case .compliant:cliSuccess("This Mac already meets the requested macOS version.");return
        case .native(let update):
            cliLog("[Install] Route: native softwareupdate; running \(running), minimum \(config.update.targetVersion), offered \(update.version), label \(update.label)")
            cliPrint("Installing the Apple Software Update offer for macOS \(update.version) (minimum required: \(config.update.targetVersion)).")
            installNativePendingUpdate(update:update,uiPath:uiPath,cfgPath:cfgPath);return
        case .unavailable(let reason):showError(reason,uiPath:uiPath,cfgPath:cfgPath);return
        case .fullInstaller:cliLog("[Install] Route: full installer for major upgrade \(running) → \(config.update.targetVersion)")
        }

        // ── Step 2: Find or download installer ─────────────────────────────
        let installerPath: String?
        if let existing = findExistingInstaller() {
            cliLog("[Install] Using existing installer: \(existing)")
            installerPath = existing
        } else {
            installerPath = downloadInstaller(uiPath: uiPath, cfgPath: cfgPath)
        }

        guard let installer = installerPath else {
            let contact = config.ui.itContactEmail.isEmpty ? "IT support" : config.ui.itContactEmail
            showError("Could not download the macOS installer. Contact \(contact).",
                      uiPath: uiPath, cfgPath: cfgPath)
            exit(1)
        }

        if selfService != nil {
            beginInstall(installer:installer,uiPath:uiPath,cfgPath:cfgPath);return
        }
        // ── Step 3: Prompt restart ──────────────────────────────────────────
        // Skip if user already clicked Install in the AutoCheck nudge popup.
        if skipInitialPrompt {
            cliLog("[Install] Skipping restart prompt — user already accepted in nudge")
            beginInstall(installer: installer, uiPath: uiPath, cfgPath: cfgPath)
        } else {
            promptRestart(installer: installer, uiPath: uiPath, cfgPath: cfgPath)
        }
    }

    // MARK: - Native pending update

    private func installNativePendingUpdate(update:NativeOSUpdate, uiPath: String, cfgPath: String) {
        shell("pkill -x push-ui 2>/dev/null || true")
        Thread.sleep(forTimeInterval: 0.3)

        // Skip confirmation prompt if user already accepted (from nudge or forced install)
        if !skipInitialPrompt {
            let status = runUIBlocking("\"\(uiPath)\" --state softNudge --config \"\(cfgPath)\" --deferrals 0")
            guard Int(status) == 0 else {
                cliLog("[Install] User deferred native update")
                return
            }
        } else {
            cliLog("[Install] Skipping native update prompt — user already accepted or forced install")
        }

        // Resolve credentials before showing installing UI
        var creds: InstallCredentials? = nil
        if let offer=selfService {creds=offer.credentials}
        else if isAppleSilicon() {
            creds = resolveInstallCredentials(uiPath: uiPath, cfgPath: cfgPath,
                                              skipInitialPrompt: skipInitialPrompt,
                                              contextLabel: "native path")
        }

        guard credentialsAreUsable(creds, uiPath: uiPath, cfgPath: cfgPath) else { return }
        let checks = PreflightChecks(config: config)
        if let result = checks.checkBattery(), case .fail(let reason, _) = result {
            showError(reason, uiPath: uiPath, cfgPath: cfgPath); return
        }
        if let result = checks.checkDisk(PreflightChecks.availableDiskGB()), case .fail(let reason, _) = result {
            showError(reason, uiPath: uiPath, cfgPath: cfgPath); return
        }
        guard let user = consoleUser() else {
            cliLog("[Install] No console user found — cannot trigger native update")
            return
        }

        if selfService != nil {
            guard downloadNativeOffer(update,uiPath:uiPath,cfgPath:cfgPath),offerRestartNotice(uiPath:uiPath,cfgPath:cfgPath),offerPreflight(uiPath:uiPath,cfgPath:cfgPath) else{return}
        }
        launchUIAsUser("\"\(uiPath)\" --state installing --config \"\(cfgPath)\" --quick-restart"+popupSuffix)
        Thread.sleep(forTimeInterval: 2.0)

        streamNativeInstall(update:update,creds:creds,user:user)
    }

    private func streamNativeInstall(update:NativeOSUpdate, creds: InstallCredentials?, user: (name: String, uid: Int)) {
        var arguments = ["asuser", String(user.uid), "/usr/bin/sudo", "-u", "root", "--",
            "/usr/sbin/softwareupdate", "--install", update.label, "--restart", "--force", "--no-scan", "--agree-to-license"]
        if let creds { arguments += ["--user", creds.username, "--stdinpass"] }
        performInstaller(executable: "/bin/launchctl", arguments: arguments, creds: creds,
                         uiPath:resolveUIBinary(),cfgPath:configPathOverride ?? resolvedConfigPath ?? "",nativeVersion:update.version)
    }

    private func parseNativeProgress(_ line: String) -> Double? {
        guard line.contains("%"),
              let regex = try? NSRegularExpression(pattern: #"(\d+\.?\d*)\s*%"#),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line),
              let value = Double(String(line[range]))
        else { return nil }
        return min(1.0, value / 100.0)
    }

    private func offerPreflight(uiPath:String,cfgPath:String)->Bool {
        let checks=PreflightChecks(config:config)
        if let result=checks.checkDisk(PreflightChecks.availableDiskGB()),case .fail(let reason,_)=result {
            _=runUIBlocking(shellArgument(uiPath)+" --state preflightDisk --config "+shellArgument(cfgPath)+popupSuffix+" --disk-available "+String(PreflightChecks.availableDiskGB())+" --disk-required "+String(config.preflight.minDiskSpaceGB))
            showError("Free disk space and retry the Self Service item. "+reason,uiPath:uiPath,cfgPath:cfgPath);return false
        }
        if let result=checks.checkBattery(),case .fail = result {
            guard runUIBlocking(shellArgument(uiPath)+" --state preflightPower --config "+shellArgument(cfgPath)+popupSuffix)==0,checks.checkBattery()==nil else {
                showError("Power/battery requirements were not satisfied. Retry after connecting power.",uiPath:uiPath,cfgPath:cfgPath);return false
            }
        }
        return true
    }
    private func offerRestartNotice(uiPath:String,cfgPath:String)->Bool {
        shell("pkill -x push-ui 2>/dev/null || true")
        guard offerPreflight(uiPath:uiPath,cfgPath:cfgPath) else{return false}
        let result=runUIBlocking(shellArgument(uiPath)+" --state rebooting --config "+shellArgument(cfgPath)+popupSuffix,timeoutMinutes:3)
        guard result==0 else {showError("The restart/installation notice was not acknowledged. No installation started.",uiPath:uiPath,cfgPath:cfgPath);return false}
        return true
    }
    private func downloadNativeOffer(_ update:NativeOSUpdate,uiPath:String,cfgPath:String)->Bool {
        let progressPath="/private/var/run/com.push/download-progress"
        try? "0\nPreparing Apple Software Update download…".write(toFile:progressPath,atomically:true,encoding:.utf8)
        defer{try? FileManager.default.removeItem(atPath:progressPath)}
        shell("pkill -x push-ui 2>/dev/null || true")
        launchUIAsUser("\"\(uiPath)\" --state downloading --config "+shellArgument(cfgPath)+" --download-subtitle "+shellArgument("Downloading macOS "+update.version+" with Software Update…"))
        let (_,status)=runDirect("/usr/sbin/softwareupdate",["--download",update.label,"--agree-to-license"]){chunk in
            for line in chunk.components(separatedBy:.newlines){if let progress=parseNativeProgress(line){try? "\(progress)\nDownloading macOS \(update.version) with Software Update…".write(toFile:"/private/var/run/com.push/download-progress",atomically:true,encoding:.utf8)}}
        }
        guard status==0 else{showError("Apple Software Update download failed. Retry in Self Service or contact IT.",uiPath:uiPath,cfgPath:cfgPath);return false}
        return true
    }

    // MARK: - Restart prompt

    private func promptRestart(installer: String, uiPath: String, cfgPath: String) {
        var state = loadState()
        shell("pkill -x push-ui 2>/dev/null || true")
        Thread.sleep(forTimeInterval: 0.4)

        let noDeferrals = state.deferralCount >= config.update.maxDeferrals
        let uiState     = (config.isPastDeadline || noDeferrals) ? "hardBlock" : "softNudge"

        let status = runUIBlocking("\"\(uiPath)\" --state \(uiState) --config \"\(cfgPath)\" --deferrals \(state.deferralCount)")

        state.nextNudgeDate = Date().addingTimeInterval(config.nudgeIntervalSeconds)

        switch Int(status) {
        case 0:
            cliLog("[Install] User accepted — proceeding")
            try? saveState(state)
            beginInstall(installer: installer, uiPath: uiPath, cfgPath: cfgPath)
        case 1:
            guard !config.isPastDeadline && !noDeferrals else {
                showGraceCountdown(installer: installer, uiPath: uiPath, cfgPath: cfgPath)
                return
            }
            state.deferralCount += 1
            state.nextNudgeDate  = Date().addingTimeInterval(config.nudgeIntervalSeconds)
            try? saveState(state)
            cliLog("[Install] Deferred — count \(state.deferralCount)")
        default:
            try? saveState(state)
        }
    }

    private func showGraceCountdown(installer: String, uiPath: String, cfgPath: String) {
        shell("pkill -x push-ui 2>/dev/null || true")
        Thread.sleep(forTimeInterval: 0.3)
        let status = runUIBlocking("\"\(uiPath)\" --state rebooting --config \"\(cfgPath)\"")
        if Int(status) == 0 {
            beginInstall(installer: installer, uiPath: uiPath, cfgPath: cfgPath)
        } else {
            cliLog("[Install] Grace countdown dismissed — retrying in 30 minutes")
            Thread.sleep(forTimeInterval: 30 * 60)
            beginInstall(installer: installer, uiPath: uiPath, cfgPath: cfgPath)
        }
    }

    // MARK: - Install

    private func beginInstall(installer: String, uiPath: String, cfgPath: String) {
        let checks = PreflightChecks(config: config)
        if selfService != nil, !offerPreflight(uiPath:uiPath,cfgPath:cfgPath) {return}

        // Battery preflight
        if let r = checks.checkBattery(), case .fail(let reason, _) = r {
            cliLog("[Install] Battery preflight failed: \(reason)")
            showError(reason, uiPath: uiPath, cfgPath: cfgPath)
            return
        }

        // Disk space preflight — check BEFORE running startosinstall.
        // The installer needs space to apply the upgrade, separate from the download.
        let availableGB = PreflightChecks.availableDiskGB()
        cliLog("[Preflight] Disk space: \(String(format: "%.1f", availableGB)) GB available")
        if let r = checks.checkDisk(availableGB), case .fail(let reason, _) = r {
            cliLog("[Install] Disk preflight failed: \(reason)")
            shell("pkill -x push-ui 2>/dev/null || true")
            Thread.sleep(forTimeInterval: 0.3)
            let needed = Double(config.preflight.minDiskSpaceGB)
            launchUIAsUser("\"\(uiPath)\" --state preflightDisk --config \"\(cfgPath)\" --disk-available \(String(format: "%.1f", availableGB)) --disk-required \(String(format: "%.0f", needed))")
            cliLog("[Install] Disk space popup shown — \(reason)")
            return
        }

        var creds: InstallCredentials? = nil
        if let offer=selfService {creds=offer.credentials}
        else if isAppleSilicon() {
            creds = resolveInstallCredentials(uiPath: uiPath, cfgPath: cfgPath,
                                              skipInitialPrompt: skipInitialPrompt,
                                              contextLabel: "startosinstall")
        }
        guard credentialsAreUsable(creds, uiPath: uiPath, cfgPath: cfgPath) else { return }

        shell("pkill -x push-ui 2>/dev/null || true")
        Thread.sleep(forTimeInterval: 0.3)
        launchUIAsUser("\"\(uiPath)\" --state installing --config \"\(cfgPath)\""+popupSuffix)
        Thread.sleep(forTimeInterval: 2.0)

        runStartOSInstall(installer: installer, creds: creds,
                          uiPath: uiPath, cfgPath: cfgPath)
    }

    // MARK: - Download chain

    private func downloadInstaller(uiPath: String, cfgPath: String) -> String? {
        let version     = config.update.targetVersion
        let downloadDir = "\(managedBase)/downloads"
        let checks      = PreflightChecks(config: config)

        // Network reachability check before starting download
        if !checks.checkNetworkReachability() {
            cliLog("[Install] Network unreachable — cannot download")
            showError("Cannot reach Apple servers. Check your internet connection.",
                      uiPath: uiPath, cfgPath: cfgPath)
            exit(1)
        }

        guard AppleInstallerTrust.prepareDownloadDirectory() else {
            showError("PUSH could not prepare its protected installer download folder.", uiPath: uiPath, cfgPath: cfgPath)
            return nil
        }

        shell("pkill -x push-ui 2>/dev/null || true")
        Thread.sleep(forTimeInterval: 0.5)
        launchUIAsUser("\"\(uiPath)\" --state downloading --config \"\(cfgPath)\" --download-progress 0 --download-subtitle \"Preparing download…\"")
        Thread.sleep(forTimeInterval: 1.0)

        let isMajor = (numericOSVersion(version)?.first ?? 0) > (numericOSVersion(currentMacOSVersion())?.first ?? 0)

        // ── Major upgrade: use mist-cli first (more reliable for full installers) ──
        // mist-cli downloads directly from Apple CDN with proper retry and progress.
        // softwareupdate --fetch-full-installer can fail on managed devices with MDM
        // restrictions and sometimes downloads a stub rather than the full installer.
        if isMajor, let mist = findMistCLI() {
            cliLog("[Install] Major upgrade — using mist-cli as primary download method")
            try? "0.01\nConnecting to Apple servers…"
                .write(toFile: "/private/var/run/com.push/download-progress", atomically: true, encoding: .utf8)

            let mistOK = streamDownload(
                executable: mist, arguments: ["download", "installer", version, "application", "--output-directory", downloadDir, "--compatible", "--force", "--no-ansi"],
                tool: "mist-cli"
            )
            if mistOK, let found = findExistingInstaller() {
                cliLog("[Install] mist-cli succeeded: \(found)")
                finishDownloadUI()
                return found
            }
            cliLog("[Install] mist-cli failed — falling back to softwareupdate")
            try? "0.01\nSwitching to alternate download method…"
                .write(toFile: "/private/var/run/com.push/download-progress", atomically: true, encoding: .utf8)
            Thread.sleep(forTimeInterval: 1.5)
        } else if isMajor {
            cliLog("[Install] Major upgrade — mist-cli not found, using softwareupdate")
        }

        // ── Minor update / mist-cli fallback: softwareupdate --fetch-full-installer ──
        // softwareupdate resumes automatically if a .partial file exists in cache.
        let (cachedPartial, _) = shell("find /private/var/folders -maxdepth 12 -name 'InstallAssistant.pkg.partial' 2>/dev/null | head -1")
        let partial = cachedPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        if !partial.isEmpty {
            let sizeOut = diskUsage(partial, humanReadable: true)
            let sz = sizeOut.trimmingCharacters(in: .whitespaces)
            cliLog("[Install] Found partial download (\(sz)) — softwareupdate will resume")
            try? "0.01\nResuming previous download (\(sz) already downloaded)…"
                .write(toFile: "/private/var/run/com.push/download-progress", atomically: true, encoding: .utf8)
        }

        cliLog("[Install] Using softwareupdate --fetch-full-installer \(version)")
        let swuOK = streamDownload(
            executable: "/usr/sbin/softwareupdate", arguments: ["--fetch-full-installer", "--full-installer-version", version],
            tool: "softwareupdate"
        )
        if swuOK, let found = findExistingInstaller() {
            cliLog("[Install] softwareupdate succeeded: \(found)")
            finishDownloadUI()
            return found
        }
        cliLog("[Install] softwareupdate failed — trying mist-cli as last resort")

        try? "0.01\nSwitching to alternate download method…"
            .write(toFile: "/private/var/run/com.push/download-progress", atomically: true, encoding: .utf8)
        Thread.sleep(forTimeInterval: 1.5)

        // Last resort: mist-cli for minor updates if softwareupdate also failed
        guard let mist = findMistCLI() else {
            cliLog("[Install] mist-cli not found — all methods exhausted")
            finishDownloadUI(success: false)
            return nil
        }
        cliLog("[Install] Last resort — mist-cli at \(mist)")
        let mistOK2 = streamDownload(
            executable: mist, arguments: ["download", "installer", version, "application", "--output-directory", downloadDir, "--compatible", "--force", "--no-ansi"],
            tool: "mist-cli"
        )
        if mistOK2, let found = findExistingInstaller() {
            cliLog("[Install] mist-cli (last resort) succeeded: \(found)")
            finishDownloadUI()
            return found
        }

        cliLog("[Install] All download methods exhausted")
        finishDownloadUI(success: false)
        return nil
    }

    @discardableResult
    private func streamDownload(executable: String, arguments: [String], tool: String) -> Bool {
        let directory = URL(fileURLWithPath: "/private/var/run/com.push").appendingPathComponent(UUID().uuidString)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700]) } catch { return false }
        defer { try? FileManager.default.removeItem(at: directory) }
        let logFile = directory.appendingPathComponent("download.log").path
        guard FileManager.default.createFile(atPath: logFile, contents: nil, attributes: [.posixPermissions: 0o600]),
              let output = FileHandle(forWritingAtPath: logFile) else { return false }
        defer { try? output.close() }
        let expectedBytes = getExpectedInstallerSize(version: config.update.targetVersion)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        do { try process.run() }
        catch { cliLog("[Install] Cannot launch \(tool)"); return false }

        var lastProgress    = 0.0
        var processedLines  = 0
        var pulseTick       = 0
        var dynamicExpected = expectedBytes  // expands if file exceeds initial estimate
        var lastFileBytes   = Int64(0)
        var plateauTicks    = 0              // tracks how long progress is near the cap

        while process.isRunning {
            Thread.sleep(forTimeInterval: 3.0)

            // Parse stdout lines — used for mist-cli (outputs real %)
            // For softwareupdate we skip since its % is an internal stage counter
            if let raw = try? String(contentsOfFile: logFile, encoding: .utf8) {
                let lines    = raw.components(separatedBy: CharacterSet(charactersIn: "\r\n")).filter { !$0.isEmpty }
                let newLines = Array(lines.dropFirst(processedLines))
                processedLines = lines.count
                for line in newLines {
                    cliLog("[\(tool)] \(line)")
                    guard tool != "softwareupdate" else { continue }
                    guard let progress = parseProgress(line) else { continue }
                    guard abs(progress - lastProgress) > 0.005 else { continue }
                    lastProgress = progress
                    let subtitle = progressSubtitle(progress: progress, line: line, tool: tool)
                    try? "\(String(format: "%.3f", progress))\n\(subtitle)"
                        .write(toFile: "/private/var/run/com.push/download-progress", atomically: true, encoding: .utf8)
                }
            }

            // Disk-based tracking — works for both softwareupdate and mist-cli
            // (mist-cli buffers stdout when piped so we can't rely on its % output)
            if tool == "softwareupdate" || tool == "mist-cli" {
                let currentBytes = rawInstallerBytes()

                // KEY FIX: mdmclient DownloadSize is the network payload size.
                // The .partial file on disk is larger (verification + staging overhead).
                // Dynamically expand our expected size whenever the file exceeds it
                // so progress never freezes at a cap while download is still running.
                if currentBytes > dynamicExpected {
                    dynamicExpected = Int64(Double(currentBytes) * 1.20) // 20% headroom
                    cliLog("[Install] Expanded expected to \(dynamicExpected / 1_048_576) MB (file exceeded estimate)")
                }

                let fileProgress  = dynamicExpected > 0 ? Double(currentBytes) / Double(dynamicExpected) : 0.0
                let cappedProgress = min(0.96, fileProgress) // reserve last 4% for verification

                if currentBytes > 0 {
                    let growing = currentBytes > lastFileBytes
                    lastFileBytes = currentBytes

                    if cappedProgress > lastProgress + 0.003 {
                        lastProgress = cappedProgress
                        plateauTicks = 0
                    } else {
                        plateauTicks += 1
                    }

                    let pct = String(format: "%.1f", lastProgress * 100)
                    let mbDone = currentBytes / 1_048_576
                    let gbDone = mbDone / 1024
                    let gbExp  = dynamicExpected / 1_073_741_824

                    let subtitle: String
                    if plateauTicks > 4 && lastProgress > 0.88 {
                        // Progress has plateaued near the top — file still growing
                        subtitle = growing
                            ? "Downloading macOS… \(gbDone) of \(gbExp) GB"
                            : "Verifying download, please wait…"
                    } else {
                        subtitle = "Downloading macOS… \(pct)%"
                    }

                    try? "\(String(format: "%.3f", lastProgress))\n\(subtitle)"
                        .write(toFile: "/private/var/run/com.push/download-progress", atomically: true, encoding: .utf8)
                    cliLog("[Install] Progress: \(pct)% (\(mbDone) MB / \(dynamicExpected / 1_048_576) MB expected)")

                } else if lastProgress < 0.01 {
                    pulseTick += 1
                    let pulseVal = 0.02 + 0.02 * Double(pulseTick % 8)
                    let dots = String(repeating: ".", count: (pulseTick % 3) + 1)
                    try? "\(String(format: "%.3f", pulseVal))\nConnecting to Apple servers\(dots)"
                        .write(toFile: "/private/var/run/com.push/download-progress", atomically: true, encoding: .utf8)
                } else {
                    let pct = String(format: "%.1f", lastProgress * 100)
                    try? "\(String(format: "%.3f", lastProgress))\nDownloading macOS… \(pct)%"
                        .write(toFile: "/private/var/run/com.push/download-progress", atomically: true, encoding: .utf8)
                }
            }

        }
        process.waitUntilExit()
        let success = process.terminationStatus == 0
        if !success { cliLog("[Install] \(tool) failed with exit status \(process.terminationStatus)") }
        return success
    }

    /// Raw bytes written to the installer — checks softwareupdate, mist-cli temp dir, and lsof.
    private func rawInstallerBytes() -> Int64 {
        var largest = Int64(0)

        func checkPath(_ path: String) {
            let sizeStr = diskUsage(path)
            if let kb = Int64(sizeStr.trimmingCharacters(in: .whitespacesAndNewlines)), kb > 0 {
                let bytes = kb * 1024
                if bytes > largest { largest = bytes }
            }
        }

        // softwareupdate: find open .partial file via lsof
        let (lsofOut, _) = shell("lsof -c softwareupdate 2>/dev/null | awk '{print $NF}' | grep -E '.partial$|.pkg$|.dmg$' | head -5")
        for line in lsofOut.components(separatedBy: "\n") {
            let path = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty, path.hasPrefix("/") else { continue }
            checkPath(path)
        }

        // mist-cli: check its temp download directory (buffered stdout = no real-time %)
        for dir in ["/private/tmp/com.ninxsoft.mist", "/tmp/com.ninxsoft.mist"] {
            if FileManager.default.fileExists(atPath: dir) { checkPath(dir) }
        }

        // mist-cli open files via lsof
        let (mistLsof, _) = shell("lsof -c mist 2>/dev/null | awk '{print $NF}' | grep -v DEL | grep -E '.pkg$|.dmg$|.app$' | head -3")
        for line in mistLsof.components(separatedBy: "\n") {
            let path = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty, path.hasPrefix("/") else { continue }
            checkPath(path)
        }

        // Fallback: final .app in /Applications after extraction
        if largest == 0 {
            let (appOut, _) = shell("find /Applications -maxdepth 2 -name 'Install*.app' -type d 2>/dev/null | head -1")
            let appPath = appOut.trimmingCharacters(in: .whitespacesAndNewlines)
            if !appPath.isEmpty { checkPath(appPath) }
        }
        return largest
    }

    /// Track download progress using lsof to find the exact file softwareupdate
    /// is writing. The .partial file is buried 15+ levels deep in /private/var/folders
    /// so find with maxdepth never reaches it. lsof finds it instantly regardless of depth.
    private func installerDiskProgress(expectedBytes: Int64) -> Double? {
        guard expectedBytes > 0 else { return nil }

        var largestBytes: Int64 = 0

        // Primary: lsof to find the open .partial file, then du -sk for actual bytes
        // written (NOT stat -f%z which returns pre-allocated size immediately).
        // macOS pre-allocates the full file size on disk so stat shows 100% instantly.
        // du reports only actual blocks written — true download progress.
        let (lsofOut, _) = shell("lsof -c softwareupdate 2>/dev/null | awk '{print $NF}' | grep -E '.partial$|.pkg$|.dmg$' | head -5")
        for line in lsofOut.components(separatedBy: "\n") {
            let path = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty, path.hasPrefix("/") else { continue }
            // Use du -sk (actual blocks written) not stat -f%z (pre-allocated size)
            let sizeStr = diskUsage(path)
            if let kb = Int64(sizeStr.trimmingCharacters(in: .whitespacesAndNewlines)), kb > 0 {
                let bytes = kb * 1024
                if bytes > largestBytes {
                    largestBytes = bytes
                    cliLog("[Install] Tracking \(kb / 1024) MB written at: \(path)")
                }
            }
        }

        // Fallback: check /Applications for the final .app after extraction completes
        if largestBytes == 0 {
            let (appOut, _) = shell("find /Applications -maxdepth 2 -name 'Install*.app' -type d 2>/dev/null | head -1")
            let appPath = appOut.trimmingCharacters(in: .whitespacesAndNewlines)
            if !appPath.isEmpty {
                let sizeStr = diskUsage(appPath)
                if let kb = Int64(sizeStr.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    largestBytes = kb * 1024
                }
            }
        }

        guard largestBytes > 0 else { return nil }
        return min(0.99, Double(largestBytes) / Double(expectedBytes))
    }

    /// Get expected download size from mdmclient AvailableOSUpdates output.
    private func getExpectedInstallerSize(version: String) -> Int64 {
        let (out, _) = shell("/usr/libexec/mdmclient AvailableOSUpdates 2>/dev/null")
        // Parse DownloadSize from the plist-style output for our target version
        var foundVersion = false
        for line in out.components(separatedBy: "\n") {
            if line.contains("Version = \"\(version)\"") || line.contains("Version = \(version)") {
                foundVersion = true
            }
            if foundVersion && line.contains("DownloadSize") {
                let nums = line.components(separatedBy: CharacterSet.decimalDigits.inverted)
                    .joined()
                if let size = Int64(nums), size > 1_000_000_000 {
                    cliLog("[Install] mdmclient reported DownloadSize: \(size)")
                    return size
                }
            }
            // Reset if we hit the next item
            if foundVersion && line.contains("ProductKey") && !line.contains(version) {
                foundVersion = false
            }
        }
        // Fallback: major upgrade is ~10GB, minor is ~2GB
        let major = Int(version.split(separator: ".").first ?? "0") ?? 0
        let current = Int(currentMacOSVersion().split(separator: ".").first ?? "0") ?? 0
        return major > current ? 10_737_418_240 : 2_684_354_560  // 10GB or 2.5GB
    }

    private func parseProgress(_ line: String) -> Double? {
        guard line.contains("%"),
              let regex = try? NSRegularExpression(pattern: #"(\d+\.?\d*)\s*%"#),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line),
              let value = Double(String(line[range]))
        else { return nil }
        return min(1.0, value / 100.0)
    }

    private func progressSubtitle(progress: Double, line: String, tool: String) -> String {
        let pct = String(format: "%.1f", progress * 100)
        let low = line.lowercased()

        // softwareupdate --fetch-full-installer outputs "Installing: 6.0%" (misleadingly named)
        // This is actually the download+prepare phase, not the OS install
        if low.contains("installing:") || low.contains("scanning") {
            return "Downloading macOS… \(pct)%"
        }
        if let regex = try? NSRegularExpression(pattern: #"([\d.]+\s*(?:GB|MB|KB))\s*\["#),
           let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let r = Range(match.range(at: 1), in: line) {
            return "Downloading macOS… \(pct)% of \(String(line[r]).trimmingCharacters(in: .whitespaces))"
        }
        if low.contains("verif")  { return "Verifying… \(pct)%" }
        if low.contains("search") { return "Searching Apple servers…" }
        if pct == "0.0"           { return "Connecting to Apple servers…" }
        return "Downloading macOS… \(pct)%"
    }

    private func finishDownloadUI(success: Bool = true) {
        if success {
            try? "1.0\nDownload complete!"
                .write(toFile: "/private/var/run/com.push/download-progress", atomically: true, encoding: .utf8)
            Thread.sleep(forTimeInterval: 2.5)
        }
        shell("pkill -x push-ui 2>/dev/null || true")
        Thread.sleep(forTimeInterval: 0.3)
        try? FileManager.default.removeItem(atPath: "/private/var/run/com.push/download-progress")
    }

    // MARK: - startosinstall

    private func runStartOSInstall(installer: String, creds: InstallCredentials?,
                                    uiPath: String, cfgPath: String) {
        guard let secured=AppleInstallerTrust.securedInstaller(installer) else {
            showError("The cached installer could not be secured in PUSH's downloads folder. No installer was launched.",uiPath:uiPath,cfgPath:cfgPath);return
        }
        let trust=AppleInstallerTrust.validate(secured,target:config.update.targetVersion)
        cliLog("[InstallerValidation] "+trust.reason)
        guard trust.accepted else {
            showError(trust.reason,uiPath:uiPath,cfgPath:cfgPath)
            return
        }
        var arguments = ["--agreetolicense", "--forcequitapps"]
        if selfService != nil {arguments += ["--pidtosignal",String(getpid()),"--rebootdelay","180"]}
        if let creds { arguments += ["--user", creds.username, "--stdinpass"] }
        performInstaller(executable: secured + "/Contents/Resources/startosinstall", arguments: arguments,
                         creds: creds, uiPath: uiPath, cfgPath: cfgPath,preparedRestart:selfService != nil)
    }

    private func credentialsAreUsable(_ creds: InstallCredentials?, uiPath: String, cfgPath: String) -> Bool {
        guard isAppleSilicon() else { return true }
        guard let creds, !creds.username.isEmpty, !creds.password.isEmpty,
              creds.password.utf8.count <= 4096, !creds.password.contains("\n"), !creds.password.contains("\r"),
              verifyLocalPassword(account: creds.username, password: creds.password) else {
            showError("Valid authorization is required before installing macOS.", uiPath: uiPath, cfgPath: cfgPath); return false
        }
        let (status, code) = runDirect("/usr/sbin/sysadminctl", ["-secureTokenStatus", creds.username])
        guard code == 0, status.lowercased().contains("enabled") else {
            showError("The authorizing account needs Secure Token. Please contact IT.", uiPath: uiPath, cfgPath: cfgPath); return false
        }
        // Diagnostic only: Apple silicon installs need a volume owner. A wrong
        // verdict here must not block an installation macOS itself would accept.
        let ownership = volumeOwnership(creds.username)
        if ownership == .notOwner || ownership == .notCryptoUser {
            cliLog("[Install] Warning: the authorizing account is not an APFS volume owner; the installer may refuse it")
        }
        return true
    }

    private func performInstaller(executable: String, arguments: [String], creds: InstallCredentials?,
                                  uiPath:String,cfgPath:String,nativeVersion:String?=nil,preparedRestart:Bool=false) {
        var state = loadState()
        state.beginInstallation(target:nativeVersion ?? config.update.targetVersion,running:currentMacOSVersion(),boot:currentBootTimestamp(),origin:selfService == nil ? nil:"selfService")
        do { try saveState(state) } catch {
            showError("Could not save installation state. Installation has not started.", uiPath: uiPath, cfgPath: cfgPath); return
        }
        let progressFile = "/private/var/run/com.push/install-progress"
        defer { try? FileManager.default.removeItem(atPath: progressFile) }
        var pendingOutput = ""
        let restart=preparedRestart ? PreparedRestartObserver { child in
            cliLog("[Install] startosinstall reported preparation complete; opening restart notice")
            shell("pkill -x push-ui 2>/dev/null || true")
            let response=runUIBlocking(shellArgument(uiPath)+" --state rebooting --config "+shellArgument(cfgPath)+popupSuffix+" --restart-prepared",timeoutMinutes:2)
            if response==0,child.isRunning {kill(child.processIdentifier,SIGUSR1)}
            else {cliLog("[Install] Restart notice did not return an acknowledgement; macOS owns the committed restart delay")}
        }:nil
        defer{restart?.stop()}
        cliLog(creds == nil ? "[Auth] Starting the installer without a password payload.":"[Auth] Submitting installer authorization through private standard input; no password is logged.")
        let (_, exitCode) = runDirectStarted(executable, arguments, input: creds.map { $0.password + "\n" },onStart:{process in restart?.started(process:process)},onOutput: { chunk in
            pendingOutput += chunk.replacingOccurrences(of: "\r", with: "\n")
            while let newline = pendingOutput.firstIndex(of: "\n") {
                let line = String(pendingOutput[..<newline])
                pendingOutput.removeSubrange(...newline)
                // Never log raw installer output, which may echo authorization details.
                if let progress = parseNativeProgress(line) {
                    let phase = nativeVersion.map{version in line.lowercased().contains("download") ? "Downloading macOS \(version) with Software Update…":"Preparing macOS \(version) with Software Update…"} ?? "Preparing macOS installation…"
                    try? "\(String(format: "%.3f", min(0.99, progress)))\n\(phase)"
                        .write(toFile: progressFile, atomically: true, encoding: .utf8)
                }
            }
            if pendingOutput.count > 16384 { pendingOutput = String(pendingOutput.suffix(16384)) }
        })
        if exitCode == 0 {
            if selfService == nil {InstallRecoveryStore.staged(target:config.update.targetVersion)}
            selfService?.staged=true
            cliLog("[Install] Staging succeeded; awaiting post-reboot verification")
        } else {
            if let creds,creds.fromSavedUserPassword,!validateUserPassword(account:creds.username,password:creds.password) {
                deleteUserPasswordFromLoginKeychain(account:creds.username)
            }
            state.failInstallation()
            do { try saveState(state) } catch { cliLog("[Install] Failed to save retry state") }
            cliLog("[Install] Installer failed with exit status \(exitCode)")
            showError("macOS installation failed (exit \(exitCode)). Please retry or contact IT.", uiPath: uiPath, cfgPath: cfgPath)
        }
    }

    // MARK: - Helpers
    private func findExistingInstaller() -> String? {
        InstallerValidation.findForInstall(target:config.update.targetVersion)
    }

    private func findMistCLI() -> String? {
        // Mist runs as root here: campaigns and Self Service both require a root-protected binary.
        trustedMistBinary()
    }

    /// Unified credential resolution for every install path.
    ///
    /// Sources come from auth.credentialSources (see CredentialBroker.swift):
    /// userKeychain → userPrompt → brokerURL → systemKeychain in the configured
    /// order. Client Macs never fetch credentials from Jamf, and YAML never holds
    /// passwords. When no source yields a credential the installation is left
    /// for IT instead of failing open.
    private func resolveInstallCredentials(uiPath: String, cfgPath: String,
                                           skipInitialPrompt: Bool,
                                           contextLabel: String) -> InstallCredentials? {
        let kinds = CredentialSourcePolicy.effective(configured: config.auth.credentialSources,
                                                     promptUserForInstall: config.auth.promptUserForInstall)
        cliLog("[Install] Authorization sources (\(contextLabel)): " + (kinds.isEmpty ? "none (invalid auth.credentialSources)" : kinds.map(\.rawValue).joined(separator: ", ")))
        let sources: [InstallCredentialSource] = kinds.map { kind in
            switch kind {
            case .userKeychain:   return UserKeychainCredentialSource()
            case .userPrompt:     return UserPromptCredentialSource(uiPath: uiPath)
            case .systemKeychain: return SystemKeychainCredentialSource(account: config.auth.localAccount)
            case .brokerURL:
                return BrokerCredentialSource(settings: config.broker.settings, serialNumber: machineSerialNumber,
                                              clientVersion: cliVersion, transport: UnavailableCredentialBrokerTransport(),
                                              caFileIsProtected: { protectedRootFile($0) })
            }
        }
        guard let sourced = CredentialChain(sources: sources).resolve(log: cliLog) else {
            cliLog("[Install] No authorization source yielded a credential; leaving installation for IT")
            return nil
        }
        return InstallCredentials(sourced)
    }

    private func showError(_ message: String, uiPath: String, cfgPath: String) {
        if let offer=selfService {offer.failure=message;cliError("Self Service: "+message);shell("pkill -x push-ui 2>/dev/null || true");return}
        RuntimeHealthScope.note(message,error:true)
        InstallRecoveryStore.failure(config:config,message:message)
        cliLog("[Install] Error: \(message)")
        shell("pkill -x push-ui 2>/dev/null || true"); Thread.sleep(forTimeInterval: 0.3)
        launchUIAsUser("\"\(uiPath)\" --state error --config \"\(cfgPath)\" --error \(shellArgument(message))")
    }
}

/// `du -sk`/`-sh` first field without a shell: paths found on disk (installer
/// names, lsof output) are never parsed as shell syntax.
func diskUsage(_ path: String, humanReadable: Bool = false) -> String {
    let (output, status) = runDirect("/usr/bin/du", [humanReadable ? "-sh" : "-sk", "--", path], discardStderr: true)
    guard status == 0 else { return "" }
    return output.split(whereSeparator: { $0 == "\t" || $0 == " " || $0 == "\n" }).first.map(String.init) ?? ""
}

// MARK: - Concrete authorization sources

/// The logged-in user's own password, previously saved in their login Keychain.
/// Invalid entries are deleted so the user is asked again.
struct UserKeychainCredentialSource: InstallCredentialSource {
    let kind = CredentialSourceKind.userKeychain
    func obtain() -> CredentialSourceOutcome {
        guard let user = consoleUser() else { return .unavailable("no logged-in user") }
        guard let password = readUserPasswordFromLoginKeychain(account: user.name) else { return .unavailable("no saved password") }
        guard validateUserPassword(account: user.name, password: password) else {
            deleteUserPasswordFromLoginKeychain(account: user.name)
            return .unavailable("saved password is no longer valid; removed")
        }
        return .credential(.init(account: user.name, secret: SecretBytes(password), source: kind, fromUserPassword: true, expiresAt: nil))
    }
}

/// Asks the logged-in user in their desktop session through push-ui.
struct UserPromptCredentialSource: InstallCredentialSource {
    let kind = CredentialSourceKind.userPrompt
    let uiPath: String
    func obtain() -> CredentialSourceOutcome {
        guard let credentials = requestConsoleInstallAuthorization(uiPath: uiPath) else { return .unavailable("user did not authorize") }
        return .credential(.init(account: credentials.username, secret: credentials.secret, source: kind, fromUserPassword: true, expiresAt: nil))
    }
}

/// IT-provisioned local admin password in this Mac's System Keychain.
struct SystemKeychainCredentialSource: InstallCredentialSource {
    let kind = CredentialSourceKind.systemKeychain
    let account: String
    func obtain() -> CredentialSourceOutcome {
        guard isAppleSilicon() else { return .unavailable("Intel install paths do not request credentials") }
        guard CredentialValidation.isSafeAccountName(account) else { return .unavailable("auth.localAccount is not set or not a valid account name") }
        guard let password = keychainPassword(), !password.isEmpty else { return .unavailable("no System Keychain password") }
        return .credential(.init(account: account, secret: SecretBytes(password), source: kind, fromUserPassword: false, expiresAt: nil))
    }
}

extension CLIBrokerConfig {
    var settings: CredentialBrokerSettings {
        .init(url: url, caCertificatePath: caCertificatePath, identityLabel: identityLabel, campaignID: campaignID, timeoutSeconds: timeoutSeconds)
    }
}

/// Root-owned regular file whose parents are not group/world-writable.
func protectedRootFile(_ path: String) -> Bool {
    var info = stat()
    guard lstat(path, &info) == 0, info.st_uid == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o022 == 0 else { return false }
    return selfServiceProtectedPath(path)
}

/// Only called from an installation path when explicitly enabled in YAML.
/// Secret bytes use one private stdout pipe; stderr is discarded and never logged.
private func requestConsoleInstallAuthorization(uiPath:String)->InstallCredentials? {
    guard getuid()==0,let user=consoleUser(),user.uid>0 else {cliLog("[Auth] Cannot open password prompt without a root worker and active desktop user");return nil}
    cliLog("[Auth] Opening installation authorization in the desktop session")
    let child=Process(),output=Pipe()
    child.executableURL=URL(fileURLWithPath:"/bin/launchctl")
    child.arguments=["asuser",String(user.uid),"/usr/bin/sudo","-n","-H","-u","#"+String(user.uid),uiPath,"--credential-prompt",user.name]
    child.standardInput=FileHandle.nullDevice;child.standardOutput=output;child.standardError=FileHandle.nullDevice
    do {
        try child.run();var data=Data()
        while true {
            let chunk=output.fileHandleForReading.availableData
            if chunk.isEmpty {break}
            guard data.count+chunk.count<=16384 else {child.terminate();child.waitUntilExit();return nil}
            data.append(chunk)
        }
        child.waitUntilExit()
        guard child.terminationStatus==0 else {
            cliLog(child.terminationStatus==70 ? "[Auth] Password helper refused the install launcher's identity; no password was requested":"[Auth] Password helper exited with status \(child.terminationStatus); no authorization was accepted")
            return nil
        }
        guard let current=consoleUser(),current.uid==user.uid,current.name==user.name,let value=InstallAuthorizationReply.decode(data,expectedAccount:user.name) else {cliLog("[Auth] Password reply was invalid or desktop user changed");return nil}
        return InstallCredentials(username:value.account,password:value.password,source:.userPrompt,fromSavedUserPassword:true)
    }catch{cliLog("[Auth] Could not launch password helper (error code \((error as NSError).code))");return nil}
}

/// Production Self Service entry point, deliberately separate from major-offer --debug.
struct SelfServiceUpgradeCommand {
    let args:[String]
    func run(){
        guard let raw=argValue("--major",in:args),let major=Int(raw),SelfServiceOfferPolicy.supportedMajors.contains(major) else {cliError("Choose --major 26 or --major 27.");exit(2)}
        if args.contains("--dry-run"){print("Dry run: would resolve the latest compatible stable macOS \(major) offer, check power/space, authorize if needed, download and show the restart notice. No action performed.");return}
        guard getuid()==0,let user=consoleUser(),user.uid>0 else {cliError("Self Service upgrades require root and an active desktop user.");exit(1)}
        guard let path=resolvedConfigPath,path==managedBase+"/self-service/macOS-\(major).yaml" else {cliError("Use the installed, isolated Self Service profile for this offer.");exit(1)}
        var info=stat()
        guard selfServiceProtectedPath(path),lstat(path,&info)==0,info.st_uid==0,info.st_mode&S_IFMT==S_IFREG,info.st_mode&0o022==0,
              let base=try? loadConfig(),base.auto.maximumMajorVersion==major,!base.debug.dryRun,
              let original=try? String(contentsOfFile:path,encoding:.utf8),preparePushRuntime() else {cliError("The Self Service profile is missing, unsafe or not enabled.");exit(1)}
        let current=currentMacOSVersion()
        guard let currentMajor=numericOSVersion(current)?.first else {cliError("Unable to determine macOS version.");exit(1)}
        if currentMajor>major {cliPrint("This Mac already runs a newer generation. No downgrade or popup was requested.");return}
        let gate=open(managedBase+"/auto-check.lock",O_CREAT|O_RDWR|O_NOFOLLOW,0o600)
        guard gate>=0,flock(gate,LOCK_EX|LOCK_NB)==0 else {if gate>=0{close(gate)};cliError("Another PUSH workflow is running. Try Self Service later.");exit(1)}
        defer{flock(gate,LOCK_UN);close(gate)}
        guard installationIsActive()==false else {cliError("Another installer is active or cannot be verified. No competing update started.");exit(1)}
        var state=loadState()
        if state.recoverInstallation(running:current,boot:currentBootTimestamp(),target:state.installTargetVersion ?? "",active:false) != nil {try? saveState(state)}
        guard !state.installStarted else {cliError("A previous installation still needs reboot verification.");exit(1)}
        var candidates:[AutoCheckCommand.DetectedUpdate]=[]
        if currentMajor==major {
            let listing=nativeOSUpdateCatalog();guard listing.1==0 else {cliError("Apple update discovery failed. Retry this Self Service item.");exit(1)}
            candidates=NativeOSUpdate.parse(listing.0).map{.init(version:$0.version,name:$0.title,isMajor:false,isBeta:$0.beta)}
        }else{
            let support=AppleHardwareReader.assessment(target:"\(major).0")
            guard support.state != .unsupported else {cliError("This Mac does not support the selected generation. Contact IT for replacement review.");exit(1)}
            guard let mist=trustedMistBinary() else {cliError("IT must deploy the approved Mist CLI prerequisite for compatible major-upgrade discovery.");exit(1)}
            do{candidates=try compatibleMistUpdates(binary:mist,current:current)}catch{cliError("Compatible installer discovery failed. Retry in Self Service or contact IT.");exit(1)}
        }
        guard let selected=SelfServiceOfferPolicy.latest(major:major,running:current,updates:candidates) else {
            if currentMajor==major {cliPrint("No newer eligible stable macOS \(major) point release is currently offered. Nothing was installed.");return}
            cliError("No compatible stable macOS \(major) installer is offered for this Mac. Contact IT.");exit(1)
        }
        guard var effective=SelfServiceOfferPolicy.isolated(base,major:major,version:selected.version,running:current) else {cliError("The selected offer did not satisfy generation safeguards.");exit(1)}
        let installedPath=managedBase+"/config.yaml"
        if selfServiceProtectedPath(installedPath),let installed=try? CLIConfig.load(from:installedPath) {
            effective=SelfServiceOfferPolicy.withManagedAuthorization(effective,installed:installed)
        }
        var yaml=original
        for (section,key,value) in [("update","targetVersion",selected.version),("update","macOSName",effective.update.macOSName),("update","releaseType",currentMajor<major ? "major":"minor"),("update","deadline",""),] {yaml=updatingYAMLString(yaml,section:[section],field:key,value:value)}
        let folder=URL(fileURLWithPath:"/private/var/run/com.push/self-service-"+UUID().uuidString)
        do{try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o755]);try Data(yaml.utf8).write(to:folder.appendingPathComponent("ui.yaml"));try FileManager.default.setAttributes([.posixPermissions:0o644],ofItemAtPath:folder.appendingPathComponent("ui.yaml").path)}catch{cliError("Could not prepare the isolated offer presentation.");exit(1)}
        defer{try? FileManager.default.removeItem(at:folder)}
        let offer=SelfServiceInstallContext();defer{offer.credentials=nil}
        cliPrint("Self Service selected macOS \(selected.version). Campaign configuration, deadlines and deferrals remain unchanged.")
        InstallWorkflow(config:effective,selfService:offer,configPathOverride:folder.appendingPathComponent("ui.yaml").path,skipInitialPrompt:true).run()
        guard offer.staged else {cliError(offer.failure ?? "The upgrade was not staged. Retry the Self Service item when ready.");exit(1)}
        cliSuccess("macOS installation was accepted/staged. Completion is verified after restart; this is not a completed-upgrade claim.")
    }
}

// Do not execute a user-writable discovery binary as root or load an offer from
// a replaceable parent directory. Root-protected symlinks resolve to checked paths.
func selfServiceProtectedPath(_ path:String,executable:Bool=false)->Bool {
    let resolved=URL(fileURLWithPath:path).resolvingSymlinksInPath().path
    for candidate in Set([path,resolved]) {
        var cursor=candidate
        while cursor != "/" {
            var entry=stat()
            guard lstat(cursor,&entry)==0,entry.st_uid==0,entry.st_mode&0o022==0 else{return false}
            cursor=URL(fileURLWithPath:cursor).deletingLastPathComponent().path
        }
    }
    return !executable || FileManager.default.isExecutableFile(atPath:resolved)
}

/// Mist CLI locations PUSH will consider. Mist always runs as root (catalog
/// discovery and installer downloads), so a copy is used only when the binary and
/// every parent folder are root-owned and not group/other-writable. A Homebrew copy
/// under a user-owned prefix (/opt/homebrew, or an Intel /usr/local owned by an
/// admin user) is refused instead of being executed as root.
let mistCandidatePaths=["/usr/local/bin/mist","/opt/homebrew/bin/mist"]
func trustedMistBinary(candidates:[String]=mistCandidatePaths,protected:(String)->Bool={selfServiceProtectedPath($0,executable:true)})->String? {
    candidates.first(where:protected)
}
