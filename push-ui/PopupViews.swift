// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: PopupViews.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// PopupViews.swift — All PUSH popup states
// Drawn with the shared design system (DesignSystem.swift). Exit codes,
// timers, files and config keys are unchanged from the previous layout.

import SwiftUI
import AppKit
import IOKit.ps

extension UIContext {
    /// Glass or solid panel, following ui.popupBackgroundStyle / ui.popupOpacityPercent.
    var panelSurface: PanelSurface { PanelSurface(config: config, preview: isPreview) }
    var panelWidth: CGFloat { CGFloat(config.ui.popupWidth) }
}

// MARK: ── Soft Nudge ──────────────────────────────────────────────────────────

struct SoftNudgeView: View {
    @EnvironmentObject var ctx: UIContext
    @State private var showingReasonSheet = false
    @State private var showingDatePicker  = false
    @State private var selectedReason     = ""
    @State private var schedulerError = ""
    private var cfg:    UIConfig { ctx.config }
    private var accent: Color    { cfg.pushPrimary }

    var body: some View {
        ZStack {
            PushPanel(width: ctx.panelWidth, surface: ctx.panelSurface,
                      showTrafficLights: true, accessibilityName: PushBrand.appName(cfg)) {
                PanelHeader(config: cfg,
                            title: cfg.isMajor ? "Major OS Upgrade Required"
                                               : "Security Update Available",
                            symbol: dueSoon ? "clock.fill" : (cfg.isMajor ? "arrow.up.circle" : "arrow.down.circle"),
                            tone: dueSoon ? .amber : .blue)
                ChipRow {
                    Chip(text: cfg.pushDurationChip, symbol: "clock")
                    Chip(text: "1 restart", symbol: "arrow.clockwise")
                    if dueSoon {
                        Chip(text: daysRemaining == 0 ? "Due today" : "Due tomorrow", symbol: "calendar", tone: .amber)
                    }
                }
                bodyContent
                actionBar
            }
            .disabled(showingDatePicker || showingReasonSheet)

            // Deferral reason sheet overlay
            if showingReasonSheet {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()
                    .onTapGesture { showingReasonSheet = false }
                DeferralReasonSheet(config: cfg) { reason in
                    // Write reason to temp file so CLI can pick it up
                    try? reason.write(toFile: "/tmp/push-deferral-reason",
                                      atomically: true, encoding: .utf8)
                    showingReasonSheet = false
                    ctx.exit(.defer_)
                } onCancel: {
                    ctx.noteAction("Cancel deferral reason")
                    showingReasonSheet = false
                }
                .transition(.scale(scale: 0.95).combined(with: .opacity))
            }

            // Date picker sheet overlay (user picks specific time to be reminded)
            if showingDatePicker {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()
                    .onTapGesture { showingDatePicker = false }
                DatePickerSheet(config: cfg,
                                deadline: reminderTestDeadline(configured: cfg.deadlineDate, manualTest: ctx.isManualTest)) { chosenDate in
                    // Write chosen date to temp file so CLI can pick it up
                    let iso = ISO8601DateFormatter().string(from: chosenDate)
                    do {
                        try iso.write(toFile: "/tmp/push-scheduled-until", atomically: true, encoding: .utf8)
                    } catch {
                        schedulerError = "The reminder could not be saved. Please try again or contact IT."
                        return
                    }
                    showingDatePicker = false
                    ctx.exit(.scheduledDefer)
                } onCancel: {
                    ctx.noteAction("Cancel schedule")
                    showingDatePicker = false
                }
                .transition(.scale(scale: 0.95).combined(with: .opacity))
            }
        }
        .alert("Reminder not saved", isPresented: Binding(get: { !schedulerError.isEmpty }, set: { if !$0 { schedulerError = "" } })) {
            Button("OK") { schedulerError = "" }
        } message: { Text(schedulerError) }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: showingReasonSheet)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: showingDatePicker)
    }

    // Days remaining for urgency-aware messaging
    private var daysRemaining: Int {
        guard let deadline = cfg.deadlineDate else { return 99 }
        let diff = Calendar.current.dateComponents([.day], from: Date(), to: deadline)
        return max(0, diff.day ?? 0)
    }

    /// Visual urgency only: amber "soon" tile when the deadline is today or tomorrow.
    private var dueSoon: Bool {
        guard let deadline = cfg.deadlineDate, deadline > Date() else { return false }
        return daysRemaining <= 1
    }

    // Smart message — uses config message if set, otherwise builds from days remaining
    private var nudgeMessage: String {
        let customMsg = cfg.isMajor ? cfg.ui.majorMessage : cfg.ui.minorMessage
        if !customMsg.isEmpty { return customMsg }

        let days    = daysRemaining
        let isMajor = cfg.isMajor
        let version = cfg.friendlyTargetVersion
        let time    = isMajor ? "30–45 minutes" : "15–20 minutes"
        let kind    = isMajor ? "upgrade" : "update"

        if isMajor {
            return "A major macOS upgrade to \(version) is required by IT to keep your Mac secure and supported.\n\nWhat to expect:\n- The upgrade takes approximately \(time)\n- Your files, apps, and settings will be preserved\n- Your Mac will restart automatically when ready\n\nYou have \(days) day\(days == 1 ? "" : "s") remaining before this upgrade begins automatically.\n\nPlease save your work and begin when convenient."
        } else {
            return "A required security update (\(version)) is available for your Mac and must be installed per IT policy.\n\nWhat this update includes:\n- Critical security patches\n- Bug fixes and stability improvements\n- Performance enhancements\n\nYou have \(days) day\(days == 1 ? "" : "s") remaining before this update is installed automatically.\n\nPlease install at your earliest convenience."
        }
    }

    @ViewBuilder private var bodyContent: some View {
        RichMessage(
            text:     nudgeMessage,
            fontSize: 13,
            color:    PushPalette.secondaryText
        )
        VersionRow(config: cfg)
        PostponeMeter(deadline: cfg.deadlineDate, left: ctx.deferralsLeft, total: cfg.update.maxDeferrals)
        ITContactStrip(config: cfg)
    }

    private var actionBar: some View {
        ButtonBar {
            if ctx.deferralsLeft > 0 {
                Button(cfg.ui.deferButtonLabel) {
                    if cfg.ui.requireDeferralReason {
                        ctx.noteAction("Open deferral reasons")
                        showingReasonSheet = true
                    } else {
                        ctx.exit(.defer_)
                    }
                }
                .buttonStyle(SecondaryButtonStyle())

                // Schedule button — user picks specific date/time, no deferral cost
                Button("Schedule…") { ctx.noteAction("Open scheduler"); showingDatePicker = true }
                    .buttonStyle(SecondaryButtonStyle())
            } else {
                NoticeLine(text: "No deferrals remaining", symbol: "exclamationmark.circle.fill", tone: .red)
                    .fixedSize()
            }
        } trailing: {
            Button(cfg.isMajor
                   ? cfg.ui.installMajorButtonLabel
                   : cfg.ui.installMinorButtonLabel) { ctx.exit(.install) }
                .buttonStyle(PrimaryButtonStyle(color: accent))
                .keyboardShortcut(.return)
        }
    }
}

// MARK: ── Hard Block ──────────────────────────────────────────────────────────

struct HardBlockView: View {
    @EnvironmentObject var ctx: UIContext
    private var cfg:        UIConfig { ctx.config }
    private var accent:     Color    { cfg.pushPrimary }
    private var fullscreen: Bool     { cfg.ui.hardBlockFullscreen }

    var body: some View {
        PushPanel(width: ctx.panelWidth, surface: ctx.panelSurface,
                  showTrafficLights: !fullscreen,  // no close button in fullscreen
                  accessibilityName: PushBrand.appName(cfg)) {
            PanelHeader(config: cfg,
                        title: ctx.forcedInstall
                            ? "Automatic Installation in Progress"
                            : cfg.isMajor ? "Major OS Upgrade Required"
                                          : "Security Update Required",
                        symbol: ctx.forcedInstall ? "clock.badge.exclamationmark.fill" : "exclamationmark",
                        tone: ctx.forcedInstall ? .amber : .red)
            ChipRow {
                Chip(text: "Deadline passed", symbol: "exclamationmark.circle.fill", tone: .red)
                Chip(text: cfg.pushDurationChip, symbol: "clock")
                Chip(text: "1 restart", symbol: "arrow.clockwise")
            }
            bodyContent
            actionBar
        }
    }

    @ViewBuilder private var bodyContent: some View {
        if ctx.forcedInstall {
            // ── Forced install message — config overrides smart default ─
            let forcedMsg = cfg.ui.forcedInstallMessage.isEmpty
                ? "Your Mac is overdue for a required macOS \(cfg.isMajor ? "upgrade" : "update"). The installation is beginning automatically — no action is needed from you."
                : cfg.ui.forcedInstallMessage

            // Default notice bullets — can be overridden via config
            let defaultNotice = [
                "Save any open work now",
                "This window cannot be closed",
                "If the window disappears, the update continues in the background",
                "Your Mac will restart automatically when ready",
                "The process takes approximately \(cfg.isMajor ? "30–45" : "15–20") minutes"
            ]
            // If admin set custom notice, split by \n into bullets
            let noticeItems: [String] = cfg.ui.forcedInstallNotice.isEmpty
                ? defaultNotice
                : cfg.ui.forcedInstallNotice
                    .resolvedNewlines
                    .components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }

            Text(forcedMsg.resolvedNewlines)
                .font(.system(size: 13))
                .pushSecondary()
                .lineSpacing(3)
                .pushWrap()

            // Info box
            Callout(tone: .blue) {
                Label("What to expect", systemImage: "info.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                ForEach(noticeItems, id: \.self) { item in
                    Text("• \(item)")
                        .font(.system(size: 12))
                        .pushSecondary()
                        .pushWrap()
                }
            }
        } else {
            // ── Normal hard block — user must click ────────────────────
            let msg = cfg.ui.deadlineMessage.isEmpty
                ? "Your Mac is overdue for a required macOS \(cfg.isMajor ? "upgrade" : "update").\n\nYour IT deadline has passed and no more deferrals are available. Please save your open work and install now.\n\nThe \(cfg.isMajor ? "upgrade" : "update") takes approximately \(cfg.isMajor ? "30–45" : "15–20") minutes and your Mac will restart automatically."
                : cfg.ui.deadlineMessage
            RichMessage(text: msg, fontSize: 13, color: PushPalette.secondaryText)
            UrgentBanner(text: "Deadline passed — immediate installation required")
        }
        RunningAppsRow()
        VersionRow(config: cfg)
        ITContactStrip(config: cfg)
    }

    @ViewBuilder private var actionBar: some View {
        if ctx.forcedInstall {
            // During forced install show a non-interactive indicator
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .progressViewStyle(CircularProgressViewStyle())
                Text("Installing automatically…")
                    .font(.system(size: 13, weight: .medium))
                    .pushSecondary()
            }
            .frame(maxWidth: .infinity, minHeight: PushMetrics.buttonHeight)
            .accessibilityElement(children: .combine)
        } else {
            PrimaryActionButton(
                label:  cfg.isMajor ? cfg.ui.installMajorButtonLabel
                                     : cfg.ui.installMinorButtonLabel,
                icon:   "arrow.down.circle.fill",
                color:  accent
            ) { ctx.exit(.install) }
        }
    }
}

// MARK: ── Toast ───────────────────────────────────────────────────────────────

struct ToastView: View {
    @EnvironmentObject var ctx: UIContext
    @State private var visible = false
    @State private var hovering = false
    @State private var secondsLeft = 0
    @State private var autoClosed = false
    private var toast: UIConfig.ToastCfg { ctx.config.toast }
    private var accent: Color { ctx.config.pushPrimary }
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var message: String {
        if let information=ctx.informationalToastMessage {return information}
        if let custom = toast.message, !custom.isEmpty { return custom.resolvedNewlines }
        return ctx.config.isMajor
            ? "A macOS upgrade is ready. Save your work and choose when to begin."
            : "A macOS security update is ready. Save your work before installing."
    }
    private var deadlineLabel: String? {
        guard let date = ctx.config.deadlineDate else { return nil }
        if date < Date() { return "Deadline passed" }
        if Calendar.current.isDateInToday(date) { return "Due today" }
        return "Due " + date.formatted(date: .abbreviated, time: .omitted)
    }
    private var slideOffset: CGFloat {
        ["topLeft", "bottomLeft"].contains(toast.position) ? -18 : 18
    }
    var body: some View {
        ToastCard(width: CGFloat(min(700, max(300, toast.width))),
                  cornerRadius: CGFloat(max(8, toast.cornerRadius)),
                  surface: ctx.panelSurface,
                  accessibilityName: PushBrand.appName(ctx.config)) {
            HStack(alignment: .top, spacing: 12) {
                AppIconView(config: ctx.config, size: PushMetrics.toastIcon)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    ToastSourceLine(appName: PushBrand.appName(ctx.config))
                    Text(ctx.informationalToastMessage == nil ? "Software Update":"Update status")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                    Text(ctx.config.friendlyTargetVersion)
                        .font(.system(size: 12, weight: .medium))
                        .pushSecondary()
                        .lineLimit(2)
                        .pushWrap()
                }
                Spacer(minLength: 4)
                if toast.showCloseButton {
                    PanelCloseButton(label: "Dismiss this reminder") { ctx.exit(.dismiss) }
                        .padding(.top, -10)
                        .padding(.trailing, -10)
                }
            }
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .lineSpacing(3)
                .pushWrap()
            ChipRow {
                Chip(text: "Restart required", symbol: "arrow.clockwise")
                if let deadlineLabel {
                    Chip(text: deadlineLabel, symbol: "calendar",
                         tone: ctx.config.deadlineDate.map { $0 < Date() } == true ? PushTone.amber : PushTone.blue)
                }
            }
            HStack(spacing:10) {
                if ctx.informationalToastMessage != nil {
                    Button("Got it") {ctx.exit(.dismiss)}.buttonStyle(PushToastPrimaryStyle(color:accent))
                } else {
                if toast.showDeferButton {
                    Button { ctx.exit(.defer_) } label: {
                        Text(toast.deferButtonLabel.isEmpty ? "Later" : toast.deferButtonLabel)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PushToastSecondaryStyle())
                    .accessibilityHint("Close this reminder without requesting installation")
                }
                Button { ctx.exit(.install) } label: {
                    Text(toast.installButtonLabel.isEmpty ? "Install Now" : toast.installButtonLabel)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PushToastPrimaryStyle(color: accent))
                }
            }
            if (toast.autoDismissSeconds ?? 0) > 0 {
                Text(hovering ? "Reminder stays open while you hover" : "Closes in \(secondsLeft) seconds")
                    .font(.system(size: 11)).pushSecondary()
            }
        }
        .opacity(visible ? 1 : 0)
        .offset(x: visible ? 0 : slideOffset)
        .onAppear {
            autoClosed = false
            secondsLeft = max(0, toast.autoDismissSeconds ?? 0)
            withAnimation(.easeOut(duration: 0.2)) { visible = true }
            if !toast.soundName.isEmpty { NSSound(named: toast.soundName)?.play() }
        }
        .onReceive(tick) { _ in
            guard !autoClosed, !hovering, (toast.autoDismissSeconds ?? 0) > 0 else { return }
            if secondsLeft > 0 { secondsLeft -= 1 }
            if secondsLeft == 0 { autoClosed = true; ctx.exit(.toastTimeout, automatic: true) }
        }
        .onHover { hovering = $0 }
    }
}

// MARK: ── Download Progress ───────────────────────────────────────────────────

struct DownloadView: View {
    @EnvironmentObject var ctx: UIContext
    @State private var liveProgress: Double = 0
    @State private var liveSubtitle: String = "Preparing download…"
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()
    private var accent: Color { ctx.config.pushPrimary }

    var body: some View {
        PushPanel(width: ctx.panelWidth, surface: ctx.panelSurface,
                  showTrafficLights: false, accessibilityName: PushBrand.appName(ctx.config)) {
            PanelHeader(config: ctx.config,
                        title: ctx.config.downloadCopy(ctx.config.ui.downloadTitle, fallback: DownloadWording.title),
                        symbol: "arrow.down", tone: .blue)
            StepList.update(stage: 0, axis: .horizontal, tint: accent)
            if !ctx.config.ui.downloadingMessage.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                Text(ctx.config.downloadCopy(ctx.config.ui.downloadingMessage))
                    .font(.system(size:13)).pushSecondary()
                    .pushWrap().lineSpacing(3)
            }
            VStack(alignment:.leading, spacing:10) {
                HStack(alignment:.firstTextBaseline) {
                    Text(ctx.config.downloadCopy(ctx.config.ui.downloadHeader, fallback: DownloadWording.header))
                        .font(.system(size:12, weight:.medium)).pushSecondary()
                    Spacer()
                    Text("\(Int(liveProgress*100))%")
                        .font(.system(size:24, weight:.semibold, design:.rounded)).monospacedDigit()
                        .foregroundStyle(Color.primary)
                }
                PushProgressBar(value: liveProgress, tint: accent)
                Text(liveSubtitle).font(.system(size:12)).pushSecondary()
                    .pushWrap().lineSpacing(2)
            }
            .accessibilityElement(children: .combine)
            if !ctx.config.ui.downloadFooter.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                UpdateGuidance(text:ctx.config.downloadCopy(ctx.config.ui.downloadFooter))
            }
        }
        .onAppear {
            liveProgress = ctx.downloadProgress
            liveSubtitle = ctx.downloadSubtitle
        }
        .onReceive(timer) { _ in
            if let raw = try? String(contentsOfFile: "/private/var/run/com.push/download-progress",
                                     encoding: .utf8) {
                let parts = raw.components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if let first = parts.first, let p = Double(first) {
                    liveProgress = min(1.0, p)
                }
                if parts.count > 1 && !parts[1].isEmpty { liveSubtitle = parts[1] }
            }
        }
    }
}

// MARK: ── Installing ──────────────────────────────────────────────────────────

struct InstallingView: View {
    @EnvironmentObject var ctx: UIContext
    @State private var dotCount    = 1
    @State private var progress    = 0.0      // 0.0–1.0
    @State private var subtitle    = ""
    @State private var pulseOffset = 0.0      // animated waiting bar position
    private let ticker = Timer.publish(every: 0.7,  on: .main, in: .common).autoconnect()
    private let poller = Timer.publish(every: 1.5,  on: .main, in: .common).autoconnect()
    private let pulser = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()
    // Both native (quick-restart) and startosinstall paths write to this file
    private let progressFile = "/private/var/run/com.push/install-progress"
    private var accent: Color { ctx.config.pushPrimary }

    var body: some View {
        // Dark, immersive presentation inside the existing popup window.
        PushPanel(width: ctx.panelWidth, surface: ctx.panelSurface, immersive: true,
                  showTrafficLights: false, accessibilityName: PushBrand.appName(ctx.config)) {
            VStack(spacing: 10) {
                IconTile(symbol: "gearshape.2.fill", tone: .blue, size: 80)
                Text(PushBrand.eyebrow(ctx.config))
                    .font(.system(size: 12, weight: .medium)).pushSecondary()
                Text(ctx.isSelfServiceOffer ? "Preparing your Mac":"Preparing the update")
                    .font(.system(size: 24, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Chip(text: ctx.config.friendlyTargetVersion, symbol: "desktopcomputer", tone: .blue)
            }
            .frame(maxWidth: .infinity)
            if !ctx.config.ui.installingMessage.isEmpty {
                RichMessage(text: ctx.config.ui.installingMessage, fontSize: 13, color: PushPalette.secondaryText)
            }
            Callout { StepList.update(stage: 1, tint: accent) }
            VStack(alignment:.leading, spacing:10) {
                HStack(alignment:.firstTextBaseline) {
                    Text("Installation preparation").font(.system(size:12, weight:.medium)).pushSecondary()
                    Spacer()
                    if progress>0.009 {
                        Text("\(Int(progress*100))%").font(.system(size:24, weight:.semibold, design:.rounded)).monospacedDigit()
                    }
                }
                if progress>0.009 {
                    PushProgressBar(value: progress, tint: accent)
                } else {
                    GeometryReader { geo in
                        ZStack(alignment:.leading) {
                            Capsule().fill(Color.white.opacity(0.14))
                            Capsule().fill(accent.opacity(0.9)).frame(width:geo.size.width*0.25).offset(x:pulseOffset*geo.size.width*0.75)
                        }
                    }
                    .frame(height:8)
                    .clipShape(Capsule())
                    .accessibilityLabel("Preparing, progress not yet available")
                }
                Text(subtitle.isEmpty ? "Getting everything ready. Your Mac will restart when preparation is complete.":subtitle)
                    .font(.system(size:12)).pushSecondary().pushWrap().lineSpacing(2)
            }
            UpdateGuidance(text:"Keep your Mac connected to power. Do not shut down or close the lid during preparation.")
        }
        .onReceive(ticker) { _ in dotCount = dotCount % 3 + 1 }
        .onReceive(poller) { _ in
            // Poll progress for both native restart and startosinstall paths
            pollProgress()
        }
        .onReceive(pulser) { _ in
            guard progress <= 0.009 else { return }
            // Animate pulse bar back and forth while waiting for real data
            pulseOffset += 0.015
            if pulseOffset > 1.0 { pulseOffset = 0.0 }
        }
    }

    private func pollProgress() {
        guard let raw = try? String(contentsOfFile: progressFile, encoding: .utf8) else { return }
        let parts = raw.components(separatedBy: "\n")
        if let pct = Double(parts[0].trimmingCharacters(in: .whitespaces)) {
            progress = min(1.0, max(0.0, pct))
        }
        if parts.count > 1 {
            subtitle = parts[1].trimmingCharacters(in: .whitespaces)
        }
    }
}

// MARK: ── Rebooting ───────────────────────────────────────────────────────────

struct RebootingView: View {
    @EnvironmentObject var ctx: UIContext
    @State private var secondsLeft = 60
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private var accent: Color { ctx.config.pushPrimary }
    private var installsNext: Bool { ctx.isSelfServiceOffer && !ctx.restartPrepared }

    var body: some View {
        // Dark, immersive presentation inside the existing popup window.
        PushPanel(width: ctx.panelWidth, surface: ctx.panelSurface, immersive: true,
                  showTrafficLights: false, accessibilityName: PushBrand.appName(ctx.config)) {
            PanelHeader(config: ctx.config,
                        title: installsNext ? "Ready for installation":"Your Mac is ready to restart",
                        symbol: "arrow.clockwise", tone: .blue)
            Text(installsNext ? "The download is ready. Save your work now. Installation begins next, and macOS will restart when ready.":"Save your work now. Your Mac will restart to finish the macOS update.")
                .font(.system(size:13)).pushSecondary().pushWrap().lineSpacing(3)
            VStack(spacing: 8) {
                CountdownRing(remaining: secondsLeft, total: 60, tone: installsNext ? .blue : .red, size: 120)
                Text(installsNext ? "until installation begins":"until restart")
                    .font(.system(size:12, weight: .medium)).pushSecondary()
            }
            .frame(maxWidth: .infinity)
            if ctx.restartPrepared { StepList.update(stage: 2, axis: .horizontal, tint: accent) }
            RunningAppsRow()
            PrimaryActionButton(label: installsNext ? "Continue":"Restart now",
                                icon: "restart.circle.fill",
                                color: accent,
                                destructive: !installsNext) { ctx.exit(.install) }
        }
        .onReceive(timer) { _ in
            if secondsLeft > 0 { secondsLeft -= 1 }
            else { ctx.exit(.install, automatic: true) }
        }
    }
}

// MARK: ── Compliant ───────────────────────────────────────────────────────────

struct CompliantView: View {
    @EnvironmentObject var ctx: UIContext
    @State private var checkedAt = Date()

    var body: some View {
        PushPanel(width: ctx.panelWidth, surface: ctx.panelSurface,
                  showTrafficLights: true, accessibilityName: PushBrand.appName(ctx.config)) {
            PanelHeader(config: ctx.config, title: "You're up to date",
                        symbol: "checkmark", tone: .green)
            ChipRow {
                Chip(text: "macOS \(ctx.config.currentVersion)", symbol: "checkmark.circle.fill", tone: .green)
                Chip(text: "Checked " + checkedAt.formatted(date: .omitted, time: .shortened), symbol: "clock")
            }
            RichMessage(
                text: ctx.config.ui.alreadyUpToDateMessage.isEmpty
                    ? "Your Mac is running the required version of macOS. No action is needed — you are fully compliant with your organization\'s IT policy."
                    : ctx.config.ui.alreadyUpToDateMessage,
                fontSize: 13,
                color: PushPalette.secondaryText
            )
            VersionRow(config: ctx.config)
            HStack {
                Spacer()
                Button("Done") { ctx.exit(.dismiss) }
                    .buttonStyle(PrimaryButtonStyle(color: ctx.config.pushPrimary))
            }
        }
    }
}

// MARK: ── Error ───────────────────────────────────────────────────────────────

struct ErrorView: View {
    @EnvironmentObject var ctx: UIContext

    var body: some View {
        PushPanel(width: ctx.panelWidth, surface: ctx.panelSurface,
                  showTrafficLights: true, accessibilityName: PushBrand.appName(ctx.config)) {
            PanelHeader(config: ctx.config, title: "Something went wrong",
                        symbol: "exclamationmark", tone: .red)
            Text(ctx.errorMessage.resolvedNewlines)
                .font(.system(size: 14))
                .foregroundStyle(Color.primary)
                .lineSpacing(2)
                .pushWrap()
            Text("The update will be retried automatically on the next check. If this problem persists, please contact IT support.")
                .font(.system(size: 12))
                .pushSecondary()
                .lineSpacing(2)
                .pushWrap()
            ITContactStrip(config: ctx.config)
            HStack {
                Spacer()
                Button("Dismiss") { ctx.exit(.dismiss) }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }
}

// MARK: ── Power Preflight ─────────────────────────────────────────────────────
// Checks power every 2s. Times out after powerCheckTimeoutMinutes.
// Exit 0 = power connected. Exit 4 = timed out. Exit 2 = user skipped.

struct PowerWaitView: View {
    @EnvironmentObject var ctx: UIContext
    @State private var secondsLeft:  Int    = 0
    @State private var totalSeconds: Int    = 300
    @State private var statusText:   String = "Waiting for power connection…"
    @State private var powerFound:   Bool   = false

    private let tick = Timer.publish(every: 1,   on: .main, in: .common).autoconnect()
    private let poll = Timer.publish(every: 2,   on: .main, in: .common).autoconnect()

    private var progress: Double {
        totalSeconds > 0 ? Double(secondsLeft) / Double(totalSeconds) : 0
    }

    private var timerDisplay: String {
        let m = secondsLeft / 60
        let s = secondsLeft % 60
        return "\(m):\(String(format: "%02d", s))"
    }

    var body: some View {
        PushPanel(width: ctx.panelWidth, surface: ctx.panelSurface,
                  showTrafficLights: true, accessibilityName: PushBrand.appName(ctx.config)) {
            PanelHeader(config: ctx.config,
                        title: powerFound ? "AC power connected" : "Waiting for AC power…",
                        symbol: powerFound ? "bolt.fill" : "battery.100.bolt",
                        tone: powerFound ? .green : .amber)
                .animation(.easeInOut(duration: 0.3), value: powerFound)

            Text((powerFound
                 ? "Power detected — continuing installation…"
                 : ctx.config.ui.preflightPowerMessage.isEmpty
                     ? "Please connect your Mac to your power adapter before the update begins.\n\nThe installation requires a stable power source to prevent interruption during the process."
                     : ctx.config.ui.preflightPowerMessage).resolvedNewlines)
                .font(.system(size: 13))
                .pushSecondary()
                .lineSpacing(3)
                .pushWrap()

            // Progress bars
            VStack(spacing: 8) {
                HStack {
                    Text(statusText)
                        .font(.system(size: 12))
                        .pushSecondary()
                    Spacer()
                    Chip(text: timerDisplay, symbol: "timer", tone: secondsLeft < 60 ? PushTone.red : PushTone.amber)
                }
                .accessibilityElement(children: .combine)

                // Indeterminate shimmer (active search)
                IndeterminateBar(color: powerFound ? PushTone.green.solid : PushTone.amber.solid)

                // Countdown drain
                CountdownDrainBar(
                    progress: progress,
                    color: secondsLeft < 60 ? PushTone.red.solid.opacity(0.6)
                                            : PushTone.amber.solid.opacity(0.45)
                )
            }

            // Steps
            VStack(spacing: 8) {
                tipRow(icon: "powerplug.fill",
                       title: "Connect your charger",
                       detail: "Plug in your MagSafe or USB-C power adapter")
                tipRow(icon: "bolt.fill",
                       title: "Keep it connected",
                       detail: "Installation begins automatically once power is detected")
            }

            HStack {
                Spacer()
                Button("Skip for now") { ctx.exit(.dismiss) }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .onAppear {
            totalSeconds = ctx.config.preflight.powerCheckTimeoutMinutes * 60
            secondsLeft  = totalSeconds
            checkPower()
        }
        .onReceive(tick) { _ in
            guard !powerFound else { return }
            if secondsLeft > 0 {
                secondsLeft -= 1
            } else {
                ctx.exit(.powerTimeout, automatic: true)
            }
        }
        .onReceive(poll) { _ in
            guard !powerFound else { return }
            checkPower()
        }
    }

    private func tipRow(icon: String, title: String, detail: String) -> some View {
        Callout {
            HStack(spacing: 12) {
                IconTile(symbol: icon, tone: .slate, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.system(size: 12))
                        .pushSecondary()
                        .pushWrap()
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func checkPower() {
        guard !ctx.isManualTest else { return }
        guard isOnACPower() else { return }
        powerFound   = true
        statusText   = "Power detected — continuing…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            ctx.exit(.install, automatic: true)
        }
    }

    private func isOnACPower() -> Bool {
        let snapshot  = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sourceList = IOPSCopyPowerSourcesList(snapshot).takeRetainedValue() as [CFTypeRef]
        for source in sourceList {
            if let info  = IOPSGetPowerSourceDescription(snapshot, source)?
                               .takeUnretainedValue() as? [String: Any],
               let state = info[kIOPSPowerSourceStateKey] as? String {
                return state == kIOPSACPowerValue
            }
        }
        return false
    }
}

// MARK: ── Disk Space Preflight ────────────────────────────────────────────────

struct DiskSpaceView: View {
    @EnvironmentObject var ctx: UIContext
    @Environment(\.colorScheme) private var scheme
    @State private var actionError = ""
    @State private var showActionError = false
    private var supportURL: URL? { supportContactURL(email:ctx.config.ui.itContactEmail, website:ctx.config.ui.helpURL) }
    private var accent: Color { ctx.config.pushPrimary }

    private var neededGB:  Double { ctx.diskRequiredGB }
    private var availGB:   Double { ctx.diskAvailableGB }
    private var shortfall: Double { max(0, neededGB - availGB) }
    private var gaugeProgress: Double { min(1.0, availGB / neededGB) }

    var body: some View {
        PushPanel(width: ctx.panelWidth, surface: ctx.panelSurface,
                  showTrafficLights: true, accessibilityName: PushBrand.appName(ctx.config)) {
            PanelHeader(config: ctx.config,
                        title: String(format: "%.1f GB more needed", shortfall),
                        symbol: "internaldrive.fill", tone: .amber)

            // Storage gauge
            Callout {
                Text("Available storage")
                    .font(.system(size: 12, weight: .medium))
                    .pushSecondary()
                PushProgressBar(value: gaugeProgress, tint: PushTone.red.solid, animationDuration: 0)
                HStack {
                    Text(String(format: "%.1f GB available", availGB))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PushTone.red.chipText(scheme))
                    Spacer()
                    Text(String(format: "%.0f GB needed", neededGB))
                        .font(.system(size: 12))
                        .pushSecondary()
                }
            }
            .accessibilityElement(children: .combine)

            // Explanation
            Text("Your Mac needs \(String(format: "%.1f", shortfall)) GB more free space before the update can begin. Free up space using the suggestions below — the update will resume automatically once enough storage is available.")
                .font(.system(size: 13))
                .pushSecondary()
                .lineSpacing(2)
                .pushWrap()

            // Tips
            VStack(spacing: 0) {
                tipRow(symbol: "trash.fill",        tone: .red,    text: "Empty the Trash")
                PushDivider()
                tipRow(symbol: "square.grid.2x2",   tone: .amber,  text: "Remove unused apps")
                PushDivider()
                tipRow(symbol: "folder.fill",       tone: .blue,   text: "Clear your Downloads folder")
                PushDivider()
                tipRow(symbol: "icloud.fill",       tone: .slate,  text: "Move files to iCloud Drive")
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(PushPalette.well(scheme)))

            ITContactStrip(config: ctx.config)

            // Footer buttons
            ButtonBar {
                Button(supportURL == nil ? "Close" : "Contact IT") { openSupport() }
                    .buttonStyle(SecondaryButtonStyle())
            } trailing: {
                Button(action: openStorageSettings) {
                    HStack(spacing: 6) {
                        Image(systemName: "internaldrive")
                            .accessibilityHidden(true)
                        Text(ctx.config.preflight.diskSpaceLearnMoreURL.isEmpty ? "Open Storage Settings" : "Storage Help")
                    }
                }
                .buttonStyle(PrimaryButtonStyle(color: accent))
            }
        }
        .alert("Could not open the requested destination", isPresented:$showActionError) {
            Button("OK", role:.cancel) { ctx.noteAction("Acknowledge action error") }
        } message: { Text(actionError) }
    }

    private func tipRow(symbol: String, tone: PushTone, text: String) -> some View {
        HStack(spacing: 10) {
            IconTile(symbol: symbol, tone: tone, size: 26)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Color.primary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private func openSupport() {
        guard let url = supportURL else { ctx.exit(.dismiss); return }
        if NSWorkspace.shared.open(url) { ctx.exit(.contactSupport) }
        else { actionError = "No application could open your configured IT contact. Contact your IT team directly."; showActionError = true }
    }
    private func openStorageSettings() {
        let configured = ctx.config.preflight.diskSpaceLearnMoreURL
        let url: URL?
        if configured.isEmpty { url = URL(string:"x-apple.systempreferences:com.apple.settings.Storage") }
        else if let candidate = URL(string:configured), candidate.scheme == "https", candidate.host != nil { url = candidate }
        else { url = nil }
        guard let url, NSWorkspace.shared.open(url) else {
            actionError = "Storage Settings could not be opened. Open System Settings > General > Storage manually."; showActionError = true; return
        }
        ctx.noteAction(ctx.config.preflight.diskSpaceLearnMoreURL.isEmpty ? "Open Storage Settings" : "Storage Help")
    }
}

// MARK: ── Password Prompt ─────────────────────────────────────────────────────

struct PasswordView: View {
    @EnvironmentObject var ctx: UIContext
    @State private var password    = ""
    @State private var shaking     = false
    @State private var validating  = false
    @State private var errorMsg    = ""
    private var config: UIConfig { ctx.config }

    var body: some View {
        PushPanel(width: ctx.panelWidth, surface: ctx.panelSurface,
                  showTrafficLights: true, accessibilityName: PushBrand.appName(ctx.config)) {
            PanelHeader(config: ctx.config, title: "Authentication Required",
                        symbol: "lock.fill", tone: .slate)
            Text(config.ui.passwordPromptMessage.isEmpty
                     ? "Enter the password for \(localAccount.isEmpty ? "your account" : localAccount) to install the update.\n\nYour password will be saved securely in your login keychain so future updates can install automatically."
                     : config.ui.passwordPromptMessage.resolvedNewlines)
                .font(.system(size: 13))
                .pushSecondary()
                .pushWrap()

            VStack(alignment: .leading, spacing: 6) {
                SecureField("Password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .onSubmit { submit() }
                    .disabled(validating)
                    .offset(x: shaking ? -8 : 0)
                    .animation(shaking
                        ? .easeInOut(duration: 0.05).repeatCount(6, autoreverses: true)
                        : .default, value: shaking)

                if !errorMsg.isEmpty {
                    NoticeLine(text: errorMsg, symbol: "xmark.circle.fill", tone: .red)
                        .transition(.opacity)
                }
            }

            ButtonBar {
                if !ctx.forcedInstall {
                    Button("Cancel") { ctx.exit(.dismiss) }
                        .buttonStyle(SecondaryButtonStyle())
                }
            } trailing: {
                Button(validating ? "Verifying…" : "Continue") { submit() }
                    .buttonStyle(PrimaryButtonStyle(color: ctx.config.pushPrimary))
                    .disabled(password.isEmpty || validating)
            }
        }
    }

    private func submit() {
        guard allowsUserPasswordPrompts else {
            password = ""
            errorMsg = "Password collection is disabled. Contact IT for managed authorization."
            return
        }
        guard !password.isEmpty else { return }
        validating = true
        errorMsg   = ""

        // Validate password against the local account using OpenDirectory
        let account = localAccount
        let pwd     = password

        DispatchQueue.global(qos: .userInitiated).async {
            let valid = validatePassword(account: account, password: pwd)
            DispatchQueue.main.async {
                validating = false
                if valid {
                    // Save to user's login keychain for future automatic installs.
                    // This is the disclosed behavior per the prompt text. Failure
                    // here blocks the handoff so no plaintext fallback is needed.
                    if saveUserPasswordToLoginKeychain(account: account, password: pwd) {
                        ctx.exit(.install)
                    } else {
                        password = ""
                        errorMsg = "Could not save password securely. Please try again or contact IT."
                        shaking  = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { shaking = false }
                    }
                } else {
                    // Wrong password — shake field and show error
                    password = ""
                    errorMsg = "Incorrect password. Please try again."
                    shaking  = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { shaking = false }
                }
            }
        }
    }

    /// Get the account to validate against.
    /// Priority: console user (logged-in user) → localAccount from config → empty (no validation)
    private var localAccount: String {
        // Always prefer the actual logged-in console user — this is who
        // softwareupdate will authenticate as via --user flag
        let consoleUser = NSUserName()
        if !consoleUser.isEmpty && consoleUser != "root" {
            return consoleUser
        }

        // Fallback: read localAccount from config.yaml
        let configPath = ctx.configPath.isEmpty
            ? "/Library/Management/PUSH/config.yaml"
            : ctx.configPath
        guard let fileContent = try? String(contentsOfFile: configPath, encoding: .utf8) else { return "" }
        for line in fileContent.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("localAccount:") {
                return t.replacingOccurrences(of: "localAccount:", with: "")
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return ""
    }

    /// Validate a local account password using OpenDirectory.
    /// Missing accounts and authentication errors fail closed.
    private func validatePassword(account: String, password: String) -> Bool {
        return verifyLocalPassword(account: account, password: password)
    }
}


// MARK: - Reboot Nudge (Warning Phase)
//
// Shown during warning phase (uptime ≥ warningThresholdDays, deferrals not exhausted).
// Friendly tone — gives the user a real choice between Later and Restart Now.
// Exit codes: 0 = Restart Now, 1 = Later

struct RebootNudgeView: View {
    @EnvironmentObject var ctx: UIContext
    private var cfg: UIConfig { ctx.config }
    private var accent: Color { cfg.pushPrimary }

    var body: some View {
        PushPanel(width: ctx.panelWidth, surface: ctx.panelSurface,
                  showTrafficLights: true, accessibilityName: PushBrand.appName(cfg)) {
            PanelHeader(config: cfg, title: "Restart Recommended",
                        symbol: "clock.arrow.circlepath", tone: .amber)
            ChipRow {
                Chip(text: "Running \(ctx.uptimeDays) day\(ctx.uptimeDays == 1 ? "" : "s")", symbol: "clock", tone: .amber)
                Chip(text: "1 restart", symbol: "arrow.clockwise")
            }
            Text("Your Mac has been running for **\(ctx.uptimeDays) days** without a restart.")
                .font(.system(size: 14))
                .pushWrap()

            Text("Restarting helps with performance, frees up memory, and ensures security updates are fully applied.")
                .font(.system(size: 13))
                .pushSecondary()
                .pushWrap()

            if ctx.uptimeDeferralsRemaining > 0 {
                PostponeMeter(deadline: nil, left: ctx.uptimeDeferralsRemaining, total: nil)
            }
            RunningAppsRow()

            ButtonBar {
                Button("Later") { ctx.exit(.defer_) }
                    .buttonStyle(SecondaryButtonStyle())
            } trailing: {
                Button("Restart Now") { ctx.exit(.install) }
                    .buttonStyle(PrimaryButtonStyle(color: accent))
                    .keyboardShortcut(.return)
            }
        }
    }
}

// MARK: - Reboot Force (Countdown Phase)
//
// Shown when uptime ≥ forceThresholdDays OR all deferrals are exhausted.
// One button: Restart Now. Countdown timer auto-restarts at zero.
// No close button, no Esc handling — popup is persistent until restart.

struct RebootForceView: View {
    @EnvironmentObject var ctx: UIContext
    @State private var remaining: Int = 0
    @State private var total: Int = 1          // ring scale only
    @State private var timer: Timer?
    private var cfg: UIConfig { ctx.config }
    private var accent: Color { cfg.pushPrimary }

    var body: some View {
        PushPanel(width: ctx.panelWidth, surface: ctx.panelSurface,
                  showTrafficLights: true, accessibilityName: PushBrand.appName(cfg)) {
            PanelHeader(config: cfg, title: "Restart Required",
                        symbol: "exclamationmark", tone: .red)
            Text("Your Mac has been running for **\(ctx.uptimeDays) days** without a restart.")
                .font(.system(size: 14))
                .pushWrap()

            Text("To keep your system secure and stable, your Mac will restart now.")
                .font(.system(size: 13))
                .pushSecondary()
                .pushWrap()

            // Big visible countdown
            VStack(spacing: 8) {
                Text("Restarting in")
                    .font(.system(size: 12, weight: .medium))
                    .pushSecondary()
                CountdownRing(remaining: remaining, total: total, tone: .red, size: 96, lineWidth: 8)
            }
            .frame(maxWidth: .infinity)

            Text("Please save your work. Your Mac will restart automatically when the timer reaches zero.")
                .font(.system(size: 12))
                .pushSecondary()
                .pushWrap()
            RunningAppsRow()

            Button("Restart Now") {
                timer?.invalidate()
                ctx.exit(.install)
            }
            .buttonStyle(DestructiveButtonStyle(fullWidth: true))
            .keyboardShortcut(.return)
        }
        .onAppear {
            remaining = max(1, ctx.uptimeTimerSeconds)
            total = remaining
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
                if remaining > 0 { remaining -= 1 }
                if remaining == 0 {
                    timer?.invalidate()
                    ctx.exit(.install, automatic: true)
                }
            }
        }
        .onDisappear {
            timer?.invalidate()
        }
    }
}

// MARK: - Grouped application update toast
// Developer: Sebastian Santos
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// One window, several modes (AppPromptMode): the grouped prompt, the single-app
// "needs to close" prompt, the completion toasts after a quiet update, and the
// progress view the prompts turn into after Update / Quit & update.
struct AppUpdatesToast: View {
    @EnvironmentObject var ctx: UIContext
    var body: some View { AppUpdatesModeView(progress: ctx.progress) }
}

/// Observes the progress model directly: a nested ObservableObject does not
/// refresh views that only observe UIContext.
struct AppUpdatesModeView: View {
    @EnvironmentObject var ctx: UIContext
    @ObservedObject var progress: AppProgressModel
    @ViewBuilder var body: some View {
        if progress.active {
            AppProgressCard(model: progress)
        } else {
            switch ctx.appPromptMode {
            case .prompt: AppUpdatesPromptCard()
            case .quit: AppQuitPromptCard()
            case .done, .doneQuiet: AppUpdatedToastCard(quiet: ctx.appPromptMode == .doneQuiet)
            case .progress: AppProgressCard(model: progress)
            }
        }
    }
}

struct AppUpdatesPromptCard: View {
    @EnvironmentObject var ctx: UIContext
    private var accent: Color { ctx.config.pushPrimary }
    private var openCount: Int { ctx.appUpdates.filter { $0.isOpen }.count }
    private var primaryTitle: String? { AppUpdatePromptPolicy.primaryTitle(total: ctx.appUpdates.count, open: openCount) }
    private var subtitle: String {
        let count = ctx.appUpdates.count
        return (count == 1 ? "1 approved app" : "\(count) approved apps") + " · save your work"
    }
    private var footnote: String {
        if openCount == 0 { return "PUSH updates only after you choose \(primaryTitle ?? "Update"). Nothing is installed if you choose Later." }
        if primaryTitle == nil { return "Quit these apps when you're ready. PUSH never force-quits apps and updates them once they're closed." }
        return "Apps marked Open stay as they are. PUSH updates the closed apps now and never force-quits an app."
    }
    var body: some View {
        ToastCard(width: CGFloat(min(700, max(300, ctx.config.toast.width))),
                  cornerRadius: 16,
                  surface: ctx.panelSurface,
                  accessibilityName: "Application updates") {
            HStack(alignment: .top, spacing: 12) {
                if ctx.appUpdates.count == 1, let only = ctx.appUpdates.first {
                    InstalledAppIcon(notice: only, size: PushMetrics.toastIcon)
                } else {
                    IconTile(symbol: "arrow.down", tone: .blue, size: PushMetrics.toastIcon)
                }
                VStack(alignment: .leading, spacing: 2) {
                    ToastSourceLine(appName: PushBrand.appName(ctx.config))
                    Text("App updates available").font(.system(size: 14, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle)
                        .font(.system(size: 12)).pushSecondary()
                }
                Spacer(minLength: 4)
                PanelCloseButton(label: "Dismiss app updates") { ctx.exit(.dismiss) }
                    .padding(.top, -10)
                    .padding(.trailing, -10)
            }
            if ctx.isManualTest {
                NoticeLine(text: "PREVIEW · Sample versions. No software will be updated.", symbol: "eye", tone: .blue)
            }
            VStack(spacing: 8) {
                ForEach(ctx.appUpdates) { app in
                    AppUpdateRow(app: app, tint: accent)
                }
            }
            Text(footnote)
                .font(.system(size: 12)).pushSecondary().pushWrap()
            HStack(spacing: 10) {
                Button("Later") { ctx.exit(.defer_) }.buttonStyle(PushToastSecondaryStyle())
                if let primaryTitle {
                    // The window stays open and shows the update (see AppProgressView.swift).
                    Button(primaryTitle) { ctx.handOff(.install) }.buttonStyle(PushToastPrimaryStyle(color: accent))
                }
            }
        }
    }
}

/// One approved app has an update and is open. "Quit & update" asks the app to quit
/// the normal way (NSRunningApplication.terminate, like Quit in its menu) and waits up
/// to 30 seconds. It never force-quits: an app that keeps running (for example while it
/// asks to save) is left open and push-cli installs nothing.
struct AppQuitPromptCard: View {
    @EnvironmentObject var ctx: UIContext
    @State private var quitting = false
    @State private var stillOpen = false
    @State private var waited: TimeInterval = 0
    private var accent: Color { ctx.config.pushPrimary }
    private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    private var app: AppUpdateNotice? { ctx.appUpdates.first }

    private func runningCopies() -> [NSRunningApplication] {
        guard let bundleID = app?.bundleID, !bundleID.isEmpty else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
    }

    private func quitAndUpdate() {
        if ctx.isManualTest { ctx.handOff(.quitAndUpdate); return }
        let copies = runningCopies()
        if copies.isEmpty { ctx.handOff(.quitAndUpdate); return }
        quitting = true
        waited = 0
        for copy in copies { _ = copy.terminate() }   // graceful only; never forceTerminate()
    }

    var body: some View {
        ToastCard(width: CGFloat(min(700, max(300, ctx.config.toast.width))),
                  cornerRadius: 16,
                  surface: ctx.panelSurface,
                  accessibilityName: "Application update") {
            HStack(alignment: .top, spacing: 12) {
                if let app {
                    InstalledAppIcon(notice: app, size: PushMetrics.toastIcon)
                } else {
                    IconTile(symbol: "arrow.down", tone: .blue, size: PushMetrics.toastIcon)
                }
                VStack(alignment: .leading, spacing: 2) {
                    ToastSourceLine(appName: PushBrand.appName(ctx.config))
                    Text(AppUpdateWording.quitTitle(app?.name ?? "This app"))
                        .font(.system(size: 14, weight: .semibold))
                        .pushWrap()
                        .accessibilityAddTraits(.isHeader)
                    Text(AppUpdateWording.quitDetail(app?.name ?? "the app"))
                        .font(.system(size: 12)).pushSecondary().pushWrap()
                }
                Spacer(minLength: 4)
                if !quitting {
                    PanelCloseButton(label: "Dismiss app update") { ctx.exit(.dismiss) }
                        .padding(.top, -10)
                        .padding(.trailing, -10)
                }
            }
            if ctx.isManualTest {
                NoticeLine(text: "PREVIEW · No app will quit and nothing will be updated.", symbol: "eye", tone: .blue)
            }
            if let app {
                if quitting && !stillOpen {
                    // Same row as the progress view: "Quitting…" until the app has quit.
                    AppProgressRowView(row: AppProgressRow(id: app.id, name: app.name, from: app.installed, to: app.target, state: .quitting, percent: nil, message: nil),
                                       icon: InstalledAppIconLoader.icon(for: app), tint: accent)
                } else {
                    AppUpdateRow(app: app, tint: accent)
                }
            }
            if stillOpen {
                NoticeLine(text: AppUpdateWording.quitTimedOut(app?.name ?? "The app"), symbol: "exclamationmark.triangle.fill", tone: .amber)
                HStack(spacing: 10) {
                    Button("OK") { ctx.exit(.quitTimedOut) }.buttonStyle(PushToastPrimaryStyle(color: accent))
                }
            } else if quitting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Asking \(app?.name ?? "the app") to quit… save any open work if it asks.")
                        .font(.system(size: 12)).pushSecondary().pushWrap()
                }
            } else {
                Text("Save your work first. PUSH never force-quits apps.")
                    .font(.system(size: 12)).pushSecondary().pushWrap()
                HStack(spacing: 10) {
                    Button("In 5 minutes") { ctx.exit(.remindSoon) }.buttonStyle(PushToastSecondaryStyle())
                    Button("Quit & update") { quitAndUpdate() }.buttonStyle(PushToastPrimaryStyle(color: accent))
                }
            }
        }
        .onReceive(tick) { _ in
            guard quitting, !stillOpen else { return }
            waited += 0.5
            if runningCopies().isEmpty { quitting = false; ctx.handOff(.quitAndUpdate); return }
            if waited >= AppUpdatePromptPolicy.quitWaitSeconds { stillOpen = true }
        }
    }
}

/// Notification-style toast after an update finished. Closes by itself.
struct AppUpdatedToastCard: View {
    @EnvironmentObject var ctx: UIContext
    let quiet: Bool
    @State private var secondsLeft = 12
    @State private var hovering = false
    @State private var closed = false
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private var title: String {
        if ctx.appUpdates.count == 1, let only = ctx.appUpdates.first { return AppUpdateWording.doneTitle(only.name, only.target) }
        return "\(ctx.appUpdates.count) apps updated"
    }
    var body: some View {
        ToastCard(width: CGFloat(min(700, max(300, ctx.config.toast.width))),
                  cornerRadius: 16,
                  surface: ctx.panelSurface,
                  accessibilityName: "Application updated") {
            HStack(alignment: .top, spacing: 12) {
                if ctx.appUpdates.count == 1, let only = ctx.appUpdates.first {
                    InstalledAppIcon(notice: only, size: PushMetrics.toastIcon, badge: .plain)
                } else {
                    IconTile(symbol: "checkmark", tone: .green, size: PushMetrics.toastIcon)
                }
                VStack(alignment: .leading, spacing: 2) {
                    ToastSourceLine(appName: PushBrand.appName(ctx.config))
                    Text(title).font(.system(size: 14, weight: .semibold)).pushWrap()
                        .accessibilityAddTraits(.isHeader)
                    if ctx.appUpdates.count > 1 {
                        ForEach(ctx.appUpdates) { app in
                            Text(AppUpdateWording.doneTitle(app.name, app.target)).font(.system(size: 12)).pushSecondary().lineLimit(1)
                        }
                    }
                    if quiet {
                        Text(AppUpdateWording.doneQuietDetail).font(.system(size: 12)).pushSecondary()
                    }
                }
                Spacer(minLength: 4)
                PanelCloseButton(label: "Dismiss") { closed = true; ctx.exit(.dismiss) }
                    .padding(.top, -10)
                    .padding(.trailing, -10)
            }
            if ctx.isManualTest {
                NoticeLine(text: "PREVIEW · Sample versions. Nothing was updated.", symbol: "eye", tone: .blue)
            }
        }
        .onHover { hovering = $0 }
        .onReceive(tick) { _ in
            guard !closed, !hovering else { return }
            if secondsLeft > 0 { secondsLeft -= 1 }
            if secondsLeft == 0 { closed = true; ctx.exit(.toastTimeout, automatic: true) }
        }
    }
}

// MARK: - Microsoft Entra registration reminder
// Developer: Sebastian Santos
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
struct EntraRegistrationView: View {
    @EnvironmentObject var ctx: UIContext
    @State private var supportError = false
    private var notice: EntraNotice { ctx.entraNotice }
    private var supportURL: URL? { supportContactURL(email:ctx.config.ui.itContactEmail,website:ctx.config.ui.helpURL) }
    var body: some View {
        PushPanel(width: ctx.panelWidth, surface: ctx.panelSurface,
                  showTrafficLights: true, accessibilityName: "Microsoft Entra Registration") {
            HStack(alignment: .top, spacing: 0) {
                PanelHeader(config: ctx.config, title: notice.heading,
                            symbol: "megaphone.fill", tone: .violet)
                PanelCloseButton(label: "Close registration reminder") { ctx.exit(.dismiss) }
                    .padding(.top, -10)
                    .padding(.trailing, -10)
            }
            ChipRow {
                Chip(text: "Microsoft Entra Registration", symbol: "person.crop.circle.badge.checkmark", tone: .violet)
                Chip(text: "Reminder stage \(notice.stage) of 4", symbol: "bell.badge", tone: notice.stage >= 3 ? PushTone.amber : nil)
            }
            if ctx.isManualTest {
                NoticeLine(text: "PREVIEW · Self Service will not open. No registration or inventory changes.", symbol: "eye", tone: .blue)
            }
            Text("Register this Mac with your organization")
                .font(.system(size: 15, weight: .semibold))
                .pushWrap()
            Text(notice.message).font(.system(size: 14)).pushWrap()
            Text("Later selected \(notice.laterCount) times").font(.system(size: 12)).pushSecondary()
            Text("Register Now opens the registration policy in Self Service. Follow the instructions there; PUSH does not collect your password.")
                .font(.system(size: 12)).pushSecondary().pushWrap()
            ButtonBar {
                Button("Later") { ctx.exit(.defer_) }.buttonStyle(SecondaryButtonStyle())
                if let supportURL {
                    Button("Contact IT") {
                        if ctx.isPreview || ctx.isManualTest { ctx.exit(.contactSupport) }
                        else if NSWorkspace.shared.open(supportURL) { ctx.exit(.contactSupport) }
                        else { supportError = true }
                    }.buttonStyle(SecondaryButtonStyle())
                }
            } trailing: {
                Button("Register Now") { ctx.exit(.install) }
                    .buttonStyle(PrimaryButtonStyle(color: ctx.config.pushPrimary))
            }
        }
        .alert("Could not open IT contact",isPresented:$supportError) { Button("OK",role:.cancel) {} } message: { Text("Please contact your organization's IT team directly.") }
    }
}
