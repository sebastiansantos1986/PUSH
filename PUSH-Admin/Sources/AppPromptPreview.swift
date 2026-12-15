// PUSH Admin — Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
import Foundation

/// The app-update windows PUSH Admin can preview. Each one uses the same views as
/// push-ui (PopupViews.swift, AppProgressView.swift) on sample data. Every button
/// is simulated: no app is launched, asked to quit or updated, nothing is
/// downloaded and no file is written. Progress comes from AppProgressSimulation.
enum AppPromptPreviewKind: String, CaseIterable, Identifiable {
    case grouped
    case quit
    case progressRunning
    case progressAllDone
    case progressFailed
    case done
    case doneQuiet

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grouped: return "App prompt (grouped)"
        case .quit: return "Quit prompt (one open app)"
        case .progressRunning: return "Progress · running"
        case .progressAllDone: return "Progress · all done"
        case .progressFailed: return "Progress · one failed"
        case .done: return "Done toast"
        case .doneQuiet: return "Done toast (quiet update)"
        }
    }

    /// The window mode push-ui would be started with for this picture.
    var mode: AppPromptMode {
        switch self {
        case .grouped, .progressRunning, .progressAllDone, .progressFailed: return .prompt
        case .quit: return .quit
        case .done: return .done
        case .doneQuiet: return .doneQuiet
        }
    }

    var showsProgress: Bool { [.progressRunning, .progressAllDone, .progressFailed].contains(self) }

    /// Sample apps for this picture, built from the draft's preview apps (falls back
    /// to the built-in examples when the draft approves none of them).
    func notices(from draft: [AppUpdateNotice]) -> [AppUpdateNotice] {
        let base = Array((draft.isEmpty ? AppUpdateNotice.examples : draft).prefix(AppUpdatePromptPolicy.maxPerPrompt))
        switch self {
        case .grouped, .progressRunning:
            // The grouped prompt shows one open app ("Open — quit to update").
            var apps = base
            if apps.count >= 2 && !apps.contains(where: { $0.isOpen }) { apps[apps.count - 1].open = true }
            // A running picture needs at least one app to update (a draft that
            // approves only an open app would otherwise show "Updated 0 of 1" at once).
            if self == .progressRunning && !apps.contains(where: { !$0.isOpen }) {
                for index in apps.indices { apps[index].open = false }
            }
            return apps
        case .quit:
            var only = base.first(where: { $0.isOpen }) ?? base[0]
            only.open = true
            return [only]
        case .progressAllDone, .progressFailed:
            return base.map { app in
                var closed = app
                closed.open = false
                return closed
            }
        case .done, .doneQuiet:
            var only = base[0]
            only.open = false
            return [only]
        }
    }

    /// The finished document shown by the "all done" and "one failed" pictures; nil
    /// for the others. Built from AppProgressSimulation's end state, so the rows look
    /// exactly like a simulated run that has finished.
    func finishedDocument(for notices: [AppUpdateNotice], session: String = UUID().uuidString) -> AppProgressDocument? {
        guard self == .progressAllDone || self == .progressFailed else { return nil }
        let base = AppProgressRows.initial(notices, mode: mode)
        guard var document = AppProgressSimulation.document(.normal, session: session, base: base, elapsed: 600) else { return nil }
        for index in document.rows.indices {
            document.rows[index].percent = nil
            document.rows[index].message = nil
            document.rows[index].state = .done
        }
        if self == .progressFailed, let last = document.rows.indices.last {
            document.rows[last].state = .failed
            document.rows[last].message = "The download didn't match the publisher's signature"
        }
        document.finished = true
        return document
    }
}
