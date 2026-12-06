// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: CredentialBroker.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// CredentialBroker.swift — pluggable installation-authorization sources
//
// Client Macs never hold credentials that can read another Mac's secrets.
// Installation authorization comes from an ordered list of sources:
//
//   userKeychain    the logged-in user's own password saved in their login Keychain
//   userPrompt      ask the logged-in user in their desktop session
//   brokerURL       a server (for example Ordinode) returns a just-in-time,
//                   single-Mac credential over mTLS, then rotates it
//   systemKeychain  an IT-provisioned local admin password in this Mac's System
//                   Keychain (push-cli auth set-password); never in YAML
//
// This file is pure Foundation so the policy, validation and broker message
// handling can be unit-tested without macOS frameworks. Server contract:
// docs/CREDENTIAL-BROKER.md.

import Foundation

// MARK: - Sources

enum CredentialSourceKind: String, CaseIterable {
    case userKeychain, userPrompt, brokerURL, systemKeychain
}

enum CredentialSourcePolicy {
    /// Parses "userKeychain, userPrompt". Unknown or repeated tokens are reported.
    /// Warning shown by `config validate` when the shared-password source is chosen.
    static let systemKeychainWarning = "auth.credentialSources lists systemKeychain: the local admin password stored on this Mac is often the same on every Mac, so one compromised Mac exposes all of them. Use a unique password per Mac, or brokerURL / user authorization."

    static func parse(_ text: String) -> (sources: [CredentialSourceKind], invalid: [String]) {
        var sources: [CredentialSourceKind] = [], invalid: [String] = []
        for raw in text.split(separator: ",") {
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            if let kind = CredentialSourceKind.allCases.first(where: { $0.rawValue.lowercased() == token.lowercased() }) {
                if sources.contains(kind) { invalid.append(token) } else { sources.append(kind) }
            } else { invalid.append(token) }
        }
        return (sources, invalid)
    }

    /// Default when auth.credentialSources is blank. Owner decision point: the
    /// logged-in user's own authorization. `systemKeychain` (a local admin
    /// password stored on the Mac) is used only when listed explicitly, because
    /// the same password is often shared across Macs.
    static let defaultSources: [CredentialSourceKind] = [.userKeychain, .userPrompt]

    /// The ordered sources for an installation. An explicit list wins; an empty
    /// list uses defaultSources (promptUserForInstall no longer selects a
    /// different default). An invalid list fails closed: no source is used.
    static func effective(configured: String, promptUserForInstall: Bool) -> [CredentialSourceKind] {
        let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return defaultSources }
        let parsed = parse(trimmed)
        return parsed.invalid.isEmpty ? parsed.sources : []
    }
}

// MARK: - Secret storage

/// Holds secret bytes and overwrites them when released. Swift Strings made from
/// the secret (for the installer's stdin) are short-lived copies that cannot be
/// zeroed reliably; keep them local and never log, persist or pass them in argv.
final class SecretBytes {
    private var storage: [UInt8]
    init(_ text: String) { storage = Array(text.utf8) }
    init(bytes: [UInt8]) { storage = bytes }
    var isEmpty: Bool { storage.isEmpty }
    var byteCount: Int { storage.count }
    func stringValue() -> String { String(decoding: storage, as: UTF8.self) }
    func wipe() {
        storage.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            // Best-effort overwrite before the buffer is released.
            for index in 0..<buffer.count { (base + index).pointee = 0 }
        }
        storage.removeAll(keepingCapacity: false)
    }
    deinit { wipe() }
}

struct SourcedCredential {
    let account: String
    let secret: SecretBytes
    let source: CredentialSourceKind
    /// True for the user's own saved/prompted password (stale entries are removed on failure).
    let fromUserPassword: Bool
    let expiresAt: Date?
}

enum CredentialSourceOutcome {
    case credential(SourcedCredential)
    /// Reason is logged; it must never contain secret material.
    case unavailable(String)
}

protocol InstallCredentialSource {
    var kind: CredentialSourceKind { get }
    func obtain() -> CredentialSourceOutcome
}

struct CredentialChain {
    let sources: [InstallCredentialSource]
    /// First source that yields a credential wins. Reasons for skipped sources are
    /// passed to `log`; credentials never are.
    func resolve(log: (String) -> Void) -> SourcedCredential? {
        guard !sources.isEmpty else { log("[Auth] No credential source is configured or the list is invalid"); return nil }
        for source in sources {
            switch source.obtain() {
            case .credential(let credential):
                log("[Auth] Authorization obtained from \(source.kind.rawValue) for account \(credential.account)")
                return credential
            case .unavailable(let reason):
                log("[Auth] \(source.kind.rawValue) unavailable: \(reason)")
            }
        }
        return nil
    }
}

// MARK: - Shared validation

enum CredentialValidation {
    /// macOS short names: letters, digits, "_", ".", "-"; never a leading "-" or ".".
    static func isSafeAccountName(_ name: String) -> Bool {
        guard (1...64).contains(name.utf8.count), let first = name.unicodeScalars.first,
              first != "-", first != "." else { return false }
        return name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "_.-".unicodeScalars.contains($0)) }
    }
    /// Installer stdin passwords: non-empty, bounded, no line breaks or NUL.
    static func isUsableInstallerSecret(byteCount: Int, text: String) -> Bool {
        (1...4096).contains(byteCount) && !text.contains("\n") && !text.contains("\r") && !text.contains("\0")
    }
    /// Apple hardware serial numbers: 8–14 uppercase letters/digits.
    static func isPlausibleSerial(_ serial: String) -> Bool {
        (8...14).contains(serial.count) && serial.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.uppercaseLetters.contains($0) || CharacterSet.decimalDigits.contains($0)) }
    }
}

// MARK: - Broker settings

struct CredentialBrokerSettings: Equatable {
    var url: String
    var caCertificatePath: String
    var identityLabel: String
    var campaignID: String
    var timeoutSeconds: Int

    /// Configuration problems; empty means the settings are structurally valid.
    /// File ownership of the CA is checked at runtime (see validateCAFile).
    func problems() -> [String] {
        var issues: [String] = []
        if let components = URLComponents(string: url), components.scheme?.lowercased() == "https",
           let host = components.host, !host.isEmpty {
            if components.user != nil || components.password != nil { issues.append("broker.url must not contain user information") }
            if components.query != nil || components.fragment != nil { issues.append("broker.url must not contain a query or fragment") }
        } else { issues.append("broker.url must be an https:// URL with a host") }
        if !caCertificatePath.hasPrefix("/") || caCertificatePath.contains("/../") || caCertificatePath.hasSuffix("/..") {
            issues.append("broker.caCertificatePath must be an absolute path to the pinned broker CA certificate")
        }
        let label = identityLabel.trimmingCharacters(in: .whitespaces)
        if label.isEmpty || label.count > 128 || identityLabel.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            issues.append("broker.identityLabel must name the MDM-provisioned mTLS identity (1–128 printable characters)")
        }
        if !Self.isValidCampaignID(campaignID) { issues.append("broker.campaignID must be 1–64 characters of A–Z, a–z, 0–9, '.', '_' or '-'") }
        if !(5...120).contains(timeoutSeconds) { issues.append("broker.timeoutSeconds must be between 5 and 120") }
        return issues
    }

    static func isValidCampaignID(_ id: String) -> Bool {
        (1...64).contains(id.count) && id.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) }
    }
}

// MARK: - Broker messages

/// POST body sent to the broker. Contains no secret; the mTLS client certificate
/// authenticates the Mac and the server must bind the credential to it.
struct CredentialBrokerRequest: Codable, Equatable {
    let version: Int
    let serialNumber: String
    let campaignID: String
    let requestID: String
    let requestedAt: String
    let clientVersion: String

    static func make(serialNumber: String, campaignID: String, clientVersion: String,
                     now: Date = Date(), requestID: UUID = UUID()) -> CredentialBrokerRequest? {
        guard CredentialValidation.isPlausibleSerial(serialNumber),
              CredentialBrokerSettings.isValidCampaignID(campaignID) else { return nil }
        let formatter = ISO8601DateFormatter()
        return .init(version: 1, serialNumber: serialNumber, campaignID: campaignID,
                     requestID: requestID.uuidString, requestedAt: formatter.string(from: now),
                     clientVersion: String(clientVersion.prefix(32)))
    }
    func encoded() -> Data? {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }
}

enum CredentialBrokerError: Error, Equatable, CustomStringConvertible {
    case unavailable(String)
    case invalidResponse(String)
    var description: String {
        switch self {
        case .unavailable(let reason): return "credential broker unavailable: \(reason)"
        case .invalidResponse(let reason): return "credential broker response rejected: \(reason)"
        }
    }
}

struct BrokeredCredential {
    let account: String
    let secret: SecretBytes
    let expiresAt: Date
    let credentialID: String
}

enum CredentialBrokerResponse {
    static let maximumBytes = 16384
    /// Longest lifetime accepted from the broker. Short-lived by design.
    static let maximumLifetime: TimeInterval = 15 * 60

    /// Strict decoder. Error messages never include the password.
    static func decode(_ data: Data, request: CredentialBrokerRequest, now: Date = Date()) -> Result<BrokeredCredential, CredentialBrokerError> {
        guard !data.isEmpty, data.count <= maximumBytes else { return .failure(.invalidResponse("size")) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failure(.invalidResponse("not a JSON object")) }
        guard (object["version"] as? NSNumber)?.intValue == 1 else { return .failure(.invalidResponse("unsupported version")) }
        guard object["requestID"] as? String == request.requestID else { return .failure(.invalidResponse("requestID mismatch")) }
        guard object["serialNumber"] as? String == request.serialNumber else { return .failure(.invalidResponse("serial mismatch")) }
        guard let account = object["account"] as? String, CredentialValidation.isSafeAccountName(account) else { return .failure(.invalidResponse("account")) }
        guard let password = object["password"] as? String,
              CredentialValidation.isUsableInstallerSecret(byteCount: password.utf8.count, text: password) else { return .failure(.invalidResponse("password format")) }
        guard let expiryText = object["expiresAt"] as? String, let expiresAt = ISO8601DateFormatter().date(from: expiryText) else { return .failure(.invalidResponse("expiresAt")) }
        guard expiresAt > now else { return .failure(.invalidResponse("credential already expired")) }
        guard expiresAt.timeIntervalSince(now) <= maximumLifetime else { return .failure(.invalidResponse("credential lifetime exceeds 15 minutes")) }
        guard let credentialID = object["credentialID"] as? String, (1...128).contains(credentialID.count),
              credentialID.unicodeScalars.allSatisfy({ $0.isASCII && !CharacterSet.controlCharacters.contains($0) }) else { return .failure(.invalidResponse("credentialID")) }
        return .success(.init(account: account, secret: SecretBytes(password), expiresAt: expiresAt, credentialID: credentialID))
    }
}

// MARK: - Transport

/// Performs one mTLS POST. Implementations must: require TLS, present the client
/// identity named by settings.identityLabel, evaluate the server chain ONLY against
/// the pinned CA at settings.caCertificatePath, refuse redirects, never log bodies,
/// and honour settings.timeoutSeconds.
protocol CredentialBrokerTransport {
    func post(_ body: Data, settings: CredentialBrokerSettings) -> Result<Data, CredentialBrokerError>
}

/// The default transport in this build. The interface, request and response
/// handling are complete and tested; the network call is intentionally not
/// shipped until the server side (Ordinode) exists and is reviewed.
struct UnavailableCredentialBrokerTransport: CredentialBrokerTransport {
    func post(_ body: Data, settings: CredentialBrokerSettings) -> Result<Data, CredentialBrokerError> {
        .failure(.unavailable("the broker transport is not available in this PUSH build"))
    }
}

struct BrokerCredentialSource: InstallCredentialSource {
    let kind = CredentialSourceKind.brokerURL
    let settings: CredentialBrokerSettings
    let serialNumber: () -> String
    let clientVersion: String
    let transport: CredentialBrokerTransport
    /// Runtime check of the pinned CA file (root-owned, not group/world-writable).
    let caFileIsProtected: (String) -> Bool
    var now: () -> Date = { Date() }

    func obtain() -> CredentialSourceOutcome {
        let problems = settings.problems()
        guard problems.isEmpty else { return .unavailable("invalid broker settings: " + problems.joined(separator: "; ")) }
        guard caFileIsProtected(settings.caCertificatePath) else { return .unavailable("pinned CA file is missing or not protected") }
        let serial = serialNumber()
        guard let request = CredentialBrokerRequest.make(serialNumber: serial, campaignID: settings.campaignID,
                                                         clientVersion: clientVersion, now: now()),
              let body = request.encoded() else { return .unavailable("could not build the broker request") }
        switch transport.post(body, settings: settings) {
        case .failure(let error): return .unavailable(error.description)
        case .success(let data):
            switch CredentialBrokerResponse.decode(data, request: request, now: now()) {
            case .failure(let error): return .unavailable(error.description)
            case .success(let brokered):
                return .credential(.init(account: brokered.account, secret: brokered.secret, source: .brokerURL,
                                         fromUserPassword: false, expiresAt: brokered.expiresAt))
            }
        }
    }
}
