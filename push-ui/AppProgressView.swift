// PUSH - Proactive Update Scheduling Helper
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// The app-update progress window. After Update / Update Apps / Update Closed Apps /
// Quit & update, push-ui records the choice (receipt) and the SAME window turns into
// this view until the apps are patched. It reads push-cli's root-owned progress file
// (Shared/AppProgress.swift) about twice a second and only displays it.
//
//   Running   "Updating N apps", one row per app, live state.
//             X / Esc / Cmd-W hide the window; the update keeps going and the
//             window comes back by itself with the result.
//             While an app is being swapped the X is disabled ("Finishing the update…").
//   Finished  "All done" / "Updated N of M", a summary and one Done button.
//   Stalled   No progress for 3 minutes: "PUSH stopped responding" and Close.
// Closing the window after the choice never records another choice.

import SwiftUI
import AppKit

/// What the window presenter lets the model do with the window.
struct AppProgressWindowHooks {
    var hide: () -> Void = {}
    var show: () -> Void = {}
    var refit: () -> Void = {}
    var close: () -> Void = {}
}

final class AppProgressModel: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var tracker: AppProgressTracker?
    @Published private(set) var hidden = false
    private(set) var simulated = false
    var hooks = AppProgressWindowHooks()
    private var icons: [String: NSImage] = [:]
    private var simulation: AppProgressSimulation.Kind?
    private var baseRows: [AppProgressRow] = []
    private var startedAt = Date()
    private var timer: Timer?
    private var layoutKey = ""

    deinit { timer?.invalidate() }

    /// A real run: follow push-cli's progress file for `session`.
    func follow(session: String, notices: [AppUpdateNotice], mode: AppPromptMode) {
        start(rows: AppProgressRows.initial(notices, mode: mode), notices: notices, session: session,
              simulation: nil, stallSeconds: AppProgressTracker.stallSeconds)
    }

    /// The preview: a simulated run on fake timings. Nothing is installed.
    func simulate(_ kind: AppProgressSimulation.Kind, notices: [AppUpdateNotice], mode: AppPromptMode) {
        start(rows: AppProgressRows.initial(notices, mode: mode), notices: notices, session: UUID().uuidString,
              simulation: kind, stallSeconds: kind == .stalled ? 10 : AppProgressTracker.stallSeconds)
    }

    /// A fixed picture for the PreviewHost gallery (no timer).
    func showSample(_ document: AppProgressDocument, notices: [AppUpdateNotice]) {
        loadIcons(notices)
        var sample = AppProgressTracker(session: document.session, rows: AppProgressRows.initial(notices, mode: .prompt), startedAt: Date())
        if let data = try? JSONEncoder().encode(document) { sample.ingest(data, now: Date()) }
        tracker = sample
        simulated = true
        active = true
    }

    private func start(rows: [AppProgressRow], notices: [AppUpdateNotice], session: String,
                       simulation: AppProgressSimulation.Kind?, stallSeconds: TimeInterval) {
        timer?.invalidate()
        loadIcons(notices)
        self.simulation = simulation
        simulated = simulation != nil
        baseRows = rows
        startedAt = Date()
        tracker = AppProgressTracker(session: session, rows: rows, startedAt: startedAt, stallSeconds: stallSeconds)
        active = true
        hidden = false
        layoutKey = ""
        let repeating = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(repeating, forMode: .common)
        timer = repeating
        poll()
    }

    private func loadIcons(_ notices: [AppUpdateNotice]) {
        icons = [:]
        for notice in notices {
            if let image = InstalledAppIconLoader.icon(for: notice) { icons[notice.id] = image }
        }
    }

    func icon(for id: String) -> NSImage? { icons[id] }

    private func poll() {
        guard var current = tracker else { return }
        let now = Date()
        let wasOver = current.isOver
        if let kind = simulation {
            let document = AppProgressSimulation.document(kind, session: current.session, base: baseRows, elapsed: now.timeIntervalSince(startedAt))
            current.ingest(document.flatMap { try? JSONEncoder().encode($0) }, now: now)
        } else {
            // Root-owned file only; anything else is ignored (see AppProgressPaths.readTrusted).
            current.ingest(AppProgressPaths.readTrusted(session: current.session), now: now)
        }
        current.tick(now: now)
        if current != tracker { tracker = current }
        if current.finished {
            timer?.invalidate()
            timer = nil
        }
        // The result always comes back on screen, even if the user hid the window.
        if current.isOver && !wasOver && hidden {
            hidden = false
            hooks.show()
        }
        let key = AppProgressModel.layoutKey(current)
        if key != layoutKey {
            layoutKey = key
            DispatchQueue.main.async { [weak self] in self?.hooks.refit() }
        }
    }

    /// Changes when the card's height may change (states, messages, final state).
    private static func layoutKey(_ tracker: AppProgressTracker) -> String {
        var parts: [String] = []
        for row in tracker.rows {
            let shape: String = row.percent == nil ? "" : "%"
            parts.append(row.state.rawValue + (row.message ?? "") + shape)
        }
        if tracker.finished { parts.append("finished") }
        if tracker.stalled { parts.append("stalled") }
        if !tracker.closeAllowed { parts.append("locked") }
        return parts.joined(separator: "|")
    }

    var closeAllowed: Bool { tracker?.closeAllowed ?? true }
    var isOver: Bool { tracker?.isOver ?? false }

    /// X, Esc and Cmd-W: hide while the run continues; close once it is over;
    /// nothing while an app is being swapped.
    func hideRequested() {
        guard closeAllowed else { NSSound.beep(); return }
        if isOver { close(); return }
        hidden = true
        hooks.hide()
    }

    /// Done / Close. Never a new choice (see popupUIExit).
    func close() {
        guard closeAllowed else { return }
        timer?.invalidate()
        timer = nil
        hooks.close()
    }
}

// MARK: - Views

struct AppProgressCard: View {
    @EnvironmentObject var ctx: UIContext
    @ObservedObject var model: AppProgressModel
    private var accent: Color { ctx.config.pushPrimary }

    private var rows: [AppProgressRow] { model.tracker?.rows ?? [] }
    private var stalled: Bool { model.tracker?.stalled ?? false }
    private var finished: Bool { model.tracker?.finished ?? false }

    private var allDone: Bool { rows.allSatisfy({ $0.state == .done }) }
    private var buttonTitle: String { stalled ? "Close" : "Done" }

    private var title: String {
        if stalled { return AppProgressWording.stoppedTitle }
        if finished { return AppProgressWording.finalTitle(rows) }
        return AppProgressWording.runningTitle(rows)
    }
    private var subtitle: String {
        if stalled {
            if let name = model.tracker?.stalledWhileInstalling { return AppProgressWording.stoppedWhileInstalling(name) }
            return AppProgressWording.stoppedDetail
        }
        if finished { return AppProgressWording.finalDetail(rows, note: model.tracker?.note) }
        let total = rows.filter { $0.state != .skippedOpen }.count
        let over = rows.filter { $0.state.isFinal && $0.state != .skippedOpen }.count
        if total <= 1 { return over == 0 ? "This usually takes a few minutes" : "Finishing up" }
        return "One app at a time · \(over) of \(total) finished"
    }

    @ViewBuilder private var headerIcon: some View {
        if stalled {
            IconTile(symbol: "exclamationmark.triangle.fill", tone: .amber, size: PushMetrics.toastIcon)
        } else if finished {
            if rows.contains(where: { $0.state == .failed }) {
                IconTile(symbol: "exclamationmark", tone: .amber, size: PushMetrics.toastIcon)
            } else {
                IconTile(symbol: "checkmark", tone: allDone ? .green : .blue, size: PushMetrics.toastIcon)
            }
        } else {
            IconTile(symbol: "arrow.down", tone: .blue, size: PushMetrics.toastIcon)
        }
    }

    var body: some View {
        ToastCard(width: CGFloat(min(700, max(300, ctx.config.toast.width))),
                  cornerRadius: 16,
                  surface: ctx.panelSurface,
                  accessibilityName: "Application update progress") {
            HStack(alignment: .top, spacing: 12) {
                headerIcon
                VStack(alignment: .leading, spacing: 2) {
                    ToastSourceLine(appName: PushBrand.appName(ctx.config))
                    Text(title).font(.system(size: 14, weight: .semibold)).pushWrap()
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(.system(size: 12)).pushSecondary().pushWrap()
                }
                Spacer(minLength: 4)
                if !model.isOver {
                    ProgressHideButton(enabled: model.closeAllowed) { model.hideRequested() }
                        .padding(.top, -10)
                        .padding(.trailing, -10)
                }
            }
            if model.simulated || ctx.isManualTest {
                NoticeLine(text: "PREVIEW · Simulated run on fake timings. Nothing is downloaded or installed.", symbol: "eye", tone: .blue)
            }
            VStack(spacing: 8) {
                ForEach(rows) { row in
                    AppProgressRowView(row: row, icon: model.icon(for: row.id), tint: accent)
                }
            }
            if model.isOver {
                HStack(spacing: 10) {
                    Button(buttonTitle) { model.close() }
                        .buttonStyle(PushToastPrimaryStyle(color: accent))
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                Text(model.closeAllowed ? AppProgressWording.runningFootnote : AppProgressWording.installingFootnote)
                    .font(.system(size: 12)).pushSecondary().pushWrap()
            }
        }
    }
}

/// X that hides the window. Disabled, with a tooltip, while an app is being swapped.
struct ProgressHideButton: View {
    let enabled: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        // The tooltip sits on the container so it also shows while the button is disabled.
        ZStack {
            Button(action: action) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(PushPalette.secondaryText)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(PushPalette.well(scheme)))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.35)
        }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .help(enabled ? AppProgressWording.hideTooltip : AppProgressWording.finishingTooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(enabled ? "Hide update progress" : AppProgressWording.finishingTooltip)
        .accessibilityAddTraits(.isButton)
    }
}

/// One app: its own icon, name, old → new and the live state.
struct AppProgressRowView: View {
    let row: AppProgressRow
    let icon: NSImage?
    var tint: Color = PushPalette.primaryBlue
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            InstalledAppIcon(name: row.name, image: icon, size: 40, badge: row.state == .failed ? .failed : .plain)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(row.from + " → " + row.to)
                    .font(.system(size: 12, design: .monospaced)).pushSecondary().lineLimit(1)
                    .accessibilityLabel("Version " + row.from + " to " + row.to)
                status
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(PushPalette.well(scheme)))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var status: some View {
        switch row.state {
        case .downloading:
            VStack(alignment: .leading, spacing: 4) {
                Text(AppProgressWording.label(row)).font(.system(size: 12, weight: .medium)).monospacedDigit().pushSecondary()
                if let percent = row.percent {
                    PushProgressBar(value: Double(percent) / 100, tint: tint, height: 5, animationDuration: 0.3)
                } else {
                    ProgressView().progressViewStyle(.linear).controlSize(.small)
                }
            }
        case .done:
            Label(AppProgressWording.label(row), systemImage: "checkmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(PushTone.green.chipText(scheme))
        case .skippedOpen:
            Chip(text: AppProgressWording.label(row), symbol: "macwindow", tone: .amber)
        case .failed:
            Text(AppProgressWording.label(row))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(PushTone.red.chipText(scheme))
                .pushWrap()
        case .waiting, .quitting, .verifying, .installing, .skipped:
            Text(AppProgressWording.label(row)).font(.system(size: 12, weight: .medium)).pushSecondary().pushWrap()
        }
    }

    @ViewBuilder private var trailing: some View {
        switch row.state {
        case .quitting, .verifying, .installing:
            ProgressView().controlSize(.small)
        case .downloading:
            EmptyView()   // the percentage is already in the row's status line
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(PushTone.green.chipText(scheme)).accessibilityHidden(true)
        case .failed:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(PushTone.red.chipText(scheme)).accessibilityHidden(true)
        case .waiting, .skippedOpen, .skipped:
            EmptyView()
        }
    }
}
