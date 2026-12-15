// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: PreviewApp.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// PreviewApp.swift — Preview host showing every PUSH prompt in the new look.
// Sample data only (fake "Acme" contact, example versions). Buttons and
// countdowns never exit, install or restart anything here: PreviewContext
// swallows every exit and prints it instead.

import SwiftUI

@main
struct PreviewApp: App {
    var body: some Scene {
        WindowGroup("PUSH prompt gallery") {
            PreviewGallery()
        }
    }
}

/// A context whose exits are no-ops, so a click or a finished countdown in
/// the gallery cannot quit the preview app.
final class PreviewContext: UIContext {
    override func exit(_ code: PushExitCode, automatic: Bool = false) {
        print("[PreviewHost] \(state.rawValue) would exit with \(code) (\(code.rawValue))\(automatic ? " automatically" : "")")
    }
}

struct PreviewGallery: View {
    enum Appearance: String, CaseIterable, Identifiable {
        case system = "System", light = "Light", dark = "Dark"
        var id: String { rawValue }
        var scheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
    }

    @State private var appearance: Appearance = .system
    @State private var frosted = true

    struct Item: Identifiable {
        let id = UUID()
        let label: String
        let ctx: UIContext?
        let custom: AnyView?
        init(_ label: String, _ ctx: UIContext) { self.label = label; self.ctx = ctx; self.custom = nil }
        init(_ label: String, view: some View) { self.label = label; self.ctx = nil; self.custom = AnyView(view) }
    }

    private func config(major: Bool = false, deadlineIn: TimeInterval = 5 * 86400) -> UIConfig {
        var cfg = UIConfig.preview(major: major)
        cfg.update.deadline = ISO8601DateFormatter().string(from: Date().addingTimeInterval(deadlineIn))
        cfg.update.maxDeferrals = 5
        cfg.ui.popupBackgroundStyle = frosted ? "frosted" : "solid"
        return cfg
    }

    private func make(_ state: UIState, _ cfg: UIConfig, deferrals: Int = 0, _ tweak: (UIContext) -> Void = { _ in }) -> UIContext {
        let ctx = PreviewContext(config: cfg, state: state, deferralCount: deferrals)
        ctx.isManualTest = true
        tweak(ctx)
        return ctx
    }

    private var items: [Item] {
        let minor = config()
        let major = config(major: true)
        let tomorrow = config(deadlineIn: 20 * 3600)
        let overdue = config(deadlineIn: -3600)
        return [
            Item("soft nudge · 3 of 5 postpones", make(.softNudge, minor, deferrals: 2)),
            Item("soft nudge · due tomorrow", make(.softNudge, tomorrow, deferrals: 4)),
            Item("soft nudge · major, none left", make(.softNudge, major, deferrals: 5)),
            Item("hard block · deadline passed", make(.hardBlock, overdue, deferrals: 5)),
            Item("hard block · forced install", make(.hardBlock, overdue, deferrals: 5) { $0.forcedInstall = true }),
            Item("toast", make(.toast, minor)),
            Item("toast · informational", make(.toast, overdue) {
                $0.informationalToastMessage = "The macOS update deadline has passed. PUSH will now attempt the configured update workflow. Please save your work. Dismissing this notice does not postpone enforcement."
            }),
            Item("app updates", make(.appUpdates, minor)),
            Item("downloading", make(.downloading, minor) {
                $0.downloadProgress = 0.62
                $0.downloadSubtitle = "7.4 of 12 GB · About 6 min left"
            }),
            Item("installing / preparing", make(.installing, minor)),
            Item("rebooting", make(.rebooting, minor) { $0.restartPrepared = true }),
            Item("compliant", make(.compliant, minor)),
            Item("error", make(.error, minor) { $0.errorMessage = "The download could not finish because the network connection was lost. Nothing was changed on your Mac." }),
            Item("power wait", make(.preflightPower, minor)),
            Item("disk space", make(.preflightDisk, minor) { $0.diskAvailableGB = 8.5; $0.diskRequiredGB = 25 }),
            Item("password", make(.passwordPrompt, minor)),
            Item("restart nudge", make(.rebootNudge, minor) { $0.uptimeDays = 12; $0.uptimeDeferralsRemaining = 2 }),
            Item("restart force", make(.rebootForce, minor) { $0.uptimeDays = 21; $0.uptimeTimerSeconds = 600 }),
            Item("Entra registration", make(.entraRegistration, minor) { $0.entraNotice = EntraNotice.preview(stage: 3) }),
            Item("update recovery", make(.updateRecovery, minor)),
            Item("scheduler sheet", view: schedulerSample(minor)),
            Item("deferral reason sheet", view: reasonSample(minor)),
            Item("app rows · progress / failed (design sample)", view: appRowSamples),
            Item("app update progress · running", view: progressSample(minor, finished: false)),
            Item("app update progress · finished", view: progressSample(minor, finished: true)),
            Item("standalone notice", view: StandaloneNoticeView(notice: SinglePopupNotice(title: "A message from Your IT Team", message: "Please save your work before leaving today. **Acme** offices restart at 7 PM.", style: "warning", timeout: 0, debug: true), scrollContent: false) { _ in }.frame(width: 440)),
            Item("major upgrade demo", view: MajorUpgradeDemoView(embedded: true).frame(width: 480)),
        ]
    }

    private func schedulerSample(_ cfg: UIConfig) -> some View {
        DatePickerSheet(config: cfg, deadline: Date().addingTimeInterval(5 * 86400), onConfirm: { _ in }, onCancel: {})
            .environmentObject(make(.softNudge, cfg) as UIContext)
    }
    private func reasonSample(_ cfg: UIConfig) -> some View {
        DeferralReasonSheet(config: cfg, onConfirm: { _ in }, onCancel: {})
            .environmentObject(make(.softNudge, cfg) as UIContext)
    }
    private var appRowSamples: some View {
        let apps = AppUpdateNotice.examples
        return VStack(spacing: 8) {
            AppUpdateRow(app: apps[0], status: .done)
            AppUpdateRow(app: apps[1], status: .updating(0.42))
            AppUpdateRow(app: apps[2], status: .waiting)
            AppUpdateRow(app: apps[0], status: .failed)
            AppUpdateRow(app: apps[1], status: .available, isSelected: .constant(true))
        }
        .padding(16)
        .frame(width: 380)
        .background(PanelBackground(surface: PanelSurface(frosted: frosted)))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// The window prompts turn into after Update / Quit & update (sample rows only).
    private func progressSample(_ cfg: UIConfig, finished: Bool) -> some View {
        let ctx = make(.appUpdates, cfg)
        let apps = AppUpdateNotice.examples
        func row(_ app: AppUpdateNotice, _ state: AppProgressState, percent: Int? = nil, message: String? = nil) -> AppProgressRow {
            AppProgressRow(id: app.id, name: app.name, from: app.installed, to: app.target, state: state, percent: percent, message: message)
        }
        let rows: [AppProgressRow] = finished
            ? [row(apps[0], .done), row(apps[1], .skippedOpen), row(apps[2], .failed, message: "The download didn't match the publisher's signature")]
            : [row(apps[0], .downloading, percent: 42), row(apps[1], .skippedOpen), row(apps[2], .waiting)]
        let document = AppProgressDocument(version: AppProgressDocument.currentVersion, session: UUID().uuidString, sequence: 1,
                                           finished: finished, rows: rows, note: nil)
        ctx.progress.showSample(document, notices: apps)
        return AppProgressCard(model: ctx.progress).environmentObject(ctx)
    }

    @ViewBuilder private func render(_ ctx: UIContext) -> some View {
        switch ctx.state {
        case .updateRecovery:    UpdateRecoveryView()
        case .toast:             ToastView()
        case .appUpdates:        AppUpdatesToast()
        case .entraRegistration: EntraRegistrationView()
        case .softNudge:         SoftNudgeView()
        case .hardBlock:         HardBlockView()
        case .preflightPower:    PowerWaitView()
        case .preflightDisk:     DiskSpaceView()
        case .passwordPrompt:    PasswordView()
        case .downloading:       DownloadView()
        case .installing:        InstallingView()
        case .rebooting:         RebootingView()
        case .compliant:         CompliantView()
        case .error:             ErrorView()
        case .rebootNudge:       RebootNudgeView()
        case .rebootForce:       RebootForceView()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Picker("Appearance", selection: $appearance) {
                    ForEach(Appearance.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 260)
                Toggle("Frosted glass (ui.popupBackgroundStyle: frosted)", isOn: $frosted)
                Spacer()
                Text("Preview only · buttons and countdowns do nothing").font(.caption).foregroundStyle(.secondary)
            }
            .padding(12)
            Divider()
            ScrollView([.vertical, .horizontal]) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 480), spacing: 28, alignment: .top)], alignment: .leading, spacing: 32) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(item.label)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)
                            if let ctx = item.ctx {
                                render(ctx).environmentObject(ctx)
                            } else if let custom = item.custom {
                                custom
                            }
                        }
                    }
                }
                .padding(28)
                .id(frosted)
            }
            .background(LinearGradient(colors: [Color(red: 0.36, green: 0.52, blue: 0.78), Color(red: 0.62, green: 0.45, blue: 0.70)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .frame(minWidth: 1100, minHeight: 760)
        .preferredColorScheme(appearance.scheme)
    }
}
