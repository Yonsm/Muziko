package org.muziko.player

import java.util.Locale

/**
 * 统一中英双语判定（与 Web 端 IS_ZH / Apple 端 MuzikoL10n 对齐）：
 * 跟随系统当前首语言，中文返回 true，其余语言展示英文。
 */
object MuzikoL10n {
    val isZh: Boolean
        get() = Locale.getDefault().language.lowercase(Locale.ROOT).startsWith("zh")

    val langCode: String
        get() = if (isZh) "zh" else "en"
}

internal inline fun tr(zh: String, en: String): String =
    if (MuzikoL10n.isZh) zh else en
