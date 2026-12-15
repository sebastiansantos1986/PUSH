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

class UIContext: ObservableObject {
    var informationalToastMessage: String?
    var recoveryNotice=RecoveryNotice.preview()
    let isPreview = false
    var isManualTest = false
    var restartPrepared = CommandLine.arguments.contains("--restart-prepared")
    var isSelfServiceOffer = false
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
    /// Set by push-cli (--progress-session): after Update / Quit & update this window
    /// stays open and follows that session's root-owned progress file.
    var progressSession: String?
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

    func noteAction(_ title: String) {}

    func exit(_ code: PushExitCode, automatic: Bool = false) {
        popupUIExit(code.rawValue)
    }

    /// Update / Quit & update in the app prompts. The choice is recorded at once (the
    /// receipt push-cli waits for, naming the progress session), then this same
    /// window turns into the progress view instead of closing. Without a session to
    /// follow (older push-cli) it closes exactly as before. Previews simulate a run.
    func handOff(_ code: PushExitCode) {
        if let session = progressSession, AppProgressPaths.isValidSession(session) {
            guard writePopupReceipt(code.rawValue, progressSession: session) else { exit(code); return }
            popupReceiptHandedOff = true
            progress.follow(session: session, notices: appUpdates, mode: appPromptMode)
            return
        }
        if isManualTest {
            // Report the preview choice to `push-cli apps preview`, then simulate.
            if writePopupReceipt(code.rawValue) { popupReceiptHandedOff = true }
            progress.simulate(.normal, notices: appUpdates, mode: appPromptMode)
            return
        }
        exit(code)
    }
}

// Only ordinary popup mode uses this receipt. Credential helpers retain their
// private pipe protocol and never use LaunchServices or result files.

/// True once an app prompt recorded its choice and kept its window open for the
/// progress view. From then on nothing push-ui does is a choice: closing the window,
/// Done, Esc, quitting or the controller folder disappearing write no receipt.
var popupReceiptHandedOff = false

/// Writes the attempt-bound receipt without exiting. Returns false when this
/// process was not launched with a valid ready/result pair.
@discardableResult
func writePopupReceipt(_ code:Int32, progressSession:String? = nil)->Bool {
    let arguments=CommandLine.arguments
    func value(_ flag:String)->String? {guard let i=arguments.firstIndex(of:flag),i+1<arguments.count else{return nil};return arguments[i+1]}
    guard let ready=value("--ready-file"),let result=value("--result-file") else{return false}
    let directory=URL(fileURLWithPath:ready).deletingLastPathComponent()
    guard URL(fileURLWithPath:ready).lastPathComponent=="ready",URL(fileURLWithPath:result)==directory.appendingPathComponent("result"),directory.lastPathComponent.hasPrefix("push-ui-session-"),
          let info=try? FileManager.default.attributesOfItem(atPath:directory.path),(info[.ownerAccountID] as? NSNumber)?.uint32Value==getuid(),(info[.posixPermissions] as? NSNumber)?.intValue==0o700,
          let data=try? JSONEncoder().encode(PopupResultReceipt(version:1,session:directory.lastPathComponent,code:code,progressSession:progressSession)) else{return false}
    do {try data.write(to:URL(fileURLWithPath:result),options:.atomic);return true} catch {return false}
}

func popupUIExit(_ code:Int32)->Never {
    if !popupReceiptHandedOff {_ = writePopupReceipt(code)}
    Foundation.exit(code)
}
