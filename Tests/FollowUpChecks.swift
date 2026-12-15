// PUSH - Proactive Update Scheduling Helper
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// Review follow-up regressions: --dry-run coverage, root config refusal and
// stuck-install release. Uses temporary folders only; nothing is installed,
// restarted or written outside the scratch folder.

import Foundation

func runDryRunGateChecks(_ check: (Bool, String) -> Void) {
    // Every command that installs, restarts, writes system state or shows a live
    // prompt either stops at the gate or handles --dry-run itself.
    let gated: [[String]] = [
        ["install"], ["download"], ["download", "--method", "mist"], ["install-extras"], ["install-safari"],
        ["reboot", "now", "--confirm"], ["reboot", "force", "--restart"], ["reboot", "force", "--restart", "--timer", "60"],
        ["reboot", "nudge", "--restart"], ["reboot", "defer"], ["reboot", "reset"],
        ["config", "set", "update.maxDeferrals", "3"], ["popup", "softNudge"], ["notice", "--title", "x", "--message", "y"],
        ["hardware", "check", "--target", "27", "--popup"],
        ["auth", "set-password"], ["auth", "clear"], ["auth", "clear-user-password"],
        ["mdm", "recon"], ["mdm", "fix-swu"], ["jamf", "clear-laps-secret"],
        ["reset"], ["reset", "--install"], ["grace", "grant", "--days", "7"], ["grace", "revoke"],
        ["log", "clear"], ["debug", "on"], ["debug", "off"],
        ["install-daemon", "--interval", "2h"], ["uninstall-daemon"], ["self-update"],
        ["apps", "preview"], ["entra", "install-daemon"], ["entra", "uninstall-daemon"], ["entra", "preview"],
    ]
    for words in gated {
        let preview = DryRunGate.preview(command: words[0], rest: Array(words.dropFirst()) + ["--dry-run"])
        check(preview?.hasPrefix("Dry run:") == true, "--dry-run stops before acting: push-cli \(words.joined(separator: " "))")
        check(DryRunGate.preview(command: words[0], rest: Array(words.dropFirst())) == nil, "without --dry-run the command runs: push-cli \(words.joined(separator: " "))")
    }
    let selfHandled: [[String]] = [
        ["auto-check"], ["check-now"], ["notify-now"], ["install-now"], ["force", "install"], ["self-service-upgrade", "--major", "27"],
        ["apps", "update", "all"], ["apps", "notify"], ["apps", "check"], ["entra", "notify"], ["entra", "check"], ["wallpaper", "reconcile"],
    ]
    for words in selfHandled {
        check(DryRunGate.preview(command: words[0], rest: Array(words.dropFirst()) + ["--dry-run"]) == nil, "commands with their own dry run keep it: push-cli \(words.joined(separator: " "))")
    }
    let readOnly: [[String]] = [["reboot"], ["apps"], ["entra"], ["status"], ["check"], ["report", "--json"], ["config", "show"], ["config", "get", "update.targetVersion"],
                                ["reboot", "status"], ["reboot", "check"], ["auth", "show"], ["mdm", "check"], ["log", "show"], ["self-update", "--check"],
                                ["hardware", "check", "--target", "27"], ["apps", "report"], ["entra", "status"], ["wallpaper", "status"]]
    for words in readOnly {
        check(DryRunGate.preview(command: words[0], rest: Array(words.dropFirst()) + ["--dry-run"]) == nil, "read-only command runs unchanged with --dry-run: push-cli \(words.joined(separator: " "))")
    }
    let installPreview = DryRunGate.preview(command: "install", rest: ["--dry-run"]) ?? ""
    check(installPreview.contains("No prompt, download, credential use, state change or restart"), "install --dry-run describes what it would do without acting")
    var loads = 0
    runInstallCommand(args: ["--dry-run"], load: { loads += 1; return CLIConfig() })
    check(loads == 0, "install --dry-run returns before loading config or starting the workflow")
    let forcePreview = DryRunGate.preview(command: "reboot", rest: ["force", "--restart", "--dry-run"]) ?? ""
    check(forcePreview.contains("No popup, no restart"), "reboot force --restart --dry-run neither shows the countdown nor restarts")
    let nowPreview = DryRunGate.preview(command: "reboot", rest: ["now", "--confirm", "--dry-run"]) ?? ""
    check(nowPreview.contains("No restart"), "reboot now --confirm --dry-run never restarts")
    let setPreview = DryRunGate.preview(command: "config", rest: ["set", "update.maxDeferrals", "3", "--dry-run"]) ?? ""
    check(setPreview.contains("update.maxDeferrals"), "config set --dry-run names the key it would change")
}

func runConfigProtectionChecks(scratch: URL, _ check: (Bool, String) -> Void) {
    let fm = FileManager.default
    let folder = scratch.appendingPathComponent("config-protection-" + UUID().uuidString)
    let created = (try? fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])) != nil
    check(created, "config protection scratch folder created")
    let file = folder.appendingPathComponent("config.yaml")
    let wrote = (try? Data("update:\n  targetVersion: \"26.1\"\n".utf8).write(to: file)) != nil
    check(wrote, "config protection fixture written")
    let link = folder.appendingPathComponent("linked.yaml")
    let linked = (try? fm.createSymbolicLink(at: link, withDestinationURL: file)) != nil
    check(linked, "config protection symlink fixture created")
    let isRoot = getuid() == 0
    if isRoot {
        // Root-only: build a root-owned file in a root-owned folder, then break one property at a time.
        _ = try? fm.setAttributes([.ownerAccountID: 0, .groupOwnerAccountID: 0, .posixPermissions: 0o755], ofItemAtPath: folder.path)
        _ = try? fm.setAttributes([.ownerAccountID: 0, .groupOwnerAccountID: 0, .posixPermissions: 0o644], ofItemAtPath: file.path)
        if firstUnprotectedFolder(above: file.path) == nil {
            check(protectedRootFile(file.path), "a root:wheel 0644 config in root-only folders loads as root")
        } else {
            print("SKIP: the scratch folder's parents are not root-protected; positive root config case not exercised")
        }
        _ = try? fm.setAttributes([.posixPermissions: 0o664], ofItemAtPath: file.path)
        check(!protectedRootFile(file.path), "a group-writable config is refused as root")
        _ = try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        check(!protectedRootFile(link.path), "a symlinked config is refused as root even when its target is protected")
        _ = try? fm.setAttributes([.ownerAccountID: 4294967294], ofItemAtPath: folder.path)
        check(!protectedRootFile(file.path), "a root-owned config inside a non-root-owned folder is refused")
        let refusal = unprotectedConfigRefusal(file.path)
        check(refusal.contains(folder.path) && refusal.contains("chmod go-w"), "the refusal hint names the unprotected parent folder")
        _ = try? fm.setAttributes([.ownerAccountID: 0], ofItemAtPath: folder.path)
    } else {
        print("SKIP: root-owned config cases need root; checking that a user-owned config is refused")
        check(!protectedRootFile(file.path), "a user-owned config is never treated as root-protected")
        _ = try? fm.setAttributes([.posixPermissions: 0o664], ofItemAtPath: file.path)
        check(!protectedRootFile(file.path), "a group-writable config is refused")
        check(!protectedRootFile(link.path), "a symlinked config is refused")
        check(firstUnprotectedFolder(above: file.path) == folder.path, "the first unprotected folder above a config is found")
        let refusal = unprotectedConfigRefusal(file.path)
        check(refusal.contains(folder.path) && refusal.contains("chmod go-w") && refusal.contains("chmod 644"),
              "the refusal hint names both the file fix and the user-owned parent folder")
    }
    check(firstUnprotectedFolder(above: "relative/config.yaml") == nil, "relative paths are not inspected")
    try? fm.removeItem(at: folder)
}

func runStuckInstallReleaseChecks(_ check: (Bool, String) -> Void) {
    func staged() -> CLIDeferralState {
        var state = CLIDeferralState()
        state.beginInstallation(target: "26.2", running: "26.1", boot: 100)
        return state
    }
    let day: TimeInterval = 24 * 3600

    var released = staged()
    released.installOwnerPID = nil
    let start = released.installStartedAt ?? Date()
    let message = released.recoverInstallation(running: "26.1", boot: 100, target: "26.2", active: false, now: start.addingTimeInterval(day + 3600))
    check(message == CLIDeferralState.stalePendingReleaseMessage && !released.installStarted, "24-hour release uses the recorded message that auto-check turns into an admin-visible record")

    var owned = staged()
    owned.installOwnerPID = getpid()
    let ownedStart = owned.installStartedAt ?? Date()
    let ownedResult = owned.recoverInstallation(running: "26.1", boot: 100, target: "26.2", active: false, now: ownedStart.addingTimeInterval(day + 3600))
    check(ownedResult == nil && owned.installStarted, "a staged installation whose owner process is still alive is never released")

    var rebooted = staged()
    rebooted.installOwnerPID = nil
    let rebootStart = rebooted.installStartedAt ?? Date()
    let rebootResult = rebooted.recoverInstallation(running: "26.1", boot: 900, target: "26.2", active: false, now: rebootStart.addingTimeInterval(day + 3600))
    check(rebootResult != nil && rebootResult != CLIDeferralState.stalePendingReleaseMessage && !rebooted.installStarted,
          "a changed boot is handled as a restart that missed the target, not as a 24-hour release")

    var unknownBoot = staged()
    unknownBoot.installOwnerPID = nil
    let unknownStart = unknownBoot.installStartedAt ?? Date()
    let unknownResult = unknownBoot.recoverInstallation(running: "26.1", boot: nil, target: "26.2", active: false, now: unknownStart.addingTimeInterval(day + 3600))
    check(unknownResult == nil && unknownBoot.installStarted, "an unreadable boot time never releases a staged installation")

    var slightlyFuture = staged()
    slightlyFuture.installOwnerPID = nil
    let now = Date()
    slightlyFuture.installStartedAt = now.addingTimeInterval(2 * 3600)
    let slightResult = slightlyFuture.recoverInstallation(running: "26.1", boot: 100, target: "26.2", active: false, now: now)
    check(slightResult == nil && slightlyFuture.installStarted, "a start time slightly in the future (clock skew) keeps waiting")

    var farFuture = staged()
    farFuture.installOwnerPID = nil
    farFuture.installStartedAt = now.addingTimeInterval(3 * day)
    let farResult = farFuture.recoverInstallation(running: "26.1", boot: 100, target: "26.2", active: false, now: now)
    check(farResult == CLIDeferralState.stalePendingReleaseMessage && !farFuture.installStarted,
          "a start time more than a day in the future cannot pin a staged installation forever")

    let listing = """
    Software Update found the following new or updated software:
    * Label: Safari18.2-18.2
    \tTitle: Safari, Version: 18.2, Size: 140000KiB, Recommended: YES,
    * Label: -fixture-option
    \tTitle: Odd item, Version: 1, Size: 1KiB,
    * Label: Firmware-1.0
    \tTitle: Firmware, Version: 1.0, Size: 1KiB, Action: halt,
    * Label: macOS Tahoe 26.2-25C56
    \tTitle: macOS Tahoe 26.2, Version: 26.2, Size: 3000000KiB, Action: restart,
    * Label: XProtectPlistConfigData-5000
    \tTitle: XProtectPlistConfigData, Version: 5000, Size: 1KiB,
    """
    check(InstallExtrasCommand.parseNonSystemLabels(output: listing) == ["Safari18.2-18.2", "XProtectPlistConfigData-5000"],
          "install-extras uses the shared parser: no restart/shutdown/halt/macOS items or option-like labels")
}

func runAppApprovalCompatibilityChecks(_ check: (Bool, String) -> Void) {
    var config = CLIConfig()
    config.apps.approved = "chrome, firefox"
    check(AppPatchState.approvedIDs(config, []) == ["google-chrome", "firefox"], "the chrome ID written by earlier PUSH Admin builds approves the google-chrome catalog entry")
    config.apps.chromeDeadline = "2026-12-01T18:00:00Z"
    check(config.apps.deadlineOverride(for: "google-chrome") == "2026-12-01T18:00:00Z" && config.apps.deadlineOverride(for: "chrome") == "2026-12-01T18:00:00Z",
          "apps.chromeDeadline applies to the google-chrome catalog entry")
    config.apps.deadline = "2026-12-05T18:00:00Z"
    check(config.apps.deadlineOverride(for: "slack") == "2026-12-05T18:00:00Z", "other catalog apps use the all-app deadline override")
    let legacy = CLIConfig.parse(yaml: "apps:\n  enabled: true\n  approved: \"all\"\n  installomatorPath: \"/usr/local/Installomator/Installomator.sh\"\n")
    check(legacy.apps.enabled && legacy.apps.approved == "all", "an old config that still names installomatorPath loads; the key is ignored")
}
