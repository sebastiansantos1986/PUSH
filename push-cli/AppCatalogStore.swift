// PUSH - Proactive Update Scheduling Helper
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// App patching, push-cli side: protected paths, catalog loading, the discovered-app
// store, report writing, bounded tool execution and HTTPS-only transfers.

import Foundation
import Darwin
import CryptoKit

struct AppInstallError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum AppPatchPaths {
    /// Shipped with the PUSH package (root-owned).
    static var builtInCatalog: String { managedBase + "/assets/apps/app-catalog.json" }
    /// Optional administrator overlay, same format; entries replace built-in ones by id.
    static var localCatalog: String { managedBase + "/app-catalog.json" }
    static var discovered: String { managedBase + "/apps-discovered.json" }
    static var report: String { managedBase + "/apps-report.json" }
    static var work: String { managedBase + "/apps-work" }
}

/// Every component of the path is root-owned, not group/other-writable and not a link.
func rootOwnedChain(_ path: String) -> Bool {
    guard path.hasPrefix("/") else { return false }
    var url = URL(fileURLWithPath: path)
    while url.path != "/" {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) != S_IFLNK,
              info.st_uid == 0, info.st_mode & 0o022 == 0 else { return false }
        url.deleteLastPathComponent()
    }
    return true
}

// MARK: - Catalog loading

struct LoadedAppCatalog {
    var version: String
    var entries: [AppCatalogEntry]
    var problems: [String]
}

enum AppCatalogStore {
    static func readTrusted(_ path: String, limit: Int, trust: (String) -> Bool) throws -> Data? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard trust(path) else { throw AppPatchRefusal.catalogInvalid(path + " must be owned by root and not writable by group or others.") }
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        guard ((attributes[.size] as? NSNumber)?.intValue ?? Int.max) <= limit else { throw AppPatchRefusal.catalogInvalid(path + " is too large.") }
        return try Data(contentsOf: URL(fileURLWithPath: path))
    }

    /// Built-in catalog plus the optional local overlay. Invalid entries are dropped and
    /// named in `problems`; an unreadable or wrong-schema file is ignored entirely.
    static func load(builtIn: String = AppPatchPaths.builtInCatalog, local: String = AppPatchPaths.localCatalog,
                     trust: (String) -> Bool = rootOwnedChain) -> LoadedAppCatalog {
        var result = LoadedAppCatalog(version: "none", entries: [], problems: [])
        func valid(_ catalog: AppCatalog, label: String) -> [AppCatalogEntry] {
            var ids = Set<String>(), bundles = Set<String>()
            return catalog.entries.compactMap { (original: AppCatalogEntry) -> AppCatalogEntry? in
                var entry = original
                entry.origin = .catalog   // catalog files can never smuggle in "discovered" rules
                let problems = AppCatalogValidator.problems(entry)
                guard problems.isEmpty else {
                    result.problems.append(contentsOf: problems.map { label + " " + entry.id + ": " + $0 }); return nil
                }
                guard ids.insert(entry.id).inserted, bundles.insert(entry.bundleID.lowercased()).inserted else {
                    result.problems.append(label + " " + entry.id + ": duplicate id or bundleID ignored"); return nil
                }
                return entry
            }
        }
        do {
            if let data = try readTrusted(builtIn, limit: 2_097_152, trust: trust) {
                let catalog = try AppCatalog.decode(data)
                let entries = valid(catalog, label: "built-in")
                result.version = catalog.catalogVersion
                result.entries = entries
            } else { result.problems.append("Built-in app catalog is missing: " + builtIn) }
        } catch { result.problems.append("Built-in app catalog refused: " + error.localizedDescription) }
        do {
            if let data = try readTrusted(local, limit: 2_097_152, trust: trust) {
                let catalog = try AppCatalog.decode(data)
                let overlay = valid(catalog, label: "local")
                for entry in overlay {
                    result.entries.removeAll { $0.id == entry.id || $0.bundleID.lowercased() == entry.bundleID.lowercased() }
                    result.entries.append(entry)
                }
                result.version += "+local " + catalog.catalogVersion
            }
        } catch { result.problems.append("Local app catalog refused: " + error.localizedDescription) }
        result.entries.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return result
    }
}

// MARK: - Discovered apps

struct DiscoveredAppsFile: Codable {
    var schemaVersion = 1
    var updatedAt: Date
    var entries: [AppCatalogEntry]
}

enum DiscoveredAppStore {
    static func load(path: String = AppPatchPaths.discovered, trust: (String) -> Bool = rootOwnedChain) -> [AppCatalogEntry] {
        guard let data = try? AppCatalogStore.readTrusted(path, limit: 2_097_152, trust: trust),
              let file = try? AppPatchReport.decoder.decode(DiscoveredAppsFile.self, from: data), file.schemaVersion == 1 else { return [] }
        return file.entries.compactMap { (original: AppCatalogEntry) -> AppCatalogEntry? in
            var entry = original
            entry.origin = .discovered
            entry.verified = false
            return AppCatalogValidator.problems(entry).isEmpty && entry.source.type == .sparkle ? entry : nil
        }
    }
    static func save(_ entries: [AppCatalogEntry], path: String = AppPatchPaths.discovered) throws {
        let data = try AppPatchReport.encoder.encode(DiscoveredAppsFile(updatedAt: Date(), entries: entries))
        try writeProtectedFile(data, to: path)
    }
}

/// Root-owned, 0644 (readable by the UI, writable only by root) in a root-owned folder.
func writeProtectedFile(_ data: Data, to path: String, mode: Int = 0o644) throws {
    let folder = (path as NSString).deletingLastPathComponent
    if getuid() == 0 { guard rootOwnedChain(folder) else { throw AppInstallError("Refusing to write into an unprotected folder: " + folder) } }
    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    var attributes: [FileAttributeKey: Any] = [.posixPermissions: mode]
    if getuid() == 0 { attributes[.ownerAccountID] = 0; attributes[.groupOwnerAccountID] = 0 }
    try FileManager.default.setAttributes(attributes, ofItemAtPath: path)
}

// MARK: - Bounded tool execution

/// Runs a fixed system tool (no shell) with a timeout and an 8 MB output cap.
/// Output goes to a private file so a chatty tool can never block on a full pipe.
func runTool(_ executable: String, _ arguments: [String], timeout: TimeInterval, discardStderr: Bool = false) -> (output: String, status: Int32) {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent("push-apps-" + UUID().uuidString)
    guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])) != nil else { return ("", -1) }
    defer { try? fm.removeItem(at: folder) }
    let file = folder.appendingPathComponent("output")
    guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
          let handle = FileHandle(forWritingAtPath: file.path) else { return ("", -1) }
    defer { try? handle.close() }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = handle
    process.standardError = discardStderr ? FileHandle.nullDevice : handle
    do { try process.run() } catch { return ("", -1) }
    let end = Date().addingTimeInterval(timeout)
    while process.isRunning {
        let size = (try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
        if Date() >= end || size > 8_388_608 {
            process.terminate(); Thread.sleep(forTimeInterval: 1)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            return ("", -2)
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
    process.waitUntilExit()
    let data = (try? Data(contentsOf: file)) ?? Data()
    return (String(decoding: data.prefix(8_388_608), as: UTF8.self), process.terminationReason == .exit ? process.terminationStatus : -3)
}

func sha256Hex(of file: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
        let chunk = handle.readData(ofLength: 4_194_304)
        if chunk.isEmpty { break }
        hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

func machineIsAppleSilicon() -> Bool {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
}

// MARK: - HTTPS-only transfers

/// One HTTPS transfer. Redirects are followed only to HTTPS URLs without credentials;
/// the transfer is cancelled as soon as it passes `maxBytes`; nothing is cached or
/// stored in cookies.
final class SecureTransfer: NSObject, URLSessionDownloadDelegate {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private let maxBytes: Int64
    private let destination: URL?
    private var outcome: Result<HTTPURLResponse, Error>?
    private var exceeded = false
    private var refusedRedirect = false
    /// Bytes written and expected (-1 when the server sends no length), for the
    /// progress window. Called on the session's delegate queue.
    private let onProgress: ((Int64, Int64) -> Void)?

    init(maxBytes: Int64, destination: URL?, onProgress: ((Int64, Int64) -> Void)? = nil) {
        self.maxBytes = maxBytes
        self.destination = destination
        self.onProgress = onProgress
    }

    private func finish(_ result: Result<HTTPURLResponse, Error>) {
        lock.lock(); if outcome == nil { outcome = result }; lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if let url = request.url, AppPatchGate.isSecureURL(url.absoluteString) { completionHandler(request); return }
        lock.lock(); refusedRedirect = true; lock.unlock()
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > maxBytes || totalBytesExpectedToWrite > maxBytes {
            lock.lock(); exceeded = true; lock.unlock()
            downloadTask.cancel()
            return
        }
        onProgress?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file disappears when this method returns: move it now.
        let result: Result<HTTPURLResponse, Error> = Result {
            lock.lock(); let refused = refusedRedirect; lock.unlock()
            guard !refused else { throw AppPatchRefusal.insecureURL }
            guard let http = downloadTask.response as? HTTPURLResponse else { throw AppInstallError("No HTTP response.") }
            guard http.statusCode == 200 else { throw AppInstallError("Server answered HTTP \(http.statusCode).") }
            guard let final = http.url, AppPatchGate.isSecureURL(final.absoluteString) else { throw AppPatchRefusal.insecureURL }
            let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard Int64(size) <= maxBytes else { throw AppPatchRefusal.tooLarge }
            if let destination { try FileManager.default.moveItem(at: location, to: destination) }
            return http
        }
        finish(result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if outcome == nil {
            if exceeded { outcome = .failure(AppPatchRefusal.tooLarge) }
            else if refusedRedirect { outcome = .failure(AppPatchRefusal.insecureURL) }
            else { outcome = .failure(error ?? AppInstallError("Transfer ended without a response.")) }
        }
        lock.unlock()
        done.signal()
    }

    func run(_ request: URLRequest, timeout: TimeInterval) throws -> HTTPURLResponse {
        guard let url = request.url, AppPatchGate.isSecureURL(url.absoluteString) else { throw AppPatchRefusal.insecureURL }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = timeout
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: request)
        task.resume()
        guard done.wait(timeout: .now() + timeout + 15) == .success else {
            task.cancel()
            throw AppInstallError("Transfer timed out.")
        }
        lock.lock(); let result = outcome; lock.unlock()
        guard let result else { throw AppInstallError("Transfer ended without a result.") }
        return try result.get()
    }
}

enum AppNetwork {
    static let userAgent = "PUSH-App-Patching/1.0"

    static func request(_ url: String, method: String = "GET", accept: String? = nil) throws -> URLRequest {
        guard AppPatchGate.isSecureURL(url), let value = URL(string: url) else { throw AppPatchRefusal.insecureURL }
        var request = URLRequest(url: value)
        request.httpMethod = method
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        return request
    }

    /// Small documents (appcasts, release JSON, version feeds) into memory.
    static func fetch(_ url: String, maxBytes: Int64 = 4_194_304, accept: String? = nil) throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("push-fetch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("body")
        _ = try SecureTransfer(maxBytes: maxBytes, destination: file).run(request(url, accept: accept), timeout: 60)
        return try Data(contentsOf: file)
    }

    /// A full download into `destination`, which must not exist yet.
    static func download(_ url: String, to destination: URL, maxBytes: Int64, timeout: TimeInterval,
                         progress: ((Int64, Int64) -> Void)? = nil) throws {
        // Large vendor packages (Microsoft's are about 1 GB) often meet a Wi-Fi blip.
        // A dropped connection is retried twice, starting over each time; every other
        // error (size cap, bad status, insecure redirect) fails at once.
        // All attempts share the one `timeout` budget, so a slow link that hits the
        // whole-download limit (also reported as .timedOut) is not run three times over.
        let deadline = Date().addingTimeInterval(timeout)
        var attempt = 0
        while true {
            attempt += 1
            let remaining = max(1, deadline.timeIntervalSinceNow)
            do {
                _ = try SecureTransfer(maxBytes: maxBytes, destination: destination, onProgress: progress).run(request(url), timeout: remaining)
                return
            } catch let error as URLError where attempt < 3 && AppNetwork.isTransient(error)
                                               && deadline.timeIntervalSinceNow > (attempt == 1 ? 5 : 20) + 60 {
                try? FileManager.default.removeItem(at: destination)
                cliPrint("  · Connection dropped (" + error.localizedDescription + "); retrying download (\(attempt + 1) of 3)")
                Thread.sleep(forTimeInterval: attempt == 1 ? 5 : 20)
            }
        }
    }

    /// Network errors worth one more try: the connection, not the server's answer.
    static func isTransient(_ error: URLError) -> Bool {
        [.networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost,
         .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff].contains(error.code)
    }

    /// The HTTPS URL a "latest" download URL finally redirects to, from a HEAD request
    /// (no body is downloaded). Every redirect must stay on HTTPS.
    static func finalURL(_ url: String) throws -> String {
        let response = try SecureTransfer(maxBytes: 1_048_576, destination: nil).run(request(url, method: "HEAD"), timeout: 60)
        guard let final = response.url?.absoluteString, AppPatchGate.isSecureURL(final) else { throw AppPatchRefusal.insecureURL }
        return final
    }

    /// A cheap "has the latest file changed?" signal for sources without a version
    /// feed: final URL plus validators from a HEAD request. nil when the server gives
    /// nothing usable (callers then fall back to a periodic download-and-compare).
    static func fingerprint(_ url: String) -> String? {
        guard let head = try? AppNetwork.request(url, method: "HEAD"),
              let response = try? SecureTransfer(maxBytes: 1_048_576, destination: nil).run(head, timeout: 60) else { return nil }
        let etag = response.value(forHTTPHeaderField: "ETag") ?? ""
        let modified = response.value(forHTTPHeaderField: "Last-Modified") ?? ""
        let length = response.value(forHTTPHeaderField: "Content-Length") ?? ""
        let final = response.url?.absoluteString ?? url
        guard !(etag.isEmpty && modified.isEmpty && length.isEmpty && final == url) else { return nil }
        return String((final + "|" + etag + "|" + modified + "|" + length).prefix(1024))
    }
}
