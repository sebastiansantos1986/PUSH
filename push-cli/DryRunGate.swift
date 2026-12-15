// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: DryRunGate.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// DryRunGate.swift — "Add --dry-run to preview any command without actions".
//
// main.swift asks this gate before dispatching. For every command that installs,
// restarts, writes system state, shows a live prompt or launches an installer,
// `--dry-run` returns a description of what would happen and the command is not
// run at all (no root check, config load, prompt, download, credential use,
// state change or restart). Commands that implement --dry-run themselves are
// listed in `selfHandled` and pass through; read-only commands pass through.

import Foundation

enum DryRunGate {
    /// Commands (or "command subcommand") whose own code already honours --dry-run
    /// before any action. Kept in sync with the tests.
    static let selfHandled: Set<String> = [
        "auto-check", "check-now", "notify-now", "install-now", "force",
        "self-service-upgrade",
        "apps check", "apps discover", "apps notify", "apps update", "apps scheduled",
        "entra check", "entra notify", "entra scheduled",
        "wallpaper reconcile",
    ]

    /// Read-only commands: --dry-run changes nothing because nothing is changed.
    static let readOnly: Set<String> = [
        "status", "check", "report", "dashboard", "major-offer",
        "config show", "config get", "config validate",
        "reboot status", "reboot check",
        "auth show", "auth show-user-password", "auth check-launch",
        "mdm check", "jamf show-laps", "grace status",
        "log show", "log tail", "debug status",
        "apps status", "apps report", "apps catalog",
        "entra status", "wallpaper status",
        "help", "--help", "-h", "", "--version", "-v",
    ]

    /// What the command would do, when `--dry-run` is present and the command
    /// changes something; nil when the command should run normally.
    static func preview(command: String, rest: [String]) -> String? {
        guard rest.contains("--dry-run") else { return nil }
        let sub = rest.first(where: { !$0.hasPrefix("-") }) ?? ""
        let key = sub.isEmpty ? command : command + " " + sub
        if selfHandled.contains(command) || selfHandled.contains(key) { return nil }
        if command == "self-update" && rest.contains("--check") { return nil }
        if command == "hardware" && !rest.contains("--popup") { return nil }
        if readOnly.contains(key) || readOnly.contains(command) { return nil }
        if let text = actions(command: command, sub: sub, rest: rest) { return "Dry run: " + text }
        return nil
    }

    private static func actions(command: String, sub: String, rest: [String]) -> String? {
        switch command {
        case "install":
            return "would run the macOS installation workflow (preflight, authorization, download, startosinstall or softwareupdate, restart). No prompt, download, credential use, state change or restart."
        case "download":
            let method = argValue("--method", in: rest) ?? "auto"
            return "would download the configured macOS target using the \(method) route\(rest.contains("--beta") ? " including betas" : ""). No download started."
        case "install-extras":
            return "would list softwareupdate items and install each one that needs no restart, shutdown or halt and is not macOS (Safari, XProtect, command-line tools…), retrying once. Nothing installed."
        case "install-safari":
            return "would install the Safari update with softwareupdate (Safari relaunches if open). Nothing installed."
        case "reboot":
            switch sub {
            case "now": return "would restart this Mac now\(rest.contains("--confirm") ? "" : " (also needs --confirm)"). No restart."
            case "force":
                return "would show the forced restart countdown\(rest.contains("--restart") ? " and restart when it completes, or when it was shown and then closed" : ""). No popup, no restart."
            case "nudge":
                return "would show the restart reminder\(rest.contains("--restart") ? " and restart if the user chooses Restart Now" : "") and record Later as a deferral. No popup, no restart."
            case "defer": return "would record one restart deferral. State unchanged."
            case "reset": return "would clear restart deferrals and the prompt schedule. State unchanged."
            default: return nil // status/check/help or an unknown subcommand: nothing acts
            }
        case "config":
            if sub == "set" {
                let values = rest.filter { $0 != "--dry-run" }
                let key = values.count > 1 ? values[1] : "<key>"
                return "would set \(key) in the managed config.yaml. Config unchanged."
            }
            return nil
        case "popup": return "would show the \(sub.isEmpty ? "requested" : sub) popup. No popup shown."
        case "notice": return "would show an informational notice. No popup shown."
        case "hardware": return "would show the hardware support popup when this Mac is not supported. No popup shown."
        case "auth":
            switch sub {
            case "set-password": return "would store the local admin password in the System Keychain. Keychain unchanged."
            case "clear": return "would remove the stored admin credentials from the System Keychain. Keychain unchanged."
            case "clear-user-password": return "would remove the saved user authorization from the login Keychain. Keychain unchanged."
            default: return nil
            }
        case "mdm":
            switch sub {
            case "recon": return "would submit Jamf inventory (jamf recon). Nothing sent."
            case "fix-swu": return "would restart the softwareupdate daemons. Nothing restarted."
            default: return nil
            }
        case "jamf": return sub == "clear-laps-secret" ? "would remove a legacy LAPS secret from the System Keychain. Keychain unchanged." : nil
        case "reset": return "would clear saved PUSH state\(rest.contains("--deferrals-only") ? " (deferral count only)" : rest.contains("--install") ? " (install flags only)" : ""). State unchanged."
        case "grace": return sub == "grant" || sub == "revoke" ? "would \(sub) a grace period. State unchanged." : nil
        case "log": return sub == "clear" ? "would clear the PUSH log. Log unchanged." : nil
        case "debug": return sub == "on" || sub == "off" ? "would turn config dry-run mode \(sub). Config unchanged." : nil
        case "install-daemon": return "would install the PUSH LaunchDaemon\(argValue("--interval", in: rest).map { " every \($0)" } ?? ""). Nothing installed."
        case "uninstall-daemon": return "would remove the PUSH LaunchDaemon. Nothing removed."
        case "self-update": return "would download, verify and install a newer signed PUSH package when one is available. Nothing installed."
        case "apps": return sub == "preview" ? "would show the app update preview toast. No popup shown." : nil
        case "entra":
            switch sub {
            case "install-daemon": return "would enable the registration monitor LaunchDaemon. Nothing installed."
            case "uninstall-daemon": return "would remove the registration monitor LaunchDaemon. Nothing removed."
            case "preview": return "would show the registration reminder preview. No popup shown."
            default: return nil
            }
        default: return nil
        }
    }
}

/// `push-cli install`: the full macOS installation workflow. --dry-run is
/// answered by DryRunGate before this runs.
func runInstallCommand(args: [String], load: () throws -> CLIConfig = { try loadConfig() }) {
    if let preview = DryRunGate.preview(command: "install", rest: args) { cliPrint(preview); return }
    guard let installConfig = try? load() else {
        cliError("Cannot load config; no installation was started. Run: push-cli config validate")
        exit(1)
    }
    InstallWorkflow(config: installConfig).run()
}
