// PUSH - Proactive Update Scheduling Helper
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// App patching, shared part: catalog model and validation, version comparison,
// refusal rules, Sparkle appcast / GitHub release / package-info parsing and the
// report model that push-ui ("My apps") and future Remediate work can decode.
// Foundation and CryptoKit only. Nothing here runs a command or uses the network.

import Foundation
import CryptoKit

// MARK: - Versions

/// One CFBundleShortVersionString or CFBundleVersion value, compared token by token.
/// "1.10" > "1.9", "1.0" == "1.0.0", "2.0b1" < "2.0" (letters mark a pre-release),
/// "1.2 (345)" compares as "1.2". Text that is not a plausible version is rejected (nil).
struct AppVersion: Comparable, CustomStringConvertible {
    enum Token: Equatable { case number(Int), text(String) }
    let raw: String
    let tokens: [Token]

    init?(_ text: String) {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let paren = value.range(of: " (") { value = String(value[..<paren.lowerBound]) }
        guard !value.isEmpty, value.count <= 64 else { return nil }
        let allowed = CharacterSet(charactersIn: "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.-_+")
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        var result: [Token] = []
        var digits = "", letters = ""
        func flush() -> Bool {
            if !digits.isEmpty {
                guard digits.count <= 18, let number = Int(digits) else { return false }
                result.append(.number(number)); digits = ""
            }
            if !letters.isEmpty { result.append(.text(letters.lowercased())); letters = "" }
            return true
        }
        for scalar in value.unicodeScalars {
            if CharacterSet.decimalDigits.contains(scalar) {
                if !letters.isEmpty { guard flush() else { return nil } }
                digits.unicodeScalars.append(scalar)
            } else if CharacterSet.letters.contains(scalar) {
                if !digits.isEmpty { guard flush() else { return nil } }
                letters.unicodeScalars.append(scalar)
            } else {
                guard flush() else { return nil }
            }
        }
        guard flush(), case .number? = result.first, result.count <= 12 else { return nil }
        raw = value
        tokens = result
    }

    var description: String { raw }

    private static func rank(_ text: String) -> Int {
        switch text {
        case "dev", "d": return 0
        case "a", "alpha": return 1
        case "b", "beta": return 2
        case "pre", "preview", "rc", "c": return 3
        default: return 4
        }
    }

    /// -1, 0 or 1.
    static func compare(_ a: AppVersion, _ b: AppVersion) -> Int {
        for index in 0..<max(a.tokens.count, b.tokens.count) {
            let left: Token? = index < a.tokens.count ? a.tokens[index] : nil
            let right: Token? = index < b.tokens.count ? b.tokens[index] : nil
            switch (left, right) {
            case let (.number(x)?, .number(y)?): if x != y { return x < y ? -1 : 1 }
            case (.number?, .text?): return 1
            case (.text?, .number?): return -1
            case let (.text(x)?, .text(y)?):
                let rx = rank(x), ry = rank(y)
                if rx != ry { return rx < ry ? -1 : 1 }
                if x != y { return x < y ? -1 : 1 }
            case let (.number(x)?, nil): if x != 0 { return 1 }
            case let (nil, .number(y)?): if y != 0 { return -1 }
            case (.text?, nil): return -1   // 2.0b1 < 2.0
            case (nil, .text?): return 1
            case (nil, nil): return 0
            }
        }
        return 0
    }
    static func < (a: AppVersion, b: AppVersion) -> Bool { compare(a, b) < 0 }
    static func == (a: AppVersion, b: AppVersion) -> Bool { compare(a, b) == 0 }
}

/// The pair of versions an app bundle publishes.
struct AppBundleVersion: Codable, Equatable {
    var short: String?
    var build: String?

    var display: String {
        switch (short, build) {
        case let (s?, b?) where !s.isEmpty && !b.isEmpty && s != b: return s + " (" + b + ")"
        case let (s?, _) where !s.isEmpty: return s
        case let (_, b?) where !b.isEmpty: return b
        default: return "unknown"
        }
    }

    /// Short version first, then build as a tie-breaker. nil when the two cannot be
    /// compared reliably; callers must treat nil as "refuse" (never guess).
    static func compare(_ candidate: AppBundleVersion, _ installed: AppBundleVersion) -> Int? {
        let cs = candidate.short.flatMap { AppVersion($0) }, ins = installed.short.flatMap { AppVersion($0) }
        let cb = candidate.build.flatMap { AppVersion($0) }, ib = installed.build.flatMap { AppVersion($0) }
        if let cs, let ins {
            let result = AppVersion.compare(cs, ins)
            if result != 0 { return result }
            if let cb, let ib { return AppVersion.compare(cb, ib) }
            return 0
        }
        if let cb, let ib { return AppVersion.compare(cb, ib) }
        return nil
    }

    /// True only when the candidate is strictly newer. Equal, older or unknown is false.
    static func isUpgrade(_ candidate: AppBundleVersion, over installed: AppBundleVersion) -> Bool {
        (compare(candidate, installed) ?? 0) > 0
    }
}

// MARK: - Catalog model

enum AppSourceType: String, Codable, CaseIterable {
    case direct            // fixed HTTPS URL that always serves the current release
    case latestRedirect    // HTTPS URL that redirects (HTTPS only) to the current file
    case sparkle           // Sparkle appcast (HTTPS); no url = the installed app's SUFeedURL
    case githubRelease     // api.github.com latest release + asset name pattern
    case unknown           // not yet researched: report only, never downloaded
}

enum AppPackageType: String, Codable, CaseIterable { case dmg, pkg, zip }

enum AppVersionFeedFormat: String, Codable, CaseIterable {
    case chromeVersionHistory, mozillaProductDetails, vscodeReleases
    /// Microsoft's Edge release API (edgeupdates.microsoft.com/api/products): Stable, MacOS.
    case edgeProducts
    /// A Microsoft AutoUpdate (MAU) production-channel manifest (plist XML) on
    /// officecdnmac.microsoft.com for one Office app (Word, Excel, PowerPoint, Outlook, OneNote).
    case microsoftAutoUpdate
    /// A MAU production-channel manifest whose "Update Version" is the app's own
    /// CFBundleShortVersionString (new Microsoft Teams, TEAMS21: 26334.2006.5488.1498).
    case microsoftAutoUpdateVersion
    /// GitHub's REST API, GET /repos/{owner}/{repo}/releases/latest: the tag of the
    /// latest non-draft, non-pre-release ("release-3.6.7", "v3.6.7" or "3.6.7").
    case githubReleaseTag
    /// No document: the feed is the vendor's own "latest" download URL. PUSH sends a
    /// HEAD request and reads the version from one path component of the HTTPS URL it
    /// finally redirects to (…/prod/6.3.1.45300/Installer.pkg).
    case downloadRedirect
    /// The formats PUSH parsed before version lookups were added; nil for newer formats.
    var legacyID: String? {
        switch self {
        case .chromeVersionHistory: return "chrome"
        case .mozillaProductDetails: return "firefox"
        case .vscodeReleases: return "vscode"
        case .edgeProducts, .microsoftAutoUpdate, .microsoftAutoUpdateVersion, .githubReleaseTag, .downloadRedirect: return nil
        }
    }
}

// MARK: - Version lookups (no download)
// Developer: Sebastian Santos
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// Official vendor version documents, read so the report can show a real "Latest"
// without downloading the installer. A lookup only informs the report and the prompt;
// the downloaded file's own version is still verified before anything is installed.
enum AppVersionFeeds {
    static let maxBytes = 2_097_152

    /// Microsoft Edge: [{"Product":"Stable","Releases":[{"Platform":"MacOS","Architecture":"universal","ProductVersion":"…"}]}].
    static func edge(_ data: Data) -> AppBundleVersion? {
        guard data.count <= maxBytes, let products = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        var best: AppVersion?
        for product in products where (product["Product"] as? String) == "Stable" {
            for release in (product["Releases"] as? [[String: Any]]) ?? [] {
                guard (release["Platform"] as? String) == "MacOS",
                      let text = release["ProductVersion"] as? String, let version = AppVersion(text) else { continue }
                if best.map({ $0 < version }) ?? true { best = version }
            }
        }
        return best.map { AppBundleVersion(short: $0.raw, build: nil) }
    }

    /// Microsoft AutoUpdate manifest: a plist array of update dictionaries. The newest
    /// "Update Version" (a build such as 16.115.26112915) that this macOS can run wins;
    /// its marketing version comes from the Title ("Microsoft Word Update 16.115.3
    /// (26112915)"), which is what the app's CFBundleShortVersionString shows.
    static func microsoftAutoUpdate(_ data: Data, osVersion: String) -> AppBundleVersion? {
        guard data.count <= maxBytes,
              let items = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [[String: Any]] else { return nil }
        let current = AppVersion(osVersion)
        var best: (build: AppVersion, title: String)?
        for item in items {
            guard let text = item["Update Version"] as? String, let build = AppVersion(text),
                  let title = item["Title"] as? String else { continue }
            if let minimum = (item["Minimum OS"] as? String).flatMap({ AppVersion($0) }), let current, current < minimum { continue }
            if best.map({ $0.build < build }) ?? true { best = (build: build, title: title) }
        }
        guard let best, let short = marketingVersion(fromTitle: best.title) else { return nil }
        // Only the marketing version is returned: installed Office builds are compared by
        // CFBundleShortVersionString, and the download is inspected before installing.
        return AppBundleVersion(short: short, build: nil)
    }

    /// MAU manifest for an app whose "Update Version" is its marketing version (new
    /// Teams). The newest update this macOS can run wins; only plain numeric versions
    /// with three or four parts are accepted. The title is not used.
    static func microsoftAutoUpdateVersion(_ data: Data, osVersion: String) -> AppBundleVersion? {
        guard data.count <= maxBytes,
              let items = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [[String: Any]] else { return nil }
        let current = AppVersion(osVersion)
        var best: AppVersion?
        for item in items {
            guard let text = item["Update Version"] as? String, isPlainVersion(text, parts: 3...4), let version = AppVersion(text) else { continue }
            if let minimum = (item["Minimum OS"] as? String).flatMap({ AppVersion($0) }), let current, current < minimum { continue }
            if best.map({ $0 < version }) ?? true { best = version }
        }
        return best.map { AppBundleVersion(short: $0.raw, build: nil) }
    }

    /// GitHub GET /repos/{owner}/{repo}/releases/latest. Drafts and pre-releases are
    /// refused; "release-", "v" or "V" before the version is removed.
    static func githubReleaseTag(_ data: Data) -> AppBundleVersion? {
        guard data.count <= maxBytes, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              json["draft"] as? Bool != true, json["prerelease"] as? Bool != true,
              var tag = json["tag_name"] as? String, tag.count <= 64 else { return nil }
        for prefix in ["release-", "v", "V"] where tag.hasPrefix(prefix) {
            tag = String(tag.dropFirst(prefix.count))
            break
        }
        guard isPlainVersion(tag, parts: 2...4), AppVersion(tag) != nil else { return nil }
        return AppBundleVersion(short: tag, build: nil)
    }

    /// The version in the HTTPS URL a "latest" download finally redirected to. Exactly
    /// one path component must be a plain version with three or four parts, and the
    /// request must really have been redirected. A four-part version such as
    /// 6.3.1.45300 gives the marketing version 6.3.1 with the full value as the build.
    static func redirectVersion(finalURL: String, requested: String) -> AppBundleVersion? {
        guard finalURL != requested, finalURL.count <= 2048, AppPatchGate.isSecureURL(finalURL),
              let url = URL(string: finalURL) else { return nil }
        let found = Set(url.pathComponents.filter { isPlainVersion($0, parts: 3...4) })
        guard found.count == 1, let version = found.first, AppVersion(version) != nil else { return nil }
        let parts = version.components(separatedBy: ".")
        guard parts.count == 4 else { return AppBundleVersion(short: version, build: nil) }
        return AppBundleVersion(short: parts.prefix(3).joined(separator: "."), build: version)
    }

    /// Digits separated by single dots, with a part count in `parts` (no letters,
    /// suffixes or leading/trailing dots).
    static func isPlainVersion(_ text: String, parts: ClosedRange<Int>) -> Bool {
        guard !text.isEmpty, text.count <= 40 else { return false }
        let pieces = text.components(separatedBy: ".")
        guard parts.contains(pieces.count) else { return false }
        return pieces.allSatisfy { piece in
            !piece.isEmpty && piece.count <= 9 && piece.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) && $0.isASCII }
        }
    }

    /// "Microsoft Word Update 16.115.3 (26112915)" -> "16.115.3". nil when the title
    /// does not end in "<version> (<build>)".
    static func marketingVersion(fromTitle title: String) -> String? {
        guard title.count <= 200,
              let range = title.range(of: #"([0-9]+(\.[0-9]+){1,3}) \([0-9]+\)$"#, options: .regularExpression) else { return nil }
        let match = String(title[range])
        guard let space = match.firstIndex(of: " ") else { return nil }
        let version = String(match[..<space])
        return AppVersion(version) != nil ? version : nil
    }
}

// MARK: - Catalog entries that share an install path
// Developer: Sebastian Santos
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// Two catalog entries may name the same app path with different bundle IDs (for
// example the ChatGPT app, whose newer builds use the com.openai.codex identifier).
// Only the entry whose bundle ID matches the installed app describes it; the others
// are treated as not installed instead of being reported as a mismatch.
enum AppPathSharing {
    /// Ids of entries to treat as not installed. `installedBundleID` reads the app at a path.
    static func shadowedIDs(_ entries: [AppCatalogEntry], installedBundleID: (String) -> String?) -> Set<String> {
        var byPath: [String: [AppCatalogEntry]] = [:]
        for entry in entries { byPath[entry.installPath, default: []].append(entry) }
        var shadowed = Set<String>()
        for (path, group) in byPath where group.count > 1 {
            guard let found = installedBundleID(path) else { continue }   // nothing installed: all report "not installed"
            let ordered = group.sorted { $0.id < $1.id }
            // The matching entry wins; with no match, the first entry alone reports the mismatch.
            let keep = ordered.first { $0.bundleID == found } ?? ordered[0]
            for entry in ordered where entry.id != keep.id { shadowed.insert(entry.id) }
        }
        return shadowed
    }
}

// MARK: - A looked-up version the download does not serve yet
// Developer: Sebastian Santos
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// A version lookup can name a release before the vendor's "latest" download serves
// it (Microsoft publishes the MAU manifest first, for example). The download is then
// not newer than the installed app. PUSH remembers that, with the download's
// fingerprint, and stops offering the update until the lookup names another version
// or the download changes. The download is re-checked (HEAD only) at most once every
// apps.latestCheckHours.
struct AppServedMemory: Codable, Equatable {
    /// The looked-up version the download did not deliver.
    var lookedUp: String
    /// The version the download actually served.
    var served: String
    /// Final URL and validators of the download (HEAD); nil when the server gave none.
    var fingerprint: String?
    var checkedAt: Date
}

enum AppNotNewerPolicy {
    enum Decision: Equatable {
        case offer            // forget the memory: the lookup moved on (or there is none)
        case hold             // still the same lookup, checked recently: do not offer
        case recheckDownload  // same lookup, but time to look at the download again
    }

    static func decide(target: String, memory: AppServedMemory?, now: Date, ttl: TimeInterval) -> Decision {
        guard let memory, let wanted = AppVersion(target), let remembered = AppVersion(memory.lookedUp), wanted == remembered else { return .offer }
        // A checkedAt in the future (clock change) counts as due rather than holding forever.
        if memory.checkedAt <= now.addingTimeInterval(300) && memory.checkedAt.addingTimeInterval(ttl) > now { return .hold }
        return .recheckDownload
    }

    /// True only when both fingerprints are known and equal. An unknown fingerprint
    /// means PUSH cannot tell, so the update is offered again (at most once per ttl).
    static func downloadUnchanged(_ memory: AppServedMemory, currentFingerprint: String?) -> Bool {
        guard let current = currentFingerprint, let old = memory.fingerprint, !current.isEmpty else { return false }
        return current == old
    }

    static func detail(_ memory: AppServedMemory) -> String {
        "Latest " + memory.lookedUp + " is not in the vendor's download yet (it still serves " + memory.served
            + "); PUSH offers it once the download changes"
    }
}

enum AppEntryOrigin: String, Codable { case catalog, discovered }

struct AppSource: Codable, Equatable {
    var type: AppSourceType
    var url: String?
    /// Optional per-architecture URLs; used instead of `url` on that architecture.
    var urlArm64: String?
    var urlIntel: String?
    /// githubRelease: "owner/repo" and an asset name pattern where * is the only wildcard.
    var repo: String?
    var assetPattern: String?
    /// Optional JSON version feed (only the formats PUSH already parses).
    var versionFeed: String?
    var versionFeedFormat: AppVersionFeedFormat?

    func downloadURL(arm64: Bool) -> String? {
        if arm64, let urlArm64, !urlArm64.isEmpty { return urlArm64 }
        if !arm64, let urlIntel, !urlIntel.isEmpty { return urlIntel }
        return url
    }
}

struct AppCatalogEntry: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var bundleID: String
    var installPath: String
    /// Apple Developer Team ID that must sign both the installed and the new copy.
    var teamID: String
    /// false: the Team ID or source has not been reviewed; the engine never patches it.
    var verified: Bool
    var source: AppSource
    var packageType: AppPackageType
    var blockingProcesses: [String]
    var minimumOS: String
    var sha256: String?
    var maxDownloadMB: Int?
    var sparklePublicEDKey: String?
    var notes: String?
    var origin: AppEntryOrigin?

    var isDiscovered: Bool { origin == .discovered }
}

struct AppCatalog: Codable {
    static let supportedSchema = 1
    var schemaVersion: Int
    var catalogVersion: String
    var entries: [AppCatalogEntry]

    static func decode(_ data: Data) throws -> AppCatalog {
        guard data.count <= 2_097_152 else { throw AppPatchRefusal.catalogInvalid("Catalog is larger than 2 MB.") }
        let catalog = try JSONDecoder().decode(AppCatalog.self, from: data)
        guard catalog.schemaVersion == supportedSchema else {
            throw AppPatchRefusal.catalogInvalid("Unsupported catalog schemaVersion \(catalog.schemaVersion); this PUSH reads \(supportedSchema).")
        }
        return catalog
    }
}

// MARK: - Validation

enum AppCatalogValidator {
    static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
    static func isValidID(_ id: String) -> Bool { matches(id, #"^[a-z0-9][a-z0-9-]{0,63}$"#) }
    static func isValidTeamID(_ team: String) -> Bool { matches(team, #"^[A-Z0-9]{10}$"#) }
    static func isValidBundleID(_ id: String) -> Bool { id.count <= 155 && matches(id, #"^[A-Za-z0-9][A-Za-z0-9.-]*[A-Za-z0-9]$"#) }
    static func isValidProcessName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && !name.contains("/") && name.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 }
    }
    static func isValidInstallPath(_ path: String) -> Bool {
        guard path.hasPrefix("/Applications/"), path.hasSuffix(".app"), !path.contains("/../"), !path.contains("/./"),
              !path.contains("//"), path.count <= 255 else { return false }
        let name = String(path.dropFirst("/Applications/".count))
        // At most one sub-folder, e.g. /Applications/Utilities/Foo.app.
        return name.split(separator: "/").count <= 2 && !name.hasPrefix(".")
    }
    static func isValidAssetPattern(_ pattern: String) -> Bool { pattern.count <= 128 && matches(pattern, #"^[A-Za-z0-9._*+-]+$"#) }
    static func isValidSHA256(_ value: String) -> Bool { matches(value, #"^[a-f0-9]{64}$"#) }

    /// Problems that make an entry unusable. Empty means structurally valid
    /// (it may still be unverified, which the engine reports but never patches).
    static func problems(_ e: AppCatalogEntry) -> [String] {
        var p: [String] = []
        if !isValidID(e.id) { p.append("id must be lowercase letters, digits and hyphens") }
        if e.name.isEmpty || e.name.count > 80 { p.append("name must be 1-80 characters") }
        if !isValidBundleID(e.bundleID) { p.append("bundleID is not a bundle identifier") }
        if !isValidInstallPath(e.installPath) { p.append("installPath must be /Applications/<Name>.app") }
        if !isValidTeamID(e.teamID) { p.append("teamID must be 10 upper-case letters or digits") }
        if AppVersion(e.minimumOS) == nil { p.append("minimumOS must be a macOS version such as 14.0") }
        if !e.blockingProcesses.allSatisfy(isValidProcessName) || e.blockingProcesses.count > 16 { p.append("blockingProcesses must be plain process names") }
        if let sha = e.sha256, !isValidSHA256(sha) { p.append("sha256 must be 64 lower-case hex characters") }
        if let max = e.maxDownloadMB, !(1...8192).contains(max) { p.append("maxDownloadMB must be 1-8192") }
        if let key = e.sparklePublicEDKey, (Data(base64Encoded: key)?.count ?? 0) != 32 { p.append("sparklePublicEDKey must be a base64 Ed25519 public key") }
        let s = e.source
        for (label, value) in [("url", s.url), ("urlArm64", s.urlArm64), ("urlIntel", s.urlIntel), ("versionFeed", s.versionFeed)] {
            if let value, !value.isEmpty, !AppPatchGate.isSecureURL(value) { p.append("source.\(label) must be an https URL without credentials") }
        }
        if (s.versionFeed == nil) != (s.versionFeedFormat == nil) { p.append("source.versionFeed and source.versionFeedFormat go together") }
        if s.versionFeedFormat == .githubReleaseTag,
           !matches(s.versionFeed ?? "", #"^https://api\.github\.com/repos/[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}/releases/latest$"#) {
            p.append("source.versionFeed for githubReleaseTag must be https://api.github.com/repos/<owner>/<repo>/releases/latest")
        }
        switch s.type {
        case .direct, .latestRedirect:
            if (s.url ?? "").isEmpty && ((s.urlArm64 ?? "").isEmpty || (s.urlIntel ?? "").isEmpty) {
                p.append("source.url (or both urlArm64 and urlIntel) is required for \(s.type.rawValue)")
            }
        case .sparkle:
            // No url: use the installed app's own SUFeedURL (HTTPS only, checked at run time).
            if e.isDiscovered && (s.url ?? "").isEmpty { p.append("discovered entries need their feed URL") }
        case .githubRelease:
            if !matches(s.repo ?? "", #"^[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}$"#) { p.append("source.repo must be owner/name") }
            if !isValidAssetPattern(s.assetPattern ?? "") { p.append("source.assetPattern must use letters, digits . _ - + and *") }
        case .unknown: break
        }
        return p
    }

    /// Catalog-level problems: per-entry problems prefixed with the entry id, plus duplicates.
    static func problems(_ catalog: AppCatalog) -> [String] {
        var result: [String] = []
        if catalog.catalogVersion.isEmpty || catalog.catalogVersion.count > 40 { result.append("catalogVersion must be 1-40 characters") }
        var ids = Set<String>(), bundles = Set<String>()
        for entry in catalog.entries {
            for problem in problems(entry) { result.append(entry.id + ": " + problem) }
            if !ids.insert(entry.id).inserted { result.append(entry.id + ": duplicate id") }
            if !bundles.insert(entry.bundleID.lowercased()).inserted { result.append(entry.id + ": duplicate bundleID " + entry.bundleID) }
        }
        return result
    }
}

// MARK: - Refusal rules

enum AppPatchRefusal: Error, Equatable, LocalizedError {
    case catalogInvalid(String)
    case unverifiedEntry
    case discoveredNotEnabled
    case noSource
    case insecureURL
    case teamMismatch(expected: String, found: String)
    case bundleMismatch(expected: String, found: String)
    case notNewer(candidate: String, installed: String)
    case versionUnknown
    case osTooOld(required: String)
    case checksumMismatch
    case tooLarge
    case signatureInvalid(String)
    case edSignatureMissing
    case edSignatureInvalid
    case appStoreCopy
    case unsafeLocation(String)

    var errorDescription: String? {
        switch self {
        case .catalogInvalid(let why): return "Catalog refused: " + why
        case .unverifiedEntry: return "Catalog entry is not verified; report only until an administrator verifies its Team ID and source."
        case .discoveredNotEnabled: return "Discovered app; report only (apps.autoPatchDiscovered is off)."
        case .noSource: return "No download source in the catalog."
        case .insecureURL: return "Refused a non-HTTPS or credential-bearing URL."
        case let .teamMismatch(expected, found): return "Developer Team ID mismatch (expected \(expected), found \(found.isEmpty ? "none" : found)); refused."
        case let .bundleMismatch(expected, found): return "Bundle identifier mismatch (expected \(expected), found \(found.isEmpty ? "none" : found)); refused."
        case let .notNewer(candidate, installed): return "Download \(candidate) is not newer than installed \(installed); PUSH never downgrades."
        case .versionUnknown: return "Version could not be determined; refused rather than risk a downgrade."
        case .osTooOld(let required): return "Requires macOS \(required) or later."
        case .checksumMismatch: return "SHA-256 checksum mismatch; refused."
        case .tooLarge: return "Download exceeded the size limit."
        case .signatureInvalid(let why): return "Signature check failed: " + why
        case .edSignatureMissing: return "The app publishes a Sparkle EdDSA key but the update has no EdDSA signature; refused."
        case .edSignatureInvalid: return "Sparkle EdDSA signature did not verify; refused."
        case .appStoreCopy: return "App Store copy; updates stay with the App Store."
        case .unsafeLocation(let why): return "Unsafe app location: " + why
        }
    }
}

enum AppPatchGate {
    /// https only, a host, no embedded user/password.
    static func isSecureURL(_ text: String) -> Bool {
        guard text.count <= 2048, let components = URLComponents(string: text),
              components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return false }
        return !text.unicodeScalars.contains { $0.value < 33 || $0.value == 127 }
    }

    /// Exact, case-sensitive match of two well-formed Team IDs.
    static func teamIDsMatch(expected: String, found: String?) -> Bool {
        guard let found, AppCatalogValidator.isValidTeamID(expected), AppCatalogValidator.isValidTeamID(found) else { return false }
        return expected == found
    }

    /// Before any network or download work.
    static func eligibility(_ entry: AppCatalogEntry, autoPatchDiscovered: Bool) -> AppPatchRefusal? {
        if !AppCatalogValidator.problems(entry).isEmpty { return .catalogInvalid(entry.id) }
        if entry.isDiscovered { if !autoPatchDiscovered { return .discoveredNotEnabled } }
        else if !entry.verified { return .unverifiedEntry }
        if entry.source.type == .unknown { return .noSource }
        return nil
    }

    /// Before installing a downloaded, extracted app. Every check must pass.
    static func preInstall(expectedTeam: String, installedTeam: String?, candidateTeam: String?,
                           expectedBundle: String, candidateBundle: String?,
                           installed: AppBundleVersion, candidate: AppBundleVersion,
                           candidateMinimumOS: String?, currentOS: String) -> AppPatchRefusal? {
        guard candidateBundle == expectedBundle else { return .bundleMismatch(expected: expectedBundle, found: candidateBundle ?? "") }
        guard teamIDsMatch(expected: expectedTeam, found: candidateTeam) else { return .teamMismatch(expected: expectedTeam, found: candidateTeam ?? "") }
        // The installed copy must come from the same developer too, otherwise the
        // catalog would be replacing an app it does not describe.
        guard teamIDsMatch(expected: expectedTeam, found: installedTeam) else { return .teamMismatch(expected: expectedTeam, found: installedTeam ?? "") }
        guard let order = AppBundleVersion.compare(candidate, installed) else { return .versionUnknown }
        guard order > 0 else { return .notNewer(candidate: candidate.display, installed: installed.display) }
        if let minimum = candidateMinimumOS.flatMap({ AppVersion($0) }), let current = AppVersion(currentOS), current < minimum {
            return .osTooOld(required: minimum.raw)
        }
        return nil
    }

    /// Sparkle EdDSA rule: a published key makes a valid signature mandatory.
    static func edDSA(publicKey: String?, signature: String?, verify: (Data, Data) -> Bool) -> AppPatchRefusal? {
        guard let publicKey, !publicKey.isEmpty else { return nil }
        guard let keyData = Data(base64Encoded: publicKey), keyData.count == 32 else { return .edSignatureInvalid }
        guard let signature, let sigData = Data(base64Encoded: signature), sigData.count == 64 else { return .edSignatureMissing }
        return verify(keyData, sigData) ? nil : .edSignatureInvalid
    }

    static func verifyEd25519(publicKey: Data, signature: Data, file: URL) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return key.isValidSignature(signature, for: data)
    }
}

// MARK: - Signature tool output

enum AppSignatureParsing {
    /// "TeamIdentifier=ABCDE12345" from `codesign -dv --verbose=4` (stderr). "not set" is nil.
    /// Exactly one such line is accepted: the earlier "Executable=" line prints a path
    /// built from the bundle's own CFBundleExecutable, which may contain a newline
    /// followed by a forged "TeamIdentifier=" line.
    static func teamID(fromCodesign output: String) -> String? {
        let lines = output.components(separatedBy: "\n").filter { $0.hasPrefix("TeamIdentifier=") }
        guard lines.count == 1 else { return nil }
        let value = String(lines[0].dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
        return AppCatalogValidator.isValidTeamID(value) ? value : nil
    }

    /// The leaf certificate of `pkgutil --check-signature` must be a Developer ID
    /// Installer certificate issued by Apple; returns its Team ID.
    static func installerTeamID(fromPkgutil output: String) -> String? {
        let lines = output.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.contains(where: { $0.hasPrefix("Status: signed by a developer certificate issued by Apple") }) else { return nil }
        guard let leaf = lines.first(where: { $0.hasPrefix("1. ") }), leaf.hasPrefix("1. Developer ID Installer: "),
              leaf.hasSuffix(")"), let open = leaf.lastIndex(of: "(") else { return nil }
        let team = String(leaf[leaf.index(after: open)..<leaf.index(before: leaf.endIndex)])
        return AppCatalogValidator.isValidTeamID(team) ? team : nil
    }
}

// MARK: - Sparkle appcast

struct SparkleItem: Equatable {
    var title = ""
    var url = ""
    var version: String?            // sparkle:version (CFBundleVersion)
    var shortVersion: String?       // sparkle:shortVersionString
    var length: Int64?
    var edSignature: String?
    var minimumSystemVersion: String?
    var channel: String?
    var os: String?

    var bundleVersion: AppBundleVersion { .init(short: shortVersion, build: version) }
}

enum SparkleAppcast {
    static func parse(_ data: Data) throws -> [SparkleItem] {
        guard data.count <= 4_194_304 else { throw AppPatchRefusal.tooLarge }
        let delegate = SparkleParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse(), delegate.failure == nil else {
            throw AppPatchRefusal.catalogInvalid("Appcast is not valid XML.")
        }
        return delegate.items
    }

    /// Newest release-channel macOS item this Mac can run, with an HTTPS enclosure.
    static func best(_ items: [SparkleItem], osVersion: String) -> SparkleItem? {
        let current = AppVersion(osVersion)
        var best: SparkleItem?
        for item in items {
            guard item.channel == nil || item.channel == "" || item.channel == "release",
                  item.os == nil || item.os == "macos" || item.os == "",
                  AppPatchGate.isSecureURL(item.url) else { continue }
            if let minimum = item.minimumSystemVersion.flatMap({ AppVersion($0) }) {
                guard let current, !(current < minimum) else { continue }
            }
            // Items without a comparable version are ignored.
            guard AppBundleVersion.compare(item.bundleVersion, item.bundleVersion) != nil else { continue }
            guard let best0 = best else { best = item; continue }
            if let order = AppBundleVersion.compare(item.bundleVersion, best0.bundleVersion), order > 0 { best = item }
        }
        return best
    }
}

private final class SparkleParserDelegate: NSObject, XMLParserDelegate {
    var items: [SparkleItem] = []
    var failure: Error?
    private var current: SparkleItem?
    private var deltaDepth = 0
    private var text = ""
    private var elementCount = 0

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        elementCount += 1
        if elementCount > 100_000 { failure = AppPatchRefusal.tooLarge; parser.abortParsing(); return }
        text = ""
        switch elementName {
        case "item": current = SparkleItem()
        case "sparkle:deltas": deltaDepth += 1
        case "enclosure":
            // Deltas need Sparkle's own patcher; only full enclosures are considered.
            guard deltaDepth == 0, current != nil else { return }
            current?.url = attributes["url"] ?? ""
            if let v = attributes["sparkle:version"] { current?.version = v }
            if let v = attributes["sparkle:shortVersionString"] { current?.shortVersion = v }
            if let v = attributes["length"] { current?.length = Int64(v) }
            if let v = attributes["sparkle:edSignature"] { current?.edSignature = v }
            if let v = attributes["sparkle:os"] { current?.os = v.lowercased() }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if text.count < 4096 { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "item": if let item = current { items.append(item) }; current = nil
        case "sparkle:deltas": deltaDepth = max(0, deltaDepth - 1)
        case "title": if deltaDepth == 0 { current?.title = value }
        case "sparkle:version": if deltaDepth == 0, current != nil { current?.version = value }
        case "sparkle:shortVersionString": if deltaDepth == 0, current != nil { current?.shortVersion = value }
        case "sparkle:minimumSystemVersion": current?.minimumSystemVersion = value
        case "sparkle:channel": current?.channel = value
        default: break
        }
        text = ""
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { failure = parseError }
}

// MARK: - GitHub latest release

struct GitHubReleaseAsset: Equatable { var version: String; var url: String; var size: Int64? }

enum GitHubRelease {
    static func globMatch(_ name: String, _ pattern: String) -> Bool {
        let parts = pattern.components(separatedBy: "*")
        guard parts.count > 1 else { return name == pattern }
        var rest = Substring(name)
        guard rest.hasPrefix(parts[0]) else { return false }
        rest = rest.dropFirst(parts[0].count)
        for (index, part) in parts.enumerated().dropFirst() {
            if index == parts.count - 1 { return part.isEmpty || rest.hasSuffix(part) }
            guard !part.isEmpty else { continue }
            guard let range = rest.range(of: part) else { return false }
            rest = rest[range.upperBound...]
        }
        return true
    }

    /// Parses `GET /repos/{owner}/{repo}/releases/latest`. Drafts and pre-releases are refused.
    static func parse(_ data: Data, assetPattern: String) -> GitHubReleaseAsset? {
        guard data.count <= 4_194_304, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["draft"] as? Bool != true, json["prerelease"] as? Bool != true,
              var tag = json["tag_name"] as? String, let assets = json["assets"] as? [[String: Any]] else { return nil }
        if tag.hasPrefix("v") || tag.hasPrefix("V") { tag = String(tag.dropFirst()) }
        guard AppVersion(tag) != nil else { return nil }
        let matches = assets.filter { globMatch($0["name"] as? String ?? "", assetPattern) }
        guard matches.count == 1, let url = matches[0]["browser_download_url"] as? String, AppPatchGate.isSecureURL(url) else { return nil }
        return .init(version: tag, url: url, size: (matches[0]["size"] as? NSNumber)?.int64Value)
    }
}

// MARK: - Installer package PackageInfo

enum PackageInfoParsing {
    /// Reads <bundle id="..." CFBundleShortVersionString="..." CFBundleVersion="..."/>
    /// from a component's PackageInfo for the given bundle identifier.
    static func bundleVersion(_ data: Data, bundleID: String) -> AppBundleVersion? {
        guard data.count <= 4_194_304 else { return nil }
        let delegate = PackageInfoDelegate(bundleID: bundleID)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        _ = parser.parse()
        return delegate.found
    }
}

private final class PackageInfoDelegate: NSObject, XMLParserDelegate {
    let bundleID: String
    var found: AppBundleVersion?
    init(bundleID: String) { self.bundleID = bundleID }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        guard found == nil, elementName == "bundle", attributes["id"] == bundleID else { return }
        found = .init(short: attributes["CFBundleShortVersionString"], build: attributes["CFBundleVersion"])
    }
}

// MARK: - Discovery

enum AppDiscoveryPolicy {
    static func discoveredID(bundleID: String) -> String {
        var id = ""
        for scalar in bundleID.lowercased().unicodeScalars {
            let ok = (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57)
            id.unicodeScalars.append(ok ? scalar : "-")
        }
        while id.contains("--") { id = id.replacingOccurrences(of: "--", with: "-") }
        id = id.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return String(("disc-" + id).prefix(64))
    }

    /// A proposed, report-only entry for an installed Sparkle app outside the catalog.
    /// nil unless the feed is HTTPS and the installed copy has a valid Team ID.
    static func proposal(name: String, bundleID: String, path: String, teamID: String?, feedURL: String?,
                         publicEDKey: String?, executable: String?, minimumOS: String?) -> AppCatalogEntry? {
        guard let teamID, AppCatalogValidator.isValidTeamID(teamID), let feedURL, AppPatchGate.isSecureURL(feedURL),
              AppCatalogValidator.isValidBundleID(bundleID), AppCatalogValidator.isValidInstallPath(path) else { return nil }
        let key = publicEDKey.flatMap { (Data(base64Encoded: $0)?.count ?? 0) == 32 ? $0 : nil }
        let process = executable.flatMap { AppCatalogValidator.isValidProcessName($0) ? $0 : nil }
        let entry = AppCatalogEntry(id: discoveredID(bundleID: bundleID), name: String(name.prefix(80)), bundleID: bundleID,
                                    installPath: path, teamID: teamID, verified: false,
                                    source: .init(type: .sparkle, url: feedURL), packageType: .zip,
                                    blockingProcesses: process.map { [$0] } ?? [],
                                    minimumOS: minimumOS.flatMap { AppVersion($0) != nil ? $0 : nil } ?? "10.13",
                                    sha256: nil, maxDownloadMB: nil, sparklePublicEDKey: key,
                                    notes: "Discovered from the installed app's Sparkle feed.", origin: .discovered)
        return AppCatalogValidator.problems(entry).isEmpty ? entry : nil
    }

    /// Sparkle downloads say what they are by extension; anything else is refused.
    static func packageType(forDownload url: String) -> AppPackageType? {
        let path = (URLComponents(string: url)?.path ?? "").lowercased()
        if path.hasSuffix(".zip") { return .zip }
        if path.hasSuffix(".dmg") { return .dmg }
        if path.hasSuffix(".pkg") { return .pkg }
        return nil
    }
}

// MARK: - Report (read by push-ui "My apps" and future Remediate work)

enum AppPatchStatus: String, Codable, CaseIterable {
    case upToDate = "up-to-date"
    case updateReady = "update-ready"
    case updating = "updating"
    case failed = "failed"
    case skippedUnverified = "skipped-unverified"
    case reportOnly = "report-only"
    case skipped = "skipped"
    case notInstalled = "not-installed"
    /// The source only offers a "latest download" and no version: PUSH cannot tell
    /// whether the app is current until it downloads and inspects the file.
    case latestUnknown = "latest-unknown"

    var title: String {
        switch self {
        case .upToDate: return "Up to date"
        case .updateReady: return "Update ready"
        case .updating: return "Updating"
        case .failed: return "Failed"
        case .skippedUnverified: return "Skipped (unverified)"
        case .reportOnly: return "Report only"
        case .skipped: return "Skipped"
        case .notInstalled: return "Not installed"
        case .latestUnknown: return "Can't tell yet"
        }
    }
    /// Statuses that need IT or user attention.
    var needsAttention: Bool { self == .updateReady || self == .failed }
}

struct AppPatchReportItem: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var bundleID: String
    var origin: AppEntryOrigin
    var installedVersion: String?
    var latestVersion: String?
    var status: AppPatchStatus
    var lastAttempt: Date?
    var lastSuccess: Date?
    var error: String?
    var detail: String?
    var teamID: String?
}

struct AppPatchReport: Codable, Equatable {
    static let defaultPath = "/Library/Management/PUSH/apps-report.json"
    var schemaVersion = 1
    var generatedAt: Date
    var catalogVersion: String
    var apps: [AppPatchReportItem]

    /// Installed apps only, sorted for display: attention first, then by name.
    var installed: [AppPatchReportItem] {
        apps.filter { $0.status != .notInstalled }.sorted {
            if $0.status.needsAttention != $1.status.needsAttention { return $0.status.needsAttention }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
    var counts: [AppPatchStatus: Int] {
        var result: [AppPatchStatus: Int] = [:]
        for item in apps { result[item.status, default: 0] += 1 }
        return result
    }

    static var encoder: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }
    static var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    /// For the UI: reads the report written by push-cli. nil when absent or unreadable.
    static func load(path: String = defaultPath) -> AppPatchReport? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              ((attributes[.size] as? NSNumber)?.intValue ?? Int.max) <= 4_194_304,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return try? decoder.decode(AppPatchReport.self, from: data)
    }
}
