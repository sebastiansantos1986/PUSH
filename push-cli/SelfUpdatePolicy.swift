// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: SelfUpdatePolicy.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// SelfUpdatePolicy.swift — pure checks for the opt-in self-update.
//
// A self-update installs a package as root, so every step fails closed:
//   1. selfUpdate.enabled must be true (default false: MDM delivers updates),
//      update.teamID must be a 10-character Developer ID Team ID and
//      update.selfUpdateURL must be HTTPS.
//   2. The release must offer PUSH-Client-<version>.pkg and SHA256SUMS.txt.
//   3. The package's SHA-256 must match the release manifest (SHA256SUMS.txt).
//   4. `pkgutil --check-signature` must show a Developer ID Installer
//      certificate for the configured Team ID chained to Apple Root CA.
//   5. `spctl --assess --type install` must accept it as Notarized Developer ID
//      from the same Team ID.
//   6. The package's own metadata (pkgutil --expand → Distribution and
//      PackageInfo) must name exactly one component, com.push.pkg, whose
//      version equals the release tag and is newer than the installed version.
// Nothing from the download is executed except Installer.app installing the
// verified package. Foundation only, so these checks run in tests anywhere.

import Foundation

enum SelfUpdatePolicy {
    static let checksumAssetName = "SHA256SUMS.txt"
    static let maximumPackageBytes = 300 * 1_048_576
    static let maximumManifestBytes = 65_536

    static func isValidTeamID(_ teamID: String) -> Bool {
        teamID.count == 10 && teamID.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.uppercaseLetters.contains($0) || CharacterSet.decimalDigits.contains($0)) }
    }

    static func isHTTPS(_ text: String) -> Bool {
        guard let components = URLComponents(string: text), components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil else { return false }
        return true
    }

    /// Empty means self-update may run. Any entry disables it.
    static func settingsProblems(enabled: Bool, teamID: String, releaseURL: String) -> [String] {
        var problems: [String] = []
        if !enabled { problems.append("Self-update is disabled (selfUpdate.enabled is false). Deliver PUSH updates with MDM.") }
        if !isValidTeamID(teamID) { problems.append("update.teamID must be the 10-character Developer ID Team ID that signs PUSH packages; self-update stays disabled without it.") }
        if !isHTTPS(releaseURL) { problems.append("update.selfUpdateURL must be an https:// release API URL.") }
        return problems
    }

    static func packageName(version: String) -> String { "PUSH-Client-\(version).pkg" }

    struct Release: Equatable {
        let version: String
        let packageName: String
        let packageURL: String
        let checksumsURL: String
    }

    /// GitHub-style release JSON: tag_name and assets[{name, browser_download_url}].
    static func parseRelease(_ data: Data) -> Release? {
        guard data.count <= 1_048_576,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard numericVersion(version) != nil else { return nil }
        let assets = (json["assets"] as? [[String: Any]]) ?? []
        func url(named name: String) -> String? {
            let matches = assets.filter { $0["name"] as? String == name }
            guard matches.count == 1, let link = matches[0]["browser_download_url"] as? String, isHTTPS(link) else { return nil }
            return link
        }
        let pkg = packageName(version: version)
        guard let packageURL = url(named: pkg), let checksumsURL = url(named: checksumAssetName) else { return nil }
        return .init(version: version, packageName: pkg, packageURL: packageURL, checksumsURL: checksumsURL)
    }

    /// "<64 hex>  <name>" or "<64 hex> *<name>". Exactly one entry must match.
    static func expectedSHA256(in manifest: String, fileName: String) -> String? {
        var found: [String] = []
        for line in manifest.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.count > 66 else { continue }
            let hash = String(trimmed.prefix(64))
            var name = String(trimmed.dropFirst(64)).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }
            guard name == fileName else { continue }
            guard hash.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) }) else { return nil }
            found.append(hash.lowercased())
        }
        return found.count == 1 ? found[0] : nil
    }

    /// Constant-time comparison of two hex digests.
    static func digestsMatch(_ expected: String, _ actual: String) -> Bool {
        let a = Array(expected.lowercased().utf8), b = Array(actual.lowercased().utf8)
        guard a.count == 64, b.count == 64 else { return false }
        var difference: UInt8 = 0
        for index in 0..<64 { difference |= a[index] ^ b[index] }
        return difference == 0
    }

    static func numericVersion(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.count <= 6 && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        return parts.compactMap { Int($0) }
    }

    /// Strictly newer. Unparseable versions are never newer (no downgrade or guess).
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let a = numericVersion(candidate), let b = numericVersion(current) else { return false }
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : 0, right = index < b.count ? b[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    static func isSameVersion(_ a: String, _ b: String) -> Bool {
        numericVersion(a) != nil && numericVersion(b) != nil && !isNewer(a, than: b) && !isNewer(b, than: a)
    }

    /// The expected leaf certificate common name ends with "(TEAMID)".
    static func installerIdentityMatches(_ commonName: String, teamID: String) -> Bool {
        commonName.hasPrefix("Developer ID Installer: ") && commonName.hasSuffix("(\(teamID))") && isValidTeamID(teamID)
    }

    /// `pkgutil --check-signature <pkg>` output. Returns nil when acceptable,
    /// otherwise the reason to refuse.
    static func pkgutilRefusal(output: String, status: Int32, teamID: String) -> String? {
        guard status == 0 else { return "pkgutil reported an invalid or missing signature (exit \(status))" }
        let lines = output.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.contains("Status: signed by a developer certificate issued by Apple for distribution") else {
            return "the package is not signed with an Apple-issued Developer ID certificate"
        }
        var chain: [String] = []
        if let start = lines.firstIndex(of: "Certificate Chain:") {
            for line in lines[(start + 1)...] {
                guard let dot = line.firstIndex(of: "."), let number = Int(line[..<dot]), number == chain.count + 1 else { continue }
                chain.append(String(line[line.index(after: dot)...]).trimmingCharacters(in: .whitespaces))
            }
        }
        guard let leaf = chain.first, installerIdentityMatches(leaf, teamID: teamID) else {
            return "the package signer is not Developer ID Installer for Team ID \(teamID)"
        }
        guard chain.count >= 3, chain.contains("Developer ID Certification Authority"), chain.last == "Apple Root CA" else {
            return "the package certificate chain does not end at Apple Root CA through Developer ID Certification Authority"
        }
        return nil
    }

    static let packageIdentifier = "com.push.pkg"

    /// Attributes of the first `<tag …>` element, e.g. pkg-info or pkg-ref.
    static func elementAttributes(_ xml: String, tag: String) -> [[String: String]] {
        var result: [[String: String]] = []
        var search = xml[...]
        while let start = search.range(of: "<" + tag) {
            let after = search[start.upperBound...]
            guard let first = after.first, first == " " || first == "\n" || first == "\t" || first == ">" || first == "/",
                  let end = after.firstIndex(of: ">") else { search = after; continue }
            let body = String(after[..<end])
            var attributes: [String: String] = [:]
            if let regex = try? NSRegularExpression(pattern: #"([A-Za-z_][A-Za-z0-9_.:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')"#) {
                for match in regex.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
                    guard let name = Range(match.range(at: 1), in: body) else { continue }
                    let valueRange = Range(match.range(at: 2), in: body) ?? Range(match.range(at: 3), in: body)
                    attributes[String(body[name])] = valueRange.map { String(body[$0]) } ?? ""
                }
            }
            result.append(attributes)
            search = after[end...]
        }
        return result
    }

    /// Checks the expanded package's own identity. `componentPackageInfos` are the
    /// PackageInfo files of every component; `distribution` is nil for a flat
    /// component package. Returns nil when acceptable.
    static func packageIdentityRefusal(componentPackageInfos: [String], distribution: String?, releaseVersion: String,
                                       installedVersion: String, allowReinstall: Bool) -> String? {
        guard componentPackageInfos.count == 1 else { return "the package must contain exactly one component (found \(componentPackageInfos.count))" }
        guard let info = elementAttributes(componentPackageInfos[0], tag: "pkg-info").first,
              let identifier = info["identifier"], let version = info["version"] else { return "the package has no readable identifier and version" }
        guard identifier == packageIdentifier else { return "the package identifier is \(identifier), not \(packageIdentifier)" }
        guard isSameVersion(version, releaseVersion) else { return "the package version \(version) does not match the release \(releaseVersion)" }
        guard isNewer(version, than: installedVersion) || (allowReinstall && isSameVersion(version, installedVersion)) else {
            return "the package version \(version) is not newer than the installed \(installedVersion)"
        }
        if let distribution {
            let refs = elementAttributes(distribution, tag: "pkg-ref")
            guard !refs.isEmpty, refs.allSatisfy({ $0["id"] == packageIdentifier }) else { return "the distribution references packages other than \(packageIdentifier)" }
            guard refs.allSatisfy({ $0["version"].map { isSameVersion($0, releaseVersion) } ?? true }) else { return "the distribution version does not match the release" }
        }
        return nil
    }

    /// `spctl --assess --type install --verbose=2 <pkg>` output (stdout+stderr).
    static func spctlRefusal(output: String, status: Int32, teamID: String) -> String? {
        guard status == 0 else { return "Gatekeeper rejected the package (exit \(status))" }
        let lines = output.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.contains(where: { $0.hasSuffix(": accepted") }) else { return "Gatekeeper did not accept the package" }
        guard lines.contains("source=Notarized Developer ID") else { return "the package is not notarized by Apple" }
        guard let origin = lines.first(where: { $0.hasPrefix("origin=") }).map({ String($0.dropFirst("origin=".count)) }),
              installerIdentityMatches(origin, teamID: teamID) else { return "Gatekeeper reports a different package origin than Team ID \(teamID)" }
        return nil
    }
}
