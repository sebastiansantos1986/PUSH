// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: CLIHelpers.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// CLIHelpers.swift — Shared utilities for push-cli

import Foundation

// MARK: - Output
// All output is mirrored to the log file so every run is fully auditable.

func cliPrint(_ msg: String) {
    RuntimeHealthScope.note(msg)
    print(msg)
    writeToLog(msg)
}
func cliSuccess(_ msg: String) {
    RuntimeHealthScope.note(msg)
    print("\u{001B}[32m✓\u{001B}[0m \(msg)")
    writeToLog("✓ \(msg)")
}
func cliWarning(_ msg: String) {
    RuntimeHealthScope.note(msg)
    print("\u{001B}[33m⚠\u{001B}[0m \(msg)")
    writeToLog("⚠ \(msg)")
}
func cliError(_ msg: String) {
    RuntimeHealthScope.note(msg,error:true)
    fputs("\u{001B}[31m✗\u{001B}[0m \(msg)\n", stderr)
    writeToLog("✗ \(msg)")
}
func cliInfo(_ label: String, _ value: String) {
    print("  \u{001B}[2m\(label.padding(toLength: 24, withPad: " ", startingAt: 0))\u{001B}[0m \(value)")
    writeToLog("  \(label.padding(toLength: 24, withPad: " ", startingAt: 0)) \(value)")
}
func cliSection(_ title: String) {
    print("\n\u{001B}[1m\(title)\u{001B}[0m")
    writeToLog("\n\(title)")
}
func cliDivider() {
    let line = String(repeating: "─", count: 50)
    print(line)
    writeToLog(line)
}

/// Write a plain-text line to the log file (no ANSI codes).
private func writeToLog(_ message: String) {
    let ts   = ISO8601DateFormatter().string(from: Date())
    let line = "[\(ts)] \(message)\n"
    guard let data = line.data(using: .utf8) else { return }
    let dir = (logPath as NSString).deletingLastPathComponent
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: logPath),
       let h = FileHandle(forWritingAtPath: logPath) {
        h.seekToEndOfFile(); h.write(data); h.closeFile()
    } else {
        try? data.write(to: URL(fileURLWithPath: logPath), options: .atomic)
    }
}

// MARK: - Paths

let managedBase = "/Library/Management/PUSH"

var realUserHome: String {
    if let sudoUser = ProcessInfo.processInfo.environment["SUDO_USER"],
       !sudoUser.isEmpty {
        return "/Users/\(sudoUser)"
    }
    return NSHomeDirectory()
}

var userBase: String {
    (realUserHome as NSString)
        .appendingPathComponent("Library/Application Support/PUSH")
}

var resolvedConfigPath: String? {
    let args = CommandLine.arguments
    if let idx = args.firstIndex(of: "--config"), args.count > idx + 1 {
        return args[idx + 1]
    }
    let candidates = [
        "\(managedBase)/config.yaml",
        "\(managedBase)/config.json",
        "\(userBase)/config.yaml",
    ]
    return candidates.first { FileManager.default.fileExists(atPath: $0) }
}

var statePath: String {
    FileManager.default.fileExists(atPath: managedBase)
        ? "\(managedBase)/state.json"
        : "\(userBase)/state.json"
}

var logPath: String {
    FileManager.default.fileExists(atPath: managedBase)
        ? "\(managedBase)/logs/push.log"
        : "\(userBase)/logs/push.log"
}

// MARK: - Config / State I/O

func loadConfig() throws -> CLIConfig {
    guard let path = resolvedConfigPath else { throw CLIError.configNotFound }
    // As root, the policy decides what runs with root privileges (update
    // targets, self-update Team ID/URL, enforcement). Load it only from a
    // regular root-owned file that only root can modify, in a root-protected folder.
    if getuid() == 0, !protectedRootFile(path) {
        reportConfigRefusalOnce(unprotectedConfigRefusal(path))
        throw CLIError.configParseFailed("unprotected configuration file")
    }
    do {
        let config = try CLIConfig.load(from: path)
        reportIgnoredJamfAPIKeys(path: path)
        return config
    } catch let refusal as CLIConfigCredentialError {
        // Name the keys, never the values. Every caller then fails closed.
        reportConfigRefusalOnce(refusal.description)
        throw refusal
    }
}

func unprotectedConfigRefusal(_ path: String) -> String {
    var message = "Refusing to load \(path) as root: the configuration must be a regular file (not a link) owned by root, "
        + "not group- or world-writable, in folders only root can modify. Fix it with: "
        + "sudo chown root:wheel \(shellArgument(path)) && sudo chmod 644 \(shellArgument(path))"
    if let folder = firstUnprotectedFolder(above: path) {
        message += ". The folder \(folder) is not root-owned or is group/world-writable; fix it with: "
            + "sudo chown root:wheel \(shellArgument(folder)) && sudo chmod go-w \(shellArgument(folder))"
    }
    return message
}

/// The nearest folder above `path` that is not root-owned, is group/world-
/// writable or cannot be inspected; nil when every folder up to / is protected.
/// A root-owned link is followed only as far as lstat sees it (like
/// selfServiceProtectedPath), so /var -> /private/var passes.
func firstUnprotectedFolder(above path: String) -> String? {
    guard path.hasPrefix("/") else { return nil }
    var url = URL(fileURLWithPath: path).deletingLastPathComponent()
    while true {
        var info = stat()
        if lstat(url.path, &info) != 0 || info.st_uid != 0 || info.st_mode & 0o022 != 0 { return url.path }
        if url.path == "/" { return nil }
        url.deleteLastPathComponent()
    }
}

private var reportedConfigMessages = Set<String>()
private func reportConfigRefusalOnce(_ message: String) {
    guard reportedConfigMessages.insert(message).inserted else { return }
    cliError(message)
}
/// Legacy Jamf API client keys are ignored, never used, and reported once per run.
private func reportIgnoredJamfAPIKeys(path: String) {
    guard let source = try? String(contentsOfFile: path, encoding: .utf8) else { return }
    let ignored = CLIConfig.ignoredJamfAPIKeys(in: source)
    guard !ignored.isEmpty else { return }
    let message = jamfAPICredentialsRefusal + " Ignored: " + ignored.joined(separator: ", ")
    guard reportedConfigMessages.insert(message).inserted else { return }
    cliWarning(message)
}

/// Action paths must not turn unreadable state into an empty, apparently idle state.
func loadStateForAction(from path: String = statePath) throws -> CLIDeferralState {
    guard FileManager.default.fileExists(atPath: path) else { return CLIDeferralState() }
    return try JSONDecoder().decode(CLIDeferralState.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
}

func loadState() -> CLIDeferralState {
    guard let data  = FileManager.default.contents(atPath: statePath),
          let state = try? JSONDecoder().decode(CLIDeferralState.self, from: data)
    else { return CLIDeferralState() }
    return state
}

func saveState(_ state: CLIDeferralState) throws {
    let dir = (statePath as NSString).deletingLastPathComponent
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let data = try JSONEncoder().encode(state)
    try data.write(to: URL(fileURLWithPath: statePath), options: .atomic)
}

// MARK: - Shell

@discardableResult
func shell(_ cmd: String) -> (output: String, status: Int32) {
    let (out, status) = runDirect("/bin/zsh", ["-c", cmd])
    return (out.trimmingCharacters(in: .whitespacesAndNewlines), status)
}

// MARK: - Logging
// cliLog writes debug detail to the log file only (not shown on stdout).
// cliPrint/cliSuccess/cliInfo etc. write to both stdout AND the log.

func cliLog(_ message: String) {
    let ts   = ISO8601DateFormatter().string(from: Date())
    let line = "[\(ts)] [DEBUG] \(message)\n"
    guard let data = line.data(using: .utf8) else { return }
    let dir = (logPath as NSString).deletingLastPathComponent
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: logPath),
       let h = FileHandle(forWritingAtPath: logPath) {
        h.seekToEndOfFile(); h.write(data); h.closeFile()
    } else {
        try? data.write(to: URL(fileURLWithPath: logPath), options: .atomic)
    }
}

// MARK: - Errors

enum CLIError: Error, LocalizedError {
    case configNotFound
    case configParseFailed(String)
    case requiresRoot
    case invalidKey(String)
    case invalidValue(String)

    var errorDescription: String? {
        switch self {
        case .configNotFound:           return "No config found at \(managedBase)/config.yaml"
        case .configParseFailed(let m): return "Config parse failed: \(m)"
        case .requiresRoot:             return "This command requires root. Use sudo."
        case .invalidKey(let k):        return "Unknown config key: '\(k)'"
        case .invalidValue(let v):      return "Invalid value: '\(v)'"
        }
    }
}

// MARK: - Version helpers

func currentMacOSVersion() -> String {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    return v.patchVersion == 0
        ? "\(v.majorVersion).\(v.minorVersion)"
        : "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
}

/// Numeric version comparison — handles 15.10 > 15.9 correctly.
func versionGTE(_ a: String, _ b: String) -> Bool {
    let av = a.split(separator: ".").compactMap { Int($0) }
    let bv = b.split(separator: ".").compactMap { Int($0) }
    for i in 0..<max(av.count, bv.count) {
        let ai = i < av.count ? av[i] : 0
        let bi = i < bv.count ? bv[i] : 0
        if ai < bi { return false }
        if ai > bi { return true }
    }
    return true
}

func isValidVersion(_ v: String) -> Bool {
    v.split(separator: ".").compactMap { Int($0) }.count >= 2
}

func formatInterval(_ seconds: Int) -> String {
    if seconds < 3600  { return "\(seconds / 60) minutes" }
    if seconds < 86400 { return "\(seconds / 3600) hours" }
    return "\(seconds / 86400) days"
}

func argValue(_ flag: String, in args: [String]) -> String? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

// MARK: - Bootstrap Token

/// Check if Bootstrap Token is escrowed to MDM.
/// Returns true if the machine can use Bootstrap Token for softwareupdate auth.
func isBootstrapTokenEscrowed() -> Bool {
    let (output, status) = shell("profiles status -type bootstraptoken 2>/dev/null")
    guard status == 0 else {
        cliLog("[Auth] Bootstrap Token check failed — profiles command unavailable")
        return false
    }
    let escrowed = output.lowercased().contains("bootstrap token escrowed to server: yes")
    cliLog("[Auth] Bootstrap Token escrowed: \(escrowed)")
    return escrowed
}

/// Check if the console user has a Secure Token.
/// Required for softwareupdate --stdinpass on Apple Silicon.
func consoleUserHasSecureToken() -> Bool {
    guard let user = consoleUser() else { return false }
    let (output, _) = runDirect("/usr/sbin/sysadminctl", ["-secureTokenStatus", user.name])
    let hasToken = output.lowercased().contains("enabled")
    cliLog("[Auth] Secure Token for \(user.name): \(hasToken ? "enabled" : "disabled")")
    return hasToken
}

// MARK: - Console user (for GUI session launching)

/// The desktop user, from the owner of /dev/console (no shell). Names that are
/// not plain macOS short names are refused so they can never reach a command.
func consoleUser() -> (name: String, uid: Int)? {
    var info = stat()
    guard stat("/dev/console", &info) == 0, info.st_uid != 0,
          let entry = getpwuid(info.st_uid), let raw = entry.pointee.pw_name else { return nil }
    let name = String(cString: raw)
    guard name != "root", name != "loginwindow", CredentialValidation.isSafeAccountName(name) else { return nil }
    return (name, Int(info.st_uid))
}

/// Launch push-ui non-blocking in the console user's GUI session (for toasts/installing).
func launchUIAsUser(_ cmd: String) {
    guard let user = consoleUser() else {
        NotificationHistory.record(state:NotificationHistoryPolicy.state(in:cmd),outcome:"delayed",reason:"No desktop session for nonblocking notification",retry:Date().addingTimeInterval(300))
        cliLog("[UI] No console session; notification remains queued")
        return
    }
    NotificationHistory.record(state:NotificationHistoryPolicy.state(in:cmd),outcome:"requested",reason:"Nonblocking UI launch requested; window appearance is unconfirmed",uid:user.uid)
    cliLog("[UI] Launching as \(user.name) (uid \(user.uid)): \(cmd)")

    // open(1) attaches the app to the user's GUI session. The command string is
    // PUSH's own quoted UI command; it is split into arguments without a shell
    // and refused if it contains anything a shell would expand.
    let uiBinary = resolveUIBinary()
    guard let words = ShellWords.split(cmd), words.first == uiBinary else {
        cliLog("[UI] Refused an unrecognized or unsafe UI launch command")
        return
    }
    let appBundle = uiBinary.components(separatedBy: "/Contents/MacOS/").first ?? ""
    var arguments = ["asuser", String(user.uid), "/usr/bin/sudo", "-n", "-u", user.name, "--"]
    if appBundle.hasSuffix(".app") { arguments += ["/usr/bin/open", "-n", appBundle, "--args"] + words.dropFirst() }
    else { arguments += words }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { cliLog("[UI] Could not start GUI session process (error code \((error as NSError).code))") }
}

/// Launch push-ui BLOCKING in the console user's GUI session.
/// Returns the exit code. Times out after timeoutMinutes (default 15).
/// The controller finishes as soon as a valid receipt exists, whether or not
/// push-ui is still running (app prompts keep their window open to show progress).
/// `onReceipt` gets that receipt; it never changes the returned code.
func runUIBlocking(_ cmd: String, timeoutMinutes: Int = 15, onDisplayed: (() -> Void)? = nil, onReceipt: ((PopupResultReceipt) -> Void)? = nil) -> Int32 {
    let console=consoleUser()
    let audit=NotificationAttempt(command:cmd,uid:console?.uid)
    guard let user=console else{return audit.finish(101)}
    let fm = FileManager.default
    let session = URL(fileURLWithPath:"/private/tmp/push-ui-session-" + UUID().uuidString)
    let ready = session.appendingPathComponent("ready")
    let resultFile = session.appendingPathComponent("result")
    let log = session.appendingPathComponent("output")
    do {
        try fm.createDirectory(at:session,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        if getuid() == 0 { try fm.setAttributes([.ownerAccountID:NSNumber(value:user.uid)],ofItemAtPath:session.path) }
        else if getuid() != user.uid { try? fm.removeItem(at:session); return audit.finish(101) }
    } catch { return audit.finish(99) }
    defer { try? fm.removeItem(at:session) }
    guard fm.createFile(atPath:log.path,contents:nil,attributes:[.posixPermissions:0o600]),
          let output = try? FileHandle(forUpdating:log) else { return audit.finish(99) }
    defer { try? output.close() }
    if getuid()==0 {do{try fm.setAttributes([.ownerAccountID:NSNumber(value:user.uid)],ofItemAtPath:log.path)}catch{return audit.finish(99)}}
    let process = Process()
    process.executableURL = URL(fileURLWithPath:"/bin/launchctl")
    guard let openArguments=PopupLaunchProtocol.openArguments(command:cmd,binary:resolveUIBinary(),ready:ready.path,result:resultFile.path,output:log.path) else {cliLog("[UI] Refused an unrecognized or unsafe popup launch command");return audit.finish(99)}
    // No shell: launchctl → sudo → open with an argument vector.
    process.arguments = ["asuser",String(user.uid),"/usr/bin/sudo","-n","-u",user.name,"--","/usr/bin/open"]+openArguments
    process.standardOutput = output; process.standardError = output
    process.standardInput = FileHandle.nullDevice
    do { try process.run() } catch { cliLog("[UI] Could not start GUI session process: \(error.localizedDescription)"); return audit.finish(99) }
    func diagnostic() {
        // Read the original descriptor, not a user-replaceable pathname.
        guard let size = try? output.seekToEnd() else { return }
        try? output.seek(toOffset:size > 1200 ? size - 1200 : 0)
        if let data = try? output.read(upToCount:1200), !data.isEmpty {
            let safe = String(decoding:data,as:UTF8.self).unicodeScalars.filter { $0.value >= 32 && $0.value != 127 || $0 == "\n" }
            cliLog("[UI] Diagnostic: " + String(String.UnicodeScalarView(safe)))
        }
    }
    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        let end = Date().addingTimeInterval(1)
        while process.isRunning && Date() < end { Thread.sleep(forTimeInterval:0.05) }
        if process.isRunning { kill(process.processIdentifier,SIGKILL) }
        process.waitUntilExit()
    }
    cliLog("[UI] LaunchServices request started; waiting for window acknowledgement")
    RuntimeHealthScope.phase("openingPrompt","Opening a PUSH prompt")
    let startup = Date().addingTimeInterval(20)
    let timeout = Date().addingTimeInterval(TimeInterval(timeoutMinutes * 60))
    var visible = false
    var recordedLauncherExit=false
    // Do not tie this loop to open's lifetime. open -n returns before the UI
    // responds, and open -W can fail to identify a just-launched process.
    while true {
        if !visible && fm.fileExists(atPath:ready.path) {
            visible = true
            audit.displayed()
            onDisplayed?()
            RuntimeHealthScope.phase("waitingForUser","Waiting for a response to the visible PUSH prompt")
            cliLog("[UI] Window reported visible in the console session")
        }
        var receiptValue:PopupResultReceipt?
        // The session folder is owned by the desktop user, who can swap the receipt
        // for a symlink, FIFO or device at any time: read it only through the
        // opened descriptor (see OwnedFileRead), never by path.
        if let bytes=OwnedFileRead.read(resultFile.path,ownerUID:UInt32(user.uid),maxBytes:4096) {receiptValue=PopupResultReceipt.decodeReceipt(bytes,session:session.lastPathComponent)}
        let receipt:Int32?=receiptValue?.code
        let launcherExited = !process.isRunning
        if launcherExited && !recordedLauncherExit {recordedLauncherExit=true;cliLog("[UI] Launcher exited with status \(process.terminationStatus); waiting for the popup receipt independently")}
        let launcherFailed=launcherExited && (process.terminationReason != .exit || process.terminationStatus != 0)
        let decision=PopupSessionPolicy.decision(visible:visible,receipt:receipt,launcherFailure:launcherFailed,startupExpired:Date()>=startup,responseExpired:Date()>=timeout)
        if case .finish(let code)=decision {
            stop()
            if visible, let receiptValue, receiptValue.code == code { onReceipt?(receiptValue) }
            if !visible {diagnostic();cliLog("[UI] No visible-window acknowledgement; controller result \(code)")}
            else if code==100 {cliLog("[UI] No user response before timeout")}
            else {cliLog("[UI] Popup response receipt: \(code)")}
            return audit.finish(code)
        }
        Thread.sleep(forTimeInterval:0.1)
    }
}

// MARK: - push-ui path resolver

func resolveUIBinary() -> String {
    let standard = [
        "\(managedBase)/push-ui.app/Contents/MacOS/push-ui",
        "/usr/local/bin/push-ui.app/Contents/MacOS/push-ui",
    ]
    if let found = standard.first(where: { FileManager.default.fileExists(atPath: $0) }) {
        return found
    }
    // Developer fallback (DerivedData) only for a non-root developer run: a root
    // worker must never pick up a user-writable UI binary. No shell is used.
    if getuid() != 0 {
        let (found, _) = runDirect("/usr/bin/find", [realUserHome + "/Library/Developer/Xcode/DerivedData", "-path", "*/push-ui.app/Contents/MacOS/push-ui", "-type", "f"], discardStderr: true)
        if let derived = found.components(separatedBy: "\n").first(where: { !$0.isEmpty && !$0.contains("Index.noindex") && !$0.contains(".dSYM") }) { return derived }
    }
    return "\(managedBase)/push-ui.app/Contents/MacOS/push-ui"
}


/// Closes open PUSH popups before a new one is shown, but leaves an app-update
/// progress window alone: it closes itself when the update finishes, and killing it
/// would hide the result from the user. No shell is used. `-ww`: without a terminal
/// macOS ps cuts args at 79 columns, and --progress-session follows the long payload.
func closePopupWindows() {
    let (pids, status) = runTool("/usr/bin/pgrep", ["-x", "push-ui"], timeout: 10, discardStderr: true)
    guard status == 0 else { return }
    for line in pids.split(separator: "\n") {
        guard let pid = Int32(line.trimmingCharacters(in: .whitespaces)), pid > 1 else { continue }
        let (args, ok) = runTool("/bin/ps", ["-ww", "-o", "args=", "-p", String(pid)], timeout: 10, discardStderr: true)
        if ok == 0 && args.contains("--progress-session") { continue }
        kill(pid, SIGTERM)
    }
}
