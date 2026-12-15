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
    let readOnly: [[String]] = [["status"], ["check"], ["report", "--json"], ["config", "show"], ["config", "get", "update.targetVersion"],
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
