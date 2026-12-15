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
    // uname reports x86_64 for a process translated by Rosetta, which would skip
    // the volume-owner authorization that Apple silicon installers require.
    // hw.optional.arm64 is 1 on Apple silicon whether or not this process is translated.
    var arm64: Int32 = 0, size = MemoryLayout<Int32>.size
    if sysctlbyname("hw.optional.arm64", &arm64, &size, nil, 0) == 0, arm64 == 1 { return true }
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

/// Reads the APFS VolumeOwner flag for the account (not mere presence in the
/// crypto-user list). Tries the plist output for "/" and the Data volume, then the
/// text output. No shell is used and the name is validated first.
func volumeOwnership(_ username: String) -> PlatformParsing.VolumeOwnership {
    guard CredentialValidation.isSafeAccountName(username) else { return .unreadable }
    let (record, status) = runDirect("/usr/bin/dscl", [".", "-read", "/Users/" + username, "GeneratedUID"], discardStderr: true)
    guard status == 0, let guid = PlatformParsing.generatedUID(fromDSCL: record) else { return .unreadable }
    for volume in ["/", "/System/Volumes/Data"] {
        let (plist, plistStatus) = runDirect("/usr/sbin/diskutil", ["apfs", "listCryptoUsers", "-plist", volume], discardStderr: true)
        if plistStatus == 0, let users = PlatformParsing.cryptoUsers(fromPlist: Data(plist.utf8)), !users.isEmpty {
            return PlatformParsing.volumeOwnership(generatedUID: guid, users: users)
        }
        let (text, textStatus) = runDirect("/usr/sbin/diskutil", ["apfs", "listCryptoUsers", volume], discardStderr: true)
        if textStatus == 0, let users = PlatformParsing.cryptoUsers(fromText: text), !users.isEmpty {
            return PlatformParsing.volumeOwnership(generatedUID: guid, users: users)
        }
    }
    return .unreadable
}

func userIsVolumeOwner(_ username: String) -> Bool { volumeOwnership(username) == .owner }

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
