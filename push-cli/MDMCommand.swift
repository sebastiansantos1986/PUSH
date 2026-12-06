// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: MDMCommand.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// MDMCommand.swift — MDM/Jamf managed software update push workflow
//
// Usage:
//   sudo push-cli mdm check               Check MDM enrollment + bootstrap token
//   sudo push-cli mdm recon               Submit Jamf inventory
//   sudo push-cli mdm fix-swu             Restart softwareupdate daemons

import Foundation

struct MDMCommand {
    let args: [String]
    var subcommand: String { args.first ?? "" }
    var rest: [String]    { args.isEmpty ? [] : Array(args.dropFirst()) }

    func run() {
        switch subcommand {
        case "push", "download":
            cliError(jamfAPICredentialsRefusal)
            cliPrint("Send managed software update plans from Jamf Pro (or your management server), not from the client Mac.")
            exit(1)
        case "check":    MDMCheckCommand(args: rest).run()
        case "recon":    MDMReconCommand(args: rest).run()
        case "fix-swu":  MDMFixSWUCommand(args: rest).run()
        default:
            cliError("Unknown mdm subcommand '\(subcommand)'.")
            cliPrint("Usage: push-cli mdm <check|recon|fix-swu>")
            exit(1)
        }
    }
}

// MARK: - MDM Push (removed)
// `mdm push` / `mdm download` called the Jamf Pro API from the client with an API
// client stored on every Mac. Client Macs no longer hold Jamf API credentials;
// managed software update plans must be sent server-side (Jamf Pro, or a server
// such as Ordinode acting on the administrator's behalf).

// MARK: - MDM Check (enrollment + bootstrap token)

struct MDMCheckCommand {
    let args: [String]

    func run() {
        cliSection("🔐 MDM & Auth Validation")

        // Enrollment
        let (enrollment, _) = shell("profiles status -type enrollment 2>/dev/null")
        let enrolled = enrollment.lowercased().contains("enrolled via dep") ||
                       enrollment.lowercased().contains("mdm enrolled")
        cliInfo("MDM Enrolled:", enrolled ? "✅ Yes" : "❌ No")

        // Bootstrap token
        let (bootstrap, _) = shell("profiles status -type bootstraptoken 2>/dev/null")
        let hasToken = bootstrap.lowercased().contains("escrowed")
        cliInfo("Bootstrap Token:", hasToken ? "✅ Escrowed" : "❌ Not escrowed")

        // Bootstrap token validation (macOS 13.3+)
        if versionGTE(currentMacOSVersion(), "13.3") {
            let (eacs, _) = shell("/usr/libexec/mdmclient QueryDeviceInformation 2>/dev/null | grep EACSPreflight")
            let eacsOK = eacs.lowercased().contains("success") || eacs.lowercased().contains("true")
            cliInfo("Bootstrap Token Valid:", eacsOK ? "✅ Yes" : "⚠️  Unknown")
        }

        // Beta program
        if versionGTE(currentMacOSVersion(), "13.4") {
            let (beta, _) = shell("/usr/libexec/mdmclient QueryDeviceInformation 2>/dev/null | grep IsDefaultCatalog")
            cliInfo("Beta Program:", beta.lowercased().contains("true") ? "No (production)" : "⚠️  Enrolled in beta")
        }

        // Console user checks
        if let user = consoleUser() {
            cliPrint("")
            cliInfo("Console user:", user.name)
            cliInfo("Secure Token:", userHasSecureToken(user.name) ? "✅ Yes" : "❌ No")
            let ownership = volumeOwnership(user.name)
            let ownerText: String
            switch ownership {
            case .owner: ownerText = "✅ Yes"
            case .notOwner: ownerText = "❌ No"
            case .notCryptoUser: ownerText = "❌ No (not an APFS cryptographic user)"
            case .notReported: ownerText = isAppleSilicon() ? "⚠️  Not reported by diskutil" : "Not applicable (Intel)"
            case .unreadable: ownerText = "⚠️  Unknown (diskutil output could not be read)"
            }
            cliInfo("Volume Owner:", ownerText)

            // Admin check
            let (groups, _) = runDirect("/usr/bin/id", ["-Gn", user.name], discardStderr: true)
            cliInfo("Admin:", groups.contains("admin") ? "✅ Yes" : "No")
        }
    }
}

// MARK: - MDM Recon

struct MDMReconCommand {
    let args: [String]

    func run() {
        guard getuid() == 0 else {
            cliError("mdm recon requires root. Run: sudo push-cli mdm recon"); exit(1)
        }
        guard let config = try? loadConfig(),
              !config.jamf.binaryPath.isEmpty,
              FileManager.default.fileExists(atPath: config.jamf.binaryPath) else {
            cliError("Jamf binary not found. Set jamf.binaryPath in config.")
            exit(1)
        }
        cliSection("📋 Jamf Inventory")
        cliPrint("Submitting inventory (recon)…")
        let jamfBinary = ((try? loadConfig()) ?? CLIConfig()).jamf.binaryPath
        guard trustedEntraBinary(jamfBinary) else { cliError("jamf.binaryPath must be a root-protected path ending in /jamf"); exit(1) }
        let (_, status) = runDirect(jamfBinary, ["recon"], discardStderr: true)
        if status == 0 {
            cliSuccess("Inventory submitted successfully.")
        } else {
            cliError("Recon failed (exit \(status))")
            exit(1)
        }
    }
}

// MARK: - Fix softwareupdate daemons

struct MDMFixSWUCommand {
    let args: [String]

    func run() {
        guard getuid() == 0 else {
            cliError("mdm fix-swu requires root. Run: sudo push-cli mdm fix-swu"); exit(1)
        }

        cliSection("🔧 Restart softwareupdate Daemons")

        let daemons = [
            "system/com.apple.mobile.softwareupdated",
            "system/com.apple.softwareupdated"
        ]

        for daemon in daemons {
            cliPrint("Restarting \(daemon)…")
            let (_, status) = runDirect("/bin/launchctl", ["kickstart", "-k", daemon], discardStderr: true)
            if status == 0 {
                cliSuccess("Restarted: \(daemon)")
            } else {
                cliWarning("Could not restart \(daemon) (may not be running)")
            }
        }

        // Restart notification manager if user is logged in
        if let user = consoleUser() {
            let notifDaemon = "gui/\(user.uid)/com.apple.SoftwareUpdateNotificationManager"
            cliPrint("Restarting \(notifDaemon)…")
            let (_, status) = runDirect("/bin/launchctl", ["kickstart", "-k", notifDaemon], discardStderr: true)
            if status == 0 {
                cliSuccess("Restarted notification manager")
            } else {
                cliWarning("Could not restart notification manager")
            }
        }

        cliSuccess("softwareupdate daemon restart complete.")
    }
}
