#pragma once

#include "ui/icons.hpp"

#include <d2d1_1.h>
#include <dwrite_1.h>
#include <windows.h>
#include <wrl/client.h>

#include <string>

namespace muziko {

struct ThemePalette {
  std::string id;
  bool is_dark = false;
  D2D1_COLOR_F bg{};
  D2D1_COLOR_F surface{};
  D2D1_COLOR_F surface_hover{};
  D2D1_COLOR_F card{};
  D2D1_COLOR_F border{};
  D2D1_COLOR_F text_primary{};
  D2D1_COLOR_F text_secondary{};
  D2D1_COLOR_F accent{};
  D2D1_COLOR_F accent_soft{};
  D2D1_COLOR_F danger{};
  D2D1_COLOR_F lyric_active{};
};

inline D2D1_COLOR_F rgba(uint32_t rgb, float a = 1.0f) {
  return D2D1::ColorF(((rgb >> 16) & 0xFF) / 255.0f,
                      ((rgb >> 8) & 0xFF) / 255.0f,
                      (rgb & 0xFF) / 255.0f, a);
}

inline bool make_text_format(IDWriteFactory1* dwrite, DWRITE_FONT_WEIGHT weight, float size,
                             bool center, bool ellipsis,
                             Microsoft::WRL::ComPtr<IDWriteTextFormat>& out) {
  if (out) return true;
  if (FAILED(dwrite->CreateTextFormat(L"Microsoft YaHei UI", nullptr, weight,
                                      DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                      size, L"zh-CN", out.GetAddressOf())) || !out) {
    return false;
  }
  if (center) {
    out->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
    out->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
  }
  if (ellipsis) {
    out->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
    DWRITE_TRIMMING trim{DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0};
    Microsoft::WRL::ComPtr<IDWriteInlineObject> sign;
    dwrite->CreateEllipsisTrimmingSign(out.Get(), sign.GetAddressOf());
    out->SetTrimming(&trim, sign.Get());
  }
  return true;
}

inline bool system_prefers_dark_mode() {
  DWORD value = 1;
  DWORD size = sizeof(value);
  LSTATUS st = RegGetValueW(
      HKEY_CURRENT_USER,
      L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
      L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &value, &size);
  if (st == ERROR_SUCCESS) return value == 0;
  return false;
}

/// 主题 id 与 Web/Android/Apple 一致：auto | porcelain | glass | paper | obsidian | slate。
inline ThemePalette resolve_theme(const std::string& name) {
  std::string effective = name;
  if (effective.empty() || effective == "auto") {
    effective = system_prefers_dark_mode() ? "obsidian" : "porcelain";
  }

  auto finish = [](ThemePalette p) {
    p.lyric_active = D2D1::ColorF((p.text_primary.r + p.accent.r) * 0.5f,
                                  (p.text_primary.g + p.accent.g) * 0.5f,
                                  (p.text_primary.b + p.accent.b) * 0.5f, 1.0f);
    return p;
  };
  if (effective == "glass") {
    return finish(ThemePalette{
        "glass", false,
        rgba(0xEEF2F8), rgba(0xFFFFFF, 0.94f), rgba(0xEEF2F9),
        rgba(0xFFFFFF), rgba(0x0F172A, 0.08f),
        rgba(0x111827), rgba(0x4B5563),
        rgba(0x0071E3), rgba(0x0071E3, 0.10f), rgba(0xDC2626)});
  }
  if (effective == "paper") {
    return finish(ThemePalette{
        "paper", false,
        rgba(0xF1EBE0), rgba(0xFAF6EE), rgba(0xEEE6D8),
        rgba(0xFAF6EE), rgba(0x2C2218, 0.085f),
        rgba(0x262018), rgba(0x6A5D4F),
        rgba(0x9A4A1A), rgba(0x9A4A1A, 0.11f), rgba(0xDC2626)});
  }
  if (effective == "obsidian") {
    return finish(ThemePalette{
        "obsidian", true,
        rgba(0x0A0A0C), rgba(0x151519), rgba(0x1E1E24),
        rgba(0x151519), rgba(0xFFFFFF, 0.085f),
        rgba(0xF5F5F7), rgba(0x9B9BA6),
        rgba(0xFA2D48), rgba(0xFA2D48, 0.16f), rgba(0xF87171)});
  }
  if (effective == "slate") {
    return finish(ThemePalette{
        "slate", true,
        rgba(0x0B1018), rgba(0x131B26), rgba(0x1C2737),
        rgba(0x131B26), rgba(0xE2ECF8, 0.085f),
        rgba(0xEEF4FB), rgba(0x8FA1B9),
        rgba(0x5B9BFF), rgba(0x5B9BFF, 0.16f), rgba(0xF87171)});
  }
  // default: porcelain (瓷白，与 Web / macOS 主色调对齐)
  return finish(ThemePalette{
      "porcelain", false,
      rgba(0xF5F5F7), rgba(0xFFFFFF), rgba(0xF2F3F7),
      rgba(0xFFFFFF), rgba(0x1D1D1F, 0.08f),
      rgba(0x1D1D1F), rgba(0x5C5F6A),
      rgba(0xFA233B), rgba(0xFA233B, 0.10f), rgba(0xDC2626)});
}

/// 无封面时按内容类型绘制统一 24×24 语义图标（播客麦克风 / 电台电波 / 音乐双音符）。
inline void draw_cover_placeholder(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* brush,
                                   const IconRenderer& icons, D2D1_RECT_F rc, float radius,
                                   const std::string& kind, const ThemePalette& theme, bool surface_bg = false) {
  brush->SetColor(surface_bg ? theme.surface : theme.border);
  dc->FillRoundedRectangle(D2D1::RoundedRect(rc, radius, radius), brush);
  if (surface_bg) {
    brush->SetColor(theme.border);
    dc->DrawRoundedRectangle(D2D1::RoundedRect(rc, radius, radius), brush, 1.0f);
  }
  IconKind ik = (kind == "podcast" || kind == "podcast_feed")
                    ? IconKind::Podcast
                    : (kind == "radio" ? IconKind::Radio : IconKind::Music);
  brush->SetColor(theme.text_secondary);
  icons.draw(dc, brush, rc, ik, (rc.right - rc.left) * 0.46f, surface_bg ? 1.35f : 1.85f);
}

}  // namespace muziko
