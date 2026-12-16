// PUSH Admin — Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
import SwiftUI

/// What PUSH does once a fixed macOS target is installed (engine key auto.holdAtTarget).
/// A fixed target is a minimum: by default the engine keeps Macs current within the
/// installed macOS generation and never starts a major upgrade on its own.
enum FixedTargetFollowUp: String, CaseIterable, Identifiable {
    case keepCurrent, stay
    var id: String { rawValue }
    var holdAtTarget: Bool { self == .stay }
    init(holdAtTarget: Bool) { self = holdAtTarget ? .stay : .keepCurrent }

    static func versionText(_ version: String) -> String {
        let trimmed = version.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "this version" : trimmed
    }
    static func generationText(_ version: String) -> String {
        guard let parts = versionParts(version.trimmingCharacters(in: .whitespaces)) else { return "this macOS generation" }
        return "macOS \(parts[0])"
    }
    static func heading(version: String) -> String { "Once \(versionText(version)) is installed:" }
    func title(version: String) -> String {
        switch self {
        case .keepCurrent: return "Keep Macs current within \(Self.generationText(version)) (recommended)"
        case .stay: return "Stay on \(Self.versionText(version))"
        }
    }
    func detail(version: String) -> String {
        switch self {
        case .keepCurrent:
            return "PUSH treats \(Self.versionText(version)) as a minimum. After it is installed, each newer stable release in \(Self.generationText(version)) is offered with its own automatic deadline. Excluded versions, betas, generation limits and deferral limits still apply; no major upgrade starts."
        case .stay:
            return "Macs stay on \(Self.versionText(version)). PUSH stays silent while they meet it, even when Apple offers newer updates."
        }
    }
}

extension ConfigDocument {
    var fixedTargetFollowUp: FixedTargetFollowUp { FixedTargetFollowUp(holdAtTarget: setupFlag("auto.holdAtTarget")) }
    mutating func chooseFixedTargetFollowUp(_ choice: FixedTargetFollowUp) {
        edits["auto.holdAtTarget"] = choice.holdAtTarget ? "true" : "false"
    }
}

/// "Once <version> is installed:" choice shown wherever a fixed target is edited.
struct FixedTargetFollowUpPicker: View {
    let version: String
    @Binding var holdAtTarget: Bool
    var body: some View {
        let selection = Binding<FixedTargetFollowUp>(get: { FixedTargetFollowUp(holdAtTarget: holdAtTarget) }, set: { holdAtTarget = $0.holdAtTarget })
        VStack(alignment: .leading, spacing: 6) {
            Text(FixedTargetFollowUp.heading(version: version)).font(.subheadline.weight(.semibold))
            Picker(FixedTargetFollowUp.heading(version: version), selection: selection) {
                ForEach(FixedTargetFollowUp.allCases) { choice in Text(choice.title(version: version)).tag(choice) }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Text(selection.wrappedValue.detail(version: version)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
