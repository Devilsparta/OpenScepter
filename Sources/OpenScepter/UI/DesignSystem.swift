import Cocoa
import SwiftUI

// MARK: - WhisPrompt Official Light Design Tokens

public enum OSTheme {
    // Window & Surfaces (v0.5 Industrial Open Canvas)
    public static let windowBg = Color(hex: 0xF4F5F7)
    public static let windowNSColor = NSColor(srgbRed: 244/255.0, green: 245/255.0, blue: 247/255.0, alpha: 1.0)
    public static let canvasBg = Color.white
    public static let cardSubtleBg = Color(hex: 0xFAFAFA)
    public static let cardBorder = Color(hex: 0xEFEFEF)
    public static let warmHintBg = Color(hex: 0xFFFBF8)
    public static let sidebarActivePill = Color(hex: 0x1A1A1D)
    public static let swatchDockBg = Color(hex: 0xE6E8EC)
    public static let leaderLineGray = Color(hex: 0xB8BEC7)
    public static let keycapBorder = Color(hex: 0xDFE2E7)

    // Ink / Typography
    public static let inkPrimary = Color(hex: 0x18181B)
    public static let inkNavInactive = Color(hex: 0x27272A)
    public static let inkSecondary = Color(hex: 0x6B6B6B)
    public static let inkMuted = Color(hex: 0xA0A0A0)
    public static let hudPlaceholder = Color(hex: 0x8A8A8A)

    // Brand Warm Cyber Orange
    public static let brandOrange = Color(hex: 0xF36D1C)
    public static let brandOrangeDeep = Color(hex: 0xD94F04)
    public static let brandOrangeSoftBg = Color(hex: 0xFFF7F0)
    public static let coralButtonBg = Color(hex: 0xFFF5F3)
    public static let coralButtonBorder = Color(hex: 0xFFD7D2)

    // Online / Ready Green
    public static let statusGreenBg = Color(hex: 0xF1FAF3)
    public static let statusGreenText = Color(hex: 0x3D9B4F)
    public static let statusGreenBorder = Color(hex: 0xBDE5C5)

    // Tri-color Mouthpiece Aura (#3975FF -> #C893F1 -> #FF9B4F)
    public static let auraBlue = Color(hex: 0x3975FF)
    public static let auraPurple = Color(hex: 0xC893F1)
    public static let auraOrange = Color(hex: 0xFF9B4F)

    public static let mouthpieceGradient = LinearGradient(
        colors: [auraBlue, auraPurple, auraOrange],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static let cardCornerRadius: CGFloat = 20
    public static let canvasCornerRadius: CGFloat = 34
}

public extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

// MARK: - Porcelain Card Container

public struct PorcelainCard<Content: View>: View {
    public let background: Color
    public let borderColor: Color
    public let padding: CGFloat
    public let content: () -> Content

    public init(
        background: Color = OSTheme.canvasBg,
        borderColor: Color = OSTheme.cardBorder,
        padding: CGFloat = 18,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.background = background
        self.borderColor = borderColor
        self.padding = padding
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(padding)
        .background(
            RoundedRectangle(cornerRadius: OSTheme.cardCornerRadius, style: .continuous)
                .fill(background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: OSTheme.cardCornerRadius, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        )
    }
}

// MARK: - Pure SwiftUI Pixel Robot Mascot

public struct PixelRobotMascotView: View {
    public enum Style {
        case hero       // Home stage (~74pt with floating bob + ground shadow + natural blink)
        case sidebar    // Brand icon (~28pt static crisp)
        case hud        // HUD avatar (~28pt inside 32pt aura)
    }

    public let style: Style
    public let animated: Bool

    @State private var isBlinking = false
    @State private var floatOffset: CGFloat = 0

    public init(style: Style = .hero, animated: Bool = true) {
        self.style = style
        self.animated = animated
    }

    private var bodySize: CGFloat {
        switch style {
        case .hero: return 74
        case .sidebar: return 28
        case .hud: return 26
        }
    }

    public var body: some View {
        VStack(spacing: style == .hero ? 10 : 0) {
            robotBody
                .offset(y: style == .hero ? floatOffset : 0)

            if style == .hero {
                Ellipse()
                    .fill(
                        RadialGradient(
                            colors: [OSTheme.brandOrange.opacity(0.24), Color.black.opacity(0.06), Color.clear],
                            center: .center,
                            startRadius: 2,
                            endRadius: 34
                        )
                    )
                    .frame(width: 58 - abs(floatOffset) * 1.4, height: 10)
            }
        }
        .onAppear {
            guard animated else { return }
            if style == .hero {
                withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                    floatOffset = -5.5
                }
            }
        }
        .task {
            guard animated else { return }
            while !Task.isCancelled {
                let delay = style == .hero ? Double.random(in: 2.6...4.8) : Double.random(in: 3.4...5.8)
                do {
                    try await Task.sleep(for: .seconds(delay))
                    isBlinking = true
                    try await Task.sleep(for: .milliseconds(130))
                } catch {
                    isBlinking = false
                    return
                }
                isBlinking = false
            }
        }
    }

    private var robotBody: some View {
        let s = bodySize
        let corner = s * 0.28
        let visorW = s * 0.72
        let visorH = s * 0.44
        let visorCorner = s * 0.14
        let eyeW = max(2.5, s * 0.125)
        let eyeH = isBlinking ? max(1.5, s * 0.03) : max(4.0, s * 0.19)
        let eyeSpacing = s * 0.16

        return ZStack {
            // Subtle side ear bumps (only on hero & sidebar for richness)
            if style != .hud {
                RoundedRectangle(cornerRadius: s * 0.08, style: .continuous)
                    .fill(OSTheme.brandOrangeDeep)
                    .frame(width: s * 1.12, height: s * 0.24)
            }

            // Rounded Orange Chassis
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(hex: 0xFF8C32), OSTheme.brandOrange, Color(hex: 0xF0680F)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: s, height: s)
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.32), lineWidth: style == .hero ? 1.5 : 0.8)
                )
                .shadow(
                    color: OSTheme.brandOrange.opacity(style == .hero ? 0.30 : 0.18),
                    radius: style == .hero ? 12 : 4,
                    y: style == .hero ? 6 : 2
                )

            // Top Gloss Specular Accent
            Capsule()
                .fill(Color.white.opacity(0.26))
                .frame(width: s * 0.34, height: max(2, s * 0.055))
                .offset(y: -s * 0.36)

            // Deep Black Rounded Visor
            RoundedRectangle(cornerRadius: visorCorner, style: .continuous)
                .fill(OSTheme.inkPrimary)
                .frame(width: visorW, height: visorH)
                .offset(y: s * 0.02)
                .overlay(
                    // Warm-white pixel eyes
                    HStack(spacing: eyeSpacing) {
                        RoundedRectangle(cornerRadius: max(1, s * 0.035), style: .continuous)
                            .fill(Color(hex: 0xFFFDF8))
                            .frame(width: eyeW, height: eyeH)
                        RoundedRectangle(cornerRadius: max(1, s * 0.035), style: .continuous)
                            .fill(Color(hex: 0xFFFDF8))
                            .frame(width: eyeW, height: eyeH)
                    }
                    .offset(y: s * 0.02)
                    .animation(.easeInOut(duration: 0.09), value: isBlinking)
                )
        }
        .frame(width: style == .hud ? s : s * 1.14, height: s)
    }
}

// MARK: - Animated Tri-Color Mouthpiece Aura Ring

public struct TriColorAuraRing: View {
    public let size: CGFloat
    public let lineWidth: CGFloat

    @State private var rotation: Double = 0
    @State private var pulseScale: CGFloat = 1.0

    public init(size: CGFloat = 34, lineWidth: CGFloat = 2.4) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Circle()
            .strokeBorder(
                AngularGradient(
                    gradient: Gradient(colors: [
                        OSTheme.auraBlue,
                        OSTheme.auraPurple,
                        OSTheme.auraOrange,
                        OSTheme.auraBlue
                    ]),
                    center: .center
                ),
                lineWidth: lineWidth
            )
            .frame(width: size, height: size)
            .rotationEffect(.degrees(rotation))
            .scaleEffect(pulseScale)
            .shadow(color: OSTheme.auraPurple.opacity(0.35), radius: 5, y: 0)
            .onAppear {
                withAnimation(.linear(duration: 2.4).repeatForever(autoreverses: false)) {
                    rotation = 360
                }
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                    pulseScale = 1.06
                }
            }
    }
}

// MARK: - Revealable Secret Input Field (with Eye Toggle)

public struct RevealableSecretField: View {
    public let placeholder: String
    @Binding public var text: String
    @State private var isRevealed = false

    public init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        self._text = text
    }

    public var body: some View {
        HStack(spacing: 8) {
            Group {
                if isRevealed {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 13, design: .monospaced))
            .foregroundStyle(OSTheme.inkPrimary)

            Button {
                isRevealed.toggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(OSTheme.inkSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isRevealed ? "隐藏密钥" : "显示明文")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(OSTheme.cardSubtleBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(hex: 0xE5E7EB), lineWidth: 1)
        )
    }
}

// MARK: - Light Porcelain Input Field

public struct PorcelainTextField: View {
    public let placeholder: String
    @Binding public var text: String
    public var isMonospaced: Bool

    public init(_ placeholder: String, text: Binding<String>, isMonospaced: Bool = false) {
        self.placeholder = placeholder
        self._text = text
        self.isMonospaced = isMonospaced
    }

    public var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(isMonospaced ? .system(size: 13, design: .monospaced) : .system(size: 13))
            .foregroundStyle(OSTheme.inkPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(OSTheme.cardSubtleBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(hex: 0xE5E7EB), lineWidth: 1)
            )
    }
}

// MARK: - Brand Button Styles

public struct CoralPillButtonStyle: ButtonStyle {
    public var isSuccess: Bool = false

    public init(isSuccess: Bool = false) {
        self.isSuccess = isSuccess
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(isSuccess ? OSTheme.statusGreenText : OSTheme.brandOrangeDeep)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Capsule(style: .continuous)
                    .fill(isSuccess ? OSTheme.statusGreenBg : OSTheme.coralButtonBg)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(isSuccess ? OSTheme.statusGreenBorder : OSTheme.coralButtonBorder, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

public struct BrandOrangePillButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 15)
            .padding(.vertical, 7)
            .background(
                Capsule(style: .continuous)
                    .fill(OSTheme.brandOrange.opacity(configuration.isPressed ? 0.85 : 1.0))
            )
            .shadow(color: OSTheme.brandOrange.opacity(0.22), radius: 8, y: 3)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - 3D Tactile White Keycap Badge & Industrial Micro-Controls

public struct KeycapBadge: View {
    public let text: String
    public var dimmed: Bool

    public init(_ text: String, dimmed: Bool = false) {
        self.text = text
        self.dimmed = dimmed
    }

    public var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium, design: .rounded))
            .foregroundStyle(dimmed ? OSTheme.inkMuted : OSTheme.inkPrimary)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(dimmed ? Color(hex: 0xF7F8FA) : Color.white)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(OSTheme.keycapBorder, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(dimmed ? 0.02 : 0.08), radius: 0.6, x: 0, y: 1.2)
    }
}

public struct GestureDotPrefix: View {
    public enum Kind {
        case single
        case double
        case long
    }

    public let kind: Kind

    public init(_ kind: Kind) {
        self.kind = kind
    }

    public var body: some View {
        HStack(spacing: 2.5) {
            switch kind {
            case .single:
                Circle().fill(OSTheme.inkSecondary.opacity(0.65)).frame(width: 4, height: 4)
            case .double:
                Circle().fill(OSTheme.inkSecondary.opacity(0.65)).frame(width: 4, height: 4)
                Circle().fill(OSTheme.inkSecondary.opacity(0.65)).frame(width: 4, height: 4)
            case .long:
                Circle().fill(OSTheme.inkSecondary.opacity(0.65)).frame(width: 4, height: 4)
                Capsule().fill(OSTheme.inkSecondary.opacity(0.65)).frame(width: 10, height: 3.5)
            }
        }
        .frame(minWidth: 14, alignment: .leading)
    }
}

/// Official-style pure black capsule switch (`开 ●` / `● 关`) used on the Touchpad annotation.
public struct BlackCapsuleSwitch: View {
    @Binding public var isOn: Bool
    public var onChanged: ((Bool) -> Void)?

    public init(isOn: Binding<Bool>, onChanged: ((Bool) -> Void)? = nil) {
        self._isOn = isOn
        self.onChanged = onChanged
    }

    public var body: some View {
        Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                isOn.toggle()
            }
            onChanged?(isOn)
        } label: {
            ZStack {
                Capsule(style: .continuous)
                    .fill(isOn ? OSTheme.sidebarActivePill : Color(hex: 0xD4D7DD))
                    .frame(width: 46, height: 22)

                HStack(spacing: 0) {
                    if isOn {
                        Text("开")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.leading, 8)
                        Spacer(minLength: 2)
                        Circle()
                            .fill(Color.white)
                            .frame(width: 16, height: 16)
                            .padding(.trailing, 3)
                    } else {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 16, height: 16)
                            .padding(.leading, 3)
                        Spacer(minLength: 2)
                        Text("关")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(OSTheme.inkSecondary)
                            .padding(.trailing, 8)
                    }
                }
                .frame(width: 46, height: 22)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Section Title Header

public struct PageHeaderView: View {
    public let title: String
    public let subtitle: String

    public init(title: String, subtitle: String) {
        self.title = title
        self.subtitle = subtitle
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(OSTheme.inkPrimary)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(OSTheme.inkSecondary)
        }
    }
}
