#include "ui/dialogs.hpp"
#include "core/muziko_bridge.hpp"
#include "core/muziko_client.hpp"

#include <bcrypt.h>
#include <commctrl.h>
#include <dwmapi.h>
#include <richedit.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <wincodec.h>
#include <winhttp.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstring>
#include <cwchar>
#include <filesystem>
#include <fstream>
#include <future>
#include <memory>
#include <mutex>
#include <sstream>
#include <thread>
#include <utility>
#include <vector>

namespace muziko::dialogs {

namespace {

// ============================================================================
// 全局弹窗主题色板与 GDI 自绘辅助
// ============================================================================

std::mutex& dialog_theme_mutex() {
  static std::mutex mu;
  return mu;
}

ThemePalette& dialog_theme_storage() {
  static ThemePalette pal;
  return pal;
}

bool& dialog_theme_initialized() {
  static bool init = false;
  return init;
}

inline BYTE clamp_byte(float v) {
  int i = static_cast<int>(std::lround(std::clamp(v, 0.0f, 1.0f) * 255.0f));
  return static_cast<BYTE>(std::clamp(i, 0, 255));
}

inline COLORREF to_colorref(const D2D1_COLOR_F& c) {
  return RGB(clamp_byte(c.r), clamp_byte(c.g), clamp_byte(c.b));
}

inline COLORREF blend_colorref(const D2D1_COLOR_F& fg, const D2D1_COLOR_F& bg) {
  float a = std::clamp(fg.a, 0.0f, 1.0f);
  float r = fg.r * a + bg.r * (1.0f - a);
  float g = fg.g * a + bg.g * (1.0f - a);
  float b = fg.b * a + bg.b * (1.0f - a);
  return RGB(clamp_byte(r), clamp_byte(g), clamp_byte(b));
}

inline COLORREF mix_colorref(COLORREF a, COLORREF b, float t) {
  t = std::clamp(t, 0.0f, 1.0f);
  int r = static_cast<int>(std::lround(GetRValue(a) * (1.0f - t) + GetRValue(b) * t));
  int g = static_cast<int>(std::lround(GetGValue(a) * (1.0f - t) + GetGValue(b) * t));
  int bl = static_cast<int>(std::lround(GetBValue(a) * (1.0f - t) + GetBValue(b) * t));
  return RGB(std::clamp(r, 0, 255), std::clamp(g, 0, 255), std::clamp(bl, 0, 255));
}

struct DialogThemeGdi {
  bool is_dark = false;
  COLORREF bg = RGB(245, 245, 247);
  COLORREF surface = RGB(255, 255, 255);
  COLORREF card = RGB(255, 255, 255);
  COLORREF hover = RGB(242, 243, 247);
  COLORREF border = RGB(226, 226, 230);
  COLORREF text = RGB(29, 29, 31);
  COLORREF text_sec = RGB(92, 95, 106);
  COLORREF accent = RGB(250, 35, 59);
  COLORREF accent_soft = RGB(252, 232, 236);
  COLORREF danger = RGB(220, 38, 38);
  COLORREF danger_soft = RGB(252, 232, 232);
  COLORREF on_accent = RGB(255, 255, 255);

  HBRUSH br_bg = nullptr;
  HBRUSH br_surface = nullptr;
  HBRUSH br_card = nullptr;
  HBRUSH br_hover = nullptr;
  HBRUSH br_accent = nullptr;
  HBRUSH br_accent_soft = nullptr;
  HBRUSH br_border = nullptr;

  DialogThemeGdi() = default;
  ~DialogThemeGdi() { release(); }
  DialogThemeGdi(const DialogThemeGdi&) = delete;
  DialogThemeGdi& operator=(const DialogThemeGdi&) = delete;

  void release() {
    auto del = [](HBRUSH& b) {
      if (b) {
        DeleteObject(b);
        b = nullptr;
      }
    };
    del(br_bg);
    del(br_surface);
    del(br_card);
    del(br_hover);
    del(br_accent);
    del(br_accent_soft);
    del(br_border);
  }

  void rebuild(const ThemePalette& pal) {
    release();
    is_dark = pal.is_dark;
    bg = to_colorref(pal.bg);
    surface = blend_colorref(pal.surface, pal.bg);
    card = blend_colorref(pal.card, pal.bg);
    hover = blend_colorref(pal.surface_hover, pal.bg);
    border = blend_colorref(pal.border, pal.card);
    text = to_colorref(pal.text_primary);
    text_sec = to_colorref(pal.text_secondary);
    accent = to_colorref(pal.accent);
    accent_soft = blend_colorref(pal.accent_soft, pal.card);
    danger = to_colorref(pal.danger);
    danger_soft = mix_colorref(card, danger, is_dark ? 0.18f : 0.10f);
    on_accent = RGB(255, 255, 255);

    br_bg = CreateSolidBrush(bg);
    br_surface = CreateSolidBrush(surface);
    br_card = CreateSolidBrush(card);
    br_hover = CreateSolidBrush(hover);
    br_accent = CreateSolidBrush(accent);
    br_accent_soft = CreateSolidBrush(accent_soft);
    br_border = CreateSolidBrush(border);
  }
};

void apply_dark_titlebar(HWND hwnd, bool is_dark) {
  if (!hwnd) return;
  BOOL dark = is_dark ? TRUE : FALSE;
  if (FAILED(DwmSetWindowAttribute(hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof(dark)))) {
    DwmSetWindowAttribute(hwnd, 19 /* pre-20H1 dark mode */, &dark, sizeof(dark));
  }
}

int scale_px(int dip, UINT dpi) {
  return MulDiv(dip, static_cast<int>(dpi ? dpi : 96), 96);
}

HFONT make_ui_font(int dip_size, UINT dpi, int weight = FW_NORMAL, bool underline = false) {
  return CreateFontW(-scale_px(dip_size, dpi), 0, 0, 0, weight, FALSE, underline ? TRUE : FALSE, FALSE,
                     DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                     CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_SWISS,
                     L"Microsoft YaHei UI");
}

enum class BtnStyle {
  Primary,
  Secondary,
  Danger,
  Pill,
  Link,
  Subtle,
};

void draw_round_box(HDC hdc, const RECT& rc, int radius, COLORREF fill, COLORREF stroke, int stroke_w = 1) {
  HBRUSH br = CreateSolidBrush(fill);
  HPEN pen = stroke_w > 0 ? CreatePen(PS_SOLID, stroke_w, stroke) : static_cast<HPEN>(GetStockObject(NULL_PEN));
  HGDIOBJ old_br = SelectObject(hdc, br);
  HGDIOBJ old_pen = SelectObject(hdc, pen);
  RoundRect(hdc, rc.left, rc.top, rc.right, rc.bottom, radius * 2, radius * 2);
  SelectObject(hdc, old_br);
  SelectObject(hdc, old_pen);
  DeleteObject(br);
  if (stroke_w > 0) DeleteObject(pen);
}

constexpr int kBtnRadiusDip = 6;
constexpr int kBtnPadHDip = 4;
constexpr int kBtnIconDip = 11;
constexpr int kBtnIconGapDip = 4;

void draw_themed_button(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg,
                        BtnStyle style, UINT dpi, bool active = false,
                        bool on_card = false) {
  if (!dis || !dis->hDC) return;
  HDC hdc = dis->hDC;
  RECT rc = dis->rcItem;
  bool pressed = (dis->itemState & ODS_SELECTED) != 0;
  bool disabled = (dis->itemState & ODS_DISABLED) != 0;
  bool focused = (dis->itemState & ODS_FOCUS) != 0;

  // 先用宿主背景清理圆角外侧
  FillRect(hdc, &rc, on_card ? tg.br_card : tg.br_bg);

  COLORREF fill = tg.surface;
  COLORREF stroke = tg.border;
  COLORREF fg = tg.text;
  int radius = scale_px(kBtnRadiusDip, dpi);
  int stroke_w = 1;

  switch (style) {
    case BtnStyle::Primary:
      fill = pressed ? mix_colorref(tg.accent, RGB(0, 0, 0), 0.14f) : tg.accent;
      stroke = fill;
      fg = tg.on_accent;
      break;
    case BtnStyle::Secondary:
      fill = pressed ? tg.hover : (on_card ? tg.bg : tg.surface);
      stroke = tg.border;
      fg = tg.text;
      break;
    case BtnStyle::Danger:
      fill = pressed ? mix_colorref(tg.danger_soft, tg.danger, 0.18f) : tg.danger_soft;
      stroke = mix_colorref(tg.border, tg.danger, 0.45f);
      fg = tg.danger;
      break;
    case BtnStyle::Pill:
      radius = std::max<int>(scale_px(6, dpi), (rc.bottom - rc.top) / 2);
      if (active) {
        fill = pressed ? mix_colorref(tg.accent, RGB(0, 0, 0), 0.12f) : tg.accent;
        stroke = fill;
        fg = tg.on_accent;
      } else {
        fill = pressed ? tg.hover : (on_card ? tg.bg : tg.surface);
        stroke = tg.border;
        fg = tg.text_sec;
      }
      break;
    case BtnStyle::Link:
      fill = pressed ? tg.hover : (on_card ? tg.card : tg.bg);
      stroke = fill;
      stroke_w = 0;
      fg = tg.accent;
      break;
    case BtnStyle::Subtle:
      fill = pressed ? tg.hover : (on_card ? tg.bg : tg.surface);
      stroke = tg.border;
      fg = tg.text_sec;
      break;
  }

  if (disabled) {
    fill = mix_colorref(on_card ? tg.card : tg.bg, fill, 0.45f);
    stroke = mix_colorref(on_card ? tg.card : tg.bg, stroke, 0.45f);
    fg = mix_colorref(on_card ? tg.card : tg.bg, tg.text_sec, 0.55f);
  }

  if (style != BtnStyle::Link || pressed) {
    draw_round_box(hdc, rc, radius, fill, stroke, stroke_w);
  }

  wchar_t text_buf[256]{};
  GetWindowTextW(dis->hwndItem, text_buf, 256);
  HFONT f = reinterpret_cast<HFONT>(SendMessageW(dis->hwndItem, WM_GETFONT, 0, 0));
  HGDIOBJ old_f = f ? SelectObject(hdc, f) : nullptr;
  SetBkMode(hdc, TRANSPARENT);
  SetTextColor(hdc, fg);
  RECT trc = rc;
  if (style == BtnStyle::Link) {
    DrawTextW(hdc, text_buf, -1, &trc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
  } else {
    InflateRect(&trc, -scale_px(kBtnPadHDip, dpi), 0);
    DrawTextW(hdc, text_buf, -1, &trc, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
  }
  if (old_f) SelectObject(hdc, old_f);

  if (focused && !disabled && style != BtnStyle::Link) {
    RECT frc = rc;
    InflateRect(&frc, -scale_px(2, dpi), -scale_px(2, dpi));
    HPEN fpen = CreatePen(PS_SOLID, 1, tg.accent);
    HGDIOBJ op = SelectObject(hdc, fpen);
    HGDIOBJ ob = SelectObject(hdc, GetStockObject(NULL_BRUSH));
    RoundRect(hdc, frc.left, frc.top, frc.right, frc.bottom, radius * 2, radius * 2);
    SelectObject(hdc, op);
    SelectObject(hdc, ob);
    DeleteObject(fpen);
  }
}

void draw_themed_button_refresh(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg,
                                UINT dpi, bool on_card = false) {
  if (!dis || !dis->hDC) return;
  HDC hdc = dis->hDC;
  RECT rc = dis->rcItem;
  bool pressed = (dis->itemState & ODS_SELECTED) != 0;
  bool disabled = (dis->itemState & ODS_DISABLED) != 0;
  bool focused = (dis->itemState & ODS_FOCUS) != 0;

  FillRect(hdc, &rc, on_card ? tg.br_card : tg.br_bg);
  int radius = scale_px(kBtnRadiusDip, dpi);
  COLORREF fill = pressed ? tg.hover : (on_card ? tg.bg : tg.surface);
  COLORREF stroke = tg.border;
  COLORREF fg = tg.text;
  if (disabled) {
    fill = mix_colorref(on_card ? tg.card : tg.bg, fill, 0.45f);
    stroke = mix_colorref(on_card ? tg.card : tg.bg, stroke, 0.45f);
    fg = mix_colorref(on_card ? tg.card : tg.bg, tg.text_sec, 0.55f);
  }
  draw_round_box(hdc, rc, radius, fill, stroke, 1);

  wchar_t text_buf[256]{};
  int len = GetWindowTextW(dis->hwndItem, text_buf, 256);
  HFONT f = reinterpret_cast<HFONT>(SendMessageW(dis->hwndItem, WM_GETFONT, 0, 0));
  HGDIOBJ old_f = f ? SelectObject(hdc, f) : nullptr;
  SIZE ts{};
  if (len > 0) GetTextExtentPoint32W(hdc, text_buf, len, &ts);

  int pad_h = scale_px(kBtnPadHDip, dpi);
  int icon_d = scale_px(kBtnIconDip, dpi);
  int gap = scale_px(kBtnIconGapDip, dpi);
  int total_w = icon_d + (len > 0 ? gap + ts.cx : 0);
  int start_x = rc.left + std::max<int>(pad_h, (rc.right - rc.left - total_w) / 2);
  float cx = static_cast<float>(start_x) + static_cast<float>(icon_d) * 0.5f;
  float cy = static_cast<float>(rc.top + rc.bottom) * 0.5f;
  float r = std::max<float>(3.5f, static_cast<float>(icon_d) * 0.45f);
  DWORD pen_w = static_cast<DWORD>(std::max<int>(1, static_cast<int>(std::lround(1.4f * static_cast<float>(dpi) / 96.0f))));
  LOGBRUSH lb{BS_SOLID, fg, 0};
  if (HPEN pen = ExtCreatePen(PS_GEOMETRIC | PS_SOLID | PS_ENDCAP_ROUND | PS_JOIN_ROUND, pen_w, &lb, 0, nullptr)) {
    HGDIOBJ op = SelectObject(hdc, pen);
    constexpr float kDeg = 3.14159265f / 180.0f;
    POINT arc_pts[17]{};
    for (int i = 0; i < 17; ++i) {
      float a = (25.0f + 290.0f * (static_cast<float>(i) / 16.0f)) * kDeg;
      arc_pts[i] = {static_cast<LONG>(std::lround(cx + std::cos(a) * r)),
                    static_cast<LONG>(std::lround(cy + std::sin(a) * r))};
    }
    Polyline(hdc, arc_pts, 17);
    float end_a = 315.0f * kDeg;
    float ex = cx + std::cos(end_a) * r, ey = cy + std::sin(end_a) * r;
    float alen = std::max<float>(2.4f, r * 0.62f);
    POINT head[3] = {
        {static_cast<LONG>(std::lround(ex + std::cos(190.0f * kDeg) * alen)),
         static_cast<LONG>(std::lround(ey + std::sin(190.0f * kDeg) * alen))},
        {static_cast<LONG>(std::lround(ex)), static_cast<LONG>(std::lround(ey))},
        {static_cast<LONG>(std::lround(ex + std::cos(260.0f * kDeg) * alen)),
         static_cast<LONG>(std::lround(ey + std::sin(260.0f * kDeg) * alen))},
    };
    Polyline(hdc, head, 3);
    SelectObject(hdc, op);
    DeleteObject(pen);
  }

  if (len > 0) {
    SetBkMode(hdc, TRANSPARENT);
    SetTextColor(hdc, fg);
    RECT trc{start_x + icon_d + gap, rc.top, rc.right - pad_h, rc.bottom};
    DrawTextW(hdc, text_buf, len, &trc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
  }
  if (old_f) SelectObject(hdc, old_f);

  if (focused && !disabled) {
    RECT frc = rc;
    InflateRect(&frc, -scale_px(2, dpi), -scale_px(2, dpi));
    HPEN fpen = CreatePen(PS_SOLID, 1, tg.accent);
    HGDIOBJ op = SelectObject(hdc, fpen);
    HGDIOBJ ob = SelectObject(hdc, GetStockObject(NULL_BRUSH));
    RoundRect(hdc, frc.left, frc.top, frc.right, frc.bottom, radius * 2, radius * 2);
    SelectObject(hdc, op);
    SelectObject(hdc, ob);
    DeleteObject(fpen);
  }
}

void draw_themed_button_spinner(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg,
                                UINT dpi, int frame, bool on_card = false) {
  if (!dis || !dis->hDC) return;
  HDC dst = dis->hDC;
  RECT rc = dis->rcItem;
  int w = rc.right - rc.left;
  int h = rc.bottom - rc.top;
  if (w <= 0 || h <= 0) return;

  HDC mem = CreateCompatibleDC(dst);
  HBITMAP bmp = mem ? CreateCompatibleBitmap(dst, w, h) : nullptr;
  HGDIOBJ old_bmp = (mem && bmp) ? SelectObject(mem, bmp) : nullptr;
  HDC hdc = (mem && bmp) ? mem : dst;
  RECT lrc = (mem && bmp) ? RECT{0, 0, w, h} : rc;

  FillRect(hdc, &lrc, on_card ? tg.br_card : tg.br_bg);
  int radius = scale_px(kBtnRadiusDip, dpi);
  COLORREF fill = on_card ? tg.bg : tg.surface;
  draw_round_box(hdc, lrc, radius, fill, tg.border, 1);

  int icon_d = scale_px(kBtnIconDip, dpi);
  float cx = (lrc.left + lrc.right) * 0.5f;
  float cy = (lrc.top + lrc.bottom) * 0.5f;
  float r_out = std::max<float>(4.0f, static_cast<float>(icon_d) * 0.45f);
  float r_in = std::max<float>(2.0f, r_out * 0.50f);
  DWORD pen_w = static_cast<DWORD>(std::max<int>(1, static_cast<int>(std::lround(1.4f * static_cast<float>(dpi) / 96.0f))));
  int head = ((frame % 8) + 8) % 8;
  constexpr float kStep = 6.2831853f / 8.0f;

  for (int i = 0; i < 8; ++i) {
    int dist = (head - i + 8) % 8;
    float t = 1.0f - (static_cast<float>(dist) / 8.0f) * 0.78f;
    COLORREF col = mix_colorref(fill, tg.accent, t);
    LOGBRUSH lb{BS_SOLID, col, 0};
    HPEN pen = ExtCreatePen(PS_GEOMETRIC | PS_SOLID | PS_ENDCAP_ROUND, pen_w, &lb, 0, nullptr);
    if (!pen) continue;
    HGDIOBJ op = SelectObject(hdc, pen);
    float ang = static_cast<float>(i) * kStep;
    float cs = std::cos(ang), sn = std::sin(ang);
    MoveToEx(hdc, static_cast<int>(std::lround(cx + cs * r_in)),
             static_cast<int>(std::lround(cy + sn * r_in)), nullptr);
    LineTo(hdc, static_cast<int>(std::lround(cx + cs * r_out)),
           static_cast<int>(std::lround(cy + sn * r_out)));
    SelectObject(hdc, op);
    DeleteObject(pen);
  }

  if (mem && bmp) {
    BitBlt(dst, rc.left, rc.top, w, h, mem, 0, 0, SRCCOPY);
    SelectObject(mem, old_bmp);
    DeleteObject(bmp);
    DeleteDC(mem);
  } else if (mem) {
    DeleteDC(mem);
  }
}

void draw_split_circle(HDC hdc, int cx, int cy, int r, COLORREF c1, COLORREF c2) {
  // 先画左上半圆/整圆 c1，再通过多边形裁剪画右下半圆 c2
  HBRUSH br1 = CreateSolidBrush(c1);
  HPEN npen = static_cast<HPEN>(GetStockObject(NULL_PEN));
  HGDIOBJ ob = SelectObject(hdc, br1);
  HGDIOBJ op = SelectObject(hdc, npen);
  Ellipse(hdc, cx - r, cy - r, cx + r + 1, cy + r + 1);
  SelectObject(hdc, ob);
  DeleteObject(br1);

  if (c1 != c2) {
    int saved = SaveDC(hdc);
    POINT tri[3] = {
        {cx + r + 2, cy - r - 2},
        {cx + r + 2, cy + r + 2},
        {cx - r - 2, cy + r + 2},
    };
    HRGN rgn = CreatePolygonRgn(tri, 3, WINDING);
    ExtSelectClipRgn(hdc, rgn, RGN_AND);
    HBRUSH br2 = CreateSolidBrush(c2);
    ob = SelectObject(hdc, br2);
    Ellipse(hdc, cx - r, cy - r, cx + r + 1, cy + r + 1);
    SelectObject(hdc, ob);
    DeleteObject(br2);
    RestoreDC(hdc, saved);
    DeleteObject(rgn);
  }
  SelectObject(hdc, op);
}

void draw_theme_swatch(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg,
                       COLORREF c1, COLORREF c2, bool active, UINT dpi, bool on_card = true) {
  if (!dis || !dis->hDC) return;
  HDC hdc = dis->hDC;
  RECT rc = dis->rcItem;
  bool disabled = (dis->itemState & ODS_DISABLED) != 0;
  FillRect(hdc, &rc, on_card ? tg.br_card : tg.br_bg);

  int cx = (rc.left + rc.right) / 2;
  int cy = (rc.top + rc.bottom) / 2;
  int r = std::min<int>(rc.right - rc.left, rc.bottom - rc.top) / 2 - scale_px(4, dpi);
  if (r < 4) r = 4;

  COLORREF draw_c1 = disabled ? mix_colorref(tg.card, c1, 0.32f) : c1;
  COLORREF draw_c2 = disabled ? mix_colorref(tg.card, c2, 0.32f) : c2;

  if (active && !disabled) {
    int ring_r = r + scale_px(3, dpi);
    HPEN rpen = CreatePen(PS_SOLID, std::max<int>(2, scale_px(2, dpi)), tg.accent);
    HGDIOBJ op = SelectObject(hdc, rpen);
    HGDIOBJ ob = SelectObject(hdc, GetStockObject(NULL_BRUSH));
    Ellipse(hdc, cx - ring_r, cy - ring_r, cx + ring_r + 1, cy + ring_r + 1);
    SelectObject(hdc, op);
    SelectObject(hdc, ob);
    DeleteObject(rpen);
  }

  draw_split_circle(hdc, cx, cy, r, draw_c1, draw_c2);

  HPEN bpen = CreatePen(PS_SOLID, 1, active && !disabled ? tg.card : tg.border);
  HGDIOBJ op = SelectObject(hdc, bpen);
  HGDIOBJ ob = SelectObject(hdc, GetStockObject(NULL_BRUSH));
  Ellipse(hdc, cx - r, cy - r, cx + r + 1, cy + r + 1);
  SelectObject(hdc, op);
  SelectObject(hdc, ob);
  DeleteObject(bpen);
}

void copy_utf8_to_clipboard(HWND owner, const std::string& utf8) {
  if (utf8.empty()) return;
  std::wstring w = utf8_to_wide(utf8);
  if (!OpenClipboard(owner)) return;
  EmptyClipboard();
  size_t bytes = (w.size() + 1) * sizeof(wchar_t);
  HGLOBAL hmem = GlobalAlloc(GMEM_MOVEABLE, bytes);
  if (hmem) {
    void* ptr = GlobalLock(hmem);
    if (ptr) {
      std::memcpy(ptr, w.c_str(), bytes);
      GlobalUnlock(hmem);
      SetClipboardData(CF_UNICODETEXT, hmem);
    } else {
      GlobalFree(hmem);
    }
  }
  CloseClipboard();
}

POINT center_dialog_pos(HWND owner, int w, int h) {
  MONITORINFO mi{}; mi.cbSize = sizeof(mi);
  RECT rc{}, work{0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};
  if (HMONITOR m = MonitorFromWindow(owner, MONITOR_DEFAULTTONEAREST); m && GetMonitorInfoW(m, &mi)) work = mi.rcWork;
  if (!owner || !GetWindowRect(owner, &rc)) rc = work;
  return {std::clamp<int>((rc.left + rc.right - w) / 2, work.left, std::max<int>(work.left, work.right - w)),
          std::clamp<int>((rc.top + rc.bottom - h) / 2, work.top, std::max<int>(work.top, work.bottom - h))};
}

std::wstring read_edit_text(HWND edit) {
  int len = GetWindowTextLengthW(edit);
  std::wstring buf(static_cast<size_t>(len + 1), L'\0');
  GetWindowTextW(edit, buf.data(), len + 1);
  buf.resize(static_cast<size_t>(len));
  return buf;
}

std::string normalize_lf(std::string s) {
  std::string out;
  out.reserve(s.size());
  for (size_t i = 0; i < s.size(); ++i) {
    if (s[i] == '\r' && i + 1 < s.size() && s[i + 1] == '\n') continue;
    out.push_back(s[i]);
  }
  return out;
}

std::string to_crlf(const std::string& s) {
  std::string out;
  out.reserve(s.size() + s.size() / 16);
  for (size_t i = 0; i < s.size(); ++i) {
    if (s[i] == '\n' && (i == 0 || s[i - 1] != '\r')) out.push_back('\r');
    out.push_back(s[i]);
  }
  return out;
}

bool is_http_url(const wchar_t* u) {
  return u && (_wcsnicmp(u, L"http://", 7) == 0 || _wcsnicmp(u, L"https://", 8) == 0);
}

bool has_non_space(const std::wstring& s) {
  return std::any_of(s.begin(), s.end(), [](wchar_t c) { return !iswspace(c); });
}

// ============================================================================
// 文本输入弹窗 (prompt_text)
// ============================================================================

constexpr UINT kMsgPromptSubmitDone = WM_APP + 55;
constexpr UINT_PTR kTimerPromptBusy = 702;
constexpr int kIdPromptEdit = 101;
constexpr int kIdPromptAction = 102;

struct TextPromptState {
  std::wstring label;
  std::wstring value;
  std::wstring placeholder;
  std::wstring action_label;
  std::wstring action_url;
  std::wstring ok_label;
  std::wstring ok_empty_label;
  std::function<bool(const std::string&, std::string&)> on_submit;
  bool multiline = false;
  bool allow_empty = true;
  bool accepted = false;
  bool done = false;
  bool busy = false;
  bool err_is_danger = true;
  UINT dpi = 96;
  HWND hwnd_edit = nullptr;
  HWND hwnd_err = nullptr;
  HWND hwnd_ok = nullptr;
  HWND hwnd_cancel = nullptr;
  HWND hwnd_action = nullptr;
  HFONT font = nullptr;
  DialogThemeGdi tg;
  std::atomic<bool> alive{true};
  std::mutex err_mu;
  std::string pending_err;
};

std::wstring resolve_ok_label(const TextPromptState* st, const std::wstring& text) {
  if (!has_non_space(text) && !st->ok_empty_label.empty()) return st->ok_empty_label;
  if (!st->ok_label.empty()) return st->ok_label;
  return tr(L"确定", L"OK");
}

LRESULT CALLBACK prompt_wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<TextPromptState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  switch (msg) {
    case WM_NCCREATE:
      SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
      return TRUE;
    case WM_CREATE: {
      if (!st) return -1;
      UINT dpi = st->dpi ? st->dpi : 96;
      st->tg.rebuild(current_dialog_theme());
      apply_dark_titlebar(hwnd, st->tg.is_dark);

      st->font = make_ui_font(14, dpi);

      int pad = scale_px(16, dpi), content_w = scale_px(408, dpi), edit_y = scale_px(16, dpi);
      if (!st->label.empty()) {
        int label_h = scale_px(22, dpi);
        if (HDC hdc = GetDC(hwnd)) {
          HGDIOBJ old = SelectObject(hdc, st->font);
          RECT calc{0, 0, content_w, 0};
          DrawTextW(hdc, st->label.c_str(), -1, &calc, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX);
          SelectObject(hdc, old);
          ReleaseDC(hwnd, hdc);
          label_h = std::clamp<int>(calc.bottom, label_h, scale_px(120, dpi));
        }
        HWND lbl = CreateWindowExW(0, L"STATIC", st->label.c_str(),
                                   WS_CHILD | WS_VISIBLE | SS_NOPREFIX,
                                   pad, scale_px(14, dpi), content_w, label_h,
                                   hwnd, nullptr, nullptr, nullptr);
        SendMessageW(lbl, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
        edit_y = scale_px(22, dpi) + label_h;
      }

      DWORD edit_style = WS_CHILD | WS_VISIBLE | WS_BORDER | WS_TABSTOP | ES_AUTOHSCROLL;
      int edit_h = scale_px(30, dpi);
      if (st->multiline) {
        edit_style = WS_CHILD | WS_VISIBLE | WS_BORDER | WS_TABSTOP |
                     ES_MULTILINE | ES_AUTOVSCROLL | ES_AUTOHSCROLL | WS_VSCROLL | WS_HSCROLL;
        edit_h = scale_px(96, dpi);
      }
      st->hwnd_edit = CreateWindowExW(0, L"EDIT", st->multiline ? L"" : st->value.c_str(),
                                      edit_style, pad, edit_y, content_w, edit_h,
                                      hwnd, reinterpret_cast<HMENU>(static_cast<INT_PTR>(kIdPromptEdit)), nullptr, nullptr);
      SendMessageW(st->hwnd_edit, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
      if (st->multiline) {
        SendMessageW(st->hwnd_edit, EM_SETLIMITTEXT, 0, 0);
        if (!st->value.empty()) SetWindowTextW(st->hwnd_edit, st->value.c_str());
      }
      if (!st->placeholder.empty() && !st->multiline) {
        SendMessageW(st->hwnd_edit, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(st->placeholder.c_str()));
      }

      int btn_y = edit_y + edit_h + scale_px(14, dpi), btn_w = scale_px(82, dpi), btn_h = scale_px(30, dpi);
      if (st->on_submit) {
        st->hwnd_err = CreateWindowExW(0, L"STATIC", L"", WS_CHILD | SS_NOPREFIX | SS_CENTERIMAGE | SS_ENDELLIPSIS,
                                       pad, btn_y, scale_px(228, dpi), btn_h,
                                       hwnd, nullptr, nullptr, nullptr);
        SendMessageW(st->hwnd_err, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
      }
      if (!st->action_label.empty() && !st->action_url.empty()) {
        st->hwnd_action = CreateWindowExW(0, L"BUTTON", st->action_label.c_str(),
                                          WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
                                          pad, btn_y, scale_px(128, dpi), btn_h, hwnd,
                                          reinterpret_cast<HMENU>(static_cast<INT_PTR>(kIdPromptAction)), nullptr, nullptr);
        SendMessageW(st->hwnd_action, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
      }
      std::wstring init_ok = resolve_ok_label(st.get(), st->value);
      st->hwnd_ok = CreateWindowExW(0, L"BUTTON", init_ok.c_str(),
                                    WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
                                    scale_px(252, dpi), btn_y, btn_w, btn_h, hwnd,
                                    reinterpret_cast<HMENU>(static_cast<INT_PTR>(IDOK)), nullptr, nullptr);
      st->hwnd_cancel = CreateWindowExW(0, L"BUTTON", tr(L"取消", L"Cancel"),
                                        WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
                                        scale_px(342, dpi), btn_y, btn_w, btn_h, hwnd,
                                        reinterpret_cast<HMENU>(static_cast<INT_PTR>(IDCANCEL)), nullptr, nullptr);
      SendMessageW(st->hwnd_ok, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
      SendMessageW(st->hwnd_cancel, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
      if (!st->allow_empty) EnableWindow(st->hwnd_ok, has_non_space(st->value) ? TRUE : FALSE);

      RECT win_rc{}, cli_rc{};
      GetWindowRect(hwnd, &win_rc);
      GetClientRect(hwnd, &cli_rc);
      if (int extra = (btn_y + btn_h + scale_px(16, dpi)) - (cli_rc.bottom - cli_rc.top); extra > 0) {
        SetWindowPos(hwnd, nullptr, win_rc.left, win_rc.top - extra / 2,
                     win_rc.right - win_rc.left, (win_rc.bottom - win_rc.top) + extra,
                     SWP_NOZORDER | SWP_NOACTIVATE);
      }
      if (st->value.empty()) SetFocus(st->hwnd_edit);
      return 0;
    }
    case WM_ERASEBKGND:
      if (st && st->tg.br_bg) {
        RECT rc{};
        GetClientRect(hwnd, &rc);
        FillRect(reinterpret_cast<HDC>(wp), &rc, st->tg.br_bg);
        return 1;
      }
      break;
    case WM_CTLCOLORDLG:
      if (st && st->tg.br_bg) return reinterpret_cast<LRESULT>(st->tg.br_bg);
      break;
    case WM_CTLCOLORSTATIC:
      if (st && st->tg.br_bg) {
        HDC hdc = reinterpret_cast<HDC>(wp);
        if (st->hwnd_err && reinterpret_cast<HWND>(lp) == st->hwnd_err) {
          SetTextColor(hdc, st->err_is_danger ? st->tg.danger : st->tg.text_sec);
        } else {
          SetTextColor(hdc, st->tg.text);
        }
        SetBkMode(hdc, TRANSPARENT);
        return reinterpret_cast<LRESULT>(st->tg.br_bg);
      }
      break;
    case WM_CTLCOLOREDIT:
      if (st && st->tg.br_surface) {
        HDC hdc = reinterpret_cast<HDC>(wp);
        SetTextColor(hdc, st->tg.text);
        SetBkColor(hdc, st->tg.surface);
        return reinterpret_cast<LRESULT>(st->tg.br_surface);
      }
      break;
    case WM_DRAWITEM:
      if (st && lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp);
        BtnStyle style = (dis->CtlID == IDOK) ? BtnStyle::Primary : BtnStyle::Secondary;
        draw_themed_button(dis, st->tg, style, st->dpi);
        return TRUE;
      }
      break;
    case WM_TIMER:
      if (wp == kTimerPromptBusy && st) {
        KillTimer(hwnd, kTimerPromptBusy);
        if (st->busy && st->hwnd_err) {
          st->err_is_danger = false;
          SetWindowTextW(st->hwnd_err, has_non_space(st->value) ? tr(L"正在检查连接…", L"Checking connection…")
                                                                : tr(L"正在切回内置核心…", L"Switching to built-in core…"));
          ShowWindow(st->hwnd_err, SW_SHOW);
          InvalidateRect(st->hwnd_err, nullptr, TRUE);
        }
        return 0;
      }
      break;
    case kMsgPromptSubmitDone:
      if (st) {
        KillTimer(hwnd, kTimerPromptBusy);
        st->busy = false;
        if (wp) {
          st->accepted = true;
          st->done = true;
          DestroyWindow(hwnd);
        } else {
          std::string err;
          {
            std::lock_guard<std::mutex> lk(st->err_mu);
            err = st->pending_err;
          }
          SendMessageW(st->hwnd_edit, EM_SETREADONLY, FALSE, 0);
          if (st->hwnd_err) {
            st->err_is_danger = true;
            SetWindowTextW(st->hwnd_err, utf8_to_wide(err.empty() ? tr_u8("连接失败", "Connection failed") : err).c_str());
            ShowWindow(st->hwnd_err, SW_SHOW);
            InvalidateRect(st->hwnd_err, nullptr, TRUE);
          }
          SetFocus(st->hwnd_edit);
        }
      }
      return 0;
    case WM_COMMAND:
      if (LOWORD(wp) == kIdPromptAction && st && is_http_url(st->action_url.c_str())) {
        ShellExecuteW(hwnd, L"open", st->action_url.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
        return 0;
      }
      if (LOWORD(wp) == kIdPromptEdit && HIWORD(wp) == EN_CHANGE && st && st->hwnd_ok) {
        if (!st->busy) {
          if (st->hwnd_err) ShowWindow(st->hwnd_err, SW_HIDE);
          std::wstring cur = read_edit_text(st->hwnd_edit);
          if (!st->allow_empty) EnableWindow(st->hwnd_ok, has_non_space(cur) ? TRUE : FALSE);
          if (!st->ok_label.empty() || !st->ok_empty_label.empty()) {
            std::wstring lbl = resolve_ok_label(st.get(), cur);
            SetWindowTextW(st->hwnd_ok, lbl.c_str());
            InvalidateRect(st->hwnd_ok, nullptr, FALSE);
          }
        }
        return 0;
      }
      if (LOWORD(wp) == IDOK && st) {
        if (st->busy) return 0;
        if (!st->allow_empty && st->hwnd_ok && !IsWindowEnabled(st->hwnd_ok)) return 0;
        st->value = read_edit_text(st->hwnd_edit);
        if (st->on_submit) {
          st->busy = true;
          SendMessageW(st->hwnd_edit, EM_SETREADONLY, TRUE, 0);
          SetTimer(hwnd, kTimerPromptBusy, 150, nullptr);
          std::string utf8 = wide_to_utf8(st->value);
          std::thread([hwnd, st, utf8]() {
            std::string err;
            bool ok = st->on_submit(utf8, err);
            if (!st->alive.load()) return;
            if (!ok) {
              std::lock_guard<std::mutex> lk(st->err_mu);
              st->pending_err = err;
            }
            PostMessageW(hwnd, kMsgPromptSubmitDone, ok ? 1 : 0, 0);
          }).detach();
          return 0;
        }
        st->accepted = true;
        st->done = true;
        DestroyWindow(hwnd);
        return 0;
      }
      if (LOWORD(wp) == IDCANCEL && st) {
        if (st->busy) return 0;
        st->accepted = false;
        st->done = true;
        DestroyWindow(hwnd);
        return 0;
      }
      break;
    case WM_CLOSE:
      if (st && st->busy) return 0;
      if (st) {
        st->accepted = false;
        st->done = true;
      }
      DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      KillTimer(hwnd, kTimerPromptBusy);
      if (st) {
        st->alive.store(false);
        if (st->font) {
          DeleteObject(st->font);
          st->font = nullptr;
        }
      }
      return 0;
    default:
      break;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

template <typename DialogT, typename ConfigureFn>
bool run_file_dialog(REFCLSID clsid, HWND owner, const std::wstring& title,
                     ConfigureFn configure, std::wstring& path_out) {
  Microsoft::WRL::ComPtr<DialogT> dlg;
  if (FAILED(CoCreateInstance(clsid, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(dlg.GetAddressOf())))) return false;
  configure(dlg.Get());
  dlg->SetTitle(title.c_str());
  if (FAILED(dlg->Show(owner))) return false;
  Microsoft::WRL::ComPtr<IShellItem> item;
  PWSTR path = nullptr;
  if (FAILED(dlg->GetResult(item.GetAddressOf())) || !item ||
      FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) || !path) return false;
  path_out = path;
  CoTaskMemFree(path);
  return !path_out.empty();
}

// ============================================================================
// 主题化确认框 (confirm_action)
// ============================================================================

struct ConfirmState {
  std::wstring message;
  bool accepted = false;
  bool done = false;
  UINT dpi = 96;
  HFONT font = nullptr;
  HWND btn_yes = nullptr;
  HWND btn_no = nullptr;
  DialogThemeGdi tg;
};

LRESULT CALLBACK confirm_wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<ConfirmState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  switch (msg) {
    case WM_NCCREATE:
      SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
      return TRUE;
    case WM_CREATE: {
      if (!st) return -1;
      UINT dpi = st->dpi ? st->dpi : 96;
      st->tg.rebuild(current_dialog_theme());
      apply_dark_titlebar(hwnd, st->tg.is_dark);
      st->font = make_ui_font(14, dpi);

      RECT cli{};
      GetClientRect(hwnd, &cli);
      int cw = cli.right - cli.left;
      int pad = scale_px(20, dpi);
      int text_w = cw - pad * 2;
      int text_h = scale_px(40, dpi);
      if (HDC hdc = GetDC(hwnd)) {
        HGDIOBJ old = SelectObject(hdc, st->font);
        RECT calc{0, 0, text_w, 0};
        DrawTextW(hdc, st->message.c_str(), -1, &calc, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX);
        SelectObject(hdc, old);
        ReleaseDC(hwnd, hdc);
        text_h = std::clamp<int>(calc.bottom + scale_px(4, dpi), scale_px(28, dpi), scale_px(240, dpi));
      }
      HWND lbl = CreateWindowExW(0, L"STATIC", st->message.c_str(),
                                 WS_CHILD | WS_VISIBLE | SS_NOPREFIX,
                                 pad, pad, text_w, text_h, hwnd, nullptr, nullptr, nullptr);
      SendMessageW(lbl, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);

      int bw = scale_px(84, dpi), bh = scale_px(32, dpi), gap = scale_px(10, dpi);
      int by = pad + text_h + scale_px(20, dpi);
      st->btn_yes = CreateWindowExW(0, L"BUTTON", tr(L"确定", L"Confirm"),
                                    WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
                                    cw - pad - bw * 2 - gap, by, bw, bh, hwnd,
                                    reinterpret_cast<HMENU>(static_cast<INT_PTR>(IDYES)), nullptr, nullptr);
      st->btn_no = CreateWindowExW(0, L"BUTTON", tr(L"取消", L"Cancel"),
                                   WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
                                   cw - pad - bw, by, bw, bh, hwnd,
                                   reinterpret_cast<HMENU>(static_cast<INT_PTR>(IDNO)), nullptr, nullptr);
      SendMessageW(st->btn_yes, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
      SendMessageW(st->btn_no, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);

      RECT win_rc{};
      GetWindowRect(hwnd, &win_rc);
      int need_h = by + bh + pad;
      int cur_h = cli.bottom - cli.top;
      if (need_h != cur_h) {
        int nh = (win_rc.bottom - win_rc.top) + (need_h - cur_h);
        SetWindowPos(hwnd, nullptr, win_rc.left, win_rc.top - (need_h - cur_h) / 2,
                     win_rc.right - win_rc.left, nh, SWP_NOZORDER | SWP_NOACTIVATE);
      }
      SetFocus(st->btn_no);
      return 0;
    }
    case WM_ERASEBKGND:
      if (st && st->tg.br_bg) {
        RECT rc{};
        GetClientRect(hwnd, &rc);
        FillRect(reinterpret_cast<HDC>(wp), &rc, st->tg.br_bg);
        return 1;
      }
      break;
    case WM_CTLCOLORDLG:
      if (st && st->tg.br_bg) return reinterpret_cast<LRESULT>(st->tg.br_bg);
      break;
    case WM_CTLCOLORSTATIC:
      if (st && st->tg.br_bg) {
        SetTextColor(reinterpret_cast<HDC>(wp), st->tg.text);
        SetBkMode(reinterpret_cast<HDC>(wp), TRANSPARENT);
        return reinterpret_cast<LRESULT>(st->tg.br_bg);
      }
      break;
    case WM_DRAWITEM:
      if (st && lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp);
        BtnStyle style = (dis->CtlID == IDYES) ? BtnStyle::Primary : BtnStyle::Secondary;
        draw_themed_button(dis, st->tg, style, st->dpi);
        return TRUE;
      }
      break;
    case WM_COMMAND:
      if (st) {
        WORD id = LOWORD(wp);
        if (id == IDYES || id == IDOK) {
          st->accepted = true;
          st->done = true;
          DestroyWindow(hwnd);
          return 0;
        }
        if (id == IDNO || id == IDCANCEL) {
          st->accepted = false;
          st->done = true;
          DestroyWindow(hwnd);
          return 0;
        }
      }
      break;
    case WM_CLOSE:
      if (st) {
        st->accepted = false;
        st->done = true;
      }
      DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      if (st && st->font) {
        DeleteObject(st->font);
        st->font = nullptr;
      }
      return 0;
    default:
      break;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

// ============================================================================
// 主题化「偏好设置 / 关于」弹窗 (show_about)
// ============================================================================

constexpr UINT_PTR kTimerAboutCopyReset = 710;
constexpr UINT_PTR kTimerAboutCheckSpin = 711;
constexpr UINT kMsgAboutCheckDone = WM_APP + 74;

enum AboutCtrlId : int {
  kIdAboutThemeRed = 5001,
  kIdAboutThemeGreen = 5002,
  kIdAboutThemePaper = 5003,
  kIdAboutThemeLight = 5004,
  kIdAboutThemeDark = 5005,
  kIdAboutThemeAuto = 5006,

  kIdAboutQualStd = 5010,
  kIdAboutQualHigh = 5011,
  kIdAboutQualLossless = 5012,

  kIdAboutCloseSmart = 5020,
  kIdAboutCloseTray = 5021,
  kIdAboutCloseExit = 5022,

  kIdAboutSrcManage = 5030,
  kIdAboutSrcTransfer = 5031,
  kIdAboutVipManage = 5032,
  kIdAboutVipTransfer = 5033,
  kIdAboutUserClear = 5034,
  kIdAboutUserTransfer = 5035,

  kIdAboutCopyCore = 5040,
  kIdAboutSwitchCore = 5041,
  kIdAboutPickDir = 5042,
  kIdAboutProxyOn = 5043,
  kIdAboutProxyOff = 5044,
  kIdAboutOpenWeb = 5045,
  kIdAboutAutoUpdate = 5046,
  kIdAboutCheckUpdate = 5047,

  kIdAboutInfoLinkBase = 5100,
};

struct AboutInfoRow {
  std::wstring key;
  std::wstring val;
  std::wstring url;
};

struct AboutDialogState {
  ServiceSummary summary;
  std::string cur_theme;
  AudioQuality cur_quality = AudioQuality::High;
  CloseBehavior cur_close = CloseBehavior::Smart;
  bool cur_proxy = false, cur_auto_check_update = true, has_available_update = false;
  std::string available_version;
  AboutLiveCallback on_live_cmd;
  AboutUpdateCheckedCallback on_update_checked;
  std::vector<AboutInfoRow> info_rows;

  AboutAction action = AboutAction::Close;
  std::wstring clicked_cmd;
  bool done = false;
  bool copied_core_hint = false;
  std::atomic<bool> alive{true};
  bool checking_update = false;
  int check_spin_frame = 0;
  std::mutex check_mu;
  bool check_ok = false;
  UpdateInfo check_result{};
  std::string check_err;

  UINT dpi = 96;
  HFONT font_title = nullptr;
  HFONT font_sec = nullptr;
  HFONT font_body = nullptr;
  HFONT font_small = nullptr;
  HFONT font_link = nullptr;
  DialogThemeGdi tg;

  std::vector<RECT> card_rects;
  std::vector<RECT> sep_rects;
  RECT theme_sep_rc{};
  HWND lbl_theme_name = nullptr;
  HWND btn_mode_light = nullptr;
  HWND btn_mode_dark = nullptr;
  HWND btn_mode_auto = nullptr;
  HWND btn_copy_core = nullptr;
  HWND btn_check_update = nullptr;
  int check_btn_base_w = 0;
  int check_btn_max_w = 0;
  int check_btn_h = 0;
  std::vector<HWND> card_statics;
  std::vector<HWND> sec_statics;
  std::vector<HWND> muted_statics;

  int scroll_y = 0;
  int content_h = 0;
  int view_h = 0;
  HWND footer_bar = nullptr;
};

std::string about_theme_family(const std::string& t) {
  if (t == "mint" || t == "forest" || t == "mint-auto") return "green";
  if (t == "paper") return "paper";
  return "red";
}

int about_theme_mode(const std::string& t) {
  if (t == "porcelain" || t == "mint") return 0;  // light
  if (t == "obsidian" || t == "forest") return 1;  // dark
  return 2;                                        // auto
}

std::string compose_theme_name(const std::string& fam, int mode) {
  if (fam == "paper") return "paper";
  if (fam == "green") return mode == 0 ? "mint" : (mode == 1 ? "forest" : "mint-auto");
  return mode == 0 ? "porcelain" : (mode == 1 ? "obsidian" : "auto");
}

std::wstring format_version(const std::string& ver) {
  std::string s = trim_ascii_ws(ver);
  while (!s.empty() && (s[0] == 'v' || s[0] == 'V')) s.erase(s.begin());
  return s.empty() ? L"" : utf8_to_wide(s);
}

std::wstring theme_display_name(const std::string& t) {
  if (t == "porcelain") return tr(L"瓷白", L"Porcelain");
  if (t == "obsidian") return tr(L"暗夜", L"Obsidian");
  if (t == "mint") return tr(L"翠微 · 浅色", L"Mint · Light");
  if (t == "forest") return tr(L"翠微 · 暗色", L"Forest · Dark");
  if (t == "mint-auto") return tr(L"翠微 · 自动", L"Mint · Auto");
  if (t == "paper") return tr(L"素笺", L"Paper");
  return tr(L"绯红 · 自动", L"Crimson · Auto");
}

void about_sync_theme_controls(HWND hwnd, AboutDialogState* st) {
  if (!st) return;
  bool is_paper = (st->cur_theme == "paper");
  if (st->btn_mode_light) EnableWindow(st->btn_mode_light, is_paper ? FALSE : TRUE);
  if (st->btn_mode_dark) EnableWindow(st->btn_mode_dark, is_paper ? FALSE : TRUE);
  if (st->btn_mode_auto) EnableWindow(st->btn_mode_auto, is_paper ? FALSE : TRUE);
  if (st->lbl_theme_name) SetWindowTextW(st->lbl_theme_name, theme_display_name(st->cur_theme).c_str());
  apply_dark_titlebar(hwnd, st->tg.is_dark);
  RedrawWindow(hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN | RDW_UPDATENOW);
}

void about_scroll_to(HWND hwnd, AboutDialogState* st, int new_y) {
  if (!st) return;
  int max_scroll = std::max<int>(0, st->content_h - st->view_h);
  new_y = std::clamp(new_y, 0, max_scroll);
  int dy = st->scroll_y - new_y;
  if (dy == 0) return;
  st->scroll_y = new_y;
  ScrollWindowEx(hwnd, 0, dy, nullptr, nullptr, nullptr, nullptr, SW_SCROLLCHILDREN | SW_INVALIDATE | SW_ERASE);
  for (auto& r : st->card_rects) OffsetRect(&r, 0, dy);
  for (auto& r : st->sep_rects) OffsetRect(&r, 0, dy);
  OffsetRect(&st->theme_sep_rc, 0, dy);
  SCROLLINFO si{sizeof(si), SIF_POS, 0, 0, 0, st->scroll_y, 0};
  SetScrollInfo(hwnd, SB_VERT, &si, TRUE);
  UpdateWindow(hwnd);
}

LRESULT CALLBACK about_wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<AboutDialogState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  switch (msg) {
    case WM_NCCREATE:
      SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
      return TRUE;
    case WM_CREATE: {
      if (!st) return -1;
      UINT dpi = st->dpi ? st->dpi : 96;
      auto S = [&](int d) { return scale_px(d, dpi); };
      st->tg.rebuild(current_dialog_theme());
      apply_dark_titlebar(hwnd, st->tg.is_dark);

      st->font_title = make_ui_font(18, dpi, FW_SEMIBOLD);
      st->font_sec = make_ui_font(12, dpi, FW_SEMIBOLD);
      st->font_body = make_ui_font(13, dpi, FW_NORMAL);
      st->font_small = make_ui_font(12, dpi, FW_NORMAL);
      st->font_link = make_ui_font(13, dpi, FW_NORMAL, true);

      RECT cli{};
      GetClientRect(hwnd, &cli);
      int cw = cli.right - cli.left;
      int pad = S(20);
      int card_w = cw - pad * 2;
      int y = S(16);

      auto mk_static = [&](const wchar_t* text, int x, int yy, int w, int h, HFONT f,
                           bool in_card, bool muted, DWORD extra = 0) {
        HWND c = CreateWindowExW(0, L"STATIC", text, WS_CHILD | WS_VISIBLE | SS_NOPREFIX | extra,
                                 x, yy, w, h, hwnd, nullptr, nullptr, nullptr);
        SendMessageW(c, WM_SETFONT, reinterpret_cast<WPARAM>(f), TRUE);
        if (in_card) st->card_statics.push_back(c);
        if (muted) st->muted_statics.push_back(c);
        return c;
      };
      auto mk_btn = [&](const wchar_t* text, int x, int yy, int w, int h, int id, HFONT f) {
        HWND c = CreateWindowExW(0, L"BUTTON", text, WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
                                 x, yy, w, h, hwnd, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), nullptr, nullptr);
        SendMessageW(c, WM_SETFONT, reinterpret_cast<WPARAM>(f), TRUE);
        return c;
      };

      // 顶部标题
      mk_static(tr(L"Muziko · 众乐乐", L"Muziko"), pad, y, card_w, S(26), st->font_title, false, false);
      y += S(26);
      mk_static(tr(L"独乐乐 · 不如众乐乐", L"Enjoy music together"), pad, y, card_w, S(18), st->font_small, false, true);
      y += S(24);

      // Section 1: 应用设置
      HWND sec1 = mk_static(tr(L"应用设置", L"SETTINGS"), pad + S(2), y, card_w, S(18), st->font_sec, false, true);
      st->sec_statics.push_back(sec1);
      y += S(22);

      int card1_top = y;
      int row_h = S(42);
      int rx = pad + S(14);
      int lbl_w = S(92);
      int ctrl_x = rx + lbl_w + S(8);
      int ctrl_right = pad + card_w - S(14);
      int ctrl_w = ctrl_right - ctrl_x;
      int cur_y = card1_top;
      bool first_row = true;

      auto begin_row = [&](const wchar_t* label) {
        if (!first_row) {
          st->sep_rects.push_back({rx, cur_y, ctrl_right, cur_y + 1});
        }
        first_row = false;
        mk_static(label, rx, cur_y + (row_h - S(20)) / 2, lbl_w, S(20), st->font_body, true, false, SS_CENTERIMAGE);
      };

      // Row 1: 界面主题（6 色点 + 名称）
      begin_row(tr(L"界面主题", L"Theme"));
      {
        int dot_sz = S(26);
        int dot_gap = S(4);
        int dx = ctrl_x;
        int dy = cur_y + (row_h - dot_sz) / 2;
        mk_btn(L"", dx, dy, dot_sz, dot_sz, kIdAboutThemeRed, st->font_small);
        dx += dot_sz + dot_gap;
        mk_btn(L"", dx, dy, dot_sz, dot_sz, kIdAboutThemeGreen, st->font_small);
        dx += dot_sz + dot_gap;
        mk_btn(L"", dx, dy, dot_sz, dot_sz, kIdAboutThemePaper, st->font_small);
        dx += dot_sz + S(8);
        st->theme_sep_rc = {dx, cur_y + S(11), dx + 1, cur_y + row_h - S(11)};
        dx += S(9);
        st->btn_mode_light = mk_btn(L"", dx, dy, dot_sz, dot_sz, kIdAboutThemeLight, st->font_small);
        dx += dot_sz + dot_gap;
        st->btn_mode_dark = mk_btn(L"", dx, dy, dot_sz, dot_sz, kIdAboutThemeDark, st->font_small);
        dx += dot_sz + dot_gap;
        st->btn_mode_auto = mk_btn(L"", dx, dy, dot_sz, dot_sz, kIdAboutThemeAuto, st->font_small);
        dx += dot_sz + S(10);
        if (ctrl_right - dx > S(40)) {
          st->lbl_theme_name = mk_static(theme_display_name(st->cur_theme).c_str(), dx, cur_y + (row_h - S(20)) / 2,
                                         ctrl_right - dx, S(20), st->font_small, true, true, SS_RIGHT | SS_CENTERIMAGE | SS_ENDELLIPSIS);
        }
      }
      cur_y += row_h;

      const int btn_h = S(26);
      const int btn_w = S(68);
      const int btn_w_wide = S(84);
      const int act_gap = S(8);
      const int seg_gap = S(6);

      // Row 2: 播放音质（3 项分段胶囊）
      begin_row(tr(L"播放音质", L"Quality"));
      {
        int py = cur_y + (row_h - btn_h) / 2;
        mk_btn(tr(L"标准", L"Standard"), ctrl_x, py, btn_w, btn_h, kIdAboutQualStd, st->font_small);
        mk_btn(tr(L"极高", L"High"), ctrl_x + btn_w + seg_gap, py, btn_w, btn_h, kIdAboutQualHigh, st->font_small);
        mk_btn(tr(L"无损", L"Lossless"), ctrl_x + (btn_w + seg_gap) * 2, py, btn_w, btn_h, kIdAboutQualLossless, st->font_small);
      }
      cur_y += row_h;

      // Row 3: 关闭按钮行为（3 项分段胶囊）
      begin_row(tr(L"关闭行为", L"Close Button"));
      {
        int py = cur_y + (row_h - btn_h) / 2;
        mk_btn(tr(L"智能关闭", L"Smart"), ctrl_x, py, btn_w_wide, btn_h, kIdAboutCloseSmart, st->font_small);
        mk_btn(tr(L"总是托盘", L"Tray"), ctrl_x + btn_w_wide + seg_gap, py, btn_w_wide, btn_h, kIdAboutCloseTray, st->font_small);
        mk_btn(tr(L"直接退出", L"Exit"), ctrl_x + (btn_w_wide + seg_gap) * 2, py, btn_w_wide, btn_h, kIdAboutCloseExit, st->font_small);
      }
      cur_y += row_h;

      // Row 4: 动态音源
      begin_row(tr(L"动态音源", L"Sources"));
      if (st->summary.read_only) {
        mk_static(tr(L"由主用户管理", L"Managed by host"), ctrl_x, cur_y + (row_h - S(20)) / 2,
                  ctrl_w, S(20), st->font_small, true, true, SS_CENTERIMAGE);
      } else {
        int by = cur_y + (row_h - btn_h) / 2;
        mk_btn(tr(L"管理", L"Manage"), ctrl_x, by, btn_w, btn_h, kIdAboutSrcManage, st->font_small);
        mk_btn(tr(L"迁移", L"Transfer"), ctrl_x + btn_w + act_gap, by, btn_w, btn_h, kIdAboutSrcTransfer, st->font_small);
      }
      cur_y += row_h;

      // Row 5: 平台账号（若存在 VIP 音源）
      if (!st->summary.vip_sources().empty()) {
        begin_row(tr(L"平台账号", L"Accounts"));
        int by = cur_y + (row_h - btn_h) / 2;
        mk_btn(st->summary.read_only ? tr(L"查看", L"View") : tr(L"管理", L"Manage"),
               ctrl_x, by, btn_w, btn_h, kIdAboutVipManage, st->font_small);
        if (!st->summary.read_only) {
          mk_btn(tr(L"迁移", L"Transfer"), ctrl_x + btn_w + act_gap, by, btn_w, btn_h, kIdAboutVipTransfer, st->font_small);
        }
        cur_y += row_h;
      }

      // Row 6: 用户数据
      begin_row(tr(L"用户数据", L"User Data"));
      {
        int by = cur_y + (row_h - btn_h) / 2;
        mk_btn(tr(L"清除", L"Clear"), ctrl_x, by, btn_w, btn_h, kIdAboutUserClear, st->font_small);
        mk_btn(tr(L"迁移", L"Transfer"), ctrl_x + btn_w + act_gap, by, btn_w, btn_h, kIdAboutUserTransfer, st->font_small);
      }
      cur_y += row_h;

      // Row 7: 核心服务
      bool is_rem = st->summary.is_remote();
      begin_row(tr(L"核心服务", L"Core Service"));
      {
        int by = cur_y + (row_h - btn_h) / 2;
        if (is_rem) {
          std::wstring url_label = st->summary.remote_url.empty()
                                       ? tr(L"远程服务", L"Remote Service")
                                       : utf8_to_wide(st->summary.remote_url);
          if (!st->summary.remote_error.empty()) {
            url_label += tr(L"（未连接）", L" (Disconnected)");
          } else if (st->summary.read_only) {
            url_label += tr(L" · 只读", L" · Read-only");
          }
          st->btn_copy_core = mk_btn(url_label.c_str(), ctrl_x, by, ctrl_w - btn_w - act_gap, btn_h, kIdAboutCopyCore, st->font_link);
        } else {
          mk_static(tr(L"内置核心", L"Built-in Core"), ctrl_x, cur_y + (row_h - S(20)) / 2,
                    ctrl_w - btn_w - act_gap, S(20), st->font_body, true, false, SS_CENTERIMAGE | SS_ENDELLIPSIS);
        }
        mk_btn(tr(L"切换", L"Switch"), ctrl_right - btn_w, by, btn_w, btn_h, kIdAboutSwitchCore, st->font_small);
      }
      cur_y += row_h;

      // Row 8: 服务代理（远程模式）或 曲库目录（本地模式）
      if (is_rem) {
        begin_row(tr(L"服务代理", L"Server Proxy"));
        int py = cur_y + (row_h - btn_h) / 2;
        mk_btn(tr(L"开启", L"On"), ctrl_x, py, btn_w, btn_h, kIdAboutProxyOn, st->font_small);
        mk_btn(tr(L"关闭", L"Off"), ctrl_x + btn_w + seg_gap, py, btn_w, btn_h, kIdAboutProxyOff, st->font_small);
        cur_y += row_h;
      } else {
        begin_row(tr(L"曲库目录", L"Music Folder"));
        int by = cur_y + (row_h - btn_h) / 2;
        std::wstring dir_str = st->summary.root_dir.empty() ? tr(L"未设置", L"Not set") : utf8_to_wide(st->summary.root_dir);
        mk_static(dir_str.c_str(), ctrl_x, cur_y + (row_h - S(20)) / 2,
                  ctrl_w - btn_w_wide - act_gap, S(20), st->font_small, true, true, SS_CENTERIMAGE | SS_PATHELLIPSIS);
        mk_btn(tr(L"选择目录", L"Choose"), ctrl_right - btn_w_wide, by, btn_w_wide, btn_h, kIdAboutPickDir, st->font_small);
        cur_y += row_h;
      }

      // Row 9: 检查更新（自动切换 + 手动检查 / 新版本胶囊）
      begin_row(tr(L"检查更新", L"Check Updates"));
      {
        int py = cur_y + (row_h - btn_h) / 2;
        int max_chk_w = std::max<int>(btn_w, ctrl_right - (ctrl_x + btn_w + act_gap));
        std::wstring chk_lbl = st->has_available_update
            ? format_version(st->available_version)
            : std::wstring(tr(L"检查", L"Check"));
        int chk_w = st->has_available_update
            ? std::clamp<int>(S(20 + static_cast<int>(chk_lbl.size()) * 7), btn_w, max_chk_w)
            : btn_w;
        st->check_btn_base_w = btn_w;
        st->check_btn_max_w = max_chk_w;
        st->check_btn_h = btn_h;
        mk_btn(tr(L"自动", L"Auto"), ctrl_x, py, btn_w, btn_h, kIdAboutAutoUpdate, st->font_small);
        st->btn_check_update = mk_btn(chk_lbl.c_str(), ctrl_x + btn_w + act_gap, py, chk_w, btn_h, kIdAboutCheckUpdate, st->font_small);
      }
      cur_y += row_h;

      st->card_rects.push_back({pad, card1_top, pad + card_w, cur_y});
      y = cur_y + S(16);

      // Section 2: 应用信息（纯净只读展示）
      if (!st->info_rows.empty()) {
        HWND sec2 = mk_static(tr(L"应用信息", L"APP INFO"), pad + S(2), y, card_w, S(18), st->font_sec, false, true);
        st->sec_statics.push_back(sec2);
        y += S(22);
        int card2_top = y;
        int info_rh = S(34);
        int iy = card2_top;
        for (size_t i = 0; i < st->info_rows.size(); ++i) {
          if (i > 0) st->sep_rects.push_back({rx, iy, ctrl_right, iy + 1});
          const auto& r = st->info_rows[i];
          mk_static(r.key.c_str(), rx, iy + (info_rh - S(18)) / 2, lbl_w, S(18), st->font_small, true, true, SS_CENTERIMAGE);
          if (!r.url.empty() && is_http_url(r.url.c_str())) {
            std::wstring ltxt = r.val + L" ↗";
            mk_btn(ltxt.c_str(), ctrl_x, iy + (info_rh - S(22)) / 2, ctrl_w, S(22),
                   kIdAboutInfoLinkBase + static_cast<int>(i), st->font_link);
          } else {
            mk_static(r.val.c_str(), ctrl_x, iy + (info_rh - S(18)) / 2, ctrl_w, S(18),
                      st->font_small, true, false, SS_CENTERIMAGE | SS_ENDELLIPSIS);
          }
          iy += info_rh;
        }
        st->card_rects.push_back({pad, card2_top, pad + card_w, iy});
        y = iy + S(16);
      }

      // Section 3: 快捷按键
      HWND sec3 = mk_static(tr(L"快捷按键", L"SHORTCUTS"), pad + S(2), y, card_w, S(18), st->font_sec, false, true);
      st->sec_statics.push_back(sec3);
      y += S(22);
      {
        int card3_top = y;
        int sy = card3_top + S(10);
        int half_w = (ctrl_right - rx - S(12)) / 2;
        int line_h = S(20);
        struct ScItem { const wchar_t* left; const wchar_t* right; };
        const ScItem items[] = {
            {tr(L"播放 / 暂停：Space", L"Play / Pause: Space"), tr(L"上首 / 下首：← / →", L"Prev / Next: ← / →")},
            {tr(L"快退 / 快进：Shift+←/→", L"Seek: Shift+←/→"), tr(L"音量 / 静音：Ctrl+↑↓ / M", L"Volume / Mute: Ctrl+↑↓ / M")},
            {tr(L"歌词 / 队列：L / Q", L"Lyrics / Queue: L / Q"), tr(L"收藏曲目：F", L"Favorite: F")},
            {tr(L"切页 / 搜索：Ctrl+1–5 / /", L"Tabs / Search: Ctrl+1–5 / /"), tr(L"关闭 / 返回：Esc", L"Close / Back: Esc")},
        };
        for (const auto& sc : items) {
          mk_static(sc.left, rx, sy, half_w, line_h, st->font_small, true, true, SS_CENTERIMAGE);
          mk_static(sc.right, rx + half_w + S(12), sy, half_w, line_h, st->font_small, true, true, SS_CENTERIMAGE);
          sy += line_h + S(2);
        }
        sy += S(8);
        st->card_rects.push_back({pad, card3_top, pad + card_w, sy});
        y = sy + S(18);
      }

      // 底部按钮行
      {
        int bh = S(32);
        int bx = pad;
        if (is_rem) {
          int ow = is_zh() ? S(124) : S(136);
          mk_btn(tr(L"打开远程网页 ↗", L"Open Web UI ↗"), bx, y, ow, bh, kIdAboutOpenWeb, st->font_body);
          bx += ow + S(8);
        }
        int cw_btn = S(84);
        mk_btn(tr(L"关闭", L"Close"), pad + card_w - cw_btn, y, cw_btn, bh, IDCANCEL, st->font_body);
        y += bh + S(18);
      }

      st->content_h = y;

      // 自适应窗口高度，超出工作区 84% 时启用滚动条
      MONITORINFO mi{}; mi.cbSize = sizeof(mi);
      RECT work{0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};
      if (HMONITOR m = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST); m && GetMonitorInfoW(m, &mi)) work = mi.rcWork;
      int max_win_h = static_cast<int>((work.bottom - work.top) * 0.84);
      RECT win_rc{};
      GetWindowRect(hwnd, &win_rc);
      int nc_h = (win_rc.bottom - win_rc.top) - (cli.bottom - cli.top);
      int target_cli_h = std::min<int>(st->content_h, std::max<int>(S(360), max_win_h - nc_h));
      st->view_h = target_cli_h;
      int target_win_h = target_cli_h + nc_h;
      int target_win_w = win_rc.right - win_rc.left;
      POINT cp = center_dialog_pos(GetWindow(hwnd, GW_OWNER), target_win_w, target_win_h);
      SetWindowPos(hwnd, nullptr, cp.x, cp.y, target_win_w, target_win_h, SWP_NOZORDER | SWP_NOACTIVATE);

      if (st->content_h > st->view_h) {
        SCROLLINFO si{sizeof(si), SIF_RANGE | SIF_PAGE | SIF_POS, 0, st->content_h - 1,
                      static_cast<UINT>(st->view_h), 0, 0};
        SetScrollInfo(hwnd, SB_VERT, &si, TRUE);
        ShowScrollBar(hwnd, SB_VERT, TRUE);
      } else {
        ShowScrollBar(hwnd, SB_VERT, FALSE);
      }

      bool is_paper = (st->cur_theme == "paper");
      if (st->btn_mode_light) EnableWindow(st->btn_mode_light, is_paper ? FALSE : TRUE);
      if (st->btn_mode_dark) EnableWindow(st->btn_mode_dark, is_paper ? FALSE : TRUE);
      if (st->btn_mode_auto) EnableWindow(st->btn_mode_auto, is_paper ? FALSE : TRUE);
      return 0;
    }
    case WM_ERASEBKGND:
      if (st && st->tg.br_bg) {
        RECT rc{};
        GetClientRect(hwnd, &rc);
        FillRect(reinterpret_cast<HDC>(wp), &rc, st->tg.br_bg);
        return 1;
      }
      break;
    case WM_PAINT: {
      PAINTSTRUCT ps{};
      HDC hdc = BeginPaint(hwnd, &ps);
      if (st) {
        int rad = scale_px(10, st->dpi);
        for (const auto& r : st->card_rects) {
          draw_round_box(hdc, r, rad, st->tg.card, st->tg.border, 1);
        }
        for (const auto& s : st->sep_rects) {
          FillRect(hdc, &s, st->tg.br_border);
        }
        if (st->theme_sep_rc.right > st->theme_sep_rc.left) {
          FillRect(hdc, &st->theme_sep_rc, st->tg.br_border);
        }
      }
      EndPaint(hwnd, &ps);
      return 0;
    }
    case WM_CTLCOLORDLG:
      if (st && st->tg.br_bg) return reinterpret_cast<LRESULT>(st->tg.br_bg);
      break;
    case WM_CTLCOLORSTATIC:
      if (st && st->tg.br_bg) {
        HWND ctrl = reinterpret_cast<HWND>(lp);
        HDC hdc = reinterpret_cast<HDC>(wp);
        bool in_card = std::find(st->card_statics.begin(), st->card_statics.end(), ctrl) != st->card_statics.end();
        bool muted = std::find(st->muted_statics.begin(), st->muted_statics.end(), ctrl) != st->muted_statics.end();
        SetTextColor(hdc, muted ? st->tg.text_sec : st->tg.text);
        SetBkMode(hdc, TRANSPARENT);
        return reinterpret_cast<LRESULT>(in_card ? st->tg.br_card : st->tg.br_bg);
      }
      break;
    case WM_DRAWITEM:
      if (st && lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp);
        int id = static_cast<int>(dis->CtlID);
        std::string fam = about_theme_family(st->cur_theme);
        int mode = about_theme_mode(st->cur_theme);
        if (id == kIdAboutThemeRed) {
          draw_theme_swatch(dis, st->tg, RGB(250, 35, 59), RGB(250, 35, 59), fam == "red", st->dpi, true);
          return TRUE;
        }
        if (id == kIdAboutThemeGreen) {
          draw_theme_swatch(dis, st->tg, RGB(24, 184, 106), RGB(24, 184, 106), fam == "green", st->dpi, true);
          return TRUE;
        }
        if (id == kIdAboutThemePaper) {
          draw_theme_swatch(dis, st->tg, RGB(241, 235, 224), RGB(154, 74, 26), fam == "paper", st->dpi, true);
          return TRUE;
        }
        if (id == kIdAboutThemeLight) {
          draw_theme_swatch(dis, st->tg, RGB(250, 250, 252), RGB(236, 238, 242), fam != "paper" && mode == 0, st->dpi, true);
          return TRUE;
        }
        if (id == kIdAboutThemeDark) {
          draw_theme_swatch(dis, st->tg, RGB(24, 24, 29), RGB(12, 12, 16), fam != "paper" && mode == 1, st->dpi, true);
          return TRUE;
        }
        if (id == kIdAboutThemeAuto) {
          draw_theme_swatch(dis, st->tg, RGB(248, 248, 250), RGB(24, 24, 29), fam != "paper" && mode == 2, st->dpi, true);
          return TRUE;
        }
        if (id == kIdAboutQualStd || id == kIdAboutQualHigh || id == kIdAboutQualLossless) {
          bool act = (id == kIdAboutQualStd && st->cur_quality == AudioQuality::Standard) ||
                     (id == kIdAboutQualHigh && st->cur_quality == AudioQuality::High) ||
                     (id == kIdAboutQualLossless && st->cur_quality == AudioQuality::Lossless);
          draw_themed_button(dis, st->tg, BtnStyle::Pill, st->dpi, act, true);
          return TRUE;
        }
        if (id == kIdAboutCloseSmart || id == kIdAboutCloseTray || id == kIdAboutCloseExit) {
          bool act = (id == kIdAboutCloseSmart && st->cur_close == CloseBehavior::Smart) ||
                     (id == kIdAboutCloseTray && st->cur_close == CloseBehavior::MinimizeToTray) ||
                     (id == kIdAboutCloseExit && st->cur_close == CloseBehavior::Exit);
          draw_themed_button(dis, st->tg, BtnStyle::Pill, st->dpi, act, true);
          return TRUE;
        }
        if (id == kIdAboutProxyOn || id == kIdAboutProxyOff) {
          bool act = (id == kIdAboutProxyOn) ? st->cur_proxy : !st->cur_proxy;
          draw_themed_button(dis, st->tg, BtnStyle::Pill, st->dpi, act, true);
          return TRUE;
        }
        if (id == kIdAboutAutoUpdate) {
          draw_themed_button(dis, st->tg, BtnStyle::Pill, st->dpi, st->cur_auto_check_update, true);
          return TRUE;
        }
        if (id == kIdAboutCheckUpdate) {
          if (st->checking_update) {
            draw_themed_button_spinner(dis, st->tg, st->dpi, st->check_spin_frame, true);
          } else if (st->has_available_update) {
            draw_themed_button(dis, st->tg, BtnStyle::Pill, st->dpi, true, true);
          } else {
            draw_themed_button_refresh(dis, st->tg, st->dpi, true);
          }
          return TRUE;
        }
        if (id == kIdAboutUserClear) {
          draw_themed_button(dis, st->tg, BtnStyle::Danger, st->dpi, false, true);
          return TRUE;
        }
        if (id == kIdAboutCopyCore || id >= kIdAboutInfoLinkBase) {
          draw_themed_button(dis, st->tg, BtnStyle::Link, st->dpi, false, true);
          return TRUE;
        }
        if (id == IDCANCEL) {
          draw_themed_button(dis, st->tg, BtnStyle::Primary, st->dpi, false, false);
          return TRUE;
        }
        if (id == kIdAboutOpenWeb) {
          draw_themed_button(dis, st->tg, BtnStyle::Secondary, st->dpi, false, false);
          return TRUE;
        }
        draw_themed_button(dis, st->tg, BtnStyle::Secondary, st->dpi, false, true);
        return TRUE;
      }
      break;
    case WM_MOUSEWHEEL:
      if (st && st->content_h > st->view_h) {
        int delta = GET_WHEEL_DELTA_WPARAM(wp);
        about_scroll_to(hwnd, st.get(), st->scroll_y - (delta / WHEEL_DELTA) * scale_px(40, st->dpi));
        return 0;
      }
      break;
    case WM_VSCROLL:
      if (st && st->content_h > st->view_h) {
        SCROLLINFO si{sizeof(si), SIF_ALL, 0, 0, 0, 0, 0};
        GetScrollInfo(hwnd, SB_VERT, &si);
        int y = si.nPos;
        switch (LOWORD(wp)) {
          case SB_LINEUP: y -= scale_px(24, st->dpi); break;
          case SB_LINEDOWN: y += scale_px(24, st->dpi); break;
          case SB_PAGEUP: y -= st->view_h; break;
          case SB_PAGEDOWN: y += st->view_h; break;
          case SB_THUMBTRACK: y = si.nTrackPos; break;
          default: break;
        }
        about_scroll_to(hwnd, st.get(), y);
        return 0;
      }
      break;
    case WM_TIMER:
      if (wp == kTimerAboutCopyReset && st) {
        KillTimer(hwnd, kTimerAboutCopyReset);
        st->copied_core_hint = false;
        if (st->btn_copy_core && st->summary.is_remote()) {
          std::wstring url_label = st->summary.remote_url.empty()
                                       ? tr(L"远程服务", L"Remote Service")
                                       : utf8_to_wide(st->summary.remote_url);
          if (!st->summary.remote_error.empty()) url_label += tr(L"（未连接）", L" (Disconnected)");
          else if (st->summary.read_only) url_label += tr(L" · 只读", L" · Read-only");
          SetWindowTextW(st->btn_copy_core, url_label.c_str());
          InvalidateRect(st->btn_copy_core, nullptr, TRUE);
        }
        return 0;
      }
      if (wp == kTimerAboutCheckSpin && st) {
        if (!st->checking_update) {
          KillTimer(hwnd, kTimerAboutCheckSpin);
          return 0;
        }
        st->check_spin_frame = (st->check_spin_frame + 1) % 8;
        if (st->btn_check_update) InvalidateRect(st->btn_check_update, nullptr, FALSE);
        return 0;
      }
      break;
    case kMsgAboutCheckDone:
      if (st) {
        KillTimer(hwnd, kTimerAboutCheckSpin);
        st->checking_update = false;
        bool ok = false;
        UpdateInfo info;
        std::string err;
        {
          std::lock_guard<std::mutex> lk(st->check_mu);
          ok = st->check_ok;
          info = st->check_result;
          err = st->check_err;
        }
        if (ok && info.has_update && !info.latest_version.empty()) {
          st->has_available_update = true;
          st->available_version = info.latest_version;
          if (st->btn_check_update) {
            std::wstring lbl = format_version(st->available_version);
            int new_w = std::clamp<int>(
                scale_px(20 + static_cast<int>(lbl.size()) * 7, st->dpi),
                st->check_btn_base_w, st->check_btn_max_w);
            SetWindowTextW(st->btn_check_update, lbl.c_str());
            SetWindowPos(st->btn_check_update, nullptr, 0, 0, new_w, st->check_btn_h,
                         SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
          }
        } else {
          st->has_available_update = false;
          st->available_version.clear();
          if (st->btn_check_update) {
            SetWindowTextW(st->btn_check_update, tr(L"检查", L"Check"));
            SetWindowPos(st->btn_check_update, nullptr, 0, 0, st->check_btn_base_w, st->check_btn_h,
                         SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
          }
        }
        if (st->btn_check_update) {
          EnableWindow(st->btn_check_update, TRUE);
          InvalidateRect(st->btn_check_update, nullptr, FALSE);
        }
        if (st->on_update_checked) st->on_update_checked(ok, info, err);
      }
      return 0;
    case WM_COMMAND: {
      if (!st) break;
      int id = LOWORD(wp);
      if (id == IDCANCEL) {
        st->action = AboutAction::Close;
        st->done = true;
        DestroyWindow(hwnd);
        return 0;
      }
      if (id == kIdAboutOpenWeb) {
        if (!st->summary.remote_url.empty()) {
          std::wstring u = utf8_to_wide(st->summary.remote_url);
          if (is_http_url(u.c_str())) ShellExecuteW(hwnd, L"open", u.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
        }
        return 0;
      }
      if (id == kIdAboutSwitchCore) {
        st->action = AboutAction::SwitchCore;
        st->done = true;
        DestroyWindow(hwnd);
        return 0;
      }
      if (id >= kIdAboutInfoLinkBase && id < kIdAboutInfoLinkBase + static_cast<int>(st->info_rows.size())) {
        const auto& u = st->info_rows[static_cast<size_t>(id - kIdAboutInfoLinkBase)].url;
        if (is_http_url(u.c_str())) ShellExecuteW(hwnd, L"open", u.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
        return 0;
      }

      std::wstring cmd;
      switch (id) {
        case kIdAboutThemeRed: cmd = L"theme:fam_red"; break;
        case kIdAboutThemeGreen: cmd = L"theme:fam_green"; break;
        case kIdAboutThemePaper: cmd = L"theme:paper"; break;
        case kIdAboutThemeLight: cmd = L"theme:mode_light"; break;
        case kIdAboutThemeDark: cmd = L"theme:mode_dark"; break;
        case kIdAboutThemeAuto: cmd = L"theme:mode_auto"; break;
        case kIdAboutQualStd: cmd = L"qual:standard"; break;
        case kIdAboutQualHigh: cmd = L"qual:high"; break;
        case kIdAboutQualLossless: cmd = L"qual:lossless"; break;
        case kIdAboutCloseSmart: cmd = L"close:smart"; break;
        case kIdAboutCloseTray: cmd = L"close:tray"; break;
        case kIdAboutCloseExit: cmd = L"close:exit"; break;
        case kIdAboutSrcManage: cmd = L"src_sw"; break;
        case kIdAboutSrcTransfer: cmd = L"tf:sources"; break;
        case kIdAboutVipManage: cmd = L"vip"; break;
        case kIdAboutVipTransfer: cmd = L"tf:vip"; break;
        case kIdAboutUserClear: cmd = L"clear"; break;
        case kIdAboutUserTransfer: cmd = L"tf:user"; break;
        case kIdAboutCopyCore: cmd = L"copy_core"; break;
        case kIdAboutPickDir: cmd = L"pick_dir"; break;
        case kIdAboutProxyOn:
          if (st->cur_proxy) return 0;
          cmd = L"proxy";
          break;
        case kIdAboutProxyOff:
          if (!st->cur_proxy) return 0;
          cmd = L"proxy";
          break;
        case kIdAboutAutoUpdate: cmd = st->cur_auto_check_update ? L"auto_update:off" : L"auto_update:on"; break;
        case kIdAboutCheckUpdate:
          if (st->checking_update) return 0;
          if (!st->has_available_update) {
            st->checking_update = true;
            st->check_spin_frame = 0;
            if (st->btn_check_update) {
              EnableWindow(st->btn_check_update, FALSE);
              InvalidateRect(st->btn_check_update, nullptr, FALSE);
            }
            SetTimer(hwnd, kTimerAboutCheckSpin, 70, nullptr);
            std::thread([hwnd, st]() {
              MuzikoClient cli;
              UpdateInfo info;
              std::string err;
              bool ok = cli.check_update(true, info, err);
              if (!st->alive.load()) return;
              {
                std::lock_guard<std::mutex> lk(st->check_mu);
                st->check_ok = ok;
                st->check_result = std::move(info);
                st->check_err = std::move(err);
              }
              if (st->alive.load() && IsWindow(hwnd)) {
                PostMessageW(hwnd, kMsgAboutCheckDone, 0, 0);
              }
            }).detach();
            return 0;
          }
          cmd = L"check_update";
          break;
        default:
          break;
      }
      if (cmd.empty()) break;

      if (st->on_live_cmd && st->on_live_cmd(cmd)) {
        // 实时刷新本弹窗主题与选中态并保持打开
        std::string fam = about_theme_family(st->cur_theme);
        int mode = about_theme_mode(st->cur_theme);
        bool theme_changed = false;
        if (cmd == L"theme:fam_red") {
          st->cur_theme = compose_theme_name("red", fam == "paper" ? 2 : mode);
          theme_changed = true;
        } else if (cmd == L"theme:fam_green") {
          st->cur_theme = compose_theme_name("green", fam == "paper" ? 2 : mode);
          theme_changed = true;
        } else if (cmd == L"theme:paper") {
          st->cur_theme = "paper";
          theme_changed = true;
        } else if (cmd == L"theme:mode_light" && fam != "paper") {
          st->cur_theme = compose_theme_name(fam, 0);
          theme_changed = true;
        } else if (cmd == L"theme:mode_dark" && fam != "paper") {
          st->cur_theme = compose_theme_name(fam, 1);
          theme_changed = true;
        } else if (cmd == L"theme:mode_auto" && fam != "paper") {
          st->cur_theme = compose_theme_name(fam, 2);
          theme_changed = true;
        } else if (cmd == L"qual:standard") {
          st->cur_quality = AudioQuality::Standard;
        } else if (cmd == L"qual:high") {
          st->cur_quality = AudioQuality::High;
        } else if (cmd == L"qual:lossless") {
          st->cur_quality = AudioQuality::Lossless;
        } else if (cmd == L"close:smart") {
          st->cur_close = CloseBehavior::Smart;
        } else if (cmd == L"close:tray") {
          st->cur_close = CloseBehavior::MinimizeToTray;
        } else if (cmd == L"close:exit") {
          st->cur_close = CloseBehavior::Exit;
        } else if (cmd == L"proxy") {
          st->cur_proxy = !st->cur_proxy;
        } else if (cmd == L"auto_update:on" || cmd == L"auto_update:off") {
          st->cur_auto_check_update = (cmd == L"auto_update:on");
        } else if (cmd == L"copy_core") {
          if (st->btn_copy_core) {
            st->copied_core_hint = true;
            SetWindowTextW(st->btn_copy_core, tr(L"已复制服务地址 ✓", L"Copied URL ✓"));
            SetTimer(hwnd, kTimerAboutCopyReset, 1400, nullptr);
          }
        }
        if (theme_changed) {
          ThemePalette pal = resolve_theme(st->cur_theme);
          set_dialog_theme(pal);
          st->tg.rebuild(pal);
          about_sync_theme_controls(hwnd, st.get());
        } else {
          st->tg.rebuild(current_dialog_theme());
          about_sync_theme_controls(hwnd, st.get());
        }
        return 0;
      }

      st->clicked_cmd = cmd;
      st->action = AboutAction::Command;
      st->done = true;
      DestroyWindow(hwnd);
      return 0;
    }
    case WM_CLOSE:
      if (st) {
        st->action = AboutAction::Close;
        st->done = true;
      }
      DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      KillTimer(hwnd, kTimerAboutCopyReset);
      KillTimer(hwnd, kTimerAboutCheckSpin);
      if (st) {
        st->alive.store(false);
        auto del_f = [](HFONT& f) {
          if (f) {
            DeleteObject(f);
            f = nullptr;
          }
        };
        del_f(st->font_title);
        del_f(st->font_sec);
        del_f(st->font_body);
        del_f(st->font_small);
        del_f(st->font_link);
      }
      return 0;
    default:
      break;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

// ============================================================================
// 主题化「平台账号」弹窗 (show_vip_dialog)
// ============================================================================

constexpr int kIdVipWebBase = 6100;
constexpr int kIdVipQrBase = 6200;
constexpr int kIdVipManualBase = 6300;
constexpr int kIdVipLogoutBase = 6400;

struct VipRowUi {
  RECT card_rc{};
  RECT dot_rc{};
  COLORREF dot_color = RGB(140, 145, 155);
  HWND lbl_name = nullptr;
  HWND lbl_status = nullptr;
  HWND btn_web = nullptr;
  HWND btn_qr = nullptr;
  HWND btn_manual = nullptr;
  HWND btn_logout = nullptr;
};

struct VipDialogState {
  ServiceSummary summary;
  std::vector<SourceMeta> sources;
  std::vector<VIPStatus> vip_list;
  VipActionCallback on_action;

  std::wstring clicked;
  bool done = false;

  UINT dpi = 96;
  HFONT font_body = nullptr;
  HFONT font_bold = nullptr;
  HFONT font_small = nullptr;
  DialogThemeGdi tg;

  std::vector<VipRowUi> rows;
  std::vector<HWND> card_statics;
  std::vector<HWND> muted_statics;
};

void vip_sync_rows(HWND hwnd, VipDialogState* st) {
  if (!st) return;
  for (size_t i = 0; i < st->sources.size() && i < st->rows.size(); ++i) {
    const auto& m = st->sources[i];
    auto& row = st->rows[i];
    auto it = std::find_if(st->vip_list.begin(), st->vip_list.end(),
                           [&](const VIPStatus& v) { return v.platform == m.id && v.logged_in; });
    bool logged = (it != st->vip_list.end());
    std::wstring status_txt;
    if (!logged) {
      row.dot_color = st->tg.text_sec;
      status_txt = tr(L"未登录", L"Not signed in");
    } else if (it->token_state == "valid") {
      row.dot_color = RGB(24, 184, 106);
      status_txt = tr(L"有效", L"Valid");
    } else if (it->token_state == "invalid") {
      row.dot_color = st->tg.danger;
      status_txt = tr(L"已失效", L"Expired");
    } else {
      row.dot_color = RGB(217, 119, 6);
      status_txt = tr(L"待验证", L"Unverified");
    }
    if (logged) {
      if (!it->nickname.empty()) {
        status_txt += L" · " + utf8_to_wide(it->nickname);
      }
      if (!it->vip_label.empty()) {
        status_txt += L" (" + utf8_to_wide(it->vip_label) + L")";
      }
    }
    if (row.lbl_status) SetWindowTextW(row.lbl_status, status_txt.c_str());
    if (row.btn_logout) ShowWindow(row.btn_logout, (!st->summary.read_only && logged) ? SW_SHOW : SW_HIDE);
  }
  RedrawWindow(hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN);
}

LRESULT CALLBACK vip_wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<VipDialogState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  switch (msg) {
    case WM_NCCREATE:
      SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
      return TRUE;
    case WM_CREATE: {
      if (!st) return -1;
      UINT dpi = st->dpi ? st->dpi : 96;
      auto S = [&](int d) { return scale_px(d, dpi); };
      st->tg.rebuild(current_dialog_theme());
      apply_dark_titlebar(hwnd, st->tg.is_dark);

      st->font_body = make_ui_font(13, dpi, FW_NORMAL);
      st->font_bold = make_ui_font(14, dpi, FW_SEMIBOLD);
      st->font_small = make_ui_font(12, dpi, FW_NORMAL);

      RECT cli{};
      GetClientRect(hwnd, &cli);
      int cw = cli.right - cli.left;
      int pad = S(18);
      int card_w = cw - pad * 2;
      int y = S(16);

      const wchar_t* desc = st->summary.read_only
                                ? tr(L"当前连接为只读模式，平台账号由主用户统一管理。",
                                     L"Read-only mode: platform accounts are managed by the host.")
                                : tr(L"支持扫码或输入凭据登录各平台账号，解锁高音质、云歌单与推送。",
                                     L"Sign in with QR or Cookie to unlock high quality audio and cloud playlists.");
      HWND desc_lbl = CreateWindowExW(0, L"STATIC", desc, WS_CHILD | WS_VISIBLE | SS_NOPREFIX,
                                      pad, y, card_w, S(34), hwnd, nullptr, nullptr, nullptr);
      SendMessageW(desc_lbl, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_small), TRUE);
      st->muted_statics.push_back(desc_lbl);
      y += S(40);

      auto mk_btn = [&](const wchar_t* text, int x, int yy, int w, int h, int id) {
        HWND c = CreateWindowExW(0, L"BUTTON", text, WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
                                 x, yy, w, h, hwnd, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), nullptr, nullptr);
        SendMessageW(c, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_small), TRUE);
        return c;
      };

      int row_h = S(64);
      int row_gap = S(10);
      st->rows.resize(st->sources.size());

      for (size_t i = 0; i < st->sources.size(); ++i) {
        const auto& m = st->sources[i];
        auto& row = st->rows[i];
        row.card_rc = {pad, y, pad + card_w, y + row_h};
        int dot_sz = S(10);
        int dot_x = pad + S(14);
        int dot_y = y + S(16);
        row.dot_rc = {dot_x, dot_y, dot_x + dot_sz, dot_y + dot_sz};

        // 右侧按钮从右向左排布
        int bx = pad + card_w - S(12);
        int bh = S(28);
        int by = y + (row_h - bh) / 2;
        int bgap = S(6);

        if (!st->summary.read_only) {
          int w_out = S(58);
          bx -= w_out;
          row.btn_logout = mk_btn(tr(L"退出", L"Sign Out"), bx, by, w_out, bh, kIdVipLogoutBase + static_cast<int>(i));
          bx -= bgap;

          int w_man = S(72);
          bx -= w_man;
          row.btn_manual = mk_btn(tr(L"输入凭据", L"Cookie"), bx, by, w_man, bh, kIdVipManualBase + static_cast<int>(i));
          bx -= bgap;

          if (m.supports_qr) {
            int w_qr = S(72);
            bx -= w_qr;
            row.btn_qr = mk_btn(tr(L"扫码登录", L"Scan"), bx, by, w_qr, bh, kIdVipQrBase + static_cast<int>(i));
            bx -= bgap;
          }
        }
        std::wstring login_u = utf8_to_wide(m.login_url);
        if (!login_u.empty() && is_http_url(login_u.c_str())) {
          int w_web = S(58);
          bx -= w_web;
          row.btn_web = mk_btn(tr(L"官网 ↗", L"Web ↗"), bx, by, w_web, bh, kIdVipWebBase + static_cast<int>(i));
          bx -= bgap;
        }

        int text_x = dot_x + dot_sz + S(10);
        int text_w = std::max<int>(S(80), bx - text_x);
        std::wstring pname = utf8_to_wide(m.name.empty() ? m.id : m.name);
        row.lbl_name = CreateWindowExW(0, L"STATIC", pname.c_str(),
                                       WS_CHILD | WS_VISIBLE | SS_NOPREFIX | SS_ENDELLIPSIS,
                                       text_x, y + S(11), text_w, S(20), hwnd, nullptr, nullptr, nullptr);
        SendMessageW(row.lbl_name, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_bold), TRUE);
        st->card_statics.push_back(row.lbl_name);

        row.lbl_status = CreateWindowExW(0, L"STATIC", L"",
                                         WS_CHILD | WS_VISIBLE | SS_NOPREFIX | SS_ENDELLIPSIS,
                                         text_x, y + S(35), text_w, S(18), hwnd, nullptr, nullptr, nullptr);
        SendMessageW(row.lbl_status, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_small), TRUE);
        st->card_statics.push_back(row.lbl_status);
        st->muted_statics.push_back(row.lbl_status);

        y += row_h + row_gap;
      }

      y += S(6);
      int close_w = S(84), close_h = S(32);
      HWND btn_close = CreateWindowExW(0, L"BUTTON", tr(L"关闭", L"Close"),
                                       WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
                                       pad + card_w - close_w, y, close_w, close_h, hwnd,
                                       reinterpret_cast<HMENU>(static_cast<INT_PTR>(IDCANCEL)), nullptr, nullptr);
      SendMessageW(btn_close, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_body), TRUE);
      y += close_h + S(18);

      RECT win_rc{};
      GetWindowRect(hwnd, &win_rc);
      int nc_h = (win_rc.bottom - win_rc.top) - (cli.bottom - cli.top);
      int target_win_h = y + nc_h;
      int target_win_w = win_rc.right - win_rc.left;
      POINT cp = center_dialog_pos(GetWindow(hwnd, GW_OWNER), target_win_w, target_win_h);
      SetWindowPos(hwnd, nullptr, cp.x, cp.y, target_win_w, target_win_h, SWP_NOZORDER | SWP_NOACTIVATE);

      vip_sync_rows(hwnd, st.get());
      return 0;
    }
    case WM_ERASEBKGND:
      if (st && st->tg.br_bg) {
        RECT rc{};
        GetClientRect(hwnd, &rc);
        FillRect(reinterpret_cast<HDC>(wp), &rc, st->tg.br_bg);
        return 1;
      }
      break;
    case WM_PAINT: {
      PAINTSTRUCT ps{};
      HDC hdc = BeginPaint(hwnd, &ps);
      if (st) {
        int rad = scale_px(10, st->dpi);
        for (const auto& row : st->rows) {
          draw_round_box(hdc, row.card_rc, rad, st->tg.card, st->tg.border, 1);
          HBRUSH dbr = CreateSolidBrush(row.dot_color);
          HPEN npen = static_cast<HPEN>(GetStockObject(NULL_PEN));
          HGDIOBJ ob = SelectObject(hdc, dbr);
          HGDIOBJ op = SelectObject(hdc, npen);
          Ellipse(hdc, row.dot_rc.left, row.dot_rc.top, row.dot_rc.right, row.dot_rc.bottom);
          SelectObject(hdc, ob);
          SelectObject(hdc, op);
          DeleteObject(dbr);
        }
      }
      EndPaint(hwnd, &ps);
      return 0;
    }
    case WM_CTLCOLORDLG:
      if (st && st->tg.br_bg) return reinterpret_cast<LRESULT>(st->tg.br_bg);
      break;
    case WM_CTLCOLORSTATIC:
      if (st && st->tg.br_bg) {
        HWND ctrl = reinterpret_cast<HWND>(lp);
        HDC hdc = reinterpret_cast<HDC>(wp);
        bool in_card = std::find(st->card_statics.begin(), st->card_statics.end(), ctrl) != st->card_statics.end();
        bool muted = std::find(st->muted_statics.begin(), st->muted_statics.end(), ctrl) != st->muted_statics.end();
        SetTextColor(hdc, muted ? st->tg.text_sec : st->tg.text);
        SetBkMode(hdc, TRANSPARENT);
        return reinterpret_cast<LRESULT>(in_card ? st->tg.br_card : st->tg.br_bg);
      }
      break;
    case WM_DRAWITEM:
      if (st && lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp);
        int id = static_cast<int>(dis->CtlID);
        if (id == IDCANCEL) {
          draw_themed_button(dis, st->tg, BtnStyle::Primary, st->dpi, false, false);
        } else if (id >= kIdVipLogoutBase && id < kIdVipLogoutBase + 100) {
          draw_themed_button(dis, st->tg, BtnStyle::Danger, st->dpi, false, true);
        } else if (id >= kIdVipQrBase && id < kIdVipQrBase + 100) {
          draw_themed_button(dis, st->tg, BtnStyle::Primary, st->dpi, false, true);
        } else {
          draw_themed_button(dis, st->tg, BtnStyle::Secondary, st->dpi, false, true);
        }
        return TRUE;
      }
      break;
    case WM_COMMAND: {
      if (!st) break;
      int id = LOWORD(wp);
      if (id == IDCANCEL) {
        st->done = true;
        DestroyWindow(hwnd);
        return 0;
      }
      if (id >= kIdVipWebBase && id < kIdVipWebBase + static_cast<int>(st->sources.size())) {
        std::wstring u = utf8_to_wide(st->sources[static_cast<size_t>(id - kIdVipWebBase)].login_url);
        if (is_http_url(u.c_str())) ShellExecuteW(hwnd, L"open", u.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
        return 0;
      }
      std::wstring act;
      if (id >= kIdVipQrBase && id < kIdVipQrBase + static_cast<int>(st->sources.size())) {
        act = L"qr:" + std::to_wstring(id - kIdVipQrBase);
      } else if (id >= kIdVipManualBase && id < kIdVipManualBase + static_cast<int>(st->sources.size())) {
        act = L"manual:" + std::to_wstring(id - kIdVipManualBase);
      } else if (id >= kIdVipLogoutBase && id < kIdVipLogoutBase + static_cast<int>(st->sources.size())) {
        act = L"logout:" + std::to_wstring(id - kIdVipLogoutBase);
      }
      if (act.empty()) break;

      if (st->on_action && st->on_action(act, st->vip_list)) {
        st->tg.rebuild(current_dialog_theme());
        apply_dark_titlebar(hwnd, st->tg.is_dark);
        vip_sync_rows(hwnd, st.get());
        return 0;
      }
      st->clicked = act;
      st->done = true;
      DestroyWindow(hwnd);
      return 0;
    }
    case WM_CLOSE:
      if (st) st->done = true;
      DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      if (st) {
        if (st->font_body) { DeleteObject(st->font_body); st->font_body = nullptr; }
        if (st->font_bold) { DeleteObject(st->font_bold); st->font_bold = nullptr; }
        if (st->font_small) { DeleteObject(st->font_small); st->font_small = nullptr; }
      }
      return 0;
    default:
      break;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

// ============================================================================
// 主题化「加入歌单」弹窗 (show_add_to_playlist_dialog)
// ============================================================================

constexpr int kIdAddPlEdit = 7001;
constexpr int kIdAddPlCreate = 7002;
constexpr int kIdAddPlList = 7003;

struct AddToPlaylistState {
  TrackItem track;
  std::vector<PlaylistInfo> playlists;
  std::vector<bool> contains_track;
  AddToPlaylistResult result;
  bool done = false;

  UINT dpi = 96;
  HFONT font_bold = nullptr;
  HFONT font_body = nullptr;
  HFONT font_small = nullptr;
  HWND hwnd_edit = nullptr;
  HWND hwnd_create = nullptr;
  HWND hwnd_list = nullptr;
  std::vector<HWND> muted_statics;
  DialogThemeGdi tg;
};

LRESULT CALLBACK add_pl_wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<AddToPlaylistState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  switch (msg) {
    case WM_NCCREATE:
      SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
      return TRUE;
    case WM_CREATE: {
      if (!st) return -1;
      UINT dpi = st->dpi ? st->dpi : 96;
      auto S = [&](int d) { return scale_px(d, dpi); };
      st->tg.rebuild(current_dialog_theme());
      apply_dark_titlebar(hwnd, st->tg.is_dark);

      st->font_bold = make_ui_font(14, dpi, FW_SEMIBOLD);
      st->font_body = make_ui_font(13, dpi, FW_NORMAL);
      st->font_small = make_ui_font(12, dpi, FW_NORMAL);

      RECT cli{};
      GetClientRect(hwnd, &cli);
      int cw = cli.right - cli.left;
      int ch = cli.bottom - cli.top;
      int pad = S(18);
      int inner_w = cw - pad * 2;
      int y = S(14);

      std::wstring track_desc = utf8_to_wide(st->track.title);
      if (!st->track.artist.empty()) track_desc += L" · " + utf8_to_wide(st->track.artist);
      HWND lbl_tr = CreateWindowExW(0, L"STATIC", track_desc.c_str(),
                                    WS_CHILD | WS_VISIBLE | SS_NOPREFIX | SS_ENDELLIPSIS,
                                    pad, y, inner_w, S(20), hwnd, nullptr, nullptr, nullptr);
      SendMessageW(lbl_tr, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_small), TRUE);
      st->muted_statics.push_back(lbl_tr);
      y += S(26);

      // 顶部内联新建歌单行
      int btn_w = S(96), edit_h = S(30), gap = S(8);
      st->hwnd_edit = CreateWindowExW(0, L"EDIT", L"",
                                      WS_CHILD | WS_VISIBLE | WS_BORDER | WS_TABSTOP | ES_AUTOHSCROLL,
                                      pad, y, inner_w - btn_w - gap, edit_h, hwnd,
                                      reinterpret_cast<HMENU>(static_cast<INT_PTR>(kIdAddPlEdit)), nullptr, nullptr);
      SendMessageW(st->hwnd_edit, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_body), TRUE);
      SendMessageW(st->hwnd_edit, EM_SETCUEBANNER, TRUE,
                   reinterpret_cast<LPARAM>(tr(L"新建歌单名称…", L"New playlist name…")));

      st->hwnd_create = CreateWindowExW(0, L"BUTTON", tr(L"新建并加入", L"Create & Add"),
                                        WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
                                        pad + inner_w - btn_w, y, btn_w, edit_h, hwnd,
                                        reinterpret_cast<HMENU>(static_cast<INT_PTR>(kIdAddPlCreate)), nullptr, nullptr);
      SendMessageW(st->hwnd_create, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_small), TRUE);
      EnableWindow(st->hwnd_create, FALSE);
      y += edit_h + S(14);

      // 已有歌单列表标题
      std::wstring sec_txt = std::wstring(tr(L"自建歌单", L"My Playlists")) + L" (" +
                             std::to_wstring(st->playlists.size()) + L")";
      HWND lbl_sec = CreateWindowExW(0, L"STATIC", sec_txt.c_str(),
                                     WS_CHILD | WS_VISIBLE | SS_NOPREFIX,
                                     pad, y, inner_w, S(18), hwnd, nullptr, nullptr, nullptr);
      SendMessageW(lbl_sec, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_small), TRUE);
      st->muted_statics.push_back(lbl_sec);
      y += S(22);

      int cancel_h = S(32);
      int list_h = ch - y - cancel_h - S(26);
      if (st->playlists.empty()) {
        HWND lbl_empty = CreateWindowExW(0, L"STATIC",
                                         tr(L"暂无自建歌单，请在上方输入名称新建", L"No playlists yet — create one above"),
                                         WS_CHILD | WS_VISIBLE | SS_CENTER | SS_CENTERIMAGE | SS_NOPREFIX,
                                         pad, y, inner_w, list_h, hwnd, nullptr, nullptr, nullptr);
        SendMessageW(lbl_empty, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_body), TRUE);
        st->muted_statics.push_back(lbl_empty);
      } else {
        st->hwnd_list = CreateWindowExW(0, L"LISTBOX", L"",
                                        WS_CHILD | WS_VISIBLE | WS_TABSTOP | WS_VSCROLL | WS_BORDER |
                                        LBS_OWNERDRAWFIXED | LBS_NOTIFY | LBS_NOINTEGRALHEIGHT,
                                        pad, y, inner_w, list_h, hwnd,
                                        reinterpret_cast<HMENU>(static_cast<INT_PTR>(kIdAddPlList)), nullptr, nullptr);
        SendMessageW(st->hwnd_list, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_body), TRUE);
        SendMessageW(st->hwnd_list, LB_SETITEMHEIGHT, 0, S(40));
        for (size_t i = 0; i < st->playlists.size(); ++i) {
          SendMessageW(st->hwnd_list, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(L""));
        }
      }

      int cw_btn = S(82);
      HWND btn_cancel = CreateWindowExW(0, L"BUTTON", tr(L"取消", L"Cancel"),
                                        WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
                                        pad + inner_w - cw_btn, ch - S(14) - cancel_h, cw_btn, cancel_h, hwnd,
                                        reinterpret_cast<HMENU>(static_cast<INT_PTR>(IDCANCEL)), nullptr, nullptr);
      SendMessageW(btn_cancel, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_body), TRUE);
      SetFocus(st->playlists.empty() ? st->hwnd_edit : st->hwnd_list);
      return 0;
    }
    case WM_ERASEBKGND:
      if (st && st->tg.br_bg) {
        RECT rc{};
        GetClientRect(hwnd, &rc);
        FillRect(reinterpret_cast<HDC>(wp), &rc, st->tg.br_bg);
        return 1;
      }
      break;
    case WM_CTLCOLORDLG:
      if (st && st->tg.br_bg) return reinterpret_cast<LRESULT>(st->tg.br_bg);
      break;
    case WM_CTLCOLORSTATIC:
      if (st && st->tg.br_bg) {
        HWND ctrl = reinterpret_cast<HWND>(lp);
        bool muted = std::find(st->muted_statics.begin(), st->muted_statics.end(), ctrl) != st->muted_statics.end();
        SetTextColor(reinterpret_cast<HDC>(wp), muted ? st->tg.text_sec : st->tg.text);
        SetBkMode(reinterpret_cast<HDC>(wp), TRANSPARENT);
        return reinterpret_cast<LRESULT>(st->tg.br_bg);
      }
      break;
    case WM_CTLCOLOREDIT:
      if (st && st->tg.br_surface) {
        SetTextColor(reinterpret_cast<HDC>(wp), st->tg.text);
        SetBkColor(reinterpret_cast<HDC>(wp), st->tg.surface);
        return reinterpret_cast<LRESULT>(st->tg.br_surface);
      }
      break;
    case WM_CTLCOLORLISTBOX:
      if (st && st->tg.br_surface) {
        SetTextColor(reinterpret_cast<HDC>(wp), st->tg.text);
        SetBkColor(reinterpret_cast<HDC>(wp), st->tg.surface);
        return reinterpret_cast<LRESULT>(st->tg.br_surface);
      }
      break;
    case WM_MEASUREITEM:
      if (st && lp) {
        auto* mis = reinterpret_cast<MEASUREITEMSTRUCT*>(lp);
        if (mis->CtlID == kIdAddPlList) {
          mis->itemHeight = static_cast<UINT>(scale_px(40, st->dpi));
          return TRUE;
        }
      }
      break;
    case WM_DRAWITEM:
      if (st && lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp);
        if (dis->CtlID == kIdAddPlList) {
          if (dis->itemID == static_cast<UINT>(-1) || dis->itemID >= st->playlists.size()) return TRUE;
          HDC hdc = dis->hDC;
          RECT rc = dis->rcItem;
          bool sel = (dis->itemState & ODS_SELECTED) != 0;
          FillRect(hdc, &rc, sel ? st->tg.br_accent_soft : st->tg.br_surface);

          const auto& pl = st->playlists[dis->itemID];
          bool has_it = dis->itemID < st->contains_track.size() && st->contains_track[dis->itemID];

          int px = scale_px(12, st->dpi);
          std::wstring count_str = std::to_wstring(pl.items.size()) + tr(L" 首", L" tracks");
          if (has_it) count_str = std::wstring(tr(L"已在歌单 · ", L"Added · ")) + count_str;

          SetBkMode(hdc, TRANSPARENT);
          HGDIOBJ old_f = SelectObject(hdc, st->font_small);
          RECT r_cnt = rc;
          r_cnt.right -= px;
          SetTextColor(hdc, has_it ? st->tg.accent : st->tg.text_sec);
          RECT calc_cnt = r_cnt;
          DrawTextW(hdc, count_str.c_str(), -1, &calc_cnt, DT_CALCRECT | DT_SINGLELINE | DT_NOPREFIX);
          int cnt_w = (calc_cnt.right - calc_cnt.left) + scale_px(8, st->dpi);
          DrawTextW(hdc, count_str.c_str(), -1, &r_cnt, DT_RIGHT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);

          SelectObject(hdc, st->font_body);
          SetTextColor(hdc, sel ? st->tg.accent : st->tg.text);
          RECT r_name = rc;
          r_name.left += px;
          r_name.right -= px + cnt_w;
          std::wstring wname = utf8_to_wide(pl.name);
          DrawTextW(hdc, wname.c_str(), -1, &r_name, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
          SelectObject(hdc, old_f);

          RECT sep{rc.left + px, rc.bottom - 1, rc.right - px, rc.bottom};
          FillRect(hdc, &sep, st->tg.br_border);
          return TRUE;
        }
        BtnStyle style = (dis->CtlID == kIdAddPlCreate) ? BtnStyle::Primary : BtnStyle::Secondary;
        draw_themed_button(dis, st->tg, style, st->dpi);
        return TRUE;
      }
      break;
    case WM_COMMAND: {
      if (!st) break;
      int id = LOWORD(wp);
      int code = HIWORD(wp);
      if (id == kIdAddPlEdit && code == EN_CHANGE) {
        std::wstring cur = read_edit_text(st->hwnd_edit);
        EnableWindow(st->hwnd_create, has_non_space(cur) ? TRUE : FALSE);
        InvalidateRect(st->hwnd_create, nullptr, FALSE);
        return 0;
      }
      if (id == kIdAddPlCreate) {
        std::string name = trim_ascii_ws(wide_to_utf8(read_edit_text(st->hwnd_edit)));
        if (name.empty()) return 0;
        st->result.accepted = true;
        st->result.create_new = true;
        st->result.new_name = std::move(name);
        st->done = true;
        DestroyWindow(hwnd);
        return 0;
      }
      if (id == kIdAddPlList && (code == LBN_SELCHANGE || code == LBN_DBLCLK)) {
        LRESULT sel = SendMessageW(st->hwnd_list, LB_GETCURSEL, 0, 0);
        if (sel != LB_ERR && static_cast<size_t>(sel) < st->playlists.size()) {
          st->result.accepted = true;
          st->result.create_new = false;
          st->result.playlist_id = st->playlists[static_cast<size_t>(sel)].id;
          st->done = true;
          DestroyWindow(hwnd);
        }
        return 0;
      }
      if (id == IDCANCEL) {
        st->done = true;
        DestroyWindow(hwnd);
        return 0;
      }
      break;
    }
    case WM_CLOSE:
      if (st) st->done = true;
      DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      if (st) {
        if (st->font_bold) { DeleteObject(st->font_bold); st->font_bold = nullptr; }
        if (st->font_body) { DeleteObject(st->font_body); st->font_body = nullptr; }
        if (st->font_small) { DeleteObject(st->font_small); st->font_small = nullptr; }
      }
      return 0;
    default:
      break;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

// ============================================================================
// 主题化「曲目详情」弹窗 (show_track_info)
// ============================================================================

constexpr UINT kMsgTrackInfoOrigin = WM_APP + 72;
constexpr UINT_PTR kTimerTrackInfoCopied = 712;
constexpr int kIdTrackInfoCopyAll = 7101;

struct TrackInfoRow {
  std::wstring label;
  std::string value_utf8;
  std::wstring value_w;
  bool copyable = true;
  bool is_origin_placeholder = false;
  RECT rc{};
};

struct TrackInfoState {
  TrackItem track;
  TrackInfoOptions opts;
  std::vector<TrackInfoRow> rows;
  bool done = false;
  int hover_idx = -1;
  int scroll_y = 0;
  int content_h = 0;
  RECT list_rc{};

  UINT dpi = 96;
  HFONT font_body = nullptr;
  HFONT font_small = nullptr;
  HWND lbl_hint = nullptr;
  HWND btn_copy_all = nullptr;
  HWND btn_close = nullptr;
  DialogThemeGdi tg;

  std::atomic<bool> alive{true};
  std::mutex mu;
  std::string pending_origin;
};

void track_info_layout_rows(HWND hwnd, TrackInfoState* st) {
  if (!st) return;
  auto S = [&](int d) { return scale_px(d, st->dpi); };
  int lbl_w = S(86);
  int pad_x = S(14);
  int val_w = std::max<int>(S(120), (st->list_rc.right - st->list_rc.left) - pad_x * 2 - lbl_w - S(10));
  int y = 0;
  HDC hdc = GetDC(hwnd);
  HGDIOBJ old_f = hdc ? SelectObject(hdc, st->font_body) : nullptr;
  for (auto& r : st->rows) {
    int h = S(34);
    if (hdc) {
      RECT calc{0, 0, val_w, 0};
      DrawTextW(hdc, r.value_w.c_str(), -1, &calc, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX);
      h = std::clamp<int>(calc.bottom + S(16), S(34), S(96));
    }
    r.rc = {st->list_rc.left, y, st->list_rc.right, y + h};
    y += h;
  }
  if (hdc) {
    if (old_f) SelectObject(hdc, old_f);
    ReleaseDC(hwnd, hdc);
  }
  st->content_h = y;
  int view_h = st->list_rc.bottom - st->list_rc.top;
  int max_scroll = std::max<int>(0, st->content_h - view_h);
  st->scroll_y = std::clamp(st->scroll_y, 0, max_scroll);
  SCROLLINFO si{sizeof(si), SIF_RANGE | SIF_PAGE | SIF_POS, 0,
                std::max<int>(0, st->content_h - 1), static_cast<UINT>(std::max<int>(1, view_h)),
                st->scroll_y, 0};
  SetScrollInfo(hwnd, SB_VERT, &si, TRUE);
  ShowScrollBar(hwnd, SB_VERT, st->content_h > view_h ? TRUE : FALSE);
}

int track_info_hit_row(const TrackInfoState* st, POINT pt) {
  if (!st || !PtInRect(&st->list_rc, pt)) return -1;
  int rel_y = (pt.y - st->list_rc.top) + st->scroll_y;
  for (size_t i = 0; i < st->rows.size(); ++i) {
    if (rel_y >= st->rows[i].rc.top && rel_y < st->rows[i].rc.bottom) {
      return static_cast<int>(i);
    }
  }
  return -1;
}

void track_info_do_copy(HWND hwnd, TrackInfoState* st, const std::string& utf8, const std::wstring& feedback) {
  if (!st || utf8.empty()) return;
  if (st->opts.on_copy) {
    st->opts.on_copy(utf8);
  } else {
    copy_utf8_to_clipboard(hwnd, utf8);
  }
  if (st->lbl_hint) {
    SetWindowTextW(st->lbl_hint, feedback.c_str());
    InvalidateRect(st->lbl_hint, nullptr, TRUE);
    SetTimer(hwnd, kTimerTrackInfoCopied, 1500, nullptr);
  }
}

LRESULT CALLBACK track_info_wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<TrackInfoState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  switch (msg) {
    case WM_NCCREATE:
      SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
      return TRUE;
    case WM_CREATE: {
      if (!st) return -1;
      UINT dpi = st->dpi ? st->dpi : 96;
      auto S = [&](int d) { return scale_px(d, dpi); };
      st->tg.rebuild(current_dialog_theme());
      apply_dark_titlebar(hwnd, st->tg.is_dark);

      st->font_body = make_ui_font(13, dpi, FW_NORMAL);
      st->font_small = make_ui_font(12, dpi, FW_NORMAL);

      RECT cli{};
      GetClientRect(hwnd, &cli);
      int cw = cli.right - cli.left;
      int ch = cli.bottom - cli.top;
      int pad = S(18);
      int bh = S(32);

      st->lbl_hint = CreateWindowExW(0, L"STATIC",
                                     tr(L"点击任意行复制内容，或点击底部「复制全部」",
                                        L"Click any row to copy, or click \"Copy All\" below"),
                                     WS_CHILD | WS_VISIBLE | SS_NOPREFIX | SS_ENDELLIPSIS,
                                     pad, S(14), cw - pad * 2, S(20), hwnd, nullptr, nullptr, nullptr);
      SendMessageW(st->lbl_hint, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_small), TRUE);

      st->list_rc = {pad, S(40), cw - pad, ch - S(16) - bh - S(12)};

      int bw_copy = S(92), bw_close = S(80), gap = S(8);
      int by = ch - S(14) - bh;
      st->btn_copy_all = CreateWindowExW(0, L"BUTTON", tr(L"复制全部", L"Copy All"),
                                         WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
                                         cw - pad - bw_close - gap - bw_copy, by, bw_copy, bh, hwnd,
                                         reinterpret_cast<HMENU>(static_cast<INT_PTR>(kIdTrackInfoCopyAll)), nullptr, nullptr);
      st->btn_close = CreateWindowExW(0, L"BUTTON", tr(L"关闭", L"Close"),
                                      WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
                                      cw - pad - bw_close, by, bw_close, bh, hwnd,
                                      reinterpret_cast<HMENU>(static_cast<INT_PTR>(IDCANCEL)), nullptr, nullptr);
      SendMessageW(st->btn_copy_all, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_body), TRUE);
      SendMessageW(st->btn_close, WM_SETFONT, reinterpret_cast<WPARAM>(st->font_body), TRUE);

      track_info_layout_rows(hwnd, st.get());

      // 若代理播放且为在线曲目，异步解析原始地址
      if (st->opts.is_proxied && st->track.kind == "online" &&
          !st->track.source.empty() && !st->track.rid.empty()) {
        std::string src = st->track.source;
        std::string rid = st->track.rid;
        std::string qual = quality_to_raw(st->opts.has_quality ? st->opts.quality : AudioQuality::High);
        std::thread([hwnd, st, src, rid, qual]() {
          json::Object args{{"kind", "online"}, {"source", src}, {"rid", rid}, {"quality", qual}};
          json::Value res;
          std::string err;
          std::string origin;
          if (MuzikoBridge::instance().invoke("url", args, res, err)) {
            origin = res.str("url");
          }
          if (!st->alive.load()) return;
          {
            std::lock_guard<std::mutex> lk(st->mu);
            st->pending_origin = std::move(origin);
          }
          if (st->alive.load()) PostMessageW(hwnd, kMsgTrackInfoOrigin, 0, 0);
        }).detach();
      }
      return 0;
    }
    case kMsgTrackInfoOrigin: {
      if (!st) return 0;
      std::string origin;
      {
        std::lock_guard<std::mutex> lk(st->mu);
        origin = std::move(st->pending_origin);
      }
      bool duplicate = origin.empty() || origin == st->opts.playback_url ||
                       origin == st->track.url || origin == st->track.direct_url ||
                       origin == st->track.raw_url;
      auto it = std::find_if(st->rows.begin(), st->rows.end(),
                             [](const TrackInfoRow& r) { return r.is_origin_placeholder; });
      if (it != st->rows.end()) {
        if (duplicate) {
          st->rows.erase(it);
        } else {
          it->value_utf8 = origin;
          it->value_w = utf8_to_wide(origin);
          it->copyable = true;
          it->is_origin_placeholder = false;
        }
        track_info_layout_rows(hwnd, st.get());
        InvalidateRect(hwnd, &st->list_rc, TRUE);
      }
      return 0;
    }
    case WM_ERASEBKGND:
      if (st && st->tg.br_bg) {
        RECT rc{};
        GetClientRect(hwnd, &rc);
        FillRect(reinterpret_cast<HDC>(wp), &rc, st->tg.br_bg);
        return 1;
      }
      break;
    case WM_PAINT: {
      PAINTSTRUCT ps{};
      HDC hdc = BeginPaint(hwnd, &ps);
      if (st) {
        auto S = [&](int d) { return scale_px(d, st->dpi); };
        int rad = S(10);
        draw_round_box(hdc, st->list_rc, rad, st->tg.card, st->tg.border, 1);

        int saved = SaveDC(hdc);
        RECT inner = st->list_rc;
        InflateRect(&inner, -1, -1);
        IntersectClipRect(hdc, inner.left, inner.top, inner.right, inner.bottom);

        int pad_x = S(14);
        int lbl_w = S(86);
        SetBkMode(hdc, TRANSPARENT);
        for (size_t i = 0; i < st->rows.size(); ++i) {
          const auto& r = st->rows[i];
          RECT draw_rc{inner.left, st->list_rc.top + r.rc.top - st->scroll_y,
                       inner.right, st->list_rc.top + r.rc.bottom - st->scroll_y};
          if (draw_rc.bottom < inner.top || draw_rc.top > inner.bottom) continue;

          if (static_cast<int>(i) == st->hover_idx && r.copyable) {
            FillRect(hdc, &draw_rc, st->tg.br_hover);
          }

          HGDIOBJ old_f = SelectObject(hdc, st->font_small);
          SetTextColor(hdc, st->tg.text_sec);
          RECT lrc{draw_rc.left + pad_x, draw_rc.top + S(8), draw_rc.left + pad_x + lbl_w, draw_rc.bottom - S(8)};
          DrawTextW(hdc, r.label.c_str(), -1, &lrc, DT_LEFT | DT_TOP | DT_SINGLELINE | DT_NOPREFIX);

          SelectObject(hdc, st->font_body);
          SetTextColor(hdc, r.copyable ? st->tg.text : st->tg.text_sec);
          RECT vrc{draw_rc.left + pad_x + lbl_w + S(10), draw_rc.top + S(8), draw_rc.right - pad_x, draw_rc.bottom - S(8)};
          DrawTextW(hdc, r.value_w.c_str(), -1, &vrc, DT_LEFT | DT_TOP | DT_WORDBREAK | DT_NOPREFIX | DT_END_ELLIPSIS);
          SelectObject(hdc, old_f);

          if (i + 1 < st->rows.size()) {
            RECT sep{draw_rc.left + pad_x, draw_rc.bottom - 1, draw_rc.right - pad_x, draw_rc.bottom};
            FillRect(hdc, &sep, st->tg.br_border);
          }
        }
        RestoreDC(hdc, saved);
      }
      EndPaint(hwnd, &ps);
      return 0;
    }
    case WM_MOUSEMOVE:
      if (st) {
        POINT pt{static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))};
        int hit = track_info_hit_row(st.get(), pt);
        if (hit != st->hover_idx) {
          st->hover_idx = hit;
          InvalidateRect(hwnd, &st->list_rc, FALSE);
        }
      }
      return 0;
    case WM_SETCURSOR:
      if (st && LOWORD(lp) == HTCLIENT) {
        POINT pt{};
        if (GetCursorPos(&pt) && ScreenToClient(hwnd, &pt)) {
          int hit = track_info_hit_row(st.get(), pt);
          if (hit >= 0 && st->rows[static_cast<size_t>(hit)].copyable) {
            SetCursor(LoadCursorW(nullptr, IDC_HAND));
            return TRUE;
          }
        }
      }
      break;
    case WM_LBUTTONUP:
      if (st) {
        POINT pt{static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))};
        int hit = track_info_hit_row(st.get(), pt);
        if (hit >= 0) {
          const auto& r = st->rows[static_cast<size_t>(hit)];
          if (r.copyable && !r.value_utf8.empty()) {
            track_info_do_copy(hwnd, st.get(), r.value_utf8,
                               std::wstring(tr(L"已复制：", L"Copied: ")) + r.label);
          }
        }
      }
      return 0;
    case WM_MOUSEWHEEL:
      if (st) {
        int view_h = st->list_rc.bottom - st->list_rc.top;
        int max_scroll = std::max<int>(0, st->content_h - view_h);
        if (max_scroll > 0) {
          int delta = GET_WHEEL_DELTA_WPARAM(wp);
          st->scroll_y = std::clamp(st->scroll_y - (delta / WHEEL_DELTA) * scale_px(36, st->dpi), 0, max_scroll);
          SCROLLINFO si{sizeof(si), SIF_POS, 0, 0, 0, st->scroll_y, 0};
          SetScrollInfo(hwnd, SB_VERT, &si, TRUE);
          InvalidateRect(hwnd, &st->list_rc, FALSE);
        }
        return 0;
      }
      break;
    case WM_VSCROLL:
      if (st) {
        int view_h = st->list_rc.bottom - st->list_rc.top;
        int max_scroll = std::max<int>(0, st->content_h - view_h);
        SCROLLINFO si{sizeof(si), SIF_ALL, 0, 0, 0, 0, 0};
        GetScrollInfo(hwnd, SB_VERT, &si);
        int y = si.nPos;
        switch (LOWORD(wp)) {
          case SB_LINEUP: y -= scale_px(24, st->dpi); break;
          case SB_LINEDOWN: y += scale_px(24, st->dpi); break;
          case SB_PAGEUP: y -= view_h; break;
          case SB_PAGEDOWN: y += view_h; break;
          case SB_THUMBTRACK: y = si.nTrackPos; break;
          default: break;
        }
        st->scroll_y = std::clamp(y, 0, max_scroll);
        si.fMask = SIF_POS;
        si.nPos = st->scroll_y;
        SetScrollInfo(hwnd, SB_VERT, &si, TRUE);
        InvalidateRect(hwnd, &st->list_rc, FALSE);
        return 0;
      }
      break;
    case WM_TIMER:
      if (wp == kTimerTrackInfoCopied && st) {
        KillTimer(hwnd, kTimerTrackInfoCopied);
        if (st->lbl_hint) {
          SetWindowTextW(st->lbl_hint, tr(L"点击任意行复制内容，或点击底部「复制全部」",
                                          L"Click any row to copy, or click \"Copy All\" below"));
          InvalidateRect(st->lbl_hint, nullptr, TRUE);
        }
        return 0;
      }
      break;
    case WM_CTLCOLORDLG:
      if (st && st->tg.br_bg) return reinterpret_cast<LRESULT>(st->tg.br_bg);
      break;
    case WM_CTLCOLORSTATIC:
      if (st && st->tg.br_bg) {
        SetTextColor(reinterpret_cast<HDC>(wp), st->tg.text_sec);
        SetBkMode(reinterpret_cast<HDC>(wp), TRANSPARENT);
        return reinterpret_cast<LRESULT>(st->tg.br_bg);
      }
      break;
    case WM_DRAWITEM:
      if (st && lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp);
        BtnStyle style = (dis->CtlID == kIdTrackInfoCopyAll) ? BtnStyle::Primary : BtnStyle::Secondary;
        draw_themed_button(dis, st->tg, style, st->dpi);
        return TRUE;
      }
      break;
    case WM_COMMAND:
      if (st) {
        int id = LOWORD(wp);
        if (id == kIdTrackInfoCopyAll) {
          std::string all;
          for (const auto& r : st->rows) {
            if (!r.copyable || r.value_utf8.empty()) continue;
            if (!all.empty()) all += "\r\n";
            all += wide_to_utf8(r.label) + ": " + r.value_utf8;
          }
          track_info_do_copy(hwnd, st.get(), all, tr(L"已复制全部曲目信息 ✓", L"Copied all track info ✓"));
          return 0;
        }
        if (id == IDCANCEL) {
          st->done = true;
          DestroyWindow(hwnd);
          return 0;
        }
      }
      break;
    case WM_CLOSE:
      if (st) st->done = true;
      DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      KillTimer(hwnd, kTimerTrackInfoCopied);
      if (st) {
        st->alive.store(false);
        if (st->font_body) { DeleteObject(st->font_body); st->font_body = nullptr; }
        if (st->font_small) { DeleteObject(st->font_small); st->font_small = nullptr; }
      }
      return 0;
    default:
      break;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

// ============================================================================
// 二维码解码与扫码登录 / 数据迁移弹窗
// ============================================================================

std::vector<uint8_t> decode_base64(const std::string& in) {
  std::vector<uint8_t> out;
  out.reserve(in.size() * 3 / 4);
  int val = 0, valb = -8;
  for (unsigned char c : in) {
    int d = (c >= 'A' && c <= 'Z') ? c - 'A' : (c >= 'a' && c <= 'z') ? c - 'a' + 26
          : (c >= '0' && c <= '9') ? c - '0' + 52 : (c == '+') ? 62 : (c == '/') ? 63 : -1;
    if (d < 0) continue;
    val = (val << 6) + d;
    if ((valb += 6) >= 0) {
      out.push_back(static_cast<uint8_t>((val >> valb) & 0xFF));
      valb -= 8;
    }
  }
  return out;
}

HBITMAP decode_png_hbitmap(const std::vector<uint8_t>& bytes, int& w_out, int& h_out) {
  w_out = h_out = 0;
  if (bytes.empty()) return nullptr;
  using Microsoft::WRL::ComPtr;
  ComPtr<IWICImagingFactory> fac;
  ComPtr<IWICStream> stream;
  ComPtr<IWICBitmapDecoder> dec;
  ComPtr<IWICBitmapFrameDecode> frame;
  ComPtr<IWICFormatConverter> conv;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&fac))) ||
      FAILED(fac->CreateStream(&stream)) ||
      FAILED(stream->InitializeFromMemory(const_cast<BYTE*>(bytes.data()), static_cast<DWORD>(bytes.size()))) ||
      FAILED(fac->CreateDecoderFromStream(stream.Get(), nullptr, WICDecodeMetadataCacheOnLoad, &dec)) ||
      FAILED(dec->GetFrame(0, &frame)) || FAILED(fac->CreateFormatConverter(&conv)) ||
      FAILED(conv->Initialize(frame.Get(), GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone, nullptr, 0.0, WICBitmapPaletteTypeCustom)))
    return nullptr;
  UINT w = 0, h = 0;
  conv->GetSize(&w, &h);
  if (!w || !h) return nullptr;
  BITMAPINFO bmi{};
  bmi.bmiHeader = {sizeof(BITMAPINFOHEADER), static_cast<LONG>(w), -static_cast<LONG>(h), 1, 32, BI_RGB, 0, 0, 0, 0, 0};
  void* bits = nullptr;
  HBITMAP bmp = CreateDIBSection(nullptr, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
  if (!bmp || !bits || FAILED(conv->CopyPixels(nullptr, w * 4, w * h * 4, static_cast<BYTE*>(bits)))) {
    if (bmp) DeleteObject(bmp);
    return nullptr;
  }
  w_out = static_cast<int>(w);
  h_out = static_cast<int>(h);
  return bmp;
}

void paint_qr_box(HDC hdc, const RECT& r, HBITMAP bmp, int bw, int bh, UINT dpi, const DialogThemeGdi& tg) {
  draw_round_box(hdc, r, scale_px(10, dpi), RGB(255, 255, 255), tg.border, 1);
  if (!bmp || bw <= 0 || bh <= 0) return;
  HDC mem = CreateCompatibleDC(hdc);
  HGDIOBJ old = SelectObject(mem, bmp);
  SetStretchBltMode(hdc, COLORONCOLOR);
  int p = scale_px(12, dpi);
  StretchBlt(hdc, r.left + p, r.top + p, (r.right - r.left) - p * 2, (r.bottom - r.top) - p * 2,
             mem, 0, 0, bw, bh, SRCCOPY);
  SelectObject(mem, old);
  DeleteDC(mem);
}

constexpr UINT kMsgQrLoaded = WM_APP + 61, kMsgQrPolled = WM_APP + 62;
constexpr UINT_PTR kTimerQrPoll = 701;
constexpr int kIdQrManual = 4002;

struct QRDialogState {
  std::string platform, session_id, pending_sid, pending_err;
  std::wstring platform_name;
  std::vector<uint8_t> pending_png;
  std::vector<VIPStatus> result_vips;
  VIPQRPoll pending_poll;
  bool has_result_vips = false, done = false, is_failed = false, is_refresh = false;
  QRLoginOutcome outcome = QRLoginOutcome::Cancelled;
  UINT dpi = 96;
  HFONT font = nullptr;
  HWND hwnd_status = nullptr;
  HBITMAP qr_bmp = nullptr;
  int qr_w = 0, qr_h = 0;
  RECT qr_rect{};
  DialogThemeGdi tg;
  std::atomic<bool> alive{true}, polling{false};
  std::atomic<int> gen{0};
  std::mutex mu;
};

void start_qr_fetch(HWND hwnd, const std::shared_ptr<QRDialogState>& st, bool refresh = false) {
  KillTimer(hwnd, kTimerQrPoll);
  st->session_id.clear();
  st->is_failed = false;
  st->is_refresh = refresh;
  SetWindowTextW(st->hwnd_status, refresh ? tr(L"正在刷新二维码…", L"Refreshing QR code…") : tr(L"正在获取二维码…", L"Fetching QR code…"));
  InvalidateRect(st->hwnd_status, nullptr, TRUE);
  int my_gen = ++st->gen;
  std::thread([hwnd, st, pf = st->platform, my_gen]() {
    MuzikoClient cli; VIPQRStart res; std::string err;
    bool ok = cli.start_vip_qr(pf, res, err);
    if (!st->alive.load() || st->gen.load() != my_gen) return;
    {
      std::lock_guard<std::mutex> lk(st->mu);
      st->pending_sid = ok ? res.id : "";
      st->pending_png = ok ? decode_base64(res.image_b64) : std::vector<uint8_t>{};
      st->pending_err = ok ? "" : (err.empty() ? tr_u8("获取二维码失败", "Failed to get QR code") : err);
    }
    if (st->alive.load()) PostMessageW(hwnd, kMsgQrLoaded, static_cast<WPARAM>(my_gen), ok ? 1 : 0);
  }).detach();
}

LRESULT CALLBACK qr_dialog_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<QRDialogState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  switch (msg) {
    case WM_NCCREATE:
      SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
      return TRUE;
    case WM_CREATE: {
      if (!st) return -1;
      st->dpi = GetDpiForWindow(hwnd);
      st->tg.rebuild(current_dialog_theme());
      apply_dark_titlebar(hwnd, st->tg.is_dark);
      auto S = [&](int d) { return scale_px(d, st->dpi); };
      st->font = make_ui_font(13, st->dpi);
      RECT rc{}; GetClientRect(hwnd, &rc);
      int cw = rc.right - rc.left, ch = rc.bottom - rc.top, pad = S(22), qr_sz = S(288);
      int qr_x = (cw - qr_sz) / 2, qr_y = S(48);
      st->qr_rect = {qr_x, qr_y, qr_x + qr_sz, qr_y + qr_sz};
      auto mk = [&](const wchar_t* cls, const wchar_t* txt, DWORD style, int x, int y, int w, int h, int id) {
        HWND c = CreateWindowExW(0, cls, txt, WS_CHILD | WS_VISIBLE | style, x, y, w, h, hwnd,
                                 id ? reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)) : nullptr, nullptr, nullptr);
        SendMessageW(c, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
        return c;
      };
      std::wstring qr_hint = tr(L"使用 ", L"Scan with ") + st->platform_name + tr(L" 扫描二维码登录（点击二维码刷新）", L" to sign in (click QR to refresh)");
      mk(L"STATIC", qr_hint.c_str(), SS_CENTER | SS_NOPREFIX, pad, S(18), cw - pad * 2, S(22), 0);
      st->hwnd_status = mk(L"STATIC", tr(L"正在获取二维码…", L"Fetching QR code…"), SS_CENTER | SS_NOPREFIX, pad, qr_y + qr_sz + S(12), cw - pad * 2, S(24), 0);
      int bh = S(30), by = ch - S(18) - bh;
      mk(L"BUTTON", tr(L"凭据", L"Cookie"), WS_TABSTOP | BS_OWNERDRAW, pad, by, S(84), bh, kIdQrManual);
      mk(L"BUTTON", tr(L"关闭", L"Close"), WS_TABSTOP | BS_OWNERDRAW, cw - pad - S(76), by, S(76), bh, IDCANCEL);
      start_qr_fetch(hwnd, st, false);
      return 0;
    }
    case WM_ERASEBKGND:
      if (st && st->tg.br_bg) {
        RECT rc{};
        GetClientRect(hwnd, &rc);
        FillRect(reinterpret_cast<HDC>(wp), &rc, st->tg.br_bg);
        return 1;
      }
      break;
    case WM_PAINT: {
      PAINTSTRUCT ps{}; HDC hdc = BeginPaint(hwnd, &ps);
      if (st) paint_qr_box(hdc, st->qr_rect, st->qr_bmp, st->qr_w, st->qr_h, st->dpi, st->tg);
      EndPaint(hwnd, &ps);
      return 0;
    }
    case WM_SETCURSOR:
      if (st && LOWORD(lp) == HTCLIENT) {
        POINT pt{};
        if (GetCursorPos(&pt) && ScreenToClient(hwnd, &pt) && PtInRect(&st->qr_rect, pt)) {
          SetCursor(LoadCursorW(nullptr, IDC_HAND));
          return TRUE;
        }
      }
      break;
    case WM_LBUTTONUP:
      if (st) {
        POINT pt{static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))};
        if (PtInRect(&st->qr_rect, pt)) { start_qr_fetch(hwnd, st, true); return 0; }
      }
      break;
    case kMsgQrLoaded: {
      if (!st || static_cast<int>(wp) != st->gen.load()) return 0;
      std::string sid, err; std::vector<uint8_t> png;
      { std::lock_guard<std::mutex> lk(st->mu); sid = st->pending_sid; png = std::move(st->pending_png); err = st->pending_err; }
      if (!lp || sid.empty()) {
        st->is_failed = true;
        SetWindowTextW(st->hwnd_status, utf8_to_wide(err).c_str());
        InvalidateRect(st->hwnd_status, nullptr, TRUE);
        return 0;
      }
      st->session_id = sid;
      if (st->qr_bmp) DeleteObject(st->qr_bmp);
      st->qr_bmp = decode_png_hbitmap(png, st->qr_w, st->qr_h);
      SetWindowTextW(st->hwnd_status, st->is_refresh ? tr(L"二维码已刷新，等待扫码…", L"QR refreshed, waiting for scan…") : tr(L"等待扫码…", L"Waiting for scan…"));
      InvalidateRect(hwnd, &st->qr_rect, FALSE);
      SetTimer(hwnd, kTimerQrPoll, 2000, nullptr);
      return 0;
    }
    case WM_TIMER:
      if (wp == kTimerQrPoll && st && !st->session_id.empty() && !st->polling.exchange(true)) {
        std::thread([hwnd, st, pf = st->platform, sid = st->session_id, g = st->gen.load()]() {
          MuzikoClient cli; VIPQRPoll pr; std::string err;
          bool ok = cli.poll_vip_qr(pf, sid, pr, err);
          st->polling.store(false);
          if (!ok || !st->alive.load() || st->gen.load() != g) return;
          { std::lock_guard<std::mutex> lk(st->mu); st->pending_poll = std::move(pr); }
          if (st->alive.load()) PostMessageW(hwnd, kMsgQrPolled, static_cast<WPARAM>(g), 0);
        }).detach();
      }
      return 0;
    case kMsgQrPolled: {
      if (!st || static_cast<int>(wp) != st->gen.load()) return 0;
      VIPQRPoll pr;
      { std::lock_guard<std::mutex> lk(st->mu); pr = std::move(st->pending_poll); }
      if (pr.status == "scanned") {
        SetWindowTextW(st->hwnd_status, tr(L"已扫码，请在其他设备上确认登录", L"Scanned, confirm sign-in on your device"));
      } else if (pr.status == "expired" || pr.status == "failed") {
        KillTimer(hwnd, kTimerQrPoll);
        st->session_id.clear();
        st->is_failed = (pr.status == "failed");
        SetWindowTextW(st->hwnd_status, st->is_failed
            ? utf8_to_wide(pr.message.empty() ? tr_u8("扫码受限，请改用「凭据」登录", "QR login restricted, use Cookie instead") : pr.message).c_str()
            : tr(L"二维码已过期，点击二维码刷新", L"QR code expired, click to refresh"));
        InvalidateRect(st->hwnd_status, nullptr, TRUE);
      } else if (pr.status == "ok") {
        KillTimer(hwnd, kTimerQrPoll);
        if (pr.has_vips) { st->has_result_vips = true; st->result_vips = std::move(pr.vips); }
        st->outcome = QRLoginOutcome::Succeeded; st->done = true; DestroyWindow(hwnd);
      }
      return 0;
    }
    case WM_CTLCOLORDLG:
      if (st && st->tg.br_bg) return reinterpret_cast<LRESULT>(st->tg.br_bg);
      break;
    case WM_CTLCOLORSTATIC:
      if (st && st->tg.br_bg) {
        HDC hdc = reinterpret_cast<HDC>(wp);
        bool is_err = (st->is_failed && reinterpret_cast<HWND>(lp) == st->hwnd_status);
        SetTextColor(hdc, is_err ? st->tg.danger : st->tg.text);
        SetBkMode(hdc, TRANSPARENT);
        return reinterpret_cast<LRESULT>(st->tg.br_bg);
      }
      break;
    case WM_DRAWITEM:
      if (st && lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp);
        draw_themed_button(dis, st->tg, BtnStyle::Secondary, st->dpi);
        return TRUE;
      }
      break;
    case WM_COMMAND:
      if (st && (LOWORD(wp) == kIdQrManual || LOWORD(wp) == IDCANCEL)) {
        st->outcome = (LOWORD(wp) == kIdQrManual) ? QRLoginOutcome::UseManual : QRLoginOutcome::Cancelled;
        st->done = true; DestroyWindow(hwnd); return 0;
      }
      break;
    case WM_CLOSE:
      if (st) { st->outcome = QRLoginOutcome::Cancelled; st->done = true; }
      DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      KillTimer(hwnd, kTimerQrPoll);
      if (st) {
        st->alive.store(false);
        if (st->qr_bmp) { DeleteObject(st->qr_bmp); st->qr_bmp = nullptr; }
        if (st->font) { DeleteObject(st->font); st->font = nullptr; }
      }
      return 0;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

constexpr UINT kMsgTfQrLoaded = WM_APP + 65, kMsgTfPolled = WM_APP + 66;
constexpr UINT kMsgTfCopyDone = WM_APP + 67, kMsgTfImportDone = WM_APP + 68;
constexpr UINT_PTR kTimerTfPoll = 703;
constexpr int kIdTfTabQr = 4101, kIdTfTabText = 4102;
constexpr int kIdTfOpenUrl = 4103, kIdTfCopy = 4104, kIdTfImport = 4105, kIdTfEdit = 4106;

struct TransferDialogState {
  std::string kind, session_id, open_url, pending_err, pending_copy;
  std::vector<uint8_t> pending_png;
  TransferStartResult pending_start;
  TransferPollResult pending_poll;
  TransferImportResult pending_import;
  bool done = false;
  bool qr_failed = false, text_failed = false, is_refresh = false, has_lan = true, copying = false, importing = false;
  int tab = 0;  // 0 = 扫码, 1 = 天书
  UINT dpi = 96;
  HFONT font = nullptr;
  HWND btn_tab_qr = nullptr, btn_tab_text = nullptr;
  HWND hwnd_qr_hint = nullptr, hwnd_qr_status = nullptr, btn_open_url = nullptr;
  HWND hwnd_text_hint = nullptr, hwnd_edit = nullptr, hwnd_text_status = nullptr;
  HWND btn_copy = nullptr, btn_import = nullptr;
  HBITMAP qr_bmp = nullptr;
  int qr_w = 0, qr_h = 0;
  RECT qr_rect{};
  DialogThemeGdi tg;
  std::function<void(const TransferImportResult&)> on_imported;
  std::function<void(const std::string&)> on_copy;
  std::atomic<bool> alive{true}, polling{false};
  std::atomic<int> gen{0};
  std::mutex mu;
};

void stop_transfer_session(HWND hwnd, const std::shared_ptr<TransferDialogState>& st) {
  ++st->gen;
  KillTimer(hwnd, kTimerTfPoll);
  st->polling.store(false);
  st->session_id.clear();
}

void start_transfer_qr(HWND hwnd, const std::shared_ptr<TransferDialogState>& st, bool refresh = false) {
  stop_transfer_session(hwnd, st);
  st->qr_failed = false;
  st->is_refresh = refresh;
  SetWindowTextW(st->hwnd_qr_status, refresh ? tr(L"正在刷新二维码…", L"Refreshing QR code…") : tr(L"正在准备…", L"Preparing…"));
  InvalidateRect(st->hwnd_qr_status, nullptr, TRUE);
  int my_gen = ++st->gen;
  std::thread([hwnd, st, kind = st->kind, my_gen]() {
    MuzikoClient cli; TransferStartResult res; std::string err;
    bool ok = cli.transfer_start(kind, res, err);
    if (!st->alive.load() || st->gen.load() != my_gen) return;
    {
      std::lock_guard<std::mutex> lk(st->mu);
      st->pending_start = std::move(res);
      st->pending_png = ok ? decode_base64(st->pending_start.qr_b64) : std::vector<uint8_t>{};
      st->pending_err = ok ? "" : (err.empty() ? tr_u8("生成迁移二维码失败", "Failed to generate transfer QR") : err);
    }
    if (st->alive.load()) PostMessageW(hwnd, kMsgTfQrLoaded, static_cast<WPARAM>(my_gen), ok ? 1 : 0);
  }).detach();
}

void sync_transfer_tab(HWND hwnd, const std::shared_ptr<TransferDialogState>& st) {
  bool qr = (st->tab == 0);
  ShowWindow(st->hwnd_qr_hint, qr ? SW_SHOW : SW_HIDE);
  ShowWindow(st->hwnd_qr_status, qr ? SW_SHOW : SW_HIDE);
  ShowWindow(st->btn_open_url, (qr && !st->open_url.empty()) ? SW_SHOW : SW_HIDE);
  ShowWindow(st->hwnd_text_hint, qr ? SW_HIDE : SW_SHOW);
  ShowWindow(st->hwnd_edit, qr ? SW_HIDE : SW_SHOW);
  ShowWindow(st->hwnd_text_status, qr ? SW_HIDE : SW_SHOW);
  ShowWindow(st->btn_copy, qr ? SW_HIDE : SW_SHOW);
  ShowWindow(st->btn_import, qr ? SW_HIDE : SW_SHOW);
  SetWindowTextW(st->btn_tab_qr, tr(L"扫码", L"Scan"));
  SetWindowTextW(st->btn_tab_text, tr(L"天书", L"Tianshu"));
  if (qr) start_transfer_qr(hwnd, st, false);
  else stop_transfer_session(hwnd, st);
  InvalidateRect(st->btn_tab_qr, nullptr, FALSE);
  InvalidateRect(st->btn_tab_text, nullptr, FALSE);
  InvalidateRect(hwnd, nullptr, TRUE);
}

LRESULT CALLBACK transfer_dialog_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<TransferDialogState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  switch (msg) {
    case WM_NCCREATE:
      SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
      return TRUE;
    case WM_CREATE: {
      if (!st) return -1;
      st->dpi = GetDpiForWindow(hwnd);
      st->tg.rebuild(current_dialog_theme());
      apply_dark_titlebar(hwnd, st->tg.is_dark);
      auto S = [&](int d) { return scale_px(d, st->dpi); };
      st->font = make_ui_font(13, st->dpi);
      RECT rc{}; GetClientRect(hwnd, &rc);
      int cw = rc.right - rc.left, ch = rc.bottom - rc.top, pad = S(22);
      auto mk = [&](const wchar_t* cls, const wchar_t* txt, DWORD style, int x, int y, int w, int h, int id, DWORD ex = 0) {
        HWND c = CreateWindowExW(ex, cls, txt, WS_CHILD | WS_VISIBLE | style, x, y, w, h, hwnd,
                                 id ? reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)) : nullptr, nullptr, nullptr);
        SendMessageW(c, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
        return c;
      };
      int tab_w = S(84), tab_h = S(28), tab_gap = S(8), tab_x = (cw - tab_w * 2 - tab_gap) / 2;
      st->btn_tab_qr = mk(L"BUTTON", tr(L"扫码", L"Scan"), WS_TABSTOP | BS_OWNERDRAW, tab_x, S(14), tab_w, tab_h, kIdTfTabQr);
      st->btn_tab_text = mk(L"BUTTON", tr(L"天书", L"Tianshu"), WS_TABSTOP | BS_OWNERDRAW, tab_x + tab_w + tab_gap, S(14), tab_w, tab_h, kIdTfTabText);
      int qr_sz = S(288), qr_x = (cw - qr_sz) / 2, qr_y = S(78);
      st->qr_rect = {qr_x, qr_y, qr_x + qr_sz, qr_y + qr_sz};
      st->hwnd_qr_hint = mk(L"STATIC", tr(L"其他设备扫码导出或导入数据（点击二维码刷新）", L"Scan from another device to transfer (click QR to refresh)"), SS_CENTER | SS_NOPREFIX, pad, S(50), cw - pad * 2, S(22), 0);
      st->hwnd_qr_status = mk(L"STATIC", tr(L"正在准备…", L"Preparing…"), SS_CENTER | SS_NOPREFIX, pad, qr_y + qr_sz + S(10), cw - pad * 2, S(22), 0);
      int bh = S(30), by = ch - S(18) - bh;
      int open_w = is_zh() ? S(116) : S(156);
      st->btn_open_url = mk(L"BUTTON", tr(L"打开迁移页 ↗", L"Open Transfer Page ↗"), WS_TABSTOP | BS_OWNERDRAW, (cw - open_w) / 2, by, open_w, bh, kIdTfOpenUrl);
      const wchar_t* thint = (st->kind == "vip") ? tr(L"复制平台账号天书，或粘贴导入（含凭据，请勿泄露）", L"Copy account Tianshu, or paste to import (contains credentials)")
                           : (st->kind == "sources") ? tr(L"复制动态音源天书，或粘贴天书 / JSON / 链接导入", L"Copy sources Tianshu, or paste Tianshu / JSON / URL")
                           : tr(L"复制用户数据天书，或粘贴天书 / JSON 导入", L"Copy user data Tianshu, or paste Tianshu / JSON");
      st->hwnd_text_hint = mk(L"STATIC", thint, SS_LEFT | SS_NOPREFIX, pad, S(52), cw - pad * 2, S(22), 0);
      int edit_y = S(78), edit_h = by - edit_y - S(34);
      st->hwnd_edit = mk(L"EDIT", L"", WS_BORDER | WS_TABSTOP | ES_MULTILINE | ES_AUTOVSCROLL | ES_AUTOHSCROLL | WS_VSCROLL | WS_HSCROLL,
                         pad, edit_y, cw - pad * 2, edit_h, kIdTfEdit);
      SendMessageW(st->hwnd_edit, EM_SETLIMITTEXT, 0, 0);
      st->hwnd_text_status = mk(L"STATIC", L"", SS_LEFT | SS_NOPREFIX, pad, edit_y + edit_h + S(6), cw - pad * 2, S(22), 0);
      st->btn_copy = mk(L"BUTTON", tr(L"复制天书", L"Copy Tianshu"), WS_TABSTOP | BS_OWNERDRAW, pad, by, S(92), bh, kIdTfCopy);
      st->btn_import = mk(L"BUTTON", tr(L"导入", L"Import"), WS_TABSTOP | BS_OWNERDRAW, cw - pad - S(82), by, S(82), bh, kIdTfImport);
      EnableWindow(st->btn_import, FALSE);
      sync_transfer_tab(hwnd, st);
      return 0;
    }
    case WM_ERASEBKGND:
      if (st && st->tg.br_bg) {
        RECT rc{};
        GetClientRect(hwnd, &rc);
        FillRect(reinterpret_cast<HDC>(wp), &rc, st->tg.br_bg);
        return 1;
      }
      break;
    case WM_PAINT: {
      PAINTSTRUCT ps{}; HDC hdc = BeginPaint(hwnd, &ps);
      if (st && st->tab == 0 && st->has_lan) paint_qr_box(hdc, st->qr_rect, st->qr_bmp, st->qr_w, st->qr_h, st->dpi, st->tg);
      EndPaint(hwnd, &ps);
      return 0;
    }
    case WM_SETCURSOR:
      if (st && st->tab == 0 && st->has_lan && LOWORD(lp) == HTCLIENT) {
        POINT pt{};
        if (GetCursorPos(&pt) && ScreenToClient(hwnd, &pt) && PtInRect(&st->qr_rect, pt)) {
          SetCursor(LoadCursorW(nullptr, IDC_HAND));
          return TRUE;
        }
      }
      break;
    case WM_LBUTTONUP:
      if (st && st->tab == 0 && st->has_lan) {
        POINT pt{static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))};
        if (PtInRect(&st->qr_rect, pt)) { start_transfer_qr(hwnd, st, true); return 0; }
      }
      break;
    case kMsgTfQrLoaded: {
      if (!st || static_cast<int>(wp) != st->gen.load()) return 0;
      TransferStartResult sr; std::vector<uint8_t> png; std::string err;
      { std::lock_guard<std::mutex> lk(st->mu); sr = std::move(st->pending_start); png = std::move(st->pending_png); err = st->pending_err; }
      if (!lp || sr.id.empty()) {
        st->qr_failed = true;
        st->open_url.clear();
        ShowWindow(st->btn_open_url, SW_HIDE);
        SetWindowTextW(st->hwnd_qr_status, utf8_to_wide(err).c_str());
        InvalidateRect(st->hwnd_qr_status, nullptr, TRUE);
        return 0;
      }
      st->qr_failed = false;
      st->session_id = sr.id;
      st->has_lan = sr.has_lan && !png.empty();
      st->open_url = !sr.local_url.empty() ? sr.local_url : sr.url;
      ShowWindow(st->btn_open_url, (st->tab == 0 && !st->open_url.empty()) ? SW_SHOW : SW_HIDE);
      if (st->qr_bmp) DeleteObject(st->qr_bmp);
      st->qr_bmp = st->has_lan ? decode_png_hbitmap(png, st->qr_w, st->qr_h) : nullptr;
      SetWindowTextW(st->hwnd_qr_status,
                     st->has_lan ? (st->is_refresh ? tr(L"二维码已刷新，等待扫码…", L"QR refreshed, waiting for scan…") : tr(L"等待扫码…", L"Waiting for scan…"))
                                 : tr(L"未检测到局域网，可点击下方打开迁移页", L"No LAN detected, click below to open transfer page"));
      InvalidateRect(st->hwnd_qr_status, nullptr, TRUE);
      if (st->tab == 0) InvalidateRect(hwnd, &st->qr_rect, TRUE);
      SetTimer(hwnd, kTimerTfPoll, 1500, nullptr);
      return 0;
    }
    case WM_TIMER:
      if (wp == kTimerTfPoll && st && !st->session_id.empty() && !st->polling.exchange(true)) {
        std::thread([hwnd, st, sid = st->session_id, g = st->gen.load()]() {
          MuzikoClient cli; TransferPollResult pr; std::string err;
          bool ok = cli.transfer_poll(sid, pr, err);
          st->polling.store(false);
          if (!ok || !st->alive.load() || st->gen.load() != g) return;
          { std::lock_guard<std::mutex> lk(st->mu); st->pending_poll = std::move(pr); }
          if (st->alive.load()) PostMessageW(hwnd, kMsgTfPolled, static_cast<WPARAM>(g), 0);
        }).detach();
      }
      return 0;
    case kMsgTfPolled: {
      if (!st || static_cast<int>(wp) != st->gen.load()) return 0;
      TransferPollResult pr;
      { std::lock_guard<std::mutex> lk(st->mu); pr = std::move(st->pending_poll); }
      if (pr.received) {
        if (pr.kind.empty()) pr.kind = st->kind;
        if (st->on_imported) st->on_imported(pr);
        SetWindowTextW(st->hwnd_qr_status, tr(L"已接收数据，可继续传输或关闭窗口", L"Data received, continue or close"));
      } else if (pr.status == "expired") {
        stop_transfer_session(hwnd, st);
        SetWindowTextW(st->hwnd_qr_status, tr(L"二维码已过期，点击二维码刷新", L"QR code expired, click to refresh"));
      }
      return 0;
    }
    case kMsgTfCopyDone: {
      if (!st) return 0;
      st->copying = false;
      EnableWindow(st->btn_copy, TRUE);
      SendMessageW(st->hwnd_edit, EM_SETREADONLY, st->importing ? TRUE : FALSE, 0);
      std::string txt, err;
      { std::lock_guard<std::mutex> lk(st->mu); txt = std::move(st->pending_copy); err = st->pending_err; }
      if (lp && !txt.empty()) {
        st->text_failed = false;
        if (st->on_copy) st->on_copy(txt);
        SetWindowTextW(st->hwnd_text_status, tr(L"已复制天书", L"Tianshu copied"));
      } else {
        st->text_failed = true;
        SetWindowTextW(st->hwnd_text_status, utf8_to_wide(err.empty() ? tr_u8("当前暂无可导出内容", "Nothing to export") : err).c_str());
      }
      InvalidateRect(st->hwnd_text_status, nullptr, TRUE);
      return 0;
    }
    case kMsgTfImportDone: {
      if (!st) return 0;
      st->importing = false;
      SendMessageW(st->hwnd_edit, EM_SETREADONLY, st->copying ? TRUE : FALSE, 0);
      EnableWindow(st->btn_import, has_non_space(read_edit_text(st->hwnd_edit)) ? TRUE : FALSE);
      if (lp) {
        st->text_failed = false;
        TransferImportResult ir;
        { std::lock_guard<std::mutex> lk(st->mu); ir = std::move(st->pending_import); }
        if (ir.kind.empty()) ir.kind = st->kind;
        if (st->on_imported) st->on_imported(ir);
        st->done = true; DestroyWindow(hwnd);
      } else {
        std::string err;
        { std::lock_guard<std::mutex> lk(st->mu); err = st->pending_err; }
        st->text_failed = true;
        SetWindowTextW(st->hwnd_text_status, utf8_to_wide(err.empty() ? tr_u8("导入失败", "Import failed") : err).c_str());
        InvalidateRect(st->hwnd_text_status, nullptr, TRUE);
      }
      return 0;
    }
    case WM_CTLCOLORDLG:
      if (st && st->tg.br_bg) return reinterpret_cast<LRESULT>(st->tg.br_bg);
      break;
    case WM_CTLCOLORSTATIC:
      if (st && st->tg.br_bg) {
        HWND target = reinterpret_cast<HWND>(lp);
        bool is_err = (target == st->hwnd_qr_status && st->qr_failed) ||
                      (target == st->hwnd_text_status && st->text_failed);
        SetTextColor(reinterpret_cast<HDC>(wp), is_err ? st->tg.danger : st->tg.text);
        SetBkMode(reinterpret_cast<HDC>(wp), TRANSPARENT);
        return reinterpret_cast<LRESULT>(st->tg.br_bg);
      }
      break;
    case WM_CTLCOLOREDIT:
      if (st && st->tg.br_surface) {
        SetTextColor(reinterpret_cast<HDC>(wp), st->tg.text);
        SetBkColor(reinterpret_cast<HDC>(wp), st->tg.surface);
        return reinterpret_cast<LRESULT>(st->tg.br_surface);
      }
      break;
    case WM_DRAWITEM:
      if (st && lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp);
        int id = static_cast<int>(dis->CtlID);
        if (id == kIdTfTabQr) {
          draw_themed_button(dis, st->tg, BtnStyle::Pill, st->dpi, st->tab == 0, false);
        } else if (id == kIdTfTabText) {
          draw_themed_button(dis, st->tg, BtnStyle::Pill, st->dpi, st->tab == 1, false);
        } else if (id == kIdTfImport) {
          draw_themed_button(dis, st->tg, BtnStyle::Primary, st->dpi, false, false);
        } else {
          draw_themed_button(dis, st->tg, BtnStyle::Secondary, st->dpi, false, false);
        }
        return TRUE;
      }
      break;
    case WM_COMMAND: {
      if (!st) break;
      int id = LOWORD(wp);
      if (id == kIdTfEdit && HIWORD(wp) == EN_CHANGE) {
        st->text_failed = false;
        if (!st->copying && !st->importing) SetWindowTextW(st->hwnd_text_status, L"");
        EnableWindow(st->btn_import, (!st->importing && has_non_space(read_edit_text(st->hwnd_edit))) ? TRUE : FALSE);
        InvalidateRect(st->btn_import, nullptr, FALSE);
        return 0;
      }
      if (id == kIdTfTabQr && st->tab != 0) { st->tab = 0; sync_transfer_tab(hwnd, st); return 0; }
      if (id == kIdTfTabText && st->tab != 1) { st->tab = 1; sync_transfer_tab(hwnd, st); return 0; }
      if (id == kIdTfOpenUrl && !st->open_url.empty()) {
        std::wstring u = utf8_to_wide(st->open_url);
        if (is_http_url(u.c_str())) ShellExecuteW(hwnd, L"open", u.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
        return 0;
      }
      if (id == kIdTfCopy && !st->copying) {
        st->copying = true;
        st->text_failed = false;
        EnableWindow(st->btn_copy, FALSE);
        SendMessageW(st->hwnd_edit, EM_SETREADONLY, TRUE, 0);
        SetWindowTextW(st->hwnd_text_status, tr(L"正在导出…", L"Exporting…"));
        InvalidateRect(st->hwnd_text_status, nullptr, TRUE);
        std::thread([hwnd, st, kind = st->kind]() {
          MuzikoClient cli; TransferExportResult res; std::string err;
          bool ok = cli.transfer_export(kind, res, err);
          if (!st->alive.load()) return;
          {
            std::lock_guard<std::mutex> lk(st->mu);
            st->pending_copy = (ok && !res.empty) ? res.tianshu : "";
            st->pending_err = ok ? (res.empty ? tr_u8("当前暂无可导出内容", "Nothing to export") : "") : (err.empty() ? tr_u8("导出失败", "Export failed") : err);
          }
          if (st->alive.load()) PostMessageW(hwnd, kMsgTfCopyDone, 0, (ok && !res.empty) ? 1 : 0);
        }).detach();
        return 0;
      }
      if (id == kIdTfImport && !st->importing) {
        std::string raw = trim_ascii_ws(wide_to_utf8(read_edit_text(st->hwnd_edit)));
        if (raw.empty()) return 0;
        st->importing = true;
        st->text_failed = false;
        EnableWindow(st->btn_import, FALSE);
        SendMessageW(st->hwnd_edit, EM_SETREADONLY, TRUE, 0);
        SetWindowTextW(st->hwnd_text_status, tr(L"正在导入…", L"Importing…"));
        InvalidateRect(st->hwnd_text_status, nullptr, TRUE);
        std::thread([hwnd, st, kind = st->kind, raw]() {
          MuzikoClient cli; TransferImportResult ir; std::string err;
          bool ok = cli.transfer_import(kind, raw, ir, err);
          if (!st->alive.load()) return;
          {
            std::lock_guard<std::mutex> lk(st->mu);
            st->pending_import = std::move(ir);
            st->pending_err = ok ? "" : (err.empty() ? tr_u8("导入失败", "Import failed") : err);
          }
          if (st->alive.load()) PostMessageW(hwnd, kMsgTfImportDone, 0, ok ? 1 : 0);
        }).detach();
        return 0;
      }
      if (id == IDCANCEL) { st->done = true; DestroyWindow(hwnd); return 0; }
      break;
    }
    case WM_CLOSE:
      if (st) st->done = true;
      DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      if (st) {
        st->alive.store(false);
        stop_transfer_session(hwnd, st);
        if (st->qr_bmp) { DeleteObject(st->qr_bmp); st->qr_bmp = nullptr; }
        if (st->font) { DeleteObject(st->font); st->font = nullptr; }
      }
      return 0;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

// ============================================================================
// 动态音源管理弹窗 (show_sources_dialog)
// ============================================================================

constexpr UINT kMsgSrcOpDone = WM_APP + 69;
constexpr UINT_PTR kTimerSrcCopied = 704;
constexpr WORD kIdSrcCopy = 1001, kIdSrcSwitch = 1002, kIdSrcReset = 1003;
constexpr WORD kIdSrcUp = 1004, kIdSrcDown = 1005, kIdSrcDel = 1006;

struct SourcesDialogState {
  MuzikoClient::SourcesResult res;
  MuzikoClient::SourcesResult pending_res;
  std::string pending_err, pending_keep_id;
  bool pending_exit_edit = false, pending_is_save = false, pending_is_init = false, pending_copy_after = false;
  HWND lv = nullptr, ed_hint = nullptr, ed = nullptr;
  HWND btn_cp = nullptr, btn_reset = nullptr, btn_sw = nullptr;
  HWND btn_up = nullptr, btn_dn = nullptr, btn_del = nullptr, btn_save = nullptr, prev_focus = nullptr;
  HFONT font = nullptr, bold_font = nullptr;
  UINT dpi = 96;
  DialogThemeGdi tg;
  bool edit_mode = false, syncing = false, busy = false, saving = false, loaded = false, done = false, changed = false;
  std::function<void(const std::string&)> on_copy;
  std::function<void(const MuzikoClient::SourcesResult&)> on_saved;
  std::atomic<bool> alive{true};
  std::mutex mu;

  static std::string group_of(const std::string& id) {
    if (id.find('.') != std::string::npos) return {};
    auto pos = id.find(':');
    return pos == std::string::npos ? "_tab" : id.substr(0, pos);
  }

  int selected_row() const {
    int sel = ListView_GetNextItem(lv, -1, LVNI_SELECTED);
    if (sel < 0) sel = ListView_GetNextItem(lv, -1, LVNI_FOCUSED);
    return (sel >= 0 && sel < static_cast<int>(res.rows.size())) ? sel : -1;
  }

  void sync_buttons() {
    bool show = !edit_mode;
    ShowWindow(btn_up, show ? SW_SHOW : SW_HIDE);
    ShowWindow(btn_dn, show ? SW_SHOW : SW_HIDE);
    ShowWindow(btn_del, show ? SW_SHOW : SW_HIDE);
    if (!show) return;
    int sel = (!busy && loaded) ? selected_row() : -1;
    bool can_up = false, can_dn = false, can_del = (sel >= 0 && res.rows[static_cast<size_t>(sel)].id != "library");
    if (sel >= 0) {
      std::string g = group_of(res.rows[static_cast<size_t>(sel)].id);
      if (!g.empty()) {
        for (int i = sel - 1; i >= 0; --i) {
          if (group_of(res.rows[static_cast<size_t>(i)].id) == g) { can_up = true; break; }
        }
        for (int i = sel + 1; i < static_cast<int>(res.rows.size()); ++i) {
          if (group_of(res.rows[static_cast<size_t>(i)].id) == g) { can_dn = true; break; }
        }
      }
    }
    EnableWindow(btn_up, can_up ? TRUE : FALSE);
    EnableWindow(btn_dn, can_dn ? TRUE : FALSE);
    EnableWindow(btn_del, can_del ? TRUE : FALSE);
  }

  void set_busy(bool on) {
    if (on) {
      prev_focus = GetFocus();
    }
    busy = on;
    BOOL ready = (!on && loaded) ? TRUE : FALSE;
    if (btn_cp) EnableWindow(btn_cp, ready);
    if (btn_reset) EnableWindow(btn_reset, ready);
    if (btn_sw) EnableWindow(btn_sw, ready);
    if (btn_save) EnableWindow(btn_save, ready);
    if (lv) EnableWindow(lv, !on ? TRUE : FALSE);
    if (ed) SendMessageW(ed, EM_SETREADONLY, on ? TRUE : FALSE, 0);
    sync_buttons();
    if (!on) {
      HWND target = prev_focus;
      prev_focus = nullptr;
      if (target && IsWindow(target) && IsWindowVisible(target) && IsWindowEnabled(target)) {
        SetFocus(target);
      } else if (!edit_mode && lv && IsWindowVisible(lv) && IsWindowEnabled(lv)) {
        SetFocus(lv);
      }
    }
  }

  std::string read_editor_text() const {
    return normalize_lf(wide_to_utf8(read_edit_text(ed)));
  }

  static std::string raw_or_empty_obj(std::string raw) {
    return trim_ascii_ws(raw).empty() ? "{}" : std::move(raw);
  }

  void sync_view(const std::string& keep_id = "") {
    ShowWindow(lv, edit_mode ? SW_HIDE : SW_SHOW);
    ShowWindow(ed_hint, edit_mode ? SW_SHOW : SW_HIDE);
    ShowWindow(ed, edit_mode ? SW_SHOW : SW_HIDE);
    SetWindowTextW(btn_sw, edit_mode ? tr(L"开关", L"Switches") : tr(L"编辑", L"Edit"));
    InvalidateRect(btn_sw, nullptr, FALSE);
    if (edit_mode) { sync_buttons(); return; }
    syncing = true;
    int top = ListView_GetTopIndex(lv);
    int sel = selected_row();
    std::string sel_id = !keep_id.empty() ? keep_id : (sel >= 0 ? res.rows[static_cast<size_t>(sel)].id : "");
    SendMessageW(lv, WM_SETREDRAW, FALSE, 0);
    ListView_DeleteAllItems(lv);
    int next_sel = -1;
    for (int i = 0; i < static_cast<int>(res.rows.size()); ++i) {
      const auto& r = res.rows[static_cast<size_t>(i)];
      std::wstring lbl = utf8_to_wide(r.label);
      LVITEMW it{}; it.mask = LVIF_TEXT; it.iItem = i; it.pszText = lbl.data();
      ListView_InsertItem(lv, &it);
      ListView_SetCheckState(lv, i, r.on ? TRUE : FALSE);
      if (!sel_id.empty() && r.id == sel_id) next_sel = i;
    }
    if (next_sel >= 0) ListView_SetItemState(lv, next_sel, LVIS_FOCUSED | LVIS_SELECTED, LVIS_FOCUSED | LVIS_SELECTED);
    SendMessageW(lv, WM_SETREDRAW, TRUE, 0);
    if (top > 0 && !res.rows.empty()) ListView_EnsureVisible(lv, (std::min)(top, static_cast<int>(res.rows.size()) - 1), FALSE);
    InvalidateRect(lv, nullptr, TRUE);
    syncing = false;
    sync_buttons();
  }
};

void copy_sources_tianshu(HWND hwnd, const std::shared_ptr<SourcesDialogState>& st) {
  if (st->on_copy) st->on_copy(st->res.tianshu.empty() ? "{}" : st->res.tianshu);
  SetWindowTextW(st->btn_cp, tr(L"已复制", L"Copied"));
  InvalidateRect(st->btn_cp, nullptr, FALSE);
  SetTimer(hwnd, kTimerSrcCopied, 1500, nullptr);
}

void start_sources_op(HWND hwnd, const std::shared_ptr<SourcesDialogState>& st,
                      MuzikoClient::SourcesRequest req, const std::string& keep_id = "",
                      bool exit_edit = false, bool is_save = false, bool is_init = false, bool copy_after = false) {
  if (st->busy) return;
  st->saving = is_save;
  st->set_busy(true);
  std::thread([hwnd, st, req = std::move(req), keep_id, exit_edit, is_save, is_init, copy_after]() {
    MuzikoClient::SourcesResult next;
    std::string e;
    bool ok = MuzikoClient{}.manage_sources(req, next, e);
    if (!st->alive.load()) return;
    {
      std::lock_guard<std::mutex> lk(st->mu);
      st->pending_res = std::move(next);
      st->pending_err = std::move(e);
      st->pending_keep_id = keep_id;
      st->pending_exit_edit = exit_edit;
      st->pending_is_save = is_save;
      st->pending_is_init = is_init;
      st->pending_copy_after = copy_after;
    }
    if (st->alive.load()) PostMessageW(hwnd, kMsgSrcOpDone, ok ? 1 : 0, 0);
  }).detach();
}

LRESULT CALLBACK sources_dialog_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<SourcesDialogState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  if (msg == WM_NCCREATE) {
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
    return TRUE;
  }
  if (!st) return DefWindowProcW(hwnd, msg, wp, lp);
  if (msg == WM_ERASEBKGND && st->tg.br_bg) {
    RECT rc{};
    GetClientRect(hwnd, &rc);
    FillRect(reinterpret_cast<HDC>(wp), &rc, st->tg.br_bg);
    return 1;
  }
  if (msg == WM_CTLCOLORDLG && st->tg.br_bg) {
    return reinterpret_cast<LRESULT>(st->tg.br_bg);
  }
  if (msg == WM_CTLCOLORSTATIC && st->tg.br_bg) {
    SetTextColor(reinterpret_cast<HDC>(wp), reinterpret_cast<HWND>(lp) == st->ed_hint ? st->tg.text_sec : st->tg.text);
    SetBkMode(reinterpret_cast<HDC>(wp), TRANSPARENT);
    return reinterpret_cast<LRESULT>(st->tg.br_bg);
  }
  if (msg == WM_CTLCOLOREDIT && st->tg.br_surface) {
    SetTextColor(reinterpret_cast<HDC>(wp), st->tg.text);
    SetBkColor(reinterpret_cast<HDC>(wp), st->tg.surface);
    return reinterpret_cast<LRESULT>(st->tg.br_surface);
  }
  if (msg == WM_DRAWITEM && lp) {
    auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp);
    BtnStyle style = (dis->CtlID == IDOK) ? BtnStyle::Primary
                   : (dis->CtlID == kIdSrcDel ? BtnStyle::Danger : BtnStyle::Secondary);
    draw_themed_button(dis, st->tg, style, st->dpi);
    return TRUE;
  }
  if (msg == WM_TIMER && wp == kTimerSrcCopied) {
    KillTimer(hwnd, kTimerSrcCopied);
    SetWindowTextW(st->btn_cp, tr(L"天书", L"Tianshu"));
    InvalidateRect(st->btn_cp, nullptr, FALSE);
    return 0;
  }
  if (msg == kMsgSrcOpDone) {
    MuzikoClient::SourcesResult next;
    std::string err, keep_id;
    bool exit_edit = false, is_save = false, is_init = false, copy_after = false;
    {
      std::lock_guard<std::mutex> lk(st->mu);
      next = std::move(st->pending_res);
      err = std::move(st->pending_err);
      keep_id = std::move(st->pending_keep_id);
      exit_edit = st->pending_exit_edit;
      is_save = st->pending_is_save;
      is_init = st->pending_is_init;
      copy_after = st->pending_copy_after;
    }
    st->saving = false;
    if (!wp) {
      st->set_busy(false);
      MessageBoxW(hwnd, utf8_to_wide(err.empty() ? (is_init ? tr_u8("加载失败", "Load failed") : tr_u8("操作失败", "Operation failed")) : err).c_str(), tr(L"动态音源", L"Sources"), MB_OK | MB_ICONERROR);
      if (is_init) {
        st->done = true;
        DestroyWindow(hwnd);
      } else if (!st->edit_mode) {
        st->sync_view(keep_id);
      }
      return 0;
    }
    st->loaded = true;
    st->res = std::move(next);
    if (is_save) {
      st->changed = true;
      if (st->on_saved) st->on_saved(st->res);
      st->done = true;
      DestroyWindow(hwnd);
      return 0;
    }
    if (exit_edit) st->edit_mode = false;
    SetWindowTextW(st->ed, utf8_to_wide(to_crlf(st->res.json)).c_str());
    st->sync_view(keep_id);
    st->set_busy(false);
    if (copy_after) copy_sources_tianshu(hwnd, st);
    return 0;
  }
  if (msg == WM_NOTIFY) {
    auto* hdr = reinterpret_cast<NMHDR*>(lp);
    if (hdr->hwndFrom == st->lv && hdr->code == NM_CUSTOMDRAW) {
      auto* cd = reinterpret_cast<NMLVCUSTOMDRAW*>(lp);
      if (cd->nmcd.dwDrawStage == CDDS_PREPAINT) return CDRF_NOTIFYITEMDRAW;
      if (cd->nmcd.dwDrawStage == CDDS_ITEMPREPAINT) {
        cd->clrTextBk = st->tg.surface;
        cd->clrText = st->tg.text;
        size_t idx = static_cast<size_t>(cd->nmcd.dwItemSpec);
        if (idx < st->res.rows.size()) {
          const auto& id = st->res.rows[idx].id;
          if (id.find('.') != std::string::npos) {
            cd->clrText = st->tg.text_sec;
          } else if (id.find(':') == std::string::npos && st->bold_font) {
            SelectObject(cd->nmcd.hdc, st->bold_font);
            return CDRF_NEWFONT;
          }
        }
        return CDRF_DODEFAULT;
      }
    }
    if (!st->syncing && !st->busy && st->loaded && hdr->hwndFrom == st->lv && hdr->code == LVN_ITEMCHANGED) {
      auto* nlv = reinterpret_cast<NMLISTVIEW*>(lp);
      UINT prev_chk = (nlv->uOldState & LVIS_STATEIMAGEMASK) >> 12;
      UINT cur_chk = (nlv->uNewState & LVIS_STATEIMAGEMASK) >> 12;
      if (prev_chk != 0 && cur_chk != 0 && prev_chk != cur_chk && nlv->iItem >= 0 && nlv->iItem < static_cast<int>(st->res.rows.size())) {
        std::string tid = st->res.rows[static_cast<size_t>(nlv->iItem)].id;
        MuzikoClient::SourcesRequest req;
        req.raw = st->res.json.empty() ? "{}" : st->res.json;
        req.toggle = tid;
        req.preview = true;
        start_sources_op(hwnd, st, std::move(req), tid);
      } else if ((nlv->uChanged & LVIF_STATE) && ((nlv->uOldState ^ nlv->uNewState) & (LVIS_SELECTED | LVIS_FOCUSED))) {
        st->sync_buttons();
      }
    } else if (!st->syncing && !st->busy && st->loaded && hdr->hwndFrom == st->lv && hdr->code == NM_DBLCLK) {
      auto* act = reinterpret_cast<NMITEMACTIVATE*>(lp);
      LVHITTESTINFO ht{}; ht.pt = act->ptAction;
      int idx = ListView_HitTest(st->lv, &ht);
      if (idx >= 0 && !(ht.flags & LVHT_ONITEMSTATEICON)) ListView_SetCheckState(st->lv, idx, !ListView_GetCheckState(st->lv, idx));
    }
  }
  if (msg == WM_COMMAND) {
    WORD id = LOWORD(wp);
    if (id == IDCANCEL) { if (st->saving) return 0; st->done = true; DestroyWindow(hwnd); return 0; }
    if (st->busy || !st->loaded) return 0;
    if (id == kIdSrcCopy) {
      if (st->edit_mode) {
        std::string raw = st->read_editor_text();
        if (raw != normalize_lf(st->res.json)) {
          MuzikoClient::SourcesRequest req;
          req.raw = SourcesDialogState::raw_or_empty_obj(std::move(raw));
          req.preview = true;
          start_sources_op(hwnd, st, std::move(req), "", false, false, false, true);
          return 0;
        }
      }
      copy_sources_tianshu(hwnd, st);
      return 0;
    }
    if (id == kIdSrcReset) {
      MuzikoClient::SourcesRequest req;
      req.use_default = true;
      req.preview = true;
      start_sources_op(hwnd, st, std::move(req));
      return 0;
    }
    if (id == kIdSrcUp || id == kIdSrcDown || id == kIdSrcDel) {
      int sel = st->selected_row();
      if (sel < 0 || st->edit_mode) return 0;
      std::string tid = st->res.rows[static_cast<size_t>(sel)].id;
      if (id == kIdSrcDel && tid == "library") return 0;
      MuzikoClient::SourcesRequest req;
      req.raw = st->res.json.empty() ? "{}" : st->res.json;
      req.preview = true;
      std::string keep = tid;
      if (id == kIdSrcDel) {
        req.del = tid;
        keep.clear();
        for (size_t i = static_cast<size_t>(sel) + 1; i < st->res.rows.size(); ++i) {
          const auto& rid = st->res.rows[i].id;
          if (rid.rfind(tid + ":", 0) != 0 && rid.rfind(tid + ".", 0) != 0) { keep = rid; break; }
        }
        if (keep.empty() && sel > 0) keep = st->res.rows[static_cast<size_t>(sel - 1)].id;
      } else {
        req.move = tid + (id == kIdSrcUp ? ":up" : ":down");
      }
      start_sources_op(hwnd, st, std::move(req), keep);
      return 0;
    }
    if (id == kIdSrcSwitch) {
      if (!st->edit_mode) {
        st->edit_mode = true;
        SetWindowTextW(st->ed, utf8_to_wide(to_crlf(st->res.json)).c_str());
        st->sync_view();
      } else {
        std::string raw = st->read_editor_text();
        if (raw == normalize_lf(st->res.json)) {
          st->edit_mode = false;
          st->sync_view();
        } else {
          MuzikoClient::SourcesRequest req;
          req.raw = SourcesDialogState::raw_or_empty_obj(std::move(raw));
          req.preview = true;
          start_sources_op(hwnd, st, std::move(req), "", true);
        }
      }
      return 0;
    }
    if (id == IDOK) {
      MuzikoClient::SourcesRequest req;
      req.raw = st->edit_mode ? SourcesDialogState::raw_or_empty_obj(st->read_editor_text()) : (st->res.json.empty() ? "{}" : st->res.json);
      start_sources_op(hwnd, st, std::move(req), "", false, true);
      return 0;
    }
  }
  if (msg == WM_CLOSE) { if (st->saving) return 0; st->done = true; DestroyWindow(hwnd); return 0; }
  if (msg == WM_DESTROY) {
    KillTimer(hwnd, kTimerSrcCopied);
    st->alive.store(false);
    if (st->font) { DeleteObject(st->font); st->font = nullptr; }
    if (st->bold_font) { DeleteObject(st->bold_font); st->bold_font = nullptr; }
    return 0;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

}  // namespace

// ============================================================================
// 公开 API 实现
// ============================================================================

void set_dialog_theme(const ThemePalette& pal) {
  std::lock_guard<std::mutex> lk(dialog_theme_mutex());
  dialog_theme_storage() = pal;
  dialog_theme_initialized() = true;
}

const ThemePalette& current_dialog_theme() {
  std::lock_guard<std::mutex> lk(dialog_theme_mutex());
  if (!dialog_theme_initialized()) {
    dialog_theme_storage() = resolve_theme("auto");
    dialog_theme_initialized() = true;
  }
  return dialog_theme_storage();
}

bool pick_folder(HWND owner, const std::wstring& title, std::string& path_utf8_out) {
  std::wstring wpath;
  bool ok = run_file_dialog<IFileOpenDialog>(CLSID_FileOpenDialog, owner, title, [](IFileOpenDialog* dlg) {
    DWORD opts = 0;
    dlg->GetOptions(&opts);
    dlg->SetOptions(opts | FOS_PICKFOLDERS | FOS_PATHMUSTEXIST);
  }, wpath);
  if (ok) path_utf8_out = wide_to_utf8(wpath);
  return ok && !path_utf8_out.empty();
}

bool prompt_text(HWND owner, const std::wstring& title, const std::wstring& label,
                 const std::string& initial_utf8, bool multiline,
                 std::string& value_utf8_out, bool allow_empty,
                 const std::wstring& placeholder,
                 const std::wstring& action_label,
                 const std::wstring& action_url,
                 const std::wstring& ok_label,
                 const std::wstring& ok_empty_label,
                 std::function<bool(const std::string&, std::string&)> on_submit) {
  static bool registered = false;
  const wchar_t* cls_name = L"MuzikoPromptDialogClass";
  if (!registered) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = prompt_wnd_proc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = nullptr;
    wc.lpszClassName = cls_name;
    RegisterClassExW(&wc);
    registered = true;
  }

  auto st = std::make_shared<TextPromptState>();
  st->label = label;
  st->value = utf8_to_wide(initial_utf8);
  st->placeholder = placeholder;
  st->action_label = action_label;
  st->action_url = action_url;
  st->ok_label = ok_label;
  st->ok_empty_label = ok_empty_label;
  st->on_submit = std::move(on_submit);
  st->multiline = multiline;
  st->allow_empty = allow_empty;
  st->dpi = owner ? GetDpiForWindow(owner) : 96;

  int w = scale_px(456, st->dpi);
  int h = scale_px(multiline ? 240 : (label.empty() ? 136 : 172), st->dpi);
  POINT p = center_dialog_pos(owner, w, h);
  HWND dlg = CreateWindowExW(
      WS_EX_DLGMODALFRAME, cls_name, title.c_str(),
      WS_POPUP | WS_CAPTION | WS_SYSMENU,
      p.x, p.y, w, h, owner, nullptr, GetModuleHandleW(nullptr), &st);
  if (!dlg) return false;

  if (owner) EnableWindow(owner, FALSE);
  ShowWindow(dlg, SW_SHOW);
  UpdateWindow(dlg);

  MSG msg{};
  BOOL gm = 1;
  while (!st->done && (gm = GetMessageW(&msg, nullptr, 0, 0)) > 0) {
    if (!multiline && msg.message == WM_KEYDOWN && msg.wParam == VK_RETURN) {
      SendMessageW(dlg, WM_COMMAND, IDOK, 0);
      continue;
    }
    if (msg.message == WM_KEYDOWN && msg.wParam == VK_ESCAPE) {
      SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0);
      continue;
    }
    if (!IsDialogMessageW(dlg, &msg)) {
      TranslateMessage(&msg);
      DispatchMessageW(&msg);
    }
  }
  st->alive.store(false);
  if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(msg.wParam));

  if (owner) {
    EnableWindow(owner, TRUE);
    SetForegroundWindow(owner);
    SetActiveWindow(owner);
    SetFocus(owner);
  }
  if (!st->accepted) return false;
  value_utf8_out = wide_to_utf8(st->value);
  return true;
}

AboutAction show_about(HWND owner, const ServiceSummary& summary,
                       const UserStore& personal,
                       std::wstring* out_cmd,
                       AboutLiveCallback on_live_cmd,
                       const UpdateInfo* available_update,
                       AboutUpdateCheckedCallback on_update_checked) {
  static bool registered = false;
  const wchar_t* cls_name = L"MuzikoAboutSettingsDlg";
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  if (!registered) {
    WNDCLASSEXW wc{}; wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = about_wnd_proc;
    wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = nullptr;
    wc.lpszClassName = cls_name;
    RegisterClassExW(&wc);
    registered = true;
  }

  auto st = std::make_shared<AboutDialogState>();
  st->summary = summary;
  st->cur_theme = personal.theme.empty() ? "auto" : personal.theme;
  st->cur_quality = personal.quality;
  st->cur_close = ConfigStore::load().close_behavior;
  st->cur_proxy = personal.force_proxy;
  st->cur_auto_check_update = personal.auto_check_update;
  if (available_update && available_update->has_update && !available_update->latest_version.empty()) {
    st->has_available_update = true; st->available_version = available_update->latest_version;
  }
  st->on_live_cmd = std::move(on_live_cmd);
  st->on_update_checked = std::move(on_update_checked);
  st->dpi = owner ? GetDpiForWindow(owner) : 96;

  // 拉取应用信息（本地同步，远程限时 400ms）
  bool is_rem = summary.is_remote();
  if (!is_rem || summary.remote_error.empty()) {
    json::Value about_res;
    bool about_ok = false;
    auto fetch_about = [](json::Value& out) {
      std::string err;
      return MuzikoClient::invoke("about", {}, out, err);
    };
    if (!is_rem) {
      about_ok = fetch_about(about_res);
    } else {
      auto prom = std::make_shared<std::promise<std::pair<bool, json::Value>>>();
      auto cancelled = std::make_shared<std::atomic<bool>>(false);
      auto fut = prom->get_future();
      std::thread([prom, cancelled, fetch_about]() {
        json::Value res;
        bool ok = (!cancelled->load() && MuzikoBridge::instance().is_open()) ? fetch_about(res) : false;
        if (!cancelled->load()) prom->set_value({ok, std::move(res)});
      }).detach();
      if (fut.wait_for(std::chrono::milliseconds(400)) == std::future_status::ready) {
        auto [ok, res] = fut.get();
        about_ok = ok;
        about_res = std::move(res);
      } else {
        cancelled->store(true);
      }
    }
    if (about_ok) {
      if (auto rows = about_res.get("rows"); rows && rows->as_array()) {
        for (const auto& item : *rows->as_array()) {
          auto r = item.as_array();
          if (!r || r->size() < 2) continue;
          std::string k = (*r)[0].as_string();
          std::string v = (*r)[1].as_string();
          std::string u = r->size() > 2 ? (*r)[2].as_string() : "";
          if (k.empty()) continue;
          if ((k == "版本" || k == "Version") && v.size() > 1 && (v[0] == 'v' || v[0] == 'V') &&
              std::isdigit(static_cast<unsigned char>(v[1]))) {
            v.erase(v.begin());
          }
          st->info_rows.push_back({utf8_to_wide(k), utf8_to_wide(v), utf8_to_wide(u)});
        }
      }
    }
  }

  int w = scale_px(560, st->dpi);
  int h = scale_px(640, st->dpi);
  POINT p = center_dialog_pos(owner, w, h);
  if (owner) EnableWindow(owner, FALSE);
  HWND dlg = CreateWindowExW(
      WS_EX_DLGMODALFRAME, cls_name, tr(L"偏好设置 · 众乐乐", L"Settings · Muziko"),
      WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_VSCROLL,
      p.x, p.y, w, h, owner, nullptr, hinst, &st);
  if (!dlg) {
    if (owner) EnableWindow(owner, TRUE);
    return AboutAction::Close;
  }

  ShowWindow(dlg, SW_SHOW);
  UpdateWindow(dlg);

  MSG m{};
  BOOL gm = 1;
  while (!st->done && IsWindow(dlg) && (gm = GetMessageW(&m, nullptr, 0, 0)) > 0) {
    if (m.message == WM_KEYDOWN && m.wParam == VK_ESCAPE) {
      SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0);
      continue;
    }
    if (!IsDialogMessageW(dlg, &m)) {
      TranslateMessage(&m);
      DispatchMessageW(&m);
    }
  }
  if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(m.wParam));
  if (owner) {
    EnableWindow(owner, TRUE);
    SetForegroundWindow(owner);
  }
  if (st->action == AboutAction::Command && out_cmd) *out_cmd = st->clicked_cmd;
  return st->action;
}

std::wstring show_vip_dialog(HWND owner, const ServiceSummary& summary,
                             const std::vector<VIPStatus>& vip_list,
                             VipActionCallback on_action) {
  auto vips = summary.vip_sources();
  if (vips.empty()) return {};

  static bool registered = false;
  const wchar_t* cls_name = L"MuzikoVipAccountsDlg";
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  if (!registered) {
    WNDCLASSEXW wc{}; wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = vip_wnd_proc;
    wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = nullptr;
    wc.lpszClassName = cls_name;
    RegisterClassExW(&wc);
    registered = true;
  }

  auto st = std::make_shared<VipDialogState>();
  st->summary = summary;
  st->sources = std::move(vips);
  st->vip_list = vip_list;
  st->on_action = std::move(on_action);
  st->dpi = owner ? GetDpiForWindow(owner) : 96;

  int w = scale_px(560, st->dpi);
  int h = scale_px(260, st->dpi);
  POINT p = center_dialog_pos(owner, w, h);
  if (owner) EnableWindow(owner, FALSE);
  HWND dlg = CreateWindowExW(
      WS_EX_DLGMODALFRAME, cls_name, tr(L"平台账号 · 众乐乐", L"Accounts · Muziko"),
      WS_POPUP | WS_CAPTION | WS_SYSMENU,
      p.x, p.y, w, h, owner, nullptr, hinst, &st);
  if (!dlg) {
    if (owner) EnableWindow(owner, TRUE);
    return {};
  }

  ShowWindow(dlg, SW_SHOW);
  UpdateWindow(dlg);

  MSG m{};
  BOOL gm = 1;
  while (!st->done && IsWindow(dlg) && (gm = GetMessageW(&m, nullptr, 0, 0)) > 0) {
    if (m.message == WM_KEYDOWN && m.wParam == VK_ESCAPE) {
      SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0);
      continue;
    }
    if (!IsDialogMessageW(dlg, &m)) {
      TranslateMessage(&m);
      DispatchMessageW(&m);
    }
  }
  if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(m.wParam));
  if (owner) {
    EnableWindow(owner, TRUE);
    SetForegroundWindow(owner);
  }
  return st->clicked;
}

bool confirm_action(HWND owner, const std::wstring& title, const std::wstring& message) {
  static bool registered = false;
  const wchar_t* cls_name = L"MuzikoConfirmDlg";
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  if (!registered) {
    WNDCLASSEXW wc{}; wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = confirm_wnd_proc;
    wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = nullptr;
    wc.lpszClassName = cls_name;
    RegisterClassExW(&wc);
    registered = true;
  }

  auto st = std::make_shared<ConfirmState>();
  st->message = message;
  st->dpi = owner ? GetDpiForWindow(owner) : 96;

  int w = scale_px(420, st->dpi);
  int h = scale_px(160, st->dpi);
  POINT p = center_dialog_pos(owner, w, h);
  if (owner) EnableWindow(owner, FALSE);
  HWND dlg = CreateWindowExW(
      WS_EX_DLGMODALFRAME, cls_name, title.c_str(),
      WS_POPUP | WS_CAPTION | WS_SYSMENU,
      p.x, p.y, w, h, owner, nullptr, hinst, &st);
  if (!dlg) {
    if (owner) EnableWindow(owner, TRUE);
    return false;
  }

  ShowWindow(dlg, SW_SHOW);
  UpdateWindow(dlg);

  MSG m{};
  BOOL gm = 1;
  while (!st->done && IsWindow(dlg) && (gm = GetMessageW(&m, nullptr, 0, 0)) > 0) {
    if (m.message == WM_KEYDOWN && m.wParam == VK_ESCAPE) {
      SendMessageW(dlg, WM_COMMAND, IDNO, 0);
      continue;
    }
    if (m.message == WM_KEYDOWN && m.wParam == VK_RETURN) {
      HWND focus = GetFocus();
      if (focus == st->btn_yes) {
        SendMessageW(dlg, WM_COMMAND, IDYES, 0);
      } else {
        SendMessageW(dlg, WM_COMMAND, IDNO, 0);
      }
      continue;
    }
    if (!IsDialogMessageW(dlg, &m)) {
      TranslateMessage(&m);
      DispatchMessageW(&m);
    }
  }
  if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(m.wParam));
  if (owner) {
    EnableWindow(owner, TRUE);
    SetForegroundWindow(owner);
  }
  return st->accepted;
}

QRLoginOutcome show_qr_login(HWND owner, const SourceMeta& meta, std::vector<VIPStatus>& vips_out) {
  static bool reg = false;
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  if (!reg) {
    WNDCLASSEXW wc{}; wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = qr_dialog_proc; wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = nullptr;
    wc.lpszClassName = L"MuzikoQRLoginDlg";
    RegisterClassExW(&wc); reg = true;
  }
  UINT dpi = owner ? GetDpiForWindow(owner) : 96;
  int w = scale_px(500, dpi), h = scale_px(500, dpi);
  POINT p = center_dialog_pos(owner, w, h);
  auto st = std::make_shared<QRDialogState>();
  st->platform = meta.id;
  st->platform_name = utf8_to_wide(meta.name.empty() ? provider_short_name(meta.id) : meta.name);
  std::wstring title = tr(L"扫码登录 · ", L"QR Sign In · ") + st->platform_name;
  if (owner) EnableWindow(owner, FALSE);
  HWND dlg = CreateWindowExW(WS_EX_DLGMODALFRAME, L"MuzikoQRLoginDlg", title.c_str(),
                             WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_VISIBLE,
                             p.x, p.y, w, h, owner, nullptr, hinst, &st);
  MSG m{};
  BOOL gm = 1;
  while (!st->done && IsWindow(dlg) && (gm = GetMessageW(&m, nullptr, 0, 0)) > 0) {
    if (m.message == WM_KEYDOWN && m.wParam == VK_ESCAPE) { SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0); continue; }
    if (!IsDialogMessageW(dlg, &m)) { TranslateMessage(&m); DispatchMessageW(&m); }
  }
  st->alive.store(false);
  if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(m.wParam));
  if (owner) { EnableWindow(owner, TRUE); SetForegroundWindow(owner); }
  if (st->outcome == QRLoginOutcome::Succeeded && st->has_result_vips) vips_out = std::move(st->result_vips);
  return st->outcome;
}

bool show_transfer_dialog(HWND owner, const std::string& kind,
                          std::function<void(const TransferImportResult&)> on_imported,
                          std::function<void(const std::string&)> on_copy) {
  static bool reg = false;
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  if (!reg) {
    WNDCLASSEXW wc{}; wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = transfer_dialog_proc; wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = nullptr;
    wc.lpszClassName = L"MuzikoTransferDlg";
    RegisterClassExW(&wc); reg = true;
  }
  UINT dpi = owner ? GetDpiForWindow(owner) : 96;
  int w = scale_px(500, dpi), h = scale_px(500, dpi);
  POINT p = center_dialog_pos(owner, w, h);
  auto st = std::make_shared<TransferDialogState>();
  st->kind = kind;
  st->on_imported = std::move(on_imported);
  st->on_copy = std::move(on_copy);
  std::wstring title = (kind == "vip") ? tr(L"平台账号 · 迁移", L"Accounts · Transfer") : ((kind == "sources") ? tr(L"动态音源 · 迁移", L"Sources · Transfer") : tr(L"用户数据 · 迁移", L"User Data · Transfer"));
  if (owner) EnableWindow(owner, FALSE);
  HWND dlg = CreateWindowExW(WS_EX_DLGMODALFRAME, L"MuzikoTransferDlg", title.c_str(),
                             WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_VISIBLE,
                             p.x, p.y, w, h, owner, nullptr, hinst, &st);
  MSG m{};
  BOOL gm = 1;
  while (!st->done && IsWindow(dlg) && (gm = GetMessageW(&m, nullptr, 0, 0)) > 0) {
    if (m.message == WM_KEYDOWN && m.wParam == VK_ESCAPE) { SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0); continue; }
    if (!IsDialogMessageW(dlg, &m)) { TranslateMessage(&m); DispatchMessageW(&m); }
  }
  st->alive.store(false);
  if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(m.wParam));
  if (owner) { EnableWindow(owner, TRUE); SetForegroundWindow(owner); }
  return true;
}

bool show_sources_dialog(HWND owner, bool initial_edit, bool& changed_out,
                         std::function<void(const std::string&)> on_copy,
                         std::function<void(const MuzikoClient::SourcesResult&)> on_saved) {
  changed_out = false;
  auto st = std::make_shared<SourcesDialogState>();
  st->edit_mode = initial_edit;
  st->on_copy = std::move(on_copy);
  st->on_saved = std::move(on_saved);
  st->tg.rebuild(current_dialog_theme());
  static bool reg = false;
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  if (!reg) {
    WNDCLASSEXW wc{}; wc.cbSize = sizeof(wc);
    wc.hInstance = hinst; wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = nullptr; wc.lpszClassName = L"MuzikoSourcesDlg";
    wc.lpfnWndProc = sources_dialog_proc;
    RegisterClassExW(&wc); reg = true;
  }
  UINT dpi = owner ? GetDpiForWindow(owner) : 96;
  st->dpi = dpi;
  int w = scale_px(560, dpi), h = scale_px(560, dpi), pad = scale_px(12, dpi), bh = scale_px(30, dpi), bw = scale_px(72, dpi), iw = scale_px(32, dpi), gap = scale_px(6, dpi);
  st->font = make_ui_font(13, dpi, FW_NORMAL);
  st->bold_font = make_ui_font(13, dpi, FW_SEMIBOLD);
  POINT p = center_dialog_pos(owner, w, h);
  if (owner) EnableWindow(owner, FALSE);
  HWND dlg = CreateWindowExW(WS_EX_DLGMODALFRAME, L"MuzikoSourcesDlg", tr(L"动态音源", L"Sources"), WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_VISIBLE, p.x, p.y, w, h, owner, nullptr, hinst, &st);
  if (!dlg) {
    if (st->font) { DeleteObject(st->font); st->font = nullptr; }
    if (st->bold_font) { DeleteObject(st->bold_font); st->bold_font = nullptr; }
    if (owner) EnableWindow(owner, TRUE);
    return false;
  }
  apply_dark_titlebar(dlg, st->tg.is_dark);

  RECT rc{}; GetClientRect(dlg, &rc);
  int body_w = rc.right - pad * 2, body_h = rc.bottom - pad * 3 - bh;
  int hint_h = scale_px(20, dpi), hint_gap = scale_px(6, dpi);
  st->lv = CreateWindowExW(0, WC_LISTVIEWW, L"", WS_CHILD | WS_BORDER | WS_TABSTOP | LVS_REPORT | LVS_NOCOLUMNHEADER | LVS_SINGLESEL | LVS_SHOWSELALWAYS, pad, pad, body_w, body_h, dlg, nullptr, hinst, nullptr);
  ListView_SetExtendedListViewStyle(st->lv, LVS_EX_CHECKBOXES | LVS_EX_FULLROWSELECT);
  ListView_SetBkColor(st->lv, st->tg.surface);
  ListView_SetTextBkColor(st->lv, st->tg.surface);
  ListView_SetTextColor(st->lv, st->tg.text);
  LVCOLUMNW col{}; col.mask = LVCF_WIDTH; col.cx = body_w - scale_px(24, dpi);
  ListView_InsertColumn(st->lv, 0, &col);
  st->ed_hint = CreateWindowExW(0, L"STATIC", tr(L"编辑 muziko.src JSON，或直接粘贴天书 / 配置链接", L"Edit muziko.src JSON, or paste Tianshu / config URL"),
                                WS_CHILD | SS_LEFT | SS_NOPREFIX, pad, pad, body_w, hint_h, dlg, nullptr, hinst, nullptr);
  st->ed = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | WS_BORDER | WS_TABSTOP | WS_VSCROLL | WS_HSCROLL | ES_MULTILINE | ES_AUTOVSCROLL | ES_AUTOHSCROLL | ES_WANTRETURN,
                           pad, pad + hint_h + hint_gap, body_w, body_h - hint_h - hint_gap, dlg, nullptr, hinst, nullptr);
  SendMessageW(st->ed, EM_SETLIMITTEXT, 0, 0);
  int by = rc.bottom - pad - bh;
  st->btn_cp = CreateWindowExW(0, L"BUTTON", tr(L"天书", L"Tianshu"), WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW, pad, by, bw, bh, dlg, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(kIdSrcCopy)), hinst, nullptr);
  st->btn_reset = CreateWindowExW(0, L"BUTTON", tr(L"默认", L"Default"), WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW, pad + bw + gap, by, bw, bh, dlg, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(kIdSrcReset)), hinst, nullptr);
  int ix = pad + (bw + gap) * 2 + gap;
  st->btn_up = CreateWindowExW(0, L"BUTTON", L"↑", WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW, ix, by, iw, bh, dlg, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(kIdSrcUp)), hinst, nullptr);
  st->btn_dn = CreateWindowExW(0, L"BUTTON", L"↓", WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW, ix + iw + gap, by, iw, bh, dlg, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(kIdSrcDown)), hinst, nullptr);
  st->btn_del = CreateWindowExW(0, L"BUTTON", L"✕", WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW, ix + (iw + gap) * 2, by, iw, bh, dlg, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(kIdSrcDel)), hinst, nullptr);
  st->btn_sw = CreateWindowExW(0, L"BUTTON", initial_edit ? tr(L"开关", L"Switches") : tr(L"编辑", L"Edit"), WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW, rc.right - pad - bw * 2 - gap, by, bw, bh, dlg, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(kIdSrcSwitch)), hinst, nullptr);
  st->btn_save = CreateWindowExW(0, L"BUTTON", tr(L"保存", L"Save"), WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW, rc.right - pad - bw, by, bw, bh, dlg, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(IDOK)), hinst, nullptr);
  if (st->font) {
    for (HWND c : {st->lv, st->ed_hint, st->ed, st->btn_cp, st->btn_reset, st->btn_up, st->btn_dn, st->btn_del, st->btn_sw, st->btn_save}) {
      SendMessageW(c, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
    }
  }
  st->sync_view();
  InvalidateRect(dlg, nullptr, TRUE);
  start_sources_op(dlg, st, {}, "", false, false, true);
  MSG m{};
  BOOL gm = 1;
  while (!st->done && IsWindow(dlg) && (gm = GetMessageW(&m, nullptr, 0, 0)) > 0) {
    if (m.message == WM_KEYDOWN && m.wParam == VK_ESCAPE) {
      SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0);
      continue;
    }
    if (!st->edit_mode && !st->busy && st->loaded && m.hwnd == st->lv) {
      if (m.message == WM_SYSKEYDOWN && (m.wParam == VK_UP || m.wParam == VK_DOWN)) {
        SendMessageW(dlg, WM_COMMAND, m.wParam == VK_UP ? kIdSrcUp : kIdSrcDown, 0);
        continue;
      }
      if (m.message == WM_KEYDOWN && m.wParam == VK_DELETE) {
        SendMessageW(dlg, WM_COMMAND, kIdSrcDel, 0);
        continue;
      }
    }
    if (!IsDialogMessageW(dlg, &m)) { TranslateMessage(&m); DispatchMessageW(&m); }
  }
  st->alive.store(false);
  if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(m.wParam));
  if (st->font) { DeleteObject(st->font); st->font = nullptr; }
  if (st->bold_font) { DeleteObject(st->bold_font); st->bold_font = nullptr; }
  if (owner) { EnableWindow(owner, TRUE); SetForegroundWindow(owner); }
  changed_out = st->changed;
  return st->loaded;
}

AddToPlaylistResult show_add_to_playlist_dialog(
    HWND owner, const TrackItem& track,
    const std::vector<PlaylistInfo>& playlists) {
  static bool registered = false;
  const wchar_t* cls_name = L"MuzikoAddToPlaylistDlg";
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  if (!registered) {
    WNDCLASSEXW wc{}; wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = add_pl_wnd_proc;
    wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = nullptr;
    wc.lpszClassName = cls_name;
    RegisterClassExW(&wc);
    registered = true;
  }

  auto st = std::make_shared<AddToPlaylistState>();
  st->track = track;
  st->playlists = playlists;
  std::string tkey = track.canonical_key();
  st->contains_track.reserve(playlists.size());
  for (const auto& pl : playlists) {
    bool found = std::any_of(pl.items.begin(), pl.items.end(),
                             [&](const TrackItem& it) { return it.canonical_key() == tkey; });
    st->contains_track.push_back(found);
  }
  st->dpi = owner ? GetDpiForWindow(owner) : 96;

  int w = scale_px(440, st->dpi);
  int h = scale_px(460, st->dpi);
  POINT p = center_dialog_pos(owner, w, h);
  if (owner) EnableWindow(owner, FALSE);
  HWND dlg = CreateWindowExW(
      WS_EX_DLGMODALFRAME, cls_name, tr(L"添加到歌单", L"Add to Playlist"),
      WS_POPUP | WS_CAPTION | WS_SYSMENU,
      p.x, p.y, w, h, owner, nullptr, hinst, &st);
  if (!dlg) {
    if (owner) EnableWindow(owner, TRUE);
    return {};
  }

  ShowWindow(dlg, SW_SHOW);
  UpdateWindow(dlg);

  MSG m{};
  BOOL gm = 1;
  while (!st->done && IsWindow(dlg) && (gm = GetMessageW(&m, nullptr, 0, 0)) > 0) {
    if (m.message == WM_KEYDOWN && m.wParam == VK_ESCAPE) {
      SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0);
      continue;
    }
    if (m.message == WM_KEYDOWN && m.wParam == VK_RETURN) {
      if (GetFocus() == st->hwnd_edit) {
        SendMessageW(dlg, WM_COMMAND, kIdAddPlCreate, 0);
        continue;
      }
    }
    if (!IsDialogMessageW(dlg, &m)) {
      TranslateMessage(&m);
      DispatchMessageW(&m);
    }
  }
  if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(m.wParam));
  if (owner) {
    EnableWindow(owner, TRUE);
    SetForegroundWindow(owner);
  }
  return st->result;
}

void show_track_info(HWND owner, const TrackItem& track,
                     const TrackInfoOptions& opts) {
  static bool registered = false;
  const wchar_t* cls_name = L"MuzikoTrackInfoDlg";
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  if (!registered) {
    WNDCLASSEXW wc{}; wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = track_info_wnd_proc;
    wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = nullptr;
    wc.lpszClassName = cls_name;
    RegisterClassExW(&wc);
    registered = true;
  }

  auto st = std::make_shared<TrackInfoState>();
  st->track = track;
  st->opts = opts;
  st->dpi = owner ? GetDpiForWindow(owner) : 96;

  auto add_row = [&](const wchar_t* label, const std::string& val, bool copyable = true, bool is_placeholder = false) {
    if (val.empty()) return;
    TrackInfoRow r;
    r.label = label;
    r.value_utf8 = copyable ? val : "";
    r.value_w = utf8_to_wide(val);
    r.copyable = copyable;
    r.is_origin_placeholder = is_placeholder;
    st->rows.push_back(std::move(r));
  };

  add_row(tr(L"曲目标题", L"Title"), track.title);
  add_row(tr(L"歌手频道", L"Artist"), track.artist);
  add_row(tr(L"所属专辑", L"Album"), track.album);
  std::string kind_lbl = track.kind == "library" ? tr_u8("曲库", "Library")
                       : (track.kind == "online" ? tr_u8("发现", "Discover")
                       : (track.kind == "podcast" ? tr_u8("播客", "Podcast")
                       : (track.kind == "radio" ? tr_u8("电台", "Radio") : track.kind)));
  std::string src_lbl = track.source.empty()
                            ? kind_lbl
                            : (kind_lbl + " · " + provider_short_name(track.source) + " (" + track.source + ")");
  add_row(tr(L"来源类型", L"Source"), src_lbl);
  add_row(tr(L"曲目编号", L"Item ID"), track.rid);
  add_row(tr(L"曲库目录", L"Folder"), track.dir);
  add_row(tr(L"会员标识", L"Access"), track.vip_tag);

  std::string tech;
  auto push_tech = [&](const std::string& s) {
    if (s.empty()) return;
    if (!tech.empty()) tech += " · ";
    tech += s;
  };
  if (opts.has_quality && track.kind == "online") push_tech(quality_label(opts.quality));
  if (!track.codec.empty()) {
    std::string up = track.codec;
    for (char& ch : up) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
    push_tech(up);
  }
  if (track.bitrate > 0) push_tech(std::to_string(track.bitrate) + " kbps");
  if (opts.is_proxied) push_tech(tr_u8("代理", "Proxy"));
  add_row(tr(L"音频参数", L"Audio"), tech);

  add_row(tr(L"曲目时长", L"Length"), track.duration);
  add_row(tr(L"发布时间", L"Date"), track.pub_date);
  if (!track.country.empty()) {
    add_row(tr(L"国家地区", L"Region"), TrackItem::region_badge_name(track.country, track.kind == "radio"));
  }
  add_row(tr(L"所属分类", L"Genre"), track.category);
  add_row(tr(L"曲目标签", L"Tags"), track.tags);
  add_row(tr(L"本地路径", L"File"), track.local_file());
  if (!opts.playback_url.empty()) {
    add_row(tr(L"播放地址", L"Playback"), opts.playback_url);
  }
  if (!track.url.empty() && track.url != opts.playback_url) {
    add_row(tr(L"曲目地址", L"Track"), track.url);
  }
  if (!track.direct_url.empty() && track.direct_url != track.url && track.direct_url != opts.playback_url) {
    add_row(tr(L"直链地址", L"Direct"), track.direct_url);
  }
  if (!track.raw_url.empty() && track.raw_url != track.url && track.raw_url != track.direct_url && track.raw_url != opts.playback_url) {
    add_row(tr(L"来源地址", L"Link"), track.raw_url);
  }
  add_row(tr(L"封面链接", L"Cover"), track.pic);

  if (opts.is_proxied && track.kind == "online" && !track.source.empty() && !track.rid.empty()) {
    add_row(tr(L"原始地址", L"Origin"), tr_u8("正在解析真实源地址…", "Resolving origin URL…"), false, true);
  }

  int w = scale_px(540, st->dpi);
  int h = scale_px(520, st->dpi);
  POINT p = center_dialog_pos(owner, w, h);
  if (owner) EnableWindow(owner, FALSE);
  HWND dlg = CreateWindowExW(
      WS_EX_DLGMODALFRAME, cls_name, tr(L"曲目详情", L"Track Info"),
      WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_VSCROLL,
      p.x, p.y, w, h, owner, nullptr, hinst, &st);
  if (!dlg) {
    if (owner) EnableWindow(owner, TRUE);
    return;
  }

  ShowWindow(dlg, SW_SHOW);
  UpdateWindow(dlg);

  MSG m{};
  BOOL gm = 1;
  while (!st->done && IsWindow(dlg) && (gm = GetMessageW(&m, nullptr, 0, 0)) > 0) {
    if (m.message == WM_KEYDOWN && m.wParam == VK_ESCAPE) {
      SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0);
      continue;
    }
    if (!IsDialogMessageW(dlg, &m)) {
      TranslateMessage(&m);
      DispatchMessageW(&m);
    }
  }
  st->alive.store(false);
  if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(m.wParam));
  if (owner) {
    EnableWindow(owner, TRUE);
    SetForegroundWindow(owner);
  }
}

namespace {

constexpr UINT WM_APP_UPD_STATE = WM_APP + 240;
enum UpdateCtrlId : int { kIdUpdIgnore = 6701, kIdUpdRelease = 6702, kIdUpdAction = 6703 };

std::wstring format_bytes_w(int64_t b) {
  if (b <= 0) return L"";
  wchar_t buf[48]{};
  if (b >= 1048576) std::swprintf(buf, 48, L"%.1f MB", b / 1048576.0);
  else if (b >= 1024) std::swprintf(buf, 48, L"%.0f KB", b / 1024.0);
  else std::swprintf(buf, 48, L"%lld B", static_cast<long long>(b));
  return buf;
}

bool download_and_verify_winhttp(const std::string& url, const std::wstring& dest_path, int64_t fallback_total,
                                 std::string expected_sha, const std::shared_ptr<std::atomic<bool>>& cancel,
                                 const std::function<void(int64_t, int64_t)>& on_progress, std::string& err_out) {
  expected_sha = trim_ascii_ws(std::move(expected_sha));
  for (char& c : expected_sha) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  if (expected_sha.rfind("sha256:", 0) == 0) expected_sha = trim_ascii_ws(expected_sha.substr(7));
  std::wstring wurl = utf8_to_wide(url);
  URL_COMPONENTSW uc{}; uc.dwStructSize = sizeof(uc);
  uc.dwSchemeLength = uc.dwHostNameLength = uc.dwUrlPathLength = uc.dwExtraInfoLength = static_cast<DWORD>(-1);
  if (wurl.empty() || !WinHttpCrackUrl(wurl.c_str(), static_cast<DWORD>(wurl.size()), 0, &uc) || !uc.dwHostNameLength) { err_out = tr_u8("无效的下载地址", "Invalid download URL"); return false; }
  std::wstring host(uc.lpszHostName, uc.dwHostNameLength), path(uc.lpszUrlPath, uc.dwUrlPathLength);
  if (uc.dwExtraInfoLength) path.append(uc.lpszExtraInfo, uc.dwExtraInfoLength);
  if (path.empty()) path = L"/";

  HINTERNET sess = WinHttpOpen(L"Muziko-Updater/1.0", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nullptr, nullptr, 0);
  if (!sess) sess = WinHttpOpen(L"Muziko-Updater/1.0", WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, nullptr, nullptr, 0);
  HINTERNET conn = nullptr, req = nullptr; BCRYPT_ALG_HANDLE alg = nullptr; BCRYPT_HASH_HANDLE hash = nullptr;
  std::ofstream ofs; bool created = false;
  auto cleanup = [&](bool rm) {
    if (ofs.is_open()) ofs.close();
    if (rm && created) { std::error_code ec; std::filesystem::remove(std::filesystem::path(dest_path), ec); }
    if (hash) BCryptDestroyHash(hash); if (alg) BCryptCloseAlgorithmProvider(alg, 0);
    if (req) WinHttpCloseHandle(req); if (conn) WinHttpCloseHandle(conn); if (sess) WinHttpCloseHandle(sess);
  };
  auto fail = [&](std::string msg) { err_out = std::move(msg); cleanup(true); return false; };
  if (!sess) return fail(tr_u8("初始化 WinHTTP 失败", "Failed to initialize WinHTTP"));
  WinHttpSetTimeouts(sess, 15000, 15000, 30000, 60000);
#ifndef WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3
  constexpr DWORD kTls13 = 0x00002000;
#else
  constexpr DWORD kTls13 = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3;
#endif
  DWORD tls = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 | kTls13, redir = WINHTTP_OPTION_REDIRECT_POLICY_ALWAYS, status = 0, ssz = sizeof(status);
  if (!WinHttpSetOption(sess, WINHTTP_OPTION_SECURE_PROTOCOLS, &tls, sizeof(tls))) { tls = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2; WinHttpSetOption(sess, WINHTTP_OPTION_SECURE_PROTOCOLS, &tls, sizeof(tls)); }
  if (!(conn = WinHttpConnect(sess, host.c_str(), uc.nPort, 0))) return fail(tr_u8("连接下载服务器失败", "Failed to connect to download server"));
  if (!(req = WinHttpOpenRequest(conn, L"GET", path.c_str(), nullptr, WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, uc.nScheme == INTERNET_SCHEME_HTTPS ? WINHTTP_FLAG_SECURE : 0)))
    return fail(tr_u8("创建下载请求失败", "Failed to create HTTP request"));
  WinHttpSetOption(req, WINHTTP_OPTION_REDIRECT_POLICY, &redir, sizeof(redir));
  if (!WinHttpSendRequest(req, WINHTTP_NO_ADDITIONAL_HEADERS, 0, nullptr, 0, 0, 0) || !WinHttpReceiveResponse(req, nullptr)) return fail(tr_u8("下载请求失败，请检查网络连接", "Download request failed"));
  if (!WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, nullptr, &status, &ssz, nullptr) || status != 200)
    return fail(std::string(tr_u8("服务器返回异常状态：", "Unexpected HTTP status: ")) + std::to_string(status));

  DWORD obj_len = 0, hash_len = 0, cb = 0; std::vector<UCHAR> obj, digest;
  if (!expected_sha.empty() && (BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0) < 0 ||
      BCryptGetProperty(alg, BCRYPT_OBJECT_LENGTH, reinterpret_cast<PUCHAR>(&obj_len), sizeof(obj_len), &cb, 0) < 0 ||
      BCryptGetProperty(alg, BCRYPT_HASH_LENGTH, reinterpret_cast<PUCHAR>(&hash_len), sizeof(hash_len), &cb, 0) < 0 || !obj_len || !hash_len ||
      (obj.resize(obj_len), digest.resize(hash_len), BCryptCreateHash(alg, &hash, obj.data(), obj_len, nullptr, 0, 0) < 0)))
    return fail(tr_u8("初始化 SHA-256 校验失败", "Failed to initialize SHA-256"));

  int64_t total = fallback_total, downloaded = 0; wchar_t lbuf[64]{}; DWORD lsz = sizeof(lbuf);
  if (WinHttpQueryHeaders(req, WINHTTP_QUERY_CONTENT_LENGTH, nullptr, lbuf, &lsz, nullptr)) if (int64_t p = _wtoi64(lbuf); p > 0) total = p;
  ofs.open(std::filesystem::path(dest_path), std::ios::binary | std::ios::trunc);
  if (!ofs) return fail(tr_u8("无法创建临时安装包文件", "Failed to create temporary file"));
  created = true; std::vector<char> buf(65536); uint64_t last_rep = 0;
  on_progress(0, total);
  for (DWORD avail = 0, got = 0;;) {
    if (cancel->load()) return fail(tr_u8("已取消下载", "Download cancelled"));
    if (!WinHttpQueryDataAvailable(req, &avail)) return fail(tr_u8("读取下载流失败", "Failed to read download stream"));
    if (!avail) break;
    if (!WinHttpReadData(req, buf.data(), std::min<DWORD>(avail, static_cast<DWORD>(buf.size())), &got)) return fail(tr_u8("下载中断，请重试", "Download interrupted"));
    if (!got) break;
    if (!ofs.write(buf.data(), static_cast<std::streamsize>(got))) return fail(tr_u8("写入临时文件失败（磁盘空间不足）", "Failed to write temporary file"));
    if (hash && BCryptHashData(hash, reinterpret_cast<PUCHAR>(buf.data()), got, 0) < 0) return fail(tr_u8("计算 SHA-256 失败", "SHA-256 hashing failed"));
    downloaded += got;
    if (uint64_t now = GetTickCount64(); now - last_rep >= 80 || (total > 0 && downloaded >= total)) { last_rep = now; on_progress(downloaded, total); }
  }
  ofs.flush();
  if (downloaded <= 0) return fail(tr_u8("下载的文件为空", "Downloaded file is empty"));
  if (hash) {
    if (BCryptFinishHash(hash, digest.data(), hash_len, 0) < 0) return fail(tr_u8("完成 SHA-256 校验失败", "Failed to finalize SHA-256 hash"));
    std::string hex; hex.reserve(digest.size() * 2);
    for (UCHAR b : digest) { hex.push_back("0123456789abcdef"[b >> 4]); hex.push_back("0123456789abcdef"[b & 0xF]); }
    if (hex != expected_sha) return fail(tr_u8("SHA-256 校验不匹配，已删除下载文件", "SHA-256 mismatch; downloaded file removed"));
  }
  cleanup(false); on_progress(downloaded, total > 0 ? total : downloaded);
  return true;
}

bool launch_in_place_update_script(const std::wstring& downloaded_exe, const std::wstring& cur_exe, std::string& err_out) {
  if (cur_exe.empty()) { err_out = tr_u8("无法获取当前程序路径", "Failed to resolve current executable path"); return false; }
  std::error_code ec; DWORD pid = GetCurrentProcessId();
  auto script = std::filesystem::temp_directory_path(ec) / (L"muziko_updater_" + std::to_wstring(pid) + L".cmd");
  std::ostringstream bat;
  bat << "@echo off\r\nchcp 65001 >nul\r\nsetlocal\r\nset \"PID=" << pid << "\"\r\nset \"SRC=" << wide_to_utf8(downloaded_exe)
      << "\"\r\nset \"DST=" << wide_to_utf8(cur_exe) << "\"\r\nset /a WAITS=0\r\n:wait_loop\r\n"
      << "tasklist /FI \"PID eq %PID%\" /FO CSV /NH 2>nul | find \"\\\"%PID%\\\"\" >nul\r\n"
      << "if not errorlevel 1 (\r\nset /a WAITS+=1\r\nif %WAITS% LSS 30 (\r\ntimeout /t 1 /nobreak >nul\r\ngoto wait_loop\r\n)\r\n)\r\n"
      << "set /a RETRIES=0\r\n:move_loop\r\nmove /y \"%SRC%\" \"%DST%\" >nul 2>&1\r\n"
      << "if errorlevel 1 (\r\nset /a RETRIES+=1\r\nif %RETRIES% LSS 15 (\r\ntimeout /t 1 /nobreak >nul\r\ngoto move_loop\r\n)\r\ndel /f /q \"%~f0\" >nul 2>&1\r\nexit /b 1\r\n)\r\n"
      << "start \"\" \"%DST%\"\r\ndel /f /q \"%~f0\" >nul 2>&1\r\n";
  if (std::ofstream ofs(script, std::ios::binary | std::ios::trunc); !(ofs << bat.str()).flush()) {
    err_out = tr_u8("写入更新脚本失败", "Failed to write updater script"); return false;
  }
  std::wstring cmd = L"cmd.exe /c \"" + script.wstring() + L"\"";
  STARTUPINFOW si{}; si.cb = sizeof(si); si.dwFlags = STARTF_USESHOWWINDOW; si.wShowWindow = SW_HIDE;
  PROCESS_INFORMATION pi{};
  if (!CreateProcessW(nullptr, cmd.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW | DETACHED_PROCESS, nullptr, nullptr, &si, &pi)) {
    std::filesystem::remove(script, ec); err_out = tr_u8("启动更新脚本失败", "Failed to launch updater script"); return false;
  }
  CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
  return true;
}

struct UpdateDialogState {
  UpdateInfo info;
  UpdateDialogAction action = UpdateDialogAction::Close;
  bool done = false, busy = false, is_error = false, finished_restart = false;
  float progress = 0.0f;
  UINT dpi = 96;
  std::atomic<bool> alive{true};
  std::shared_ptr<std::atomic<bool>> cancel = std::make_shared<std::atomic<bool>>(false);
  std::mutex mu;
  std::wstring status_text;
  DialogThemeGdi tg;
  HFONT fonts[4]{};
  RECT notes_rc{}, prog_rc{};
  HWND lbl_sub = nullptr, lbl_status = nullptr, ed_notes = nullptr, btn_ignore = nullptr, btn_cancel = nullptr, btn_action = nullptr;

  void sync_ui(HWND hwnd) {
    bool b = false, r = false; std::wstring s;
    { std::lock_guard<std::mutex> lk(mu); b = busy; r = finished_restart; s = status_text; }
    if (lbl_status) { SetWindowTextW(lbl_status, s.c_str()); InvalidateRect(lbl_status, nullptr, TRUE); }
    if (btn_ignore) EnableWindow(btn_ignore, !b);
    if (btn_action) {
      EnableWindow(btn_action, !b);
      SetWindowTextW(btn_action, b ? tr(L"更新中…", L"Updating…") : (info.can_in_place_exe_update() ? tr(L"立即更新", L"Update Now") : tr(L"前往下载", L"Download")));
    }
    if (btn_cancel) SetWindowTextW(btn_cancel, b ? tr(L"取消下载", L"Cancel") : tr(L"稍后", L"Later"));
    InvalidateRect(hwnd, &prog_rc, TRUE);
    if (r) { action = UpdateDialogAction::AppliedAndRestart; done = true; DestroyWindow(hwnd); }
  }
};

void start_in_place_update_worker(HWND hwnd, std::shared_ptr<UpdateDialogState> st) {
  auto cancel = st->cancel = std::make_shared<std::atomic<bool>>(false);
  auto post = [hwnd, st](bool busy, bool err, float prog, std::wstring txt, bool restart = false) {
    { std::lock_guard<std::mutex> lk(st->mu); st->busy = busy; st->is_error = err; st->progress = prog; st->status_text = std::move(txt); st->finished_restart = restart; }
    if (st->alive.load() && IsWindow(hwnd)) PostMessageW(hwnd, WM_APP_UPD_STATE, 0, 0);
  };
  post(true, false, 0.0f, tr(L"正在连接下载服务器…", L"Connecting to download server…"));
  st->sync_ui(hwnd);
  UpdateInfo info = st->info;
  std::thread([cancel, info, post]() {
    wchar_t cur_buf[4096]{};
    DWORD cn = GetModuleFileNameW(nullptr, cur_buf, 4096);
    std::wstring cur_exe = (cn > 0 && cn < 4096) ? std::wstring(cur_buf, cn) : L"";
    std::error_code ec;
    std::wstring fname = L"muziko_update_" + std::to_wstring(GetCurrentProcessId()) + L".exe.tmp";
    std::filesystem::path temp_p = std::filesystem::temp_directory_path(ec) / fname;
    if (!cur_exe.empty()) {
      auto same = std::filesystem::path(cur_exe).parent_path() / fname;
      if (std::ofstream probe(same, std::ios::binary | std::ios::trunc); probe.is_open()) { probe.close(); std::filesystem::remove(same, ec); temp_p = same; }
    }
    std::string err;
    bool ok = download_and_verify_winhttp(info.download_url, temp_p.wstring(), info.asset_size, info.sha256, cancel, [&](int64_t got, int64_t total) {
      float p = total > 0 ? std::clamp(static_cast<float>(got) / total, 0.0f, 1.0f) : 0.0f;
      post(true, false, p, std::wstring(tr(L"正在下载更新 ", L"Downloading ")) +
          (total > 0 ? std::to_wstring(static_cast<int>(std::lround(p * 100.0f))) + L"% (" + format_bytes_w(got) + L" / " + format_bytes_w(total) + L")" : format_bytes_w(got)));
    }, err);
    if (!ok) { post(false, !cancel->load(), 0.0f, utf8_to_wide(err.empty() ? tr_u8("下载失败", "Download failed") : err)); return; }
    if (cancel->load()) { std::filesystem::remove(temp_p, ec); post(false, false, 0.0f, tr(L"已取消更新", L"Update cancelled")); return; }
    post(true, false, 1.0f, tr(L"校验通过，正在准备替换并重启…", L"Verified. Preparing to restart…"));
    if (!launch_in_place_update_script(temp_p.wstring(), cur_exe, err)) { std::filesystem::remove(temp_p, ec); post(false, true, 0.0f, utf8_to_wide(err)); return; }
    post(false, false, 1.0f, tr(L"正在重启应用…", L"Restarting…"), true);
  }).detach();
}

std::string normalize_release_notes(std::string md) {
  if (is_zh()) {
    const std::string from = "Full Changelog";
    const std::string to = "完整变更记录";
    size_t pos = 0;
    while ((pos = md.find(from, pos)) != std::string::npos) {
      md.replace(pos, from.size(), to);
      pos += to.size();
    }
  }
  return md;
}

std::string markdown_to_rtf(const std::string& md, const DialogThemeGdi& tg) {
  auto rgb = [](COLORREF c) {
    return "\\red" + std::to_string(GetRValue(c)) + "\\green" + std::to_string(GetGValue(c)) +
           "\\blue" + std::to_string(GetBValue(c)) + ";";
  };
  auto esc = [](std::string& o, const std::string& u8) {
    for (wchar_t wc : utf8_to_wide(u8)) {
      if (wc == L'\\' || wc == L'{' || wc == L'}') { o.push_back('\\'); o.push_back(static_cast<char>(wc)); }
      else if (wc >= 0x20 && wc < 0x7f) o.push_back(static_cast<char>(wc));
      else if (wc >= 0x80) o += "\\u" + std::to_string(static_cast<int16_t>(wc)) + "?";
    }
  };
  auto inline_md = [&](std::string& o, const std::string& s) {
    size_t i = 0, n = s.size();
    while (i < n) {
      if (s[i] == '`') {
        if (size_t e = s.find('`', i + 1); e != std::string::npos) {
          o += "{\\f1\\fs18\\cf3 "; esc(o, s.substr(i + 1, e - i - 1)); o += "}"; i = e + 1; continue;
        }
      }
      if (i + 1 < n && s[i] == '*' && s[i + 1] == '*') {
        if (size_t e = s.find("**", i + 2); e != std::string::npos) {
          o += "{\\b "; esc(o, s.substr(i + 2, e - i - 2)); o += "}"; i = e + 2; continue;
        }
      }
      if (s[i] == '[') {
        if (size_t rb = s.find("](", i + 1); rb != std::string::npos) {
          if (size_t rp = s.find(')', rb + 2); rp != std::string::npos) {
            o += "{\\cf3 "; esc(o, s.substr(i + 1, rb - i - 1)); o += "}"; i = rp + 1; continue;
          }
        }
      }
      size_t j = i + 1;
      while (j < n && s[j] != '`' && s[j] != '[' && !(j + 1 < n && s[j] == '*' && s[j + 1] == '*')) ++j;
      esc(o, s.substr(i, j - i)); i = j;
    }
  };
  std::string out = "{\\rtf1\\ansi\\ansicpg65001\\uc1\\deff0{\\fonttbl{\\f0\\fnil\\fcharset134 Microsoft YaHei UI;}"
                    "{\\f1\\fmodern\\fcharset0 Consolas;}}{\\colortbl;" +
                    rgb(tg.text) + rgb(tg.text_sec) + rgb(tg.accent) + "}";
  std::istringstream iss(md);
  std::string line; bool first = true;
  while (std::getline(iss, line)) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    size_t sp = 0; while (sp < line.size() && line[sp] == ' ') ++sp;
    if (sp == line.size()) { if (!first) out += "\\pard\\sa40\\fs10\\par\n"; continue; }
    if (line[sp] == '#') {
      size_t h = sp; while (h < line.size() && line[h] == '#') ++h;
      size_t level = h - sp;
      while (h < line.size() && line[h] == ' ') ++h;
      const char* hfs = (level <= 1) ? "\\fs23" : (level == 2 ? "\\fs21" : "\\fs20");
      out += first ? "\\pard\\sa60\\f0\\b" : "\\pard\\sb120\\sa60\\f0\\b";
      out += hfs;
      out += "\\cf1 ";
      inline_md(out, line.substr(h)); out += "\\b0\\fs19\\par\n";
    } else if (sp + 1 < line.size() && (line[sp] == '-' || line[sp] == '*' || line[sp] == '+') && line[sp + 1] == ' ') {
      int li = 240 + static_cast<int>(sp) * 60;
      out += "\\pard\\li" + std::to_string(li) + "\\fi-150\\sa50\\sl260\\slmult1\\f0\\fs19\\cf2\\u8226? \\cf1 ";
      inline_md(out, line.substr(sp + 2)); out += "\\par\n";
    } else {
      out += "\\pard\\sa60\\sl260\\slmult1\\f0\\fs19\\cf1 ";
      inline_md(out, line.substr(sp)); out += "\\par\n";
    }
    first = false;
  }
  return out + "}";
}

struct RtfStreamBuf { const char* data; size_t len, pos; };
DWORD CALLBACK rtf_stream_cb(DWORD_PTR cookie, LPBYTE buf, LONG cb, LONG* pcb) {
  auto* s = reinterpret_cast<RtfStreamBuf*>(cookie);
  LONG n = static_cast<LONG>(std::min<size_t>(static_cast<size_t>(std::max<LONG>(0, cb)), s->len - s->pos));
  if (n > 0) { std::memcpy(buf, s->data + s->pos, static_cast<size_t>(n)); s->pos += static_cast<size_t>(n); }
  if (pcb) *pcb = n;
  return 0;
}

LRESULT CALLBACK update_dialog_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<UpdateDialogState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  switch (msg) {
    case WM_NCCREATE: SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams)); return TRUE;
    case WM_CREATE: {
      if (!st) return -1;
      UINT dpi = st->dpi ? st->dpi : 96;
      auto S = [&](int d) { return scale_px(d, dpi); };
      st->tg.rebuild(current_dialog_theme()); apply_dark_titlebar(hwnd, st->tg.is_dark);
      st->fonts[0] = make_ui_font(17, dpi, FW_SEMIBOLD); st->fonts[1] = make_ui_font(13, dpi, FW_SEMIBOLD);
      st->fonts[2] = make_ui_font(13, dpi, FW_NORMAL);   st->fonts[3] = make_ui_font(12, dpi, FW_NORMAL);
      RECT cli{}; GetClientRect(hwnd, &cli);
      int pad = S(20), cw = cli.right - pad * 2, y = S(16), bh = S(32), sh = S(18), ph = S(6), in = S(10);
      int fy = cli.bottom - pad - bh, py = fy - S(14) - ph, sy = py - S(6) - sh;
      auto mk = [&](const wchar_t* cls, const wchar_t* txt, DWORD style, int x, int yy, int w, int h, int id, HFONT f) {
        HWND c = CreateWindowExW(0, cls, txt, WS_CHILD | WS_VISIBLE | style, x, yy, w, h, hwnd, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), nullptr, nullptr);
        SendMessageW(c, WM_SETFONT, reinterpret_cast<WPARAM>(f), TRUE); return c;
      };
      mk(L"STATIC", tr(L"发现新版本", L"Update Available"), SS_NOPREFIX, pad, y, cw, S(24), 0, st->fonts[0]);
      std::wstring ver = std::wstring(tr(L"当前 ", L"Current ")) + format_version(st->info.current_version.empty() ? APP_VERSION : st->info.current_version) +
          L"  →  " + tr(L"最新 ", L"Latest ") + format_version(st->info.latest_version) + (st->info.asset_size > 0 ? L"   ·   " + format_bytes_w(st->info.asset_size) : L"");
      st->lbl_sub = mk(L"STATIC", ver.c_str(), SS_NOPREFIX | SS_ENDELLIPSIS, pad, y + S(26), cw, S(20), 0, st->fonts[1]);
      st->notes_rc = {pad, y + S(52), pad + cw, std::max<int>(y + S(172), sy - S(12))};
      std::string notes_md = st->info.release_notes.empty()
          ? tr_u8("暂无更新说明。", "No release notes provided.")
          : normalize_release_notes(st->info.release_notes);
      static HMODULE msftedit = LoadLibraryW(L"Msftedit.dll");
      int nx = st->notes_rc.left + in, ny = st->notes_rc.top + in;
      int nw = st->notes_rc.right - st->notes_rc.left - in * 2, nh = st->notes_rc.bottom - st->notes_rc.top - in * 2;
      if (msftedit) {
        st->ed_notes = CreateWindowExW(0, MSFTEDIT_CLASS, L"", WS_CHILD | WS_VISIBLE | WS_VSCROLL | ES_MULTILINE | ES_READONLY | ES_AUTOVSCROLL,
                                       nx, ny, nw, nh, hwnd, nullptr, nullptr, nullptr);
      }
      if (st->ed_notes) {
        SendMessageW(st->ed_notes, EM_SETBKGNDCOLOR, 0, static_cast<LPARAM>(st->tg.card));
        std::string rtf = markdown_to_rtf(notes_md, st->tg);
        RtfStreamBuf sbuf{rtf.data(), rtf.size(), 0};
        EDITSTREAM es{reinterpret_cast<DWORD_PTR>(&sbuf), 0, rtf_stream_cb};
        SendMessageW(st->ed_notes, EM_STREAMIN, SF_RTF, reinterpret_cast<LPARAM>(&es));
        SendMessageW(st->ed_notes, EM_SETSEL, 0, 0);
      } else {
        std::wstring notes = utf8_to_wide(to_crlf(notes_md));
        st->ed_notes = mk(L"EDIT", notes.c_str(), WS_VSCROLL | ES_MULTILINE | ES_READONLY | ES_AUTOVSCROLL, nx, ny, nw, nh, 0, st->fonts[2]);
      }
      std::wstring pub = st->info.published_at.empty() ? L"" : std::wstring(tr(L"发布时间：", L"Published: ")) + utf8_to_wide(st->info.published_at.substr(0, 10));
      st->lbl_status = mk(L"STATIC", pub.c_str(), SS_NOPREFIX | SS_ENDELLIPSIS, pad, sy, cw, sh, 0, st->fonts[3]);
      st->prog_rc = {pad, py, pad + cw, py + ph};
      int gap = S(8), w_ign = is_zh() ? S(92) : S(106), w_can = is_zh() ? S(76) : S(80), w_act = is_zh() ? S(96) : S(108), rx = pad + cw - w_act;
      st->btn_ignore = mk(L"BUTTON", tr(L"忽略此版本", L"Ignore"), WS_TABSTOP | BS_OWNERDRAW, pad, fy, w_ign, bh, kIdUpdIgnore, st->fonts[2]);
      HWND btn_rel = mk(L"BUTTON", tr(L"查看发布页", L"Release Page"), WS_TABSTOP | BS_OWNERDRAW, pad + w_ign + gap, fy, w_ign, bh, kIdUpdRelease, st->fonts[2]);
      if (st->info.release_url.empty()) EnableWindow(btn_rel, FALSE);
      st->btn_cancel = mk(L"BUTTON", tr(L"稍后", L"Later"), WS_TABSTOP | BS_OWNERDRAW, rx - gap - w_can, fy, w_can, bh, IDCANCEL, st->fonts[2]);
      st->btn_action = mk(L"BUTTON", st->info.can_in_place_exe_update() ? tr(L"立即更新", L"Update Now") : tr(L"前往下载", L"Download"), WS_TABSTOP | BS_OWNERDRAW, rx, fy, w_act, bh, kIdUpdAction, st->fonts[2]);
      return 0;
    }
    case WM_APP_UPD_STATE: if (st) st->sync_ui(hwnd); return 0;
    case WM_ERASEBKGND: if (st && st->tg.br_bg) { RECT rc{}; GetClientRect(hwnd, &rc); FillRect(reinterpret_cast<HDC>(wp), &rc, st->tg.br_bg); return 1; } break;
    case WM_PAINT: {
      PAINTSTRUCT ps{}; HDC hdc = BeginPaint(hwnd, &ps);
      if (st) {
        draw_round_box(hdc, st->notes_rc, scale_px(10, st->dpi), st->tg.card, st->tg.border, 1);
        float prog = 0.0f; bool busy = false; { std::lock_guard<std::mutex> lk(st->mu); prog = st->progress; busy = st->busy; }
        if (busy || prog > 0.0f) {
          int rad = std::max<int>(2, (st->prog_rc.bottom - st->prog_rc.top) / 2);
          draw_round_box(hdc, st->prog_rc, rad, st->tg.border, st->tg.border, 0);
          if (prog > 0.0f) {
            RECT frc = st->prog_rc; frc.right = std::min<int>(st->prog_rc.right, st->prog_rc.left + std::max<int>(rad * 2, static_cast<int>(std::lround((st->prog_rc.right - st->prog_rc.left) * std::clamp(prog, 0.0f, 1.0f)))));
            draw_round_box(hdc, frc, rad, st->tg.accent, st->tg.accent, 0);
          }
        }
      }
      EndPaint(hwnd, &ps); return 0;
    }
    case WM_CTLCOLORDLG: if (st && st->tg.br_bg) return reinterpret_cast<LRESULT>(st->tg.br_bg); break;
    case WM_CTLCOLORSTATIC:
      if (st && st->tg.br_bg) {
        HWND c = reinterpret_cast<HWND>(lp); HDC hdc = reinterpret_cast<HDC>(wp);
        if (c == st->ed_notes) { SetTextColor(hdc, st->tg.text); SetBkColor(hdc, st->tg.card); return reinterpret_cast<LRESULT>(st->tg.br_card); }
        bool err = false; if (c == st->lbl_status) { std::lock_guard<std::mutex> lk(st->mu); err = st->is_error; }
        SetTextColor(hdc, (c == st->lbl_status && err) ? st->tg.danger : ((c == st->lbl_status || c == st->lbl_sub) ? st->tg.text_sec : st->tg.text));
        SetBkMode(hdc, TRANSPARENT); return reinterpret_cast<LRESULT>(st->tg.br_bg);
      } break;
    case WM_DRAWITEM:
      if (st && lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp); int id = static_cast<int>(dis->CtlID);
        draw_themed_button(dis, st->tg, id == kIdUpdAction ? BtnStyle::Primary : (id == kIdUpdIgnore ? BtnStyle::Subtle : BtnStyle::Secondary), st->dpi, false, false);
        return TRUE;
      } break;
    case WM_COMMAND:
      if (st) {
        int id = LOWORD(wp);
        auto open_url = [&](const std::string& u8) { std::wstring u = utf8_to_wide(u8); if (is_http_url(u.c_str())) ShellExecuteW(hwnd, L"open", u.c_str(), nullptr, nullptr, SW_SHOWNORMAL); };
        if (id == IDCANCEL) { bool b = false; { std::lock_guard<std::mutex> lk(st->mu); b = st->busy; } if (b) { st->cancel->store(true); return 0; } st->done = true; DestroyWindow(hwnd); return 0; }
        if (id == kIdUpdIgnore) { st->action = UpdateDialogAction::IgnoreVersion; st->done = true; DestroyWindow(hwnd); return 0; }
        if (id == kIdUpdRelease) { open_url(st->info.release_url); return 0; }
        if (id == kIdUpdAction) {
          if (st->info.can_in_place_exe_update()) start_in_place_update_worker(hwnd, st);
          else { open_url(!st->info.download_url.empty() ? st->info.download_url : st->info.release_url); st->done = true; DestroyWindow(hwnd); }
          return 0;
        }
      } break;
    case WM_CLOSE: if (st) { st->cancel->store(true); st->done = true; } DestroyWindow(hwnd); return 0;
    case WM_DESTROY: if (st) { st->alive.store(false); st->cancel->store(true); for (HFONT& f : st->fonts) if (f) { DeleteObject(f); f = nullptr; } } return 0;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

}  // namespace

UpdateDialogAction show_update_dialog(HWND owner, const UpdateInfo& info) {
  static bool reg = false;
  const wchar_t* cls = L"MuzikoUpdateDlg"; HINSTANCE hi = GetModuleHandleW(nullptr);
  if (!reg) { WNDCLASSEXW wc{}; wc.cbSize = sizeof(wc); wc.lpfnWndProc = update_dialog_proc; wc.hInstance = hi; wc.hCursor = LoadCursorW(nullptr, IDC_ARROW); wc.lpszClassName = cls; RegisterClassExW(&wc); reg = true; }
  auto st = std::make_shared<UpdateDialogState>(); st->info = info; st->dpi = owner ? GetDpiForWindow(owner) : 96;
  int w = scale_px(540, st->dpi), h = scale_px(440, st->dpi); POINT p = center_dialog_pos(owner, w, h);
  if (owner) EnableWindow(owner, FALSE);
  HWND dlg = CreateWindowExW(WS_EX_DLGMODALFRAME, cls, tr(L"软件更新 · 众乐乐", L"Software Update · Muziko"), WS_POPUP | WS_CAPTION | WS_SYSMENU, p.x, p.y, w, h, owner, nullptr, hi, &st);
  if (!dlg) { if (owner) EnableWindow(owner, TRUE); return UpdateDialogAction::Close; }
  ShowWindow(dlg, SW_SHOW); UpdateWindow(dlg);
  MSG m{}; BOOL gm = 1;
  while (!st->done && IsWindow(dlg) && (gm = GetMessageW(&m, nullptr, 0, 0)) > 0) {
    if (m.message == WM_KEYDOWN && m.wParam == VK_ESCAPE) { SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0); continue; }
    if (!IsDialogMessageW(dlg, &m)) { TranslateMessage(&m); DispatchMessageW(&m); }
  }
  st->alive.store(false); if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(m.wParam));
  if (owner) { EnableWindow(owner, TRUE); SetForegroundWindow(owner); }
  return st->action;
}

}  // namespace muziko::dialogs
