// PUSH Admin — Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
import Foundation

/// One app from PUSH's app catalog, as PUSH Admin needs it to offer approvals.
/// Only display fields are read; sources, URLs and install rules stay with the engine.
struct AdminCatalogApp: Identifiable, Equatable {
    let id: String
    let name: String
    let bundleID: String
    let verified: Bool
}

/// The app catalog PUSH Admin shows. Read, in order, from the copy bundled into
/// PUSH Admin.app (Packaging/build.sh copies Packaging/resources/app-catalog.json),
/// then from an installed client, then a small built-in list.
enum AdminAppCatalog {
    enum Source: Equatable { case bundled, installed, builtIn }
    static let resourceName = "app-catalog"
    static let installedPath = "/Library/Management/PUSH/assets/apps/app-catalog.json"
    /// Approves every verified catalog entry (the engine's "all").
    static let allKeyword = "all"

    static let builtIn: [AdminCatalogApp] = [
        .init(id: "google-chrome", name: "Google Chrome", bundleID: "com.google.Chrome", verified: true),
        .init(id: "firefox", name: "Firefox", bundleID: "org.mozilla.firefox", verified: true),
        .init(id: "vscode", name: "Visual Studio Code", bundleID: "com.microsoft.VSCode", verified: true),
    ]

    /// Catalog ids are short lowercase words; anything else is never written to YAML.
    static func isValidID(_ id: String) -> Bool {
        id.range(of: "^[a-z0-9][a-z0-9._-]{0,63}$", options: .regularExpression) != nil
    }

    /// Decodes the display fields of a catalog file; nil for anything that is not one.
    static func decode(_ data: Data) -> [AdminCatalogApp]? {
        guard data.count <= 2_097_152,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entries = root["entries"] as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        var apps: [AdminCatalogApp] = []
        for entry in entries {
            guard let id = entry["id"] as? String, isValidID(id), seen.insert(id).inserted else { continue }
            let name = (entry["name"] as? String).map { String($0.prefix(80)) } ?? id
            apps.append(.init(id: id, name: name.isEmpty ? id : name, bundleID: entry["bundleID"] as? String ?? "",
                              verified: entry["verified"] as? Bool ?? false))
        }
        return apps.isEmpty ? nil : apps
    }

    static func load(bundle: Bundle = .main, installedPath: String = AdminAppCatalog.installedPath) -> (apps: [AdminCatalogApp], source: Source) {
        if let url = bundle.url(forResource: resourceName, withExtension: "json"),
           let data = try? Data(contentsOf: url), let apps = decode(data) { return (apps, .bundled) }
        if let data = FileManager.default.contents(atPath: installedPath), let apps = decode(data) { return (apps, .installed) }
        return (builtIn, .builtIn)
    }

    /// Loaded once per launch.
    static let current: (apps: [AdminCatalogApp], source: Source) = load()

    /// Ids that may be approved: the loaded catalog plus the built-in list.
    static var knownIDs: Set<String> { Set(current.apps.map(\.id)).union(builtIn.map(\.id)) }

    static func name(for id: String) -> String {
        let key = AppUpdatePolicy.canonicalAppID(id)
        return current.apps.first { $0.id == key }?.name ?? builtIn.first { $0.id == key }?.name ?? id
    }

    /// Problems with an apps.approved value: "all" alone, or known catalog ids.
    static func approvalProblems(_ text: String, known: Set<String> = AdminAppCatalog.knownIDs) -> [String] {
        let ids = AppUpdatePolicy.ids(text)
        if ids.contains(allKeyword) {
            return ids.count == 1 ? [] : ["Approved apps: use \"all\" on its own, or list catalog app IDs."]
        }
        let unknown = ids.map(AppUpdatePolicy.canonicalAppID).filter { !isValidID($0) || !known.contains($0) }
        return unknown.isEmpty ? [] : ["Approved apps: \(unknown.joined(separator: ", ")) is not in the PUSH app catalog."]
    }
}
