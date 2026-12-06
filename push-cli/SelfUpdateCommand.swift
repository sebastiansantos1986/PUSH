// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: SelfUpdateCommand.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// SelfUpdateCommand.swift — opt-in, verified PUSH self-update
//
// Off by default (selfUpdate.enabled: false): let MDM or your management server
// deliver PUSH packages. When enabled, the release must provide
// PUSH-Client-<version>.pkg and SHA256SUMS.txt. The package is downloaded into a
// fresh root-owned 0700 directory, its SHA-256 must match the manifest, it must
// be signed by Developer ID Installer for update.teamID and accepted by
// Gatekeeper as notarized. Only Installer installs it; nothing else from the
// download is executed. Checks are in SelfUpdatePolicy.swift.

import Foundation
import CryptoKit
import Darwin

struct SelfUpdateCommand {
    let args: [String]
    var checkOnly: Bool { args.contains("--check") }
    var force:     Bool { args.contains("--force") }

    // MARK: - Version info — shared with main.swift's cliVersion
    // Do NOT hardcode a second version string here; use the global.
    static var currentVersion: String { cliVersion }

    func run() {
        guard getuid() == 0 || checkOnly else {
            cliError("self-update requires root. Run: sudo push-cli self-update")
            exit(1)
        }
        let config: CLIConfig
        do { config = try loadConfig() } catch { cliError("Cannot load config"); exit(1) }

        cliSection("🔄 PUSH Self-Update")
        cliInfo("Current version:", Self.currentVersion)
        let problems = SelfUpdatePolicy.settingsProblems(enabled: config.selfUpdate.enabled, teamID: config.update.teamID,
                                                         releaseURL: config.update.selfUpdateURL)
        guard problems.isEmpty else {
            for problem in problems { cliPrint("  • " + problem) }
            cliPrint("No download was attempted.")
            // Disabled is a normal state, not a failure: exit 0 so EAs read "no update action".
            exit(config.selfUpdate.enabled ? 1 : 0)
        }
        let teamID = config.update.teamID
        cliInfo("Release URL:", config.update.selfUpdateURL)
        cliInfo("Required Team ID:", teamID)

        guard let releaseData = SelfUpdateDownloader.fetch(config.update.selfUpdateURL, limit: 1_048_576),
              let release = SelfUpdatePolicy.parseRelease(releaseData) else {
            cliError("Could not read a valid release (needs a numeric tag, \(SelfUpdatePolicy.packageName(version: "<version>")) and \(SelfUpdatePolicy.checksumAssetName)).")
            exit(1)
        }
        cliInfo("Latest version:", release.version)

        let newer = SelfUpdatePolicy.isNewer(release.version, than: Self.currentVersion)
        if checkOnly {
            if newer { cliPrint("Update available: \(Self.currentVersion) → \(release.version)"); exit(1) }   // exit 1 = update available (Jamf EA)
            cliSuccess("Up to date"); exit(0)
        }
        // Never downgrade. --force only reinstalls the same version.
        guard newer || (force && SelfUpdatePolicy.isSameVersion(release.version, Self.currentVersion)) else {
            cliSuccess("No newer version to install (current \(Self.currentVersion), release \(release.version)).")
            exit(0)
        }

        let lock = open(managedBase + "/self-update.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { cliError("Another self-update is running."); exit(1) }
        defer { flock(lock, LOCK_UN); close(lock) }

        guard let workspace = SelfUpdateWorkspace.create() else {
            cliError("Could not create a private root-owned download directory. Nothing was installed.")
            exit(1)
        }
        defer { workspace.remove() }

        cliPrint("Downloading \(release.packageName)…")
        guard let manifest = SelfUpdateDownloader.fetch(release.checksumsURL, limit: SelfUpdatePolicy.maximumManifestBytes),
              let expected = SelfUpdatePolicy.expectedSHA256(in: String(decoding: manifest, as: UTF8.self), fileName: release.packageName) else {
            refuse("the release manifest has no single SHA-256 entry for \(release.packageName)")
        }
        guard let package = SelfUpdateDownloader.fetch(release.packageURL, limit: SelfUpdatePolicy.maximumPackageBytes) else {
            refuse("the package download failed or exceeded the size limit")
        }
        guard let packagePath = workspace.write(package, named: release.packageName) else {
            refuse("the package could not be stored in the private directory")
        }
        // Hash what is on disk in the private directory: that is what Installer reads.
        guard let stored = FileManager.default.contents(atPath: packagePath),
              SelfUpdatePolicy.digestsMatch(expected, SHA256.hash(data: stored).map { String(format: "%02x", $0) }.joined()) else {
            refuse("SHA-256 does not match the release manifest")
        }
        cliSuccess("SHA-256 matches the release manifest")

        let signature = runDirect("/usr/sbin/pkgutil", ["--check-signature", packagePath])
        if let reason = SelfUpdatePolicy.pkgutilRefusal(output: signature.0, status: signature.1, teamID: teamID) { refuse(reason) }
        cliSuccess("Signed by Developer ID Installer (\(teamID))")

        let assessment = runDirect("/usr/sbin/spctl", ["--assess", "--type", "install", "--verbose=2", packagePath])
        if let reason = SelfUpdatePolicy.spctlRefusal(output: assessment.0, status: assessment.1, teamID: teamID) { refuse(reason) }
        cliSuccess("Notarized and accepted by Gatekeeper")

        // The package's own identity: expanding reads metadata only and runs no scripts.
        let expanded = workspace.path + "/expanded"
        guard runDirect("/usr/sbin/pkgutil", ["--expand", packagePath, expanded]).1 == 0 else { refuse("the package could not be expanded for inspection") }
        let identity = workspace.packageMetadata(expandedAt: expanded)
        if let reason = SelfUpdatePolicy.packageIdentityRefusal(componentPackageInfos: identity.packageInfos, distribution: identity.distribution,
                                                                releaseVersion: release.version, installedVersion: Self.currentVersion,
                                                                allowReinstall: force) { refuse(reason) }
        cliSuccess("Package \(SelfUpdatePolicy.packageIdentifier) \(release.version) matches the release")

        cliPrint("Installing \(release.packageName)…")
        let install = runDirect("/usr/sbin/installer", ["-pkg", packagePath, "-target", "/"])
        guard install.1 == 0 else {
            cliError("Installer failed (exit \(install.1)). The previous PUSH version remains in place.")
            exit(1)
        }
        cliSuccess("Updated to \(release.version)")
        cliLog("[SelfUpdate] Installed verified package \(release.packageName) (Team ID \(teamID))")
    }

    private func refuse(_ reason: String) -> Never {
        cliError("Self-update refused: \(reason). Nothing was installed.")
        cliLog("[SelfUpdate] Refused: \(reason)")
        exit(1)
    }
}

/// A fresh, root-owned 0700 directory created with mkdtemp under PUSH's
/// protected base, removed when the update finishes.
struct SelfUpdateWorkspace {
    let path: String

    static func create() -> SelfUpdateWorkspace? {
        guard getuid() == 0, selfServiceProtectedPath(managedBase) else { return nil }
        var template = Array((managedBase + "/.self-update.XXXXXX").utf8CString)
        guard let created = template.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress!) }) else { return nil }
        let path = String(cString: created)
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == 0, info.st_mode & 0o777 == 0o700 else {
            rmdir(path); return nil
        }
        return .init(path: path)
    }

    func write(_ data: Data, named name: String) -> String? {
        guard !name.contains("/"), name.hasSuffix(".pkg") else { return nil }
        let target = path + "/" + name
        let fd = open(target, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try handle.write(contentsOf: data); try handle.close() } catch { return nil }
        return target
    }

    func remove() { try? FileManager.default.removeItem(atPath: path) }

    /// Distribution and component PackageInfo files from `pkgutil --expand`,
    /// read through descriptors (root-owned, no links, size-limited).
    func packageMetadata(expandedAt folder: String) -> (packageInfos: [String], distribution: String?) {
        func text(_ file: String) -> String? {
            OwnedFileRead.read(file, ownerUID: 0, maxBytes: 1_048_576).map { String(decoding: $0, as: UTF8.self) }
        }
        if let flat = text(folder + "/PackageInfo") { return ([flat], nil) }
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        let components = entries.filter { $0.hasSuffix(".pkg") }.sorted()
        let infos = components.map { text(folder + "/" + $0 + "/PackageInfo") ?? "" }
        return (infos, text(folder + "/Distribution") ?? "")
    }
}

/// HTTPS-only downloads with a size limit. Redirects must stay on HTTPS.
final class SelfUpdateDownloader: NSObject, URLSessionTaskDelegate {
    static func fetch(_ urlString: String, limit: Int) -> Data? {
        guard SelfUpdatePolicy.isHTTPS(urlString), let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("push-cli/\(SelfUpdateCommand.currentVersion)", forHTTPHeaderField: "User-Agent")
        let delegate = SelfUpdateDownloader()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var result: Data?
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, response, error in
            defer { done.signal() }
            guard error == nil, let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url?.scheme?.lowercased() == "https", let data, data.count <= limit else { return }
            result = data
        }.resume()
        done.wait()
        return result
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme?.lowercased() == "https" ? request : nil)
    }
}
