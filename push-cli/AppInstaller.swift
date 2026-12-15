// PUSH - Proactive Update Scheduling Helper
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// PUSH's own application installer (replaces Installomator). Order of work:
//   resolve release -> HTTPS download into a root-only folder -> size / SHA-256 /
//   Sparkle EdDSA checks -> unpack (dmg/zip/pkg) -> codesign + Gatekeeper + Team ID
//   + bundle ID + never-downgrade checks -> copy beside the app -> atomic swap ->
//   verify the installed copy -> delete the previous copy (or roll back).
// Only fixed system tools are run, never a shell or a vendor script.

import Foundation
import Darwin

// MARK: - Installed app inspection

struct InstalledAppInfo {
    let url: URL
    let name: String
    let bundleID: String
    let version: AppBundleVersion
    let executable: String?
    let sparkleFeed: String?
    let sparkleKey: String?
    let minimumOS: String?
    let owner: uid_t
    let group: gid_t
    let mode: mode_t
    let isAppStore: Bool
}

enum AppBundleInspector {
    /// nil when nothing is installed at the path. Links and non-folders are refused.
    static func read(_ url: URL) throws -> InstalledAppInfo? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw AppPatchRefusal.unsafeLocation("not a folder, or a link") }
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: plistURL.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              ((attributes[.size] as? NSNumber)?.intValue ?? Int.max) <= 1_048_576,
              let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String else {
            throw AppInstallError("Info.plist is missing or unreadable.")
        }
        let short = plist["CFBundleShortVersionString"] as? String
        let build = plist["CFBundleVersion"] as? String
        let name = (plist["CFBundleDisplayName"] as? String) ?? (plist["CFBundleName"] as? String) ?? url.deletingPathExtension().lastPathComponent
        return InstalledAppInfo(url: url, name: name, bundleID: bundleID, version: .init(short: short, build: build),
                                executable: plist["CFBundleExecutable"] as? String, sparkleFeed: plist["SUFeedURL"] as? String,
                                sparkleKey: plist["SUPublicEDKey"] as? String, minimumOS: plist["LSMinimumSystemVersion"] as? String,
                                owner: info.st_uid, group: info.st_gid, mode: info.st_mode & 0o7777,
                                isAppStore: FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path))
    }

    /// Team ID of a code-signed app (nil when unsigned, ad-hoc or unreadable).
    static func teamID(_ path: String) -> String? {
        let (output, status) = runTool("/usr/bin/codesign", ["-dv", "--verbose=4", path], timeout: 120)
        return status == 0 ? AppSignatureParsing.teamID(fromCodesign: output) : nil
    }

    static func verifyCode(_ path: String) throws {
        let (_, status) = runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", path], timeout: 900)
        guard status == 0 else { throw AppPatchRefusal.signatureInvalid("codesign --verify --deep --strict failed") }
    }

    /// Code signature chains to Apple and the leaf certificate belongs to `teamID`.
    /// Evaluated by codesign itself, so no tool output is parsed.
    static func verifyTeam(_ path: String, teamID: String) throws {
        guard AppCatalogValidator.isValidTeamID(teamID) else { throw AppPatchRefusal.teamMismatch(expected: teamID, found: "") }
        let requirement = "=anchor apple generic and certificate leaf[subject.OU] = \"" + teamID + "\""
        let (_, status) = runTool("/usr/bin/codesign", ["--verify", "--strict", "--test-requirement", requirement, path], timeout: 900)
        guard status == 0 else { throw AppPatchRefusal.signatureInvalid("the signing certificate does not belong to Team ID " + teamID) }
    }

    /// Gatekeeper: `execute` for apps, `install` for packages (requires notarization).
    static func gatekeeper(_ path: String, type: String) throws {
        let (_, status) = runTool("/usr/sbin/spctl", ["--assess", "--type", type, "-v", path], timeout: 300)
        guard status == 0 else { throw AppPatchRefusal.signatureInvalid("Gatekeeper (spctl --assess --type \(type)) rejected it") }
    }

    /// Developer ID Installer Team ID, or a refusal.
    static func packageTeamID(_ path: String) throws -> String {
        let (output, status) = runTool("/usr/sbin/pkgutil", ["--check-signature", path], timeout: 300)
        guard status == 0, let team = AppSignatureParsing.installerTeamID(fromPkgutil: output) else {
            throw AppPatchRefusal.signatureInvalid("pkgutil --check-signature found no Developer ID Installer signature")
        }
        return team
    }

    /// Names from `blocking` that are running; nil when that cannot be determined.
    static func running(_ blocking: [String]) -> [String]? {
        var result: [String] = []
        for name in blocking {
            let (_, status) = runTool("/usr/bin/pgrep", ["-x", name], timeout: 30)
            if status == 0 { result.append(name) } else if status != 1 { return nil }
        }
        return result
    }
}

// MARK: - Release resolution

struct ResolvedRelease {
    var url: String
    /// nil when the source cannot tell before downloading (direct URL without a feed).
    var version: AppBundleVersion?
    var packageType: AppPackageType
    var edSignature: String?
    var length: Int64?
    var fingerprint: String?
}

enum AppReleaseResolver {
    /// Reads an official vendor version document (HTTPS, size-capped). Never downloads
    /// the app; the downloaded file's own version is still verified before installing.
    static func lookUpVersion(feed: String, format: AppVersionFeedFormat, osVersion: String) throws -> AppBundleVersion {
        guard AppPatchGate.isSecureURL(feed) else { throw AppPatchRefusal.insecureURL }
        if let legacy = format.legacyID {
            let latest = try AppUpdatePolicy.latest(appID: legacy, data: AppNetwork.fetch(feed, maxBytes: 1_048_576))
            return .init(short: latest, build: nil)
        }
        if format == .downloadRedirect {
            // HEAD only: nothing is downloaded. The redirect target is read, never trusted.
            let final = try AppNetwork.finalURL(feed)
            guard let parsed = AppVersionFeeds.redirectVersion(finalURL: final, requested: feed) else {
                throw AppInstallError("The vendor's download URL did not reveal a version; latest version unknown until download.")
            }
            return parsed
        }
        let accept: String? = format == .githubReleaseTag ? "application/vnd.github+json" : nil
        let data = try AppNetwork.fetch(feed, maxBytes: Int64(AppVersionFeeds.maxBytes), accept: accept)
        let parsed: AppBundleVersion?
        switch format {
        case .edgeProducts: parsed = AppVersionFeeds.edge(data)
        case .microsoftAutoUpdate: parsed = AppVersionFeeds.microsoftAutoUpdate(data, osVersion: osVersion)
        case .microsoftAutoUpdateVersion: parsed = AppVersionFeeds.microsoftAutoUpdateVersion(data, osVersion: osVersion)
        case .githubReleaseTag: parsed = AppVersionFeeds.githubReleaseTag(data)
        case .chromeVersionHistory, .mozillaProductDetails, .vscodeReleases, .downloadRedirect: parsed = nil
        }
        guard let parsed else { throw AppInstallError("The vendor version document could not be read; latest version unknown until download.") }
        return parsed
    }

    /// `installedFeed` is the installed app's SUFeedURL, used by Sparkle entries without a url.
    static func resolve(_ entry: AppCatalogEntry, osVersion: String, arm64: Bool, installedFeed: String? = nil) throws -> ResolvedRelease {
        let source = entry.source
        switch source.type {
        case .unknown:
            throw AppPatchRefusal.noSource
        case .direct, .latestRedirect:
            guard let url = source.downloadURL(arm64: arm64), AppPatchGate.isSecureURL(url) else { throw AppPatchRefusal.insecureURL }
            var version: AppBundleVersion?
            if let feed = source.versionFeed, let format = source.versionFeedFormat {
                if format.legacyID != nil {
                    version = try AppReleaseResolver.lookUpVersion(feed: feed, format: format, osVersion: osVersion)
                } else {
                    // A newer lookup that fails leaves the version unknown ("Can't tell yet")
                    // instead of hiding the app; the download is verified either way.
                    version = try? AppReleaseResolver.lookUpVersion(feed: feed, format: format, osVersion: osVersion)
                }
            }
            return .init(url: url, version: version, packageType: entry.packageType, edSignature: nil, length: nil,
                         fingerprint: version == nil ? AppNetwork.fingerprint(url) : nil)
        case .sparkle:
            guard let feed = source.downloadURL(arm64: arm64) ?? installedFeed, !feed.isEmpty else {
                throw AppInstallError("The installed app publishes no Sparkle feed (SUFeedURL).")
            }
            guard AppPatchGate.isSecureURL(feed) else { throw AppPatchRefusal.insecureURL }
            let items = try SparkleAppcast.parse(AppNetwork.fetch(feed))
            guard let item = SparkleAppcast.best(items, osVersion: osVersion) else {
                throw AppInstallError("The appcast has no HTTPS release for this Mac.")
            }
            let detected = AppDiscoveryPolicy.packageType(forDownload: item.url)
            guard let type = detected ?? (entry.isDiscovered ? nil : entry.packageType) else {
                throw AppInstallError("The appcast download is not a .zip, .dmg or .pkg.")
            }
            return .init(url: item.url, version: item.bundleVersion, packageType: type, edSignature: item.edSignature,
                         length: item.length, fingerprint: nil)
        case .githubRelease:
            guard let repo = source.repo, let pattern = source.assetPattern else { throw AppPatchRefusal.noSource }
            let data = try AppNetwork.fetch("https://api.github.com/repos/" + repo + "/releases/latest", accept: "application/vnd.github+json")
            guard let asset = GitHubRelease.parse(data, assetPattern: pattern) else {
                throw AppInstallError("The latest GitHub release has no single asset matching " + pattern + ".")
            }
            return .init(url: asset.url, version: .init(short: asset.version, build: nil), packageType: entry.packageType,
                         edSignature: nil, length: asset.size, fingerprint: nil)
        }
    }
}

// MARK: - Engine

struct AppPatchLimits {
    var maxBytes: Int64
    var timeout: TimeInterval
    static func make(config: CLIAppsConfig, entry: AppCatalogEntry) -> AppPatchLimits {
        let mb = min(max(1, min(config.maxDownloadMB, 8192)), entry.maxDownloadMB ?? Int.max)
        return .init(maxBytes: Int64(mb) * 1_048_576, timeout: TimeInterval(max(1, min(config.downloadTimeoutMinutes, 180)) * 60))
    }
}

enum AppPatchEngine {
    static func log(_ text: String) { cliPrint("  · " + text) }

    /// The app must still be closed right before it is replaced: the user may have
    /// reopened it while the update downloaded (for example after Quit & update).
    /// Unknown process state counts as open. PUSH never force-quits apps.
    static func requireClosed(_ entry: AppCatalogEntry, installed: InstalledAppInfo) throws {
        let names = AppPatchState.blockers(entry, executable: installed.executable)
        guard let open = AppBundleInspector.running(names), open.isEmpty else {
            throw AppInstallError(entry.name + " was opened while the update downloaded; nothing was changed (PUSH never force-quits apps).")
        }
    }

    /// Downloads, verifies and installs `release` over `installed`. Returns the new
    /// version. Throws `AppPatchRefusal.notNewer` when the download is not newer
    /// (nothing changed), any other refusal or error when something failed (the
    /// installed app is left as it was, or restored).
    /// `progress` reports each step to the progress window (see AppProgressWriter).
    static func update(entry: AppCatalogEntry, installed: InstalledAppInfo, installedTeam: String?, release: ResolvedRelease,
                       limits: AppPatchLimits, osVersion: String, progress: AppPatchProgress? = nil) throws -> AppBundleVersion {
        guard AppPatchGate.isSecureURL(release.url) else { throw AppPatchRefusal.insecureURL }
        if let length = release.length, length > limits.maxBytes { throw AppPatchRefusal.tooLarge }
        if let candidate = release.version, !AppBundleVersion.isUpgrade(candidate, over: installed.version),
           AppBundleVersion.compare(candidate, installed.version) != nil {
            throw AppPatchRefusal.notNewer(candidate: candidate.display, installed: installed.version.display)
        }
        let work = try makeWorkFolder()
        defer { try? FileManager.default.removeItem(at: work) }

        let file = work.appendingPathComponent("download." + release.packageType.rawValue)
        log("Downloading " + entry.name + " from " + (URL(string: release.url)?.host ?? "vendor"))
        progress?(.downloading(written: 0, expected: release.length ?? -1))
        var onBytes: ((Int64, Int64) -> Void)? = nil
        if let report = progress {
            onBytes = { written, expected in report(.downloading(written: written, expected: expected)) }
        }
        try AppNetwork.download(release.url, to: file, maxBytes: limits.maxBytes, timeout: limits.timeout, progress: onBytes)
        progress?(.verifying)

        if let expected = entry.sha256 {
            guard try sha256Hex(of: file) == expected else { throw AppPatchRefusal.checksumMismatch }
            log("SHA-256 matches the catalog")
        }
        if entry.source.type == .sparkle {
            // A key from the catalog or from the installed app makes a valid signature mandatory.
            let keys = Set([entry.sparklePublicEDKey, installed.sparkleKey].compactMap { $0 }.filter { !$0.isEmpty })
            for key in keys {
                if let refusal = AppPatchGate.edDSA(publicKey: key, signature: release.edSignature, verify: { k, s in
                    AppPatchGate.verifyEd25519(publicKey: k, signature: s, file: file)
                }) { throw refusal }
            }
            if !keys.isEmpty { log("Sparkle EdDSA signature verified") }
        }

        switch release.packageType {
        case .pkg:
            return try installPackage(file, entry: entry, installed: installed, installedTeam: installedTeam, work: work, osVersion: osVersion, progress: progress)
        case .zip:
            let unpacked = work.appendingPathComponent("unpacked")
            guard runTool("/usr/bin/ditto", ["-x", "-k", file.path, unpacked.path], timeout: 1800).status == 0 else {
                throw AppInstallError("The zip archive could not be expanded.")
            }
            return try installFromFolder(unpacked, entry: entry, installed: installed, installedTeam: installedTeam, work: work, osVersion: osVersion, progress: progress)
        case .dmg:
            let mountRoot = work.appendingPathComponent("mount")
            try FileManager.default.createDirectory(at: mountRoot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let mountPoint = try attach(file, under: mountRoot)
            defer { detach(mountPoint) }
            return try installFromFolder(mountPoint, entry: entry, installed: installed, installedTeam: installedTeam, work: work, osVersion: osVersion, progress: progress)
        }
    }

    /// <managedBase>/apps-work/<uuid>, 0700 and root-owned throughout.
    static func makeWorkFolder() throws -> URL {
        let root = URL(fileURLWithPath: AppPatchPaths.work)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard rootOwnedChain(root.path) else { throw AppInstallError("The app work folder is not protected: " + root.path) }
        // Leftovers from an interrupted run are removed before new work starts.
        for old in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: old)
        }
        let folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return folder
    }

    // MARK: Disk images

    static func attach(_ image: URL, under mountRoot: URL) throws -> URL {
        let (output, status) = runTool("/usr/bin/hdiutil", ["attach", image.path, "-nobrowse", "-readonly", "-noautoopen",
                                                             "-mountrandom", mountRoot.path, "-plist"], timeout: 600, discardStderr: true)
        let failure = AppInstallError("The disk image could not be attached (licence prompt, damaged image or unsupported format).")
        guard status == 0, let plist = try? PropertyListSerialization.propertyList(from: Data(output.utf8), format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else { throw failure }
        let mounts = entities.compactMap { $0["mount-point"] as? String }
        guard let mount = mounts.first(where: { $0.hasPrefix(mountRoot.path + "/") }) else {
            // Attached but not where expected: do not leave it mounted.
            for other in mounts { detach(URL(fileURLWithPath: other)) }
            throw failure
        }
        return URL(fileURLWithPath: mount)
    }

    static func detach(_ mountPoint: URL) {
        if runTool("/usr/bin/hdiutil", ["detach", mountPoint.path], timeout: 120).status != 0 {
            _ = runTool("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"], timeout: 120)
        }
    }

    // MARK: Payload discovery

    /// Exactly one app with the catalog bundle ID, otherwise exactly one package.
    /// Links are never followed (the usual "Applications" alias in a dmg is skipped).
    static func findPayload(in folder: URL, bundleID: String, depth: Int = 2) throws -> (app: URL?, pkg: URL?) {
        var apps: [URL] = [], packages: [URL] = []
        func walk(_ url: URL, _ level: Int) {
            guard level <= depth, let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) else { return }
            for item in items.prefix(500) {
                var info = stat()
                guard lstat(item.path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { continue }
                let ext = item.pathExtension.lowercased()
                if ext == "app" {
                    if let found = try? AppBundleInspector.read(item), found.bundleID == bundleID { apps.append(item) }
                } else if ext == "pkg" || ext == "mpkg" {
                    packages.append(item)
                } else if info.st_mode & S_IFMT == S_IFDIR, !item.lastPathComponent.hasPrefix(".") {
                    walk(item, level + 1)
                }
            }
        }
        walk(folder, 0)
        if apps.count == 1 { return (apps[0], nil) }
        if apps.count > 1 { throw AppInstallError("The download contains more than one copy of " + bundleID + ".") }
        if packages.count == 1 { return (nil, packages[0]) }
        throw AppInstallError("The download does not contain " + bundleID + " or a single installer package.")
    }

    static func installFromFolder(_ folder: URL, entry: AppCatalogEntry, installed: InstalledAppInfo, installedTeam: String?,
                                  work: URL, osVersion: String, progress: AppPatchProgress? = nil) throws -> AppBundleVersion {
        let payload = try findPayload(in: folder, bundleID: entry.bundleID)
        if let pkg = payload.pkg {
            let copy = work.appendingPathComponent("payload.pkg")
            guard runTool("/usr/bin/ditto", [pkg.path, copy.path], timeout: 1800).status == 0 else { throw AppInstallError("The package could not be copied.") }
            return try installPackage(copy, entry: entry, installed: installed, installedTeam: installedTeam, work: work, osVersion: osVersion, progress: progress)
        }
        guard let app = payload.app else { throw AppInstallError("No app in the download.") }
        let staged = work.appendingPathComponent("staged").appendingPathComponent(installed.url.lastPathComponent)
        try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        guard runTool("/usr/bin/ditto", [app.path, staged.path], timeout: 1800).status == 0 else { throw AppInstallError("The app could not be copied from the download.") }
        let candidate = try verifyApp(staged, entry: entry, installed: installed, installedTeam: installedTeam, osVersion: osVersion)
        try requireClosed(entry, installed: installed)
        // From here until replaceApp returns the window cannot be closed.
        progress?(.installing)
        try replaceApp(staged: staged, installed: installed, expectedTeam: entry.teamID, expected: candidate.version)
        return candidate.version
    }

    /// All app checks; throws the first refusal.
    @discardableResult
    static func verifyApp(_ app: URL, entry: AppCatalogEntry, installed: InstalledAppInfo, installedTeam: String?, osVersion: String) throws -> InstalledAppInfo {
        guard let candidate = try AppBundleInspector.read(app) else { throw AppInstallError("The downloaded app is unreadable.") }
        try AppBundleInspector.verifyCode(app.path)
        try AppBundleInspector.gatekeeper(app.path, type: "execute")
        let team = AppBundleInspector.teamID(app.path)
        if let refusal = AppPatchGate.preInstall(expectedTeam: entry.teamID, installedTeam: installedTeam, candidateTeam: team,
                                                 expectedBundle: entry.bundleID, candidateBundle: candidate.bundleID,
                                                 installed: installed.version, candidate: candidate.version,
                                                 candidateMinimumOS: candidate.minimumOS, currentOS: osVersion) { throw refusal }
        try AppBundleInspector.verifyTeam(app.path, teamID: entry.teamID)
        log("Verified signature, Gatekeeper, Team ID " + entry.teamID + " and version " + candidate.version.display)
        return candidate
    }

    // MARK: Atomic replacement with rollback

    /// Copies the verified app beside the installed one (same volume), keeps the
    /// installed copy's owner/group/mode, swaps the two atomically, verifies the
    /// result and only then deletes the previous copy. Any failure swaps back.
    static func replaceApp(staged: URL, installed: InstalledAppInfo, expectedTeam: String, expected: AppBundleVersion) throws {
        let fm = FileManager.default
        let destination = installed.url
        let holder = destination.deletingLastPathComponent().appendingPathComponent(".push-update-" + UUID().uuidString)
        try fm.createDirectory(at: holder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var keepHolder = false
        defer { if !keepHolder { try? fm.removeItem(at: holder) } }

        let incoming = holder.appendingPathComponent(destination.lastPathComponent)
        guard runTool("/usr/bin/ditto", [staged.path, incoming.path], timeout: 1800).status == 0 else {
            throw AppInstallError("Could not copy the new app beside the installed one.")
        }
        guard runTool("/usr/sbin/chown", ["-R", "-h", "\(installed.owner):\(installed.group)", incoming.path], timeout: 600).status == 0,
              chmod(incoming.path, installed.mode & ~mode_t(0o022)) == 0 else {
            throw AppInstallError("Could not apply the installed app's ownership and permissions.")
        }
        try AppBundleInspector.verifyCode(incoming.path)

        // After a successful swap `previous` holds the old app.
        var previous = incoming
        if renamex_np(incoming.path, destination.path, UInt32(RENAME_SWAP)) != 0 {
            let moved = holder.appendingPathComponent("previous.app")
            guard rename(destination.path, moved.path) == 0 else { throw AppInstallError("Could not move the installed app aside (errno \(errno)).") }
            guard rename(incoming.path, destination.path) == 0 else {
                let code = errno
                if rename(moved.path, destination.path) != 0 { keepHolder = true }
                throw AppInstallError("Could not move the new app into place (errno \(code)); previous copy restored.")
            }
            previous = moved
        }
        log("Swapped in the new copy; verifying it in place")
        do {
            guard let after = try AppBundleInspector.read(destination), after.bundleID == installed.bundleID,
                  AppPatchGate.teamIDsMatch(expected: expectedTeam, found: AppBundleInspector.teamID(destination.path)),
                  AppBundleVersion.compare(after.version, expected) == 0 else {
                throw AppInstallError("The installed copy did not verify after the swap.")
            }
            try AppBundleInspector.verifyCode(destination.path)
        } catch {
            if renamex_np(previous.path, destination.path, UInt32(RENAME_SWAP)) != 0 {
                let failed = holder.appendingPathComponent("failed.app")
                if rename(destination.path, failed.path) != 0 || rename(previous.path, destination.path) != 0 {
                    keepHolder = true
                    throw AppInstallError("Update failed and the rollback did not finish; the previous copy is kept at " + previous.path + ". " + error.localizedDescription)
                }
            }
            throw AppInstallError("Update rolled back: " + error.localizedDescription)
        }
    }

    // MARK: Installer packages

    static func packageVersion(expanded: URL, bundleID: String) -> AppBundleVersion? {
        var candidates = [expanded.appendingPathComponent("PackageInfo")]
        for item in (try? FileManager.default.contentsOfDirectory(at: expanded, includingPropertiesForKeys: nil)) ?? [] {
            candidates.append(item.appendingPathComponent("PackageInfo"))
        }
        for file in candidates {
            var info = stat()
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 4_194_304,
                  let data = try? Data(contentsOf: file), let version = PackageInfoParsing.bundleVersion(data, bundleID: bundleID) else { continue }
            return version
        }
        return nil
    }

    /// Signature, Gatekeeper, Team ID and version are checked before `installer` runs.
    /// The installed app is copied aside first and restored if the result does not verify.
    static func installPackage(_ pkg: URL, entry: AppCatalogEntry, installed: InstalledAppInfo, installedTeam: String?,
                               work: URL, osVersion: String, progress: AppPatchProgress? = nil) throws -> AppBundleVersion {
        // A discovered entry's Team ID comes from whoever controls the installed copy;
        // never let it run a vendor package's scripts as root.
        guard !entry.isDiscovered else { throw AppInstallError("Installer packages are never run for discovered apps; update it with the catalog instead.") }
        let team = try AppBundleInspector.packageTeamID(pkg.path)
        guard AppPatchGate.teamIDsMatch(expected: entry.teamID, found: team) else { throw AppPatchRefusal.teamMismatch(expected: entry.teamID, found: team) }
        try AppBundleInspector.gatekeeper(pkg.path, type: "install")
        let expanded = work.appendingPathComponent("expanded")
        guard runTool("/usr/sbin/pkgutil", ["--expand", pkg.path, expanded.path], timeout: 900).status == 0 else {
            throw AppInstallError("The package could not be inspected.")
        }
        guard let candidate = packageVersion(expanded: expanded, bundleID: entry.bundleID) else { throw AppPatchRefusal.versionUnknown }
        if let refusal = AppPatchGate.preInstall(expectedTeam: entry.teamID, installedTeam: installedTeam, candidateTeam: team,
                                                 expectedBundle: entry.bundleID, candidateBundle: entry.bundleID,
                                                 installed: installed.version, candidate: candidate,
                                                 candidateMinimumOS: nil, currentOS: osVersion) { throw refusal }
        log("Verified package signature, Gatekeeper, Team ID " + team + " and version " + candidate.display)

        let backup = work.appendingPathComponent("backup").appendingPathComponent(installed.url.lastPathComponent)
        try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        guard runTool("/usr/bin/ditto", [installed.url.path, backup.path], timeout: 1800).status == 0 else {
            throw AppInstallError("Could not keep a copy of the installed app; nothing was installed.")
        }
        try requireClosed(entry, installed: installed)
        progress?(.installing)
        let (output, status) = runTool("/usr/sbin/installer", ["-pkg", pkg.path, "-target", "/"], timeout: 1800)
        do {
            guard status == 0 else {
                throw AppInstallError("installer exited with \(status): " + String(output.suffix(300)).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            guard let after = try AppBundleInspector.read(installed.url), after.bundleID == entry.bundleID,
                  AppPatchGate.teamIDsMatch(expected: entry.teamID, found: AppBundleInspector.teamID(installed.url.path)),
                  AppBundleVersion.isUpgrade(after.version, over: installed.version) else {
                throw AppInstallError("The app did not verify after the package installed.")
            }
            try AppBundleInspector.verifyCode(installed.url.path)
            return after.version
        } catch {
            restore(backup: backup, to: installed.url, work: work)
            throw AppInstallError("Package update rolled back: " + error.localizedDescription)
        }
    }

    static func restore(backup: URL, to destination: URL, work: URL) {
        let failed = work.appendingPathComponent("failed-" + UUID().uuidString + ".app")
        var info = stat()
        if lstat(destination.path, &info) == 0, rename(destination.path, failed.path) != 0 {
            _ = runTool("/usr/bin/ditto", [backup.path, destination.path], timeout: 1800)
            return
        }
        if rename(backup.path, destination.path) != 0 {
            _ = runTool("/usr/bin/ditto", [backup.path, destination.path], timeout: 1800)
        }
        log("Previous copy restored at " + destination.path)
    }
}
