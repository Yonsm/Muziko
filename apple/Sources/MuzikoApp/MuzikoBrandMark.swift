import SwiftUI
import MuzikoCore
#if os(macOS)
import AppKit
#endif

/// 网页版同款主题（自动跟随系统暗黑模式 + 5 套精调主题：瓷白 / 流光 / 素笺 / 暗夜 / 暮蓝）
public enum MuzikoWebTheme: String, CaseIterable, Identifiable {
    case auto
    case porcelain
    case glass
    case paper
    case obsidian
    case slate

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return tr("自动", "Auto")
        case .porcelain: return tr("瓷白", "Porcelain")
        case .glass: return tr("流光", "Mist")
        case .paper: return tr("素笺", "Paper")
        case .obsidian: return tr("暗夜", "Obsidian")
        case .slate: return tr("暮蓝", "Slate")
        }
    }

    public var isDark: Bool {
        self == .obsidian || self == .slate
    }

    public var preferredColorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .obsidian, .slate: return .dark
        case .porcelain, .glass, .paper: return .light
        }
    }

    /// 读取系统级深浅色外观（macOS 直接读全局 AppleInterfaceStyle，不受 NSApp.appearance 覆盖影响）。
    public static var currentSystemColorScheme: ColorScheme {
        #if os(macOS)
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" ? .dark : .light
        #else
        return .light
        #endif
    }

    /// macOS 上 SwiftUI `.preferredColorScheme(nil)` 在曾设过 `.dark`/`.light` 后无法切回系统色，
    /// 必须显式传入实时系统 ColorScheme，才能在当前窗口与已打开弹窗内立即生效。
    public func resolvedPreferredColorScheme(system: ColorScheme) -> ColorScheme? {
        #if os(macOS)
        switch self {
        case .auto: return system
        case .obsidian, .slate: return .dark
        case .porcelain, .glass, .paper: return .light
        }
        #else
        return preferredColorScheme
        #endif
    }

    @MainActor
    public func applySystemAppearance() {
        #if os(macOS)
        let target: NSAppearance?
        switch self {
        case .auto: target = nil
        case .obsidian, .slate: target = NSAppearance(named: .darkAqua)
        case .porcelain, .glass, .paper: target = NSAppearance(named: .aqua)
        }
        if let app = NSApp {
            app.appearance = target
            for window in app.windows {
                window.appearance = target
            }
        }
        #endif
    }

    public func resolved(for colorScheme: ColorScheme) -> MuzikoWebTheme {
        if self == .auto {
            return colorScheme == .dark ? .obsidian : .porcelain
        }
        return self
    }

    public var swatchColors: [Color] {
        switch self {
        case .auto: return [Color(red: 0.961, green: 0.961, blue: 0.969), Color(red: 0.094, green: 0.094, blue: 0.114)]
        case .porcelain: return [.white, Color(red: 0.980, green: 0.137, blue: 0.231)]
        case .glass: return [Color(red: 0.761, green: 0.855, blue: 0.988), .white, Color(red: 0.851, green: 0.816, blue: 0.980)]
        case .paper: return [Color(red: 0.945, green: 0.922, blue: 0.878), Color(red: 0.604, green: 0.290, blue: 0.102)]
        case .obsidian: return [Color(red: 0.078, green: 0.078, blue: 0.094), Color(red: 0.980, green: 0.176, blue: 0.282)]
        case .slate: return [Color(red: 0.075, green: 0.106, blue: 0.149), Color(red: 0.357, green: 0.608, blue: 1.0)]
        }
    }
}

/// 网页版 5 套主题完整色板（与 web/index.htm CSS 变量严格对齐）
public struct WebPalette {
    public let theme: MuzikoWebTheme

    public init(theme: MuzikoWebTheme, colorScheme: ColorScheme = .light) {
        self.theme = theme.resolved(for: colorScheme)
    }

    public var bg: Color {
        switch theme {
        case .auto, .porcelain: return Color(red: 0.961, green: 0.961, blue: 0.969) // #f5f5f7
        case .glass:     return Color(red: 0.933, green: 0.949, blue: 0.973) // #eef2f8
        case .paper:     return Color(red: 0.945, green: 0.922, blue: 0.878) // #f1ebe0
        case .obsidian:  return Color(red: 0.039, green: 0.039, blue: 0.047) // #0a0a0c
        case .slate:     return Color(red: 0.043, green: 0.063, blue: 0.094) // #0b1018
        }
    }

    public var card: Color {
        switch theme {
        case .auto, .porcelain: return .white
        case .glass:     return .white
        case .paper:     return Color(red: 0.980, green: 0.965, blue: 0.933) // #faf6ee
        case .obsidian:  return Color(red: 0.082, green: 0.082, blue: 0.098) // #151519
        case .slate:     return Color(red: 0.075, green: 0.106, blue: 0.149) // #131b26
        }
    }

    public var cardHover: Color {
        switch theme {
        case .auto, .porcelain: return Color(red: 0.949, green: 0.953, blue: 0.969) // #f2f3f7
        case .glass:     return Color(red: 0.933, green: 0.949, blue: 0.976) // #eef2f9
        case .paper:     return Color(red: 0.933, green: 0.902, blue: 0.847) // #eee6d8
        case .obsidian:  return Color(red: 0.118, green: 0.118, blue: 0.141) // #1e1e24
        case .slate:     return Color(red: 0.110, green: 0.153, blue: 0.216) // #1c2737
        }
    }

    public var text: Color {
        switch theme {
        case .auto, .porcelain: return Color(red: 0.114, green: 0.114, blue: 0.122) // #1d1d1f
        case .glass:     return Color(red: 0.067, green: 0.094, blue: 0.153) // #111827
        case .paper:     return Color(red: 0.149, green: 0.125, blue: 0.094) // #262018
        case .obsidian:  return Color(red: 0.961, green: 0.961, blue: 0.969) // #f5f5f7
        case .slate:     return Color(red: 0.933, green: 0.957, blue: 0.984) // #eef4fb
        }
    }

    public var text2: Color {
        switch theme {
        case .auto, .porcelain: return Color(red: 0.361, green: 0.373, blue: 0.416) // #5c5f6a
        case .glass:     return Color(red: 0.294, green: 0.333, blue: 0.388) // #4b5563
        case .paper:     return Color(red: 0.416, green: 0.365, blue: 0.310) // #6a5d4f
        case .obsidian:  return Color(red: 0.608, green: 0.608, blue: 0.651) // #9b9ba6
        case .slate:     return Color(red: 0.561, green: 0.631, blue: 0.725) // #8fa1b9
        }
    }

    public var text3: Color {
        switch theme {
        case .auto, .porcelain: return Color(red: 0.424, green: 0.435, blue: 0.475) // #6c6f79
        case .glass:     return Color(red: 0.384, green: 0.427, blue: 0.494) // #626d7e
        case .paper:     return Color(red: 0.471, green: 0.416, blue: 0.357) // #786a5b
        case .obsidian:  return Color(red: 0.600, green: 0.600, blue: 0.647) // #9999a5
        case .slate:     return Color(red: 0.565, green: 0.639, blue: 0.733) // #90a3bb
        }
    }

    public var accent: Color {
        switch theme {
        case .auto, .porcelain: return Color(red: 0.980, green: 0.137, blue: 0.231) // #fa233b
        case .glass:     return Color(red: 0.000, green: 0.443, blue: 0.890) // #0071e3
        case .paper:     return Color(red: 0.604, green: 0.290, blue: 0.102) // #9a4a1a
        case .obsidian:  return Color(red: 0.980, green: 0.176, blue: 0.282) // #fa2d48
        case .slate:     return Color(red: 0.357, green: 0.608, blue: 1.000) // #5b9bff
        }
    }

    public var accentFg: Color {
        theme == .slate ? Color(red: 0.031, green: 0.071, blue: 0.133) : .white
    }

    public var accentSoft: Color {
        accent.opacity(theme.isDark ? 0.16 : 0.10)
    }

    public var tabLens: Color {
        theme == .obsidian ? Color.white.opacity(0.11) : accent.opacity(theme.isDark ? 0.17 : 0.11)
    }

    public var line: Color {
        theme.isDark ? Color.white.opacity(0.085) : text.opacity(0.08)
    }

    public var lineStrong: Color {
        theme.isDark ? Color.white.opacity(0.14) : text.opacity(0.13)
    }

    public var chipActiveBg: Color { text }
    public var chipActiveFg: Color { theme == .paper ? card : bg }

    public var artBg: Color {
        switch theme {
        case .auto, .porcelain: return Color(red: 0.910, green: 0.922, blue: 0.953)
        case .glass:     return Color(red: 0.902, green: 0.929, blue: 0.969)
        case .paper:     return Color(red: 0.906, green: 0.867, blue: 0.800)
        case .obsidian:  return Color(red: 0.125, green: 0.125, blue: 0.153)
        case .slate:     return Color(red: 0.106, green: 0.153, blue: 0.216)
        }
    }

    public var danger: Color {
        theme.isDark ? Color(red: 0.973, green: 0.443, blue: 0.443) : Color(red: 0.863, green: 0.149, blue: 0.149) // #f87171 / #dc2626
    }

    public var shadowColor: Color {
        theme.isDark ? Color.black.opacity(0.38) : Color.black.opacity(0.055)
    }

    public var dockShadow: Color {
        theme.isDark ? Color.black.opacity(0.62) : Color.black.opacity(0.14)
    }
}

/// 网页版同款「众乐乐」三音符纯矢量品牌图标（上方独乐单音符 + 下方众乐双连音符，viewBox 64×64）
public struct MuzikoBrandGlyph: View {
    public var color: Color
    public var size: CGFloat

    public init(color: Color, size: CGFloat = 24) {
        self.color = color
        self.size = size
    }

    public static func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 64.0
        let ox = rect.minX + (rect.width - 64.0 * s) * 0.5
        let oy = rect.minY + (rect.height - 64.0 * s) * 0.5

        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }

        var p = Path()

        // 1. 上方单音符（符干与符头无缝相切 + 收尖弯旗）
        p.move(to: pt(33.15, 23.1))
        p.addLine(to: pt(33.15, 10.0))
        p.addCurve(to: pt(35.2, 8.35), control1: pt(33.15, 8.85), control2: pt(34.1, 8.05))
        p.addCurve(to: pt(44.5, 16.5), control1: pt(39.45, 9.5), control2: pt(43.35, 12.4))
        p.addCurve(to: pt(43.28, 17.46), control1: pt(44.72, 17.28), control2: pt(43.98, 17.88))
        p.addCurve(to: pt(36.35, 14.8), control1: pt(41.13, 16.14), control2: pt(38.63, 15.14))
        p.addLine(to: pt(36.35, 23.1))
        p.closeSubpath()

        // 2. 下方双连音符（平行斜连梁 + 内角柔化 + 无缝相切符干）
        p.move(to: pt(22.55, 48.9))
        p.addLine(to: pt(22.55, 35.9))
        p.addCurve(to: pt(24.33, 33.78), control1: pt(22.55, 34.85), control2: pt(23.3, 33.95))
        p.addLine(to: pt(45.58, 30.63))
        p.addCurve(to: pt(47.75, 32.57), control1: pt(46.76, 30.45), control2: pt(47.75, 31.37))
        p.addLine(to: pt(47.75, 45.7))
        p.addLine(to: pt(44.55, 45.7))
        p.addLine(to: pt(44.55, 36.9))
        p.addCurve(to: pt(43.69, 36.15), control1: pt(44.55, 36.44), control2: pt(44.15, 36.08))
        p.addLine(to: pt(26.45, 38.7))
        p.addCurve(to: pt(25.75, 39.51), control1: pt(26.05, 38.76), control2: pt(25.75, 39.1))
        p.addLine(to: pt(25.75, 48.9))
        p.closeSubpath()

        // 3. 三个倾斜椭圆符头（rotate -19 deg，光学居中）
        let heads: [(CGFloat, CGFloat)] = [(31.2, 23.6), (20.6, 49.4), (42.6, 46.2)]
        let rx = 5.3 * s
        let ry = 3.9 * s
        let angle = -19.0 * CGFloat.pi / 180.0
        for (cx, cy) in heads {
            let center = pt(cx, cy)
            let t = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: angle)
            let oval = Path(ellipseIn: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2)).applying(t)
            p.addPath(oval)
        }
        return p
    }

    public var body: some View {
        MuzikoBrandShape()
            .fill(color)
            .frame(width: size, height: size)
    }
}

private struct MuzikoBrandShape: Shape {
    func path(in rect: CGRect) -> Path {
        MuzikoBrandGlyph.path(in: rect)
    }
}

/// 对标 Web 端「曲库」双连音符线框图标（viewBox 24×24，自动继承 foregroundStyle）
public struct MuzikoLibraryGlyph: View {
    public var size: CGFloat
    public var lineWidth: CGFloat

    public init(size: CGFloat = 19, lineWidth: CGFloat = 1.65) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        MuzikoLibraryShape()
            .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }
}

private struct MuzikoLibraryShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24.0
        let ox = rect.minX + (rect.width - 24.0 * s) * 0.5
        let oy = rect.minY + (rect.height - 24.0 * s) * 0.5
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }
        var p = Path()
        p.move(to: pt(9.5, 17.5))
        p.addLine(to: pt(9.5, 5.8))
        p.addLine(to: pt(20, 3.8))
        p.addLine(to: pt(20, 15.8))
        p.addEllipse(in: CGRect(x: ox + 4.1 * s, y: oy + 14.8 * s, width: 5.4 * s, height: 5.4 * s))
        p.addEllipse(in: CGRect(x: ox + 14.6 * s, y: oy + 13.1 * s, width: 5.4 * s, height: 5.4 * s))
        return p
    }
}

/// 主题切换胶囊（自动 + 5 色主题，与 Web .theme-dots 对齐）
public struct MuzikoThemeDotsView: View {
    @Binding public var themeRaw: String
    public var palette: WebPalette

    public init(themeRaw: Binding<String>, palette: WebPalette) {
        self._themeRaw = themeRaw
        self.palette = palette
    }

    public var body: some View {
        HStack(spacing: 3) {
            ForEach(MuzikoWebTheme.allCases) { item in
                let active = (themeRaw == item.rawValue)
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        themeRaw = item.rawValue
                    }
                } label: {
                    Group {
                        if item == .auto {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        stops: [
                                            .init(color: item.swatchColors[0], location: 0.0),
                                            .init(color: item.swatchColors[0], location: 0.5),
                                            .init(color: item.swatchColors[1], location: 0.5),
                                            .init(color: item.swatchColors[1], location: 1.0)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                        } else {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: item.swatchColors,
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                        }
                    }
                    .frame(width: 18, height: 18)
                    .overlay(
                        Circle()
                            .stroke(active ? Color.clear : Color.gray.opacity(0.32), lineWidth: 1.2)
                    )
                    .overlay(
                        Circle()
                            .stroke(palette.bg, lineWidth: active ? 2 : 0)
                            .padding(-2)
                    )
                    .overlay(
                        Circle()
                            .stroke(palette.accent, lineWidth: active ? 1.8 : 0)
                            .padding(-3.8)
                    )
                    .scaleEffect(active ? 1.08 : 1.0)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
                }
                .buttonStyle(.muzikoPlain)
                .help(tr("主题：\(item.title)", "Theme: \(item.title)"))
                .accessibilityLabel(tr("主题：\(item.title)", "Theme: \(item.title)"))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(palette.card, in: Capsule())
        .overlay(Capsule().stroke(palette.line, lineWidth: 1))
        .shadow(color: palette.shadowColor, radius: 5, y: 1)
    }
}

/// 对标 Web `SVG_PLAYING` 的三根圆角竖柱频谱图标（仅挂载在当前播放行，轻量低开销律动）
public struct MuzikoPlayingBarsGlyph: View {
    public var size: CGFloat
    @State private var pulse: Bool = false

    public init(size: CGFloat = 13) {
        self.size = size
    }

    public var body: some View {
        let w = max(2.2, size * 0.19)
        let heights: [CGFloat] = [size * 0.56, size * 0.96, size * 0.72]
        let delays: [Double] = [0.0, 0.22, 0.42]
        HStack(alignment: .bottom, spacing: max(1.8, size * 0.15)) {
            ForEach(0..<3, id: \.self) { i in
                RoundedRectangle(cornerRadius: w * 0.45, style: .continuous)
                    .fill(Color.primary)
                    .frame(width: w, height: heights[i])
                    .scaleEffect(y: pulse ? 1.0 : 0.34, anchor: .bottom)
                    .animation(.easeInOut(duration: 0.72).repeatForever(autoreverses: true).delay(delays[i]), value: pulse)
            }
        }
        .frame(width: size, height: size, alignment: .bottom)
        .onAppear { pulse = true }
    }
}

/// 跨对话框统一圆形关闭按钮（38×38 .icon-btn，支持 Esc 快捷关闭）
public struct MuzikoModalCloseButton: View {
    public let pal: WebPalette
    public let action: () -> Void

    public init(pal: WebPalette, action: @escaping () -> Void) {
        self.pal = pal
        self.action = action
    }

    public var body: some View {
        MuzikoIconBtn("xmark", pal: pal, size: 38, iconSize: 14, weight: .semibold, bg: pal.cardHover, action: action)
            #if !os(tvOS)
            .keyboardShortcut(.escape, modifiers: [])
            #endif
            #if os(macOS)
            .help(tr("关闭", "Close"))
            #endif
    }
}

/// 统一按压缩放微交互（文字按钮/四宫格 0.97，图标按钮 0.94，对应 DESIGN.md）
public struct MuzikoPlainButtonStyle: ButtonStyle {
    public var scale: CGFloat
    public init(scale: CGFloat = 0.97) { self.scale = scale }
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

public extension ButtonStyle where Self == MuzikoPlainButtonStyle {
    static var muzikoPlain: MuzikoPlainButtonStyle { .init(scale: 0.97) }
    static var muzikoIcon: MuzikoPlainButtonStyle { .init(scale: 0.94) }
}

/// 统一按钮语义变体与尺寸档位（严格对齐 DESIGN.md：primary/secondary/danger/proxy × sm/md/lg）
public enum MuzikoBtnVariant { case primary, secondary, danger, proxy }

public enum MuzikoBtnSize {
    case sm, md, lg
    public var height: CGFloat {
        #if os(iOS)
        switch self { case .sm: return 32; case .md: return 36; case .lg: return 52 }
        #else
        switch self { case .sm: return 28; case .md: return 36; case .lg: return 52 }
        #endif
    }
    var hPad: CGFloat { switch self { case .sm: return 11; case .md: return 15; case .lg: return 24 } }
    var fontSize: CGFloat { switch self { case .sm: return 12; case .md: return 13.5; case .lg: return 15 } }
    var radius: CGFloat { self == .lg ? 17 : height / 2 }
}

/// 统一按钮外观标签（同时供 Button 与 Menu label 复用）
public struct MuzikoBtnLabel: View {
    public let title: String; public let pal: WebPalette
    public var variant: MuzikoBtnVariant; public var size: MuzikoBtnSize
    public var icon: String?; public var iconOnly: Bool; public var active: Bool
    public var tinted: Bool; public var loading: Bool; public var hovered: Bool
    @Environment(\.isEnabled) private var isEnabled

    public init(_ title: String, pal: WebPalette, variant: MuzikoBtnVariant = .secondary, size: MuzikoBtnSize = .md, icon: String? = nil, iconOnly: Bool = false, active: Bool = false, tinted: Bool = false, loading: Bool = false, hovered: Bool = false) {
        self.title = title; self.pal = pal; self.variant = variant; self.size = size
        self.icon = icon; self.iconOnly = iconOnly; self.active = active; self.tinted = tinted
        self.loading = loading; self.hovered = hovered
    }

    public var body: some View {
        let hideLabel = iconOnly && icon != nil
        let shape = RoundedRectangle(cornerRadius: size.radius, style: .continuous)
        let isPrimary = (variant == .primary)
        let fg: Color = switch variant {
        case .primary: pal.accentFg
        case .danger: pal.danger
        case .proxy: active ? pal.accent : pal.text2
        case .secondary: (active || tinted) ? pal.accent : pal.text
        }
        let fill: Color = isPrimary ? pal.accent : (active ? pal.accentSoft : (hovered ? pal.cardHover : pal.card))
        let stroke: Color = isPrimary ? .clear : (active ? pal.accent.opacity(0.32) : (hovered ? pal.lineStrong : pal.line))
        let weight: Font.Weight = (isPrimary || size == .lg) ? .semibold : .medium
        HStack(spacing: hideLabel ? 0 : 5) {
            if loading {
                ProgressView().controlSize(.small).tint(fg)
            } else if variant == .proxy {
                Circle().fill(active ? pal.accent : pal.text3.opacity(0.55)).frame(width: 6, height: 6)
            } else if let icon {
                if icon == "playlist.add" {
                    PlaylistAddIcon(size: isPrimary ? 13 : 14)
                } else if icon == "playlist.play" {
                    PlayAllIcon(size: 14)
                } else {
                    Image(systemName: icon).font(.system(size: isPrimary ? 11.5 : 12.5, weight: weight))
                }
            }
            if !hideLabel {
                Text(title).font(.system(size: size.fontSize, weight: weight)).lineLimit(1)
            }
        }
        .foregroundStyle(fg)
        .padding(.horizontal, hideLabel ? 0 : size.hPad)
        .frame(width: hideLabel ? size.height : nil, height: size.height)
        .background(fill, in: shape)
        .overlay(shape.stroke(stroke, lineWidth: stroke == .clear ? 0 : 1))
        .shadow(color: size == .sm ? .clear : (isPrimary ? pal.accent.opacity(isEnabled ? 0.24 : 0) : pal.shadowColor), radius: isPrimary ? 8 : 5, y: isPrimary ? 3 : 1)
        .opacity(!isEnabled ? 0.38 : (isPrimary && hovered ? 0.92 : 1.0))
        .contentShape(shape)
    }
}

/// 统一文字/图文按钮（对应 DESIGN.md `.btn`）
public struct MuzikoBtn: View {
    public let title: String; public let pal: WebPalette
    public var variant: MuzikoBtnVariant; public var size: MuzikoBtnSize
    public var icon: String?; public var iconOnly: Bool; public var active: Bool
    public var tinted: Bool; public var loading: Bool; public let action: () -> Void
    @State private var hovered = false

    public init(_ title: String, pal: WebPalette, variant: MuzikoBtnVariant = .secondary, size: MuzikoBtnSize = .md, icon: String? = nil, iconOnly: Bool = false, active: Bool = false, tinted: Bool = false, loading: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.pal = pal; self.variant = variant; self.size = size
        self.icon = icon; self.iconOnly = iconOnly; self.active = active; self.tinted = tinted
        self.loading = loading; self.action = action
    }

    public var body: some View {
        Button(action: action) {
            MuzikoBtnLabel(title, pal: pal, variant: variant, size: size, icon: icon, iconOnly: iconOnly, active: active, tinted: tinted, loading: loading, hovered: hovered)
        }
        .buttonStyle(.muzikoPlain)
        .accessibilityLabel(title)
        #if os(macOS)
        .onHover { hovered = $0 }
        #endif
    }
}

/// 统一圆形图标按钮（含悬停态、按压缩放与 0.38 禁用态）。
public struct MuzikoIconBtn<Glyph: View>: View {
    public let pal: WebPalette; public var size: CGFloat; public var font: Font?
    public var active: Bool; public var tint: Color?; public var bg: Color; public var stroke: Color?
    public let action: () -> Void; @ViewBuilder public let glyph: () -> Glyph
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled

    public init(pal: WebPalette, size: CGFloat = 34, font: Font? = nil, active: Bool = false, tint: Color? = nil, bg: Color = .clear, stroke: Color? = nil, action: @escaping () -> Void, @ViewBuilder glyph: @escaping () -> Glyph) {
        self.pal = pal; self.size = size; self.font = font; self.active = active
        self.tint = tint; self.bg = bg; self.stroke = stroke; self.action = action; self.glyph = glyph
    }

    public var body: some View {
        let fg = active ? pal.accent : (hovered && isEnabled ? pal.text : (tint ?? pal.text2))
        let fill = hovered && isEnabled ? (bg == .clear ? pal.line : pal.lineStrong) : bg
        Button(action: action) {
            glyph()
                .font(font)
                .foregroundStyle(fg)
                .frame(width: size, height: size)
                .background(fill, in: Circle())
                .overlay(Circle().stroke(stroke ?? .clear, lineWidth: stroke == nil ? 0 : 1))
                .opacity(isEnabled ? 1.0 : 0.38)
                .contentShape(Circle())
        }
        .buttonStyle(.muzikoIcon)
        #if os(macOS)
        .onHover { hovered = $0 }
        #endif
    }
}

/// 统一图标视图：对标 Web 24×24 蓝本（歌词/队列/顺序播放/双音符走自绘矢量，其余走原生 SF Symbols）
public struct MuzikoSymbolView: View {
    public let symbol: String
    public let size: CGFloat
    public let weight: Font.Weight

    public init(_ symbol: String, size: CGFloat = 16, weight: Font.Weight = .medium) {
        self.symbol = symbol; self.size = size; self.weight = weight
    }

    private var strokeWidth: CGFloat {
        let base: CGFloat = weight == .light ? 1.35 : (weight == .semibold ? 2.05 : 1.85)
        return max(1.25, base * (size / 24.0))
    }

    public var body: some View {
        switch symbol {
        case "muziko.music":
            MuzikoLibraryGlyph(size: size + 2, lineWidth: strokeWidth)
        case "muziko.lyrics", "muziko.queue", "muziko.order":
            MuzikoCustomShape(kind: symbol)
                .stroke(style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round))
                .frame(width: size + 2, height: size + 2)
        default:
            Image(systemName: symbol).font(.system(size: size, weight: weight))
        }
    }
}

private struct MuzikoCustomShape: Shape {
    let kind: String
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24.0
        let ox = rect.minX + (rect.width - 24.0 * s) * 0.5
        let oy = rect.minY + (rect.height - 24.0 * s) * 0.5
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        var p = Path()
        switch kind {
        case "muziko.lyrics":
            p.addRoundedRect(in: CGRect(x: ox + 3 * s, y: oy + 4.5 * s, width: 18 * s, height: 15 * s), cornerSize: CGSize(width: 3.2 * s, height: 3.2 * s))
            p.move(to: pt(7, 10)); p.addLine(to: pt(17, 10))
            p.move(to: pt(9, 14)); p.addLine(to: pt(15, 14))
        case "muziko.queue":
            p.move(to: pt(3.5, 5.5)); p.addLine(to: pt(20.5, 5.5))
            p.move(to: pt(3.5, 12)); p.addLine(to: pt(16.5, 12))
            p.move(to: pt(3.5, 18.5)); p.addLine(to: pt(12.5, 18.5))
        case "muziko.order":
            p.move(to: pt(3.5, 6.5)); p.addLine(to: pt(13.5, 6.5))
            p.move(to: pt(3.5, 12)); p.addLine(to: pt(13.5, 12))
            p.move(to: pt(3.5, 17.5)); p.addLine(to: pt(10.5, 17.5))
            p.move(to: pt(17.5, 7)); p.addLine(to: pt(17.5, 17.5))
            p.move(to: pt(14.5, 14.5)); p.addLine(to: pt(17.5, 17.5)); p.addLine(to: pt(20.5, 14.5))
        default: break
        }
        return p
    }
}

public extension MuzikoIconBtn where Glyph == MuzikoSymbolView {
    init(_ symbol: String, pal: WebPalette, size: CGFloat = 34, iconSize: CGFloat = 14, weight: Font.Weight = .medium, active: Bool = false, tint: Color? = nil, bg: Color = .clear, stroke: Color? = nil, action: @escaping () -> Void) {
        self.init(pal: pal, size: size, font: .system(size: iconSize, weight: weight), active: active, tint: tint, bg: bg, stroke: stroke, action: action) {
            MuzikoSymbolView(symbol, size: iconSize, weight: active ? .semibold : weight)
        }
    }
}

/// 24×24 统一矢量图标画布（用于歌单加号与全播图标，与 Web / Android 几何比例一致）
private struct MuzikoVectorIcon: View {
    let size: CGFloat
    let lines: [(CGFloat, CGFloat, CGFloat, CGFloat)]
    let fillPoly: [(CGFloat, CGFloat)]

    var body: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height) / 24.0
            let ox = (sz.width - 24.0 * s) / 2.0
            let oy = (sz.height - 24.0 * s) / 2.0
            var p = Path()
            for (x1, y1, x2, y2) in lines {
                p.move(to: CGPoint(x: ox + x1 * s, y: oy + y1 * s))
                p.addLine(to: CGPoint(x: ox + x2 * s, y: oy + y2 * s))
            }
            ctx.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: max(1.3, 2.0 * s), lineCap: .round, lineJoin: .round))
            if let first = fillPoly.first {
                var f = Path()
                f.move(to: CGPoint(x: ox + first.0 * s, y: oy + first.1 * s))
                for pt in fillPoly.dropFirst() { f.addLine(to: CGPoint(x: ox + pt.0 * s, y: oy + pt.1 * s)) }
                f.closeSubpath()
                ctx.fill(f, with: .foreground)
            }
        }
        .frame(width: size, height: size)
    }
}

/// 经典左上角加号 + 三横线歌单图标（与 Web / Android 24×24 几何比例一致）
public struct PlaylistAddIcon: View {
    public var size: CGFloat = 14
    public init(size: CGFloat = 14) { self.size = size }
    public var body: some View {
        MuzikoVectorIcon(size: size, lines: [(6.5, 5.5, 6.5, 12.5), (3, 9, 10, 9), (14, 6, 21, 6), (14, 12, 21, 12), (3, 18, 21, 18)], fillPoly: [])
    }
}

/// 三横线 + 右下角播放三角全播图标（与 Web / Android 24×24 几何比例一致）
public struct PlayAllIcon: View {
    public var size: CGFloat = 14
    public init(size: CGFloat = 14) { self.size = size }
    public var body: some View {
        MuzikoVectorIcon(size: size, lines: [(3, 6, 19, 6), (3, 12, 19, 12), (3, 18, 12, 18)], fillPoly: [(15.5, 14.5), (21, 18), (15.5, 21.5)])
    }
}
