// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: PlatformParsing.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// PlatformParsing.swift — pure parsers for macOS command output.
// Foundation only, so they are covered by tests with recorded sample output.

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Reads a small file written by a less-privileged account, as root, without
/// trusting the path: O_NOFOLLOW (no symlink), O_NONBLOCK (a FIFO cannot hang
/// the reader), then fstat on the opened descriptor (regular file, owner,
/// single link, size) and at most maxBytes + 1 bytes read from that descriptor
/// (so /dev/zero-style or growing files cannot exhaust memory).
enum OwnedFileRead {
    static func read(_ path: String, ownerUID: UInt32, maxBytes: Int) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == ownerUID,
              info.st_nlink == 1, info.st_size >= 0, Int(info.st_size) <= maxBytes else { return nil }
        var buffer = [UInt8](repeating: 0, count: maxBytes + 1)
        var total = 0
        while total < buffer.count {
            let count = buffer.withUnsafeMutableBytes { raw in Glibc_or_Darwin_read(fd, raw.baseAddress! + total, raw.count - total) }
            if count < 0 { return nil }
            if count == 0 { break }
            total += count
        }
        guard total <= maxBytes else { return nil }
        return Data(buffer[0..<total])
    }
}

@inline(__always) private func Glibc_or_Darwin_read(_ fd: Int32, _ pointer: UnsafeMutableRawPointer, _ count: Int) -> Int {
    #if canImport(Darwin)
    return Darwin.read(fd, pointer, count)
    #else
    return Glibc.read(fd, pointer, count)
    #endif
}

/// User-supplied free text (deferral reasons) is stored, logged, shown in HTML
/// and reported to Jamf. Make it one safe line first.
enum TextSafety {
    /// Control, format (bidi overrides, zero-width) and line/paragraph separators
    /// become spaces; whitespace collapses; the result is trimmed and capped.
    static func singleLine(_ text: String, maxLength: Int = 500) -> String {
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = true
        for scalar in text.unicodeScalars {
            let category = scalar.properties.generalCategory
            let unsafe = [.control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned].contains(category)
            if unsafe || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !lastWasSpace { scalars.append(" "); lastWasSpace = true }
            } else { scalars.append(scalar); lastWasSpace = false }
        }
        return String(String(scalars).trimmingCharacters(in: .whitespaces).prefix(maxLength))
    }
    static func htmlEscaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
    }
}

enum PlatformParsing {
    /// `ioreg -rd1 -c IOPlatformExpertDevice` → "IOPlatformSerialNumber" = "C02XXXXX"
    static func serialNumber(fromIORegistry output: String) -> String? {
        for line in output.components(separatedBy: .newlines) where line.contains("\"IOPlatformSerialNumber\"") {
            let parts = line.components(separatedBy: "\"")
            // ["  |   ", "IOPlatformSerialNumber", " = ", "<serial>", ""]
            if parts.count >= 4 {
                let serial = parts[3].trimmingCharacters(in: .whitespaces)
                return CredentialValidation.isPlausibleSerial(serial) ? serial : nil
            }
        }
        return nil
    }

    // MARK: - APFS volume ownership
    // Source: `diskutil apfs listCryptoUsers -plist <volume>` (alias listUsers).
    // The plist has a top-level "Users" array of dictionaries with
    // "APFSCryptoUserUUID", "APFSCryptoUserType" and "VolumeOwner" (bool).
    // Volume ownership exists on Apple silicon; Intel Macs may not report it.
    // Parsing is defensive: alternative key spellings and the text output
    // ("Volume Owner: Yes") are accepted, anything else is "unreadable".

    struct APFSCryptoUser: Equatable {
        let uuid: String
        let type: String
        /// nil when the output does not report ownership for this user.
        let volumeOwner: Bool?
    }

    static func isUUID(_ text: String) -> Bool { UUID(uuidString: text) != nil }

    private static func ownerFlag(_ value: Any?) -> Bool? {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        if let text = (value as? String)?.lowercased() {
            if ["yes", "true", "1"].contains(text) { return true }
            if ["no", "false", "0"].contains(text) { return false }
        }
        return nil
    }

    static func cryptoUsers(fromPlist data: Data) -> [APFSCryptoUser]? {
        guard data.count <= 1_048_576,
              let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        guard let entries = (root["Users"] ?? root["CryptoUsers"] ?? root["APFSCryptoUsers"]) as? [[String: Any]] else { return nil }
        var users: [APFSCryptoUser] = []
        for entry in entries {
            guard let uuid = (entry["APFSCryptoUserUUID"] ?? entry["UUID"] ?? entry["CryptoUserUUID"]) as? String, isUUID(uuid) else { return nil }
            let type = (entry["APFSCryptoUserType"] ?? entry["Type"]) as? String ?? ""
            let owner = ownerFlag(entry["VolumeOwner"] ?? entry["Volume Owner"] ?? entry["APFSVolumeOwner"])
            users.append(.init(uuid: uuid.uppercased(), type: type, volumeOwner: owner))
        }
        return users
    }

    static func cryptoUsers(fromText text: String) -> [APFSCryptoUser]? {
        var users: [APFSCryptoUser] = []
        var uuid: String?, type = "", owner: Bool?
        func flush() { if let uuid { users.append(.init(uuid: uuid.uppercased(), type: type, volumeOwner: owner)) } }
        var sawHeader = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: " |\t"))
            if line.hasPrefix("Cryptographic users for") { sawHeader = true; continue }
            if line.hasPrefix("+--") {
                flush()
                let candidate = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                guard isUUID(candidate) else { return nil }
                uuid = candidate; type = ""; owner = nil
            } else if line.hasPrefix("Type:") {
                type = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            } else if line.lowercased().hasPrefix("volume owner:") {
                owner = ownerFlag(line.dropFirst("volume owner:".count).trimmingCharacters(in: .whitespaces))
            }
        }
        flush()
        return sawHeader ? users : nil
    }

    enum VolumeOwnership: Equatable {
        case owner, notOwner
        /// The output does not report ownership for anyone (for example Intel).
        case notReported
        /// The account's GeneratedUID is not a cryptographic user of the volume.
        case notCryptoUser
        case unreadable
    }

    static func volumeOwnership(generatedUID: String, users: [APFSCryptoUser]?) -> VolumeOwnership {
        guard isUUID(generatedUID), let users else { return .unreadable }
        guard users.contains(where: { $0.volumeOwner != nil }) else { return .notReported }
        guard let user = users.first(where: { $0.uuid == generatedUID.uppercased() }) else { return .notCryptoUser }
        switch user.volumeOwner {
        case true?: return .owner
        case false?: return .notOwner
        case nil: return .unreadable
        }
    }

    /// `dscl . -read /Users/<name> GeneratedUID` → "GeneratedUID: <UUID>"
    static func generatedUID(fromDSCL output: String) -> String? {
        for line in output.components(separatedBy: .newlines) where line.hasPrefix("GeneratedUID:") {
            let value = line.dropFirst("GeneratedUID:".count).trimmingCharacters(in: .whitespaces)
            return isUUID(value) ? value.uppercased() : nil
        }
        return nil
    }
}
