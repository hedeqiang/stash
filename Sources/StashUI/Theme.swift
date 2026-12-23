import SwiftUI

/// Shared window chrome. Media, annotations and sampled colors keep their own color spaces.
public enum StashTheme {
    public static func rgb(_ value: Int) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }

    public static func adaptive(_ dark: Int, _ light: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }

    // Keep chrome neutral. Use shape, labels and luminance for state changes.
    public static let canvas = adaptive(0x171717, 0xF6F6F6)
    public static let base = adaptive(0x202020, 0xFFFFFF)
    public static let card = adaptive(0x292929, 0xFAFAFA)
    public static let hover = adaptive(0x323232, 0xEFEFEF)
    public static let line = adaptive(0x393939, 0xE4E4E4)
    public static let text = adaptive(0xF3F3F3, 0x202020)
    public static let muted = adaptive(0xB5B5B5, 0x606060)
    public static let accent = adaptive(0xFAFAFA, 0x171717)
    public static let onAccent = adaptive(0x171717, 0xFFFFFF)
    public static let pressed = adaptive(0xCECECE, 0x414141)
    public static let selected = adaptive(0x3A3A3A, 0xE5E5E5)
    public static let link = text
    public static let warning = text
    public static let danger = accent
    public static let success = text
    public static let overlay = adaptive(0xFFFFFF, 0x000000)

    public static let titleFont = Font.system(size: 20, weight: .semibold)
    public static let headingFont = Font.system(size: 15, weight: .semibold)
    public static let bodyFont = Font.system(size: 13)
    public static let controlFont = Font.system(size: 13, weight: .medium)
    public static let detailFont = Font.system(size: 12)
    public static let metaFont = Font.system(size: 11)
    public static let codeFont = Font.system(size: 12, design: .monospaced)

    public static let buttonHeight: CGFloat = 32
    public static let minimumTarget: CGFloat = 28
    public static let controlRadius: CGFloat = 8
    public static let cardRadius: CGFloat = 12
    public static let panelRadius: CGFloat = 16
    public static let focusWidth: CGFloat = 2
}

public struct StashPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    private let height: CGFloat

    public init(height: CGFloat = StashTheme.buttonHeight) {
        self.height = height
    }

    public func makeBody(configuration: Configuration) -> some View {
        let fill = configuration.isPressed ? StashTheme.pressed : StashTheme.accent
        configuration.label
            .font(StashTheme.controlFont)
            .foregroundStyle(enabled ? StashTheme.onAccent : StashTheme.muted)
            .padding(.horizontal, 14).frame(minHeight: height)
            .background(enabled ? fill : StashTheme.hover,
                        in: RoundedRectangle(cornerRadius: StashTheme.controlRadius))
    }
}

/// Native switch tracks lose their on/off contrast in inactive panels.
/// Keep the entire label clickable and expose a switch to assistive technology.
public struct StashSwitch: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    private let fillsRow: Bool

    public init(fillsRow: Bool = true) {
        self.fillsRow = fillsRow
    }

    public func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                configuration.label.font(StashTheme.bodyFont)
                if fillsRow { Spacer(minLength: 0) }
                Capsule().fill(configuration.isOn ? StashTheme.accent : StashTheme.muted.opacity(0.65))
                    .frame(width: 34, height: 20)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(configuration.isOn ? StashTheme.onAccent : .white)
                            .frame(width: 16, height: 16).padding(2)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isOn)
            }.frame(minHeight: StashTheme.minimumTarget).contentShape(Rectangle())
        }
        .buttonStyle(.plain).opacity(enabled ? 1 : 0.6)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}
