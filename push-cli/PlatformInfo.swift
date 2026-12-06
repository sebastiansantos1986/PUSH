// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: PlatformInfo.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// PlatformInfo.swift — macOS version + architecture detection helpers
// Used by install, download, and MDM workflows to pick the right command variant.

import Foundation

// MARK: - macOS major version

var macOSMajor: Int {
    ProcessInfo.processInfo.operatingSystemVersion.majorVersion
}

// Convenience booleans for command branching
var isMacOS14orLater: Bool { macOSMajor >= 14 }
var isMacOS13orLater: Bool { macOSMajor >= 13 }
var isMacOS12orLater: Bool { macOSMajor >= 12 }
var isMacOS11:        Bool { macOSMajor == 11 }

// MARK: - Architecture

func isAppleSilicon() -> Bool {
    var info = utsname(); uname(&info)
    return withUnsafeBytes(of: &info.machine) {
        String(bytes: $0.prefix(while: { $0 != 0 }), encoding: .ascii) ?? ""
    }.hasPrefix("arm")
}

// MARK: - Serial number

/// Hardware serial number via IOKit's registry, without a shell. Empty if unknown.
func machineSerialNumber() -> String {
    let (output, status) = runDirect("/usr/sbin/ioreg", ["-rd1", "-c", "IOPlatformExpertDevice"], discardStderr: true)
    guard status == 0 else { return "" }
    return PlatformParsing.serialNumber(fromIORegistry: output) ?? ""
}

// MARK: - User state

/// Returns true if a real user (not root/loginwindow) is at the console.
func userIsLoggedIn() -> Bool { consoleUser() != nil }

// MARK: - Secure token / volume owner checks

func userHasSecureToken(_ username: String) -> Bool {
    guard CredentialValidation.isSafeAccountName(username) else { return false }
    let (out, _) = runDirect("/usr/bin/dscl", [".", "-read", "/Users/" + username, "AuthenticationAuthority"], discardStderr: true)
    return out.contains("SecureToken")
}

func userIsVolumeOwner(_ username: String) -> Bool {
    let (guid, _) = shell("dscl . read \"/Users/\(username)\" GeneratedUID 2>/dev/null | awk '{print $2}'")
    guard !guid.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
    let (owners, _) = shell("diskutil apfs listcryptousers / 2>/dev/null")
    return owners.contains(guid.trimmingCharacters(in: .whitespaces))
}

// MARK: - Non-system updates
// Commands are argument vectors run with runDirect: labels and user names never
// pass through a shell.

typealias DirectCommand = (executable: String, arguments: [String])

private func softwareupdateCommand(_ updateArguments: [String]) -> DirectCommand {
    if isMacOS12orLater, let user = consoleUser() {
        return ("/bin/launchctl", ["asuser", String(user.uid), "/usr/bin/sudo", "-n", "-u", user.name, "--", "/usr/sbin/softwareupdate"] + updateArguments)
    }
    return ("/usr/sbin/softwareupdate", updateArguments)
}

func softwareupdateNonSystemCmd(label: String) -> DirectCommand {
    softwareupdateCommand(["--install", label, "--force", "--agree-to-license"])
}

// MARK: - Safari update

func softwareupdateSafariCmd() -> DirectCommand {
    softwareupdateCommand(["--install", "--safari-only", "--force", "--agree-to-license"])
}
