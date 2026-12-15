// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: DesignSystem.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// DesignSystem.swift — Shared visual building blocks for every PUSH prompt:
// glass panel, header, icon tiles, chips, postpone meter, countdown ring,
// progress, step list, buttons and installed-app icons.
//
// Visual only. Nothing here reads policy, writes files or decides an exit code.
// Deployment target: macOS 14 (see PUSH.xcodeproj). Every API below exists on
// macOS 13 or earlier.

import SwiftUI
import AppKit

// MARK: - Metrics

enum PushMetrics {
    static let panelWidth:   CGFloat = 440
    static let panelRadius:  CGFloat = 22
    static let padding:      CGFloat = 24
    static let spacing:      CGFloat = 18
    static let tileSize:     CGFloat = 56
    static let chipHeight:   CGFloat = 26
    static let buttonHeight: CGFloat = 44
    static let buttonRadius: CGFloat = 12
    static let toastWidth:   CGFloat = 380
    static let toastIcon:    CGFloat = 38
}

// MARK: - Palette

extension Color {
    /// 0xRRGGBB literal. Distinct from the config's `Color(hex:)` string parser.
    init(pushRGB value: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red:   Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue:  Double(value & 0xFF) / 255,
                  opacity: opacity)
    }
}

enum PushPalette {
    /// Approved primary. White text on it is about 5.6:1.
    static let primaryBlue  = Color(pushRGB: 0x0A5FD8)
    /// Destructive / forced action. White text on it is about 5.9:1.
    static let destructive  = Color(pushRGB: 0xC4281C)
    /// Secondary text. Built on `.primary` so it follows the SwiftUI colour
    /// scheme (including the forced-dark immersive panels). About 6:1 on a
    /// light panel and 7:1 on a dark panel; macOS secondaryLabelColor is lower.
    static let secondaryText = Color.primary.opacity(0.72)

    static func hairline(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.10)
    }
    static func well(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.045)
    }
    /// Label colour that keeps 4.5:1 on an arbitrary admin accent colour.
    static func label(on color: Color) -> Color {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return .white }
        func lin(_ c: CGFloat) -> CGFloat { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let l = 0.2126 * lin(rgb.redComponent) + 0.7152 * lin(rgb.greenComponent) + 0.0722 * lin(rgb.blueComponent)
        // Contrast with white is (1.05)/(l+0.05); with black (l+0.05)/0.05.
        return (1.05 / (l + 0.05)) >= ((l + 0.05) / 0.05) ? .white : .black
    }
}

/// Semantic tones for tiles and chips.
enum PushTone {
    case blue, amber, red, green, slate, violet

    /// Top → bottom gradient for icon tiles. Bottom stops keep a white symbol
    /// above 3:1 (non-text contrast).
    var gradient: [Color] {
        switch self {
        case .blue:   return [Color(pushRGB: 0x4A9BFF), Color(pushRGB: 0x0A5FD8)]
        case .amber:  return [Color(pushRGB: 0xF4A63A), Color(pushRGB: 0xB86200)]
        case .red:    return [Color(pushRGB: 0xFF6B60), Color(pushRGB: 0xC4281C)]
        case .green:  return [Color(pushRGB: 0x4CD472), Color(pushRGB: 0x1E8A3C)]
        case .slate:  return [Color(pushRGB: 0x95A0B2), Color(pushRGB: 0x4B5568)]
        case .violet: return [Color(pushRGB: 0xB18CFF), Color(pushRGB: 0x6A3FD4)]
        }
    }
    var solid: Color { gradient[1] }

    /// Chip text. Each light value is >= 4.5:1 on its own tinted chip over a
    /// white panel; each dark value is >= 4.5:1 over a dark panel.
    func chipText(_ scheme: ColorScheme) -> Color {
        switch (self, scheme == .dark) {
        case (.blue, false):   return Color(pushRGB: 0x0A4FB0)
        case (.blue, true):    return Color(pushRGB: 0x9CC4FF)
        case (.amber, false):  return Color(pushRGB: 0x7F4300)
        case (.amber, true):   return Color(pushRGB: 0xFFC872)
        case (.red, false):    return Color(pushRGB: 0xA8231A)
        case (.red, true):     return Color(pushRGB: 0xFF9A90)
        case (.green, false):  return Color(pushRGB: 0x17652F)
        case (.green, true):   return Color(pushRGB: 0x7FE39A)
        case (.slate, false):  return Color(pushRGB: 0x3B4454)
        case (.slate, true):   return Color(pushRGB: 0xC9D0DC)
        case (.violet, false): return Color(pushRGB: 0x5A2DBF)
        case (.violet, true):  return Color(pushRGB: 0xC9B0FF)
        }
    }
    func chipFill(_ scheme: ColorScheme) -> Color {
        solid.opacity(scheme == .dark ? 0.26 : 0.13)
    }
}

// MARK: - Brand helpers

enum PushBrand {
    static let defaultEyebrow = "Your IT Team"
    private static let defaultAppName = "Software Update Required"

    /// Header eyebrow: the configured organisation name, or "Your IT Team".
    static func eyebrow(_ config: UIConfig) -> String {
        let org = config.ui.orgName.trimmingCharacters(in: .whitespacesAndNewlines)
        return org.isEmpty ? defaultEyebrow : org
    }
    /// The configured `ui.appName`, used as the panel's VoiceOver name and the
    /// toast's "app" line. Falls back to "PUSH".
    static func appName(_ config: UIConfig) -> String {
        let name = config.ui.appName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == defaultAppName ? "PUSH" : name
    }
    /// The configured logo or SF Symbol is shown beside the eyebrow.
    static func hasCustomMark(_ config: UIConfig) -> Bool {
        !config.ui.logoPath.isEmpty || !config.ui.sfSymbolName.isEmpty
    }
}

extension UIConfig {
    /// Primary action colour. The stock accent (#0A84FF) has only ~3.6:1 with
    /// white text, so it maps to the approved #0A5FD8. Any other
    /// `ui.accentColorHex` set by IT is used as-is (label colour adapts).
    var pushPrimary: Color {
        let hex = ui.accentColorHex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if hex.isEmpty || hex == "#0A84FF" || hex == "0A84FF" { return PushPalette.primaryBlue }
        return Color(hex: ui.accentColorHex) ?? PushPalette.primaryBlue
    }
    /// "About 15–20 min" style estimate, matching the existing copy.
    var pushDurationChip: String { isMajor ? "About 30–45 min" : "About 15–20 min" }
}

// MARK: - Secondary text modifier

extension View {
    func pushSecondary() -> some View { foregroundStyle(PushPalette.secondaryText) }
    /// Multi-line text that wraps inside fixed-width panels and measures correctly
    /// when the native window fits its height to the content.
    func pushWrap() -> some View { fixedSize(horizontal: false, vertical: true) }
}

// MARK: - Panel background (glass or solid)

/// How the panel surface is drawn. Mirrors the existing `ui.popupBackgroundStyle`
/// ("solid" | "frosted") and `ui.popupOpacityPercent` settings.
struct PanelSurface {
    var frosted: Bool
    var tintOpacity: Double
    var withinWindow: Bool

    init(frosted: Bool, tintOpacity: Double = 0.85, withinWindow: Bool = false) {
        self.frosted = frosted; self.tintOpacity = tintOpacity; self.withinWindow = withinWindow
    }
    init(config: UIConfig, preview: Bool) {
        self.init(frosted: config.ui.popupBackgroundStyle == "frosted",
                  tintOpacity: popupBackgroundOpacity(config.ui.popupOpacityPercent),
                  withinWindow: preview)
    }
    static let material = PanelSurface(frosted: true, tintOpacity: 0.62, withinWindow: true)
}

private final class PushGlassView: NSVisualEffectView {
    // Never intercept clicks meant for SwiftUI controls above it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct PushGlass: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let withinWindow: Bool
    let dark: Bool
    func makeNSView(context: Context) -> NSVisualEffectView { PushGlassView() }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = withinWindow ? .withinWindow : .behindWindow
        view.state = .active
        view.appearance = dark ? NSAppearance(named: .darkAqua) : nil
    }
}

struct PanelBackground: View {
    let surface: PanelSurface
    var immersive = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var tint: Color {
        if immersive { return Color(white: 0.07) }
        return scheme == .dark ? Color(white: 0.13) : Color.white
    }
    var body: some View {
        Group {
            if surface.frosted && !reduceTransparency {
                ZStack {
                    PushGlass(material: immersive ? .hudWindow : .popover,
                              withinWindow: surface.withinWindow,
                              dark: immersive || scheme == .dark)
                    tint.opacity(immersive ? max(0.72, surface.tintOpacity) : surface.tintOpacity)
                }
            } else if immersive {
                Color(white: 0.09)
            } else {
                Color(nsColor: .windowBackgroundColor)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Panel

private struct ForceDarkScheme: ViewModifier {
    let on: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if on { content.environment(\.colorScheme, .dark) } else { content }
    }
}

/// Floating glass panel: 22pt corners, hairline border, 24pt padding, 18pt
/// spacing. The window's own (large, soft) shadow is used, because the native
/// popup window is sized exactly to this panel and would clip a SwiftUI shadow.
struct PushPanel<Content: View>: View {
    let width: CGFloat
    let surface: PanelSurface
    var immersive: Bool
    var showTrafficLights: Bool
    var accessibilityName: String?
    let content: Content

    init(width: CGFloat = PushMetrics.panelWidth,
         surface: PanelSurface,
         immersive: Bool = false,
         showTrafficLights: Bool = false,
         accessibilityName: String? = nil,
         @ViewBuilder content: () -> Content) {
        self.width = width; self.surface = surface; self.immersive = immersive
        self.showTrafficLights = showTrafficLights; self.accessibilityName = accessibilityName
        self.content = content()
    }

    var body: some View {
        PanelBody(width: width, surface: surface, immersive: immersive,
                  showTrafficLights: showTrafficLights, accessibilityName: accessibilityName) { content }
            .modifier(ForceDarkScheme(on: immersive))
    }
}

private struct PanelBody<Content: View>: View {
    let width: CGFloat
    let surface: PanelSurface
    let immersive: Bool
    let showTrafficLights: Bool
    let accessibilityName: String?
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PushMetrics.panelRadius, style: .continuous)
        VStack(alignment: .leading, spacing: PushMetrics.spacing) { content() }
            .padding(PushMetrics.padding)
            .padding(.top, showTrafficLights ? 14 : 0)
            .frame(width: width, alignment: .leading)
            .foregroundStyle(Color.primary)
            .background(PanelBackground(surface: surface, immersive: immersive))
            .clipShape(shape)
            .overlay(shape.strokeBorder(PushPalette.hairline(scheme), lineWidth: 1))
            .overlay(alignment: .topLeading) {
                if showTrafficLights {
                    TrafficLights().padding(.leading, 14).padding(.top, 14)
                }
            }
            .pushAccessibilityName(accessibilityName)
    }
}

private struct AccessibilityName: ViewModifier {
    let name: String?
    @ViewBuilder func body(content: Content) -> some View {
        if let name, !name.isEmpty {
            content.accessibilityElement(children: .contain).accessibilityLabel(name)
        } else {
            content.accessibilityElement(children: .contain)
        }
    }
}
extension View {
    /// Groups a panel's children for VoiceOver and names the group (ui.appName).
    func pushAccessibilityName(_ name: String?) -> some View { modifier(AccessibilityName(name: name)) }
}

// MARK: - Icon tile

/// Rounded squircle with a vertical gradient and a white SF Symbol.
struct IconTile: View {
    let symbol: String
    let tone: PushTone
    var size: CGFloat = PushMetrics.tileSize
    /// VoiceOver label. Nil hides a purely decorative tile.
    var label: String? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: tone.gradient, startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(Color.white)
                .shadow(color: Color.black.opacity(0.18), radius: 1, y: 1)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(label == nil)
        .accessibilityLabel(label ?? "")
    }
}

// MARK: - Header

/// 56pt tile + small eyebrow ("Your IT Team" or org name) + 20pt semibold title.
struct PanelHeader<Tile: View>: View {
    let eyebrow: String
    let title: String
    let brand: UIConfig?
    let tile: Tile

    init(eyebrow: String, title: String, brand: UIConfig? = nil, @ViewBuilder tile: () -> Tile) {
        self.eyebrow = eyebrow; self.title = title; self.brand = brand; self.tile = tile()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            tile
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let brand, PushBrand.hasCustomMark(brand) {
                        AppIconView(config: brand, size: 16).accessibilityHidden(true)
                    }
                    Text(eyebrow)
                        .font(.system(size: 12, weight: .medium))
                        .pushSecondary()
                        .lineLimit(1)
                }
                Text(title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .pushWrap()
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
        }
    }
}

extension PanelHeader where Tile == IconTile {
    init(config: UIConfig, title: String, symbol: String, tone: PushTone, iconLabel: String? = nil) {
        self.init(eyebrow: PushBrand.eyebrow(config), title: title, brand: config) {
            IconTile(symbol: symbol, tone: tone, label: iconLabel)
        }
    }
}

// MARK: - Chips

struct Chip: View {
    let text: String
    var symbol: String? = nil
    var tone: PushTone? = nil
    @Environment(\.colorScheme) private var scheme

    private var fg: Color { tone?.chipText(scheme) ?? PushPalette.secondaryText }
    private var bg: Color { tone?.chipFill(scheme) ?? PushPalette.well(scheme) }

    var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).accessibilityHidden(true)
            }
            Text(text).font(.system(size: 12, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 10)
        .frame(height: PushMetrics.chipHeight)
        .background(Capsule().fill(bg))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A wrapping single-line status message in a tone colour (errors, warnings).
struct NoticeLine: View {
    let text: String
    var symbol: String? = nil
    var tone: PushTone = .red
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(text).pushWrap()
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(tone.chipText(scheme))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A row of chips that falls back to two lines when the panel is too narrow.
struct ChipRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content() }
            VStack(alignment: .leading, spacing: 6) { content() }
        }
    }
}

// MARK: - Callout (tinted note box)

struct Callout<Content: View>: View {
    var tone: PushTone? = nil
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content() }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tone?.chipFill(scheme).opacity(0.7) ?? PushPalette.well(scheme)))
    }
}

// MARK: - Postpone meter

/// "Due Fri, Dec 18 · 5:00 PM" + "3 of 5 postpones left" + segmented bar.
struct PostponeMeter: View {
    let deadline: Date?
    let left: Int
    /// Total allowed. Nil when unknown: the count is shown without a bar.
    let total: Int?
    @State private var now = Date()
    @Environment(\.colorScheme) private var scheme
    private let minuteTick = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    static func dueText(_ date: Date, now: Date = Date()) -> String {
        if date <= now { return "Deadline passed" }
        let day = date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let time = date.formatted(date: .omitted, time: .shortened)
        return "Due \(day) · \(time)"
    }

    private var tone: PushTone { left <= 0 ? .red : left == 1 ? .amber : .blue }
    private var countText: String {
        if let total, total > 0 { return "\(max(0, left)) of \(total) postpone\(total == 1 ? "" : "s") left" }
        return "\(max(0, left)) postpone\(left == 1 ? "" : "s") left"
    }
    private var segments: Int { min(12, max(0, total ?? 0)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let deadline {
                    Label(Self.dueText(deadline, now: now), systemImage: "calendar")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(deadline <= now ? PushTone.red.chipText(scheme) : Color.primary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(countText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(left <= 1 ? tone.chipText(scheme) : PushPalette.secondaryText)
                    .lineLimit(1)
            }
            if segments > 0 {
                HStack(spacing: 4) {
                    ForEach(0..<segments, id: \.self) { index in
                        Capsule()
                            .fill(index < left ? tone.solid : PushPalette.hairline(scheme))
                            .frame(height: 6)
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(PushPalette.well(scheme)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([deadline.map { Self.dueText($0, now: now) }, countText].compactMap { $0 }.joined(separator: ", "))
        .onReceive(minuteTick) { now = $0 }
    }
}

// MARK: - Countdown ring

struct CountdownRing: View {
    let remaining: Int
    let total: Int
    var tone: PushTone = .red
    var size: CGFloat = 96
    var lineWidth: CGFloat = 8
    var caption: String? = nil
    @Environment(\.colorScheme) private var scheme

    static func clock(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
    private var fraction: Double { total > 0 ? min(1, max(0, Double(remaining) / Double(total))) : 0 }

    var body: some View {
        ZStack {
            Circle().stroke(PushPalette.hairline(scheme), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(tone.solid, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: fraction)
            VStack(spacing: 0) {
                Text(Self.clock(remaining))
                    .font(.system(size: size * 0.24, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(Color.primary)
                if let caption {
                    Text(caption).font(.system(size: 11, weight: .medium)).pushSecondary()
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Time remaining")
        .accessibilityValue("\(max(0, remaining) / 60) minutes \(max(0, remaining) % 60) seconds")
    }
}

// MARK: - Progress bar and steps

struct PushProgressBar: View {
    let value: Double
    var tint: Color = PushPalette.primaryBlue
    var height: CGFloat = 8
    var animationDuration: Double = 1.5
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(PushPalette.hairline(scheme))
                Capsule().fill(tint)
                    .frame(width: geo.size.width * min(1, max(0, value)))
                    .animation(.linear(duration: animationDuration), value: value)
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(min(1, max(0, value)) * 100)) percent")
    }
}

enum StepState { case done, now, todo }

/// Done / now / todo steps. `.update(stage:)` gives Download → Prepare → Restart.
struct StepList: View {
    struct Step: Identifiable { var id: String { title }; let title: String; let state: StepState }
    let steps: [Step]
    var axis: Axis = .vertical
    var tint: Color = PushPalette.primaryBlue

    static func update(stage: Int, axis: Axis = .vertical, tint: Color = PushPalette.primaryBlue) -> StepList {
        let titles = ["Download", "Prepare", "Restart"]
        return StepList(steps: titles.enumerated().map { index, title in
            Step(title: title, state: index < stage ? .done : index == stage ? .now : .todo)
        }, axis: axis, tint: tint)
    }

    @ViewBuilder private func row(_ step: Step) -> some View {
        HStack(spacing: 8) {
            Group {
                switch step.state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(PushTone.green.solid)
                case .now:  Image(systemName: "circle.inset.filled").foregroundStyle(tint)
                case .todo: Image(systemName: "circle").foregroundStyle(PushPalette.secondaryText)
                }
            }
            .font(.system(size: 14, weight: .semibold))
            .accessibilityHidden(true)
            Text(step.title)
                .font(.system(size: 13, weight: step.state == .now ? .semibold : .regular))
                .foregroundStyle(step.state == .todo ? PushPalette.secondaryText : Color.primary)
                .lineLimit(1)
        }
        .fixedSize()   // a step name never wraps mid-word; the connector lines shrink instead
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(step.title), \(step.state == .done ? "done" : step.state == .now ? "in progress" : "not started")")
    }

    var body: some View {
        Group {
            if axis == .vertical {
                VStack(alignment: .leading, spacing: 10) { ForEach(steps) { row($0) } }
            } else {
                HStack(spacing: 10) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                        row(step)
                        if index < steps.count - 1 {
                            Rectangle().fill(Color.primary.opacity(0.14)).frame(minWidth: 8, maxWidth: .infinity).frame(height: 1)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Buttons (44pt, 12pt radius)

enum PushButtonKind { case primary(Color), secondary, destructive }

private struct PushButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: PushButtonKind
    let fullWidth: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.pushButtonsFill) private var fillsRow

    private var isSecondary: Bool {
        if case .secondary = kind { return true }
        return false
    }

    private var fill: Color {
        switch kind {
        case .primary(let color): return color
        case .destructive:        return PushPalette.destructive
        case .secondary:          return scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.06)
        }
    }
    private var label: Color {
        switch kind {
        case .primary(let color): return PushPalette.label(on: color)
        case .destructive:        return .white
        case .secondary:          return .primary
        }
    }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PushMetrics.buttonRadius, style: .continuous)
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .foregroundStyle(label)
            .padding(.vertical, 6)
            .padding(.horizontal, 18)
            .frame(maxWidth: (fullWidth || fillsRow) ? .infinity : nil)
            .frame(minWidth: 88, minHeight: PushMetrics.buttonHeight)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(PushPalette.hairline(scheme), lineWidth: isSecondary ? 1 : 0))
            .overlay(shape.fill(Color.black.opacity(configuration.isPressed ? 0.14 : 0)))
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(shape)
            .animation(.easeInOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var color: Color = PushPalette.primaryBlue
    var fullWidth = false
    func makeBody(configuration: Configuration) -> some View {
        PushButtonBody(configuration: configuration, kind: .primary(color), fullWidth: fullWidth)
    }
}
struct SecondaryButtonStyle: ButtonStyle {
    var fullWidth = false
    func makeBody(configuration: Configuration) -> some View {
        PushButtonBody(configuration: configuration, kind: .secondary, fullWidth: fullWidth)
    }
}
struct DestructiveButtonStyle: ButtonStyle {
    var fullWidth = false
    func makeBody(configuration: Configuration) -> some View {
        PushButtonBody(configuration: configuration, kind: .destructive, fullWidth: fullWidth)
    }
}

/// Secondary actions on the left, primary on the right; stacks vertically
/// (primary first) when the labels do not fit on one line.
struct ButtonBar<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { leading(); Spacer(minLength: 0); trailing() }
            // Too wide for one line: the primary action spans the panel, and the
            // secondary actions share the row under it in equal widths.
            VStack(spacing: 8) {
                trailing()
                HStack(spacing: 8) { leading() }
            }
            .environment(\.pushButtonsFill, true)
        }
    }
}

private struct PushButtonsFillKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Set by ButtonBar's stacked layout so each button stretches to share its row.
    var pushButtonsFill: Bool {
        get { self[PushButtonsFillKey.self] }
        set { self[PushButtonsFillKey.self] = newValue }
    }
}

/// Small circular close control with a 44pt hit area.
struct PanelCloseButton: View {
    let label: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(PushPalette.secondaryText)
                .frame(width: 26, height: 26)
                .background(Circle().fill(PushPalette.well(scheme)))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

// MARK: - Choice tiles (radio group)

struct ChoiceTile: View {
    let title: String
    let detail: String
    let selected: Bool
    var tint: Color = PushPalette.primaryBlue
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? tint : PushPalette.secondaryText)
                        .accessibilityHidden(true)
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(2).pushWrap()
                }
                Text(detail).font(.system(size: 11)).pushSecondary().lineLimit(2).pushWrap()
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? tint.opacity(scheme == .dark ? 0.24 : 0.10) : PushPalette.well(scheme)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? tint : PushPalette.hairline(scheme), lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
    }
}

// MARK: - Installed application icons

/// Looks an app up on this Mac and returns its own icon. No third-party
/// artwork is bundled in PUSH.
enum InstalledAppIconLoader {
    static func path(bundleID: String?, fileName: String?) -> String? {
        if let id = bundleID, !id.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return url.path
        }
        if let file = fileName, !file.isEmpty, !file.contains("/"), file.hasSuffix(".app") {
            for folder in ["/Applications", (NSHomeDirectory() as NSString).appendingPathComponent("Applications")] {
                let candidate = (folder as NSString).appendingPathComponent(file)
                if FileManager.default.fileExists(atPath: candidate) { return candidate }
            }
        }
        return nil
    }
    static func icon(bundleID: String?, fileName: String?) -> NSImage? {
        guard let path = path(bundleID: bundleID, fileName: fileName) else { return nil }
        return NSWorkspace.shared.icon(forFile: path)
    }
    static func icon(for notice: AppUpdateNotice) -> NSImage? {
        // Older built-in apps have a known bundle ID; any other catalog app is
        // found by its display name in /Applications (names never contain "/").
        let app = ApprovedApp.catalog.first { $0.id == notice.id }
        return icon(bundleID: notice.bundleID ?? app?.bundleID, fileName: app?.filename ?? (notice.name + ".app"))
    }
}

/// An app's own icon with an optional PUSH badge (blue up-arrow) or failure
/// badge (red x) at bottom-right. Falls back to a neutral generic tile.
struct InstalledAppIcon: View {
    enum Badge { case plain, push, failed }
    let name: String
    var size: CGFloat = 40
    var badge: Badge = .push
    @State private var image: NSImage?

    init(name: String, image: NSImage?, size: CGFloat = 40, badge: Badge = .push) {
        self.name = name; self.size = size; self.badge = badge
        _image = State(initialValue: image)
    }
    init(notice: AppUpdateNotice, size: CGFloat = 40, badge: Badge = .push) {
        self.init(name: notice.name, image: InstalledAppIconLoader.icon(for: notice), size: size, badge: badge)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                } else {
                    GenericAppTile(size: size)
                }
            }
            .frame(width: size, height: size)
            if badge != .plain {
                let d = max(14, size * 0.4)
                ZStack {
                    Circle().fill(badge == .failed ? PushPalette.destructive : PushPalette.primaryBlue)
                    Image(systemName: badge == .failed ? "xmark" : "arrow.up")
                        .font(.system(size: d * 0.5, weight: .bold))
                        .foregroundStyle(Color.white)
                }
                .frame(width: d, height: d)
                .overlay(Circle().strokeBorder(Color.white, lineWidth: max(1.5, d * 0.1)))
                .offset(x: d * 0.18, y: d * 0.18)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badge == .failed ? "\(name), update failed" : name)
    }
}

struct GenericAppTile: View {
    var size: CGFloat
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [Color(pushRGB: 0xB9C0CC), Color(pushRGB: 0x6E7787)],
                                      startPoint: .top, endPoint: .bottom))
            Image(systemName: "app.fill")
                .font(.system(size: size * 0.42, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.9))
        }
        .frame(width: size, height: size)
    }
}

/// Status of one approved app in the update list.
enum AppRowStatus: Equatable {
    case available
    case updating(Double)
    case waiting
    case done
    case failed
}

/// 40pt icon, name, "old → new", and either an optional checkbox (available),
/// a progress state (Done / % bar / Waiting) or a failure chip.
struct AppUpdateRow: View {
    let app: AppUpdateNotice
    var status: AppRowStatus = .available
    var isSelected: Binding<Bool>? = nil
    var tint: Color = PushPalette.primaryBlue
    @Environment(\.colorScheme) private var scheme

    private var deadlineChip: Chip? {
        guard let deadline = ISO8601DateFormatter().date(from: app.deadline) else { return nil }
        return deadline < Date()
            ? Chip(text: "Update overdue", tone: .amber)
            : Chip(text: "Due " + deadline.formatted(date: .abbreviated, time: .omitted))
    }

    var body: some View {
        HStack(spacing: 12) {
            InstalledAppIcon(notice: app, size: 40, badge: status == .failed ? .failed : .push)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text("\(app.installed) → \(app.target)")
                    .font(.system(size: 12, design: .monospaced)).pushSecondary().lineLimit(1)
                    .accessibilityLabel("Version \(app.installed) to \(app.target)")
                if status == .failed {
                    Chip(text: "Still on \(app.installed)", symbol: "exclamationmark.triangle.fill", tone: .amber)
                } else if status == .available && app.isOpen {
                    Chip(text: AppUpdateWording.openLabel, symbol: "macwindow", tone: .amber)
                } else if status == .available, let deadlineChip {
                    deadlineChip
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(PushPalette.well(scheme)))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var trailing: some View {
        switch status {
        case .available:
            if let isSelected {
                Toggle("Update \(app.name)", isOn: isSelected).toggleStyle(.checkbox).labelsHidden()
                    .frame(minWidth: 44, minHeight: 44)
            }
        case .updating(let value):
            VStack(alignment: .trailing, spacing: 4) {
                Text("\(Int(min(1, max(0, value)) * 100))%").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                PushProgressBar(value: value, tint: tint, height: 5, animationDuration: 0.3).frame(width: 72)
            }
        case .waiting:
            Text("Waiting").font(.system(size: 12, weight: .medium)).pushSecondary()
        case .done:
            Label("Done", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(PushTone.green.chipText(scheme))
        case .failed:
            EmptyView()
        }
    }
}

// MARK: - Running apps ("These apps will close")

struct RunningAppInfo: Identifiable {
    let id: pid_t
    let name: String
    let icon: NSImage?
}

enum RunningAppsSnapshot {
    /// Regular (Dock) apps that a restart would quit, excluding PUSH and Finder.
    static func current() -> [RunningAppInfo] {
        let own = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != own
                && $0.bundleIdentifier != "com.apple.finder" && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .map { RunningAppInfo(id: $0.processIdentifier, name: $0.localizedName ?? "App", icon: $0.icon) }
    }
}

/// Stacked icons of the running apps that will quit. Hidden when none.
struct RunningAppsRow: View {
    var title = "These apps will close"
    var maxIcons = 6
    // Read once at creation so the native window measures the final height.
    @State private var apps: [RunningAppInfo] = RunningAppsSnapshot.current()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if !apps.isEmpty {
            HStack(spacing: 12) {
                Text(title).font(.system(size: 13, weight: .medium)).pushSecondary()
                Spacer(minLength: 6)
                HStack(spacing: -8) {
                    ForEach(apps.prefix(maxIcons)) { app in
                        Group {
                            if let icon = app.icon { Image(nsImage: icon).resizable().scaledToFit() }
                            else { GenericAppTile(size: 28) }
                        }
                        .frame(width: 28, height: 28)
                    }
                    if apps.count > maxIcons {
                        Text("+\(apps.count - maxIcons)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.primary)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(PushPalette.well(scheme)))
                            .padding(.leading, 12)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(PushPalette.well(scheme)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title): " + apps.map(\.name).joined(separator: ", "))
        }
    }
}

// MARK: - Toast card

/// Notification-style card used by the corner toasts.
struct ToastCard<Content: View>: View {
    let width: CGFloat
    let cornerRadius: CGFloat
    let surface: PanelSurface
    var accessibilityName: String?
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 14) { content() }
            .padding(16)
            .frame(width: width, alignment: .leading)
            .background(PanelBackground(surface: surface))
            .clipShape(shape)
            .overlay(shape.strokeBorder(PushPalette.hairline(scheme), lineWidth: 1))
            .pushAccessibilityName(accessibilityName)
    }
}

/// "PUSH · now" source line of a toast.
struct ToastSourceLine: View {
    let appName: String
    var body: some View {
        Text("\(appName) · now")
            .font(.system(size: 11, weight: .medium))
            .pushSecondary()
            .lineLimit(1)
    }
}
