// PUSH - Proactive Update Scheduling Helper
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// The app-update progress window: progress file format and validation, the row
// state machine, receipt-before-exit hand-off, stalled-writer detection, the
// writer's atomic files and the toast suppression. Fake Acme data in a scratch
// folder; nothing is shown, downloaded or installed.

import Foundation
import Darwin

func runAppProgressChecks(scratch: URL, _ check: (Bool, String) -> Void) {
    let session = "0F1E2D3C-4B5A-4978-8695-A4B3C2D1E0F9"
    let other = "11111111-2222-4333-8444-555555555555"
    func row(_ id: String, _ state: AppProgressState, percent: Int? = nil, message: String? = nil) -> AppProgressRow {
        AppProgressRow(id: id, name: id == "acme-notes" ? "Acme Notes" : "Acme Widget", from: "1.0", to: "1.1", state: state, percent: percent, message: message)
    }
    func doc(_ rows: [AppProgressRow], sequence: Int, finished: Bool = false, session s: String = session, note: String? = nil) -> AppProgressDocument {
        AppProgressDocument(version: 1, session: s, sequence: sequence, finished: finished, rows: rows, note: note)
    }
    func bytes(_ d: AppProgressDocument) -> Data { (try? JSONEncoder().encode(d)) ?? Data() }
    let base = [row("acme-widget", .waiting), row("acme-notes", .waiting)]

    // MARK: Format and validation
    check(AppProgressPaths.isValidSession(session) && !AppProgressPaths.isValidSession("../etc") && !AppProgressPaths.isValidSession(""), "progress sessions are UUIDs only")
    check(AppProgressPaths.file(session: "../../x") == nil && AppProgressPaths.file(session: session) == "/Library/Management/PUSH/progress/" + session + ".json",
          "the progress path is derived from a valid session ID only")
    check(AppProgressValidator.decode(bytes(doc(base, sequence: 1)), session: session) != nil, "a well-formed progress document is accepted")
    check(AppProgressValidator.decode(bytes(doc(base, sequence: 1, session: other)), session: session) == nil, "a document from another session is ignored")
    check(AppProgressValidator.decode(Data("{\"version\":1,".utf8), session: session) == nil, "malformed JSON is ignored")
    check(AppProgressValidator.decode(Data(repeating: 32, count: AppProgressDocument.maxBytes + 1), session: session) == nil, "an oversized document is ignored before parsing")
    var badVersion = doc(base, sequence: 1); badVersion.version = 2
    check(AppProgressValidator.decode(bytes(badVersion), session: session) == nil, "an unknown progress format version is ignored")
    check(AppProgressValidator.decode(bytes(doc([row("acme-widget", .waiting, percent: 40)], sequence: 1)), session: session) == nil, "a percentage outside Downloading is ignored")
    check(AppProgressValidator.decode(bytes(doc([row("acme-widget", .downloading, percent: 140)], sequence: 1)), session: session) == nil, "a percentage over 100 is ignored")
    check(AppProgressValidator.decode(bytes(doc([row("acme-widget", .failed, message: "see /Applications/Acme Widget.app")], sequence: 1)), session: session) == nil, "messages that contain a path are refused")
    check(AppProgressValidator.decode(bytes(doc([row("acme-widget", .failed, message: "bad\u{202E}text")], sequence: 1)), session: session) == nil, "messages with control or bidi characters are refused")
    check(AppProgressValidator.decode(bytes(doc([row("Acme Widget!", .waiting)], sequence: 1)), session: session) == nil, "app ids must be catalog-shaped")
    check(AppProgressValidator.decode(bytes(doc([row("acme-widget", .waiting), row("acme-widget", .waiting)], sequence: 1)), session: session) == nil, "duplicate rows are refused")
    let four = ["acme-a", "acme-b", "acme-c", "acme-d"].map { AppProgressRow(id: $0, name: "Acme", from: "1.0", to: "1.1", state: .waiting, percent: nil, message: nil) }
    check(AppProgressValidator.decode(bytes(doc(four, sequence: 1)), session: session) == nil, "a document never has more rows than a prompt")
    check(AppProgressValidator.decode(bytes(doc(base, sequence: 1, finished: true)), session: session) == nil, "a finished document must have only final rows")
    check(AppProgressValidator.decode(bytes(doc(base, sequence: 0)), session: session) == nil, "sequence numbers start at 1")
    var json = String(decoding: bytes(doc(base, sequence: 1)), as: UTF8.self)
    json = json.replacingOccurrences(of: "\"waiting\"", with: "\"rm -rf\"")
    check(AppProgressValidator.decode(Data(json.utf8), session: session) == nil, "unknown states are refused")

    // MARK: Safe reading: owner, mode, links
    let folder = scratch.appendingPathComponent("progress-read")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
    let me = getuid()
    let file = folder.appendingPathComponent(session + ".json")
    FileManager.default.createFile(atPath: file.path, contents: bytes(doc(base, sequence: 1)), attributes: [.posixPermissions: 0o644])
    check(AppProgressPaths.readTrusted(session: session, directory: folder.path, ownerUID: me) != nil, "the progress file is read through the safe reader")
    check(AppProgressPaths.readTrusted(session: session, directory: folder.path, ownerUID: me &+ 1) == nil, "a progress file with the wrong owner is ignored (production requires root)")
    chmod(file.path, 0o666)
    check(AppProgressPaths.readTrusted(session: session, directory: folder.path, ownerUID: me) == nil, "a group- or world-writable progress file is ignored")
    chmod(file.path, 0o644)
    chmod(folder.path, 0o777)
    check(AppProgressPaths.readTrusted(session: session, directory: folder.path, ownerUID: me) == nil, "a progress folder others can write to is not trusted")
    chmod(folder.path, 0o755)
    let linked = folder.appendingPathComponent(other + ".json")
    symlink(file.path, linked.path)
    check(AppProgressPaths.readTrusted(session: other, directory: folder.path, ownerUID: me) == nil, "a symlinked progress file is refused (O_NOFOLLOW)")
    let big = folder.appendingPathComponent("22222222-3333-4444-8555-666666666666.json")
    FileManager.default.createFile(atPath: big.path, contents: Data(repeating: 32, count: AppProgressDocument.maxBytes + 1), attributes: [.posixPermissions: 0o644])
    check(AppProgressPaths.readTrusted(session: "22222222-3333-4444-8555-666666666666", directory: folder.path, ownerUID: me) == nil, "an oversized progress file is refused before reading")

    // MARK: Row state machine
    check(AppProgressMachine.canMove(from: .waiting, to: .downloading) && AppProgressMachine.canMove(from: .downloading, to: .downloading)
          && AppProgressMachine.canMove(from: .downloading, to: .verifying) && AppProgressMachine.canMove(from: .verifying, to: .installing)
          && AppProgressMachine.canMove(from: .installing, to: .done) && AppProgressMachine.canMove(from: .quitting, to: .waiting),
          "rows move forward through Waiting, Downloading, Verifying, Installing and a final state")
    check(!AppProgressMachine.canMove(from: .installing, to: .downloading) && !AppProgressMachine.canMove(from: .verifying, to: .waiting),
          "rows never move backwards")
    for final in [AppProgressState.done, .skippedOpen, .skipped, .failed] {
        check(!AppProgressMachine.canMove(from: final, to: .installing) && !AppProgressMachine.canMove(from: final, to: .waiting)
              && AppProgressMachine.canMove(from: final, to: final), "final state \(final.rawValue) never changes")
    }
    check(!AppProgressMachine.canMove(from: .done, to: .failed) && !AppProgressMachine.canMove(from: .failed, to: .done), "a finished app is never re-labelled")

    // MARK: Tracker: sequence, rows, merge
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var tracker = AppProgressTracker(session: session, rows: base, startedAt: start)
    check(tracker.ingest(nil, now: start) == .ignoredMissing, "no file yet is not an error")
    check(tracker.ingest(bytes(doc([row("acme-widget", .downloading, percent: 10), row("acme-notes", .waiting)], sequence: 5)), now: start.addingTimeInterval(1)) == .accepted
          && tracker.rows[0].percent == 10, "progress is shown as it arrives")
    check(tracker.ingest(bytes(doc([row("acme-widget", .downloading, percent: 90), row("acme-notes", .waiting)], sequence: 4)), now: start.addingTimeInterval(2)) == .ignoredOldSequence
          && tracker.rows[0].percent == 10, "a sequence going backwards is ignored")
    check(tracker.ingest(bytes(doc([row("acme-widget", .downloading, percent: 90), row("acme-notes", .waiting)], sequence: 5)), now: start.addingTimeInterval(2)) == .ignoredOldSequence,
          "a repeated sequence is ignored")
    check(tracker.ingest(bytes(doc([row("acme-widget", .waiting), row("acme-other", .waiting)], sequence: 6)), now: start.addingTimeInterval(2)) == .ignoredRows,
          "a document listing other apps than the prompt is ignored")
    check(tracker.ingest(bytes(doc(base, sequence: 7, session: other)), now: start.addingTimeInterval(2)) == .ignoredMalformed, "a session mismatch is ignored by the tracker")
    _ = tracker.ingest(bytes(doc([row("acme-widget", .done), row("acme-notes", .installing)], sequence: 8)), now: start.addingTimeInterval(3))
    _ = tracker.ingest(bytes(doc([row("acme-widget", .downloading, percent: 5), row("acme-notes", .installing)], sequence: 9)), now: start.addingTimeInterval(4))
    check(tracker.rows[0].state == .done, "a row that is done stays done even if a later document says otherwise")
    check(!tracker.closeAllowed, "the window cannot be closed while an app is being swapped")
    _ = tracker.ingest(bytes(doc([row("acme-widget", .done), row("acme-notes", .failed, message: "Rolled back")], sequence: 10, finished: true, note: "Acme Notes is open again.")), now: start.addingTimeInterval(5))
    check(tracker.finished && tracker.closeAllowed && tracker.note == "Acme Notes is open again.", "the final document ends the run and allows Done")
    check(tracker.ingest(bytes(doc(base, sequence: 11)), now: start.addingTimeInterval(6)) == .ignoredAfterEnd, "nothing changes after the final document")
    check(AppProgressWording.finalTitle(tracker.rows) == "Updated 1 of 2" && AppProgressWording.finalDetail(tracker.rows, note: tracker.note).contains("1 failed"),
          "a partial run says Updated N of M with a summary")
    check(AppProgressWording.finalTitle([row("acme-widget", .done), row("acme-notes", .done, message: AppProgressText.alreadyCurrent)]) == "All done", "a complete run says All done")
    check(AppProgressWording.runningTitle(base) == "Updating 2 apps" && AppProgressWording.runningTitle([row("acme-widget", .waiting), row("acme-notes", .skippedOpen)]) == "Updating Acme Widget",
          "the header names the number of apps being updated")
    check(AppProgressWording.label(row("acme-widget", .downloading, percent: 42)) == "Downloading 42%" && AppProgressWording.label(row("acme-widget", .downloading)) == "Downloading…"
          && AppProgressWording.label(row("acme-widget", .skippedOpen)) == "Open — skipped" && AppProgressWording.label(row("acme-widget", .failed, message: "Rolled back")) == "Failed — Rolled back",
          "row labels match the design")

    // MARK: Stalled writer
    var quiet = AppProgressTracker(session: session, rows: base, startedAt: start)
    _ = quiet.ingest(bytes(doc([row("acme-widget", .installing), row("acme-notes", .waiting)], sequence: 1)), now: start)
    check(!quiet.tick(now: start.addingTimeInterval(179)) && !quiet.stalled, "under three minutes without progress is not a stall")
    _ = quiet.ingest(bytes(doc([row("acme-widget", .installing), row("acme-notes", .waiting)], sequence: 2)), now: start.addingTimeInterval(170))
    check(!quiet.tick(now: start.addingTimeInterval(300)) && !quiet.stalled, "a heartbeat (same rows, higher sequence) resets the stall clock")
    _ = quiet.ingest(bytes(doc([row("acme-widget", .installing), row("acme-notes", .waiting)], sequence: 2)), now: start.addingTimeInterval(200))
    check(quiet.tick(now: start.addingTimeInterval(351)) && quiet.stalled && quiet.stalledWhileInstalling == "Acme Widget" && quiet.closeAllowed,
          "no new sequence for over three minutes is a stall; the window can then be closed")
    _ = quiet.ingest(bytes(doc([row("acme-widget", .done), row("acme-notes", .waiting)], sequence: 3)), now: start.addingTimeInterval(360))
    check(!quiet.stalled, "a writer that comes back clears the stall")
    var never = AppProgressTracker(session: session, rows: base, startedAt: start)
    check(never.tick(now: start.addingTimeInterval(181)) && never.stalledWhileInstalling == nil, "a writer that never starts is detected too")
    var finishedRun = AppProgressTracker(session: session, rows: base, startedAt: start)
    _ = finishedRun.ingest(bytes(doc([row("acme-widget", .done), row("acme-notes", .done)], sequence: 1, finished: true)), now: start)
    check(!finishedRun.tick(now: start.addingTimeInterval(3600)), "a finished run never turns into a stall")
    check(AppProgressWording.stoppedTitle == "PUSH stopped responding" && AppProgressWording.stoppedDetail == "Your apps were left as they were.", "stall wording")

    // MARK: Receipt before exit
    let uiSession = "push-ui-session-" + UUID().uuidString
    let handoff = PopupResultReceipt(version: 1, session: uiSession, code: 0, progressSession: session)
    let handoffBytes = (try? JSONEncoder().encode(handoff)) ?? Data()
    let decoded = PopupResultReceipt.decodeReceipt(handoffBytes, session: uiSession)
    check(decoded?.code == 0 && decoded?.progressSession == session, "a receipt can name the progress session the window will follow")
    check(PopupResultReceipt.decode(handoffBytes, session: uiSession) == 0, "the progress session never changes the recorded choice")
    let legacy = Data("{\"version\":1,\"session\":\"\(uiSession)\",\"code\":0}".utf8)
    check(PopupResultReceipt.decodeReceipt(legacy, session: uiSession)?.progressSession == nil && PopupResultReceipt.decode(legacy, session: uiSession) == 0,
          "receipts from earlier push-ui builds still decode")
    let forged = Data("{\"version\":1,\"session\":\"\(uiSession)\",\"code\":0,\"progressSession\":\"../../etc\"}".utf8)
    check(PopupResultReceipt.decodeReceipt(forged, session: uiSession)?.progressSession == nil && PopupResultReceipt.decode(forged, session: uiSession) == 0,
          "an unusable progress session is dropped, the choice is kept")
    check(PopupSessionPolicy.decision(visible: true, receipt: 0, launcherFailure: false, startupExpired: false, responseExpired: false) == .finish(0),
          "the controller proceeds as soon as the receipt exists, while push-ui is still running")
    check(PopupSessionPolicy.decision(visible: true, receipt: nil, launcherFailure: false, startupExpired: false, responseExpired: true) == .finish(100)
          && PopupSessionPolicy.decision(visible: false, receipt: nil, launcherFailure: false, startupExpired: true, responseExpired: false) == .finish(103),
          "codes 100 and 103 keep their meaning for every popup")
    check(AppProgressHandoff.windowShowsResult(receipt: decoded, session: session), "the window shows the result when push-ui echoed this session")
    check(!AppProgressHandoff.windowShowsResult(receipt: decoded, session: other) && !AppProgressHandoff.windowShowsResult(receipt: nil, session: session)
          && !AppProgressHandoff.windowShowsResult(receipt: PopupResultReceipt(version: 1, session: uiSession, code: 0), session: session),
          "another session, no receipt or an older push-ui means no progress window")
    check(!AppProgressHandoff.windowShowsResult(receipt: PopupResultReceipt(version: 1, session: uiSession, code: 1, progressSession: session), session: session)
          && AppProgressHandoff.windowShowsResult(receipt: PopupResultReceipt(version: 1, session: uiSession, code: 8, progressSession: session), session: session),
          "only Update and Quit & update hand off to the progress window")

    // MARK: Toast suppression
    check(!AppProgressHandoff.showDoneToast(progressWindowShown: true), "no separate updated toast when the progress window showed the result")
    check(AppProgressHandoff.showDoneToast(progressWindowShown: false), "quiet and no-window updates still get the toast")

    // MARK: Writer (root side; here in a scratch folder as the test user)
    let writeFolder = scratch.appendingPathComponent("progress-write")
    if let writer = AppProgressWriter(rows: AppProgressRows.initial([
        AppUpdateNotice(id: "acme-widget", name: "Acme Widget", installed: "1.0", target: "1.1", deadline: ""),
        AppUpdateNotice(id: "acme-notes", name: "Acme Notes", installed: "2.0", target: "2.1", deadline: "", open: true)], mode: .prompt),
        session: session, directory: writeFolder.path) {
        var info = stat()
        check(lstat(writeFolder.path, &info) == 0 && (info.st_mode & 0o7777) == 0o755, "the progress folder is 0755")
        check(writer.currentRows[1].state == .skippedOpen && writer.currentRows[0].state == .waiting, "open apps in the grouped prompt start as Open — skipped")
        writer.begin()
        let path = writer.path
        check(lstat(path, &info) == 0 && (info.st_mode & 0o7777) == 0o644 && info.st_nlink == 1, "the progress file is 0644 and a single regular file")
        writer.step("acme-widget", .downloading(written: 10, expected: 100))
        writer.step("acme-widget", .downloading(written: 11, expected: 100))
        let afterThrottle = writer.currentSequence
        writer.step("acme-widget", .verifying)
        writer.step("acme-widget", .installing)
        writer.step("acme-widget", .downloading(written: 50, expected: 100))
        check(writer.currentRows[0].state == .installing && writer.currentSequence == afterThrottle + 2, "the writer never moves a row backwards and throttles download percentages")
        var reader = AppProgressTracker(session: session, rows: writer.currentRows, startedAt: Date())
        check(reader.ingest(AppProgressPaths.readTrusted(session: session, directory: writeFolder.path, ownerUID: me), now: Date()) == .accepted, "push-ui accepts what push-cli wrote")
        writer.record("acme-widget", result: .failed, detail: "Update failed; the previous copy is kept at /Applications/.push-update-1/Acme Widget.app")
        check(writer.currentRows[0].message == AppProgressText.genericFailure, "failure details with paths never reach the window")
        writer.finish(note: "Acme Widget is open again.")
        let finalData = AppProgressPaths.readTrusted(session: session, directory: writeFolder.path, ownerUID: me)
        let final = finalData.flatMap { AppProgressValidator.decode($0, session: session) }
        check(final?.finished == true && final?.rows.allSatisfy({ $0.state.isFinal }) == true && final?.note == "Acme Widget is open again.", "the final document is complete and valid")
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: writeFolder.path)) ?? []).filter { $0.hasSuffix(".tmp") }
        check(leftovers.isEmpty, "atomic writes leave no temporary files")
        writer.discard()
        check(lstat(path, &info) != 0, "discard removes a progress file nobody follows")
    } else { check(false, "the progress writer prepares a scratch folder") }
    let marked = AppProgressRow(id: "acme-chat", name: "\u{200E}Acme Chat", from: "1.0", to: "1.1", state: .waiting, percent: nil, message: nil)
    if let bidi = AppProgressWriter(rows: [marked], session: other, directory: writeFolder.path) {
        bidi.begin()
        let written = AppProgressPaths.readTrusted(session: other, directory: writeFolder.path, ownerUID: me).flatMap { AppProgressValidator.decode($0, session: other) }
        check(written?.rows.first?.name == "Acme Chat", "an app name with a bidi mark still gives a valid progress document")
        bidi.discard()
    } else { check(false, "the progress writer accepts an app name with a bidi mark") }
    check(AppProgressWriter.finalState(.current, detail: nil).1 == AppProgressText.alreadyCurrent && AppProgressWriter.finalState(.open, detail: nil).0 == .skippedOpen
          && AppProgressWriter.finalState(.deferred, detail: "x").0 == .skipped && AppProgressWriter.finalState(.updated(from: "1.0", to: "1.1"), detail: nil).0 == .done,
          "update results map to final row states")
    check(AppProgressThrottle.shouldWrite(lastPercent: nil, newPercent: 3, lastWrite: Date(), now: Date())
          && !AppProgressThrottle.shouldWrite(lastPercent: 3, newPercent: 4, lastWrite: start, now: start.addingTimeInterval(0.2))
          && AppProgressThrottle.shouldWrite(lastPercent: 3, newPercent: 4, lastWrite: start, now: start.addingTimeInterval(0.6))
          && AppProgressThrottle.percent(written: 5, expected: -1) == nil, "download progress is throttled and unknown sizes stay indeterminate")
    check(AppProgressText.shortReason("Server answered HTTP 503.") == "Server answered HTTP 503." && AppProgressText.shortReason("line one\nline two") == "line one line two",
          "short reasons are one line")

    // MARK: Simulation (preview)
    let simRows = AppProgressRows.initial(AppUpdateNotice.examples, mode: .progress)
    var simulated = AppProgressTracker(session: session, rows: simRows, startedAt: start)
    var t: TimeInterval = 0
    var valid = true
    while t < 40 {
        if let d = AppProgressSimulation.document(.normal, session: session, base: simRows, elapsed: t) {
            if AppProgressValidator.decode(bytes(d), session: session) == nil { valid = false }
            _ = simulated.ingest(bytes(d), now: start.addingTimeInterval(t))
        }
        t += 0.5
    }
    check(valid && simulated.finished && AppProgressWording.finalTitle(simulated.rows) == "Updated 2 of 3", "the preview simulation is valid and finishes")
    check(AppProgressSimulation.document(.stalled, session: session, base: simRows, elapsed: 30) == nil, "the stalled preview goes quiet")
}
