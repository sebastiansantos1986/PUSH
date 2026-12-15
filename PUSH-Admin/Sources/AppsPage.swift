// PUSH Admin — Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
import SwiftUI
import AppKit

private struct AppReport: Decodable {
    struct Record: Decodable { var installed: String?; var target: String?; var result: String?; var checked: Date?; var deadline: Date? }
    var apps: [String:Record]
}
struct AppsPage: View {
    @EnvironmentObject var store: AdminStore
    @State private var refreshID = UUID()
    @State private var appPreview: AppPromptPreviewKind = .grouped
    @State private var appPreviewRevision = UUID()
    private var selected: [String] { AppUpdatePolicy.ids(store.document.value("apps.approved") ?? "") }
    private var report: AppReport? {
        guard let data = FileManager.default.contents(atPath:"/Library/Management/PUSH/apps-state.json") else { return nil }
        return try? JSONDecoder().decode(AppReport.self,from:data)
    }
    private func resolved(_ key: String) -> String {
        if let field = configGroups.flatMap(\.fields).first(where: { $0.id == key }) { return store.document.value(field) }
        return store.document.value(key) ?? ""
    }
    private func value(_ key: String) -> Binding<String> {
        Binding(get:{resolved(key)},set:{store.document.edits[key] = $0})
    }
    private func flag(_ key: String) -> Binding<Bool> {
        Binding(get:{resolved(key) == "true"},set:{store.document.edits[key] = $0 ? "true" : "false"})
    }
    private var catalogNote: String {
        switch AdminAppCatalog.current.source {
        case .bundled: return "\(AdminAppCatalog.current.apps.count) apps in the PUSH app catalog shipped with this app."
        case .installed: return "\(AdminAppCatalog.current.apps.count) apps in the catalog of the PUSH client installed on this Mac."
        case .builtIn: return "The PUSH app catalog was not found, so only a short built-in list is shown."
        }
    }
    private func number(_ title: String, _ key: String, _ fallback: Int, _ range: ClosedRange<Int>, step: Int, unit: String) -> some View {
        let binding = Binding<Int>(get:{ min(range.upperBound, max(range.lowerBound, Int(resolved(key)) ?? fallback)) }, set:{ store.document.edits[key] = String($0) })
        return HStack {
            Text(title)
            Spacer()
            Stepper("\(binding.wrappedValue) \(unit)", value:binding, in:range, step:step)
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:22) {
                PageHeading(eyebrow:"APP MANAGEMENT",title:"Keep approved apps current.",subtitle:"Choose once. Discover vendor releases, remind users, and update apps after they close them.")
                AdminCard {
                    HStack {
                        Label("Approved applications",systemImage:"checkmark.shield").font(.headline)
                        Spacer()
                        Text(store.document.approvesAllApps ? "All verified catalog apps" : "\(selected.count) selected").font(.caption).foregroundStyle(.secondary)
                    }
                    CatalogAppChecklist(approved:{store.document.appApproved($0)},set:{store.document.approveApp($0,enabled:$1)},allApproved:store.document.approvesAllApps,setAll:{store.document.approveAllApps($0)})
                    if let saved = report, !selected.isEmpty {
                        let keys: [String] = saved.apps.keys.filter { store.document.appApproved($0) }.sorted()
                        if !keys.isEmpty {
                            Divider()
                            Text("Last saved results").font(.subheadline.weight(.semibold))
                            ForEach(keys, id:\.self) { key in
                                if let record = saved.apps[key] {
                                    HStack(alignment:.firstTextBaseline) {
                                        Text(AdminAppCatalog.name(for:key)).font(.callout)
                                        Spacer()
                                        if let installed = record.installed, !installed.isEmpty { Text(installed + " → " + (record.target ?? "Unknown")).font(.system(.caption,design:.monospaced)).foregroundStyle(.secondary) }
                                        Text(record.result ?? "Not checked").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    Text("Leave apps managed by another tool unchecked. App Store copies, missing apps, and apps whose publisher cannot be verified are skipped.").font(.caption).foregroundStyle(.secondary)
                }
                AdminCard {
                    Label("One policy, recurring checks",systemImage:"clock.arrow.circlepath").font(.headline)
                    Toggle("Enable approved app management",isOn:flag("apps.enabled"))
                    Toggle("Show one grouped reminder every hour",isOn:flag("apps.notifyHourly"))
                    Toggle("Update closed apps quietly, then tell the user",isOn:flag("apps.autoUpdateClosed"))
                    HStack {
                        Text("Grace period")
                        Spacer()
                        Stepper("\(Int(value("apps.graceDays").wrappedValue) ?? 7) days",value:Binding(get:{Int(value("apps.graceDays").wrappedValue) ?? 7},set:{value("apps.graceDays").wrappedValue=String($0)}),in:1...365)
                    }
                    TextField("All-app deadline override · optional ISO 8601 timestamp",text:value("apps.deadline")).textFieldStyle(.roundedBorder)
                    DisclosureGroup("Per-app deadline overrides") {
                        VStack(spacing:10) {
                            TextField("Chrome deadline",text:value("apps.chromeDeadline"))
                            TextField("Firefox deadline",text:value("apps.firefoxDeadline"))
                            TextField("VS Code deadline",text:value("apps.vscodeDeadline"))
                        }.textFieldStyle(.roundedBorder).padding(.top,10)
                    }
                    Text("Per-app overrides take priority, then the all-app override, then days from first detection. Users are asked before every app update: the grouped prompt lists the apps, and a single open app gets \"needs to close to update\" with In 5 minutes or Quit & update (a normal quit; PUSH never force-quits). With quiet updates on, closed apps update during scheduled checks without a prompt and the user sees a toast afterwards. Overdue reminders never force an open app to quit.").font(.caption).foregroundStyle(.secondary)
                }
                AdminCard {
                    Label("Preview the user experience",systemImage:"rectangle.on.rectangle").font(.headline)
                    Text("Sample data. Buttons are simulated: no app quits, nothing is downloaded or updated. Update and Quit & update play a simulated progress run.").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Picker("Window",selection:$appPreview) {
                            ForEach(AppPromptPreviewKind.allCases) { kind in Text(kind.title).tag(kind) }
                        }.pickerStyle(.menu).fixedSize()
                        Button("Replay") { appPreviewRevision = UUID() }
                    }
                    StudioPreview(state:.appUpdates,yaml:store.document.yaml,progress:0,deferrals:0,logoData:store.document.logoImageData,chooseLogo:{store.choosePopupLogo()},appNotices:store.document.appPreviewNotices(),appPreview:appPreview)
                        .id(store.document.yaml + appPreview.rawValue + appPreviewRevision.uuidString).frame(height:620)
                }
                AdminCard {
                    Label("Discovery & downloads",systemImage:"arrow.down.circle").font(.headline)
                    Toggle("Report self-updating apps that are not in the catalog",isOn:flag("apps.discoverSparkle"))
                    Toggle("Also update those discovered apps",isOn:flag("apps.autoPatchDiscovered")).disabled(!flag("apps.discoverSparkle").wrappedValue)
                    Text("Off keeps discovered apps report-only. They are listed in the app report on each Mac.").font(.caption).foregroundStyle(.secondary)
                    number("Largest download","apps.maxDownloadMB",2048,1...8192,step:256,unit:"MB")
                    number("Download time limit","apps.downloadTimeoutMinutes",30,1...180,step:5,unit:"minutes")
                    number("Check vendors for new versions every","apps.latestCheckHours",6,1...168,step:1,unit:"hours")
                }
                AdminCard {
                    Label("Readiness & saved results",systemImage:"wrench.and.screwdriver").font(.headline)
                    Text("PUSH downloads, verifies and installs approved apps itself. Nothing else needs to be deployed.").font(.caption).foregroundStyle(.secondary)
                    Text(catalogNote).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Copy check command") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("sudo /Library/Management/PUSH/push-cli apps check",forType:.string);store.notice="Copied the read-only app discovery command. Apply your approved app policy first." }
                        Button("Refresh saved results") { refreshID = UUID() }
                    }
                    Text("Apply the draft in Deployment, then enable hourly checks. No commands run from this page. Its results come from the installed engine's saved app report.").font(.caption).foregroundStyle(.secondary)
                }
                ValidationSummary()
            }.padding(28).id(refreshID)
        }
    }
}

/// Approval list for the PUSH app catalog, shared by App Updates, the setup
/// wizard and the workflow builder. Plain toggles only.
struct CatalogAppChecklist: View {
    let approved: (String) -> Bool
    let set: (String, Bool) -> Void
    let allApproved: Bool
    let setAll: (Bool) -> Void
    var body: some View {
        VStack(alignment:.leading, spacing:8) {
            Toggle("Approve every verified catalog app", isOn:Binding(get:{ allApproved }, set:{ setAll($0) }))
            ScrollView {
                VStack(alignment:.leading, spacing:6) {
                    ForEach(AdminAppCatalog.current.apps) { app in
                        Toggle(isOn:Binding(get:{ allApproved ? app.verified : approved(app.id) }, set:{ set(app.id, $0) })) {
                            VStack(alignment:.leading, spacing:1) {
                                Text(app.name)
                                Text(app.verified ? app.id : app.id + " · not verified yet, report only").font(.caption).foregroundStyle(.secondary)
                            }
                        }.disabled(allApproved)
                    }
                }.frame(maxWidth:.infinity, alignment:.leading)
            }.frame(maxHeight:280)
        }
    }
}
