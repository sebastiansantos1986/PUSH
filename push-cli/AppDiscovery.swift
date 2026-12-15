// PUSH - Proactive Update Scheduling Helper
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// "Smart" discovery: installed apps outside the catalog that publish an HTTPS
// Sparkle feed become proposed, report-only entries signed by the installed
// copy's own Team ID. Local inspection only; no network.

import Foundation
import Darwin

enum AppDiscovery {
    /// Scans /Applications (and one folder level below it) for Sparkle apps that the
    /// catalog does not cover. Apple, App Store, unsigned and ad-hoc apps are skipped.
    static func scan(root: String = "/Applications", catalog: [AppCatalogEntry]) -> [AppCatalogEntry] {
        let known = Set(catalog.map { $0.bundleID.lowercased() })
        var found: [String: AppCatalogEntry] = [:]
        var inspected = 0
        func visit(_ folder: URL, level: Int) {
            guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
            for item in items.sorted(by: { $0.path < $1.path }) {
                guard inspected < 600 else { return }
                var info = stat()
                guard lstat(item.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, !item.lastPathComponent.hasPrefix(".") else { continue }
                if item.pathExtension.lowercased() != "app" {
                    if level == 0 { visit(item, level: 1) }
                    continue
                }
                inspected += 1
                guard let app = try? AppBundleInspector.read(item), !app.isAppStore,
                      !known.contains(app.bundleID.lowercased()), !app.bundleID.lowercased().hasPrefix("com.apple."),
                      let feed = app.sparkleFeed, AppPatchGate.isSecureURL(feed) else { continue }
                // Read-only signature checks on the installed copy.
                guard (try? AppBundleInspector.verifyCode(item.path)) != nil, let team = AppBundleInspector.teamID(item.path),
                      let proposal = AppDiscoveryPolicy.proposal(name: app.name, bundleID: app.bundleID, path: item.path, teamID: team,
                                                                 feedURL: feed, publicEDKey: app.sparkleKey, executable: app.executable,
                                                                 minimumOS: app.minimumOS) else { continue }
                if found[proposal.id] == nil { found[proposal.id] = proposal }
            }
        }
        visit(URL(fileURLWithPath: root), level: 0)
        return found.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Scans and saves the proposals. Returns them with a short summary line.
    @discardableResult
    static func refresh(catalog: [AppCatalogEntry]) -> [AppCatalogEntry] {
        let proposals = scan(catalog: catalog)
        do { try DiscoveredAppStore.save(proposals) }
        catch { cliWarning("Discovered apps could not be saved: " + error.localizedDescription) }
        return proposals
    }
}
