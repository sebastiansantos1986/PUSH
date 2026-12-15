// PUSH - Proactive Update Scheduling Helper
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// Root side of the app-update progress window (see Shared/AppProgress.swift).
// push-cli writes /Library/Management/PUSH/progress/<session>.json: folder
// root:wheel 0755, file root:wheel 0644, each write to a new temporary file in
// the same folder that is then renamed over the old one, so push-ui only ever
// sees a whole document. The user can read it and can never write it.

import Foundation
import Darwin

/// One step of AppPatchEngine.update, for the progress window.
enum AppPatchStep {
    case downloading(written: Int64, expected: Int64)
    case verifying
    case installing
}
typealias AppPatchProgress = (AppPatchStep) -> Void

final class AppProgressWriter {
    let session: String
    let directory: String
    private let lock = NSLock()
    private var sequence = 0
    private var rows: [AppProgressRow]
    private var note: String?
    private var finished = false
    private var lastDownloadWrite = Date.distantPast
    private var timer: DispatchSourceTimer?
    private var warned = false

    /// nil when the progress folder cannot be prepared safely (the prompt then
    /// behaves as before: no progress window, a toast afterwards).
    init?(rows: [AppProgressRow], session: String = UUID().uuidString, directory: String = AppProgressPaths.directory) {
        guard AppProgressPaths.isValidSession(session), !rows.isEmpty, rows.count <= AppProgressValidator.maxRows,
              AppProgressWriter.prepare(directory) else { return nil }
        self.session = session.uppercased()
        self.directory = directory
        // push-ui shows its own copy of each name; the file only needs one the validator
        // accepts. Bundle names can carry bidi/format marks (WhatsApp's starts with
        // U+200E) that would otherwise get every document refused.
        self.rows = rows.map { row in
            var safe = row
            safe.name = AppProgressWriter.safeName(row.name, id: row.id)
            return safe
        }
    }

    /// The name without control or format characters, at most 80 characters; the id if nothing is left.
    static func safeName(_ name: String, id: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars where !AppProgressText.hasControl(String(scalar)) { scalars.append(scalar) }
        let kept = String(String(scalars).trimmingCharacters(in: .whitespaces).prefix(80))
        return kept.isEmpty ? id : kept
    }

    deinit { timer?.cancel() }

    static func initialRows(_ notices: [AppUpdateNotice], mode: AppPromptMode) -> [AppProgressRow] {
        AppProgressRows.initial(notices, mode: mode)
    }

    /// Creates the folder (root:wheel 0755) and refuses one that is not protected.
    /// Files left by earlier runs (older than an hour) are removed.
    static func prepare(_ directory: String) -> Bool {
        let fm = FileManager.default
        // Root: the parent chain first. chown/chmod below follow symlinks, so nobody
        // but root may be able to swap the folder between lstat and those calls.
        if getuid() == 0 { guard rootOwnedChain((directory as NSString).deletingLastPathComponent) else { return false } }
        var info = stat()
        if lstat(directory, &info) != 0 {
            do { try fm.createDirectory(atPath: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755]) }
            catch { return false }
            guard lstat(directory, &info) == 0 else { return false }
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return false }
        if getuid() == 0 {
            if info.st_uid != 0 || info.st_gid != 0 { guard chown(directory, 0, 0) == 0 else { return false } }
        } else {
            guard info.st_uid == getuid() else { return false }
        }
        if (info.st_mode & 0o7777) != 0o755 { guard chmod(directory, 0o755) == 0 else { return false } }
        // Root: every folder up to / must be root-owned and not group/other-writable.
        if getuid() == 0 { guard rootOwnedChain(directory) else { return false } }
        sweep(directory)
        return true
    }

    static func sweep(_ directory: String, olderThan age: TimeInterval = 3600, now: Date = Date()) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: directory)) ?? [] where name.hasSuffix(".json") || name.hasSuffix(".tmp") {
            let path = directory + "/" + name
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
            if now.timeIntervalSince(modified) > age { unlink(path) }
        }
    }

    var path: String { AppProgressPaths.file(session: session, directory: directory) ?? "" }

    /// First write, then a heartbeat until finish().
    func begin() {
        lock.lock(); writeLocked(); lock.unlock()
        let source = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        source.schedule(deadline: .now() + AppProgressHeartbeat.seconds, repeating: AppProgressHeartbeat.seconds)
        source.setEventHandler { [weak self] in self?.heartbeat() }
        timer = source
        source.resume()
    }

    private func heartbeat() {
        lock.lock(); defer { lock.unlock() }
        if !finished { writeLocked() }
    }

    func set(_ id: String, _ state: AppProgressState, message: String? = nil, to: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard !finished, let index = rows.firstIndex(where: { $0.id == id }),
              AppProgressMachine.canMove(from: rows[index].state, to: state) else { return }
        rows[index].state = state
        rows[index].percent = nil
        rows[index].message = message.map { AppProgressText.shortReason($0) }
        if let to, AppProgressValidator.validVersion(to) { rows[index].to = to }
        writeLocked()
    }

    /// Download progress, throttled (see AppProgressThrottle).
    func download(_ id: String, written: Int64, expected: Int64) {
        lock.lock(); defer { lock.unlock() }
        guard !finished, let index = rows.firstIndex(where: { $0.id == id }),
              AppProgressMachine.canMove(from: rows[index].state, to: .downloading) else { return }
        let percent = AppProgressThrottle.percent(written: written, expected: expected)
        let wasDownloading = rows[index].state == .downloading
        guard !wasDownloading || AppProgressThrottle.shouldWrite(lastPercent: rows[index].percent, newPercent: percent, lastWrite: lastDownloadWrite, now: Date()) else { return }
        rows[index].state = .downloading
        rows[index].percent = percent
        rows[index].message = nil
        lastDownloadWrite = Date()
        writeLocked()
    }

    func step(_ id: String, _ step: AppPatchStep) {
        switch step {
        case .downloading(let written, let expected): download(id, written: written, expected: expected)
        case .verifying: set(id, .verifying)
        case .installing: set(id, .installing)
        }
    }

    /// The row's final state for one update result.
    static func finalState(_ result: AppUpdateResult, detail: String?) -> (AppProgressState, String?) {
        switch result {
        case .updated: return (.done, nil)
        case .current: return (.done, AppProgressText.alreadyCurrent)
        case .open: return (.skippedOpen, nil)
        case .failed: return (.failed, AppProgressText.shortReason(detail))
        case .deferred: return (.skipped, AppProgressText.notUpdated)
        }
    }

    func record(_ id: String, result: AppUpdateResult, detail: String?) {
        let final = AppProgressWriter.finalState(result, detail: detail)
        var installedTo: String?
        if case let .updated(_, to) = result { installedTo = to }
        set(id, final.0, message: final.1, to: installedTo)
    }

    /// Last write: every row that is not final yet is shown as not updated.
    func finish(note: String? = nil) {
        timer?.cancel(); timer = nil
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        for index in rows.indices where !rows[index].state.isFinal {
            rows[index].state = .skipped
            rows[index].percent = nil
            rows[index].message = AppProgressText.notUpdated
        }
        if let note { self.note = AppProgressText.shortReason(note, fallback: "") }
        if self.note?.isEmpty == true { self.note = nil }
        finished = true
        writeLocked()
    }

    /// Removes the file (the user never saw a progress window for it).
    func discard() {
        timer?.cancel(); timer = nil
        lock.lock(); finished = true; lock.unlock()
        unlink(path)
    }

    var currentRows: [AppProgressRow] { lock.lock(); defer { lock.unlock() }; return rows }
    var currentSequence: Int { lock.lock(); defer { lock.unlock() }; return sequence }

    // MARK: Atomic write (caller holds the lock)

    private func writeLocked() {
        sequence += 1
        let document = AppProgressDocument(version: AppProgressDocument.currentVersion, session: session, sequence: sequence,
                                           finished: finished, rows: rows, note: note)
        guard let data = try? JSONEncoder().encode(document), data.count <= AppProgressDocument.maxBytes else { return }
        let final = path
        let temporary = directory + "/." + session + "." + UUID().uuidString + ".tmp"
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { warnOnce(); return }
        var ok = fchmod(fd, 0o644) == 0
        if ok && getuid() == 0 { ok = fchown(fd, 0, 0) == 0 }
        if ok {
            ok = data.withUnsafeBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return false }
                var offset = 0
                while offset < raw.count {
                    let written = Darwin.write(fd, base + offset, raw.count - offset)
                    if written <= 0 { return false }
                    offset += written
                }
                return true
            }
        }
        if ok { ok = fsync(fd) == 0 }
        close(fd)
        if ok { ok = rename(temporary, final) == 0 }
        if !ok { unlink(temporary); warnOnce() }
    }

    private func warnOnce() {
        guard !warned else { return }
        warned = true
        cliLog("[Apps] The progress file could not be written; the progress window may show that PUSH stopped responding")
    }
}
