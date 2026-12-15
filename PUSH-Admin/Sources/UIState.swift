// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: UIState.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// UIState.swift — Popup states, exit codes, and shared runtime context for PUSH

import Foundation
import SwiftUI

// MARK: - Popup states

enum UIState: String {
    case updateRecovery = "updateRecovery"
    case toast          = "toast"
    case appUpdates     = "appUpdates"
    case entraRegistration = "entraRegistration"
    case softNudge      = "softNudge"
    case hardBlock      = "hardBlock"
    case preflightPower = "preflightPower"
    case preflightDisk  = "preflightDisk"
    case passwordPrompt = "passwordPrompt"
    case downloading    = "downloading"
    case installing     = "installing"
    case rebooting      = "rebooting"
    case compliant      = "compliant"
    case error          = "error"
    case rebootNudge    = "rebootNudge"     // Warning phase — Later + Restart Now
    case rebootForce    = "rebootForce"     // Force phase — countdown + Restart Now only

    static func from(_ string: String) -> UIState {
        UIState(rawValue: string) ?? .softNudge
    }

    var windowTitle: String {
        switch self {
        case .updateRecovery: return "Update needs attention"
        case .toast:          return "Software Update"
        case .appUpdates:     return "Application Updates"
        case .entraRegistration: return "Microsoft Entra Registration"
        case .softNudge:      return "Software Update Required"
        case .hardBlock:      return "Immediate Update Required"
        case .preflightPower: return "Power Required"
        case .preflightDisk:  return "Disk Space Required"
        case .passwordPrompt: return "Authentication Required"
        case .downloading:    return "Downloading Update"
        case .installing:     return "Installing Update"
        case .rebooting:      return "Restart Required"
        case .compliant:      return "Up to Date"
        case .error:          return "Update Error"
        case .rebootNudge:    return "Restart Recommended"
        case .rebootForce:    return "Restart Required"
        }
    }
}

// MARK: - Exit codes

enum PushExitCode: Int32 {
    case automaticRetry  = 7   // Countdown result; never a user Install choice
    case install         = 0   // User clicked Install / power detected / restart confirmed
    case defer_          = 1   // User clicked Remind Me Later (uses 1 deferral)
    case dismiss         = 2   // User dismissed (X / ESC / Skip)
    case scheduledDefer  = 3   // User picked a specific future date/time (no deferral cost)
    case powerTimeout    = 4   // Power preflight timed out — no charger connected
    case toastTimeout    = 5   // Toast closed after its configured timeout
    case contactSupport  = 6   // Support link opened by an explicit click
    case quitAndUpdate   = 8   // App prompt: Quit & update chosen and the app quit gracefully
    case remindSoon      = 9   // App prompt: "In 5 minutes"
    case quitTimedOut    = 10  // App prompt: Quit & update chosen; the app did not quit within 30 s
    case error           = 99
}

// MARK: - Shared runtime context
// PUSH Admin preview copy of push-ui/UIState.swift. Everything above this line is
// identical to push-ui. Below, the context is preview-only: buttons are reported to
// the Studio button log, nothing is written, launched, quit or installed, and there
// is no receipt or process exit.

class UIContext: ObservableObject {
    var informationalToastMessage: String?
    var recoveryNotice=RecoveryNotice.preview()
    let isPreview = true
    let isManualTest = true
    var restartPrepared = false
    var isSelfServiceOffer = false
    var onPreviewAction: ((String, String, Int32?, Bool) -> Void)?
    let config:        UIConfig
    let state:         UIState
    let deferralCount: Int
    let configPath:    String

    @Published var downloadProgress: Double = 0
    @Published var downloadSubtitle: String = "Preparing download…"

    var entraNotice = EntraNotice.preview()
    var appUpdates: [AppUpdateNotice] = AppUpdateNotice.examples
    /// Grouped prompt, single-app "needs to close" prompt, or a completion toast.
    var appPromptMode: AppPromptMode = .prompt
    /// Always simulated in PUSH Admin (AppProgressSimulation); never follows a real run.
    let progress = AppProgressModel()
    var diskAvailableGB: Double = 8.5
    var diskRequiredGB:  Double = 25.0
    var errorMessage:    String = "An unexpected error occurred."
    // true = native pending update via softwareupdate (reboots in seconds)
    // false = full startosinstall (takes 45–60 min)
    var quickRestart:    Bool   = false
    var forcedInstall:   Bool   = false  // true = deadline forced, block quit shortcuts

    // Uptime monitoring popup parameters
    var uptimeDays:                Int = 0
    var uptimeDeferralsRemaining:  Int = 0
    var uptimeTimerSeconds:        Int = 600   // 10 min default countdown

    init(config: UIConfig, state: UIState,
         deferralCount: Int = 0, configPath: String = "") {
        self.config        = config
        self.state         = state
        self.deferralCount = deferralCount
        self.configPath    = configPath
    }

    var deferralsLeft: Int {
        max(0, config.update.maxDeferrals - deferralCount)
    }

    @Published var demoAction = "Choose a button to see its simulated result."
    func noteAction(_ title: String) {
        demoAction = "SIMULATED: " + title
        onPreviewAction?(state.rawValue, title, nil, false)
    }
    func exit(_ code: PushExitCode, automatic: Bool = false) {
        switch code {
        case .automaticRetry: demoAction = "SIMULATED: Recovery countdown reached. No update request was sent."
        case .install: demoAction = state == .entraRegistration ? "SIMULATED: Register Now selected. Self Service was not opened." : state == .appUpdates ? "SIMULATED: Update Closed Apps selected. No apps were updated." : "SIMULATED: Install / restart accepted. No action was sent to PUSH."
        case .defer_: demoAction = "SIMULATED: Reminder deferred. No settings were saved."
        case .contactSupport: demoAction = "SIMULATED: Support contact opened. No email was sent."
        case .toastTimeout: demoAction = "SIMULATED: Toast auto-dismissed. No installation was requested."
        case .scheduledDefer: demoAction = "SIMULATED: Reminder scheduled. No settings were saved."
        case .remindSoon: demoAction = "SIMULATED: In 5 minutes selected. No reminder was scheduled."
        case .quitAndUpdate: demoAction = "SIMULATED: Quit & update selected. No app quit and nothing was updated."
        case .quitTimedOut: demoAction = "SIMULATED: The app did not quit. Nothing was updated."
        default: demoAction = "SIMULATED: Dismissed / completed (code \(code.rawValue))."
        }
        let title = previewButtonTitle(state: state.rawValue, code: code.rawValue)
        onPreviewAction?(state.rawValue, title, code.rawValue, automatic)
    }

    /// The button title the app prompt actually showed for `code`.
    func handOffTitle(_ code: PushExitCode) -> String {
        if code == .quitAndUpdate { return "Quit & update" }
        let open = appUpdates.filter { $0.isOpen }.count
        return AppUpdatePromptPolicy.primaryTitle(total: appUpdates.count, open: open) ?? previewButtonTitle(state: state.rawValue, code: code.rawValue)
    }

    /// Update / Quit & update in the app prompts. push-ui records the choice and turns
    /// the window into the progress view. Here the choice goes to the button log and
    /// the progress view plays a simulated run (AppProgressSimulation): no app quits,
    /// nothing is downloaded or installed, no file is written.
    func handOff(_ code: PushExitCode) {
        let title = handOffTitle(code)
        demoAction = "SIMULATED: " + title + " selected. No app quit and nothing was updated; the progress below is simulated."
        onPreviewAction?(state.rawValue, title, code.rawValue, false)
        progress.simulate(.normal, notices: appUpdates, mode: appPromptMode)
    }
}
