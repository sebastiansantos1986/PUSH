// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: JamfCommand.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// JamfCommand.swift — Jamf API credential cleanup on client Macs
//
// Client Macs no longer hold Jamf API credentials. A LAPS-capable API client on
// every Mac meant one compromised Mac could read every Mac's LAPS password.
// Installation authorization now uses user authorization or a credential broker
// (docs/CREDENTIAL-BROKER.md).
//
// Usage:
//   sudo push-cli jamf clear-laps-secret   # removes a legacy secret from the System Keychain
//   push-cli jamf show-laps                # reports leftover legacy LAPS settings

import Foundation

/// Legacy System Keychain location of the Jamf LAPS API client secret (≤ 1.16.x).
/// Used only to detect and remove it; PUSH never reads it.
let kLegacyJamfLapsKeychainService = "com.push.autoupdate"
let kLegacyJamfLapsKeychainAccount = "push_jamf_laps_secret"

let jamfAPICredentialsRefusal = "Jamf API credentials are not allowed on client Macs; use user authorization (auth.credentialSources: userKeychain,userPrompt) or a credential broker."

struct JamfCommand {
    let args: [String]
    var subcommand: String { args.first ?? "" }
    var rest: [String]    { args.isEmpty ? [] : Array(args.dropFirst()) }

    func run() {
        switch subcommand {
        case "show-laps":          JamfShowLapsCommand(args: rest).run()
        case "clear-laps-secret":  JamfClearLapsSecretCommand(args: rest).run()
        case "set-laps-secret", "test-laps":
            cliError(jamfAPICredentialsRefusal)
            cliPrint("Remove any stored secret with: sudo push-cli jamf clear-laps-secret")
            exit(1)
        default:
            cliError("Unknown jamf subcommand '\(subcommand)'.")
            cliPrint("Usage: push-cli jamf <show-laps|clear-laps-secret>")
            exit(1)
        }
    }
}

// MARK: - Show leftover legacy LAPS settings (non-secret)

struct JamfShowLapsCommand {
    let args: [String]

    func run() {
        cliSection("🔐 Jamf LAPS (removed from client Macs)")
        cliDivider()
        cliPrint(jamfAPICredentialsRefusal)
        let ignored = resolvedConfigPath.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }.map { CLIConfig.ignoredJamfAPIKeys(in: $0) } ?? []
        cliInfo("Ignored config keys:", ignored.isEmpty ? "none" : ignored.joined(separator: ", "))
        let legacySecret = getuid() == 0 && PushKeychain.exists(service: kLegacyJamfLapsKeychainService, account: kLegacyJamfLapsKeychainAccount, system: true)
        cliInfo("Legacy Keychain secret:", getuid() != 0 ? "(run with sudo to check)" : (legacySecret ? "⚠️  Present — remove: sudo push-cli jamf clear-laps-secret" : "None"))
    }
}

// MARK: - Clear legacy LAPS secret

struct JamfClearLapsSecretCommand {
    let args: [String]

    func run() {
        guard getuid() == 0 else {
            cliError("jamf clear-laps-secret requires root. Run: sudo push-cli jamf clear-laps-secret")
            exit(1)
        }
        if PushKeychain.delete(service: kLegacyJamfLapsKeychainService, account: kLegacyJamfLapsKeychainAccount, system: true) {
            cliSuccess("Legacy Jamf LAPS client secret removed from the System Keychain (if it was present)")
            cliPrint("Rotate that Jamf API client secret in Jamf Pro: it was readable by root on every Mac that held it.")
            cliLog("[Jamf] Legacy LAPS client secret removal requested")
        } else {
            cliError("Failed to remove the legacy secret from the System Keychain")
            exit(1)
        }
    }
}
