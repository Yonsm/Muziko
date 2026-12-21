import SwiftUI
import MuzikoCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// 网页版同款三系六态主题（绯红 / 曜金 / 翠微均支持浅色 / 暗色 / 自动跟随系统）
public enum MuzikoWebTheme: String, CaseIterable, Identifiable, Sendable {
    case auto
    case porcelain
    case obsidian
    case goldAuto = "gold-auto"
    case paper
    case gold
    case mintAuto = "mint-auto"
    case mint
    case forest

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return tr("绯红 · 自动", "Crimson · Auto")
        case .porcelain: return tr("瓷白", "Porcelain")
        case .obsidian: return tr("暗夜", "Midnight")
        case .goldAuto: return tr("曜金 · 自动", "Gold · Auto")
        case .paper: return tr("素笺", "Paper")
        case .gold: return tr("曜石", "Obsidian")
        case .mintAuto: return tr("翠微 · 自动", "Mint · Auto")
        case .mint: return tr("翠微", "Mint")
        case .forest: return tr("森夜", "Forest")
        }
    }

    public var isDark: Bool { self == .gold || self == .obsidian || self == .forest }
    public var isAuto: Bool { self == .goldAuto || self == .auto || self == .mintAuto }
    public var preferredColorScheme: ColorScheme? { isAuto ? nil : (isDark ? .dark : .light) }

    /// 读取系统级深浅色外观（macOS 直接读全局 AppleInterfaceStyle，不受 NSApp.appearance 覆盖影响）。
    public static var currentSystemColorScheme: ColorScheme {
        #if os(macOS)
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" ? .dark : .light
        #else
        return .light
        #endif
    }

    /// macOS/iOS 上 SwiftUI `.preferredColorScheme(nil)` 在曾设过 `.dark`/`.light` 后无法重置外观（尤其 iOS 已打开的 `.sheet`），
    /// macOS 显式传入实时系统色，iOS 改由 `UIWindow.overrideUserInterfaceStyle` 统一驱动。
    public func resolvedPreferredColorScheme(system: ColorScheme) -> ColorScheme? {
        #if os(macOS)
        return preferredColorScheme ?? system
        #elseif os(iOS)
        return nil
        #else
        return preferredColorScheme
        #endif
    }

    @MainActor
    public func applySystemAppearance() {
        #if os(macOS)
        let target: NSAppearance? = isAuto ? nil : NSAppearance(named: isDark ? .darkAqua : .aqua)
        if let app = NSApp {
            // 保持 NSApp.appearance 为 nil，避免覆写菜单栏 NSStatusBarWindow 导致暗色菜单栏图标变黑
            app.appearance = nil
            for window in app.windows where window.level != .statusBar && !String(describing: type(of: window)).contains("StatusBar") {
                window.appearance = target
            }
        }
        #elseif os(iOS)
        let style: UIUserInterfaceStyle = isAuto ? .unspecified : (isDark ? .dark : .light)
        for case let ws as UIWindowScene in UIApplication.shared.connectedScenes {
            for w in ws.windows where w.overrideUserInterfaceStyle != style { w.overrideUserInterfaceStyle = style }
        }
        #endif
    }

    public func resolved(for colorScheme: ColorScheme) -> MuzikoWebTheme {
        switch self {
        case .goldAuto: return colorScheme == .dark ? .gold : .paper
        case .auto: return colorScheme == .dark ? .obsidian : .porcelain
        case .mintAuto: return colorScheme == .dark ? .forest : .mint
        default: return self
        }
    }
}

private func hexColor(_ hex: UInt32) -> Color {
    Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
}

/// 网页版 6 套主题完整色板（与 web/index.htm CSS 变量严格对齐）
public struct WebPalette {
    private struct Spec: Sendable {
        let bg, card, cardHover, text, text2, text3, accent, accentFg, lyricActive, artBg: UInt32
    }

    private static let specs: [MuzikoWebTheme: Spec] = [
        .porcelain: Spec(bg: 0xF6F5F7, card: 0xFFFFFF, cardHover: 0xF1F0F4, text: 0x1A1A1D, text2: 0x5C5E68, text3: 0x727580, accent: 0xD93044, accentFg: 0xFFFFFF, lyricActive: 0x792530, artBg: 0xE8EBF3),
        .obsidian:  Spec(bg: 0x0A0A0C, card: 0x141418, cardHover: 0x1D1D23, text: 0xF5F5F7, text2: 0x9B9BA6, text3: 0x83838F, accent: 0xE54858, accentFg: 0xFFFFFF, lyricActive: 0xED9FA8, artBg: 0x1F1F27),
        .paper:     Spec(bg: 0xF1EBE0, card: 0xFAF6EE, cardHover: 0xEEE6D8, text: 0x262018, text2: 0x6A5D4F, text3: 0x786A5B, accent: 0x9A4A1A, accentFg: 0xFFFFFF, lyricActive: 0x603519, artBg: 0xE5DBC9),
        .gold:      Spec(bg: 0x0C0B09, card: 0x161411, cardHover: 0x201D18, text: 0xF5F0E6, text2: 0xA89F91, text3: 0x80786B, accent: 0xDFB976, accentFg: 0x141008, lyricActive: 0xEAD4AE, artBg: 0x1E1A16),
        .mint:      Spec(bg: 0xF2F6F3, card: 0xFFFFFF, cardHover: 0xE6F1EB, text: 0x122019, text2: 0x486054, text3: 0x60786C, accent: 0x1B8A5A, accentFg: 0xFFFFFF, lyricActive: 0x165539, artBg: 0xDEEFE6),
        .forest:    Spec(bg: 0x090F0C, card: 0x111A15, cardHover: 0x19261F, text: 0xEEF6F1, text2: 0x8EA89A, text3: 0x738E7F, accent: 0x2BB673, accentFg: 0x06180E, lyricActive: 0x8CD6B2, artBg: 0x192720),
    ]

    public let theme: MuzikoWebTheme
    private let s: Spec

    public init(theme: MuzikoWebTheme, colorScheme: ColorScheme = .light) {
        let resolved = theme.resolved(for: colorScheme)
        self.theme = resolved
        self.s = Self.specs[resolved] ?? Self.specs[.porcelain]!
    }

    public var bg: Color { hexColor(s.bg) }
    public var card: Color { hexColor(s.card) }
    public var cardHover: Color { hexColor(s.cardHover) }
    public var text: Color { hexColor(s.text) }
    public var text2: Color { hexColor(s.text2) }
    public var text3: Color { hexColor(s.text3) }
    public var accent: Color { hexColor(s.accent) }
    public var accentFg: Color { hexColor(s.accentFg) }
    public var lyricActive: Color { hexColor(s.lyricActive) }
    public var artBg: Color { hexColor(s.artBg) }

    public var accentSoft: Color { accent.opacity(theme.isDark ? 0.15 : 0.10) }
    public var tabLens: Color {
        theme == .obsidian ? Color.white.opacity(0.11) : accent.opacity(theme.isDark ? 0.16 : 0.11)
    }
    public var subtleCircle: Color { theme.isDark ? Color.white.opacity(0.035) : text.opacity(0.028) }
    private var lineBase: Color {
        switch theme {
        case .gold: return accent
        case .forest: return hexColor(0xE2F8EC)
        default: return theme.isDark ? .white : text
        }
    }
    public var line: Color { lineBase.opacity(theme == .gold ? 0.12 : (theme.isDark ? 0.085 : 0.08)) }
    public var lineStrong: Color { lineBase.opacity(theme == .gold ? 0.20 : (theme.isDark ? 0.14 : 0.13)) }
    public var chipActiveBg: Color { text }
    public var chipActiveFg: Color { theme.isDark ? bg : card }
    public var danger: Color {
        switch theme {
        case .paper: return hexColor(0xC93B3B)
        case .gold: return hexColor(0xE55353)
        default: return hexColor(theme.isDark ? 0xF87171 : 0xD93044)
        }
    }
    public var shadowColor: Color { Color.black.opacity(theme.isDark ? 0.40 : 0.055) }
    public var dockShadow: Color { Color.black.opacity(theme.isDark ? 0.66 : 0.14) }
}

/// 「众」字三音符纯矢量品牌图标（viewBox 64×64，供顶栏、菜单栏与 macOS 六态动态 Dock 图标复用）
public struct MuzikoBrandGlyph: View {
    public var color: Color
    public var size: CGFloat

    public init(color: Color, size: CGFloat = 24) {
        self.color = color
        self.size = size
    }

    public nonisolated static func glyphCGPath(in rect: CGRect, yUp: Bool = false) -> CGPath {
        let s = min(rect.width, rect.height) / 64.0
        let ox = rect.minX + (rect.width - 64.0 * s) * 0.5
        let oy = rect.minY + (rect.height - 64.0 * s) * 0.5

        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + (yUp ? 64.0 - y : y) * s)
        }

        let p = CGMutablePath()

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

        // 3. 三个倾斜椭圆符头（rotate -19 deg，光学居中；yUp 下同步镜像 Y 以保持与符干绕向一致，避免重叠处镂空）
        let heads: [(CGFloat, CGFloat)] = [(31.2, 23.6), (20.6, 49.4), (42.6, 46.2)]
        let rx = 5.3 * s
        let ry = 3.9 * s
        let angle = (yUp ? 19.0 : -19.0) * CGFloat.pi / 180.0
        for (cx, cy) in heads {
            let center = pt(cx, cy)
            var t = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: angle)
            if yUp { t = t.scaledBy(x: 1, y: -1) }
            p.addEllipse(in: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2), transform: t)
        }
        return p
    }

    public nonisolated static func path(in rect: CGRect) -> Path {
        Path(glyphCGPath(in: rect, yUp: false))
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

#if os(macOS)
/// macOS Dock 图标按六态主题实时切换（基于 1.0.0 「众」字三音符与 HIG 超椭圆底板纯矢量实时渲染）
@MainActor
public enum MuzikoDockIcon {
    private static var cache: [MuzikoWebTheme: NSImage] = [:]
    private static var applied: MuzikoWebTheme?

    private struct ThemeSpec {
        let bg: [[CGFloat]]
        let glowAlpha: CGFloat
        let noteTop: [CGFloat]
        let noteMid: [CGFloat]
        let noteBot: [CGFloat]
        let noteShadow: [CGFloat]
        let isDark: Bool
    }

    private static func spec(for theme: MuzikoWebTheme) -> ThemeSpec {
        switch theme {
        case .obsidian:
            return ThemeSpec(
                bg: [[0.145, 0.145, 0.176, 1.0], [0.082, 0.082, 0.098, 1.0], [0.039, 0.039, 0.047, 1.0]],
                glowAlpha: 0.09,
                noteTop: [1.0, 0.325, 0.425, 1.0],
                noteMid: [0.980, 0.176, 0.282, 1.0],
                noteBot: [0.875, 0.102, 0.212, 1.0],
                noteShadow: [0.980, 0.176, 0.282, 0.32],
                isDark: true
            )
        case .paper:
            return ThemeSpec(
                bg: [[0.980, 0.965, 0.933, 1.0], [0.945, 0.922, 0.878, 1.0], [0.910, 0.875, 0.808, 1.0]],
                glowAlpha: 0.80,
                noteTop: [0.729, 0.392, 0.180, 1.0],
                noteMid: [0.604, 0.290, 0.102, 1.0],
                noteBot: [0.471, 0.208, 0.055, 1.0],
                noteShadow: [0.604, 0.290, 0.102, 0.22],
                isDark: false
            )
        case .gold:
            return ThemeSpec(
                bg: [[0.118, 0.106, 0.086, 1.0], [0.086, 0.078, 0.067, 1.0], [0.047, 0.043, 0.035, 1.0]],
                glowAlpha: 0.09,
                noteTop: [0.941, 0.820, 0.588, 1.0],
                noteMid: [0.875, 0.725, 0.463, 1.0],
                noteBot: [0.729, 0.561, 0.278, 1.0],
                noteShadow: [0.875, 0.725, 0.463, 0.28],
                isDark: true
            )
        case .mint:
            return ThemeSpec(
                bg: [[0.973, 0.988, 0.976, 1.0], [0.937, 0.969, 0.949, 1.0], [0.886, 0.937, 0.906, 1.0]],
                glowAlpha: 0.85,
                noteTop: [0.153, 0.659, 0.439, 1.0],
                noteMid: [0.106, 0.541, 0.353, 1.0],
                noteBot: [0.071, 0.420, 0.267, 1.0],
                noteShadow: [0.106, 0.541, 0.353, 0.20],
                isDark: false
            )
        case .forest:
            return ThemeSpec(
                bg: [[0.094, 0.161, 0.125, 1.0], [0.063, 0.106, 0.082, 1.0], [0.035, 0.059, 0.047, 1.0]],
                glowAlpha: 0.09,
                noteTop: [0.267, 0.831, 0.561, 1.0],
                noteMid: [0.169, 0.714, 0.451, 1.0],
                noteBot: [0.110, 0.569, 0.345, 1.0],
                noteShadow: [0.169, 0.714, 0.451, 0.28],
                isDark: true
            )
        default: // .porcelain 及兜底（1.0.0 原版浅色）
            return ThemeSpec(
                bg: [[1.0, 1.0, 1.0, 1.0], [0.978, 0.974, 0.982, 1.0], [0.945, 0.937, 0.957, 1.0]],
                glowAlpha: 0.85,
                noteTop: [1.0, 0.275, 0.375, 1.0],
                noteMid: [0.980, 0.137, 0.231, 1.0],
                noteBot: [0.845, 0.062, 0.180, 1.0],
                noteShadow: [0.980, 0.137, 0.231, 0.22],
                isDark: false
            )
        }
    }

    public static func apply(for resolved: MuzikoWebTheme) {
        guard let app = NSApp, applied != resolved else { return }
        applied = resolved
        if let cached = cache[resolved] {
            app.applicationIconImage = cached
            return
        }
        guard let img = render(for: resolved) else { return }
        cache[resolved] = img
        app.applicationIconImage = img
    }

    private static func continuousSquircle(in rect: CGRect, cornerRadius r: CGFloat) -> CGPath {
        let p = CGMutablePath()
        let x0 = rect.minX, y0 = rect.minY, x1 = rect.maxX, y1 = rect.maxY
        let k = min(r * 1.18, min(rect.width, rect.height) * 0.5)
        let c = k * 0.45
        p.move(to: CGPoint(x: x0 + k, y: y1))
        p.addLine(to: CGPoint(x: x1 - k, y: y1))
        p.addCurve(to: CGPoint(x: x1, y: y1 - k), control1: CGPoint(x: x1 - c, y: y1), control2: CGPoint(x: x1, y: y1 - c))
        p.addLine(to: CGPoint(x: x1, y: y0 + k))
        p.addCurve(to: CGPoint(x: x1 - k, y: y0), control1: CGPoint(x: x1, y: y0 + c), control2: CGPoint(x: x1 - c, y: y0))
        p.addLine(to: CGPoint(x: x0 + k, y: y0))
        p.addCurve(to: CGPoint(x: x0, y: y0 + k), control1: CGPoint(x: x0 + c, y: y0), control2: CGPoint(x: x0, y: y0 + c))
        p.addLine(to: CGPoint(x: x0, y: y1 - k))
        p.addCurve(to: CGPoint(x: x0 + k, y: y1), control1: CGPoint(x: x0, y: y1 - c), control2: CGPoint(x: x0 + c, y: y1))
        p.closeSubpath()
        return p
    }

    private static func render(for theme: MuzikoWebTheme) -> NSImage? {
        let px = 512
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let s = spec(for: theme)
        let bounds = CGRect(x: 0, y: 0, width: px, height: px)
        let scale = CGFloat(px) / 1024.0
        let rect = bounds.insetBy(dx: 100.0 * scale, dy: 100.0 * scale)
        let squircle = continuousSquircle(in: rect, cornerRadius: rect.width * 0.225)
        let shadowFill: [CGFloat] = s.isDark ? [0.05, 0.05, 0.06, 1.0] : [1, 1, 1, 1]

        for (dy, blur, alpha) in [(-16.0, 30.0, s.isDark ? 0.38 : 0.20), (-4.0, 8.0, s.isDark ? 0.22 : 0.10)] {
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: CGFloat(dy) * scale),
                blur: CGFloat(blur) * scale,
                color: CGColor(colorSpace: cs, components: [0, 0, 0, CGFloat(alpha)])!
            )
            ctx.addPath(squircle)
            ctx.setFillColor(CGColor(colorSpace: cs, components: shadowFill)!)
            ctx.fillPath()
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()

        let bgGrad = CGGradient(colorsSpace: cs, colors: s.bg.map { CGColor(colorSpace: cs, components: $0)! } as CFArray, locations: [0.0, 0.56, 1.0])!
        ctx.drawLinearGradient(bgGrad, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])

        let glowGrad = CGGradient(colorsSpace: cs, colors: [
            CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, s.glowAlpha])!,
            CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.0])!
        ] as CFArray, locations: [0.0, 1.0])!
        let glowCenter = CGPoint(x: rect.midX, y: rect.maxY - rect.height * 0.14)
        ctx.drawRadialGradient(glowGrad, startCenter: glowCenter, startRadius: 0, endCenter: glowCenter, endRadius: rect.width * 0.58, options: [])

        let noteRect = rect.insetBy(dx: rect.width * 0.06, dy: rect.height * 0.06)
        let notes = MuzikoBrandGlyph.glyphCGPath(in: noteRect, yUp: true)
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -noteRect.height * 0.025),
            blur: rect.width * 0.026,
            color: CGColor(colorSpace: cs, components: s.noteShadow)!
        )
        ctx.addPath(notes)
        ctx.setFillColor(CGColor(colorSpace: cs, components: s.noteMid)!)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(notes)
        ctx.clip()
        let ng = CGGradient(colorsSpace: cs, colors: [
            CGColor(colorSpace: cs, components: s.noteTop)!,
            CGColor(colorSpace: cs, components: s.noteMid)!,
            CGColor(colorSpace: cs, components: s.noteBot)!
        ] as CFArray, locations: [0, 0.52, 1])!
        ctx.drawLinearGradient(ng, start: CGPoint(x: noteRect.midX - noteRect.width * 0.12, y: noteRect.maxY), end: CGPoint(x: noteRect.midX + noteRect.width * 0.12, y: noteRect.minY), options: [])
        ctx.restoreGState()

        let innerInset = 1.5 * scale
        ctx.addPath(continuousSquircle(in: rect.insetBy(dx: innerInset, dy: innerInset), cornerRadius: (rect.width - innerInset * 2) * 0.225))
        ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, s.isDark ? 0.14 : 0.92])!)
        ctx.setLineWidth(max(1.0, 3.0 * scale))
        ctx.strokePath()
        ctx.restoreGState()

        ctx.addPath(squircle)
        ctx.setStrokeColor(CGColor(colorSpace: cs, components: s.isDark ? [1, 1, 1, 0.08] : [0, 0, 0, 0.065])!)
        ctx.setLineWidth(max(1.0, 2.0 * scale))
        ctx.strokePath()

        guard let cgImg = ctx.makeImage() else { return nil }
        return NSImage(cgImage: cgImg, size: NSSize(width: 256, height: 256))
    }
}
#endif

/// 主题切换胶囊（绯红 / 曜金 / 翠微三系 × 浅色 / 暗色 / 自动三态，与 Web .theme-dots 对齐）
public struct MuzikoThemeDotsView: View {
    @Binding public var themeRaw: String
    public var palette: WebPalette
    #if os(macOS)
    @State private var hoveredLabel: String? = nil
    #endif

    public init(themeRaw: Binding<String>, palette: WebPalette) {
        self._themeRaw = themeRaw
        self.palette = palette
    }

    private var curFamily: String {
        if themeRaw == "mint" || themeRaw == "forest" || themeRaw == "mint-auto" { return "green" }
        if themeRaw == "paper" || themeRaw == "gold" || themeRaw == "gold-auto" { return "gold" }
        return "red"
    }
    private var curMode: String {
        if themeRaw == "paper" || themeRaw == "porcelain" || themeRaw == "mint" { return "light" }
        if themeRaw == "gold" || themeRaw == "obsidian" || themeRaw == "forest" { return "dark" }
        return "auto"
    }
    private static func compose(_ fam: String, _ mode: String) -> String {
        if fam == "green" { return mode == "light" ? "mint" : (mode == "dark" ? "forest" : "mint-auto") }
        if fam == "gold" { return mode == "light" ? "paper" : (mode == "dark" ? "gold" : "gold-auto") }
        return mode == "light" ? "porcelain" : (mode == "dark" ? "obsidian" : "auto")
    }

    private var dotSide: CGFloat { muzikoNavSide == 40 ? 20 : 18 }

    @ViewBuilder
    private func dotButton(colors: (Color, Color), active: Bool, label: String, action: @escaping () -> Void) -> some View {
        #if os(macOS)
        let isHovered = (hoveredLabel == label)
        let borderColor = active ? Color.clear : (isHovered ? palette.text2 : Color.gray.opacity(0.32))
        let borderWidth: CGFloat = isHovered ? 1.6 : 1.2
        let scale: CGFloat = isHovered ? 1.14 : (active ? 1.08 : 1.0)
        #else
        let borderColor = active ? Color.clear : Color.gray.opacity(0.32)
        let borderWidth: CGFloat = 1.2
        let scale: CGFloat = active ? 1.08 : 1.0
        #endif
        Button { withAnimation(.easeInOut(duration: 0.18)) { action() } } label: {
            Circle()
                .fill(LinearGradient(stops: [
                    .init(color: colors.0, location: 0.0), .init(color: colors.0, location: 0.5),
                    .init(color: colors.1, location: 0.5), .init(color: colors.1, location: 1.0)
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: dotSide, height: dotSide)
                .overlay(Circle().stroke(borderColor, lineWidth: borderWidth))
                .overlay(Circle().stroke(palette.bg, lineWidth: active ? 2 : 0).padding(-2))
                .overlay(Circle().stroke(palette.accent, lineWidth: active ? 1.8 : 0).padding(-3.8))
                .scaleEffect(scale)
                #if os(macOS)
                .animation(.easeOut(duration: 0.14), value: isHovered)
                #endif
                .frame(width: dotSide + 6, height: dotSide + 6)
                .contentShape(Circle())
        }
        .buttonStyle(.muzikoPlain)
        #if os(macOS)
        .onHover { hoveredLabel = $0 ? label : (hoveredLabel == label ? nil : hoveredLabel) }
        #endif
        .help(label)
        .accessibilityLabel(label)
    }

    public var body: some View {
        let fam = curFamily, mode = curMode
        let red = hexColor(0xD93044), gold = hexColor(0xDFB976)
        let green = hexColor(0x1B8A5A), dark = hexColor(0x141418)
        HStack(spacing: 6) {
            dotButton(colors: (red, red), active: fam == "red", label: tr("配色：绯红", "Palette: Crimson")) {
                themeRaw = Self.compose("red", mode)
            }
            dotButton(colors: (green, green), active: fam == "green", label: tr("配色：翠微", "Palette: Mint")) {
                themeRaw = Self.compose("green", mode)
            }
            dotButton(colors: (gold, gold), active: fam == "gold", label: tr("配色：曜金", "Palette: Gold")) {
                themeRaw = Self.compose("gold", mode)
            }
            Rectangle().fill(palette.lineStrong).frame(width: 1, height: 14).padding(.horizontal, 2)
            dotButton(colors: (.white, .white), active: mode == "light", label: tr("外观：浅色", "Mode: Light")) {
                themeRaw = Self.compose(fam, "light")
            }
            dotButton(colors: (dark, dark), active: mode == "dark", label: tr("外观：暗色", "Mode: Dark")) {
                themeRaw = Self.compose(fam, "dark")
            }
            dotButton(colors: (hexColor(0xF4F2ED), dark), active: mode == "auto", label: tr("外观：自动", "Mode: Auto")) {
                themeRaw = Self.compose(fam, "auto")
            }
        }
        .padding(.horizontal, 11)
        .frame(height: MuzikoBtnSize.sm.height)
        .background(palette.card, in: Capsule())
        .overlay(Capsule().stroke(palette.line, lineWidth: 1))
    }
}

/// 对标 Web `SVG_PLAYING` 的三根圆角竖柱频谱图标（仅挂载在当前播放行，轻量低开销律动）
public struct MuzikoPlayingBarsGlyph: View {
    public var size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                    .scaleEffect(y: (reduceMotion || pulse) ? 1.0 : 0.34, anchor: .bottom)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.72).repeatForever(autoreverses: true).delay(delays[i]), value: pulse)
            }
        }
        .frame(width: size, height: size, alignment: .bottom)
        .onAppear { if !reduceMotion { pulse = true } }
    }
}

/// 跨对话框统一顶栏（居中标题或胶囊 + 右上角关闭按钮）
public struct MuzikoModalHeader<Center: View>: View {
    public let title: String
    public let pal: WebPalette
    public var closeDisabled: Bool = false
    public var onClose: (() -> Void)? = nil
    private let center: Center

    public init(title: String = "", pal: WebPalette, closeDisabled: Bool = false, onClose: (() -> Void)? = nil, @ViewBuilder center: () -> Center) {
        self.title = title
        self.pal = pal
        self.closeDisabled = closeDisabled
        self.onClose = onClose
        self.center = center()
    }

    public var body: some View {
        let btnSide: CGFloat = muzikoNavSide
        let icoSize: CGFloat = muzikoNavIcon
        let sidePad: CGFloat = btnSide + 6
        ZStack {
            if Center.self == EmptyView.self {
                Text(title)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(pal.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, sidePad)
            } else {
                center
                    .padding(.horizontal, sidePad)
            }

            HStack(spacing: 10) {
                Spacer(minLength: 8)
                if let onClose {
                    MuzikoIconBtn("xmark", pal: pal, size: btnSide, iconSize: icoSize, weight: .semibold, bg: pal.subtleCircle, action: onClose)
                        .disabled(closeDisabled)
                        #if os(iOS)
                        .keyboardShortcut(.escape, modifiers: [])
                        #else
                        .help(tr("关闭", "Close"))
                        #endif
                }
            }
        }
        .frame(minHeight: btnSide)
        .transaction { $0.animation = nil }
        .zIndex(10)
    }
}

public extension MuzikoModalHeader where Center == EmptyView {
    init(title: String, pal: WebPalette, closeDisabled: Bool = false, onClose: (() -> Void)? = nil) {
        self.init(title: title, pal: pal, closeDisabled: closeDisabled, onClose: onClose) { EmptyView() }
    }
}

/// 跨对话框与设置页统一分段胶囊（`.bar` 顶栏主分段，`.chip` 紧凑内嵌切换条；支持状态圆点与超宽横向滚动）
public struct MuzikoSegmentBar: View {
    public enum Style { case bar, chip }
    public struct Item {
        public let title: String
        public let isActive: Bool
        public var dot: Color? = nil
        public var help: String? = nil
        public let action: () -> Void
        public init(title: String, isActive: Bool, dot: Color? = nil, help: String? = nil, action: @escaping () -> Void) {
            self.title = title; self.isActive = isActive; self.dot = dot; self.help = help; self.action = action
        }
    }

    public let items: [Item]
    public let pal: WebPalette
    public var style: Style
    public var scrollPadding: CGFloat?
    public var locked: Bool
    @Environment(\.isEnabled) private var isEnabled
    #if os(macOS)
    @State private var hoveredIdx: Int? = nil
    #endif

    public init(items: [Item], pal: WebPalette, style: Style = .bar, scrollPadding: CGFloat? = nil, locked: Bool = false) {
        self.items = items; self.pal = pal; self.style = style; self.scrollPadding = scrollPadding; self.locked = locked
    }

    public init(items: [(title: String, isActive: Bool, action: () -> Void)], pal: WebPalette, style: Style = .bar, scrollPadding: CGFloat? = nil, locked: Bool = false) {
        self.init(items: items.map { Item(title: $0.title, isActive: $0.isActive, action: $0.action) }, pal: pal, style: style, scrollPadding: scrollPadding, locked: locked)
    }

    @ViewBuilder
    private func segmentButton(idx: Int, item: Item, isChip: Bool) -> some View {
        let active = !locked && item.isActive
        #if os(macOS)
        let isHovered = (isEnabled && !active && hoveredIdx == idx)
        let fg: Color = (isChip && active) ? pal.chipActiveFg : ((active || isHovered) ? pal.text : pal.text2)
        let bg: Color = locked ? Color.clear : (isChip
            ? (active ? pal.chipActiveBg : (isHovered ? pal.cardHover : Color.clear))
            : (active ? pal.card : (isHovered ? pal.cardHover.opacity(0.6) : Color.clear)))
        #else
        let fg: Color = active ? (isChip ? pal.chipActiveFg : pal.text) : pal.text2
        let bg: Color = active ? (isChip ? pal.chipActiveBg : pal.card) : Color.clear
        #endif
        let fontSize: CGFloat = isChip ? MuzikoBtnSize.sm.fontSize : 13.5
        let hPad: CGFloat = isChip ? 10 : ((item.dot != nil || items.count >= 3) ? 12 : 16)
        let itemH: CGFloat = (isChip ? MuzikoBtnSize.sm.height : muzikoNavSide) - 6
        let btn = Button(action: item.action) {
            HStack(spacing: 5) {
                if let dot = item.dot {
                    Circle().fill(dot).frame(width: 6, height: 6)
                }
                Text(item.title)
                    .font(.system(size: fontSize, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(fg)
            .padding(.horizontal, hPad)
            .frame(height: itemH)
            .background(bg, in: Capsule())
            .shadow(color: (!isChip && active) ? pal.shadowColor : .clear, radius: 4, y: 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.muzikoPlain)
        #if os(macOS)
        .focusEffectDisabled()
        .onHover { hoveredIdx = $0 ? idx : (hoveredIdx == idx ? nil : hoveredIdx) }
        #endif
        #if os(macOS)
        if let help = item.help { btn.help(help) } else { btn }
        #else
        btn
        #endif
    }

    public var body: some View {
        let isChip = (style == .chip)
        let track = HStack(spacing: isChip ? 2 : 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                segmentButton(idx: idx, item: item, isChip: isChip)
            }
        }
        .padding(3)
        .frame(height: isChip ? MuzikoBtnSize.sm.height : nil)
        .background(isChip ? pal.card : pal.line, in: Capsule())
        .overlay(Capsule().stroke(isChip ? pal.line : Color.clear, lineWidth: isChip ? 1 : 0))
        .opacity(isEnabled && !locked ? 1.0 : 0.72)
        .transaction { $0.animation = nil }

        if let pad = scrollPadding {
            let h = isChip ? MuzikoBtnSize.sm.height : muzikoNavSide
            GeometryReader { geo in
                ScrollView(.horizontal, showsIndicators: false) {
                    track.padding(.horizontal, pad).frame(minWidth: geo.size.width)
                }
                .muzikoScrollBounceBasedOnSize()
            }
            .frame(height: h)
        } else if isChip {
            track.fixedSize(horizontal: true, vertical: false)
        } else {
            track
        }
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

#if os(iOS)
public let muzikoNavSide: CGFloat = 40
public let muzikoNavIcon: CGFloat = 18
public let muzikoSearchH: CGFloat = 44
#else
public let muzikoNavSide: CGFloat = 36
public let muzikoNavIcon: CGFloat = 16
public let muzikoSearchH: CGFloat = 42
#endif

/// 统一按钮语义变体与尺寸档位（严格对齐 DESIGN.md：primary/secondary/danger/proxy × sm/md/lg）
public enum MuzikoBtnVariant { case primary, secondary, danger, proxy }

public enum MuzikoBtnSize {
    case sm, md, lg
    public var height: CGFloat {
        #if os(iOS)
        switch self { case .sm: return 34; case .md: return 40; case .lg: return 52 }
        #else
        switch self { case .sm: return 32; case .md: return 36; case .lg: return 52 }
        #endif
    }
    var hPad: CGFloat { switch self { case .sm: return 12; case .md: return 15; case .lg: return 24 } }
    public var fontSize: CGFloat { switch self { case .sm: return muzikoNavSide == 40 ? 13 : 12.5; case .md: return 13.5; case .lg: return 15 } }
    var radius: CGFloat { self == .lg ? 17 : height / 2 }
}

/// 统一按钮外观标签（同时供 Button 与 Menu label 复用）
public struct MuzikoBtnLabel: View {
    public let title: String; public let pal: WebPalette
    public var variant: MuzikoBtnVariant; public var size: MuzikoBtnSize
    public var icon: String?; public var iconOnly: Bool; public var active: Bool
    public var tinted: Bool; public var loading: Bool; public var hovered: Bool; public var minWidth: CGFloat?
    @Environment(\.isEnabled) private var isEnabled

    public init(_ title: String, pal: WebPalette, variant: MuzikoBtnVariant = .secondary, size: MuzikoBtnSize = .md, icon: String? = nil, iconOnly: Bool = false, active: Bool = false, tinted: Bool = false, loading: Bool = false, hovered: Bool = false, minWidth: CGFloat? = nil) {
        self.title = title; self.pal = pal; self.variant = variant; self.size = size
        self.icon = icon; self.iconOnly = iconOnly; self.active = active; self.tinted = tinted
        self.loading = loading; self.hovered = hovered; self.minWidth = minWidth
    }

    public var body: some View {
        let hideLabel = iconOnly && icon != nil
        let shape = RoundedRectangle(cornerRadius: size.radius, style: .continuous)
        let isPrimary = (variant == .primary), iconBox: CGFloat = (size == .sm ? 14 : 15)
        let fg: Color = switch variant {
        case .primary: pal.accentFg
        case .danger: pal.danger
        case .proxy: active ? pal.accent : pal.text2
        case .secondary: (active || tinted) ? pal.accent : pal.text
        }
        let fill: Color = isPrimary ? pal.accent : (active ? pal.accentSoft : (hovered ? pal.cardHover : pal.card))
        let stroke: Color = isPrimary ? .clear : (active ? pal.accent.opacity(0.32) : (hovered ? pal.lineStrong : pal.line))
        ZStack {
            HStack(spacing: hideLabel ? 0 : 5) {
                if variant == .proxy {
                    Circle().fill(active ? pal.accent : pal.text3.opacity(0.55)).frame(width: 6, height: 6)
                } else if let icon {
                    MuzikoSymbolView(icon, size: hideLabel ? 16.5 : 15, weight: .medium).frame(width: hideLabel ? nil : iconBox, height: hideLabel ? nil : iconBox)
                }
                if !hideLabel {
                    Text(title).font(.system(size: size.fontSize, weight: .medium)).lineLimit(1)
                }
            }
            .opacity(loading ? 0 : 1)

            if loading {
                #if os(iOS)
                ProgressView().progressViewStyle(.circular).tint(fg).scaleEffect(size == .sm ? 0.72 : 0.84).frame(width: 14, height: 14)
                #else
                ProgressView().progressViewStyle(.circular).controlSize(size == .sm ? .mini : .small).tint(fg).frame(width: 14, height: 14)
                #endif
            }
        }
        .foregroundStyle(fg)
        .padding(.horizontal, hideLabel ? 0 : size.hPad)
        .frame(minWidth: hideLabel ? size.height : minWidth, maxWidth: hideLabel ? size.height : nil, minHeight: size.height, maxHeight: size.height)
        .background(fill, in: shape)
        .overlay(shape.fill(Color.white.opacity(isPrimary && hovered && isEnabled ? 0.16 : 0)))
        .overlay(shape.stroke(stroke, lineWidth: stroke == .clear ? 0 : 1))
        .shadow(color: isPrimary ? pal.accent.opacity(isEnabled ? (hovered ? 0.36 : (size == .sm ? 0.18 : 0.24)) : 0) : (size == .sm ? .clear : pal.shadowColor), radius: isPrimary ? (hovered ? 10 : 8) : 5, y: isPrimary ? 3 : 1)
        .opacity(isEnabled ? 1.0 : 0.38)
        .contentShape(shape)
    }
}

/// 统一文字/图文按钮（对应 DESIGN.md `.btn`）
public struct MuzikoBtn: View {
    public let title: String; public let pal: WebPalette
    public var variant: MuzikoBtnVariant; public var size: MuzikoBtnSize
    public var icon: String?; public var iconOnly: Bool; public var active: Bool
    public var tinted: Bool; public var loading: Bool; public var minWidth: CGFloat?; public let action: () -> Void
    @State private var hovered = false

    public init(_ title: String, pal: WebPalette, variant: MuzikoBtnVariant = .secondary, size: MuzikoBtnSize = .md, icon: String? = nil, iconOnly: Bool = false, active: Bool = false, tinted: Bool = false, loading: Bool = false, minWidth: CGFloat? = nil, action: @escaping () -> Void) {
        self.title = title; self.pal = pal; self.variant = variant; self.size = size
        self.icon = icon; self.iconOnly = iconOnly; self.active = active; self.tinted = tinted
        self.loading = loading; self.minWidth = minWidth; self.action = action
    }

    public var body: some View {
        Button(action: action) {
            MuzikoBtnLabel(title, pal: pal, variant: variant, size: size, icon: icon, iconOnly: iconOnly, active: active, tinted: tinted, loading: loading, hovered: hovered, minWidth: minWidth)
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
        let fill = hovered && isEnabled ? (bg == pal.line ? pal.lineStrong : (bg == .clear || bg == pal.cardHover || bg == pal.subtleCircle ? pal.line : pal.cardHover)) : bg
        let borderColor: Color? = stroke == nil ? nil : (hovered && isEnabled ? pal.lineStrong : stroke)
        Button(action: action) {
            glyph()
                .font(font)
                .foregroundStyle(fg)
                .frame(width: size, height: size)
                .background(fill, in: Circle())
                .overlay(Circle().stroke(borderColor ?? .clear, lineWidth: borderColor == nil ? 0 : 1))
                .opacity(isEnabled ? 1.0 : 0.38)
                .contentShape(Circle())
        }
        .buttonStyle(.muzikoIcon)
        #if os(macOS)
        .onHover { hovered = $0 }
        #endif
    }
}

/// 统一图标视图：仅对实心媒控（避免 SF Symbols 偏粗矮胖）与 4 枚无等价语义图标自绘 Web 24×24 路径，其余复用原生 SF Symbols（统一 .regular 字重）
public struct MuzikoSymbolView: View {
    public let symbol: String
    public let size: CGFloat
    public let weight: Font.Weight

    public init(_ symbol: String, size: CGFloat = 18, weight: Font.Weight = .regular) {
        self.symbol = symbol; self.size = size; self.weight = weight
    }

    private var strokeWidth: CGFloat {
        let base: CGFloat = weight == .light ? 1.35 : (weight == .semibold ? 2.05 : 1.85)
        return max(1.2, base * (size / 24.0))
    }

    public var body: some View {
        switch symbol {
        case "play.fill", "pause.fill", "backward.end.fill", "forward.end.fill", "muziko.grip":
            MuzikoGlyphShape(kind: symbol)
                .fill(.foreground)
                .frame(width: size, height: size)
        case "muziko.music", "muziko.lyrics", "muziko.queue", "muziko.order":
            MuzikoGlyphShape(kind: symbol)
                .stroke(style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round))
                .frame(width: size, height: size)
        default:
            let sfWeight: Font.Weight = weight == .light ? .light : (weight == .semibold ? .medium : .regular)
            Image(systemName: symbol).font(.system(size: max(11, size - 3), weight: sfWeight))
        }
    }

    #if os(iOS)
    @MainActor private static var tabBarImageCache: [String: UIImage] = [:]

    /// 为 iOS 原生 TabView 生成与自绘线框风格一致的模板图（避免系统自动切为实心 `.fill` 或丢失手绘 `muziko.music`）
    @MainActor
    public static func tabBarTemplateImage(for symbol: String) -> UIImage {
        if let cached = tabBarImageCache[symbol] { return cached }
        let canvas = CGSize(width: 26, height: 24)
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        let img = UIGraphicsImageRenderer(size: canvas, format: format).image { r in
            let ctx = r.cgContext
            if symbol == "muziko.music" {
                ctx.addPath(MuzikoGlyphShape(kind: symbol).path(in: CGRect(x: 2, y: 1, width: 22, height: 22)).cgPath)
                ctx.setStrokeColor(UIColor.black.cgColor)
                ctx.setLineWidth(1.75)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.strokePath()
            } else if let sf = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17.5, weight: .regular))?.withTintColor(.black, renderingMode: .alwaysOriginal) {
                let scale = min(24 / max(1, sf.size.width), 21 / max(1, sf.size.height), 1)
                let w = sf.size.width * scale, h = sf.size.height * scale
                sf.draw(in: CGRect(x: (canvas.width - w) * 0.5, y: (canvas.height - h) * 0.5, width: w, height: h))
            }
        }.withRenderingMode(.alwaysTemplate)
        tabBarImageCache[symbol] = img
        return img
    }
    #endif
}

private struct MuzikoGlyphShape: Shape {
    let kind: String

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24.0
        let ox = rect.minX + (rect.width - 24.0 * s) * 0.5
        let oy = rect.minY + (rect.height - 24.0 * s) * 0.5
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        func rc(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: ox + x * s, y: oy + y * s, width: w * s, height: h * s)
        }
        var p = Path()
        switch kind {
        case "play.fill":
            p.move(to: pt(7.5, 5.4))
            p.addCurve(to: pt(9.74, 4.14), control1: pt(7.5, 4.25), control2: pt(8.75, 3.55))
            p.addLine(to: pt(19.94, 10.74))
            p.addCurve(to: pt(19.94, 13.26), control1: pt(20.84, 11.32), control2: pt(20.84, 12.68))
            p.addLine(to: pt(9.74, 19.86))
            p.addCurve(to: pt(7.5, 18.6), control1: pt(8.75, 20.45), control2: pt(7.5, 19.75))
            p.closeSubpath()
        case "pause.fill":
            p.addRoundedRect(in: rc(6, 4.5, 4.2, 15), cornerSize: CGSize(width: 1.6 * s, height: 1.6 * s))
            p.addRoundedRect(in: rc(13.8, 4.5, 4.2, 15), cornerSize: CGSize(width: 1.6 * s, height: 1.6 * s))
        case "backward.end.fill":
            p.addRoundedRect(in: rc(5, 5.5, 2.4, 13), cornerSize: CGSize(width: 1.2 * s, height: 1.2 * s))
            p.move(to: pt(18.5, 6.4))
            p.addCurve(to: pt(16.44, 5.28), control1: pt(18.5, 5.35), control2: pt(17.34, 4.72))
            p.addLine(to: pt(8.84, 10.88))
            p.addCurve(to: pt(8.84, 13.12), control1: pt(8.1, 11.42), control2: pt(8.1, 12.58))
            p.addLine(to: pt(16.44, 18.72))
            p.addCurve(to: pt(18.5, 17.6), control1: pt(17.34, 19.28), control2: pt(18.5, 18.65))
            p.closeSubpath()
        case "forward.end.fill":
            p.addRoundedRect(in: rc(16.6, 5.5, 2.4, 13), cornerSize: CGSize(width: 1.2 * s, height: 1.2 * s))
            p.move(to: pt(5.5, 6.4))
            p.addCurve(to: pt(7.56, 5.28), control1: pt(5.5, 5.35), control2: pt(6.66, 4.72))
            p.addLine(to: pt(15.16, 10.88))
            p.addCurve(to: pt(15.16, 13.12), control1: pt(15.9, 11.42), control2: pt(15.9, 12.58))
            p.addLine(to: pt(7.56, 18.72))
            p.addCurve(to: pt(5.5, 17.6), control1: pt(6.66, 19.28), control2: pt(5.5, 18.65))
            p.closeSubpath()
        case "muziko.lyrics":
            p.addRoundedRect(in: rc(3, 4.5, 18, 15), cornerSize: CGSize(width: 3.2 * s, height: 3.2 * s))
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
        case "muziko.music":
            p.move(to: pt(9.5, 17.5)); p.addLine(to: pt(9.5, 5.8)); p.addLine(to: pt(20, 3.8)); p.addLine(to: pt(20, 15.8))
            p.addEllipse(in: rc(4.1, 14.8, 5.4, 5.4))
            p.addEllipse(in: rc(14.6, 13.1, 5.4, 5.4))
        case "muziko.grip":
            for x: CGFloat in [9, 15] { for y: CGFloat in [6, 12, 18] { p.addEllipse(in: rc(x - 1.5, y - 1.5, 3, 3)) } }
        default: break
        }
        return p
    }
}

public extension MuzikoIconBtn where Glyph == MuzikoSymbolView {
    init(_ symbol: String, pal: WebPalette, size: CGFloat = 34, iconSize: CGFloat = 14, weight: Font.Weight = .regular, active: Bool = false, tint: Color? = nil, bg: Color = .clear, stroke: Color? = nil, action: @escaping () -> Void) {
        let boxSize: CGFloat = iconSize <= 15 ? (iconSize + 4) : (iconSize + 2)
        self.init(pal: pal, size: size, font: .system(size: iconSize, weight: weight), active: active, tint: tint, bg: bg, stroke: stroke, action: action) {
            MuzikoSymbolView(symbol, size: boxSize, weight: active ? .semibold : .regular)
        }
    }
}

public struct MuzikoAutoScroll<Content: View>: View {
    public var bleed: CGFloat
    @ViewBuilder public let content: () -> Content
    public init(bleed: CGFloat = 0, @ViewBuilder content: @escaping () -> Content) {
        self.bleed = bleed
        self.content = content
    }
    public var body: some View {
        ViewThatFits(in: .vertical) {
            content()
            ScrollView(.vertical, showsIndicators: false) { content() }
                .muzikoScrollEdgeDividers(bleed: bleed)
        }
    }
}

struct MuzikoTextEditorCard: View {
    @Binding var text: String
    let placeholder: String
    let pal: WebPalette
    var fontSize: CGFloat = 13
    var minHeight: CGFloat = 80
    var noWrap: Bool = false
    var disabled: Bool = false
    var focused: FocusState<Bool>.Binding? = nil
    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: fontSize, design: .monospaced))
                    .foregroundStyle(pal.text3)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .allowsHitTesting(false)
            }
            #if os(macOS)
            if noWrap {
                MuzikoNoWrapTextView(text: $text, fontSize: fontSize, textColor: NSColor(pal.text), accentColor: NSColor(pal.accent), isEditable: !disabled)
                    .padding(.horizontal, 6).padding(.vertical, 4)
            } else {
                swiftUIEditor
            }
            #else
            if noWrap {
                swiftUIEditor.noWrapEditor(text, size: fontSize)
            } else {
                swiftUIEditor
            }
            #endif
        }
        .frame(minHeight: minHeight, maxHeight: .infinity)
        .overlay(alignment: .top) {
            LinearGradient(colors: [pal.bg, pal.bg.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 12).opacity(text.isEmpty ? 0 : 1).allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [pal.bg.opacity(0), pal.bg], startPoint: .top, endPoint: .bottom)
                .frame(height: 12).opacity(text.isEmpty ? 0 : 1).allowsHitTesting(false)
        }
        .background(pal.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
    }
    @ViewBuilder private var swiftUIEditor: some View {
        let editor = TextEditor(text: $text)
            .font(.system(size: fontSize, design: .monospaced))
            .foregroundStyle(pal.text)
            .scrollContentBackground(.hidden)
            .disabled(disabled)
            .padding(.horizontal, 7).padding(.vertical, 8)
        if let focused { editor.focused(focused) } else { editor }
    }
}

#if os(macOS)
private struct MuzikoNoWrapTextView: NSViewRepresentable {
    @Binding var text: String
    let fontSize: CGFloat
    let textColor: NSColor
    let accentColor: NSColor
    let isEditable: Bool
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MuzikoNoWrapTextView
        init(_ parent: MuzikoNoWrapTextView) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView, tv.string != parent.text else { return }
            parent.text = tv.string
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSScrollView()
        sv.hasVerticalScroller = true; sv.hasHorizontalScroller = true
        sv.autohidesScrollers = true; sv.drawsBackground = false; sv.borderType = .noBorder
        let tv = NSTextView()
        tv.drawsBackground = false; tv.isRichText = false; tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false; tv.isAutomaticDashSubstitutionEnabled = false; tv.isAutomaticTextReplacementEnabled = false
        tv.isHorizontallyResizable = true; tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width, .height]
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = tv.maxSize
        tv.textContainerInset = NSSize(width: 4, height: 8)
        tv.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        tv.textColor = textColor; tv.insertionPointColor = accentColor
        tv.isEditable = isEditable; tv.string = text; tv.delegate = context.coordinator
        sv.documentView = tv
        return sv
    }
    func updateNSView(_ sv: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = sv.documentView as? NSTextView else { return }
        if tv.string != text { tv.string = text }
        if tv.isEditable != isEditable { tv.isEditable = isEditable }
        tv.textColor = textColor; tv.insertionPointColor = accentColor
    }
}
#endif

private struct MuzikoScrollEdgeDividersModifier: ViewModifier {
    let color: Color
    let bleed: CGFloat
    @State private var edges: UInt8 = 0

    private func edgeLine(_ visible: Bool) -> some View {
        Rectangle().fill(color).frame(height: 1).padding(.horizontal, -bleed)
            .opacity(visible ? 1 : 0)
            .animation(.easeOut(duration: 0.16), value: visible)
            .allowsHitTesting(false)
    }

    func body(content: Content) -> some View {
        if #available(macOS 15.0, iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: UInt8.self) { geo in
                    let maxY = geo.contentSize.height + geo.contentInsets.top + geo.contentInsets.bottom - geo.containerSize.height
                    let y = geo.contentOffset.y + geo.contentInsets.top
                    return (maxY > 2 && y > 2 ? 1 : 0) | (maxY > 2 && y < maxY - 2 ? 2 : 0)
                } action: { _, v in
                    if edges != v { edges = v }
                }
                .overlay(alignment: .top) { edgeLine((edges & 1) != 0) }
                .overlay(alignment: .bottom) { edgeLine((edges & 2) != 0) }
        } else {
            content
        }
    }
}

extension View {
    func muzikoScrollEdgeDividers(color: Color = Color.primary.opacity(0.085), bleed: CGFloat = 0) -> some View {
        modifier(MuzikoScrollEdgeDividersModifier(color: color, bleed: bleed))
    }

    func muzikoInsetCard(pal: WebPalette, radius: CGFloat = 14) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self.background(pal.bg, in: shape).overlay(shape.stroke(pal.line, lineWidth: 1))
    }

    @ViewBuilder
    func muzikoModalCard(pal: WebPalette, state: AppState, fillHeight: Bool = false) -> some View {
        #if os(macOS)
        self.frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .top)
            .background(pal.card)
            .preferredColorScheme(state.resolvedPreferredColorScheme)
            .tint(pal.accent)
        #else
        self.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(pal.card.ignoresSafeArea())
            .preferredColorScheme(state.resolvedPreferredColorScheme)
            .tint(pal.accent)
        #endif
    }
}

/// 跨 Apple 端统一分段对话框外壳（macOS 居中分段胶囊 + 等高内容区，iOS 顶栏关闭 + 全高内容区）
struct MuzikoTabbedDialog<Content: View>: View {
    let tabs: [MuzikoSegmentBar.Item]
    let fallbackTitle: String
    let pal: WebPalette
    let state: AppState
    var tabHeight: CGFloat = 388
    var scrollPadding: CGFloat? = nil
    var tabsDisabled: Bool = false
    var closeDisabled: Bool = false
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    init(tabs: [MuzikoSegmentBar.Item], fallbackTitle: String, pal: WebPalette, state: AppState, tabHeight: CGFloat = 388, scrollPadding: CGFloat? = nil, tabsDisabled: Bool = false, closeDisabled: Bool = false, onClose: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.tabs = tabs; self.fallbackTitle = fallbackTitle; self.pal = pal; self.state = state
        self.tabHeight = tabHeight; self.scrollPadding = scrollPadding; self.tabsDisabled = tabsDisabled
        self.closeDisabled = closeDisabled; self.onClose = onClose; self.content = content
    }

    init(tabs: [(title: String, isActive: Bool, action: () -> Void)], fallbackTitle: String, pal: WebPalette, state: AppState, tabHeight: CGFloat = 388, scrollPadding: CGFloat? = nil, tabsDisabled: Bool = false, closeDisabled: Bool = false, onClose: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.init(tabs: tabs.map { MuzikoSegmentBar.Item(title: $0.title, isActive: $0.isActive, action: $0.action) }, fallbackTitle: fallbackTitle, pal: pal, state: state, tabHeight: tabHeight, scrollPadding: scrollPadding, tabsDisabled: tabsDisabled, closeDisabled: closeDisabled, onClose: onClose, content: content)
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            MuzikoModalHeader(pal: pal, closeDisabled: closeDisabled, onClose: onClose) {
                if tabs.count > 1 {
                    MuzikoSegmentBar(items: tabs, pal: pal, scrollPadding: 0)
                        .disabled(tabsDisabled)
                } else {
                    Text(fallbackTitle).font(.system(size: 17, weight: .bold)).foregroundStyle(pal.text).lineLimit(1).frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, scrollPadding ?? 22).padding(.top, 18).padding(.bottom, 12)
            #else
            if tabs.count > 1 {
                MuzikoSegmentBar(items: tabs, pal: pal, style: .bar, scrollPadding: scrollPadding)
                    .disabled(tabsDisabled)
                    .padding(.horizontal, scrollPadding == nil ? 22 : 0).padding(.top, 14).padding(.bottom, 12)
                    .zIndex(2)
            }
            #endif
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                #if os(macOS)
                .frame(height: tabHeight, alignment: .top)
                #endif
                .clipped()
        }
        #if os(macOS)
        .muzikoModalCard(pal: pal, state: state, fillHeight: false)
        #else
        .muzikoModalCard(pal: pal, state: state, fillHeight: true)
        #endif
    }
}

private struct MuzikoToastPillView: View {
    let text: String
    let isError: Bool
    let pal: WebPalette
    let onTap: (() -> Void)?
    var body: some View {
        Text(text)
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(isError ? Color.white : pal.bg)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18).padding(.vertical, 9)
            .frame(minHeight: 38)
            .background(isError ? pal.danger : pal.text, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            .shadow(color: pal.shadowColor, radius: 12, y: 4)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
            .onTapGesture { onTap?() }
    }
}

#if os(macOS)
private func clampWindowOrigin(centerOf rect: NSRect, size: NSSize, in screen: NSScreen?, margin: CGFloat) -> NSPoint {
    var x = rect.midX - size.width * 0.5, y = rect.midY - size.height * 0.5
    if let vf = (screen ?? NSScreen.main)?.visibleFrame {
        x = min(max(x, vf.minX + margin), max(vf.minX + margin, vf.maxX - size.width - margin))
        y = min(max(y, vf.minY + margin), max(vf.minY + margin, vf.maxY - size.height - margin))
    }
    return NSPoint(x: round(x), y: round(y))
}

private final class MacDialogWindow: NSWindow {
    var isBusy = false
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { if isBusy { NSSound.beep() } else { close() } }
}

@MainActor
final class MacDialogHandle {
    private weak var window: MacDialogWindow?
    let width: CGFloat
    let maxContentHeight: CGFloat
    fileprivate init(window: MacDialogWindow, width: CGFloat, maxContentHeight: CGFloat) {
        self.window = window; self.width = width; self.maxContentHeight = maxContentHeight
    }
    func close() { window?.close() }
    func setBusy(_ busy: Bool) { window?.isBusy = busy }
}

@MainActor
final class MacDialogHost: NSObject, NSWindowDelegate {
    static let shared = MacDialogHost()
    private var windows: [String: MacDialogWindow] = [:]
    private var stack: [MacDialogWindow] = []
    private var blockMonitor: Any?

    var hasOpenDialog: Bool { !stack.isEmpty }
    var topWindow: NSWindow? { stack.last }

    @discardableResult
    func closeTopDialog() -> Bool {
        guard let top = stack.last, top.isVisible else { return false }
        if top.isBusy { NSSound.beep(); return true }
        top.performClose(nil)
        return true
    }

    private func syncBlockMonitor() {
        if stack.isEmpty {
            if let m = blockMonitor { NSEvent.removeMonitor(m); blockMonitor = nil }
            return
        }
        guard blockMonitor == nil else { return }
        blockMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
            guard let top = self?.stack.last, top.isVisible else { return e }
            if e.type == .otherMouseDown && e.buttonNumber == 3 { return e }
            if let w = e.window, w !== top, w.parent !== top, w.sheetParent !== top, w.level == .normal {
                NSSound.beep(); top.makeKeyAndOrderFront(nil); return nil
            }
            return e
        }
    }

    private func centerDialog(_ win: NSWindow, on parent: NSWindow?) {
        if let p = parent {
            let rect = p.convertToScreen(p.contentLayoutRect)
            win.setFrameOrigin(clampWindowOrigin(centerOf: rect, size: win.frame.size, in: p.screen, margin: 12))
        } else {
            win.center()
        }
    }

    func present<V: View>(id: String, title: String, width: CGFloat, @ViewBuilder content: (MacDialogHandle) -> V) {
        if let existing = windows[id], existing.isVisible {
            let target = stack.last ?? existing
            if target !== existing { NSSound.beep() }
            target.makeKeyAndOrderFront(nil)
            return
        }
        let appMain = NSApp.windows.first { !($0 is MacDialogWindow) && $0.isVisible && $0.styleMask.contains(.titled) && $0.sheetParent == nil } ?? NSApp.mainWindow
        let parent = stack.last ?? appMain
        let pRect = parent.map { $0.convertToScreen($0.contentLayoutRect) }
        let vis = (parent?.screen ?? NSScreen.main)?.visibleFrame
        let useParent = (pRect?.height ?? 0) >= 360
        let boundW = min(useParent ? pRect!.width : (vis?.width ?? width), vis?.width ?? .greatestFiniteMagnitude)
        let boundH = min(useParent ? pRect!.height : (vis?.height ?? 720), vis?.height ?? .greatestFiniteMagnitude)
        let targetW = min(width, max(320, floor(boundW - 24)))
        let maxFrameH = max(240, floor(boundH - 16))
        let win = MacDialogWindow(contentRect: NSRect(x: 0, y: 0, width: targetW, height: min(360, maxFrameH)), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = title; win.isReleasedWhenClosed = false; win.delegate = self
        win.standardWindowButton(.miniaturizeButton)?.isHidden = true
        win.standardWindowButton(.zoomButton)?.isHidden = true
        win.appearance = parent?.appearance ?? appMain?.appearance
        if let bg = parent?.backgroundColor ?? appMain?.backgroundColor { win.backgroundColor = bg }
        let titleBarH = max(28, ceil(win.frame.height - win.contentLayoutRect.height))
        let maxContentH = max(160, maxFrameH - titleBarH)
        let bodyView = content(MacDialogHandle(window: win, width: targetW, maxContentHeight: maxContentH))
        let measured = ceil(NSHostingController(rootView: bodyView.frame(width: targetW)).sizeThatFits(in: CGSize(width: targetW, height: .greatestFiniteMagnitude)).height)
        let targetH = min(maxContentH, max(120, measured))
        let root: AnyView = measured > maxContentH
            ? AnyView(ScrollView(.vertical, showsIndicators: true) { bodyView }.muzikoScrollEdgeDividers().frame(width: targetW, height: targetH))
            : AnyView(bodyView.frame(width: targetW).background(GeometryReader { [weak self, weak win] geo in
                Color.clear.onValueChange(of: ceil(geo.size.height)) { newH in
                    let clamped = min(maxContentH, max(120, newH))
                    guard let win, clamped > 0, abs(clamped - win.contentLayoutRect.height) >= 1 else { return }
                    DispatchQueue.main.async {
                        guard let self, win.isVisible, abs(clamped - win.contentLayoutRect.height) >= 1 else { return }
                        win.setContentSize(NSSize(width: targetW, height: clamped))
                        self.centerDialog(win, on: win.parent)
                    }
                }
            }))
        let hc = NSHostingController(rootView: root)
        if #available(macOS 13.0, *) { hc.sizingOptions = [] }
        win.contentViewController = hc
        win.maxSize = NSSize(width: targetW, height: maxFrameH)
        win.setContentSize(NSSize(width: targetW, height: targetH))
        centerDialog(win, on: parent)
        parent?.addChildWindow(win, ordered: .above)
        windows[id] = win; stack.append(win); syncBlockMonitor()
        win.makeKeyAndOrderFront(nil)
        MacToastHost.shared.reposition()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let dw = sender as? MacDialogWindow, dw.isBusy { NSSound.beep(); return false }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? MacDialogWindow else { return }
        let parent = win.parent
        parent?.removeChildWindow(win)
        win.contentViewController = nil
        windows = windows.filter { $0.value !== win }
        stack.removeAll { $0 === win }
        syncBlockMonitor()
        (stack.last ?? parent ?? NSApp.mainWindow)?.makeKeyAndOrderFront(nil)
        MacToastHost.shared.reposition()
    }
}

@MainActor
enum MacDialogRouter {
    private static var settingsOpening = false
    private static var sourcesOpening = false
    private static func show<V: View>(_ id: String, _ title: String, w: CGFloat, state: AppState, @ViewBuilder _ body: (MacDialogHandle) -> V) {
        MacDialogHost.shared.present(id: id, title: title, width: w) { body($0).environmentObject(state) }
    }
    static func presentSettings(state: AppState, player: PlaybackManager, onPickMusicFolder: @escaping () -> Void) {
        guard !settingsOpening else { return }
        settingsOpening = true
        Task { @MainActor in
            let initialAbout = await fetchAboutRows()
            settingsOpening = false
            show("settings", tr("偏好设置", "Settings"), w: 600, state: state) { _ in SettingsView(onPickMusicFolder: onPickMusicFolder, initialAboutRows: initialAbout).environmentObject(player) }
        }
    }
    private static func tabbedH(_ h: MacDialogHandle, fill: Bool = false) -> CGFloat {
        let avail = max(220, h.maxContentHeight - 62)
        return fill ? avail : min(438, avail)
    }
    static func presentVIP(state: AppState, player: PlaybackManager) {
        show("vip", tr("平台账号", "Accounts"), w: 500, state: state) { h in AppleVIPSheet(isCompact: h.width < 420, tabHeight: tabbedH(h), onBusyChange: h.setBusy, onClose: h.close) }
    }
    static func presentAddToPlaylist(track: TrackItem?, pal: WebPalette, state: AppState, onCreated: ((PlaylistInfo) -> Void)? = nil) {
        show(track == nil ? "new_playlist" : "add_playlist", track == nil ? tr("新建歌单", "New Playlist") : tr("加入歌单", "Add to Playlist"), w: 420, state: state) { h in AddToPlaylistModal(pal: pal, track: track, onBusyChange: h.setBusy, onCreated: onCreated, onClose: h.close) }
    }
    static func presentTrackInfo(track: TrackItem, pal: WebPalette, state: AppState, player: PlaybackManager) {
        show("track_info", tr("曲目详情", "Track Info"), w: 500, state: state) { h in
            TrackInfoSheet(pal: pal, track: track, playbackURL: player.currentTrack?.key == track.key ? player.currentPlaybackURL : "", isProxied: player.currentTrack?.key == track.key && player.isProxied, quality: player.currentTrack?.key == track.key ? player.audioQuality : nil, onCopy: { state.showToast(tr("已复制", "Copied")) }, onClose: h.close)
        }
    }
    static func presentSwitchCore(state: AppState) {
        show("switch_core", tr("切换核心服务", "Switch Core Service"), w: 460, state: state) { h in SwitchRemoteCoreSheet(initialURL: state.features.remoteURL, onBusyChange: h.setBusy, onSuccess: h.close, onClose: h.close) }
    }
    static func presentSources(state: AppState) {
        guard !sourcesOpening else { return }
        sourcesOpening = true
        Task { @MainActor in
            defer { sourcesOpening = false }
            if let initial = await fetchSourcesOrToast(state: state) {
                show("sources", tr("动态音源", "Sources"), w: 500, state: state) { h in SourcesManageSheet(initial: initial, tabHeight: tabbedH(h, fill: true), onBusyChange: h.setBusy, onClose: h.close) }
            }
        }
    }
    static func presentTransfer(kind: String, state: AppState) {
        show("transfer_" + kind, DataTransferSheet.windowTitle(for: kind), w: 500, state: state) { h in DataTransferSheet(kind: kind, initialTab: .qr, tabHeight: tabbedH(h), onBusyChange: h.setBusy, onClose: h.close) }
    }
    static func presentUpdate(result: UpdateCheckResult, state: AppState) {
        show("update", tr("发现新版本", "Update Available"), w: 500, state: state) { h in UpdateSheet(result: result, maxNotesHeight: max(120, h.maxContentHeight - 236), onBusyChange: h.setBusy, onClose: h.close) }
    }
}

@MainActor
final class MacToastHost {
    static let shared = MacToastHost()
    private var panel: NSPanel?
    private var observers: [NSObjectProtocol] = []
    private var currentMessage: String?

    private func ensureObservers() {
        guard observers.isEmpty else { return }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.reposition() } })
        }
    }

    private func anchorWindow() -> NSWindow? {
        if let top = MacDialogHost.shared.topWindow, top.isVisible { return top }
        if let key = NSApp.keyWindow, key !== panel, key.isVisible, key.styleMask.contains(.titled) { return key }
        if let main = NSApp.mainWindow, main !== panel, main.isVisible { return main }
        return NSApp.windows.first { $0 !== panel && $0.isVisible && $0.styleMask.contains(.titled) }
    }

    func update(message: String?, isError: Bool, persist: Bool, pushing: Bool, pal: WebPalette, theme: MuzikoWebTheme, onDismiss: @escaping () -> Void) {
        currentMessage = message
        guard let message, !message.isEmpty else { hide(); return }
        ensureObservers()
        let p = panel ?? {
            let c = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 64), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            c.isOpaque = false; c.backgroundColor = .clear; c.hasShadow = false
            c.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 10)
            c.worksWhenModal = true; c.hidesOnDeactivate = true; c.isReleasedWhenClosed = false
            c.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel = c; return c
        }()
        p.appearance = theme.isAuto ? nil : NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        p.ignoresMouseEvents = pushing
        let maxPillW = max(220, min(460, (anchorWindow()?.frame.width ?? 520) - 32))
        let pill = MuzikoToastPillView(text: persist && !pushing ? "\(message)  ×" : message, isError: isError, pal: pal, onTap: pushing ? nil : onDismiss).padding(16).frame(maxWidth: maxPillW)
        let hc = NSHostingController(rootView: pill)
        if #available(macOS 13.0, *) { hc.sizingOptions = [] }
        let fit = hc.sizeThatFits(in: CGSize(width: maxPillW + 32, height: .greatestFiniteMagnitude))
        p.contentViewController = hc
        p.setContentSize(NSSize(width: min(maxPillW + 32, max(120, ceil(fit.width))), height: max(56, ceil(fit.height))))
        position(panel: p)
        if !p.isVisible {
            p.alphaValue = 0; p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 }
        } else {
            p.alphaValue = 1; p.orderFrontRegardless()
        }
    }

    func reposition() {
        guard currentMessage != nil, let p = panel, p.isVisible else { return }
        position(panel: p); p.orderFrontRegardless()
    }

    private func position(panel p: NSPanel) {
        guard let anchor = anchorWindow() else { return }
        p.setFrameOrigin(clampWindowOrigin(centerOf: anchor.convertToScreen(anchor.contentLayoutRect), size: p.frame.size, in: anchor.screen, margin: 8))
    }

    func hide() {
        currentMessage = nil
        guard let p = panel, p.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; p.animator().alphaValue = 0 }) { [weak p] in
            Task { @MainActor in if self.currentMessage == nil { p?.orderOut(nil) } }
        }
    }
}
#elseif os(iOS)
private final class IOSToastPassThroughWindow: UIWindow {
    var allowTap = true
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard allowTap, let v = super.hitTest(point, with: event), v !== self, v !== rootViewController?.view else { return nil }
        return v
    }
}

@MainActor
final class IOSToastHost {
    static let shared = IOSToastHost()
    private var window: IOSToastPassThroughWindow?
    private var hostVC: UIHostingController<MuzikoToastPillView>?
    private var currentMessage: String?

    func update(message: String?, isError: Bool, persist: Bool, pushing: Bool, pal: WebPalette, theme: MuzikoWebTheme, onDismiss: @escaping () -> Void) {
        currentMessage = message
        guard let message, !message.isEmpty else { hide(); return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first(where: { $0.activationState == .foregroundInactive }) ?? scenes.first else { return }
        let w: IOSToastPassThroughWindow
        if let existing = window, existing.windowScene === scene { w = existing } else {
            window?.isHidden = true
            let c = IOSToastPassThroughWindow(windowScene: scene)
            c.windowLevel = .alert + 1; c.backgroundColor = .clear; c.isUserInteractionEnabled = true
            let root = UIViewController(); root.view.backgroundColor = .clear; c.rootViewController = root
            window = c; hostVC = nil; w = c
        }
        w.overrideUserInterfaceStyle = theme.isAuto ? .unspecified : (theme.isDark ? .dark : .light)
        w.allowTap = !pushing
        let pill = MuzikoToastPillView(text: persist && !pushing ? "\(message)  ×" : message, isError: isError, pal: pal, onTap: pushing ? nil : onDismiss)
        if let hc = hostVC {
            hc.rootView = pill; hc.view.invalidateIntrinsicContentSize()
        } else if let root = w.rootViewController {
            let hc = UIHostingController(rootView: pill)
            hc.view.backgroundColor = .clear; hc.view.translatesAutoresizingMaskIntoConstraints = false
            root.addChild(hc); root.view.addSubview(hc.view)
            NSLayoutConstraint.activate([
                hc.view.centerXAnchor.constraint(equalTo: root.view.centerXAnchor),
                hc.view.centerYAnchor.constraint(equalTo: root.view.centerYAnchor),
                hc.view.widthAnchor.constraint(lessThanOrEqualTo: root.view.widthAnchor, constant: -48)
            ])
            hc.didMove(toParent: root); hostVC = hc
        }
        if w.isHidden { w.alpha = 0; w.isHidden = false; UIView.animate(withDuration: 0.16) { w.alpha = 1 } } else { w.alpha = 1 }
    }

    func hide() {
        currentMessage = nil
        guard let w = window, !w.isHidden else { return }
        UIView.animate(withDuration: 0.12, animations: { w.alpha = 0 }) { _ in
            Task { @MainActor in if self.currentMessage == nil { w.isHidden = true } }
        }
    }
}
#endif

enum MuzikoHapticStyle { case light, medium }

@MainActor @inline(__always)
func muzikoHaptic(_ style: MuzikoHapticStyle = .light) {
    #if os(iOS)
    UIImpactFeedbackGenerator(style: style == .medium ? .medium : .light).impactOccurred()
    #endif
}
