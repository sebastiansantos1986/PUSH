// PUSH - Proactive Update Scheduling Helper
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// App-update progress shared by push-cli (writer, root) and push-ui (reader, the
// logged-in user). After the user chooses Update / Quit & update, push-ui keeps its
// window open and shows what push-cli is doing. The channel is one way:
//
//   push-cli (root) writes  /Library/Management/PUSH/progress/<session>.json
//                           folder root:wheel 0755, file root:wheel 0644,
//                           written to a temporary name and renamed (atomic).
//   push-ui (user) reads it with OwnedFileRead (O_NOFOLLOW, regular file, owner
//                           root, one link, not group/other-writable, size cap),
//                           checks the session ID and a rising sequence number,
//                           and only ever DISPLAYS what it read.
//
// The document holds app ids, names, versions, states, a percentage and short
// messages. Never paths, commands or anything push-ui could act on.

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Safe reading of small files written by another account

/// Reads a small file written by another account without trusting the path:
/// O_NOFOLLOW (no symlink), O_NONBLOCK (a FIFO cannot hang the reader), then fstat
/// on the opened descriptor (regular file, owner, single link, size, and optionally
/// not writable by group or others) and at most maxBytes + 1 bytes read from that
/// descriptor (so /dev/zero-style or growing files cannot exhaust memory).
/// push-cli uses it for push-ui receipts; push-ui uses it for root's progress file.
enum OwnedFileRead {
    static func read(_ path: String, ownerUID: UInt32, maxBytes: Int, rejectGroupOrOtherWritable: Bool = false) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == ownerUID,
              info.st_nlink == 1, info.st_size >= 0, Int(info.st_size) <= maxBytes else { return nil }
        if rejectGroupOrOtherWritable && (info.st_mode & 0o022) != 0 { return nil }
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

// MARK: - Document

/// What one row of the progress window says.
enum AppProgressState: String, Codable, CaseIterable {
    case waiting, quitting, downloading, verifying, installing
    case done          // updated, or the download was not newer ("Already up to date")
    case skippedOpen   // the app is open; PUSH never force-quits
    case skipped       // not updated for another reason (policy changed, retry later)
    case failed        // something failed; the app was left as it was or restored

    var isFinal: Bool { [.done, .skippedOpen, .skipped, .failed].contains(self) }
    /// Rows move forward only: waiting/quitting → downloading → verifying → installing → final.
    var rank: Int {
        switch self {
        case .waiting, .quitting: return 0
        case .downloading: return 1
        case .verifying: return 2
        case .installing: return 3
        case .done, .skippedOpen, .skipped, .failed: return 4
        }
    }
}

struct AppProgressRow: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var from: String
    var to: String
    var state: AppProgressState
    /// 0...100 while downloading when the size is known; nil = indeterminate.
    var percent: Int?
    /// One short line (a failure reason, "Already up to date"). Never a path.
    var message: String?
}

struct AppProgressDocument: Codable, Equatable {
    static let currentVersion = 1
    static let maxBytes = 16_384
    var version: Int
    var session: String
    /// Rises with every write (including heartbeats); the reader ignores anything
    /// that does not go up.
    var sequence: Int
    var finished: Bool
    var rows: [AppProgressRow]
    /// One short closing line ("Microsoft Outlook is open again.").
    var note: String?
}

// MARK: - Paths

enum AppProgressPaths {
    /// Root-owned 0755 folder; files in it are root-owned 0644.
    static let directory = "/Library/Management/PUSH/progress"
    /// Session IDs are UUIDs: nothing else can reach a path.
    static func isValidSession(_ session: String) -> Bool {
        guard session.count == 36, let uuid = UUID(uuidString: session) else { return false }
        return uuid.uuidString.lowercased() == session.lowercased()
    }
    static func file(session: String, directory: String = AppProgressPaths.directory) -> String? {
        guard isValidSession(session) else { return nil }
        return directory + "/" + session.uppercased() + ".json"
    }
    /// The folder itself must be a real folder owned by `ownerUID` (root in
    /// production) and not writable by group or others, and so must the file.
    static func readTrusted(session: String, directory: String = AppProgressPaths.directory, ownerUID: UInt32 = 0) -> Data? {
        guard let path = file(session: session, directory: directory) else { return nil }
        var info = stat()
        guard lstat(directory, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == ownerUID, (info.st_mode & 0o022) == 0 else { return nil }
        return OwnedFileRead.read(path, ownerUID: ownerUID, maxBytes: AppProgressDocument.maxBytes, rejectGroupOrOtherWritable: true)
    }
}

// MARK: - Short text

enum AppProgressText {
    static let maxMessage = 140
    static let genericFailure = "Couldn't finish — details are in the PUSH log"
    static let notUpdated = "Not updated — PUSH tries again later"
    static let alreadyCurrent = "Already up to date"

    static func hasControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let value = scalar.value
            return value < 32 || value == 127 || (value >= 0x80 && value <= 0x9F) || scalar.properties.generalCategory == .format
        }
    }
    static func looksLikePath(_ text: String) -> Bool {
        text.contains("/") || text.contains("\\") || text.contains("~")
    }
    /// One short display line for the window; anything that looks like a path or a
    /// command becomes a generic line (the full text stays in the PUSH log).
    static func shortReason(_ text: String?, fallback: String = AppProgressText.genericFailure) -> String {
        guard let text else { return fallback }
        var scalars = String.UnicodeScalarView()
        var lastSpace = true
        for scalar in text.unicodeScalars {
            let value = scalar.value
            let control = value < 32 || value == 127 || (value >= 0x80 && value <= 0x9F)
            let blank = control || scalar.properties.generalCategory == .format || CharacterSet.whitespacesAndNewlines.contains(scalar)
            if blank {
                if !lastSpace { scalars.append(" ") }
                lastSpace = true
            } else {
                scalars.append(scalar)
                lastSpace = false
            }
        }
        var line = String(scalars).trimmingCharacters(in: .whitespaces)
        if line.isEmpty || looksLikePath(line) { return fallback }
        if line.count > 100 { line = String(line.prefix(99)) + "…" }
        return line
    }
}

// MARK: - Initial rows

enum AppProgressRows {
    /// The rows for the apps shown in a prompt. Open apps in the grouped prompt are
    /// not updated by it; the single-app quit prompt's app has just quit.
    static func initial(_ notices: [AppUpdateNotice], mode: AppPromptMode) -> [AppProgressRow] {
        notices.prefix(AppUpdatePromptPolicy.maxPerPrompt).map { notice in
            AppProgressRow(id: notice.id, name: notice.name, from: notice.installed, to: notice.target,
                           state: mode != .quit && notice.isOpen ? .skippedOpen : .waiting, percent: nil, message: nil)
        }
    }
}

// MARK: - Validation

enum AppProgressValidator {
    static let maxRows = AppUpdatePromptPolicy.maxPerPrompt

    static func validVersion(_ text: String) -> Bool { AppVersion(text) != nil || text == "latest" }

    static func validRow(_ row: AppProgressRow) -> Bool {
        guard AppCatalogValidator.isValidID(row.id), !row.name.isEmpty, row.name.count <= 80, !AppProgressText.hasControl(row.name),
              row.from.count <= 64, row.to.count <= 64, validVersion(row.from), validVersion(row.to) else { return false }
        if let percent = row.percent {
            guard row.state == .downloading, (0...100).contains(percent) else { return false }
        }
        if let message = row.message {
            guard !message.isEmpty, message.count <= AppProgressText.maxMessage, !AppProgressText.hasControl(message), !AppProgressText.looksLikePath(message) else { return false }
        }
        return true
    }

    /// The document, or nil when it is oversized, malformed, from another session or
    /// carries anything outside the allowed shape. Sequence order is checked by the tracker.
    static func decode(_ data: Data, session: String) -> AppProgressDocument? {
        guard data.count <= AppProgressDocument.maxBytes, AppProgressPaths.isValidSession(session),
              let document = try? JSONDecoder().decode(AppProgressDocument.self, from: data) else { return nil }
        guard document.version == AppProgressDocument.currentVersion,
              document.session.lowercased() == session.lowercased(),
              document.sequence >= 1, document.sequence <= 1_000_000_000,
              (1...maxRows).contains(document.rows.count),
              Set(document.rows.map(\.id)).count == document.rows.count,
              document.rows.allSatisfy(validRow) else { return nil }
        if let note = document.note {
            guard !note.isEmpty, note.count <= AppProgressText.maxMessage, !AppProgressText.hasControl(note), !AppProgressText.looksLikePath(note) else { return nil }
        }
        if document.finished && !document.rows.allSatisfy({ $0.state.isFinal }) { return nil }
        return document
    }
}

// MARK: - Row state machine

enum AppProgressMachine {
    /// A row never moves backwards and a final state never changes. Staying in the
    /// same non-final state is allowed (download percentage updates).
    static func canMove(from old: AppProgressState, to new: AppProgressState) -> Bool {
        if old.isFinal { return old == new }
        return new.rank >= old.rank
    }
}

// MARK: - Reader-side tracking (push-ui)

struct AppProgressTracker: Equatable {
    /// push-cli rewrites the file at least every `AppProgressHeartbeat.seconds`; no
    /// new sequence for this long means it died or hung.
    static let stallSeconds: TimeInterval = 180

    enum Ingest: Equatable { case accepted, ignoredMissing, ignoredMalformed, ignoredOldSequence, ignoredRows, ignoredAfterEnd }

    let session: String
    let stallSeconds: TimeInterval
    private(set) var sequence = 0
    private(set) var rows: [AppProgressRow]
    private(set) var finished = false
    private(set) var stalled = false
    private(set) var note: String?
    private(set) var lastAdvance: Date
    /// The row that was installing when the writer went quiet, if any.
    private(set) var stalledWhileInstalling: String?

    init(session: String, rows: [AppProgressRow], startedAt: Date, stallSeconds: TimeInterval = AppProgressTracker.stallSeconds) {
        self.session = session
        self.rows = rows
        self.lastAdvance = startedAt
        self.stallSeconds = stallSeconds
    }

    /// Feeds one read of the progress file (nil when it is missing or unreadable).
    @discardableResult
    mutating func ingest(_ data: Data?, now: Date) -> Ingest {
        guard !finished else { return .ignoredAfterEnd }
        guard let data else { return .ignoredMissing }
        guard let document = AppProgressValidator.decode(data, session: session) else { return .ignoredMalformed }
        guard document.sequence > sequence else { return .ignoredOldSequence }
        // The set of apps is fixed by the prompt the user answered.
        guard Set(document.rows.map(\.id)) == Set(rows.map(\.id)) else { return .ignoredRows }
        sequence = document.sequence
        lastAdvance = now
        stalled = false
        stalledWhileInstalling = nil
        for incoming in document.rows {
            guard let index = rows.firstIndex(where: { $0.id == incoming.id }) else { continue }
            if AppProgressMachine.canMove(from: rows[index].state, to: incoming.state) {
                var updated = incoming
                updated.name = rows[index].name
                rows[index] = updated
            }
        }
        if document.finished {
            // Anything the writer left unfinished is shown as not updated.
            for index in rows.indices where !rows[index].state.isFinal {
                rows[index].state = .skipped
                rows[index].percent = nil
                rows[index].message = AppProgressText.notUpdated
            }
            finished = true
            note = document.note
        }
        return .accepted
    }

    /// True when this call detected the stall.
    @discardableResult
    mutating func tick(now: Date) -> Bool {
        guard !finished, !stalled else { return false }
        guard now.timeIntervalSince(lastAdvance) > stallSeconds else { return false }
        stalled = true
        stalledWhileInstalling = rows.first(where: { $0.state == .installing })?.name
        return true
    }

    /// The user may hide the window unless an app is being swapped right now.
    var closeAllowed: Bool { finished || stalled || !rows.contains { $0.state == .installing } }
    var isOver: Bool { finished || stalled }
}

// MARK: - Wording

enum AppProgressWording {
    static let stoppedTitle = "PUSH stopped responding"
    static let stoppedDetail = "Your apps were left as they were."
    static func stoppedWhileInstalling(_ name: String) -> String {
        "PUSH stopped while installing " + name + ". If " + name + " doesn't open, contact IT."
    }
    static let finishingTooltip = "Finishing the update…"
    static let hideTooltip = "Hide — updates keep going and this window comes back when they finish"
    static let runningFootnote = "You can keep working. Hide this window if you like — it comes back when the updates finish."
    static let installingFootnote = "Finishing the update… this window can't be closed for a moment."

    static func runningTitle(_ rows: [AppProgressRow]) -> String {
        let updating = rows.filter { $0.state != .skippedOpen }
        if updating.count == 1, let only = updating.first { return "Updating " + only.name }
        return "Updating \(updating.count) apps"
    }
    static func finalTitle(_ rows: [AppProgressRow]) -> String {
        let done = rows.filter { $0.state == .done }.count
        if done == rows.count { return "All done" }
        return "Updated \(done) of \(rows.count)"
    }
    static func finalDetail(_ rows: [AppProgressRow], note: String?) -> String {
        let updated = rows.filter { $0.state == .done && $0.message == nil }.count
        let current = rows.filter { $0.state == .done && $0.message != nil }.count
        let open = rows.filter { $0.state == .skippedOpen }.count
        let skipped = rows.filter { $0.state == .skipped }.count
        let failed = rows.filter { $0.state == .failed }.count
        var parts: [String] = []
        if updated > 0 { parts.append("\(updated) updated") }
        if current > 0 { parts.append("\(current) already up to date") }
        if open > 0 { parts.append("\(open) open — quit to update later") }
        if skipped > 0 { parts.append("\(skipped) not updated") }
        if failed > 0 {
            parts.append(rows.count == 1 ? "Not updated — left as it was. PUSH will try again later"
                                         : "\(failed) failed — left as they were; PUSH will try again later")
        }
        let line = parts.joined(separator: " · ")
        guard let note, !note.isEmpty else { return line }
        return line.isEmpty ? note : line + ". " + note
    }
    /// The status text of one row.
    static func label(_ row: AppProgressRow) -> String {
        switch row.state {
        case .waiting: return "Waiting"
        case .quitting: return "Quitting…"
        case .downloading: return row.percent.map { "Downloading \($0)%" } ?? "Downloading…"
        case .verifying: return "Verifying"
        case .installing: return "Installing"
        case .done: return row.message ?? "Done"
        case .skippedOpen: return "Open — skipped"
        case .skipped: return row.message ?? "Not updated"
        case .failed: return "Failed" + (row.message.map { " — " + $0 } ?? "")
        }
    }
}

// MARK: - Writer timing (push-cli)

enum AppProgressHeartbeat {
    /// The writer rewrites the file this often even when nothing changed, so a
    /// long installer step is never mistaken for a stall.
    static let seconds: TimeInterval = 15
}

enum AppProgressThrottle {
    /// Download progress is written at most twice a second and only when the
    /// shown percentage changes (or the size becomes known).
    static func shouldWrite(lastPercent: Int?, newPercent: Int?, lastWrite: Date, now: Date) -> Bool {
        if lastPercent == nil && newPercent != nil { return true }
        guard newPercent != lastPercent else { return false }
        if newPercent == 100 { return true }
        return now.timeIntervalSince(lastWrite) >= 0.5
    }
    static func percent(written: Int64, expected: Int64) -> Int? {
        guard expected > 0, written >= 0 else { return nil }
        return Int(min(100, max(0, (Double(written) / Double(expected)) * 100)))
    }
}

// MARK: - Receipt hand-off

enum AppProgressHandoff {
    /// push-ui writes the session it will follow into its receipt; only then does
    /// push-cli rely on the window instead of a separate "updated" toast.
    static func windowShowsResult(receipt: PopupResultReceipt?, session: String?) -> Bool {
        guard let receipt, let session, AppProgressPaths.isValidSession(session), let echoed = receipt.progressSession else { return false }
        guard receipt.code == AppPromptCode.update || receipt.code == AppPromptCode.quitAndUpdate else { return false }
        return echoed.lowercased() == session.lowercased()
    }
    /// The separate completion toast is for quiet / no-window updates only.
    static func showDoneToast(progressWindowShown: Bool) -> Bool { !progressWindowShown }
}

// MARK: - Simulation (push-cli apps preview progress)

/// A fake run on fake timings for the preview. Nothing is downloaded or installed.
enum AppProgressSimulation {
    enum Kind: String { case normal, stalled }

    /// The document at `elapsed` seconds, or nil once a stalled run has gone quiet.
    static func document(_ kind: Kind, session: String, base: [AppProgressRow], elapsed: TimeInterval) -> AppProgressDocument? {
        var rows = base
        let active = rows.indices.filter { rows[$0].state != .skippedOpen }
        // Each app: 6 s download, 1.5 s verifying, 2 s installing.
        let slot: TimeInterval = 9.5
        if kind == .stalled && elapsed > 4 { return nil }
        for (order, index) in active.enumerated() {
            let start = 1 + Double(order) * slot
            let t = elapsed - start
            if t < 0 { rows[index].state = .waiting; continue }
            if t < 6 {
                rows[index].state = .downloading
                // The middle app has no known size: indeterminate.
                rows[index].percent = order == 1 ? nil : Int(min(100, (t / 6) * 100))
            } else if t < 7.5 {
                rows[index].state = .verifying
            } else if t < 9.5 {
                rows[index].state = .installing
            } else if order == 2 {
                rows[index].state = .failed
                rows[index].message = "The download didn't match the publisher's signature"
            } else {
                rows[index].state = .done
            }
        }
        let finished = rows.allSatisfy { $0.state.isFinal }
        let sequence = max(1, Int(elapsed * 2))
        return AppProgressDocument(version: AppProgressDocument.currentVersion, session: session, sequence: sequence, finished: finished, rows: rows, note: nil)
    }
}
