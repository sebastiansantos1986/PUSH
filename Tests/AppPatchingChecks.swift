// PUSH - Proactive Update Scheduling Helper
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// App-patching regressions: versions, catalog parsing/validation, Team ID matching,
// Sparkle appcast parsing, EdDSA, discovery and refusal paths. Fixtures only (fake
// Acme data). No app is downloaded, installed, quit or modified; the only network
// calls these paths could make are refused before they start.

import Foundation
import CryptoKit

func runAppPatchingChecks(fixtures: URL, scratch: URL, _ check: (Bool, String) -> Void) {
    // MARK: Versions
    func newer(_ a: String, _ b: String) -> Bool { AppVersion.compare(AppVersion(a)!, AppVersion(b)!) > 0 }
    check(newer("1.10", "1.9") && newer("142.0.7444.10", "142.0.7444.9"), "versions compare numerically, not as text")
    check(AppVersion("1.0")! == AppVersion("1.0.0")! && !newer("1.0.0", "1"), "trailing zeros are equal")
    check(newer("2.0", "2.0b3") && newer("2.0rc1", "2.0b9") && newer("2.0b2", "2.0a5"), "pre-releases sort before the release")
    check(newer("2.0.1", "2.0rc1") && newer("4.45.64", "4.45.6"), "release components beat pre-release text")
    check(AppVersion("1.2 (345)")! == AppVersion("1.2")!, "build suffix in parentheses is ignored")
    for bad in ["", "beta", "1.2;rm -rf", "１.２", String(repeating: "9", count: 30), "v1.2", "1..2/3"] {
        check(AppVersion(bad) == nil, "malformed version rejected: " + bad)
    }
    let installed = AppBundleVersion(short: "4.41.97", build: "441097")
    check(AppBundleVersion.isUpgrade(.init(short: "4.42.0", build: "100"), over: installed), "short version decides first")
    check(AppBundleVersion.isUpgrade(.init(short: "4.41.97", build: "441098"), over: installed), "build breaks a tie")
    check(!AppBundleVersion.isUpgrade(.init(short: "4.41.97", build: "441097"), over: installed), "same version is not an upgrade")
    check(!AppBundleVersion.isUpgrade(.init(short: "4.40.0", build: "999999"), over: installed), "never downgrade even with a larger build")
    check(AppBundleVersion.compare(.init(short: "garbage!", build: nil), installed) == nil, "unknown version cannot be compared")
    check(!AppBundleVersion.isUpgrade(.init(short: nil, build: nil), over: installed), "missing version is never an upgrade")

    // MARK: Catalog parsing and validation
    func entryJSON(_ id: String, team: String = "ACME123456", url: String = "https://downloads.acme.example/widget/latest",
                   path: String = "/Applications/Acme Widget.app", bundle: String = "com.acme.widget", verified: Bool = true,
                   type: String = "latestRedirect", extra: String = "") -> String {
        """
        {"id":"\(id)","name":"Acme Widget","bundleID":"\(bundle)","installPath":"\(path)","teamID":"\(team)","verified":\(verified),
         "source":{"type":"\(type)","url":"\(url)"},"packageType":"dmg","blockingProcesses":["Acme Widget"],"minimumOS":"13.0"\(extra)}
        """
    }
    func catalogJSON(_ entries: [String], schema: Int = 1) -> Data {
        Data("{\"schemaVersion\":\(schema),\"catalogVersion\":\"2026.12.0-test\",\"entries\":[\(entries.joined(separator: ","))]}".utf8)
    }
    let good = try? AppCatalog.decode(catalogJSON([entryJSON("acme-widget")]))
    check(good?.entries.first?.source.type == .latestRedirect && good.map({ AppCatalogValidator.problems($0) })?.isEmpty == true, "valid catalog parses and validates")
    check((try? AppCatalog.decode(catalogJSON([entryJSON("acme-widget")], schema: 2))) == nil, "unknown schemaVersion is refused")
    check((try? AppCatalog.decode(Data("{\"schemaVersion\":1".utf8))) == nil, "truncated catalog is refused")
    check((try? AppCatalog.decode(catalogJSON([entryJSON("acme-widget", type: "ftp")]))) == nil, "unknown source type is refused")
    let invalid: [(String, String)] = [
        (entryJSON("acme-widget", url: "http://downloads.acme.example/widget.dmg"), "http download URL"),
        (entryJSON("acme-widget", url: "https://user:pw@downloads.acme.example/widget.dmg"), "URL with credentials"),
        (entryJSON("acme-widget", team: "acme123456"), "lower-case Team ID"),
        (entryJSON("acme-widget", team: "ACME12"), "short Team ID"),
        (entryJSON("acme-widget", path: "/Users/Shared/Acme Widget.app"), "install path outside /Applications"),
        (entryJSON("acme-widget", path: "/Applications/../private/Acme.app"), "path traversal"),
        (entryJSON("Acme_Widget"), "id with capitals"),
        (entryJSON("acme-widget", bundle: "com.acme widget"), "bundle id with a space"),
        (entryJSON("acme-widget", extra: ",\"sha256\":\"XYZ\""), "malformed checksum"),
        (entryJSON("acme-widget", type: "githubRelease"), "GitHub source without repo"),
    ]
    for (json, label) in invalid {
        let catalog = try? AppCatalog.decode(catalogJSON([json]))
        check(catalog.map { !AppCatalogValidator.problems($0).isEmpty } ?? false, "catalog validation rejects " + label)
    }
    if let duplicate = try? AppCatalog.decode(catalogJSON([entryJSON("acme-widget"), entryJSON("acme-widget")])) {
        check(AppCatalogValidator.problems(duplicate).contains { $0.contains("duplicate") }, "duplicate ids are reported")
    } else { check(false, "duplicate fixture decodes") }

    // Built-in + local overlay loading, with an injected trust check (fixtures are not root-owned).
    let folder = scratch.appendingPathComponent("catalogs")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let builtIn = folder.appendingPathComponent("builtin.json"), local = folder.appendingPathComponent("local.json")
    try? catalogJSON([entryJSON("acme-widget"), entryJSON("acme-bad", url: "http://downloads.acme.example/x.dmg", bundle: "com.acme.bad")]).write(to: builtIn)
    try? catalogJSON([entryJSON("acme-widget-local", team: "ACME654321")]).write(to: local)
    let loaded = AppCatalogStore.load(builtIn: builtIn.path, local: local.path, trust: { _ in true })
    check(loaded.entries.map(\.id) == ["acme-widget-local"] && loaded.entries[0].teamID == "ACME654321", "local entry replaces built-in entry with the same bundle id")
    check(loaded.problems.contains { $0.contains("acme-bad") } && !loaded.entries.contains { $0.id == "acme-bad" }, "invalid entry is dropped and named")
    check(loaded.version == "2026.12.0-test+local 2026.12.0-test", "catalog version names both files")
    let untrusted = AppCatalogStore.load(builtIn: builtIn.path, local: local.path, trust: { _ in false })
    check(untrusted.entries.isEmpty && untrusted.problems.count == 2, "catalog files that are not root-owned are refused")
    try? Data("{\"schemaVersion\":1,\"catalogVersion\":\"x\",\"entries\":[\(entryJSON("acme-widget", extra: ",\"origin\":\"discovered\""))]}".utf8).write(to: local)
    let relabelled = AppCatalogStore.load(builtIn: builtIn.path, local: local.path, trust: { _ in true }).entries
    check(!relabelled.isEmpty && relabelled.allSatisfy { $0.origin == .catalog }, "a catalog file cannot mark its entries as discovered")

    // The shipped catalog.
    if let data = try? Data(contentsOf: URL(fileURLWithPath: "Packaging/resources/app-catalog.json")),
       let shipped = try? AppCatalog.decode(data) {
        check(AppCatalogValidator.problems(shipped).isEmpty, "shipped catalog has no validation problems")
        check(shipped.entries.count >= 50, "shipped catalog covers at least 50 apps")
        check(shipped.entries.allSatisfy { $0.origin == nil || $0.origin == .catalog }, "shipped catalog has no discovered entries")
        check(shipped.entries.filter { $0.source.type != .unknown }.allSatisfy { e in
            [e.source.url, e.source.urlArm64, e.source.urlIntel, e.source.versionFeed].compactMap { $0 }.allSatisfy(AppPatchGate.isSecureURL)
        }, "every shipped source is HTTPS")
    } else { check(false, "shipped catalog decodes") }

    // MARK: Team IDs and signature tool output
    check(AppPatchGate.teamIDsMatch(expected: "ACME123456", found: "ACME123456"), "identical Team IDs match")
    check(!AppPatchGate.teamIDsMatch(expected: "ACME123456", found: "ACME654321"), "different Team IDs never match")
    check(!AppPatchGate.teamIDsMatch(expected: "ACME123456", found: "acme123456"), "Team ID match is case-sensitive")
    check(!AppPatchGate.teamIDsMatch(expected: "ACME123456", found: nil) && !AppPatchGate.teamIDsMatch(expected: "", found: ""), "missing Team ID never matches")
    let codesign = "Executable=/Applications/Acme Widget.app/Contents/MacOS/Acme Widget\nIdentifier=com.acme.widget\nAuthority=Developer ID Application: Acme Corp (ACME123456)\nTeamIdentifier=ACME123456\nSealed Resources version=2\n"
    check(AppSignatureParsing.teamID(fromCodesign: codesign) == "ACME123456", "Team ID read from codesign output")
    check(AppSignatureParsing.teamID(fromCodesign: "Identifier=com.acme.widget\nTeamIdentifier=not set\n") == nil, "ad-hoc signature has no Team ID")
    let forged = "Executable=/tmp/x.app/Contents/MacOS/x\nTeamIdentifier=ACME123456\nIdentifier=com.evil\nTeamIdentifier=EVIL000000\n"
    check(AppSignatureParsing.teamID(fromCodesign: forged) == nil, "a Team ID line forged through the executable name is refused")
    let pkgutil = """
    Package "AcmeWidget.pkg":
       Status: signed by a developer certificate issued by Apple for distribution
       Notarization: trusted by the Apple notary service
       Certificate Chain:
        1. Developer ID Installer: Acme Corp (ACME123456)
           Expires: 2031-01-01 00:00:00 +0000
        2. Developer ID Certification Authority
        3. Apple Root CA
    """
    check(AppSignatureParsing.installerTeamID(fromPkgutil: pkgutil) == "ACME123456", "installer Team ID read from pkgutil output")
    check(AppSignatureParsing.installerTeamID(fromPkgutil: pkgutil.replacingOccurrences(of: "Developer ID Installer", with: "Developer ID Application")) == nil, "a non-installer leaf certificate is refused")
    check(AppSignatureParsing.installerTeamID(fromPkgutil: pkgutil.replacingOccurrences(of: "signed by a developer certificate issued by Apple for distribution", with: "signed by untrusted certificate")) == nil, "untrusted package signature is refused")

    // MARK: Sparkle appcast
    if let data = try? Data(contentsOf: fixtures.appendingPathComponent("sparkle-appcast.xml")), let items = try? SparkleAppcast.parse(data) {
        check(items.count == 6, "appcast items parse")
        check(items[0].shortVersion == "2.4.0" && items[0].version == "240" && items[0].length == 1_048_576 && items[0].edSignature != nil, "element-style versions and EdDSA attribute parse")
        check(items[1].url.hasSuffix("2.5.0.dmg") && items[1].version == "250", "delta enclosures do not replace the full download")
        check(items[2].channel == "beta" && items[4].os == "windows", "channel and OS are recorded")
        let best = SparkleAppcast.best(items, osVersion: "15.1")
        check(best?.shortVersion == "2.5.0", "best release skips beta, HTTP, other-OS and too-new items")
        check(SparkleAppcast.best(items, osVersion: "13.6")?.shortVersion == "2.4.0", "minimumSystemVersion is respected")
        check(SparkleAppcast.best(items, osVersion: "12.0") == nil, "no item for an older macOS")
    } else { check(false, "appcast fixture parses") }
    check((try? SparkleAppcast.parse(Data("<rss><channel><item>".utf8))) == nil, "malformed appcast is refused")
    let entity = "<?xml version=\"1.0\"?><!DOCTYPE r [<!ENTITY x SYSTEM \"file:///etc/passwd\">]><rss><channel><item><title>&x;</title></item></channel></rss>"
    check(((try? SparkleAppcast.parse(Data(entity.utf8))) ?? []).allSatisfy { !$0.title.contains("root") }, "external entities are never resolved")
    check(AppDiscoveryPolicy.packageType(forDownload: "https://updates.acme.example/a/Widget.ZIP?x=1") == .zip
          && AppDiscoveryPolicy.packageType(forDownload: "https://updates.acme.example/a/Widget.tar.xz") == nil, "download type comes from the file extension only")

    // MARK: EdDSA (Sparkle)
    let key = Curve25519.Signing.PrivateKey()
    let archive = scratch.appendingPathComponent("AcmeWidget-2.5.0.zip")
    try? Data("fixture archive bytes".utf8).write(to: archive)
    let signature = (try? key.signature(for: Data("fixture archive bytes".utf8))) ?? Data()
    let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
    let verifier: (Data, Data) -> Bool = { k, s in AppPatchGate.verifyEd25519(publicKey: k, signature: s, file: archive) }
    check(AppPatchGate.edDSA(publicKey: publicKey, signature: signature.base64EncodedString(), verify: verifier) == nil, "valid EdDSA signature verifies")
    var tampered = signature; if !tampered.isEmpty { tampered[0] ^= 0xFF }
    check(AppPatchGate.edDSA(publicKey: publicKey, signature: tampered.base64EncodedString(), verify: verifier) == .edSignatureInvalid, "tampered EdDSA signature is refused")
    check(AppPatchGate.edDSA(publicKey: publicKey, signature: nil, verify: verifier) == .edSignatureMissing, "published key without signature is refused")
    check(AppPatchGate.edDSA(publicKey: nil, signature: nil, verify: verifier) == nil, "apps without a key rely on Team ID and Gatekeeper")
    let otherKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
    check(AppPatchGate.edDSA(publicKey: otherKey, signature: signature.base64EncodedString(), verify: verifier) == .edSignatureInvalid, "signature from another key is refused")

    // MARK: GitHub release and PackageInfo
    if let data = try? Data(contentsOf: fixtures.appendingPathComponent("github-release.json")) {
        let asset = GitHubRelease.parse(data, assetPattern: "AcmeNotes-*-universal.dmg")
        check(asset?.version == "1.8.2" && asset?.url.hasSuffix("universal.dmg") == true, "GitHub latest release asset is selected by pattern")
        check(GitHubRelease.parse(data, assetPattern: "AcmeNotes-*") == nil, "ambiguous asset pattern is refused")
        let pre = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"prerelease\": false", with: "\"prerelease\": true")
        check(GitHubRelease.parse(Data(pre.utf8), assetPattern: "AcmeNotes-*-universal.dmg") == nil, "pre-releases are refused")
    } else { check(false, "GitHub fixture loads") }
    check(GitHubRelease.globMatch("Widget-1.2-arm64.zip", "Widget-*-arm64.zip") && !GitHubRelease.globMatch("Widget-1.2-x64.zip", "Widget-*-arm64.zip"), "asset glob matching")
    if let data = try? Data(contentsOf: fixtures.appendingPathComponent("PackageInfo.xml")) {
        check(PackageInfoParsing.bundleVersion(data, bundleID: "com.acme.widget") == AppBundleVersion(short: "2.5.0", build: "250"), "package version read for the catalog bundle only")
        check(PackageInfoParsing.bundleVersion(data, bundleID: "com.acme.other") == nil, "package without the bundle has no version")
    } else { check(false, "PackageInfo fixture loads") }

    // MARK: Refusal paths
    guard let entry = good?.entries.first else { check(false, "refusal fixture entry"); return }
    check(AppPatchGate.eligibility(entry, autoPatchDiscovered: false) == nil, "verified entry with a source is eligible")
    var unverified = entry; unverified.verified = false
    check(AppPatchGate.eligibility(unverified, autoPatchDiscovered: true) == .unverifiedEntry, "unverified catalog entry is never patched")
    var noSource = entry; noSource.source = .init(type: .unknown)
    check(AppPatchGate.eligibility(noSource, autoPatchDiscovered: false) == .noSource, "entry without a source is report only")
    var insecure = entry; insecure.source.url = "http://downloads.acme.example/widget.dmg"
    check(AppPatchGate.eligibility(insecure, autoPatchDiscovered: false) == .catalogInvalid(entry.id), "entry with an http URL is refused")
    check(throwsRefusal(.insecureURL) { _ = try AppReleaseResolver.resolve(insecure, osVersion: "15.0", arm64: true) }, "resolver refuses http before any network use")
    var ownFeed = entry; ownFeed.source = .init(type: .sparkle)
    check(AppCatalogValidator.problems(ownFeed).isEmpty, "catalog Sparkle entry may use the installed app's own feed")
    check(throwsRefusal(.insecureURL) { _ = try AppReleaseResolver.resolve(ownFeed, osVersion: "15.0", arm64: true, installedFeed: "http://updates.acme.example/appcast.xml") }, "an installed app's http feed is refused before any network use")
    var discoveredNoFeed = ownFeed; discoveredNoFeed.origin = .discovered
    check(!AppCatalogValidator.problems(discoveredNoFeed).isEmpty, "discovered entries must carry their own feed URL")
    for url in ["http://a.example/x", "ftp://a.example/x", "https://", "https://u:p@a.example/x", "https://a.example/x y", "file:///etc/hosts"] {
        check(!AppPatchGate.isSecureURL(url), "insecure URL refused: " + url)
    }
    check(AppPatchGate.isSecureURL("https://downloads.acme.example/widget/latest?arch=arm64"), "plain https URL accepted")

    let old = AppBundleVersion(short: "2.4.0", build: "240"), new = AppBundleVersion(short: "2.5.0", build: "250")
    func gate(expected: String = "ACME123456", installedTeam: String? = "ACME123456", candidateTeam: String? = "ACME123456",
              bundle: String? = "com.acme.widget", installed: AppBundleVersion = old, candidate: AppBundleVersion = new,
              minimum: String? = "13.0", os: String = "15.1") -> AppPatchRefusal? {
        AppPatchGate.preInstall(expectedTeam: expected, installedTeam: installedTeam, candidateTeam: candidateTeam,
                                expectedBundle: "com.acme.widget", candidateBundle: bundle, installed: installed, candidate: candidate,
                                candidateMinimumOS: minimum, currentOS: os)
    }
    check(gate() == nil, "matching Team ID, bundle and newer version pass")
    check(gate(candidateTeam: "EVIL000000") == .teamMismatch(expected: "ACME123456", found: "EVIL000000"), "download signed by another team is refused")
    check(gate(candidateTeam: nil) == .teamMismatch(expected: "ACME123456", found: ""), "unsigned download is refused")
    check(gate(installedTeam: "OTHER00000") != nil, "installed copy from another team is not replaced")
    check(gate(bundle: "com.acme.widget.evil") == .bundleMismatch(expected: "com.acme.widget", found: "com.acme.widget.evil"), "different bundle id is refused")
    check(gate(installed: new, candidate: old) == .notNewer(candidate: old.display, installed: new.display), "downgrade is refused")
    check(gate(installed: new, candidate: new) == .notNewer(candidate: new.display, installed: new.display), "reinstalling the same version is refused")
    check(gate(candidate: .init(short: "latest", build: nil)) == .versionUnknown, "unknown candidate version is refused")
    check(gate(minimum: "16.0", os: "15.1") == .osTooOld(required: "16.0"), "app needing a newer macOS is refused")

    let fakeInstalled = InstalledAppInfo(url: scratch.appendingPathComponent("Acme Widget.app"), name: "Acme Widget", bundleID: "com.acme.widget",
                                         version: new, executable: "Acme Widget", sparkleFeed: nil, sparkleKey: nil, minimumOS: nil,
                                         owner: 0, group: 0, mode: 0o755, isAppStore: false)
    let limits = AppPatchLimits(maxBytes: 1_048_576, timeout: 60)
    check(throwsRefusal(.insecureURL) {
        _ = try AppPatchEngine.update(entry: entry, installed: fakeInstalled, installedTeam: "ACME123456",
                                      release: .init(url: "http://downloads.acme.example/w.dmg", version: nil, packageType: .dmg),
                                      limits: limits, osVersion: "15.1")
    }, "engine refuses an http download before creating work files")
    check(throwsRefusal(.notNewer(candidate: old.display, installed: new.display)) {
        _ = try AppPatchEngine.update(entry: entry, installed: fakeInstalled, installedTeam: "ACME123456",
                                      release: .init(url: "https://downloads.acme.example/w.dmg", version: old, packageType: .dmg),
                                      limits: limits, osVersion: "15.1")
    }, "engine refuses a known older release before downloading")
    check(throwsRefusal(.tooLarge) {
        _ = try AppPatchEngine.update(entry: entry, installed: fakeInstalled, installedTeam: "ACME123456",
                                      release: .init(url: "https://downloads.acme.example/w.dmg", version: .init(short: "9.0", build: nil), packageType: .dmg, length: 9_999_999),
                                      limits: limits, osVersion: "15.1")
    }, "engine refuses an advertised oversize download")
    let caps = AppPatchLimits.make(config: CLIAppsConfig(), entry: { var e = entry; e.maxDownloadMB = 300; return e }())
    check(caps.maxBytes == 300 * 1_048_576 && caps.timeout == 1800, "per-entry size cap is never raised above the configured limit")

    // MARK: Discovery
    let proposal = AppDiscoveryPolicy.proposal(name: "Acme Sketch", bundleID: "com.acme.Sketch", path: "/Applications/Acme Sketch.app",
                                               teamID: "ACME123456", feedURL: "https://updates.acme.example/sketch/appcast.xml",
                                               publicEDKey: publicKey, executable: "Acme Sketch", minimumOS: "13.0")
    check(proposal?.id == "disc-com-acme-sketch" && proposal?.isDiscovered == true && proposal?.verified == false, "discovered app becomes a proposed entry")
    check(proposal?.teamID == "ACME123456" && proposal?.sparklePublicEDKey == publicKey && proposal?.source.type == .sparkle, "proposal keeps the installed Team ID and EdDSA key")
    if let proposal {
        check(AppPatchGate.eligibility(proposal, autoPatchDiscovered: false) == .discoveredNotEnabled, "discovered apps are report only by default")
        check(AppPatchGate.eligibility(proposal, autoPatchDiscovered: true) == nil, "admin opt-in allows patching discovered apps")
    }
    check(AppDiscoveryPolicy.proposal(name: "Acme", bundleID: "com.acme.a", path: "/Applications/Acme.app", teamID: "ACME123456",
                                      feedURL: "http://updates.acme.example/appcast.xml", publicEDKey: nil, executable: nil, minimumOS: nil) == nil, "http Sparkle feed is never proposed")
    check(AppDiscoveryPolicy.proposal(name: "Acme", bundleID: "com.acme.a", path: "/Applications/Acme.app", teamID: nil,
                                      feedURL: "https://updates.acme.example/appcast.xml", publicEDKey: nil, executable: nil, minimumOS: nil) == nil, "unsigned app is never proposed")
    check(AppDiscoveryPolicy.proposal(name: "Acme", bundleID: "com.acme.a", path: "/Applications/Acme.app", teamID: "ACME123456",
                                      feedURL: "https://updates.acme.example/appcast.xml", publicEDKey: "bm90LWEta2V5", executable: "../x", minimumOS: nil)
          .map { $0.sparklePublicEDKey == nil && $0.blockingProcesses.isEmpty } == true, "malformed key and process names are dropped")

    // MARK: Report model and state compatibility
    let stamp = Date(timeIntervalSince1970: 1_800_000_000)
    let report = AppPatchReport(generatedAt: stamp, catalogVersion: "2026.12.0-test", apps: [
        .init(id: "acme-widget", name: "Acme Widget", bundleID: "com.acme.widget", origin: .catalog, installedVersion: "2.4.0", latestVersion: "2.5.0", status: .updateReady),
        .init(id: "acme-notes", name: "Acme Notes", bundleID: "com.acme.notes", origin: .catalog, installedVersion: "1.8.2", latestVersion: "1.8.2", status: .upToDate, lastSuccess: stamp),
        .init(id: "acme-gone", name: "Acme Gone", bundleID: "com.acme.gone", origin: .catalog, status: .notInstalled),
        .init(id: "disc-com-acme-sketch", name: "Acme Sketch", bundleID: "com.acme.Sketch", origin: .discovered, installedVersion: "3.0", status: .failed, error: "fixture"),
    ])
    let encoded = try? AppPatchReport.encoder.encode(report)
    let decoded = encoded.flatMap { try? AppPatchReport.decoder.decode(AppPatchReport.self, from: $0) }
    check(decoded == report, "report round-trips as JSON")
    check(encoded.map { String(decoding: $0, as: UTF8.self).contains("\"status\" : \"update-ready\"") } == true, "report uses stable status names")
    check(report.installed.map(\.id) == ["disc-com-acme-sketch", "acme-widget", "acme-notes"], "My apps lists installed apps, attention first")
    check(AppReportPrinter.summary(report.counts) == "1 up to date · 1 update ready · 1 failed", "human summary counts installed statuses")
    let reportFile = scratch.appendingPathComponent("apps-report.json")
    try? encoded?.write(to: reportFile)
    check(AppPatchReport.load(path: reportFile.path) == report && AppPatchReport.load(path: scratch.appendingPathComponent("absent.json").path) == nil, "UI loader reads the report and tolerates absence")
    let legacyState = Data("{\"apps\":{\"chrome\":{\"installed\":\"140.0\",\"target\":\"141.0\",\"result\":\"Up to date\"}},\"nextToast\":0}".utf8)
    check((try? JSONDecoder().decode(ManagedAppsState.self, from: legacyState))?.apps["chrome"]?.status == nil, "state files from earlier releases still decode")
    var record = ManagedAppRecord()
    AppPatchState.mark(&record, .skippedUnverified, "fixture")
    check(record.status == .skippedUnverified && record.result == "Skipped (unverified) — fixture", "record keeps a readable result")
}

private func throwsRefusal(_ expected: AppPatchRefusal, _ body: () throws -> Void) -> Bool {
    do { try body(); return false }
    catch let refusal as AppPatchRefusal { return refusal == expected }
    catch { return false }
}
