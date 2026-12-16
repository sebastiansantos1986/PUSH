// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: main.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// main.swift — push-cli entry point
// PUSH — Proactive Update Scheduling Helper

import Foundation

let cliVersion = "1.16.7"

func printHelp() {
    print("""
\u{001B}[1mpush-cli\u{001B}[0m v\(cliVersion) — PUSH Command Line Interface

\u{001B}[1mDETECTION & SCHEDULING\u{001B}[0m
  notice                  Standalone informational alert/toast
  hardware check --target 27 [--popup]  Apple hardware support check
  self-service-upgrade --major 26|27 --config <installed-profile>  Live optional Self Service upgrade
  major-offer --debug     Safe optional major-upgrade simulation (no live actions)
  auto-check              Detect updates, manage nudge schedule
  auto-check --dry-run    Preview without writing anything
  auto-check --force      Ignore reminder timing and alert hours; retain safety checks
  entra status            Saved per-user registration status (not cloud compliance)
  entra check             Refresh local registration evidence; no popup or recon
  entra notify            Show a LIVE reminder only when registration is needed
  entra notify --force    Override reminder timing, not registration/setup checks
  entra preview --stage 1 Safe preview of reminder stage 1–4
  entra install-daemon    Enable separate 5-minute registration monitor
  entra uninstall-daemon Pause registration monitoring
  apps status             Show app policy, catalog and last report summary
  apps check              Check installed catalog apps; no app downloads or installs
  apps report [--json]    Show the app patching report (no sudo needed)
  apps discover           List Sparkle apps outside the catalog (report only)
  apps catalog list|validate|teams  Inspect the app catalog; teams compares installed Team IDs
  apps preview [prompt|quit|done|doneQuiet]  Safe app prompt/toast test (nothing updates)
  apps notify             Show a LIVE app prompt (Update can start app updates)
  apps update all         Ask the logged-in user first, then update approved CLOSED apps
  apps update google-chrome  Same, for one approved app (catalog ID)
  Add --no-prompt to apps update to skip asking the user (printed clearly; admins only)
  Open apps are never force-quit: one open app gets "Quit & update"; others are reported
  check-now               Discover and save the eligible target; no popup or install
  notify-now              Discover and show the update prompt now; no automatic install
  install-now             Discover and request installation now (real action)
  force check|notify|install  Aliases for the three commands above
  Add --dry-run to any command to preview it: nothing is installed, restarted, written or shown

\u{001B}[1mSTATUS\u{001B}[0m
  wallpaper status        Saved wallpaper policy (no desktop change)
  wallpaper reconcile     LIVE wallpaper-only enforcement/restoration; no OS upgrade
  status                  Full compliance report
  check                   Exit 0=compliant, 1=needs update, 2=error
  reboot status           Show uptime restart policy and state
  reboot check            Evaluate restart policy (quiet/warning/force)
  reboot nudge            Show restart reminder popup now
  reboot force            Show forced restart countdown popup now
  reboot reset            Clear reboot deferrals and prompt schedule
  reboot now --confirm    Restart this Mac now

\u{001B}[1mCONFIG\u{001B}[0m
  config show             Print current config (YAML)
  config get <key>        Read one value  (e.g. update.targetVersion)
  config set <key> <val>  Write one value (e.g. update.maxDeferrals 5)
  config validate         Check config for errors

\u{001B}[1mPOPUPS\u{001B}[0m
  popup <state>                     Show a popup manually
  popup toast                       Corner toast notification
  popup softNudge                   Soft nudge popup
  popup hardBlock                   Hard block popup
  popup downloading                 Download progress popup
    --download-progress 0.42        Progress 0.0 to 1.0
  popup preflightDisk               Disk space warning
    --disk-available 8.5            Available GB
    --disk-required 25              Required GB
  popup preflightPower              AC power required popup
  popup installing                  Installing popup
  popup rebooting                   Reboot countdown
  popup compliant                   Already up to date
  popup error --error "message"     Error popup

\u{001B}[1mINSTALL\u{001B}[0m
  install                 Run full install workflow (auto-detects best method)
  download                Download macOS update without installing
  download --method native         Force softwareupdate download
  download --method mist           Force mist-cli download
  download --beta                  Include beta builds (mist only)
  install-extras          Install non-system updates (Xcode, CLT, etc.)
  install-safari          Install Safari update only
  report                  Compliance report (--json or --csv)

\u{001B}[1mAUTH\u{001B}[0m
  auth set-password         Store local admin password in System Keychain (recommended)
  auth set-password --account localadmin  Specify account
  auth show                 Show stored credentials status
  auth clear                Remove credentials from keychain

\u{001B}[1mMDM / JAMF\u{001B}[0m
  mdm check               Check MDM enrollment + bootstrap token + user auth
  mdm recon               Submit Jamf inventory (jamf recon)
  mdm fix-swu             Restart softwareupdate daemons
  jamf show-laps          Report leftover legacy Jamf API/LAPS settings (no longer used)
  jamf clear-laps-secret  Remove a legacy LAPS API client secret from the System Keychain
  grace grant --days 7    Grant IT grace period extension
  grace status            Check active grace period
  grace revoke            Remove grace period
  self-update             Install a newer signed, notarized PUSH package (off by default; selfUpdate.enabled)
  self-update --check     Check if update is available (exit 0=current, 1=available)
  dashboard               Generate HTML compliance dashboard
  dashboard --open        Generate and open in browser
  dashboard --output <f>  Save to file

\u{001B}[1mSTATE\u{001B}[0m
  reset                   Clear all deferrals and state
  reset --deferrals-only  Clear deferral count only
  reset --install         Clear install flags (installStarted/installCompleted)

\u{001B}[1mLOGGING\u{001B}[0m
  log show                Print recent log entries (last 50 lines)
  log show --lines 100    Print last N lines
  log tail                Stream live log output (Ctrl+C to stop)
  log clear               Clear the log file

\u{001B}[1mDAEMON\u{001B}[0m
  install-daemon              Install LaunchDaemon (runs auto-check on schedule)
  install-daemon --interval 2h  Custom interval: 1h, 2h, 4h, 8h, 24h
  uninstall-daemon            Remove LaunchDaemon

\u{001B}[1mDEBUG\u{001B}[0m
  debug on                Enable dry-run mode (no actual install)
  debug off               Disable dry-run mode
  debug status            Show debug state

\u{001B}[1mEXAMPLES\u{001B}[0m

  \u{001B}[2m# Detection & Compliance\u{001B}[0m
  sudo push-cli auto-check                                    Run update check and nudge schedule
  sudo push-cli auto-check --force                            Force run (ignores alert window)
  sudo push-cli auto-check --dry-run                          Preview without making changes
  push-cli status                                             Show compliance status and schedule

  \u{001B}[2m# Config\u{001B}[0m
  push-cli config get update.targetVersion                    Read a config value
  sudo push-cli config set update.targetVersion 26.4.1        Set target version
  sudo push-cli config set update.deadline "2026-12-20T17:00:00-06:00"  Explicit deadline (ISO 8601 with time zone; "" clears)
  sudo push-cli config set update.maxDeferrals 3              Set max deferrals
  sudo push-cli config set schedule.alertStartHour 8          Alert window starts at 8am
  sudo push-cli config set toast.soundName "Funk"             Set toast sound
  sudo push-cli config set toast.message 'Hello!\\n\\nmacOS is available.'
  push-cli config validate                                    Check config for errors

  \u{001B}[2m# Popup Testing — show any UI state manually\u{001B}[0m
  sudo push-cli popup softNudge                               Daily nudge popup
  sudo push-cli popup hardBlock                               Hard block (deadline passed)
  sudo push-cli popup toast                                   Corner toast notification
  sudo push-cli popup downloading --download-progress 0.0 --download-subtitle "Connecting…"
  sudo push-cli popup downloading --download-progress 0.42 --download-subtitle "Downloading macOS… 42%"
  sudo push-cli popup downloading --download-progress 0.96 --download-subtitle "Finalizing… 11 of 13 GB"
  sudo push-cli popup installing                              Installation in progress
  sudo push-cli popup rebooting                               Restart countdown
  sudo push-cli popup compliant                               Already up to date
  sudo push-cli popup error --error "Download failed. Contact IT."
  sudo push-cli popup preflightDisk --disk-available 8.5 --disk-required 40
  sudo push-cli popup preflightPower                          AC power required

  \u{001B}[2m# Reboot / Uptime Control\u{001B}[0m
  sudo push-cli reboot status                                 Show reboot policy state
  sudo push-cli reboot check                                  Evaluate reboot policy
  sudo push-cli reboot nudge                                  Show reboot reminder popup
  sudo push-cli reboot force --timer 300                      Show forced restart countdown
  sudo push-cli reboot reset                                  Clear reboot deferral state

  \u{001B}[2m# State & Reset\u{001B}[0m
  sudo push-cli reset                                         Reset everything
  sudo push-cli reset --deferrals-only                        Reset deferral count only
  sudo push-cli reset --install                               Clear stuck install state (no Xcode needed)

  \u{001B}[2m# Auth (Apple Silicon)\u{001B}[0m
  sudo push-cli auth set-password --account localadmin        Store password in keychain
  push-cli auth show                                          Check credential status
  sudo push-cli auth clear                                    Remove stored credentials

  \u{001B}[2m# Daemon\u{001B}[0m
  sudo push-cli install-daemon --interval 1h                  Run auto-check every hour
  sudo push-cli install-daemon --interval 30m                 Every 30 minutes (testing)
  sudo push-cli uninstall-daemon                              Remove daemon

  \u{001B}[2m# Logs\u{001B}[0m
  push-cli log show                                           Show recent log entries
  push-cli log tail                                           Live log stream (Ctrl+C to stop)
  push-cli log clear                                          Clear log file

  \u{001B}[2m# Reporting\u{001B}[0m
  push-cli report                                             Compliance summary
  push-cli report --json                                      JSON format
  push-cli report --csv                                       CSV format
""")
}

let args    = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? ""
let rest    = args.isEmpty ? [] : Array(args.dropFirst())

// "Add --dry-run to preview any command without actions": every command that
// installs, restarts, writes system state or shows a live prompt stops here
// with a description (see DryRunGate for the list).
if let preview = DryRunGate.preview(command: command, rest: rest) {
    cliPrint(preview)
    exit(0)
}

switch command {
case "notice": StandaloneNoticeCommand(args:rest).run()
case "hardware": HardwareCompatibilityCommand(args:rest).run()
case "major-offer": MajorUpgradeDemoCommand(args:rest).run()
case "check-now":        AutoCheckCommand(args: rest + ["--check-only"]).run()
case "notify-now":       AutoCheckCommand(args: rest + ["--notify-only"]).run()
case "self-service-upgrade": SelfServiceUpgradeCommand(args:rest).run()
case "install-now":      AutoCheckCommand(args: rest + ["--install-now"]).run()
case "force":
    switch rest.first {
    case "check": AutoCheckCommand(args: Array(rest.dropFirst()) + ["--check-only"]).run()
    case "notify": AutoCheckCommand(args: Array(rest.dropFirst()) + ["--notify-only"]).run()
    case "install": AutoCheckCommand(args: Array(rest.dropFirst()) + ["--install-now"]).run()
    default: cliError("Usage: push-cli force check|notify|install [--dry-run]")
    }
case "auto-check":
    AppUpdatesCommand(args:["scheduled"] + (rest.contains("--scheduled") ? ["--from-daemon"] : []) + (rest.contains("--dry-run") ? ["--dry-run"] : [])).run()
    AutoCheckCommand(args: rest).run()
case "entra": EntraNudgeCommand(args:rest).run()
case "apps": AppUpdatesCommand(args:rest).run()
case "wallpaper": WallpaperCommand(args:rest).run()
case "status":           StatusCommand(args: rest).run()
case "check":            CheckCommand(args: rest).run()
case "reboot":           RebootCommand(args: rest).run()
case "config":           ConfigCommand(args: rest).run()
case "popup":            PopupCommand(args: rest).run()
case "install":          runInstallCommand(args: rest)
case "download":         DownloadCommand(args: rest).run()
case "install-extras":   InstallExtrasCommand(args: rest).run()
case "install-safari":   InstallSafariCommand(args: rest).run()
case "auth":             AuthCommand(args: rest).run()
case "mdm":              MDMCommand(args: rest).run()
case "jamf":             JamfCommand(args: rest).run()
case "reset":            ResetCommand(args: rest).run()
case "report":           ReportCommand(args: rest).run()
case "grace":            GraceCommand(args: rest).run()
case "log":              LogCommand(args: rest).run()
case "install-daemon":   InstallDaemonCommand(args: rest).run()
case "uninstall-daemon": UninstallDaemonCommand(args: rest).run()
case "self-update":      SelfUpdateCommand(args: rest).run()
case "dashboard":        DashboardCommand(args: rest).run()
case "debug":            DebugCommand(args: rest).run()
case "--help", "-h", "help", "": printHelp(); exit(0)
case "--version", "-v":  print("push-cli v\(cliVersion)"); exit(0)
default:
    cliError("Unknown command '\(command)'. Run push-cli --help for usage.")
    exit(1)
}
