import Foundation

/// 统一中英双语判定（与 Web 端 IS_ZH / tr(zh, en) 对齐）：
/// 优先响应环境变量 MUZIKO_LANG（en / zh），其次跟随系统首语言（含 -AppleLanguages 启动参数）。
public enum MuzikoL10n {
    public static let isZh: Bool = {
        if let env = ProcessInfo.processInfo.environment["MUZIKO_LANG"]?.lowercased(), !env.isEmpty {
            if env == "en" || env.hasPrefix("en-") || env.hasPrefix("en_") { return false }
            if env == "zh" || env.hasPrefix("zh-") || env.hasPrefix("zh_") { return true }
        }
        guard let first = Locale.preferredLanguages.first?.lowercased() else { return true }
        return first.hasPrefix("zh")
    }()

    public static var langCode: String { isZh ? "zh" : "en" }
}

@inline(__always)
public func tr(_ zh: String, _ en: String) -> String {
    MuzikoL10n.isZh ? zh : en
}
