// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: DownloadCommand.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// DownloadCommand.swift — Download macOS update without installing
//
// Usage:
//   push-cli download                     Auto-detect best method
//   push-cli download --method native     Force softwareupdate
//   push-cli download --method mist       Force mist-cli
//   push-cli download --beta              Include beta builds (mist only)

import Foundation

struct DownloadCommand {
    let args: [String]
    var method: String { argValue("--method", in: args) ?? "auto" }
    var isBeta: Bool   { args.contains("--beta") }

    func run() {
        guard getuid() == 0 else {
            cliError("download requires root. Run: sudo push-cli download"); exit(1)
        }
        guard let config = try? loadConfig() else {
            cliError("Cannot load config"); exit(1)
        }

        if config.debug.dryRun {cliPrint("Dry run: would choose the macOS download route. No download started.");return}
        let version = config.update.targetVersion
        guard numericOSVersion(version) != nil else {
            cliError("No target version set. Run: sudo push-cli config set update.targetVersion <version>"); exit(1)
        }

        cliSection("⬇️  Download macOS \(version)")
        cliInfo("Method:", method)
        cliInfo("Platform:", "\(isAppleSilicon() ? "Apple Silicon" : "Intel") / macOS \(macOSMajor)")

        switch method {
        case "mist":   runMist(config: config, version: version)
        case "native": runNative(config: config, version: version)
        default:       runAuto(config: config, version: version)
        }
    }

    // MARK: - Auto

    private func runAuto(config: CLIConfig, version: String) {
        let listing=nativeOSUpdateCatalog()
        switch MacOSUpdateRouting.route(running:currentMacOSVersion(),target:version,listing:listing.0,catalogSucceeded:listing.1==0,maximumMajor:config.auto.maximumMajorVersion,skipBetas:config.auto.skipBetas,restartOnly:false) {
        case .native(let update):cliInfo("Native macOS offer:",update.version);runNativeWithLabel(label:update.label,config:config)
        case .fullInstaller:runMist(config:config,version:version)
        case .compliant:cliSuccess("This Mac already meets the requested macOS target.")
        case .unavailable(let reason):cliError(reason)
        }
    }

    // MARK: - Native (softwareupdate)

    private func runNative(config:CLIConfig,version:String) {
        let listing=nativeOSUpdateCatalog()
        switch MacOSUpdateRouting.route(running:currentMacOSVersion(),target:version,listing:listing.0,catalogSucceeded:listing.1==0,maximumMajor:config.auto.maximumMajorVersion,skipBetas:config.auto.skipBetas,restartOnly:false) {
        case .native(let update):runNativeWithLabel(label:update.label,config:config)
        case .compliant:cliSuccess("This Mac already meets the requested macOS target.")
        case .fullInstaller:cliError("A major upgrade requires the full-installer download route. Use auto or your explicit mist method.")
        case .unavailable(let reason):cliError(reason)
        }
    }

    private func runNativeWithLabel(label: String, config: CLIConfig) {
        let user    = consoleUser()
        // Download-only: no password is read here (YAML never holds one).
        let pwd: String? = nil
        let acct: String? = nil

        cliLog("[Download] Running: softwareupdate --download \"\(label)\" [as: \(user?.name ?? "root")]")
        cliPrint("Downloading via softwareupdate… (this may take a while)")

        let (out, status) = runSoftwareUpdateDownload(label: label,
                                                      password: pwd,
                                                      account: acct,
                                                      user: user)
        if status == 0 {
            cliSuccess("Download complete: \(label)")
        } else {
            cliError("softwareupdate download failed (exit \(status))")
            cliLog("[Download] Output: \(out)")
            exit(1)
        }
    }

    private func runSoftwareUpdateDownload(label: String,
                                           password: String?,
                                           account: String?,
                                           user: (name: String, uid: Int)?) -> (String, Int32) {
        let executable: String
        var args: [String]
        var stdinText: String? = nil

        if isAppleSilicon(), let user {
            executable = "/bin/launchctl"
            args = [
                "asuser", "\(user.uid)",
                "/usr/bin/sudo", "-u", "root",
                "/usr/sbin/softwareupdate",
                "--download", label,
                "--agree-to-license"
            ]
            if let password, let account, !account.isEmpty {
                args += ["--user", account, "--stdinpass"]
                stdinText = password + "\n"
            }
        } else {
            executable = "/usr/sbin/softwareupdate"
            args = ["--download", label, "--agree-to-license"]
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        let inputPipe: Pipe?
        if stdinText != nil {
            let pipe = Pipe()
            process.standardInput = pipe
            inputPipe = pipe
        } else {
            inputPipe = nil
        }

        do {
            try process.run()
            if let stdinText, let inputPipe {
                inputPipe.fileHandleForWriting.write(Data(stdinText.utf8))
                try? inputPipe.fileHandleForWriting.close()
            }
            let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (String(data: data, encoding: .utf8) ?? "", process.terminationStatus)
        } catch {
            return ("\(error)", -1)
        }
    }

    // MARK: - Mist-CLI

    private func runMist(config: CLIConfig, version: String) {
        guard let mist = findMistCLI() else {
            cliError("mist-cli not found at /usr/local/bin/mist or /opt/homebrew/bin/mist")
            cliPrint("Install mist-cli: https://github.com/ninxsoft/mist-cli")
            exit(1)
        }

        // Get the build number for the target version using mist list
        cliPrint("Querying mist-cli for available installers…")
        let listArgs = isBeta ? ["--include-betas"] : []
        let (listOut, _) = runDirect(mist, ["list", "installer", "--output-type", "csv", "--no-ansi", "--compatible"] + listArgs, discardStderr: true)
        guard let build = parseMistBuild(version: version, csv: listOut) else {
            cliError("macOS \(version) not found via mist-cli")
            cliLog("[Download] mist list output:\n\(listOut)")
            exit(1)
        }

        cliInfo("Found build:", build)
        let betaFlag = isBeta ? ["--include-betas"] : []
        let appName  = "Install %NAME%.app"
        let dlDir    = "\(managedBase)/downloads"
        guard AppleInstallerTrust.prepareDownloadDirectory() else { cliError("PUSH could not prepare its protected installer download folder."); exit(1) }

        // Argument vector: the build string from mist's own output never reaches a shell.
        let mistArguments = ["download", "installer", "--force", "--no-ansi", "--output-directory", dlDir, "--compatible"] + betaFlag + [build, "application", "--application-name", appName]
        cliLog("[Download] Running mist-cli: \(mist) \(mistArguments.joined(separator: " "))")
        cliPrint("Downloading via mist-cli… (this may take a while)")

        let (_, status) = runDirect(mist, mistArguments)
        if status == 0 {
            cliSuccess("Download complete via mist-cli")
        } else {
            cliError("mist-cli download failed (exit \(status))")
            exit(1)
        }
    }

    // MARK: - Helpers

    private func parseSWULabel(version: String, output: String) -> String? {
        return nativeUpdateLabel(version: version, output: output)
    }

    private func parseMistBuild(version: String, csv: String) -> String? {
        // CSV columns: Version, Build, Size, Date, ...
        for line in csv.components(separatedBy: "\n") {
            let cols = line.components(separatedBy: ",")
            guard cols.count >= 2 else { continue }
            let v = cols[0].trimmingCharacters(in: .whitespacesAndNewlines)
                           .replacingOccurrences(of: "\"", with: "")
            let b = cols[1].trimmingCharacters(in: .whitespacesAndNewlines)
                           .replacingOccurrences(of: "\"", with: "")
            if sameOSVersion(v, version) { return b }
        }
        return nil
    }

    private func findMistCLI() -> String? {
        ["/usr/local/bin/mist", "/opt/homebrew/bin/mist"]
            .first { FileManager.default.fileExists(atPath: $0) }
    }
}
