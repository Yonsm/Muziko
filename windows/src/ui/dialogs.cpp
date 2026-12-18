#include "ui/dialogs.hpp"
#include "core/muziko_bridge.hpp"
#include "core/muziko_client.hpp"

#include <bcrypt.h>
#include <commctrl.h>
#include <d2d1.h>
#include <dwrite.h>
#include <dwmapi.h>
#include <richedit.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <uxtheme.h>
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
#include <functional>
#include <future>
#include <initializer_list>
#include <memory>
#include <mutex>
#include <sstream>
#include <thread>
#include <utility>
#include <vector>

#ifndef APP_VERSION
#define APP_VERSION "dev"
#endif

namespace muziko::dialogs {
namespace {

// ============================================================================
// 全局弹窗主题色板、GDI 自绘与统一模态窗口骨架
// ============================================================================

std::mutex& dialog_theme_mutex() { static std::mutex mu; return mu; }
ThemePalette& dialog_theme_storage() { static ThemePalette pal; return pal; }
bool& dialog_theme_initialized() { static bool init = false; return init; }

inline BYTE clamp_byte(float v) { return static_cast<BYTE>(std::clamp(static_cast<int>(std::lround(std::clamp(v, 0.0f, 1.0f) * 255.0f)), 0, 255)); }
inline COLORREF to_colorref(const D2D1_COLOR_F& c) { return RGB(clamp_byte(c.r), clamp_byte(c.g), clamp_byte(c.b)); }
inline COLORREF blend_colorref(const D2D1_COLOR_F& fg, const D2D1_COLOR_F& bg) {
  float a = std::clamp(fg.a, 0.0f, 1.0f), ia = 1.0f - a;
  return RGB(clamp_byte(fg.r * a + bg.r * ia), clamp_byte(fg.g * a + bg.g * ia), clamp_byte(fg.b * a + bg.b * ia));
}
inline COLORREF mix_colorref(COLORREF a, COLORREF b, float t) {
  t = std::clamp(t, 0.0f, 1.0f); float it = 1.0f - t;
  auto ch = [&](int av, int bv) { return std::clamp(static_cast<int>(std::lround(av * it + bv * t)), 0, 255); };
  return RGB(ch(GetRValue(a), GetRValue(b)), ch(GetGValue(a), GetGValue(b)), ch(GetBValue(a), GetBValue(b)));
}

struct DialogThemeGdi {
  bool is_dark = false;
  COLORREF bg = RGB(245, 245, 247), surface = RGB(255, 255, 255), card = RGB(255, 255, 255);
  COLORREF hover = RGB(242, 243, 247), border = RGB(226, 226, 230), seg_track = RGB(232, 232, 236), text = RGB(29, 29, 31), text_sec = RGB(92, 95, 106);
  COLORREF accent = RGB(250, 35, 59), accent_soft = RGB(252, 232, 236), danger = RGB(220, 38, 38), danger_soft = RGB(252, 232, 232), on_accent = RGB(255, 255, 255);
  HBRUSH br_bg = nullptr, br_surface = nullptr, br_card = nullptr, br_hover = nullptr, br_accent = nullptr, br_accent_soft = nullptr, br_border = nullptr;

  DialogThemeGdi() = default;
  ~DialogThemeGdi() { release(); }
  DialogThemeGdi(const DialogThemeGdi&) = delete;
  DialogThemeGdi& operator=(const DialogThemeGdi&) = delete;

  void release() {
    for (HBRUSH* b : {&br_bg, &br_surface, &br_card, &br_hover, &br_accent, &br_accent_soft, &br_border})
      if (*b) { DeleteObject(*b); *b = nullptr; }
  }
  void rebuild(const ThemePalette& pal) {
    release();
    is_dark = pal.is_dark;
    bg = to_colorref(pal.bg); surface = blend_colorref(pal.surface, pal.bg); card = blend_colorref(pal.card, pal.bg);
    hover = blend_colorref(pal.surface_hover, pal.bg); border = blend_colorref(pal.border, pal.card);
    { D2D1_COLOR_F st_c = pal.border; st_c.a *= is_dark ? 0.65f : 0.55f; seg_track = blend_colorref(st_c, pal.bg); }
    text = to_colorref(pal.text_primary); text_sec = to_colorref(pal.text_secondary);
    accent = to_colorref(pal.accent); accent_soft = blend_colorref(pal.accent_soft, pal.card);
    danger = to_colorref(pal.danger); danger_soft = mix_colorref(card, danger, is_dark ? 0.18f : 0.10f); on_accent = RGB(255, 255, 255);
    br_bg = CreateSolidBrush(bg); br_surface = CreateSolidBrush(surface); br_card = CreateSolidBrush(card);
    br_hover = CreateSolidBrush(hover); br_accent = CreateSolidBrush(accent); br_accent_soft = CreateSolidBrush(accent_soft); br_border = CreateSolidBrush(border);
  }
};

void apply_dark_titlebar(HWND hwnd, const DialogThemeGdi& tg) {
  if (!hwnd) return;
  BOOL dark = tg.is_dark ? TRUE : FALSE;
  if (FAILED(DwmSetWindowAttribute(hwnd, 20, &dark, sizeof(dark)))) DwmSetWindowAttribute(hwnd, 19, &dark, sizeof(dark));
  DWORD round_pref = 2;  // DWMWCP_ROUND
  DwmSetWindowAttribute(hwnd, 33, &round_pref, sizeof(round_pref));
  COLORREF cap_col = tg.bg;
  COLORREF txt_col = tg.text;
  DwmSetWindowAttribute(hwnd, 35 /* DWMWA_CAPTION_COLOR */, &cap_col, sizeof(cap_col));
  DwmSetWindowAttribute(hwnd, 36 /* DWMWA_TEXT_COLOR */, &txt_col, sizeof(txt_col));
  SetWindowTheme(hwnd, tg.is_dark ? L"DarkMode_Explorer" : L"Explorer", nullptr);
}
int scale_px(int dip, UINT dpi) { return MulDiv(dip, static_cast<int>(dpi ? dpi : 96), 96); }
HFONT make_ui_font(int dip_size, UINT dpi, int weight = FW_NORMAL, bool underline = false, const wchar_t* face = L"Microsoft YaHei UI") {
  return CreateFontW(-scale_px(dip_size, dpi), 0, 0, 0, weight, FALSE, underline ? TRUE : FALSE, FALSE,
                     DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_SWISS, face);
}

struct FontBank {
  std::vector<HFONT> list;
  HFONT add(int dip, UINT dpi, int weight = FW_NORMAL, bool underline = false, const wchar_t* face = L"Microsoft YaHei UI") {
    HFONT f = make_ui_font(dip, dpi, weight, underline, face);
    if (f) list.push_back(f);
    return f;
  }
  void release() { for (HFONT f : list) if (f) DeleteObject(f); list.clear(); }
  ~FontBank() { release(); }
};

enum class BtnStyle { Primary, Secondary, Danger, Pill, Proxy, Link, Subtle };
enum class BtnIcon { None, Sliders, QrCode, User, Trash, Switch, Folder, Refresh, Copy, Safari };
constexpr int kBtnPadHDip = 8, kBtnIconDip = 12, kBtnIconGapDip = 5;

inline D2D1_COLOR_F col_to_d2d(COLORREF c, float a = 1.0f) {
  return D2D1::ColorF(GetRValue(c) / 255.0f, GetGValue(c) / 255.0f, GetBValue(c) / 255.0f, a);
}

struct DialogD2D {
  Microsoft::WRL::ComPtr<ID2D1Factory> factory;
  Microsoft::WRL::ComPtr<ID2D1DCRenderTarget> rt;
  Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> brush;
  Microsoft::WRL::ComPtr<ID2D1StrokeStyle> round_stroke;
  Microsoft::WRL::ComPtr<ID2D1StrokeStyle> dash_stroke;

  static DialogD2D& get() { static DialogD2D inst; return inst; }

  bool ensure() {
    if (rt && brush) return true;
    if (!factory) {
      if (FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, factory.GetAddressOf()))) return false;
    }
    if (!rt) {
      D2D1_RENDER_TARGET_PROPERTIES props = D2D1::RenderTargetProperties(
          D2D1_RENDER_TARGET_TYPE_DEFAULT,
          D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_IGNORE),
          96.0f, 96.0f, D2D1_RENDER_TARGET_USAGE_NONE, D2D1_FEATURE_LEVEL_DEFAULT);
      if (FAILED(factory->CreateDCRenderTarget(&props, rt.GetAddressOf()))) return false;
      rt->SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
    }
    if (!brush) {
      if (FAILED(rt->CreateSolidColorBrush(D2D1::ColorF(0, 0, 0, 1), brush.GetAddressOf()))) return false;
    }
    if (!round_stroke) {
      D2D1_STROKE_STYLE_PROPERTIES sp = D2D1::StrokeStyleProperties(
          D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_LINE_JOIN_ROUND);
      factory->CreateStrokeStyle(sp, nullptr, 0, round_stroke.GetAddressOf());
    }
    if (!dash_stroke) {
      D2D1_STROKE_STYLE_PROPERTIES sp = D2D1::StrokeStyleProperties(
          D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_LINE_JOIN_ROUND,
          10.0f, D2D1_DASH_STYLE_CUSTOM, 0.0f);
      float dashes[2] = {4.0f, 4.0f};
      factory->CreateStrokeStyle(sp, dashes, 2, dash_stroke.GetAddressOf());
    }
    return true;
  }

  template <typename Fn>
  bool run(HDC hdc, const RECT& rc, Fn&& fn) {
    if (!hdc || rc.right <= rc.left || rc.bottom <= rc.top || !ensure()) return false;
    if (FAILED(rt->BindDC(hdc, &rc))) return false;
    rt->BeginDraw();
    fn(rt.Get(), brush.Get(), static_cast<float>(rc.right - rc.left), static_cast<float>(rc.bottom - rc.top));
    HRESULT hr = rt->EndDraw();
    if (hr == D2DERR_RECREATE_TARGET) { rt.Reset(); brush.Reset(); }
    return SUCCEEDED(hr);
  }
};

void draw_round_box(HDC hdc, const RECT& rc, int radius, COLORREF fill, COLORREF stroke, int stroke_w = 1, bool dashed = false, float fill_alpha = 1.0f) {
  bool ok = DialogD2D::get().run(hdc, rc, [&](ID2D1DCRenderTarget* rt, ID2D1SolidColorBrush* br, float w, float h) {
    float sw = stroke_w > 0 ? static_cast<float>(stroke_w) : 0.0f;
    float inset = sw * 0.5f;
    float rad = std::min<float>(static_cast<float>(radius), std::min<float>(w, h) * 0.5f);
    D2D1_ROUNDED_RECT rr = D2D1::RoundedRect(D2D1::RectF(inset, inset, w - inset, h - inset), rad, rad);
    if (fill_alpha > 0.0f) {
      br->SetColor(col_to_d2d(fill, fill_alpha));
      rt->FillRoundedRectangle(rr, br);
    }
    if (sw > 0.0f) {
      br->SetColor(col_to_d2d(stroke, 1.0f));
      rt->DrawRoundedRectangle(rr, br, sw, dashed ? DialogD2D::get().dash_stroke.Get() : nullptr);
    }
  });
  if (!ok) {
    HBRUSH br = CreateSolidBrush(fill);
    HPEN pen = stroke_w > 0 ? CreatePen(PS_SOLID, stroke_w, stroke) : static_cast<HPEN>(GetStockObject(NULL_PEN));
    HGDIOBJ ob = SelectObject(hdc, br), op = SelectObject(hdc, pen);
    RoundRect(hdc, rc.left, rc.top, rc.right, rc.bottom, radius * 2, radius * 2);
    SelectObject(hdc, ob); SelectObject(hdc, op); DeleteObject(br);
    if (stroke_w > 0) DeleteObject(pen);
  }
}

void draw_focus_ring(HDC hdc, const RECT& rc, int radius, COLORREF accent, UINT dpi) {
  RECT frc = rc; InflateRect(&frc, -scale_px(1, dpi), -scale_px(1, dpi));
  draw_round_box(hdc, frc, std::max(1, radius - 1), accent, accent, 1, false, 0.0f);
}

constexpr wchar_t kPropBtnOrigProc[] = L"MuzikoBtnOrigProc";
constexpr wchar_t kPropBtnHover[] = L"MuzikoBtnHover";

bool is_btn_hovered(HWND btn) { return btn && GetPropW(btn, kPropBtnHover) != nullptr; }

LRESULT CALLBACK themed_btn_subclass_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto orig = reinterpret_cast<WNDPROC>(GetPropW(hwnd, kPropBtnOrigProc));
  if (!orig) return DefWindowProcW(hwnd, msg, wp, lp);
  switch (msg) {
    case WM_MOUSEMOVE:
      if (!is_btn_hovered(hwnd)) {
        SetPropW(hwnd, kPropBtnHover, reinterpret_cast<HANDLE>(1));
        TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd, 0};
        TrackMouseEvent(&tme);
        InvalidateRect(hwnd, nullptr, FALSE);
      }
      break;
    case WM_MOUSELEAVE:
      if (is_btn_hovered(hwnd)) {
        RemovePropW(hwnd, kPropBtnHover);
        InvalidateRect(hwnd, nullptr, FALSE);
      }
      break;
    case WM_SETCURSOR:
      if (IsWindowEnabled(hwnd)) { SetCursor(LoadCursorW(nullptr, IDC_HAND)); return TRUE; }
      break;
    case WM_ERASEBKGND:
      return 1;
    case WM_NCDESTROY:
      RemovePropW(hwnd, kPropBtnHover);
      RemovePropW(hwnd, kPropBtnOrigProc);
      break;
    default: break;
  }
  return CallWindowProcW(orig, hwnd, msg, wp, lp);
}

void attach_btn_hover(HWND btn) {
  if (!btn || GetPropW(btn, kPropBtnOrigProc)) return;
  auto orig = reinterpret_cast<WNDPROC>(SetWindowLongPtrW(btn, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(themed_btn_subclass_proc)));
  if (orig) SetPropW(btn, kPropBtnOrigProc, reinterpret_cast<HANDLE>(orig));
}

struct BtnFrame { COLORREF fill, fg; int radius; bool focused, disabled, hovered; };

BtnFrame draw_themed_button_frame(HDC hdc, const RECT& rc, const DialogThemeGdi& tg, BtnStyle style, UINT dpi, UINT state, bool active = false, bool on_card = false, bool hovered = false) {
  bool pressed = (state & ODS_SELECTED) != 0, disabled = (state & ODS_DISABLED) != 0;
  bool focused = ((state & ODS_FOCUS) != 0) && ((state & ODS_NOFOCUSRECT) == 0);
  if (disabled) hovered = false;
  COLORREF host = on_card ? tg.card : tg.bg;
  COLORREF base_fill = on_card ? tg.bg : tg.card;
  COLORREF hover_fill = tg.hover;
  COLORREF hover_stroke = mix_colorref(tg.border, tg.text_sec, 0.30f);
  COLORREF fill = base_fill, stroke = tg.border, fg = tg.text;
  FillRect(hdc, &rc, on_card ? tg.br_card : tg.br_bg);
  int radius = std::max<int>(scale_px(6, dpi), (rc.bottom - rc.top) / 2), stroke_w = 1;
  switch (style) {
    case BtnStyle::Primary:
      fill = pressed ? mix_colorref(tg.accent, RGB(0, 0, 0), 0.14f)
                     : (hovered ? mix_colorref(tg.accent, RGB(255, 255, 255), 0.14f) : tg.accent);
      stroke = fill; stroke_w = 0; fg = tg.on_accent;
      break;
    case BtnStyle::Secondary:
      fill = pressed ? mix_colorref(hover_fill, tg.text, 0.06f) : (hovered ? hover_fill : base_fill);
      stroke = hovered ? hover_stroke : tg.border;
      break;
    case BtnStyle::Danger:
      fill = pressed ? mix_colorref(tg.danger_soft, tg.danger, 0.16f) : (hovered ? tg.danger_soft : base_fill);
      stroke = hovered ? mix_colorref(tg.border, tg.danger, 0.48f) : tg.border;
      fg = tg.danger;
      break;
    case BtnStyle::Pill:
      if (active) {
        fill = pressed ? mix_colorref(tg.accent, RGB(0, 0, 0), 0.12f)
                       : (hovered ? mix_colorref(tg.accent, RGB(255, 255, 255), 0.12f) : tg.accent);
        stroke = fill; stroke_w = 0; fg = tg.on_accent;
      } else {
        fill = pressed ? mix_colorref(hover_fill, tg.text, 0.06f) : (hovered ? hover_fill : base_fill);
        stroke = hovered ? hover_stroke : tg.border;
        fg = hovered ? tg.text : tg.text_sec;
      }
      break;
    case BtnStyle::Proxy:
      if (active) {
        fill = pressed ? mix_colorref(tg.accent_soft, tg.accent, 0.14f)
                       : (hovered ? mix_colorref(tg.accent_soft, tg.accent, 0.06f) : tg.accent_soft);
        stroke = mix_colorref(tg.border, tg.accent, 0.42f);
        fg = tg.accent;
      } else {
        fill = pressed ? mix_colorref(hover_fill, tg.text, 0.06f) : (hovered ? hover_fill : base_fill);
        stroke = hovered ? hover_stroke : tg.border;
        fg = hovered ? tg.text : tg.text_sec;
      }
      break;
    case BtnStyle::Link:
      fill = pressed ? tg.hover : host; stroke = fill; stroke_w = 0;
      fg = hovered ? mix_colorref(tg.accent, tg.text, 0.15f) : tg.accent;
      break;
    case BtnStyle::Subtle:
      fill = pressed ? mix_colorref(hover_fill, tg.text, 0.06f) : (hovered ? hover_fill : base_fill);
      stroke = hovered ? hover_stroke : tg.border;
      fg = hovered ? tg.text : tg.text_sec;
      break;
  }
  if (disabled) {
    fill = mix_colorref(host, fill, 0.42f);
    stroke = mix_colorref(host, stroke, 0.42f);
    fg = mix_colorref(host, fg, 0.42f);
  }
  if (style != BtnStyle::Link || pressed) draw_round_box(hdc, rc, radius, fill, stroke, stroke_w);
  return {fill, fg, radius, focused, disabled, hovered};
}

void draw_d2d_btn_icon(HDC hdc, const RECT& bound, float cx, float cy, float d, BtnIcon icon, COLORREF fg, UINT dpi) {
  if (icon == BtnIcon::None) return;
  float sw = std::max<float>(1.25f, 1.35f * static_cast<float>(dpi) / 96.0f);
  DialogD2D::get().run(hdc, bound, [&](ID2D1DCRenderTarget* rt, ID2D1SolidColorBrush* br, float, float) {
    br->SetColor(col_to_d2d(fg, 1.0f));
    ID2D1StrokeStyle* st = DialogD2D::get().round_stroke.Get();
    float lx = cx - static_cast<float>(bound.left), ly = cy - static_cast<float>(bound.top);
    auto X = [&](float u) { return lx + (u - 0.5f) * d; };
    auto Y = [&](float v) { return ly + (v - 0.5f) * d; };
    auto seg = [&](float x1, float y1, float x2, float y2) { rt->DrawLine({X(x1), Y(y1)}, {X(x2), Y(y2)}, br, sw, st); };
    auto dot = [&](float ux, float uy, float r_frac) { rt->FillEllipse(D2D1::Ellipse({X(ux), Y(uy)}, d * r_frac, d * r_frac), br); };
    switch (icon) {
      case BtnIcon::Sliders: {
        auto ring = [&](float ux, float uy) { rt->DrawEllipse(D2D1::Ellipse({X(ux), Y(uy)}, d * 0.11f, d * 0.11f), br, sw); };
        seg(0.06f, 0.22f, 0.22f, 0.22f); seg(0.46f, 0.22f, 0.94f, 0.22f); ring(0.34f, 0.22f);
        seg(0.06f, 0.50f, 0.54f, 0.50f); seg(0.78f, 0.50f, 0.94f, 0.50f); ring(0.66f, 0.50f);
        seg(0.06f, 0.78f, 0.30f, 0.78f); seg(0.54f, 0.78f, 0.94f, 0.78f); ring(0.42f, 0.78f);
        break;
      }
      case BtnIcon::QrCode:
        rt->DrawRoundedRectangle(D2D1::RoundedRect({X(0.10f), Y(0.10f), X(0.44f), Y(0.44f)}, 1.2f, 1.2f), br, sw);
        rt->DrawRoundedRectangle(D2D1::RoundedRect({X(0.56f), Y(0.10f), X(0.90f), Y(0.44f)}, 1.2f, 1.2f), br, sw);
        rt->DrawRoundedRectangle(D2D1::RoundedRect({X(0.10f), Y(0.56f), X(0.44f), Y(0.90f)}, 1.2f, 1.2f), br, sw);
        dot(0.65f, 0.65f, 0.08f); dot(0.84f, 0.84f, 0.08f); dot(0.84f, 0.62f, 0.065f);
        break;
      case BtnIcon::User: {
        rt->DrawEllipse(D2D1::Ellipse({X(0.50f), Y(0.29f)}, d * 0.19f, d * 0.19f), br, sw);
        for (int i = 0; i < 8; ++i) {
          float a1 = 3.14159265f * (1.06f + 0.88f * (static_cast<float>(i) / 8.0f));
          float a2 = 3.14159265f * (1.06f + 0.88f * (static_cast<float>(i + 1) / 8.0f));
          rt->DrawLine({X(0.50f + std::cos(a1) * 0.36f), Y(0.90f + std::sin(a1) * 0.28f)},
                       {X(0.50f + std::cos(a2) * 0.36f), Y(0.90f + std::sin(a2) * 0.28f)}, br, sw, st);
        }
        break;
      }
      case BtnIcon::Trash:
        seg(0.14f, 0.24f, 0.86f, 0.24f);
        seg(0.36f, 0.24f, 0.36f, 0.12f); seg(0.36f, 0.12f, 0.64f, 0.12f); seg(0.64f, 0.12f, 0.64f, 0.24f);
        seg(0.22f, 0.24f, 0.28f, 0.88f); seg(0.28f, 0.88f, 0.72f, 0.88f); seg(0.72f, 0.88f, 0.78f, 0.24f);
        seg(0.42f, 0.40f, 0.44f, 0.72f); seg(0.58f, 0.40f, 0.56f, 0.72f);
        break;
      case BtnIcon::Switch:
        seg(0.16f, 0.32f, 0.84f, 0.32f); seg(0.66f, 0.16f, 0.84f, 0.32f); seg(0.84f, 0.32f, 0.66f, 0.48f);
        seg(0.84f, 0.68f, 0.16f, 0.68f); seg(0.34f, 0.52f, 0.16f, 0.68f); seg(0.16f, 0.68f, 0.34f, 0.84f);
        break;
      case BtnIcon::Folder:
        seg(0.10f, 0.22f, 0.42f, 0.22f); seg(0.42f, 0.22f, 0.52f, 0.34f); seg(0.52f, 0.34f, 0.90f, 0.34f);
        seg(0.90f, 0.34f, 0.90f, 0.82f); seg(0.90f, 0.82f, 0.10f, 0.82f); seg(0.10f, 0.82f, 0.10f, 0.22f);
        break;
      case BtnIcon::Refresh: {
        constexpr float kDeg = 3.14159265f / 180.0f;
        float r = std::max<float>(3.5f, d * 0.42f);
        for (int i = 0; i < 16; ++i) {
          float a1 = (25.0f + 290.0f * (static_cast<float>(i) / 16.0f)) * kDeg;
          float a2 = (25.0f + 290.0f * (static_cast<float>(i + 1) / 16.0f)) * kDeg;
          rt->DrawLine({lx + std::cos(a1) * r, ly + std::sin(a1) * r}, {lx + std::cos(a2) * r, ly + std::sin(a2) * r}, br, sw, st);
        }
        float ex = lx + std::cos(315.0f * kDeg) * r, ey = ly + std::sin(315.0f * kDeg) * r, alen = std::max<float>(2.4f, r * 0.62f);
        rt->DrawLine({ex + std::cos(190.0f * kDeg) * alen, ey + std::sin(190.0f * kDeg) * alen}, {ex, ey}, br, sw, st);
        rt->DrawLine({ex, ey}, {ex + std::cos(260.0f * kDeg) * alen, ey + std::sin(260.0f * kDeg) * alen}, br, sw, st);
        break;
      }
      case BtnIcon::Copy:
        rt->DrawRoundedRectangle(D2D1::RoundedRect({X(0.32f), Y(0.12f), X(0.88f), Y(0.68f)}, 2.0f, 2.0f), br, sw);
        seg(0.32f, 0.32f, 0.14f, 0.32f); seg(0.14f, 0.32f, 0.14f, 0.88f); seg(0.14f, 0.88f, 0.68f, 0.88f); seg(0.68f, 0.88f, 0.68f, 0.68f);
        break;
      case BtnIcon::Safari: {
        float r = d * 0.44f;
        rt->DrawEllipse(D2D1::Ellipse({lx, ly}, r, r), br, sw);
        seg(0.72f, 0.28f, 0.57f, 0.57f);
        seg(0.57f, 0.57f, 0.28f, 0.72f);
        seg(0.28f, 0.72f, 0.43f, 0.43f);
        seg(0.43f, 0.43f, 0.72f, 0.28f);
        break;
      }
      default: break;
    }
  });
}

struct MemDcGuard {
  HDC dst = nullptr, mem = nullptr;
  HBITMAP bmp = nullptr;
  HGDIOBJ old_bmp = nullptr;
  RECT dst_rc{};
  int w = 0, h = 0;
  MemDcGuard(HDC d, const RECT& rc) : dst(d), dst_rc(rc), w(rc.right - rc.left), h(rc.bottom - rc.top) {
    if (dst && w > 0 && h > 0) {
      mem = CreateCompatibleDC(dst);
      bmp = mem ? CreateCompatibleBitmap(dst, w, h) : nullptr;
      if (mem && bmp) old_bmp = SelectObject(mem, bmp);
    }
  }
  bool valid() const { return dst && w > 0 && h > 0; }
  HDC dc() const { return (mem && bmp) ? mem : dst; }
  RECT rc() const { return (mem && bmp) ? RECT{0, 0, w, h} : dst_rc; }
  ~MemDcGuard() {
    if (mem && bmp) {
      BitBlt(dst, dst_rc.left, dst_rc.top, w, h, mem, 0, 0, SRCCOPY);
      SelectObject(mem, old_bmp);
      DeleteObject(bmp);
      DeleteDC(mem);
    } else if (mem) {
      DeleteDC(mem);
    }
  }
  MemDcGuard(const MemDcGuard&) = delete;
  MemDcGuard& operator=(const MemDcGuard&) = delete;
};

void draw_themed_button(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg, BtnStyle style, UINT dpi,
                        bool active = false, bool on_card = false, BtnIcon icon = BtnIcon::None) {
  if (!dis || !dis->hDC) return;
  MemDcGuard buf(dis->hDC, dis->rcItem);
  if (!buf.valid()) return;
  HDC hdc = buf.dc(); RECT lrc = buf.rc();
  bool hov = is_btn_hovered(dis->hwndItem);
  BtnFrame bf = draw_themed_button_frame(hdc, lrc, tg, style, dpi, dis->itemState, active, on_card, hov);
  wchar_t text_buf[256]{}; int len = GetWindowTextW(dis->hwndItem, text_buf, 256);
  HFONT f = reinterpret_cast<HFONT>(SendMessageW(dis->hwndItem, WM_GETFONT, 0, 0));
  HGDIOBJ old_f = f ? SelectObject(hdc, f) : nullptr;
  SetBkMode(hdc, TRANSPARENT); SetTextColor(hdc, bf.fg);
  if (bool is_proxy = (style == BtnStyle::Proxy); is_proxy || (icon != BtnIcon::None && style != BtnStyle::Link)) {
    SIZE ts{}; if (len > 0) GetTextExtentPoint32W(hdc, text_buf, len, &ts);
    int pad_h = scale_px(kBtnPadHDip, dpi);
    int lead_w = is_proxy ? std::max<int>(5, scale_px(6, dpi)) : scale_px(kBtnIconDip, dpi);
    int gap = scale_px(is_proxy ? 6 : kBtnIconGapDip, dpi);
    int start_x = lrc.left + std::max<int>(pad_h, (lrc.right - lrc.left - (lead_w + (len > 0 ? gap + ts.cx : 0))) / 2);
    if (is_proxy) {
      COLORREF dcol = active ? tg.accent : mix_colorref(bf.fill, tg.text_sec, 0.55f);
      DialogD2D::get().run(hdc, lrc, [&](ID2D1DCRenderTarget* rt, ID2D1SolidColorBrush* br, float, float) {
        br->SetColor(col_to_d2d(dcol, 1.0f));
        float r = lead_w * 0.5f;
        rt->FillEllipse(D2D1::Ellipse({static_cast<float>(start_x - lrc.left) + r, (lrc.bottom - lrc.top) * 0.5f}, r, r), br);
      });
    } else {
      draw_d2d_btn_icon(hdc, lrc, static_cast<float>(start_x) + lead_w * 0.5f, (lrc.top + lrc.bottom) * 0.5f, static_cast<float>(lead_w), icon, bf.fg, dpi);
    }
    if (len > 0) {
      RECT trc{start_x + lead_w + gap, lrc.top, lrc.right - pad_h, lrc.bottom};
      DrawTextW(hdc, text_buf, len, &trc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
    }
  } else {
    RECT trc = lrc;
    if (style != BtnStyle::Link) InflateRect(&trc, -scale_px(kBtnPadHDip, dpi), 0);
    UINT align = (style == BtnStyle::Link) ? ((GetWindowLongPtrW(dis->hwndItem, GWL_STYLE) & BS_RIGHT) ? DT_RIGHT : DT_LEFT) : DT_CENTER;
    DrawTextW(hdc, text_buf, -1, &trc, align | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
  }
  if (old_f) SelectObject(hdc, old_f);
  if (bf.focused && !bf.disabled && style != BtnStyle::Link) draw_focus_ring(hdc, lrc, bf.radius, tg.accent, dpi);
}

void draw_themed_button_spinner(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg, UINT dpi, int frame, bool on_card = false) {
  if (!dis || !dis->hDC) return;
  MemDcGuard buf(dis->hDC, dis->rcItem);
  if (!buf.valid()) return;
  HDC hdc = buf.dc(); RECT lrc = buf.rc();
  BtnFrame bf = draw_themed_button_frame(hdc, lrc, tg, BtnStyle::Secondary, dpi, 0, false, on_card, false);
  DialogD2D::get().run(hdc, lrc, [&](ID2D1DCRenderTarget* rt, ID2D1SolidColorBrush* br, float fw, float fh) {
    float cx = fw * 0.5f, cy = fh * 0.5f;
    float r_out = std::max<float>(4.5f, scale_px(kBtnIconDip, dpi) * 0.48f), r_in = r_out * 0.52f;
    float sw = std::max<float>(1.4f, 1.5f * static_cast<float>(dpi) / 96.0f);
    int head = ((frame % 8) + 8) % 8;
    constexpr float kStep = 6.2831853f / 8.0f;
    for (int i = 0; i < 8; ++i) {
      float alpha = 1.0f - (static_cast<float>((head - i + 8) % 8) / 8.0f) * 0.78f;
      br->SetColor(col_to_d2d(tg.accent, alpha));
      float ang = static_cast<float>(i) * kStep, cs = std::cos(ang), sn = std::sin(ang);
      rt->DrawLine({cx + cs * r_in, cy + sn * r_in}, {cx + cs * r_out, cy + sn * r_out}, br, sw, DialogD2D::get().round_stroke.Get());
    }
  });
  (void)bf;
}

void draw_theme_swatch(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg, COLORREF c1, COLORREF c2, bool active, UINT dpi, bool on_card = true) {
  if (!dis || !dis->hDC) return;
  MemDcGuard buf(dis->hDC, dis->rcItem);
  if (!buf.valid()) return;
  HDC hdc = buf.dc(); RECT lrc = buf.rc();
  bool disabled = (dis->itemState & ODS_DISABLED) != 0;
  bool hov = !disabled && is_btn_hovered(dis->hwndItem);
  FillRect(hdc, &lrc, on_card ? tg.br_card : tg.br_bg);
  DialogD2D::get().run(hdc, lrc, [&](ID2D1DCRenderTarget* rt, ID2D1SolidColorBrush* br, float fw, float fh) {
    float cx = fw * 0.5f, cy = fh * 0.5f;
    float r = std::max<float>(4.0f, std::min<float>(fw, fh) * 0.5f - static_cast<float>(scale_px(4, dpi)));
    if ((active || hov) && !disabled) {
      br->SetColor(col_to_d2d(active ? tg.accent : tg.text_sec, active ? 1.0f : 0.45f));
      rt->DrawEllipse(D2D1::Ellipse({cx, cy}, r + static_cast<float>(scale_px(2, dpi)), r + static_cast<float>(scale_px(2, dpi))), br,
                      std::max<float>(1.6f, static_cast<float>(scale_px(2, dpi))));
    }
    COLORREF fc1 = disabled ? mix_colorref(tg.card, c1, 0.32f) : c1;
    COLORREF fc2 = disabled ? mix_colorref(tg.card, c2, 0.32f) : c2;
    br->SetColor(col_to_d2d(fc1, 1.0f));
    rt->FillEllipse(D2D1::Ellipse({cx, cy}, r, r), br);
    if (fc1 != fc2) {
      Microsoft::WRL::ComPtr<ID2D1PathGeometry> clip_geo;
      if (SUCCEEDED(DialogD2D::get().factory->CreatePathGeometry(clip_geo.GetAddressOf()))) {
        Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
        if (SUCCEEDED(clip_geo->Open(sink.GetAddressOf()))) {
          sink->BeginFigure({cx + r + 2.0f, cy - r - 2.0f}, D2D1_FIGURE_BEGIN_FILLED);
          sink->AddLine({cx + r + 2.0f, cy + r + 2.0f});
          sink->AddLine({cx - r - 2.0f, cy + r + 2.0f});
          sink->EndFigure(D2D1_FIGURE_END_CLOSED);
          sink->Close();
          rt->PushLayer(D2D1::LayerParameters(D2D1::InfiniteRect(), clip_geo.Get()), nullptr);
          br->SetColor(col_to_d2d(fc2, 1.0f));
          rt->FillEllipse(D2D1::Ellipse({cx, cy}, r, r), br);
          rt->PopLayer();
        }
      }
    }
    br->SetColor(col_to_d2d((active && !disabled) ? tg.card : tg.border, 1.0f));
    rt->DrawEllipse(D2D1::Ellipse({cx, cy}, r, r), br, 1.0f);
  });
}

void copy_utf8_to_clipboard(HWND owner, const std::string& utf8) {
  if (utf8.empty() || !OpenClipboard(owner)) return;
  EmptyClipboard();
  std::wstring w = utf8_to_wide(utf8);
  size_t bytes = (w.size() + 1) * sizeof(wchar_t);
  if (HGLOBAL hmem = GlobalAlloc(GMEM_MOVEABLE, bytes)) {
    if (void* ptr = GlobalLock(hmem)) { std::memcpy(ptr, w.c_str(), bytes); GlobalUnlock(hmem); SetClipboardData(CF_UNICODETEXT, hmem); }
    else GlobalFree(hmem);
  }
  CloseClipboard();
}

RECT monitor_work_rect(HWND hwnd) {
  MONITORINFO mi{sizeof(mi), {}, {}, 0};
  if (HMONITOR m = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST); m && GetMonitorInfoW(m, &mi)) return mi.rcWork;
  return {0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};
}

POINT center_dialog_pos(HWND owner, int w, int h) {
  RECT rc{}, work = monitor_work_rect(owner);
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
  std::string out; out.reserve(s.size());
  for (size_t i = 0; i < s.size(); ++i) if (!(s[i] == '\r' && i + 1 < s.size() && s[i + 1] == '\n')) out.push_back(s[i]);
  return out;
}

std::string to_crlf(const std::string& s) {
  std::string out; out.reserve(s.size() + s.size() / 16);
  for (size_t i = 0; i < s.size(); ++i) { if (s[i] == '\n' && (i == 0 || s[i - 1] != '\r')) out.push_back('\r'); out.push_back(s[i]); }
  return out;
}

bool is_http_url(const wchar_t* u) { return u && (_wcsnicmp(u, L"http://", 7) == 0 || _wcsnicmp(u, L"https://", 8) == 0); }
void open_http_url(HWND hwnd, const std::wstring& u) { if (is_http_url(u.c_str())) ShellExecuteW(hwnd, L"open", u.c_str(), nullptr, nullptr, SW_SHOWNORMAL); }
void open_http_url_u8(HWND hwnd, const std::string& u8) { open_http_url(hwnd, utf8_to_wide(u8)); }
bool has_non_space(const std::wstring& s) { return std::any_of(s.begin(), s.end(), [](wchar_t c) { return !iswspace(c); }); }
void set_text_redraw(HWND h, const wchar_t* s, BOOL erase = FALSE) { if (h) { SetWindowTextW(h, s); InvalidateRect(h, nullptr, erase); } }

struct DialogBase {
  static constexpr UINT_PTR kTimerSbHold = 780;
  static constexpr UINT_PTR kTimerSbFade = 781;
  bool done = false;
  UINT dpi = 96;
  std::atomic<bool> alive{true};
  DialogThemeGdi tg;
  FontBank fonts;
  bool sb_tracking = false;
  // Auto-hiding macOS-style overlay scrollbar state
  int sb_content_h = 0, sb_view_h = 0, sb_pos = 0, sb_top = 0;
  float sb_alpha = 0.0f;
  bool sb_hover = false, sb_dragging = false;
  int sb_drag_start_y = 0, sb_drag_start_pos = 0;
  std::function<void(HWND, int)> sb_on_scroll;
  std::vector<HWND> card_statics, muted_statics;
  virtual ~DialogBase() = default;
  virtual bool is_danger_static(HWND) const { return false; }
  virtual bool custom_static_color(HWND, HDC, LRESULT&) const { return false; }
  virtual bool can_close() { return true; }
  virtual void on_destroy(HWND) {}

  int S(int dip) const { return scale_px(dip, dpi); }
  void init_theme(HWND hwnd) {
    if (!dpi) dpi = GetDpiForWindow(hwnd);
    if (!dpi) dpi = 96;
    tg.rebuild(current_dialog_theme());
    apply_dark_titlebar(hwnd, tg);
  }
  int sb_bottom(HWND hwnd) const {
    RECT cli{}; GetClientRect(hwnd, &cli);
    return sb_view_h > 0 ? std::min<int>(cli.bottom, sb_top + sb_view_h) : cli.bottom;
  }
  void invalidate_sb(HWND hwnd) const {
    if (!hwnd) return;
    RECT cli{}; GetClientRect(hwnd, &cli);
    RECT src{std::max<int>(0, cli.right - S(16)), sb_top, cli.right, sb_bottom(hwnd)};
    InvalidateRect(hwnd, &src, FALSE);
  }
  void update_overlay_sb(HWND hwnd, int content_h, int view_h, int pos, int top, bool reveal = true) {
    sb_content_h = content_h;
    sb_view_h = view_h;
    sb_pos = pos;
    sb_top = top;
    if (content_h <= view_h) {
      sb_alpha = 0.0f;
      if (hwnd) { KillTimer(hwnd, kTimerSbHold); KillTimer(hwnd, kTimerSbFade); }
      return;
    }
    if (reveal && hwnd) {
      sb_alpha = 1.0f;
      KillTimer(hwnd, kTimerSbFade);
      SetTimer(hwnd, kTimerSbHold, 900, nullptr);
      invalidate_sb(hwnd);
    }
  }
  RECT sb_thumb_rect(HWND hwnd) const {
    if (!hwnd || sb_content_h <= sb_view_h || sb_view_h <= 0) return {0, 0, 0, 0};
    RECT cli{}; GetClientRect(hwnd, &cli);
    int track_top = sb_top + S(6);
    int track_bot = std::max<int>(track_top + S(24), sb_bottom(hwnd) - S(6));
    int track_h = track_bot - track_top;
    int max_s = std::max<int>(1, sb_content_h - sb_view_h);
    int thumb_h = std::max<int>(S(28), (track_h * sb_view_h) / sb_content_h);
    int travel = std::max<int>(0, track_h - thumb_h);
    int ty = track_top + (travel * std::clamp(sb_pos, 0, max_s)) / max_s;
    int tw = (sb_hover || sb_dragging) ? S(6) : S(4);
    int rx = cli.right - S(4);
    return {rx - tw, ty, rx, ty + thumb_h};
  }
  RECT sb_hit_rect(HWND hwnd) const {
    if (!hwnd || sb_content_h <= sb_view_h || sb_view_h <= 0) return {0, 0, 0, 0};
    RECT cli{}; GetClientRect(hwnd, &cli);
    return {std::max<int>(0, cli.right - S(16)), sb_top, cli.right, sb_bottom(hwnd)};
  }
  void paint_overlay_scrollbar(HDC hdc, HWND hwnd) const {
    if (sb_alpha <= 0.01f || sb_content_h <= sb_view_h) return;
    RECT tr = sb_thumb_rect(hwnd);
    if (tr.right <= tr.left || tr.bottom <= tr.top) return;
    float a = std::clamp(sb_alpha, 0.0f, 1.0f) * ((sb_hover || sb_dragging) ? 0.52f : 0.32f);
    DialogD2D::get().run(hdc, tr, [&](ID2D1DCRenderTarget* rt, ID2D1SolidColorBrush* br, float w, float h) {
      float rad = w * 0.5f;
      br->SetColor(col_to_d2d(tg.text_sec, a));
      rt->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(0.0f, 0.0f, w, h), rad, rad), br);
    });
  }
  void close_now(HWND hwnd) { done = true; DestroyWindow(hwnd); }
};

struct BufferedPaint {
  HWND hwnd = nullptr;
  const DialogBase& base;
  PAINTSTRUCT ps{};
  RECT cli{};
  HDC mem = nullptr;
  HBITMAP bmp = nullptr;
  HGDIOBJ old_bmp = nullptr;
  bool finished = false;
  BufferedPaint(HWND h, const DialogBase& b) : hwnd(h), base(b) {
    BeginPaint(hwnd, &ps);
    GetClientRect(hwnd, &cli);
    int w = std::max<int>(1, cli.right - cli.left);
    int ch = std::max<int>(1, cli.bottom - cli.top);
    mem = CreateCompatibleDC(ps.hdc);
    bmp = mem ? CreateCompatibleBitmap(ps.hdc, w, ch) : nullptr;
    if (mem && bmp) old_bmp = SelectObject(mem, bmp);
    if (base.tg.br_bg) FillRect(dc(), &cli, base.tg.br_bg);
  }
  HDC dc() const { return (mem && bmp) ? mem : ps.hdc; }
  void finish() {
    if (finished) return;
    finished = true;
    base.paint_overlay_scrollbar(dc(), hwnd);
    if (mem && bmp) {
      BitBlt(ps.hdc, 0, 0, cli.right - cli.left, cli.bottom - cli.top, mem, 0, 0, SRCCOPY);
      SelectObject(mem, old_bmp);
      DeleteObject(bmp);
      DeleteDC(mem);
    } else if (mem) {
      DeleteDC(mem);
    }
    EndPaint(hwnd, &ps);
  }
  ~BufferedPaint() { finish(); }
};

HWND mk_ctrl(HWND parent, const wchar_t* cls, const wchar_t* text, DWORD style, int x, int y, int w, int h, HFONT font, int id = 0, DWORD ex = 0) {
  HWND c = CreateWindowExW(ex, cls, text, WS_CHILD | WS_VISIBLE | style, x, y, w, h, parent,
                           id ? reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)) : nullptr, nullptr, nullptr);
  if (c) {
    if (font) SendMessageW(c, WM_SETFONT, reinterpret_cast<WPARAM>(font), FALSE);
    if (cls && (_wcsicmp(cls, L"EDIT") == 0 || _wcsicmp(cls, L"LISTBOX") == 0)) {
      SetWindowTheme(c, current_dialog_theme().is_dark ? L"DarkMode_Explorer" : L"Explorer", nullptr);
    }
  }
  return c;
}
HWND mk_btn(HWND parent, const wchar_t* text, int x, int y, int w, int h, int id, HFONT font) {
  HWND c = mk_ctrl(parent, L"BUTTON", text, WS_TABSTOP | BS_OWNERDRAW, x, y, w, h, font, id);
  attach_btn_hover(c);
  return c;
}
HWND mk_centered_single_edit(HWND parent, const wchar_t* text, const RECT& box, HFONT font, UINT dpi, int id, DWORD extra = 0) {
  int th = scale_px(18, dpi);
  if (HDC hdc = GetDC(parent)) {
    HGDIOBJ old = font ? SelectObject(hdc, font) : nullptr;
    TEXTMETRICW tm{};
    if (GetTextMetricsW(hdc, &tm) && tm.tmHeight > 0) th = tm.tmHeight + 2;
    if (old) SelectObject(hdc, old);
    ReleaseDC(parent, hdc);
  }
  int box_h = box.bottom - box.top;
  int eh = std::min(box_h - 4, th);
  int pad_x = scale_px(10, dpi);
  int ey = box.top + std::max(2, (box_h - eh) / 2);
  return mk_ctrl(parent, L"EDIT", text, WS_TABSTOP | ES_AUTOHSCROLL | extra,
                 box.left + pad_x, ey, std::max<int>(scale_px(40, dpi), static_cast<int>((box.right - box.left) - pad_x * 2)), eh, font, id);
}
void paint_input_box(HDC hdc, const RECT& box, const DialogThemeGdi& tg, UINT dpi, bool focused) {
  draw_round_box(hdc, box, scale_px(10, dpi), tg.surface, focused ? tg.accent : tg.border, focused ? 2 : 1);
}
HWND mk_static(HWND parent, DialogBase& base, const wchar_t* text, int x, int y, int w, int h, HFONT font, bool in_card = false, bool muted = false, DWORD extra = 0) {
  HWND c = mk_ctrl(parent, L"STATIC", text, SS_NOPREFIX | extra, x, y, w, h, font);
  if (in_card) base.card_statics.push_back(c);
  if (muted) base.muted_statics.push_back(c);
  return c;
}

int measure_wrapped_text_h(HWND hwnd, HFONT font, const std::wstring& text, int width, int min_h, int max_h, int extra = 0) {
  int h = min_h;
  if (HDC hdc = GetDC(hwnd)) {
    HGDIOBJ old = SelectObject(hdc, font);
    RECT calc{0, 0, width, 0}; DrawTextW(hdc, text.c_str(), -1, &calc, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX);
    SelectObject(hdc, old); ReleaseDC(hwnd, hdc);
    h = std::clamp<int>(calc.bottom + extra, min_h, max_h);
  }
  return h;
}

void fit_dialog_height(HWND hwnd, int target_cli_h, bool recenter = true, bool only_grow = false) {
  RECT win_rc{}, cli_rc{}; GetWindowRect(hwnd, &win_rc); GetClientRect(hwnd, &cli_rc);
  int cur_cli_h = cli_rc.bottom - cli_rc.top;
  if ((only_grow && target_cli_h <= cur_cli_h) || (!only_grow && target_cli_h == cur_cli_h)) return;
  int new_w = win_rc.right - win_rc.left, new_h = target_cli_h + ((win_rc.bottom - win_rc.top) - cur_cli_h);
  if (recenter) {
    POINT cp = center_dialog_pos(GetWindow(hwnd, GW_OWNER), new_w, new_h);
    SetWindowPos(hwnd, nullptr, cp.x, cp.y, new_w, new_h, SWP_NOZORDER | SWP_NOACTIVATE);
  } else {
    SetWindowPos(hwnd, nullptr, win_rc.left, win_rc.top - (new_h - (win_rc.bottom - win_rc.top)) / 2, new_w, new_h, SWP_NOZORDER | SWP_NOACTIVATE);
  }
}

int compute_vscroll_pos(HWND hwnd, UINT msg, WPARAM wp, int cur_y, int content_h, int view_h, UINT dpi, int wheel_dip) {
  (void)hwnd;
  int max_scroll = std::max<int>(0, content_h - view_h);
  if (max_scroll <= 0) return cur_y;
  int y = cur_y;
  if (msg == WM_MOUSEWHEEL) y -= (GET_WHEEL_DELTA_WPARAM(wp) / WHEEL_DELTA) * scale_px(wheel_dip, dpi);
  else {
    switch (LOWORD(wp)) {
      case SB_LINEUP: y -= scale_px(24, dpi); break;
      case SB_LINEDOWN: y += scale_px(24, dpi); break;
      case SB_PAGEUP: y -= view_h; break;
      case SB_PAGEDOWN: y += view_h; break;
      default: break;
    }
  }
  return std::clamp(y, 0, max_scroll);
}

template <typename StateT>
std::shared_ptr<StateT> dialog_state_from(HWND hwnd, UINT msg, LPARAM lp) {
  if (msg == WM_NCCREATE) {
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
    return nullptr;
  }
  auto* holder = reinterpret_cast<std::shared_ptr<StateT>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  return holder ? *holder : nullptr;
}

bool handle_common_theme_msg(HWND /*hwnd*/, UINT msg, WPARAM wp, LPARAM lp, const DialogBase& base, LRESULT& out, bool is_danger_static = false) {
  if (msg == WM_ERASEBKGND) { out = 1; return true; }
  if (msg == WM_CTLCOLORDLG && base.tg.br_bg) { out = reinterpret_cast<LRESULT>(base.tg.br_bg); return true; }
  if (msg == WM_CTLCOLORSTATIC && base.tg.br_bg) {
    HWND ctrl = reinterpret_cast<HWND>(lp); HDC hdc = reinterpret_cast<HDC>(wp);
    bool in_card = std::find(base.card_statics.begin(), base.card_statics.end(), ctrl) != base.card_statics.end();
    bool muted = std::find(base.muted_statics.begin(), base.muted_statics.end(), ctrl) != base.muted_statics.end();
    SetTextColor(hdc, is_danger_static ? base.tg.danger : (muted ? base.tg.text_sec : base.tg.text));
    SetBkMode(hdc, OPAQUE);
    SetBkColor(hdc, in_card ? base.tg.card : base.tg.bg);
    out = reinterpret_cast<LRESULT>(in_card ? base.tg.br_card : base.tg.br_bg);
    return true;
  }
  if ((msg == WM_CTLCOLOREDIT || msg == WM_CTLCOLORLISTBOX) && base.tg.br_surface) {
    SetTextColor(reinterpret_cast<HDC>(wp), base.tg.text);
    SetBkColor(reinterpret_cast<HDC>(wp), base.tg.surface);
    out = reinterpret_cast<LRESULT>(base.tg.br_surface);
    return true;
  }
  return false;
}

template <typename StateT, LRESULT (*Handler)(HWND, UINT, WPARAM, LPARAM, const std::shared_ptr<StateT>&)>
LRESULT CALLBACK modal_wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto st = dialog_state_from<StateT>(hwnd, msg, lp);
  if (msg == WM_NCCREATE) return DefWindowProcW(hwnd, msg, wp, lp);
  if (!st) return DefWindowProcW(hwnd, msg, wp, lp);
  switch (msg) {
    case WM_SETCURSOR: {
      if (LOWORD(lp) == HTCLIENT && st->sb_alpha > 0.05f) {
        POINT pt{}; GetCursorPos(&pt); ScreenToClient(hwnd, &pt);
        RECT tr = st->sb_thumb_rect(hwnd);
        if (PtInRect(&tr, pt)) {
          SetCursor(LoadCursorW(nullptr, IDC_HAND));
          return TRUE;
        }
      }
      break;
    }
    case WM_MOUSEMOVE: {
      POINT pt{static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))};
      if (st->sb_dragging && st->sb_on_scroll && st->sb_content_h > st->sb_view_h) {
        int track_h = std::max<int>(1, (st->sb_bottom(hwnd) - st->S(6)) - (st->sb_top + st->S(6)));
        int thumb_h = std::max<int>(st->S(28), (track_h * st->sb_view_h) / st->sb_content_h);
        int travel = std::max<int>(1, track_h - thumb_h);
        int max_s = std::max<int>(1, st->sb_content_h - st->sb_view_h);
        int ny = std::clamp<int>(st->sb_drag_start_pos + static_cast<int>(((pt.y - st->sb_drag_start_y) * max_s) / travel), 0, max_s);
        st->sb_on_scroll(hwnd, ny);
        return 0;
      }
      RECT hit = st->sb_hit_rect(hwnd);
      bool sbh = (st->sb_content_h > st->sb_view_h) && (PtInRect(&hit, pt) != FALSE);
      if (sbh != st->sb_hover) {
        st->sb_hover = sbh;
        if (sbh) {
          st->sb_alpha = 1.0f;
          KillTimer(hwnd, DialogBase::kTimerSbHold);
          KillTimer(hwnd, DialogBase::kTimerSbFade);
        } else if (st->sb_alpha > 0.0f) {
          SetTimer(hwnd, DialogBase::kTimerSbHold, 600, nullptr);
        }
        st->invalidate_sb(hwnd);
      }
      if (!st->sb_tracking) {
        TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd, 0};
        TrackMouseEvent(&tme);
        st->sb_tracking = true;
      }
      break;
    }
    case WM_MOUSELEAVE: {
      st->sb_tracking = false;
      if (st->sb_hover) {
        st->sb_hover = false;
        if (!st->sb_dragging && st->sb_alpha > 0.0f) SetTimer(hwnd, DialogBase::kTimerSbHold, 600, nullptr);
        st->invalidate_sb(hwnd);
      }
      break;
    }
    case WM_LBUTTONDOWN: {
      if (st->sb_content_h > st->sb_view_h && st->sb_on_scroll) {
        POINT pt{static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))};
        RECT hit = st->sb_hit_rect(hwnd);
        if (PtInRect(&hit, pt)) {
          st->sb_dragging = true;
          st->sb_alpha = 1.0f;
          st->sb_drag_start_y = pt.y;
          st->sb_drag_start_pos = st->sb_pos;
          KillTimer(hwnd, DialogBase::kTimerSbHold);
          KillTimer(hwnd, DialogBase::kTimerSbFade);
          SetCapture(hwnd);
          st->invalidate_sb(hwnd);
          return 0;
        }
      }
      break;
    }
    case WM_LBUTTONUP: {
      if (st->sb_dragging) {
        st->sb_dragging = false;
        if (GetCapture() == hwnd) ReleaseCapture();
        if (!st->sb_hover) SetTimer(hwnd, DialogBase::kTimerSbHold, 700, nullptr);
        st->invalidate_sb(hwnd);
        return 0;
      }
      break;
    }
    case WM_CAPTURECHANGED: {
      if (st->sb_dragging) {
        st->sb_dragging = false;
        if (!st->sb_hover && st->sb_alpha > 0.0f) SetTimer(hwnd, DialogBase::kTimerSbHold, 700, nullptr);
        st->invalidate_sb(hwnd);
      }
      break;
    }
    case WM_TIMER: {
      if (wp == DialogBase::kTimerSbHold) {
        KillTimer(hwnd, DialogBase::kTimerSbHold);
        if (!st->sb_hover && !st->sb_dragging && st->sb_alpha > 0.0f) SetTimer(hwnd, DialogBase::kTimerSbFade, 16, nullptr);
        return 0;
      }
      if (wp == DialogBase::kTimerSbFade) {
        st->sb_alpha = std::max(0.0f, st->sb_alpha - 0.08f);
        if (st->sb_alpha <= 0.01f) { st->sb_alpha = 0.0f; KillTimer(hwnd, DialogBase::kTimerSbFade); }
        st->invalidate_sb(hwnd);
        return 0;
      }
      break;
    }
    default: break;
  }
  LRESULT cres = 0;
  if (msg == WM_CTLCOLORSTATIC && st->custom_static_color(reinterpret_cast<HWND>(lp), reinterpret_cast<HDC>(wp), cres)) return cres;
  if (handle_common_theme_msg(hwnd, msg, wp, lp, *st, cres, msg == WM_CTLCOLORSTATIC && st->is_danger_static(reinterpret_cast<HWND>(lp)))) return cres;
  if (msg == WM_DPICHANGED) {
    st->dpi = HIWORD(wp);
    if (lp) {
      const auto* r = reinterpret_cast<const RECT*>(lp);
      SetWindowPos(hwnd, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top, SWP_NOZORDER | SWP_NOACTIVATE);
    }
    return 0;
  }
  if (msg == WM_MOVE || (msg == WM_SIZE && wp != SIZE_MINIMIZED)) sync_toast_pos(hwnd);
  if (msg == WM_CLOSE) { if (st->can_close()) st->close_now(hwnd); return 0; }
  if (msg == WM_DESTROY) {
    KillTimer(hwnd, DialogBase::kTimerSbHold);
    KillTimer(hwnd, DialogBase::kTimerSbFade);
    sync_toast_pos(GetWindow(hwnd, GW_OWNER));
    st->on_destroy(hwnd);
    st->alive.store(false);
    st->fonts.release();
    return 0;
  }
  return Handler(hwnd, msg, wp, lp, st);
}

template <typename StateT, typename PreTranslateFn>
  requires std::invocable<PreTranslateFn, HWND, const MSG&>
bool run_modal_dialog(HWND owner, const wchar_t* cls_name, WNDPROC proc, const std::wstring& title,
                      int dip_w, int dip_h, DWORD style, const std::shared_ptr<StateT>& st,
                      PreTranslateFn&& pre_translate, bool focus_owner_on_exit = false, DWORD ex_style = 0, bool fill_owner_h = false) {
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  WNDCLASSEXW wc{}; wc.cbSize = sizeof(wc);
  if (!GetClassInfoExW(hinst, cls_name, &wc)) {
    HICON big_ico = static_cast<HICON>(LoadImageW(
        hinst, MAKEINTRESOURCEW(101), IMAGE_ICON,
        GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), LR_SHARED));
    HICON sm_ico = static_cast<HICON>(LoadImageW(
        hinst, MAKEINTRESOURCEW(101), IMAGE_ICON,
        GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_SHARED));
    if (!big_ico) big_ico = LoadIconW(nullptr, IDI_APPLICATION);
    if (!sm_ico) sm_ico = big_ico;
    wc.lpfnWndProc = proc; wc.hInstance = hinst; wc.hIcon = big_ico; wc.hIconSm = sm_ico;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW); wc.lpszClassName = cls_name;
    RegisterClassExW(&wc);
  }
  st->dpi = owner ? GetDpiForWindow(owner) : 96;
  if (st->dpi == 0) st->dpi = 96;
  int lim_w = 0, lim_h = 0;
  if (owner && IsWindow(owner)) {
    RECT orc{};
    if (GetClientRect(owner, &orc)) {
      lim_w = MulDiv(orc.right - orc.left, 96, static_cast<int>(st->dpi)) - 24;
      lim_h = MulDiv(orc.bottom - orc.top, 96, static_cast<int>(st->dpi)) - 48;
    }
  }
  RECT work = monitor_work_rect(owner);
  int wa_w = MulDiv(work.right - work.left, 96, static_cast<int>(st->dpi)) - 24;
  int wa_h = MulDiv(work.bottom - work.top, 96, static_cast<int>(st->dpi)) - 80;
  if (wa_w > 0) lim_w = (lim_w > 0) ? (std::min)(lim_w, wa_w) : wa_w;
  if (wa_h > 0) lim_h = (lim_h > 0) ? (std::min)(lim_h, wa_h) : wa_h;
  if (lim_w > 0) dip_w = (std::min)(dip_w, (std::max)(320, lim_w));
  if (lim_h > 0) {
    int max_h = (std::max)(240, lim_h);
    dip_h = fill_owner_h ? max_h : (std::min)(dip_h, max_h);
  }
  DWORD clean_style = (style & ~(WS_POPUP | WS_VSCROLL | WS_VISIBLE)) | WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_CLIPCHILDREN;
  DWORD clean_ex = ex_style;
  RECT wr{0, 0, scale_px(dip_w, st->dpi), scale_px(dip_h, st->dpi)};
  AdjustWindowRectExForDpi(&wr, clean_style, FALSE, clean_ex, st->dpi);
  int w = wr.right - wr.left, h = wr.bottom - wr.top;
  POINT p = center_dialog_pos(owner, w, h);
  if (owner) EnableWindow(owner, FALSE);
  auto holder = st;
  HWND dlg = CreateWindowExW(clean_ex, cls_name, title.c_str(), clean_style, p.x, p.y, w, h, owner, nullptr, hinst, &holder);
  if (!dlg) { if (owner) EnableWindow(owner, TRUE); return false; }
  ShowWindow(dlg, SW_SHOW);
  UpdateWindow(dlg);
  MSG m{}; BOOL gm = 1;
  while (!st->done && IsWindow(dlg) && (gm = GetMessageW(&m, nullptr, 0, 0)) > 0) {
    if (pre_translate(dlg, m)) continue;
    if (m.message == WM_KEYDOWN && m.wParam == VK_ESCAPE) { SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0); continue; }
    if (!IsDialogMessageW(dlg, &m)) { TranslateMessage(&m); DispatchMessageW(&m); }
  }
  st->alive.store(false);
  if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(m.wParam));
  if (owner) {
    EnableWindow(owner, TRUE); SetForegroundWindow(owner);
    if (focus_owner_on_exit) { SetActiveWindow(owner); SetFocus(owner); }
  }
  return true;
}

template <typename StateT>
bool run_modal_dialog(HWND owner, const wchar_t* cls_name, WNDPROC proc, const std::wstring& title,
                      int dip_w, int dip_h, DWORD style, const std::shared_ptr<StateT>& st, DWORD ex_style = 0, bool fill_owner_h = false) {
  return run_modal_dialog(owner, cls_name, proc, title, dip_w, dip_h, style, st, [](HWND, const MSG&) { return false; }, false, ex_style, fill_owner_h);
}

template <typename DialogT, typename ConfigureFn>
bool run_file_dialog(REFCLSID clsid, HWND owner, const std::wstring& title, ConfigureFn configure, std::wstring& path_out) {
  Microsoft::WRL::ComPtr<DialogT> dlg;
  if (FAILED(CoCreateInstance(clsid, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(dlg.GetAddressOf())))) return false;
  configure(dlg.Get()); dlg->SetTitle(title.c_str());
  if (FAILED(dlg->Show(owner))) return false;
  Microsoft::WRL::ComPtr<IShellItem> item; PWSTR path = nullptr;
  if (FAILED(dlg->GetResult(item.GetAddressOf())) || !item || FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) || !path) return false;
  path_out = path; CoTaskMemFree(path);
  return !path_out.empty();
}

// ============================================================================
// 文本输入弹窗 (prompt_text) & 确认框 (confirm_action)
// ============================================================================

constexpr UINT kMsgPromptSubmitDone = WM_APP + 55;
constexpr UINT_PTR kTimerPromptBusy = 702;
constexpr int kIdPromptEdit = 101, kIdPromptAction = 102;

struct TextPromptState : DialogBase {
  std::wstring label, value, placeholder, action_label, action_url, ok_label, ok_empty_label;
  std::function<bool(const std::string&, std::string&)> on_submit;
  bool multiline = false, allow_empty = true, accepted = false, busy = false, err_is_danger = true, edit_focused = false;
  RECT edit_box_rc{};
  HWND hwnd_edit = nullptr, hwnd_err = nullptr, hwnd_ok = nullptr, hwnd_cancel = nullptr, hwnd_action = nullptr;
  std::mutex err_mu;
  std::string pending_err;

  std::wstring resolve_ok(const std::wstring& text) const {
    if (!has_non_space(text) && !ok_empty_label.empty()) return ok_empty_label;
    return !ok_label.empty() ? ok_label : std::wstring(tr(L"确定", L"OK"));
  }
  bool is_danger_static(HWND c) const override { return hwnd_err && c == hwnd_err && err_is_danger; }
  bool can_close() override { if (busy) return false; accepted = false; return true; }
  void on_destroy(HWND hwnd) override { KillTimer(hwnd, kTimerPromptBusy); }
};

LRESULT prompt_msg(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, const std::shared_ptr<TextPromptState>& st) {
  switch (msg) {
    case WM_CREATE: {
      st->init_theme(hwnd);
      HFONT font = st->fonts.add(14, st->dpi);
      RECT cli{}; GetClientRect(hwnd, &cli);
      int pad = st->S(20), cw = std::max<int>(st->S(280), static_cast<int>((cli.right - cli.left) - pad * 2));
      int edit_y = st->S(16);
      if (!st->label.empty()) {
        int lh = measure_wrapped_text_h(hwnd, font, st->label, cw, st->S(20), st->S(120));
        mk_static(hwnd, *st, st->label.c_str(), pad, st->S(14), cw, lh, font, false, true);
        edit_y = st->S(24) + lh;
      }
      int edit_h = st->S(st->multiline ? 104 : 36);
      st->edit_box_rc = {pad, edit_y, pad + cw, edit_y + edit_h};
      if (st->multiline) {
        DWORD es = WS_BORDER | WS_TABSTOP | ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN | WS_VSCROLL;
        st->hwnd_edit = mk_ctrl(hwnd, L"EDIT", L"", es, pad, edit_y, cw, edit_h, font, kIdPromptEdit);
        SendMessageW(st->hwnd_edit, EM_SETLIMITTEXT, 0, 0);
        if (!st->value.empty()) SetWindowTextW(st->hwnd_edit, st->value.c_str());
      } else {
        st->hwnd_edit = mk_centered_single_edit(hwnd, st->value.c_str(), st->edit_box_rc, font, st->dpi, kIdPromptEdit);
        if (!st->placeholder.empty()) SendMessageW(st->hwnd_edit, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(st->placeholder.c_str()));
      }
      int btn_y = edit_y + edit_h + st->S(16), bh = st->S(34);
      int bw = (!st->ok_label.empty() || !st->ok_empty_label.empty()) ? st->S(106) : st->S(86);
      int cancel_w = st->S(84), gap = st->S(8);
      int cancel_x = pad + cw - cancel_w, ok_x = cancel_x - gap - bw;
      if (st->on_submit) {
        int err_w = std::max<int>(st->S(80), ok_x - pad - st->S(8));
        st->hwnd_err = CreateWindowExW(0, L"STATIC", L"", WS_CHILD | SS_NOPREFIX | SS_CENTERIMAGE | SS_ENDELLIPSIS, pad, btn_y, err_w, bh, hwnd, nullptr, nullptr, nullptr);
        SendMessageW(st->hwnd_err, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
        st->muted_statics.push_back(st->hwnd_err);
      }
      if (!st->action_label.empty() && !st->action_url.empty()) st->hwnd_action = mk_btn(hwnd, st->action_label.c_str(), pad, btn_y, st->S(128), bh, kIdPromptAction, font);
      st->hwnd_ok = mk_btn(hwnd, st->resolve_ok(st->value).c_str(), ok_x, btn_y, bw, bh, IDOK, font);
      st->hwnd_cancel = mk_btn(hwnd, tr(L"取消", L"Cancel"), cancel_x, btn_y, cancel_w, bh, IDCANCEL, font);
      if (!st->allow_empty) EnableWindow(st->hwnd_ok, has_non_space(st->value) ? TRUE : FALSE);
      fit_dialog_height(hwnd, btn_y + bh + st->S(20), true, false);
      if (st->value.empty()) SetFocus(st->hwnd_edit);
      return 0;
    }
    case WM_PAINT: {
      BufferedPaint bp(hwnd, *st);
      if (!st->multiline) paint_input_box(bp.dc(), st->edit_box_rc, st->tg, st->dpi, st->edit_focused);
      return 0;
    }
    case WM_LBUTTONDOWN:
      if (!st->multiline && PtInRect(&st->edit_box_rc, {static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))})) {
        SetFocus(st->hwnd_edit);
        return 0;
      }
      break;
    case WM_DRAWITEM:
      if (lp) { auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp); draw_themed_button(dis, st->tg, dis->CtlID == IDOK ? BtnStyle::Primary : BtnStyle::Secondary, st->dpi); return TRUE; }
      break;
    case WM_TIMER:
      if (wp == kTimerPromptBusy) {
        KillTimer(hwnd, kTimerPromptBusy);
        if (st->busy && st->hwnd_err) {
          st->err_is_danger = false;
          set_text_redraw(st->hwnd_err, has_non_space(st->value) ? tr(L"正在检查连接…", L"Checking connection…") : tr(L"正在切回内置核心…", L"Switching to built-in core…"), FALSE);
          ShowWindow(st->hwnd_err, SW_SHOW);
        }
        return 0;
      }
      break;
    case kMsgPromptSubmitDone: {
      KillTimer(hwnd, kTimerPromptBusy); st->busy = false;
      if (wp) { st->accepted = true; st->close_now(hwnd); return 0; }
      std::string err; { std::lock_guard<std::mutex> lk(st->err_mu); err = st->pending_err; }
      SendMessageW(st->hwnd_edit, EM_SETREADONLY, FALSE, 0);
      if (st->hwnd_ok) EnableWindow(st->hwnd_ok, (st->allow_empty || has_non_space(read_edit_text(st->hwnd_edit))) ? TRUE : FALSE);
      if (st->hwnd_cancel) EnableWindow(st->hwnd_cancel, TRUE);
      if (st->hwnd_err) {
        st->err_is_danger = true;
        set_text_redraw(st->hwnd_err, utf8_to_wide(err.empty() ? tr_u8("连接失败", "Connection failed") : err).c_str(), FALSE);
        ShowWindow(st->hwnd_err, SW_SHOW);
      }
      SetFocus(st->hwnd_edit);
      return 0;
    }
    case WM_COMMAND: {
      int id = LOWORD(wp), code = HIWORD(wp);
      if (id == kIdPromptAction) { open_http_url(hwnd, st->action_url); return 0; }
      if (id == kIdPromptEdit && (code == EN_SETFOCUS || code == EN_KILLFOCUS)) {
        st->edit_focused = (code == EN_SETFOCUS);
        if (!st->multiline) InvalidateRect(hwnd, &st->edit_box_rc, FALSE);
        return 0;
      }
      if (id == kIdPromptEdit && code == EN_CHANGE && st->hwnd_ok && !st->busy) {
        if (st->hwnd_err) ShowWindow(st->hwnd_err, SW_HIDE);
        std::wstring cur = read_edit_text(st->hwnd_edit);
        if (!st->allow_empty) EnableWindow(st->hwnd_ok, has_non_space(cur) ? TRUE : FALSE);
        if (!st->ok_label.empty() || !st->ok_empty_label.empty()) set_text_redraw(st->hwnd_ok, st->resolve_ok(cur).c_str(), FALSE);
        return 0;
      }
      if (id == IDOK) {
        if (st->busy || (!st->allow_empty && st->hwnd_ok && !IsWindowEnabled(st->hwnd_ok))) return 0;
        st->value = read_edit_text(st->hwnd_edit);
        if (st->on_submit) {
          st->busy = true; SendMessageW(st->hwnd_edit, EM_SETREADONLY, TRUE, 0);
          if (st->hwnd_ok) EnableWindow(st->hwnd_ok, FALSE);
          if (st->hwnd_cancel) EnableWindow(st->hwnd_cancel, FALSE);
          SetTimer(hwnd, kTimerPromptBusy, 150, nullptr);
          std::string utf8 = wide_to_utf8(st->value);
          std::thread([hwnd, st, utf8]() {
            std::string err; bool ok = st->on_submit(utf8, err);
            if (!st->alive.load()) return;
            if (!ok) { std::lock_guard<std::mutex> lk(st->err_mu); st->pending_err = err; }
            PostMessageW(hwnd, kMsgPromptSubmitDone, ok ? 1 : 0, 0);
          }).detach();
          return 0;
        }
        st->accepted = true; st->close_now(hwnd); return 0;
      }
      if (id == IDCANCEL) { if (!st->busy) { st->accepted = false; st->close_now(hwnd); } return 0; }
      break;
    }
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

struct ConfirmState : DialogBase {
  std::wstring message, ok_label, alt_label;
  bool ok_only = false;
  bool accepted = false, alt_clicked = false;
  HWND btn_yes = nullptr, btn_no = nullptr, btn_alt = nullptr;
};

LRESULT confirm_msg(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, const std::shared_ptr<ConfirmState>& st) {
  switch (msg) {
    case WM_CREATE: {
      st->init_theme(hwnd);
      HFONT font = st->fonts.add(14, st->dpi);
      RECT cli{}; GetClientRect(hwnd, &cli);
      int cw = cli.right - cli.left, pad = st->S(20), tw = cw - pad * 2, top = st->S(18);
      int th = measure_wrapped_text_h(hwnd, font, st->message, tw, st->S(28), st->S(240), st->S(4));
      mk_static(hwnd, *st, st->message.c_str(), pad, top, tw, th, font);
      int bw = st->S(88), bh = st->S(34), gap = st->S(10), by = top + th + st->S(20);
      if (st->ok_only) {
        st->btn_yes = mk_btn(hwnd, st->ok_label.empty() ? tr(L"确定", L"OK") : st->ok_label.c_str(), cw - pad - bw, by, bw, bh, IDYES, font);
        fit_dialog_height(hwnd, by + bh + pad, true, false);
        SetFocus(st->btn_yes);
      } else {
        if (!st->alt_label.empty()) st->btn_alt = mk_btn(hwnd, st->alt_label.c_str(), pad, by, bw, bh, IDRETRY, font);
        st->btn_yes = mk_btn(hwnd, st->ok_label.empty() ? tr(L"确定", L"Confirm") : st->ok_label.c_str(), cw - pad - bw * 2 - gap, by, bw, bh, IDYES, font);
        st->btn_no = mk_btn(hwnd, tr(L"取消", L"Cancel"), cw - pad - bw, by, bw, bh, IDNO, font);
        fit_dialog_height(hwnd, by + bh + pad, true, false);
        SetFocus(st->btn_no);
      }
      return 0;
    }
    case WM_PAINT: { BufferedPaint bp(hwnd, *st); return 0; }
    case WM_DRAWITEM:
      if (lp) { auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp); draw_themed_button(dis, st->tg, dis->CtlID == IDYES ? BtnStyle::Primary : (dis->CtlID == IDRETRY ? BtnStyle::Danger : BtnStyle::Secondary), st->dpi); return TRUE; }
      break;
    case WM_COMMAND:
      if (WORD id = LOWORD(wp); id == IDYES || id == IDOK || id == IDRETRY || id == IDNO || id == IDCANCEL) {
        st->accepted = (id == IDYES || id == IDOK); st->alt_clicked = (id == IDRETRY); st->close_now(hwnd); return 0;
      }
      break;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

void show_notice(HWND owner, const std::wstring& title, const std::wstring& message) {
  auto st = std::make_shared<ConfirmState>();
  st->message = message;
  st->ok_label = tr(L"确定", L"OK");
  st->ok_only = true;
  run_modal_dialog(owner, L"MuzikoConfirmDlg", modal_wnd_proc<ConfirmState, confirm_msg>, title, 400, 150,
                   WS_POPUP | WS_CAPTION | WS_SYSMENU, st,
                   [](HWND dlg, const MSG& m) {
                     if (m.message == WM_KEYDOWN && m.wParam == VK_RETURN) {
                       SendMessageW(dlg, WM_COMMAND, IDYES, 0);
                       return true;
                     }
                     return false;
                   });
}

// ============================================================================
// 主题化「偏好设置 / 关于」弹窗 (show_about)
// ============================================================================

constexpr UINT_PTR kTimerAboutCopyReset = 710, kTimerAboutCheckSpin = 711;
constexpr UINT kMsgAboutCheckDone = WM_APP + 74;

enum AboutCtrlId : int {
  kIdAboutThemeRed = 5001, kIdAboutThemeGreen, kIdAboutThemePaper, kIdAboutThemeLight, kIdAboutThemeDark, kIdAboutThemeAuto,
  kIdAboutQualStd = 5010, kIdAboutQualHigh, kIdAboutQualLossless,
  kIdAboutCloseSmart = 5020, kIdAboutCloseTray, kIdAboutCloseExit,
  kIdAboutSrcManage = 5030, kIdAboutSrcTransfer, kIdAboutVipManage, kIdAboutVipTransfer, kIdAboutUserClear, kIdAboutUserTransfer,
  kIdAboutCopyCore = 5040, kIdAboutSwitchCore, kIdAboutPickDir, kIdAboutProxyToggle, kIdAboutAutoUpdate, kIdAboutCheckUpdate,
  kIdAboutInfoLinkBase = 5100,
};

struct AboutInfoRow { std::wstring key, val, url; };

struct AboutDialogState : DialogBase {
  ServiceSummary summary;
  const ServiceSummary* live_summary = nullptr;
  std::string cur_theme, available_version, check_err;
  AudioQuality cur_quality = AudioQuality::High;
  CloseBehavior cur_close = CloseBehavior::Smart;
  bool cur_proxy = false, cur_auto_check_update = true, has_available_update = false, copied_core_hint = false, checking_update = false, check_ok = false, check_status_err = false;
  int check_spin_frame = 0, scroll_y = 0, content_h = 0, view_h = 0;
  AboutLiveCallback on_live_cmd;
  AboutUpdateCheckedCallback on_update_checked;
  std::vector<AboutInfoRow> info_rows;
  AboutAction action = AboutAction::Close;
  std::wstring clicked_cmd;
  std::mutex check_mu;
  UpdateInfo check_result{}, available_update_info{};
  std::vector<RECT> card_rects, sep_rects, seg_rects;
  RECT theme_sep_rc{};
  HWND lbl_theme_name = nullptr, btn_mode_light = nullptr, btn_mode_dark = nullptr, btn_mode_auto = nullptr, btn_copy_core = nullptr, btn_proxy = nullptr, lbl_music_dir = nullptr, btn_check_update = nullptr, lbl_check_status = nullptr;
  bool is_danger_static(HWND c) const override { return c == lbl_check_status && check_status_err; }
  void on_destroy(HWND hwnd) override { KillTimer(hwnd, kTimerAboutCopyReset); KillTimer(hwnd, kTimerAboutCheckSpin); }
};

std::string about_theme_family(const std::string& t) { return (t == "mint" || t == "forest" || t == "mint-auto") ? "green" : (t == "paper" ? "paper" : "red"); }
int about_theme_mode(const std::string& t) { return (t == "porcelain" || t == "mint") ? 0 : ((t == "obsidian" || t == "forest") ? 1 : 2); }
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
std::wstring format_core_url_label(const ServiceSummary& s) {
  std::wstring lbl = s.remote_url.empty() ? tr(L"远程服务", L"Remote Service") : utf8_to_wide(s.remote_url);
  if (!s.remote_error.empty()) lbl += tr(L"（未连接）", L" (Disconnected)");
  else if (s.read_only) lbl += tr(L" · 只读", L" · Read-only");
  return lbl;
}

void about_sync_theme_controls(HWND hwnd, AboutDialogState* st) {
  BOOL en = (st->cur_theme == "paper") ? FALSE : TRUE;
  for (HWND b : {st->btn_mode_light, st->btn_mode_dark, st->btn_mode_auto}) if (b) EnableWindow(b, en);
  apply_dark_titlebar(hwnd, st->tg);
  RedrawWindow(hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
}

COLORREF seg_track_bg(const DialogThemeGdi& tg, bool on_card) {
  if (on_card) return tg.is_dark ? mix_colorref(tg.card, tg.border, 0.65f) : mix_colorref(tg.card, tg.border, 0.72f);
  return tg.seg_track;
}

void draw_seg_item(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg, UINT dpi, bool active, COLORREF track_bg, bool header_style = false,
                   bool has_dot = false, COLORREF dot_col = 0) {
  if (!dis || !dis->hDC) return;
  MemDcGuard buf(dis->hDC, dis->rcItem);
  if (!buf.valid()) return;
  HDC hdc = buf.dc(); RECT lrc = buf.rc();

  bool pressed = (dis->itemState & ODS_SELECTED) != 0, focused = (dis->itemState & ODS_FOCUS) != 0;
  bool disabled = (dis->itemState & ODS_DISABLED) != 0;
  bool hovered = !disabled && is_btn_hovered(dis->hwndItem);
  HBRUSH br_t = CreateSolidBrush(track_bg);
  FillRect(hdc, &lrc, br_t);
  DeleteObject(br_t);
  int radius = (std::max)(scale_px(6, dpi), static_cast<int>((lrc.bottom - lrc.top) / 2));
  COLORREF fg = active ? (header_style ? tg.text : tg.card) : (hovered ? tg.text : tg.text_sec);
  if (disabled) fg = mix_colorref(track_bg, fg, 0.45f);
  if (active) {
    if (header_style) {
      RECT sh = lrc; OffsetRect(&sh, 0, scale_px(1, dpi));
      draw_round_box(hdc, sh, radius, RGB(0, 0, 0), RGB(0, 0, 0), 0, false, tg.is_dark ? 0.22f : 0.06f);
      COLORREF fill = pressed ? tg.hover : tg.card;
      draw_round_box(hdc, lrc, radius, fill, fill, 0);
    } else {
      COLORREF fill = pressed ? mix_colorref(tg.text, tg.bg, 0.16f)
                              : (hovered ? mix_colorref(tg.text, tg.bg, 0.08f) : tg.text);
      if (disabled) fill = mix_colorref(track_bg, fill, 0.45f);
      draw_round_box(hdc, lrc, radius, fill, fill, 0);
    }
  } else if (pressed || hovered) {
    COLORREF hfill = header_style ? mix_colorref(track_bg, tg.hover, pressed ? 0.85f : 0.70f)
                                  : (pressed ? tg.border : tg.hover);
    draw_round_box(hdc, lrc, radius, hfill, hfill, 0);
  }
  wchar_t text_buf[128]{}; int len = GetWindowTextW(dis->hwndItem, text_buf, 128);
  HFONT f = reinterpret_cast<HFONT>(SendMessageW(dis->hwndItem, WM_GETFONT, 0, 0));
  HGDIOBJ old_f = f ? SelectObject(hdc, f) : nullptr;
  SetBkMode(hdc, TRANSPARENT); SetTextColor(hdc, fg);
  if (has_dot) {
    SIZE ts{}; if (len > 0) GetTextExtentPoint32W(hdc, text_buf, len, &ts);
    int dsz = scale_px(6, dpi), gap = scale_px(5, dpi), pad_h = scale_px(6, dpi);
    int total_w = dsz + (len > 0 ? gap + ts.cx : 0);
    int start_x = lrc.left + (std::max)(pad_h, static_cast<int>((lrc.right - lrc.left - total_w) / 2));
    DialogD2D::get().run(hdc, lrc, [&](ID2D1DCRenderTarget* rt, ID2D1SolidColorBrush* br, float, float) {
      br->SetColor(col_to_d2d(dot_col, disabled ? 0.45f : 1.0f));
      float r = dsz * 0.5f;
      rt->FillEllipse(D2D1::Ellipse({static_cast<float>(start_x - lrc.left) + r, (lrc.bottom - lrc.top) * 0.5f}, r, r), br);
    });
    RECT trc = lrc; trc.left = start_x + dsz + gap; trc.right = (std::max)(trc.left, static_cast<LONG>(lrc.right - pad_h));
    DrawTextW(hdc, text_buf, len, &trc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
  } else {
    DrawTextW(hdc, text_buf, len, &lrc, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
  }
  if (old_f) SelectObject(hdc, old_f);
  if (focused && !disabled) draw_focus_ring(hdc, lrc, radius, tg.accent, dpi);
}

inline void layout_header_seg(int cw, int seg_y, UINT dpi, RECT& track, RECT& a, RECT& b) {
  int seg_h = scale_px(34, dpi), pad = scale_px(3, dpi), gap = scale_px(3, dpi), tw = scale_px(80, dpi);
  int seg_w = tw * 2 + gap + pad * 2, seg_x = (cw - seg_w) / 2, ih = seg_h - pad * 2;
  track = {seg_x, seg_y, seg_x + seg_w, seg_y + seg_h};
  a = {seg_x + pad, seg_y + pad, seg_x + pad + tw, seg_y + pad + ih};
  b = {a.right + gap, seg_y + pad, a.right + gap + tw, seg_y + pad + ih};
}

void about_scroll_to(HWND hwnd, AboutDialogState* st, int new_y) {
  int dy = st->scroll_y - new_y;
  if (dy == 0) return;
  st->scroll_y = new_y;
  struct MoveCtx { HWND parent; int dy; };
  MoveCtx ctx{hwnd, dy};
  EnumChildWindows(hwnd, [](HWND c, LPARAM lp) -> BOOL {
    auto* ctx = reinterpret_cast<MoveCtx*>(lp);
    if (GetParent(c) != ctx->parent) return TRUE;
    RECT rc{};
    if (!GetWindowRect(c, &rc)) return TRUE;
    MapWindowPoints(HWND_DESKTOP, ctx->parent, reinterpret_cast<POINT*>(&rc), 2);
    SetWindowPos(c, nullptr, rc.left, rc.top + ctx->dy, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOREDRAW);
    return TRUE;
  }, reinterpret_cast<LPARAM>(&ctx));
  for (auto& r : st->card_rects) OffsetRect(&r, 0, dy);
  for (auto& r : st->sep_rects) OffsetRect(&r, 0, dy);
  for (auto& r : st->seg_rects) OffsetRect(&r, 0, dy);
  OffsetRect(&st->theme_sep_rc, 0, dy);
  st->update_overlay_sb(hwnd, st->content_h, st->view_h, st->scroll_y, 0, true);
  RedrawWindow(hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
}

LRESULT about_msg(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, const std::shared_ptr<AboutDialogState>& st) {
  switch (msg) {
    case WM_CREATE: {
      st->init_theme(hwnd);
      auto S = [&](int d) { return st->S(d); };
      HFONT f_sec = st->fonts.add(12, st->dpi, FW_SEMIBOLD);
      HFONT f_body = st->fonts.add(13, st->dpi, FW_NORMAL), f_small = st->fonts.add(12, st->dpi, FW_NORMAL), f_link = st->fonts.add(13, st->dpi, FW_NORMAL, true);
      HFONT f_mono = st->fonts.add(12, st->dpi, FW_NORMAL, false, L"Consolas");
      HFONT f_mono_link = st->fonts.add(12, st->dpi, FW_NORMAL, true, L"Consolas");
      RECT cli{}; GetClientRect(hwnd, &cli);
      int pad = S(20), card_w = (cli.right - cli.left) - pad * 2, y = S(14);
      mk_static(hwnd, *st, tr(L"应用设置", L"Settings"), pad + S(2), y, card_w, S(18), f_sec, false, true);
      y += S(22);

      int card1_top = y, row_h = S(42), rx = pad + S(16), lbl_w = S(88), ctrl_x = rx + lbl_w + S(8), ctrl_right = pad + card_w - S(16), ctrl_w = ctrl_right - ctrl_x, cur_y = card1_top;
      const int btn_h = S(28), btn_w = S(78), act_gap = S(6);
      bool first_row = true;
      auto begin_row = [&](const wchar_t* label) {
        if (!first_row) st->sep_rects.push_back({rx, cur_y, ctrl_right, cur_y + 1});
        first_row = false;
        mk_static(hwnd, *st, label, rx, cur_y + (row_h - S(20)) / 2, lbl_w, S(20), f_body, true, false, SS_CENTERIMAGE);
      };
      auto py = [&]() { return cur_y + (row_h - btn_h) / 2; };
      auto mk_link_r = [&](const wchar_t* txt, int x, int ly, int w, int h, int id, HFONT fn) {
        HWND c = mk_ctrl(hwnd, L"BUTTON", txt, WS_TABSTOP | BS_OWNERDRAW | BS_RIGHT, x, ly, w, h, fn, id);
        attach_btn_hover(c);
        return c;
      };
      auto add_row_btns_r = [&](const wchar_t* label, int bw, int gap, std::initializer_list<std::tuple<const wchar_t*, int, bool>> btns) {
        begin_row(label);
        int n = static_cast<int>(btns.size());
        int total_w = n * bw + std::max(0, n - 1) * gap;
        int x = ctrl_right - total_w;
        for (const auto& [txt, id, enabled] : btns) {
          HWND b = mk_btn(hwnd, txt, x, py(), bw, btn_h, id, f_small);
          if (!enabled) EnableWindow(b, FALSE);
          x += bw + gap;
        }
        cur_y += row_h;
      };
      auto add_seg_row_r = [&](const wchar_t* label, int item_w, std::initializer_list<std::pair<const wchar_t*, int>> btns) {
        begin_row(label);
        int n = static_cast<int>(btns.size()), pad_x = S(7), pad_y = S(3), gap_s = S(2), seg_h = S(32);
        int total_w = n * item_w + std::max(0, n - 1) * gap_s + pad_x * 2;
        int sx = ctrl_right - total_w, sy = cur_y + (row_h - seg_h) / 2;
        st->seg_rects.push_back({sx, sy, sx + total_w, sy + seg_h});
        int x = sx + pad_x, ih = seg_h - pad_y * 2;
        for (const auto& [txt, id] : btns) { mk_btn(hwnd, txt, x, sy + pad_y, item_w, ih, id, f_small); x += item_w + gap_s; }
        cur_y += row_h;
      };

      // Row 1: 界面主题 (右侧圆点，名称在圆点左侧)
      begin_row(tr(L"界面主题", L"Theme"));
      {
        int dot_sz = S(26), dot_gap = S(4), sep_gap_l = S(8), sep_gap_r = S(9);
        int dots_w = 6 * dot_sz + 4 * dot_gap + sep_gap_l + 1 + sep_gap_r;
        int dx = ctrl_right - dots_w, dy = cur_y + (row_h - dot_sz) / 2;
        for (int id : {kIdAboutThemeRed, kIdAboutThemeGreen, kIdAboutThemePaper}) {
          mk_btn(hwnd, L"", dx, dy, dot_sz, dot_sz, id, f_small);
          dx += dot_sz + (id == kIdAboutThemePaper ? sep_gap_l : dot_gap);
        }
        st->theme_sep_rc = {dx, cur_y + S(11), dx + 1, cur_y + row_h - S(11)};
        dx += 1 + sep_gap_r;
        st->btn_mode_light = mk_btn(hwnd, L"", dx, dy, dot_sz, dot_sz, kIdAboutThemeLight, f_small); dx += dot_sz + dot_gap;
        st->btn_mode_dark = mk_btn(hwnd, L"", dx, dy, dot_sz, dot_sz, kIdAboutThemeDark, f_small); dx += dot_sz + dot_gap;
        st->btn_mode_auto = mk_btn(hwnd, L"", dx, dy, dot_sz, dot_sz, kIdAboutThemeAuto, f_small);
      }
      cur_y += row_h;

      add_seg_row_r(tr(L"关闭行为", L"Close Button"), S(74), {{tr(L"智能关闭", L"Smart"), kIdAboutCloseSmart}, {tr(L"总是托盘", L"Tray"), kIdAboutCloseTray}, {tr(L"直接退出", L"Exit"), kIdAboutCloseExit}});
      add_seg_row_r(tr(L"播放音质", L"Quality"), S(60), {{tr(L"标准", L"Standard"), kIdAboutQualStd}, {tr(L"极高", L"High"), kIdAboutQualHigh}, {tr(L"无损", L"Lossless"), kIdAboutQualLossless}});
      bool can_edit = !st->summary.read_only;
      add_row_btns_r(tr(L"动态音源", L"Sources"), btn_w, act_gap, {{tr(L"管理", L"Manage"), kIdAboutSrcManage, can_edit}, {tr(L"迁移", L"Transfer"), kIdAboutSrcTransfer, can_edit}});
      if (!st->summary.vip_sources().empty()) {
        add_row_btns_r(tr(L"平台账号", L"Accounts"), btn_w, act_gap, {{can_edit ? tr(L"管理", L"Manage") : tr(L"查看", L"View"), kIdAboutVipManage, true}, {tr(L"迁移", L"Transfer"), kIdAboutVipTransfer, can_edit}});
      }
      add_row_btns_r(tr(L"用户数据", L"User Data"), btn_w, act_gap, {{tr(L"清除", L"Clear"), kIdAboutUserClear, true}, {tr(L"迁移", L"Transfer"), kIdAboutUserTransfer, true}});

      bool is_rem = st->summary.is_remote();
      begin_row(tr(L"核心服务", L"Core Service"));
      {
        int sw_x = ctrl_right - btn_w;
        int left_right = sw_x - act_gap;
        if (is_rem) {
          st->btn_copy_core = mk_link_r(format_core_url_label(st->summary).c_str(), ctrl_x, py(), std::max(S(60), left_right - ctrl_x), btn_h, kIdAboutCopyCore, f_mono_link ? f_mono_link : f_link);
        } else {
          mk_static(hwnd, *st, tr(L"内置核心", L"Built-in"), ctrl_x, cur_y + (row_h - S(20)) / 2, std::max(S(60), left_right - ctrl_x), S(20), f_body, true, false, SS_RIGHT | SS_CENTERIMAGE | SS_ENDELLIPSIS);
        }
        mk_btn(hwnd, tr(L"切换", L"Switch"), sw_x, py(), btn_w, btn_h, kIdAboutSwitchCore, f_small);
      }
      cur_y += row_h;

      if (is_rem) {
        begin_row(tr(L"服务代理", L"Server Proxy"));
        st->btn_proxy = mk_btn(hwnd, st->cur_proxy ? tr(L"开启", L"On") : tr(L"关闭", L"Off"), ctrl_right - btn_w, py(), btn_w, btn_h, kIdAboutProxyToggle, f_small);
        cur_y += row_h;
      } else {
        begin_row(tr(L"曲库目录", L"Music Folder"));
        std::wstring dir_str = st->summary.root_dir.empty() ? tr(L"未设置", L"Not set") : utf8_to_wide(st->summary.root_dir);
        st->lbl_music_dir = mk_static(hwnd, *st, dir_str.c_str(), ctrl_x, cur_y + (row_h - S(20)) / 2, ctrl_w - btn_w - act_gap, S(20), f_small, true, false, SS_RIGHT | SS_CENTERIMAGE | SS_PATHELLIPSIS);
        mk_btn(hwnd, tr(L"切换", L"Switch"), ctrl_right - btn_w, py(), btn_w, btn_h, kIdAboutPickDir, f_small);
        cur_y += row_h;
      }

      begin_row(tr(L"检查更新", L"Check Updates"));
      {
        int chk_x = ctrl_right - btn_w;
        int auto_x = chk_x - act_gap - btn_w;
        std::wstring chk_lbl = st->has_available_update ? format_version(st->available_version) : std::wstring(tr(L"检查", L"Check"));
        if (auto_x - act_gap - ctrl_x > S(30)) {
          st->lbl_check_status = mk_static(hwnd, *st, L"", ctrl_x, cur_y + (row_h - S(20)) / 2, (auto_x - act_gap) - ctrl_x, S(20), f_small, true, true, SS_RIGHT | SS_CENTERIMAGE | SS_ENDELLIPSIS);
        }
        mk_btn(hwnd, tr(L"自动", L"Auto"), auto_x, py(), btn_w, btn_h, kIdAboutAutoUpdate, f_small);
        st->btn_check_update = mk_btn(hwnd, chk_lbl.c_str(), chk_x, py(), btn_w, btn_h, kIdAboutCheckUpdate, f_small);
      }
      cur_y += row_h;
      st->card_rects.push_back({pad, card1_top, pad + card_w, cur_y});
      y = cur_y + S(16);

      if (!st->info_rows.empty()) {
        mk_static(hwnd, *st, tr(L"应用信息", L"App Info"), pad + S(2), y, card_w, S(18), f_sec, false, true);
        y += S(22);
        int card2_top = y, info_rh = S(36), iy = card2_top;
        int info_lbl_w = S(142), info_val_x = rx + info_lbl_w + S(8), info_val_w = ctrl_right - info_val_x;
        for (size_t i = 0; i < st->info_rows.size(); ++i) {
          if (i > 0) st->sep_rects.push_back({rx, iy, ctrl_right, iy + 1});
          const auto& r = st->info_rows[i];
          mk_static(hwnd, *st, r.key.c_str(), rx, iy + (info_rh - S(18)) / 2, info_lbl_w, S(18), f_small, true, true, SS_CENTERIMAGE);
          if (!r.url.empty() && is_http_url(r.url.c_str())) mk_link_r((r.val + L" ↗").c_str(), info_val_x, iy + (info_rh - S(22)) / 2, info_val_w, S(22), kIdAboutInfoLinkBase + static_cast<int>(i), f_mono_link ? f_mono_link : f_link);
          else mk_static(hwnd, *st, r.val.c_str(), info_val_x, iy + (info_rh - S(18)) / 2, info_val_w, S(18), f_mono ? f_mono : f_small, true, false, SS_RIGHT | SS_CENTERIMAGE | SS_ENDELLIPSIS);
          iy += info_rh;
        }
        st->card_rects.push_back({pad, card2_top, pad + card_w, iy});
        y = iy + S(16);
      }

      // Section 3: 快捷按键（2 列 × 4 行，与 Linux / Web 对齐）
      {
        mk_static(hwnd, *st, tr(L"快捷按键", L"Shortcuts"), pad + S(2), y, card_w, S(18), f_sec, false, true);
        y += S(22);
        int card3_top = y, k_rh = S(34), ky = card3_top;
        int col_gap = S(18);
        int col_w = (ctrl_right - rx - col_gap) / 2;
        static constexpr struct { const wchar_t* zh; const wchar_t* en; const wchar_t* key; } kKeys[8] = {
            {L"播放 / 暂停", L"Play / Pause", L"Space"},
            {L"上首 / 下首", L"Prev / Next", L"← / →"},
            {L"快退 / 快进", L"Seek", L"Shift+←/→"},
            {L"音量 / 静音", L"Volume / Mute", L"Ctrl+↑↓ / M"},
            {L"歌词 / 队列", L"Lyrics / Queue", L"L / Q"},
            {L"收藏 / 信息", L"Favorite / Info", L"F / I"},
            {L"切页 / 搜索", L"Tabs / Search", L"Ctrl+1–5 / /"},
            {L"设置 / 返回", L"Settings / Back", L"Ctrl+, / Esc"},
        };
        for (int row = 0; row < 4; ++row) {
          if (row > 0) st->sep_rects.push_back({rx, ky, ctrl_right, ky + 1});
          for (int col = 0; col < 2; ++col) {
            const auto& k = kKeys[row * 2 + col];
            int cx = rx + col * (col_w + col_gap);
            int key_w = S(96);
            int desc_w = std::max(S(60), col_w - key_w - S(6));
            mk_static(hwnd, *st, tr(k.zh, k.en), cx, ky + (k_rh - S(18)) / 2, desc_w, S(18), f_small, true, true, SS_CENTERIMAGE | SS_ENDELLIPSIS);
            mk_static(hwnd, *st, k.key, cx + col_w - key_w, ky + (k_rh - S(18)) / 2, key_w, S(18), f_mono ? f_mono : f_small, true, false, SS_RIGHT | SS_CENTERIMAGE);
          }
          ky += k_rh;
        }
        st->sep_rects.push_back({rx + col_w + col_gap / 2, card3_top + S(8), rx + col_w + col_gap / 2 + 1, ky - S(8)});
        st->card_rects.push_back({pad, card3_top, pad + card_w, ky});
        y = ky + S(18);
      }

      st->content_h = y + S(4);

      RECT work = monitor_work_rect(hwnd);
      int max_view = std::max<int>(S(360), static_cast<int>((work.bottom - work.top) * 0.80));
      st->view_h = std::min<int>(st->content_h, max_view);
      fit_dialog_height(hwnd, st->view_h, true, false);
      st->sb_on_scroll = [s = st.get()](HWND h, int ny) { about_scroll_to(h, s, ny); };
      st->update_overlay_sb(hwnd, st->content_h, st->view_h, 0, 0, false);
      BOOL en = (st->cur_theme == "paper") ? FALSE : TRUE;
      for (HWND b : {st->btn_mode_light, st->btn_mode_dark, st->btn_mode_auto}) if (b) EnableWindow(b, en);
      return 0;
    }
    case WM_PAINT: {
      BufferedPaint bp(hwnd, *st);
      HDC hdc = bp.dc();
      for (const auto& r : st->card_rects) draw_round_box(hdc, r, st->S(16), st->tg.card, st->tg.border, 1.0f);
      for (const auto& s : st->sep_rects) FillRect(hdc, &s, st->tg.br_border);
      for (const auto& sr : st->seg_rects) { COLORREF tbg = seg_track_bg(st->tg, true); draw_round_box(hdc, sr, (sr.bottom - sr.top) / 2, tbg, tbg, 0); }
      if (st->theme_sep_rc.right > st->theme_sep_rc.left) FillRect(hdc, &st->theme_sep_rc, st->tg.br_border);
      return 0;
    }
    case WM_DRAWITEM:
      if (lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp); int id = static_cast<int>(dis->CtlID);
        std::string fam = about_theme_family(st->cur_theme); int mode = about_theme_mode(st->cur_theme);
        if (id >= kIdAboutThemeRed && id <= kIdAboutThemeAuto) {
          static constexpr COLORREF kSw[6][2] = {{RGB(250, 35, 59), RGB(250, 35, 59)}, {RGB(24, 184, 106), RGB(24, 184, 106)},
              {RGB(241, 235, 224), RGB(154, 74, 26)}, {RGB(250, 250, 252), RGB(236, 238, 242)}, {RGB(24, 24, 29), RGB(12, 12, 16)}, {RGB(248, 248, 250), RGB(24, 24, 29)}};
          int idx = id - kIdAboutThemeRed;
          bool act = (idx == 0 && fam == "red") || (idx == 1 && fam == "green") || (idx == 2 && fam == "paper") || (idx >= 3 && fam != "paper" && mode == idx - 3);
          draw_theme_swatch(dis, st->tg, kSw[idx][0], kSw[idx][1], act, st->dpi, true); return TRUE;
        }
        if (id == kIdAboutCheckUpdate) {
          if (st->checking_update) draw_themed_button_spinner(dis, st->tg, st->dpi, st->check_spin_frame, true);
          else if (st->has_available_update) draw_themed_button(dis, st->tg, BtnStyle::Pill, st->dpi, true, true);
          else draw_themed_button(dis, st->tg, BtnStyle::Secondary, st->dpi, false, true, BtnIcon::Refresh);
          return TRUE;
        }
        if (id >= kIdAboutQualStd && id <= kIdAboutQualLossless) {
          draw_seg_item(dis, st->tg, st->dpi, st->cur_quality == (id == kIdAboutQualStd ? AudioQuality::Standard : (id == kIdAboutQualHigh ? AudioQuality::High : AudioQuality::Lossless)), seg_track_bg(st->tg, true), false); return TRUE;
        }
        if (id >= kIdAboutCloseSmart && id <= kIdAboutCloseExit) {
          draw_seg_item(dis, st->tg, st->dpi, st->cur_close == (id == kIdAboutCloseSmart ? CloseBehavior::Smart : (id == kIdAboutCloseTray ? CloseBehavior::MinimizeToTray : CloseBehavior::Exit)), seg_track_bg(st->tg, true), false); return TRUE;
        }
        if (id == kIdAboutProxyToggle) { draw_themed_button(dis, st->tg, BtnStyle::Proxy, st->dpi, st->cur_proxy, true); return TRUE; }
        if (id == kIdAboutAutoUpdate) { draw_themed_button(dis, st->tg, BtnStyle::Proxy, st->dpi, st->cur_auto_check_update, true); return TRUE; }
        if (id == kIdAboutUserClear) { draw_themed_button(dis, st->tg, BtnStyle::Danger, st->dpi, false, true, BtnIcon::Trash); return TRUE; }
        if (id == kIdAboutSrcManage) { draw_themed_button(dis, st->tg, BtnStyle::Secondary, st->dpi, false, true, BtnIcon::Sliders); return TRUE; }
        if (id == kIdAboutVipManage) { draw_themed_button(dis, st->tg, BtnStyle::Secondary, st->dpi, false, true, BtnIcon::User); return TRUE; }
        if (id == kIdAboutSrcTransfer || id == kIdAboutVipTransfer || id == kIdAboutUserTransfer) {
          draw_themed_button(dis, st->tg, BtnStyle::Secondary, st->dpi, false, true, BtnIcon::QrCode); return TRUE;
        }
        if (id == kIdAboutSwitchCore) { draw_themed_button(dis, st->tg, BtnStyle::Secondary, st->dpi, false, true, BtnIcon::Switch); return TRUE; }
        if (id == kIdAboutPickDir) { draw_themed_button(dis, st->tg, BtnStyle::Secondary, st->dpi, false, true, BtnIcon::Folder); return TRUE; }
        if (id == kIdAboutCopyCore || id >= kIdAboutInfoLinkBase) { draw_themed_button(dis, st->tg, BtnStyle::Link, st->dpi, false, true); return TRUE; }
        draw_themed_button(dis, st->tg, id == IDCANCEL ? BtnStyle::Primary : BtnStyle::Secondary, st->dpi, false, id != IDCANCEL);
        return TRUE;
      }
      break;
    case WM_MOUSEWHEEL:
    case WM_VSCROLL:
      if (st->content_h > st->view_h) { about_scroll_to(hwnd, st.get(), compute_vscroll_pos(hwnd, msg, wp, st->scroll_y, st->content_h, st->view_h, st->dpi, 40)); return 0; }
      break;
    case WM_TIMER:
      if (wp == kTimerAboutCopyReset) {
        KillTimer(hwnd, kTimerAboutCopyReset); st->copied_core_hint = false;
        if (st->btn_copy_core && st->summary.is_remote()) set_text_redraw(st->btn_copy_core, format_core_url_label(st->summary).c_str());
        return 0;
      }
      if (wp == kTimerAboutCheckSpin) {
        if (!st->checking_update) { KillTimer(hwnd, kTimerAboutCheckSpin); return 0; }
        st->check_spin_frame = (st->check_spin_frame + 1) % 8;
        if (st->btn_check_update) InvalidateRect(st->btn_check_update, nullptr, FALSE);
        return 0;
      }
      break;
    case kMsgAboutCheckDone: {
      KillTimer(hwnd, kTimerAboutCheckSpin); st->checking_update = false;
      bool ok = false; UpdateInfo info; std::string err;
      { std::lock_guard<std::mutex> lk(st->check_mu); ok = st->check_ok; info = st->check_result; err = st->check_err; }
      st->has_available_update = ok && info.has_update && !info.latest_version.empty();
      st->available_version = st->has_available_update ? info.latest_version : "";
      st->available_update_info = st->has_available_update ? info : UpdateInfo{};
      if (st->btn_check_update) {
        std::wstring lbl = st->has_available_update ? format_version(st->available_version) : std::wstring(tr(L"检查", L"Check"));
        SetWindowTextW(st->btn_check_update, lbl.c_str());
        EnableWindow(st->btn_check_update, TRUE); InvalidateRect(st->btn_check_update, nullptr, FALSE);
      }
      if (st->on_update_checked) st->on_update_checked(ok, info, err);
      if (st->has_available_update) {
        st->check_status_err = false;
        set_text_redraw(st->lbl_check_status, L"", FALSE);
        auto act = show_update_dialog(hwnd, info);
        if (act == UpdateDialogAction::IgnoreVersion) {
          if (st->on_live_cmd) st->on_live_cmd(hwnd, L"ignore_update:" + utf8_to_wide(info.latest_version));
          st->has_available_update = false; st->available_version.clear(); st->available_update_info = {};
          if (st->btn_check_update) { set_text_redraw(st->btn_check_update, tr(L"检查", L"Check"), FALSE); }
          set_text_redraw(st->lbl_check_status, tr(L"已忽略此版本", L"Ignored"), FALSE);
        } else if (act == UpdateDialogAction::AppliedAndRestart) {
          st->action = AboutAction::Command; st->clicked_cmd = L"update_restarting"; st->close_now(hwnd);
        }
      } else if (ok) {
        st->check_status_err = false;
        set_text_redraw(st->lbl_check_status, tr(L"已是最新版本", L"Up to date"), FALSE);
      } else {
        st->check_status_err = true;
        set_text_redraw(st->lbl_check_status, tr(L"检查失败", L"Check failed"), FALSE);
      }
      return 0;
    }
    case WM_COMMAND: {
      int id = LOWORD(wp);
      if (id == IDCANCEL) { st->action = AboutAction::Close; st->close_now(hwnd); return 0; }
      if (id == kIdAboutSwitchCore) {
        if (st->on_live_cmd && st->on_live_cmd(hwnd, L"switch_core")) return 0;
        st->action = AboutAction::SwitchCore; st->close_now(hwnd); return 0;
      }
      if (id >= kIdAboutInfoLinkBase && id < kIdAboutInfoLinkBase + static_cast<int>(st->info_rows.size())) {
        open_http_url(hwnd, st->info_rows[static_cast<size_t>(id - kIdAboutInfoLinkBase)].url); return 0;
      }
      if (id == kIdAboutCheckUpdate) {
        if (st->has_available_update && !st->available_update_info.latest_version.empty()) {
          auto act = show_update_dialog(hwnd, st->available_update_info);
          if (act == UpdateDialogAction::IgnoreVersion) {
            if (st->on_live_cmd) st->on_live_cmd(hwnd, L"ignore_update:" + utf8_to_wide(st->available_update_info.latest_version));
            st->has_available_update = false; st->available_version.clear(); st->available_update_info = {};
            if (st->btn_check_update) set_text_redraw(st->btn_check_update, tr(L"检查", L"Check"), FALSE);
            st->check_status_err = false; set_text_redraw(st->lbl_check_status, tr(L"已忽略此版本", L"Ignored"), FALSE);
          } else if (act == UpdateDialogAction::AppliedAndRestart) {
            st->action = AboutAction::Command; st->clicked_cmd = L"update_restarting"; st->close_now(hwnd);
          }
          return 0;
        }
        if (st->checking_update) return 0;
        st->checking_update = true; st->check_spin_frame = 0;
        st->check_status_err = false; set_text_redraw(st->lbl_check_status, L"", FALSE);
        if (st->btn_check_update) { EnableWindow(st->btn_check_update, FALSE); InvalidateRect(st->btn_check_update, nullptr, FALSE); }
        SetTimer(hwnd, kTimerAboutCheckSpin, 70, nullptr);
        std::thread([hwnd, st]() {
          MuzikoClient cli; UpdateInfo info; std::string err; bool ok = cli.check_update(true, info, err);
          if (!st->alive.load()) return;
          { std::lock_guard<std::mutex> lk(st->check_mu); st->check_ok = ok; st->check_result = std::move(info); st->check_err = std::move(err); }
          if (st->alive.load() && IsWindow(hwnd)) PostMessageW(hwnd, kMsgAboutCheckDone, 0, 0);
        }).detach();
        return 0;
      }
      static constexpr std::pair<int, const wchar_t*> kCmds[] = {
          {kIdAboutThemeRed, L"theme:fam_red"}, {kIdAboutThemeGreen, L"theme:fam_green"}, {kIdAboutThemePaper, L"theme:paper"},
          {kIdAboutThemeLight, L"theme:mode_light"}, {kIdAboutThemeDark, L"theme:mode_dark"}, {kIdAboutThemeAuto, L"theme:mode_auto"},
          {kIdAboutQualStd, L"qual:standard"}, {kIdAboutQualHigh, L"qual:high"}, {kIdAboutQualLossless, L"qual:lossless"},
          {kIdAboutCloseSmart, L"close:smart"}, {kIdAboutCloseTray, L"close:tray"}, {kIdAboutCloseExit, L"close:exit"},
          {kIdAboutSrcManage, L"src_sw"}, {kIdAboutSrcTransfer, L"tf:sources"}, {kIdAboutVipManage, L"vip"}, {kIdAboutVipTransfer, L"tf:vip"},
          {kIdAboutUserClear, L"clear"}, {kIdAboutUserTransfer, L"tf:user"}, {kIdAboutCopyCore, L"copy_core"}, {kIdAboutPickDir, L"pick_dir"},
          {kIdAboutProxyToggle, L"proxy"}, {kIdAboutCheckUpdate, L"check_update"},
      };
      std::wstring cmd = (id == kIdAboutAutoUpdate) ? (st->cur_auto_check_update ? L"auto_update:off" : L"auto_update:on") : L"";
      if (cmd.empty()) for (const auto& [cid, cstr] : kCmds) if (cid == id) { cmd = cstr; break; }
      if (cmd.empty()) break;
      if (st->on_live_cmd && st->on_live_cmd(hwnd, cmd)) {
        std::string fam = about_theme_family(st->cur_theme); int mode = about_theme_mode(st->cur_theme); bool theme_changed = false;
        switch (id) {
          case kIdAboutThemeRed: st->cur_theme = compose_theme_name("red", fam == "paper" ? 2 : mode); theme_changed = true; break;
          case kIdAboutThemeGreen: st->cur_theme = compose_theme_name("green", fam == "paper" ? 2 : mode); theme_changed = true; break;
          case kIdAboutThemePaper: st->cur_theme = "paper"; theme_changed = true; break;
          case kIdAboutThemeLight: case kIdAboutThemeDark: case kIdAboutThemeAuto:
            if (fam != "paper") { st->cur_theme = compose_theme_name(fam, id - kIdAboutThemeLight); theme_changed = true; } break;
          case kIdAboutQualStd: st->cur_quality = AudioQuality::Standard; break;
          case kIdAboutQualHigh: st->cur_quality = AudioQuality::High; break;
          case kIdAboutQualLossless: st->cur_quality = AudioQuality::Lossless; break;
          case kIdAboutCloseSmart: st->cur_close = CloseBehavior::Smart; break;
          case kIdAboutCloseTray: st->cur_close = CloseBehavior::MinimizeToTray; break;
          case kIdAboutCloseExit: st->cur_close = CloseBehavior::Exit; break;
          case kIdAboutProxyToggle:
            st->cur_proxy = !st->cur_proxy;
            if (st->btn_proxy) set_text_redraw(st->btn_proxy, st->cur_proxy ? tr(L"开启", L"On") : tr(L"关闭", L"Off"), FALSE);
            break;
          case kIdAboutAutoUpdate: st->cur_auto_check_update = !st->cur_auto_check_update; break;
          case kIdAboutCopyCore:
            if (st->btn_copy_core) { st->copied_core_hint = true; set_text_redraw(st->btn_copy_core, tr(L"已复制服务地址 ✓", L"Copied URL ✓"), FALSE); SetTimer(hwnd, kTimerAboutCopyReset, 1400, nullptr); }
            break;
          case kIdAboutPickDir:
            if (st->live_summary) {
              st->summary.root_dir = st->live_summary->root_dir;
              std::wstring dir_str = st->summary.root_dir.empty() ? tr(L"未设置", L"Not set") : utf8_to_wide(st->summary.root_dir);
              set_text_redraw(st->lbl_music_dir, dir_str.c_str(), FALSE);
            }
            break;
          default: break;
        }
        if (theme_changed) {
          ThemePalette pal = resolve_theme(st->cur_theme); set_dialog_theme(pal); st->tg.rebuild(pal);
          about_sync_theme_controls(hwnd, st.get());
        } else {
          if (id >= kIdAboutQualStd && id <= kIdAboutQualLossless) {
            for (int cid : {kIdAboutQualStd, kIdAboutQualHigh, kIdAboutQualLossless}) if (HWND c = GetDlgItem(hwnd, cid)) InvalidateRect(c, nullptr, FALSE);
          } else if (id >= kIdAboutCloseSmart && id <= kIdAboutCloseExit) {
            for (int cid : {kIdAboutCloseSmart, kIdAboutCloseTray, kIdAboutCloseExit}) if (HWND c = GetDlgItem(hwnd, cid)) InvalidateRect(c, nullptr, FALSE);
          } else if (HWND c = GetDlgItem(hwnd, id)) {
            InvalidateRect(c, nullptr, FALSE);
          }
        }
        return 0;
      }
      st->clicked_cmd = cmd; st->action = AboutAction::Command; st->close_now(hwnd); return 0;
    }
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

// ============================================================================
// 主题化「加入歌单」&「曲目详情」弹窗
// ============================================================================

constexpr int kIdAddPlEdit = 7001, kIdAddPlCreate = 7002, kIdAddPlList = 7003;

struct AddToPlaylistState : DialogBase {
  TrackItem track;
  std::vector<PlaylistInfo> playlists;
  std::vector<bool> contains_track;
  AddToPlaylistResult result;
  RECT edit_box_rc{};
  bool edit_focused = false;
  HFONT font_body = nullptr, font_small = nullptr;
  HWND hwnd_edit = nullptr, hwnd_create = nullptr, hwnd_list = nullptr;
};

LRESULT add_pl_msg(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, const std::shared_ptr<AddToPlaylistState>& st) {
  switch (msg) {
    case WM_CREATE: {
      st->init_theme(hwnd);
      auto S = [&](int d) { return st->S(d); };
      st->font_body = st->fonts.add(13, st->dpi, FW_MEDIUM); st->font_small = st->fonts.add(12, st->dpi);
      RECT cli{}; GetClientRect(hwnd, &cli);
      int cw = cli.right - cli.left, ch = cli.bottom - cli.top, pad = S(20), iw = cw - pad * 2, y = S(14);
      std::wstring wtitle = utf8_to_wide(st->track.title);
      std::wstring tdesc = st->playlists.empty()
          ? (std::wstring(tr(L"输入新歌单名称，创建并将「", L"Enter a playlist name to create and add \"")) + wtitle + tr(L"」加入", L"\""))
          : (std::wstring(tr(L"选择已有歌单，或输入新名称创建并将「", L"Pick a playlist or enter a name to add \"")) + wtitle + tr(L"」加入", L"\""));
      mk_static(hwnd, *st, tdesc.c_str(), pad, y, iw, S(34), st->font_small, false, true); y += S(40);
      int btn_h = S(34), edit_h = S(36), gap = S(12), by = ch - S(18) - btn_h, edit_y = by - gap - edit_h;
      if (!st->playlists.empty()) {
        int list_h = std::max(S(60), edit_y - y - S(12));
        st->hwnd_list = mk_ctrl(hwnd, L"LISTBOX", L"", WS_TABSTOP | WS_VSCROLL | WS_BORDER | LBS_OWNERDRAWFIXED | LBS_NOTIFY | LBS_NOINTEGRALHEIGHT, pad, y, iw, list_h, st->font_body, kIdAddPlList);
        SendMessageW(st->hwnd_list, LB_SETITEMHEIGHT, 0, S(48));
        for (size_t i = 0; i < st->playlists.size(); ++i) SendMessageW(st->hwnd_list, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(L""));
      }
      st->edit_box_rc = {pad, edit_y, pad + iw, edit_y + edit_h};
      st->hwnd_edit = mk_centered_single_edit(hwnd, L"", st->edit_box_rc, st->font_body, st->dpi, kIdAddPlEdit);
      SendMessageW(st->hwnd_edit, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(tr(L"新歌单名称", L"New playlist name")));
      int bw_create = S(104), bw_cancel = S(80);
      mk_btn(hwnd, tr(L"取消", L"Cancel"), pad + iw - bw_create - S(8) - bw_cancel, by, bw_cancel, btn_h, IDCANCEL, st->font_body);
      st->hwnd_create = mk_btn(hwnd, tr(L"新建并加入", L"Create & Add"), pad + iw - bw_create, by, bw_create, btn_h, kIdAddPlCreate, st->font_body);
      EnableWindow(st->hwnd_create, FALSE);
      SetFocus(st->hwnd_edit);
      return 0;
    }
    case WM_PAINT: {
      BufferedPaint bp(hwnd, *st);
      paint_input_box(bp.dc(), st->edit_box_rc, st->tg, st->dpi, st->edit_focused);
      return 0;
    }
    case WM_LBUTTONDOWN:
      if (PtInRect(&st->edit_box_rc, {static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))})) {
        SetFocus(st->hwnd_edit);
        return 0;
      }
      break;
    case WM_MEASUREITEM:
      if (lp && reinterpret_cast<MEASUREITEMSTRUCT*>(lp)->CtlID == kIdAddPlList) { reinterpret_cast<MEASUREITEMSTRUCT*>(lp)->itemHeight = static_cast<UINT>(st->S(48)); return TRUE; }
      break;
    case WM_DRAWITEM:
      if (lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp);
        if (dis->CtlID == kIdAddPlList) {
          if (dis->itemID == static_cast<UINT>(-1) || dis->itemID >= st->playlists.size()) return TRUE;
          HDC hdc = dis->hDC; RECT rc = dis->rcItem; bool sel = (dis->itemState & ODS_SELECTED) != 0;
          FillRect(hdc, &rc, sel ? st->tg.br_hover : st->tg.br_surface);
          const auto& pl = st->playlists[dis->itemID];
          bool has_it = dis->itemID < st->contains_track.size() && st->contains_track[dis->itemID];
          int px = st->S(12);
          std::wstring sub_str = (has_it ? std::wstring(tr(L"已在歌单 · ", L"Added · ")) : L"") + std::to_wstring(pl.items.size()) + tr(L" 首曲目", L" tracks");
          std::wstring act_str = tr(L"加入", L"Add");
          SetBkMode(hdc, TRANSPARENT);
          HGDIOBJ old_f = SelectObject(hdc, st->font_small);
          RECT r_act = rc; r_act.right -= px; SetTextColor(hdc, st->tg.accent);
          RECT calc = r_act; DrawTextW(hdc, act_str.c_str(), -1, &calc, DT_CALCRECT | DT_SINGLELINE | DT_NOPREFIX);
          DrawTextW(hdc, act_str.c_str(), -1, &r_act, DT_RIGHT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
          int right_lim = rc.right - px - (calc.right - calc.left) - st->S(10);
          SelectObject(hdc, st->font_body); SetTextColor(hdc, st->tg.text);
          RECT r_name{rc.left + px, rc.top + st->S(6), right_lim, rc.top + st->S(26)};
          std::wstring wname = utf8_to_wide(pl.name);
          DrawTextW(hdc, wname.c_str(), -1, &r_name, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
          SelectObject(hdc, st->font_small); SetTextColor(hdc, has_it ? st->tg.accent : st->tg.text_sec);
          RECT r_sub{rc.left + px, rc.top + st->S(26), right_lim, rc.bottom - st->S(5)};
          DrawTextW(hdc, sub_str.c_str(), -1, &r_sub, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
          SelectObject(hdc, old_f);
          RECT sep{rc.left + px, rc.bottom - 1, rc.right - px, rc.bottom}; FillRect(hdc, &sep, st->tg.br_border);
          return TRUE;
        }
        draw_themed_button(dis, st->tg, dis->CtlID == kIdAddPlCreate ? BtnStyle::Primary : BtnStyle::Secondary, st->dpi);
        return TRUE;
      }
      break;
    case WM_COMMAND: {
      int id = LOWORD(wp), code = HIWORD(wp);
      if (id == kIdAddPlEdit && (code == EN_SETFOCUS || code == EN_KILLFOCUS)) {
        st->edit_focused = (code == EN_SETFOCUS);
        InvalidateRect(hwnd, &st->edit_box_rc, FALSE);
        return 0;
      }
      if (id == kIdAddPlEdit && code == EN_CHANGE) { EnableWindow(st->hwnd_create, has_non_space(read_edit_text(st->hwnd_edit)) ? TRUE : FALSE); InvalidateRect(st->hwnd_create, nullptr, FALSE); return 0; }
      if (id == kIdAddPlCreate) {
        std::string name = trim_ascii_ws(wide_to_utf8(read_edit_text(st->hwnd_edit)));
        if (!name.empty()) { st->result = {true, true, {}, std::move(name)}; st->close_now(hwnd); }
        return 0;
      }
      if (id == kIdAddPlList && (code == LBN_SELCHANGE || code == LBN_DBLCLK)) {
        LRESULT sel = SendMessageW(st->hwnd_list, LB_GETCURSEL, 0, 0);
        if (sel != LB_ERR && static_cast<size_t>(sel) < st->playlists.size()) { st->result = {true, false, st->playlists[static_cast<size_t>(sel)].id, {}}; st->close_now(hwnd); }
        return 0;
      }
      if (id == IDCANCEL) { st->close_now(hwnd); return 0; }
      break;
    }
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

constexpr UINT kMsgTrackInfoOrigin = WM_APP + 72;
constexpr UINT_PTR kTimerTrackInfoCopied = 712;
constexpr int kIdTrackInfoCopyAll = 7101;

struct TrackInfoRow { std::wstring label, value_w; std::string value_utf8; bool copyable = true, is_origin_placeholder = false; RECT rc{}; };

struct TrackInfoState : DialogBase {
  TrackItem track;
  TrackInfoOptions opts;
  std::vector<TrackInfoRow> rows;
  int hover_idx = -1, scroll_y = 0, content_h = 0;
  RECT list_rc{};
  HFONT font_body = nullptr, font_small = nullptr;
  HWND lbl_hint = nullptr;
  std::mutex mu;
  std::string pending_origin;
  void on_destroy(HWND hwnd) override { KillTimer(hwnd, kTimerTrackInfoCopied); }
};

void track_info_layout_rows(HWND hwnd, TrackInfoState* st) {
  int lbl_w = st->S(86), pad_x = st->S(14), val_w = std::max<int>(st->S(120), (st->list_rc.right - st->list_rc.left) - pad_x * 2 - lbl_w - st->S(10)), y = 0;
  HDC hdc = GetDC(hwnd); HGDIOBJ old_f = hdc ? SelectObject(hdc, st->font_body) : nullptr;
  for (auto& r : st->rows) {
    int h = st->S(34);
    if (hdc) { RECT calc{0, 0, val_w, 0}; DrawTextW(hdc, r.value_w.c_str(), -1, &calc, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX); h = std::clamp<int>(calc.bottom + st->S(16), st->S(34), st->S(96)); }
    r.rc = {st->list_rc.left, y, st->list_rc.right, y + h}; y += h;
  }
  if (hdc) { if (old_f) SelectObject(hdc, old_f); ReleaseDC(hwnd, hdc); }
  st->content_h = y;
  int view_h = st->list_rc.bottom - st->list_rc.top;
  st->scroll_y = std::clamp(st->scroll_y, 0, std::max<int>(0, st->content_h - view_h));
  st->update_overlay_sb(hwnd, st->content_h, view_h, st->scroll_y, st->list_rc.top, false);
}

int track_info_hit_row(const TrackInfoState* st, POINT pt) {
  if (!PtInRect(&st->list_rc, pt)) return -1;
  int rel_y = (pt.y - st->list_rc.top) + st->scroll_y;
  for (size_t i = 0; i < st->rows.size(); ++i) if (rel_y >= st->rows[i].rc.top && rel_y < st->rows[i].rc.bottom) return static_cast<int>(i);
  return -1;
}

void track_info_do_copy(HWND hwnd, TrackInfoState* st, const std::string& utf8, const std::wstring& feedback) {
  if (utf8.empty()) return;
  if (st->opts.on_copy) st->opts.on_copy(utf8); else copy_utf8_to_clipboard(hwnd, utf8);
  set_text_redraw(st->lbl_hint, feedback.c_str(), FALSE);
  SetTimer(hwnd, kTimerTrackInfoCopied, 1500, nullptr);
}

LRESULT track_info_msg(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, const std::shared_ptr<TrackInfoState>& st) {
  switch (msg) {
    case WM_CREATE: {
      st->init_theme(hwnd);
      auto S = [&](int d) { return st->S(d); };
      st->font_body = st->fonts.add(13, st->dpi); st->font_small = st->fonts.add(12, st->dpi);
      RECT cli{}; GetClientRect(hwnd, &cli);
      int cw = cli.right - cli.left, ch = cli.bottom - cli.top, pad = S(18), bh = S(34);
      st->lbl_hint = mk_static(hwnd, *st, tr(L"点击任意行复制内容，或点击底部「复制全部」", L"Click any row to copy, or click \"Copy All\" below"),
                               pad, S(12), cw - pad * 2, S(20), st->font_small, false, true, SS_ENDELLIPSIS);
      st->list_rc = {pad, S(38), cw - pad, ch - S(16) - bh - S(12)};
      int bw_copy = S(108), by = ch - S(16) - bh;
      HWND btn_copy = mk_btn(hwnd, tr(L"复制全部", L"Copy All"), cw - pad - bw_copy, by, bw_copy, bh, kIdTrackInfoCopyAll, st->font_body);
      st->sb_on_scroll = [s = st.get()](HWND h, int ny) {
        s->scroll_y = ny;
        s->update_overlay_sb(h, s->content_h, s->list_rc.bottom - s->list_rc.top, s->scroll_y, s->list_rc.top, true);
        InvalidateRect(h, &s->list_rc, FALSE);
      };
      track_info_layout_rows(hwnd, st.get());
      int max_list_h = st->list_rc.bottom - st->list_rc.top;
      if (st->content_h > 0 && st->content_h + S(4) < max_list_h) {
        st->list_rc.bottom = st->list_rc.top + st->content_h + S(4);
        by = st->list_rc.bottom + S(12);
        MoveWindow(btn_copy, cw - pad - bw_copy, by, bw_copy, bh, FALSE);
        fit_dialog_height(hwnd, by + bh + S(16), true, false);
        st->update_overlay_sb(hwnd, st->content_h, st->list_rc.bottom - st->list_rc.top, 0, st->list_rc.top, false);
      }
      if (st->opts.is_proxied && st->track.kind == "online" && !st->track.source.empty() && !st->track.rid.empty()) {
        std::string src = st->track.source, rid = st->track.rid, qual = quality_to_raw(st->opts.has_quality ? st->opts.quality : AudioQuality::High);
        std::thread([hwnd, st, src, rid, qual]() {
          json::Value res; std::string err, origin;
          if (MuzikoBridge::instance().invoke("url", {{"kind", "online"}, {"source", src}, {"rid", rid}, {"quality", qual}}, res, err)) origin = res.str("url");
          if (!st->alive.load()) return;
          { std::lock_guard<std::mutex> lk(st->mu); st->pending_origin = std::move(origin); }
          if (st->alive.load()) PostMessageW(hwnd, kMsgTrackInfoOrigin, 0, 0);
        }).detach();
      }
      return 0;
    }
    case kMsgTrackInfoOrigin: {
      std::string origin; { std::lock_guard<std::mutex> lk(st->mu); origin = std::move(st->pending_origin); }
      bool dup = origin.empty() || origin == st->opts.playback_url || origin == st->track.url || origin == st->track.direct_url || origin == st->track.raw_url;
      if (auto it = std::find_if(st->rows.begin(), st->rows.end(), [](const TrackInfoRow& r) { return r.is_origin_placeholder; }); it != st->rows.end()) {
        if (dup) st->rows.erase(it);
        else { it->value_utf8 = origin; it->value_w = utf8_to_wide(origin); it->copyable = true; it->is_origin_placeholder = false; }
        track_info_layout_rows(hwnd, st.get()); InvalidateRect(hwnd, &st->list_rc, FALSE);
      }
      return 0;
    }
    case WM_PAINT: {
      BufferedPaint bp(hwnd, *st);
      HDC paint_dc = bp.dc();
      auto S = [&](int d) { return st->S(d); };
      draw_round_box(paint_dc, st->list_rc, S(16), st->tg.card, st->tg.border, 1.0f);
      int saved = SaveDC(paint_dc), pad_x = S(14), lbl_w = S(86);
      RECT inner = st->list_rc; InflateRect(&inner, -1, -1);
      IntersectClipRect(paint_dc, inner.left, inner.top, inner.right, inner.bottom);
      SetBkMode(paint_dc, TRANSPARENT);
      for (size_t i = 0; i < st->rows.size(); ++i) {
        const auto& r = st->rows[i];
        RECT dr{inner.left, st->list_rc.top + r.rc.top - st->scroll_y, inner.right, st->list_rc.top + r.rc.bottom - st->scroll_y};
        if (dr.bottom < inner.top || dr.top > inner.bottom) continue;
        if (static_cast<int>(i) == st->hover_idx && r.copyable) FillRect(paint_dc, &dr, st->tg.br_hover);
        HGDIOBJ old_f = SelectObject(paint_dc, st->font_small); SetTextColor(paint_dc, st->tg.text_sec);
        RECT lrc{dr.left + pad_x, dr.top + S(8), dr.left + pad_x + lbl_w, dr.bottom - S(8)};
        DrawTextW(paint_dc, r.label.c_str(), -1, &lrc, DT_LEFT | DT_TOP | DT_SINGLELINE | DT_NOPREFIX);
        SelectObject(paint_dc, st->font_body); SetTextColor(paint_dc, r.copyable ? st->tg.text : st->tg.text_sec);
        RECT vrc{dr.left + pad_x + lbl_w + S(10), dr.top + S(8), dr.right - pad_x, dr.bottom - S(8)};
        DrawTextW(paint_dc, r.value_w.c_str(), -1, &vrc, DT_RIGHT | DT_TOP | DT_WORDBREAK | DT_NOPREFIX | DT_END_ELLIPSIS);
        SelectObject(paint_dc, old_f);
        if (i + 1 < st->rows.size()) { RECT sep{dr.left + pad_x, dr.bottom - 1, dr.right - pad_x, dr.bottom}; FillRect(paint_dc, &sep, st->tg.br_border); }
      }
      RestoreDC(paint_dc, saved);
      return 0;
    }
    case WM_MOUSEMOVE: {
      if (int hit = track_info_hit_row(st.get(), {static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))}); hit != st->hover_idx) {
        st->hover_idx = hit; InvalidateRect(hwnd, &st->list_rc, FALSE);
      }
      return 0;
    }
    case WM_MOUSELEAVE:
      if (st->hover_idx != -1) { st->hover_idx = -1; InvalidateRect(hwnd, &st->list_rc, FALSE); }
      return 0;
    case WM_SETCURSOR:
      if (LOWORD(lp) == HTCLIENT) {
        POINT pt{};
        if (GetCursorPos(&pt) && ScreenToClient(hwnd, &pt)) {
          int hit = track_info_hit_row(st.get(), pt);
          if (hit >= 0 && st->rows[static_cast<size_t>(hit)].copyable) { SetCursor(LoadCursorW(nullptr, IDC_HAND)); return TRUE; }
        }
      }
      break;
    case WM_LBUTTONUP:
      if (int hit = track_info_hit_row(st.get(), {static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))}); hit >= 0) {
        const auto& r = st->rows[static_cast<size_t>(hit)];
        if (r.copyable && !r.value_utf8.empty()) track_info_do_copy(hwnd, st.get(), r.value_utf8, std::wstring(tr(L"已复制：", L"Copied: ")) + r.label);
      }
      return 0;
    case WM_MOUSEWHEEL:
    case WM_VSCROLL: {
      int view_h = st->list_rc.bottom - st->list_rc.top;
      int ny = compute_vscroll_pos(hwnd, msg, wp, st->scroll_y, st->content_h, view_h, st->dpi, 36);
      if (ny != st->scroll_y) { st->scroll_y = ny; st->update_overlay_sb(hwnd, st->content_h, view_h, st->scroll_y, st->list_rc.top, true); InvalidateRect(hwnd, &st->list_rc, FALSE); }
      return 0;
    }
    case WM_TIMER:
      if (wp == kTimerTrackInfoCopied) {
        KillTimer(hwnd, kTimerTrackInfoCopied);
        set_text_redraw(st->lbl_hint, tr(L"点击任意行复制内容，或点击底部「复制全部」", L"Click any row to copy, or click \"Copy All\" below"));
        return 0;
      }
      break;
    case WM_DRAWITEM:
      if (lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp);
        bool is_copy = (dis->CtlID == kIdTrackInfoCopyAll);
        draw_themed_button(dis, st->tg, is_copy ? BtnStyle::Primary : BtnStyle::Secondary, st->dpi, false, false, is_copy ? BtnIcon::Copy : BtnIcon::None);
        return TRUE;
      }
      break;
    case WM_COMMAND:
      if (LOWORD(wp) == kIdTrackInfoCopyAll) {
        std::string all;
        for (const auto& r : st->rows) {
          if (r.is_origin_placeholder) continue;
          std::string val = !r.value_utf8.empty() ? r.value_utf8 : wide_to_utf8(r.value_w);
          if (val.empty()) continue;
          if (!all.empty()) all += "\r\n";
          all += wide_to_utf8(r.label) + ": " + val;
        }
        track_info_do_copy(hwnd, st.get(), all, tr(L"已复制全部曲目信息 ✓", L"Copied all track info ✓"));
        return 0;
      }
      if (LOWORD(wp) == IDCANCEL) { st->close_now(hwnd); return 0; }
      break;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

// ============================================================================
// 二维码解码与扫码登录 / 数据迁移弹窗
// ============================================================================

std::vector<uint8_t> decode_base64(const std::string& in) {
  std::vector<uint8_t> out; out.reserve(in.size() * 3 / 4);
  int val = 0, valb = -8;
  for (unsigned char c : in) {
    int d = (c >= 'A' && c <= 'Z') ? c - 'A' : (c >= 'a' && c <= 'z') ? c - 'a' + 26 : (c >= '0' && c <= '9') ? c - '0' + 52 : (c == '+') ? 62 : (c == '/') ? 63 : -1;
    if (d < 0) continue;
    val = (val << 6) + d;
    if ((valb += 6) >= 0) { out.push_back(static_cast<uint8_t>((val >> valb) & 0xFF)); valb -= 8; }
  }
  return out;
}

HBITMAP decode_png_hbitmap(const std::vector<uint8_t>& bytes, int& w_out, int& h_out) {
  w_out = h_out = 0;
  if (bytes.empty()) return nullptr;
  using Microsoft::WRL::ComPtr;
  ComPtr<IWICImagingFactory> fac; ComPtr<IWICStream> stream; ComPtr<IWICBitmapDecoder> dec; ComPtr<IWICBitmapFrameDecode> frame; ComPtr<IWICFormatConverter> conv;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&fac))) || FAILED(fac->CreateStream(&stream)) ||
      FAILED(stream->InitializeFromMemory(const_cast<BYTE*>(bytes.data()), static_cast<DWORD>(bytes.size()))) ||
      FAILED(fac->CreateDecoderFromStream(stream.Get(), nullptr, WICDecodeMetadataCacheOnLoad, &dec)) || FAILED(dec->GetFrame(0, &frame)) ||
      FAILED(fac->CreateFormatConverter(&conv)) || FAILED(conv->Initialize(frame.Get(), GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone, nullptr, 0.0, WICBitmapPaletteTypeCustom)))
    return nullptr;
  UINT w = 0, h = 0; conv->GetSize(&w, &h);
  if (!w || !h) return nullptr;
  BITMAPINFO bmi{}; bmi.bmiHeader = {sizeof(BITMAPINFOHEADER), static_cast<LONG>(w), -static_cast<LONG>(h), 1, 32, BI_RGB, 0, 0, 0, 0, 0};
  void* bits = nullptr; HBITMAP bmp = CreateDIBSection(nullptr, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
  if (!bmp || !bits || FAILED(conv->CopyPixels(nullptr, w * 4, w * h * 4, static_cast<BYTE*>(bits)))) { if (bmp) DeleteObject(bmp); return nullptr; }
  w_out = static_cast<int>(w); h_out = static_cast<int>(h);
  return bmp;
}

struct MultilineEditCue {
  WNDPROC orig = nullptr;
  std::wstring placeholder;
  COLORREF color = RGB(130, 134, 145);
  UINT dpi = 96;
};

constexpr wchar_t kPropEditCue[] = L"MuzikoEditCue";

LRESULT CALLBACK multiline_edit_cue_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* cue = reinterpret_cast<MultilineEditCue*>(GetPropW(hwnd, kPropEditCue));
  if (!cue || !cue->orig) return DefWindowProcW(hwnd, msg, wp, lp);
  WNDPROC orig = cue->orig;
  if (msg == WM_NCDESTROY) {
    RemovePropW(hwnd, kPropEditCue);
    delete cue;
    return CallWindowProcW(orig, hwnd, msg, wp, lp);
  }
  LRESULT res = CallWindowProcW(orig, hwnd, msg, wp, lp);
  if (msg == WM_PAINT && GetWindowTextLengthW(hwnd) == 0 && !cue->placeholder.empty()) {
    HDC hdc = GetDC(hwnd);
    if (hdc) {
      RECT rc{}; GetClientRect(hwnd, &rc);
      rc.left += scale_px(2, cue->dpi);
      rc.top += scale_px(1, cue->dpi);
      HFONT f = reinterpret_cast<HFONT>(SendMessageW(hwnd, WM_GETFONT, 0, 0));
      HGDIOBJ old_f = f ? SelectObject(hdc, f) : nullptr;
      SetBkMode(hdc, TRANSPARENT);
      SetTextColor(hdc, cue->color);
      DrawTextW(hdc, cue->placeholder.c_str(), -1, &rc, DT_LEFT | DT_TOP | DT_WORDBREAK | DT_NOPREFIX);
      if (old_f) SelectObject(hdc, old_f);
      ReleaseDC(hwnd, hdc);
    }
  } else if (msg == WM_SETFOCUS || msg == WM_KILLFOCUS) {
    InvalidateRect(hwnd, nullptr, TRUE);
    if (HWND p = GetParent(hwnd)) InvalidateRect(p, nullptr, FALSE);
  }
  if (msg == WM_PAINT || msg == WM_SIZE || msg == WM_SETTEXT || msg == WM_CHAR || msg == WM_KEYUP || msg == WM_PASTE) { RECT r{}; SendMessageW(hwnd, EM_GETRECT, 0, reinterpret_cast<LPARAM>(&r)); bool need = SendMessageW(hwnd, EM_GETLINECOUNT, 0, 0) * scale_px(17, cue->dpi) > (r.bottom - r.top); if (need != ((GetWindowLongW(hwnd, GWL_STYLE) & WS_VSCROLL) != 0)) ShowScrollBar(hwnd, SB_VERT, need); }
  return res;
}

void attach_multiline_placeholder(HWND edit, const std::wstring& placeholder, COLORREF color, UINT dpi) {
  if (!edit || GetPropW(edit, kPropEditCue)) return;
  ShowScrollBar(edit, SB_VERT, FALSE);
  auto* cue = new MultilineEditCue{nullptr, placeholder, color, dpi};
  cue->orig = reinterpret_cast<WNDPROC>(SetWindowLongPtrW(edit, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(multiline_edit_cue_proc)));
  SetPropW(edit, kPropEditCue, reinterpret_cast<HANDLE>(cue));
}

struct QrBox {
  HBITMAP bmp = nullptr;
  int w = 0, h = 0;
  RECT rect{};
  bool loading = false, expired = false, failed = false, hovered = false;
  ~QrBox() { release(); }
  void release() { if (bmp) { DeleteObject(bmp); bmp = nullptr; } w = h = 0; }
  void set_png(const std::vector<uint8_t>& png) { release(); bmp = decode_png_hbitmap(png, w, h); }
  bool update_hover(HWND hwnd, LPARAM lp) {
    bool in = PtInRect(&rect, {static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))}) != 0;
    if (in) {
      TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd, 0};
      TrackMouseEvent(&tme);
    }
    if (in != hovered) { hovered = in; InvalidateRect(hwnd, &rect, FALSE); return true; }
    return false;
  }
  void clear_hover(HWND hwnd) {
    if (hovered) { hovered = false; InvalidateRect(hwnd, &rect, FALSE); }
  }
  void paint(HDC hdc, UINT dpi, const DialogThemeGdi& tg, HFONT font = nullptr) const {
    draw_round_box(hdc, rect, scale_px(16, dpi), RGB(255, 255, 255), tg.border, 1);
    bool has_img = (bmp && w > 0 && h > 0);
    bool is_loading = loading || (!has_img && !failed);
    bool need_prompt = !is_loading && (failed || expired);
    if (has_img) {
      HDC mem = CreateCompatibleDC(hdc); HGDIOBJ old = SelectObject(mem, bmp);
      SetStretchBltMode(hdc, COLORONCOLOR);
      int p = scale_px(12, dpi);
      StretchBlt(hdc, rect.left + p, rect.top + p, (rect.right - rect.left) - p * 2, (rect.bottom - rect.top) - p * 2, mem, 0, 0, w, h, SRCCOPY);
      SelectObject(mem, old); DeleteDC(mem);
      if (is_loading || need_prompt) {
        RECT inner = rect; InflateRect(&inner, -scale_px(2, dpi), -scale_px(2, dpi));
        draw_round_box(hdc, inner, scale_px(14, dpi), RGB(255, 255, 255), RGB(255, 255, 255), 0, false, is_loading ? 0.75f : 0.80f);
      }
    }
    HGDIOBJ old_f = font ? SelectObject(hdc, font) : nullptr;
    SetBkMode(hdc, TRANSPARENT);
    if (is_loading) {
      SetTextColor(hdc, RGB(96, 98, 106));
      RECT trc = rect;
      DrawTextW(hdc, tr(L"加载中…", L"Loading…"), -1, &trc, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
    } else if (need_prompt || (hovered && has_img)) {
      const wchar_t* lbl = tr(L"点击刷新", L"Click to refresh");
      SIZE ts{}; GetTextExtentPoint32W(hdc, lbl, static_cast<int>(wcslen(lbl)), &ts);
      int ico_d = scale_px(12, dpi), gap = scale_px(5, dpi);
      int pad_h = scale_px(need_prompt ? 13 : 11, dpi);
      int ph = scale_px(need_prompt ? 30 : 25, dpi);
      int pw = pad_h * 2 + ico_d + gap + ts.cx;
      int px = (rect.left + rect.right - pw) / 2;
      int py = need_prompt ? ((rect.top + rect.bottom - ph) / 2) : (rect.bottom - scale_px(11, dpi) - ph);
      RECT pill{px, py, px + pw, py + ph};
      draw_round_box(hdc, pill, ph / 2, RGB(20, 20, 24), RGB(20, 20, 24), 0, false, need_prompt ? 0.76f : 0.72f);
      draw_d2d_btn_icon(hdc, pill, static_cast<float>(pill.left + pad_h) + ico_d * 0.5f, (pill.top + pill.bottom) * 0.5f,
                        static_cast<float>(ico_d), BtnIcon::Refresh, RGB(255, 255, 255), dpi);
      SetTextColor(hdc, RGB(255, 255, 255));
      RECT trc{pill.left + pad_h + ico_d + gap, pill.top, pill.right - pad_h, pill.bottom};
      DrawTextW(hdc, lbl, -1, &trc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
    }
    if (old_f) SelectObject(hdc, old_f);
  }
  bool hit_cursor(HWND hwnd) const {
    POINT pt{}; return GetCursorPos(&pt) && ScreenToClient(hwnd, &pt) && PtInRect(&rect, pt);
  }
  bool hit_lp(LPARAM lp) const { return PtInRect(&rect, {static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))}) != 0; }
};

constexpr UINT kMsgQrLoaded = WM_APP + 61, kMsgQrPolled = WM_APP + 62;
constexpr UINT_PTR kTimerQrPoll = 701;
constexpr int kIdQrManual = 4002;

struct QRDialogState : DialogBase {
  std::string platform, session_id, pending_sid, pending_err;
  std::wstring platform_name;
  std::vector<uint8_t> pending_png;
  std::vector<VIPStatus> result_vips;
  VIPQRPoll pending_poll;
  bool has_result_vips = false, is_failed = false, is_refresh = false;
  QRLoginOutcome outcome = QRLoginOutcome::Cancelled;
  HWND hwnd_status = nullptr;
  QrBox qr;
  std::atomic<bool> polling{false};
  std::atomic<int> gen{0};
  std::mutex mu;
  bool is_danger_static(HWND c) const override { return is_failed && c == hwnd_status; }
  void on_destroy(HWND hwnd) override { KillTimer(hwnd, kTimerQrPoll); qr.release(); }
};

void start_qr_fetch(HWND hwnd, const std::shared_ptr<QRDialogState>& st, bool refresh = false) {
  KillTimer(hwnd, kTimerQrPoll); st->session_id.clear(); st->is_failed = false; st->is_refresh = refresh;
  set_text_redraw(st->hwnd_status, refresh ? tr(L"正在刷新二维码…", L"Refreshing QR code…") : tr(L"正在获取二维码…", L"Fetching QR code…"));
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

LRESULT qr_dialog_msg(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, const std::shared_ptr<QRDialogState>& st) {
  switch (msg) {
    case WM_CREATE: {
      st->init_theme(hwnd);
      auto S = [&](int d) { return st->S(d); };
      HFONT font = st->fonts.add(13, st->dpi);
      RECT rc{}; GetClientRect(hwnd, &rc);
      int cw = rc.right - rc.left, ch = rc.bottom - rc.top, pad = S(22);
      int qr_sz = S(276), qr_x = (cw - qr_sz) / 2, qr_y = S(86);
      st->qr.rect = {qr_x, qr_y, qr_x + qr_sz, qr_y + qr_sz};
      std::wstring hint = tr(L"使用 ", L"Scan with ") + st->platform_name + tr(L" 扫描二维码登录（点击二维码刷新）", L" to sign in (click QR to refresh)");
      mk_static(hwnd, *st, hint.c_str(), pad, S(56), cw - pad * 2, S(22), font, false, false, SS_CENTER);
      st->hwnd_status = mk_static(hwnd, *st, tr(L"正在获取二维码…", L"Fetching QR code…"), pad, qr_y + qr_sz + S(10), cw - pad * 2, S(22), font, false, false, SS_CENTER);
      int bh = S(32), by = ch - S(18) - bh;
      mk_btn(hwnd, tr(L"凭据", L"Cookie"), pad, by, S(84), bh, kIdQrManual, font);
      mk_btn(hwnd, tr(L"关闭", L"Close"), cw - pad - S(76), by, S(76), bh, IDCANCEL, font);
      start_qr_fetch(hwnd, st, false);
      return 0;
    }
    case WM_PAINT: { BufferedPaint bp(hwnd, *st); st->qr.paint(bp.dc(), st->dpi, st->tg); return 0; }
    case WM_SETCURSOR: if (LOWORD(lp) == HTCLIENT && st->qr.hit_cursor(hwnd)) { SetCursor(LoadCursorW(nullptr, IDC_HAND)); return TRUE; } break;
    case WM_LBUTTONUP: if (st->qr.hit_lp(lp)) { start_qr_fetch(hwnd, st, true); return 0; } break;
    case kMsgQrLoaded: {
      if (static_cast<int>(wp) != st->gen.load()) return 0;
      std::string sid, err; std::vector<uint8_t> png;
      { std::lock_guard<std::mutex> lk(st->mu); sid = st->pending_sid; png = std::move(st->pending_png); err = st->pending_err; }
      if (!lp || sid.empty()) { st->is_failed = true; set_text_redraw(st->hwnd_status, utf8_to_wide(err).c_str()); return 0; }
      st->session_id = sid; st->qr.set_png(png);
      SetWindowTextW(st->hwnd_status, st->is_refresh ? tr(L"二维码已刷新，等待扫码…", L"QR refreshed, waiting for scan…") : tr(L"等待扫码…", L"Waiting for scan…"));
      InvalidateRect(hwnd, &st->qr.rect, FALSE);
      SetTimer(hwnd, kTimerQrPoll, 2000, nullptr);
      return 0;
    }
    case WM_TIMER:
      if (wp == kTimerQrPoll && !st->session_id.empty() && !st->polling.exchange(true)) {
        std::thread([hwnd, st, pf = st->platform, sid = st->session_id, g = st->gen.load()]() {
          MuzikoClient cli; VIPQRPoll pr; std::string err; bool ok = cli.poll_vip_qr(pf, sid, pr, err);
          st->polling.store(false);
          if (!ok || !st->alive.load() || st->gen.load() != g) return;
          { std::lock_guard<std::mutex> lk(st->mu); st->pending_poll = std::move(pr); }
          if (st->alive.load()) PostMessageW(hwnd, kMsgQrPolled, static_cast<WPARAM>(g), 0);
        }).detach();
      }
      return 0;
    case kMsgQrPolled: {
      if (static_cast<int>(wp) != st->gen.load()) return 0;
      VIPQRPoll pr; { std::lock_guard<std::mutex> lk(st->mu); pr = std::move(st->pending_poll); }
      if (pr.status == "scanned") SetWindowTextW(st->hwnd_status, tr(L"已扫码，请在其他设备上确认登录", L"Scanned, confirm sign-in on your device"));
      else if (pr.status == "expired" || pr.status == "failed") {
        KillTimer(hwnd, kTimerQrPoll); st->session_id.clear(); st->is_failed = (pr.status == "failed");
        set_text_redraw(st->hwnd_status, st->is_failed
            ? utf8_to_wide(pr.message.empty() ? tr_u8("扫码受限，请改用「凭据」登录", "QR login restricted, use Cookie instead") : pr.message).c_str()
            : tr(L"二维码已过期，点击二维码刷新", L"QR code expired, click to refresh"));
      } else if (pr.status == "ok") {
        KillTimer(hwnd, kTimerQrPoll);
        if (pr.has_vips) { st->has_result_vips = true; st->result_vips = std::move(pr.vips); }
        st->outcome = QRLoginOutcome::Succeeded; st->close_now(hwnd);
      }
      return 0;
    }
    case WM_DRAWITEM: if (lp) { draw_themed_button(reinterpret_cast<const DRAWITEMSTRUCT*>(lp), st->tg, BtnStyle::Secondary, st->dpi); return TRUE; } break;
    case WM_COMMAND:
      if (LOWORD(wp) == kIdQrManual || LOWORD(wp) == IDCANCEL) { st->outcome = LOWORD(wp) == kIdQrManual ? QRLoginOutcome::UseManual : QRLoginOutcome::Cancelled; st->close_now(hwnd); return 0; }
      break;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

// ============================================================================
// 主题化「平台账号」对话框（单层平铺：平台分段 + 状态/操作条 + 扫码/凭据主体；只读用户回退列表）
// ============================================================================

constexpr int kIdVipModeQr = 6001, kIdVipModeManual = 6002, kIdVipFlatLogout = 6003;
constexpr int kIdVipOpenUrl = 6004, kIdVipSave = 6005, kIdVipEdit = 6006;
constexpr int kIdVipPlatBase = 6100;
constexpr UINT kMsgVipRefreshed = WM_APP + 80, kMsgVipQrLoaded = WM_APP + 81, kMsgVipQrPolled = WM_APP + 82, kMsgVipSaved = WM_APP + 83;
constexpr UINT_PTR kTimerVipQrPoll = 708;

COLORREF vip_status_color(const DialogThemeGdi& tg, const std::string& state, bool logged_in) {
  if (!logged_in) return tg.text_sec;
  if (state == "valid") return tg.is_dark ? RGB(74, 222, 128) : RGB(21, 128, 61);
  if (state == "invalid") return tg.danger;
  return tg.is_dark ? RGB(96, 165, 250) : RGB(29, 78, 216);
}

std::wstring vip_format_summary(const VIPStatus* v, bool read_only) {
  if (!v || !v->logged_in) {
    return read_only ? tr(L"未登录 · 由主用户管理", L"Not signed in · Managed by primary user") : tr(L"未登录", L"Not signed in");
  }
  std::wstring composed;
  auto push_p = [&](const std::wstring& p) { if (!p.empty()) { if (!composed.empty()) composed += L" · "; composed += p; } };
  push_p(utf8_to_wide(v->nickname));
  push_p(utf8_to_wide(v->vip_label));
  std::string tstate = v->token_state.empty() ? "untested" : v->token_state;
  if (tstate == "invalid") push_p(tr(L"已失效", L"Expired"));
  else if (tstate != "valid") push_p(tr(L"待验证", L"Unverified"));
  push_p(utf8_to_wide(v->token_reason));
  return composed.empty() ? tr(L"已登录", L"Signed in") : composed;
}

COLORREF blend_rgb(COLORREF bg, COLORREF fg, float alpha) {
  auto ch = [&](int b, int f) { return static_cast<BYTE>(std::clamp(static_cast<int>(b + (f - b) * alpha + 0.5f), 0, 255)); };
  return RGB(ch(GetRValue(bg), GetRValue(fg)), ch(GetGValue(bg), GetGValue(fg)), ch(GetBValue(bg), GetBValue(fg)));
}

// 单层平铺「平台账号」对话框
struct VipFlatDialogState : DialogBase {
  std::vector<SourceMeta> sources;
  std::vector<VIPStatus> vip_list;
  VipUpdatedCallback on_updated;
  size_t active_idx = 0;
  bool is_qr = true;

  RECT plat_bar_rc{}, status_bar_rc{}, status_dot_rc{}, status_txt_rc{}, mode_seg_rc{}, edit_card_rc{};
  COLORREF status_tint = RGB(140, 145, 155);
  bool status_logged_in = false;
  std::wstring status_text;

  HFONT f_body = nullptr, f_small = nullptr, f_mono = nullptr;
  std::vector<HWND> plat_btns;
  HWND btn_logout = nullptr, btn_mode_qr = nullptr, btn_mode_manual = nullptr;
  HWND lbl_qr_status = nullptr;
  HWND lbl_manual_hint = nullptr, edit_cookie = nullptr, btn_open_url = nullptr, btn_save = nullptr;
  QrBox qr;
  std::string qr_sid, pending_qr_sid, pending_qr_err;
  std::vector<uint8_t> pending_qr_png;
  VIPQRPoll pending_qr_poll;
  std::atomic<bool> qr_polling{false};
  std::atomic<int> qr_gen{0};
  bool qr_loading = false, qr_failed = false, qr_expired = false, qr_refresh = false, is_saving = false, busy_logout = false;
  bool is_busy() const { return is_saving || busy_logout; }

  std::mutex mu;
  std::vector<VIPStatus> pending_vips;
  std::string pending_save_err, pending_save_toast;
  bool pending_save_ok = false, pending_clear_cloud = false;

  const SourceMeta& cur_meta() const { return sources[active_idx]; }
  const VIPStatus* find_vip(const std::string& pf) const {
    for (const auto& v : vip_list) if (v.platform == pf) return &v;
    return nullptr;
  }
  bool is_danger_static(HWND c) const override { return qr_failed && c == lbl_qr_status; }
  void on_destroy(HWND hwnd) override { KillTimer(hwnd, kTimerVipQrPoll); qr.release(); }
};

void vip_flat_stop_qr(HWND hwnd, VipFlatDialogState* st) {
  KillTimer(hwnd, kTimerVipQrPoll);
  ++st->qr_gen;
  st->qr_sid.clear();
  st->qr.release();
  st->qr.loading = false;
  st->qr.expired = false;
  st->qr.failed = false;
  st->qr.hovered = false;
  st->qr_loading = false;
  st->qr_failed = false;
  st->qr_expired = false;
  st->qr_refresh = false;
}

void vip_flat_start_qr(HWND hwnd, const std::shared_ptr<VipFlatDialogState>& st, bool refresh) {
  if (st->qr_loading) return;
  KillTimer(hwnd, kTimerVipQrPoll);
  st->qr_sid.clear();
  st->qr_loading = true;
  st->qr_failed = false;
  st->qr_expired = false;
  st->qr_refresh = refresh;
  st->qr.loading = true;
  st->qr.failed = false;
  st->qr.expired = false;
  if (!refresh) st->qr.release();
  if (st->lbl_qr_status && !refresh) {
    set_text_redraw(st->lbl_qr_status, tr(L"正在获取二维码…", L"Loading QR code…"));
  }
  InvalidateRect(hwnd, &st->qr.rect, FALSE);
  int my_gen = ++st->qr_gen;
  std::string pf = st->cur_meta().id;
  std::thread([hwnd, st, pf, my_gen]() {
    MuzikoClient cli; VIPQRStart res; std::string err;
    bool ok = cli.start_vip_qr(pf, res, err);
    if (!st->alive.load() || st->qr_gen.load() != my_gen) return;
    {
      std::lock_guard<std::mutex> lk(st->mu);
      st->pending_qr_sid = ok ? res.id : "";
      st->pending_qr_png = ok ? decode_base64(res.image_b64) : std::vector<uint8_t>{};
      st->pending_qr_err = ok ? "" : (err.empty() ? tr_u8("获取二维码失败", "Failed to get QR code") : err);
    }
    if (st->alive.load()) PostMessageW(hwnd, kMsgVipQrLoaded, static_cast<WPARAM>(my_gen), ok ? 1 : 0);
  }).detach();
}

void vip_flat_layout(HWND hwnd, const std::shared_ptr<VipFlatDialogState>& st) {
  auto S = [&](int d) { return st->S(d); };
  RECT cli{}; GetClientRect(hwnd, &cli);
  int cw = cli.right - cli.left, ch = cli.bottom - cli.top, pad = S(22);
  const auto& meta = st->cur_meta();
  const VIPStatus* cur_v = st->find_vip(meta.id);
  bool logged_in = cur_v && cur_v->logged_in;
  std::string tstate = logged_in ? (cur_v->token_state.empty() ? "untested" : cur_v->token_state) : "none";
  st->status_logged_in = logged_in;
  st->status_tint = vip_status_color(st->tg, tstate, logged_in);
  st->status_text = vip_format_summary(cur_v, false);

  // 1. 顶部平台分段栏
  bool busy = st->is_busy();
  int y = S(14);
  if (st->sources.size() > 1) {
    int bar_h = S(34), pad_x = S(3), pad_y = S(3), gap_s = S(3);
    int bar_w = cw - pad * 2;
    st->plat_bar_rc = {pad, y, pad + bar_w, y + bar_h};
    int n = static_cast<int>(st->plat_btns.size());
    int bw = (bar_w - pad_x * 2 - gap_s * (std::max)(0, n - 1)) / (std::max)(1, n);
    for (int i = 0; i < n; ++i) {
      MoveWindow(st->plat_btns[static_cast<size_t>(i)], pad + pad_x + i * (bw + gap_s), y + pad_y, bw, bar_h - pad_y * 2, FALSE);
      EnableWindow(st->plat_btns[static_cast<size_t>(i)], !busy);
      ShowWindow(st->plat_btns[static_cast<size_t>(i)], SW_SHOW);
    }
    y += bar_h + S(12);
  } else {
    st->plat_bar_rc = {};
    for (HWND b : st->plat_btns) ShowWindow(b, SW_HIDE);
  }

  // 2. 固定 46px 状态与操作栏（右侧双项分段切换条 [ 扫码 | 凭据 ]，对齐 macOS AppleVIPSheet）
  int st_h = S(46);
  st->status_bar_rc = {pad, y, cw - pad, y + st_h};
  int rx = st->status_bar_rc.right - S(10), bh = S(28), by_st = y + (st_h - bh) / 2;
  bool show_mode = meta.supports_qr;
  if (show_mode) {
    int seg_px = S(3), seg_py = S(2), seg_gap = S(2);
    int tab_w = is_zh() ? S(46) : S(54);
    int seg_w = tab_w * 2 + seg_gap + seg_px * 2;
    rx -= seg_w;
    st->mode_seg_rc = {rx, by_st, rx + seg_w, by_st + bh};
    MoveWindow(st->btn_mode_qr, rx + seg_px, by_st + seg_py, tab_w, bh - seg_py * 2, FALSE);
    MoveWindow(st->btn_mode_manual, rx + seg_px + tab_w + seg_gap, by_st + seg_py, tab_w, bh - seg_py * 2, FALSE);
    EnableWindow(st->btn_mode_qr, !busy);
    EnableWindow(st->btn_mode_manual, !busy);
    ShowWindow(st->btn_mode_qr, SW_SHOW);
    ShowWindow(st->btn_mode_manual, SW_SHOW);
    rx -= S(8);
  } else {
    st->mode_seg_rc = {};
    ShowWindow(st->btn_mode_qr, SW_HIDE);
    ShowWindow(st->btn_mode_manual, SW_HIDE);
  }
  if (logged_in) {
    int lw = is_zh() ? S(52) : S(64);
    rx -= lw;
    MoveWindow(st->btn_logout, rx, by_st, lw, bh, FALSE);
    ShowWindow(st->btn_logout, SW_SHOW);
    EnableWindow(st->btn_logout, !busy);
    rx -= S(8);
  } else {
    ShowWindow(st->btn_logout, SW_HIDE);
  }
  int dsz = S(7), dx0 = st->status_bar_rc.left + S(12), dy0 = y + (st_h - dsz) / 2;
  st->status_dot_rc = {dx0, dy0, dx0 + dsz, dy0 + dsz};
  st->status_txt_rc = {dx0 + dsz + S(8), y + S(6), (std::max)(dx0 + dsz + S(40), rx), y + st_h - S(6)};
  y += st_h + S(12);

  // 3. 等高主体区（扫码 / 凭据，合并为单帧重绘避免闪烁）
  SendMessageW(hwnd, WM_SETREDRAW, FALSE, 0);
  bool is_qr = meta.supports_qr && st->is_qr;
  bool is_manual = !is_qr;
  bool show_hint = is_manual && !meta.manual_hint.empty();
  bool show_open = is_manual && !meta.login_url.empty();
  ShowWindow(st->lbl_qr_status, is_qr ? SW_SHOW : SW_HIDE);
  ShowWindow(st->lbl_manual_hint, show_hint ? SW_SHOW : SW_HIDE);
  ShowWindow(st->edit_cookie, is_manual ? SW_SHOW : SW_HIDE);
  ShowWindow(st->btn_open_url, show_open ? SW_SHOW : SW_HIDE);
  ShowWindow(st->btn_save, is_manual ? SW_SHOW : SW_HIDE);

  if (is_qr) {
    st->edit_card_rc = {};
    int stage_h = (std::max)(S(190), ch - S(18) - y);
    int status_h = S(34), gap_s = S(12);
    int qr_sz = std::clamp(stage_h - status_h - gap_s - S(16), S(140), S(224));
    int block_h = qr_sz + gap_s + status_h;
    int qr_y = y + (std::max)(0, (stage_h - block_h) / 2);
    int qr_x = (cw - qr_sz) / 2;
    st->qr.rect = {qr_x, qr_y, qr_x + qr_sz, qr_y + qr_sz};
    MoveWindow(st->lbl_qr_status, pad, qr_y + qr_sz + gap_s, cw - pad * 2, status_h, FALSE);
  } else {
    int my = y;
    if (show_hint) {
      std::wstring mh = utf8_to_wide(meta.manual_hint);
      set_text_redraw(st->lbl_manual_hint, mh.c_str(), FALSE);
      HDC hdc = GetDC(hwnd); HGDIOBJ old_f = hdc ? SelectObject(hdc, st->f_small) : nullptr;
      RECT calc{0, 0, cw - pad * 2, 0};
      if (hdc) DrawTextW(hdc, mh.c_str(), -1, &calc, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX);
      if (hdc) { if (old_f) SelectObject(hdc, old_f); ReleaseDC(hwnd, hdc); }
      int hh = (std::max)(S(20), static_cast<int>(calc.bottom) + S(4));
      MoveWindow(st->lbl_manual_hint, pad, my, cw - pad * 2, hh, FALSE);
      my += hh + S(10);
    }
    int fbh = S(34), fby = ch - S(18) - fbh, card_h = (std::max)(S(120), fby - S(14) - my);
    st->edit_card_rc = {pad, my, cw - pad, my + card_h};
    int ep = S(10);
    MoveWindow(st->edit_cookie, st->edit_card_rc.left + ep, st->edit_card_rc.top + ep,
               (st->edit_card_rc.right - st->edit_card_rc.left) - ep * 2,
               (st->edit_card_rc.bottom - st->edit_card_rc.top) - ep * 2, FALSE);
    EnableWindow(st->edit_cookie, !busy);
    if (show_open) {
      SetWindowTextW(st->btn_open_url, tr(L"打开官网", L"Open Site"));
      MoveWindow(st->btn_open_url, pad, fby, S(108), fbh, FALSE);
      EnableWindow(st->btn_open_url, !busy);
    }
    int sw = S(88);
    MoveWindow(st->btn_save, cw - pad - sw, fby, sw, fbh, FALSE);
    SetWindowTextW(st->btn_save, st->is_saving ? tr(L"保存中…", L"Saving…") : tr(L"保存", L"Save"));
    EnableWindow(st->btn_save, (!busy && has_non_space(read_edit_text(st->edit_cookie))) ? TRUE : FALSE);
  }
  SendMessageW(hwnd, WM_SETREDRAW, TRUE, 0);
  RedrawWindow(hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
}

bool vip_flat_needs_login(const VipFlatDialogState& st, size_t idx) {
  if (idx >= st.sources.size()) return false;
  const VIPStatus* v = st.find_vip(st.sources[idx].id);
  return !v || !v->logged_in || v->token_state == "invalid";
}

bool vip_flat_want_qr(const VipFlatDialogState& st, size_t idx) {
  return idx < st.sources.size() && st.sources[idx].supports_qr && vip_flat_needs_login(st, idx);
}

void vip_flat_select(HWND hwnd, const std::shared_ptr<VipFlatDialogState>& st, size_t idx, bool want_qr) {
  vip_flat_stop_qr(hwnd, st.get());
  st->active_idx = (idx < st->sources.size()) ? idx : 0;
  const auto& meta = st->cur_meta();
  const VIPStatus* cur_v = st->find_vip(meta.id);
  st->is_qr = (want_qr && meta.supports_qr);
  SetWindowTextW(st->edit_cookie, utf8_to_wide(cur_v ? cur_v->cookie : "").c_str());
  vip_flat_layout(hwnd, st);
  if (st->is_qr) vip_flat_start_qr(hwnd, st, false);
  else if (!has_non_space(read_edit_text(st->edit_cookie))) SetFocus(st->edit_cookie);
}

LRESULT vip_flat_msg(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, const std::shared_ptr<VipFlatDialogState>& st) {
  switch (msg) {
    case WM_CREATE: {
      st->init_theme(hwnd);
      auto S = [&](int d) { return st->S(d); };
      st->f_body = st->fonts.add(13, st->dpi);
      st->f_small = st->fonts.add(12, st->dpi);
      st->f_mono = st->fonts.add(13, st->dpi, FW_NORMAL, false, L"Consolas");
      RECT cli{}; GetClientRect(hwnd, &cli);
      int cw = cli.right - cli.left, pad = S(22);
      st->plat_btns.reserve(st->sources.size());
      for (size_t i = 0; i < st->sources.size(); ++i) {
        std::wstring lbl = utf8_to_wide(st->sources[i].short_name.empty() ? provider_short_name(st->sources[i].id) : st->sources[i].short_name);
        st->plat_btns.push_back(mk_btn(hwnd, lbl.c_str(), 0, 0, S(64), S(28), kIdVipPlatBase + static_cast<int>(i), st->f_small));
      }
      st->btn_logout = mk_btn(hwnd, tr(L"退出", L"Sign out"), 0, 0, S(54), S(28), kIdVipFlatLogout, st->f_small);
      st->btn_mode_qr = mk_btn(hwnd, tr(L"扫码", L"Scan"), 0, 0, S(48), S(24), kIdVipModeQr, st->f_small);
      st->btn_mode_manual = mk_btn(hwnd, tr(L"凭据", L"Cookie"), 0, 0, S(48), S(24), kIdVipModeManual, st->f_small);
      st->lbl_qr_status = mk_static(hwnd, *st, L"", pad, S(390), cw - pad * 2, S(34), st->f_small, false, true, SS_CENTER);
      st->lbl_manual_hint = mk_static(hwnd, *st, L"", pad, S(110), cw - pad * 2, S(22), st->f_small, false, true);
      st->edit_cookie = mk_ctrl(hwnd, L"EDIT", L"",
                                WS_TABSTOP | WS_VSCROLL | ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN,
                                pad, S(140), cw - pad * 2, S(240), st->f_mono ? st->f_mono : st->f_body, kIdVipEdit);
      attach_multiline_placeholder(st->edit_cookie, tr(L"粘贴整段 Cookie 或 Copy as cURL", L"Paste full Cookie or Copy as cURL"),
                                   mix_colorref(st->tg.surface, st->tg.text_sec, 0.72f), st->dpi);
      st->btn_open_url = mk_btn(hwnd, tr(L"打开官网", L"Open Site"), pad, 0, S(108), S(34), kIdVipOpenUrl, st->f_small);
      st->btn_save = mk_btn(hwnd, tr(L"保存", L"Save"), 0, 0, S(88), S(34), kIdVipSave, st->f_body);
      size_t init_idx = 0;
      for (size_t i = 0; i < st->sources.size(); ++i) {
        if (vip_flat_needs_login(*st, i)) { init_idx = i; break; }
      }
      vip_flat_select(hwnd, st, init_idx, vip_flat_want_qr(*st, init_idx));
      std::thread([hwnd, st]() {
        MuzikoClient cli; std::vector<VIPStatus> fresh; std::string err;
        if (cli.fetch_vips(fresh, err) && st->alive.load()) {
          { std::lock_guard<std::mutex> lk(st->mu); st->pending_vips = std::move(fresh); }
          if (st->alive.load()) PostMessageW(hwnd, kMsgVipRefreshed, 1, 0);
        }
      }).detach();
      return 0;
    }
    case kMsgVipRefreshed: {
      std::vector<VIPStatus> fresh;
      { std::lock_guard<std::mutex> lk(st->mu); fresh = std::move(st->pending_vips); }
      if (wp != 0) {
        st->vip_list = std::move(fresh);
        if (st->on_updated) st->on_updated(st->vip_list, false, "", false);
        if (!st->is_qr && !has_non_space(read_edit_text(st->edit_cookie))) {
          const VIPStatus* cur_v = st->find_vip(st->cur_meta().id);
          if (cur_v && !cur_v->cookie.empty()) {
            SetWindowTextW(st->edit_cookie, utf8_to_wide(cur_v->cookie).c_str());
          }
        }
        vip_flat_layout(hwnd, st);
      }
      return 0;
    }
    case kMsgVipQrLoaded: {
      if (static_cast<int>(wp) != st->qr_gen.load() || !st->is_qr) return 0;
      st->qr_loading = false;
      st->qr.loading = false;
      std::string sid, err; std::vector<uint8_t> png;
      { std::lock_guard<std::mutex> lk(st->mu); sid = st->pending_qr_sid; png = std::move(st->pending_qr_png); err = st->pending_qr_err; }
      if (!lp || sid.empty()) {
        st->qr_failed = true;
        st->qr.failed = true;
        set_text_redraw(st->lbl_qr_status, utf8_to_wide(err).c_str());
        InvalidateRect(hwnd, &st->qr.rect, FALSE);
        return 0;
      }
      st->qr_sid = sid; st->qr.set_png(png);
      st->qr.failed = false; st->qr.expired = false;
      std::wstring pname = utf8_to_wide(st->cur_meta().name.empty() ? provider_short_name(st->cur_meta().id) : st->cur_meta().name);
      std::wstring msg_ok = tr(L"使用 ", L"Scan with the ") + pname + tr(L" App 扫码并确认登录", L" app and confirm");
      set_text_redraw(st->lbl_qr_status, msg_ok.c_str());
      InvalidateRect(hwnd, &st->qr.rect, FALSE);
      SetTimer(hwnd, kTimerVipQrPoll, 2000, nullptr);
      return 0;
    }
    case WM_TIMER:
      if (wp == kTimerVipQrPoll && st->is_qr && !st->qr_sid.empty() && !st->qr_polling.exchange(true)) {
        std::string pf = st->cur_meta().id;
        std::thread([hwnd, st, pf, sid = st->qr_sid, g = st->qr_gen.load()]() {
          MuzikoClient cli; VIPQRPoll pr; std::string err; bool ok = cli.poll_vip_qr(pf, sid, pr, err);
          st->qr_polling.store(false);
          if (!ok || !st->alive.load() || st->qr_gen.load() != g) return;
          { std::lock_guard<std::mutex> lk(st->mu); st->pending_qr_poll = std::move(pr); }
          if (st->alive.load()) PostMessageW(hwnd, kMsgVipQrPolled, static_cast<WPARAM>(g), 0);
        }).detach();
      }
      return 0;
    case kMsgVipQrPolled: {
      if (static_cast<int>(wp) != st->qr_gen.load() || !st->is_qr) return 0;
      VIPQRPoll pr; { std::lock_guard<std::mutex> lk(st->mu); pr = std::move(st->pending_qr_poll); }
      if (pr.status == "scanned") {
        SetWindowTextW(st->lbl_qr_status, tr(L"已扫码，请在其他设备上确认登录", L"Scanned — confirm on your device"));
      } else if (pr.status == "expired" || pr.status == "failed") {
        KillTimer(hwnd, kTimerVipQrPoll); st->qr_sid.clear();
        st->qr_failed = (pr.status == "failed"); st->qr_expired = (pr.status == "expired");
        st->qr.failed = st->qr_failed; st->qr.expired = st->qr_expired;
        set_text_redraw(st->lbl_qr_status, st->qr_failed
            ? utf8_to_wide(pr.message.empty() ? tr_u8("扫码受限，请切换上方其他登录方式", "QR login blocked — switch to another tab above") : pr.message).c_str()
            : tr(L"二维码已过期，点击二维码刷新", L"QR expired — tap QR to refresh"));
        InvalidateRect(hwnd, &st->qr.rect, FALSE);
      } else if (pr.status == "ok") {
        KillTimer(hwnd, kTimerVipQrPoll); st->qr_sid.clear();
        if (pr.has_vips) st->vip_list = std::move(pr.vips);
        std::string disp = st->cur_meta().name.empty() ? provider_short_name(st->cur_meta().id) : st->cur_meta().name;
        std::string toast = std::string(tr_u8("已登录：", "Signed in: ")) + disp;
        if (st->on_updated) st->on_updated(st->vip_list, true, toast, false);
        vip_flat_select(hwnd, st, st->active_idx, false);
      }
      return 0;
    }
    case kMsgVipSaved: {
      bool ok = false, clr = false; std::vector<VIPStatus> next_vips; std::string err, toast;
      {
        std::lock_guard<std::mutex> lk(st->mu);
        ok = st->pending_save_ok; clr = st->pending_clear_cloud;
        next_vips = std::move(st->pending_vips); err = std::move(st->pending_save_err); toast = std::move(st->pending_save_toast);
      }
      st->is_saving = false; st->busy_logout = false;
      if (ok) {
        st->vip_list = std::move(next_vips);
        if (st->on_updated) st->on_updated(st->vip_list, clr, toast, false);
        const VIPStatus* cur_v = st->find_vip(st->cur_meta().id);
        if (!st->is_qr) SetWindowTextW(st->edit_cookie, utf8_to_wide(cur_v ? cur_v->cookie : "").c_str());
        vip_flat_layout(hwnd, st);
      } else {
        show_notice(hwnd, tr(L"平台账号", L"Accounts"), utf8_to_wide(err.empty() ? tr_u8("操作失败", "Operation failed") : err));
        vip_flat_layout(hwnd, st);
      }
      return 0;
    }
    case WM_PAINT: {
      BufferedPaint bp(hwnd, *st);
      HDC hdc = bp.dc();
      if (st->plat_bar_rc.right > st->plat_bar_rc.left) {
        COLORREF tbg = seg_track_bg(st->tg, false);
        draw_round_box(hdc, st->plat_bar_rc, (st->plat_bar_rc.bottom - st->plat_bar_rc.top) / 2, tbg, tbg, 0);
      }
      draw_round_box(hdc, st->status_bar_rc, st->S(12), st->tg.card, st->tg.border, 1);
      if (st->mode_seg_rc.right > st->mode_seg_rc.left) {
        COLORREF mbg = seg_track_bg(st->tg, true);
        draw_round_box(hdc, st->mode_seg_rc, (st->mode_seg_rc.bottom - st->mode_seg_rc.top) / 2, mbg, mbg, 0);
      }
      draw_round_box(hdc, st->status_dot_rc, (st->status_dot_rc.bottom - st->status_dot_rc.top) / 2, st->status_tint, st->status_tint, 0);
      SetBkMode(hdc, TRANSPARENT);
      HGDIOBJ old_f = SelectObject(hdc, st->f_small);
      SetTextColor(hdc, st->status_logged_in ? st->status_tint : st->tg.text_sec);
      DrawTextW(hdc, st->status_text.c_str(), -1, &st->status_txt_rc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS | DT_NOPREFIX);
      SelectObject(hdc, old_f);
      if (st->is_qr && st->cur_meta().supports_qr) {
        st->qr.paint(hdc, st->dpi, st->tg, st->f_small);
      } else if (st->edit_card_rc.right > st->edit_card_rc.left) {
        bool focused = (GetFocus() == st->edit_cookie);
        draw_round_box(hdc, st->edit_card_rc, st->S(12), st->tg.surface, focused ? st->tg.accent : st->tg.border, 1);
      }
      return 0;
    }
    case WM_MOUSEMOVE:
      if (st->is_qr && st->cur_meta().supports_qr) st->qr.update_hover(hwnd, lp);
      break;
    case WM_MOUSELEAVE:
      st->qr.clear_hover(hwnd);
      break;
    case WM_SETCURSOR:
      if (st->is_qr && !st->qr_loading && LOWORD(lp) == HTCLIENT && st->qr.hit_cursor(hwnd)) { SetCursor(LoadCursorW(nullptr, IDC_HAND)); return TRUE; }
      break;
    case WM_LBUTTONUP:
      if (st->is_qr && !st->qr_loading && st->qr.hit_lp(lp)) { vip_flat_start_qr(hwnd, st, true); return 0; }
      break;
    case WM_DRAWITEM:
      if (lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp); int id = static_cast<int>(dis->CtlID);
        if (id >= kIdVipPlatBase && id < kIdVipPlatBase + static_cast<int>(st->sources.size())) {
          size_t idx = static_cast<size_t>(id - kIdVipPlatBase);
          const VIPStatus* pv = st->find_vip(st->sources[idx].id);
          bool logged_in = pv && pv->logged_in;
          COLORREF track_bg = seg_track_bg(st->tg, false);
          COLORREF dc = logged_in
              ? vip_status_color(st->tg, pv->token_state.empty() ? "untested" : pv->token_state, true)
              : mix_colorref(idx == st->active_idx ? st->tg.card : track_bg, st->tg.text_sec, 0.45f);
          draw_seg_item(dis, st->tg, st->dpi, idx == st->active_idx, track_bg, true, true, dc);
          return TRUE;
        }
        if (id == kIdVipModeQr || id == kIdVipModeManual) {
          bool active = (id == kIdVipModeQr) ? st->is_qr : !st->is_qr;
          draw_seg_item(dis, st->tg, st->dpi, active, seg_track_bg(st->tg, true), false);
          return TRUE;
        }
        BtnStyle bs = (id == kIdVipSave) ? BtnStyle::Primary : ((id == kIdVipFlatLogout) ? BtnStyle::Danger : BtnStyle::Secondary);
        bool in_card = (id == kIdVipFlatLogout);
        BtnIcon ico = (id == kIdVipOpenUrl) ? BtnIcon::Safari : BtnIcon::None;
        draw_themed_button(dis, st->tg, bs, st->dpi, false, in_card, ico);
        return TRUE;
      }
      break;
    case WM_COMMAND: {
      int id = LOWORD(wp), code = HIWORD(wp);
      if (id == IDCANCEL) { if (!st->is_busy()) st->close_now(hwnd); return 0; }
      if (id >= kIdVipPlatBase && id < kIdVipPlatBase + static_cast<int>(st->sources.size())) {
        if (st->is_busy()) return 0;
        size_t idx = static_cast<size_t>(id - kIdVipPlatBase);
        if (idx != st->active_idx) vip_flat_select(hwnd, st, idx, vip_flat_want_qr(*st, idx));
        return 0;
      }
      if ((id == kIdVipModeQr || id == kIdVipModeManual) && st->cur_meta().supports_qr) {
        if (st->is_busy()) return 0;
        bool want_qr = (id == kIdVipModeQr);
        if (want_qr != st->is_qr) vip_flat_select(hwnd, st, st->active_idx, want_qr);
        return 0;
      }
      if (id == kIdVipFlatLogout && !st->busy_logout) {
        st->busy_logout = true;
        vip_flat_layout(hwnd, st);
        std::string pf = st->cur_meta().id;
        std::thread([hwnd, st, pf]() {
          MuzikoClient cli; std::vector<VIPStatus> next; std::string err;
          bool ok = cli.delete_vip(pf, next, err);
          if (!st->alive.load()) return;
          {
            std::lock_guard<std::mutex> lk(st->mu);
            st->pending_save_ok = ok; st->pending_clear_cloud = true;
            st->pending_vips = std::move(next); st->pending_save_err = err;
            st->pending_save_toast = tr_u8("已退出登录", "Signed out");
          }
          if (st->alive.load()) PostMessageW(hwnd, kMsgVipSaved, 0, 0);
        }).detach();
        return 0;
      }
      if (id == kIdVipOpenUrl) { open_http_url_u8(hwnd, st->cur_meta().login_url); return 0; }
      if (id == kIdVipEdit && code == EN_CHANGE && !st->is_qr) {
        EnableWindow(st->btn_save, (!st->is_saving && has_non_space(read_edit_text(st->edit_cookie))) ? TRUE : FALSE);
        InvalidateRect(st->btn_save, nullptr, FALSE);
        return 0;
      }
      if (id == kIdVipSave && !st->is_qr && !st->is_saving) {
        std::string raw = trim_ascii_ws(normalize_lf(wide_to_utf8(read_edit_text(st->edit_cookie))));
        if (raw.empty()) return 0;
        st->is_saving = true;
        vip_flat_layout(hwnd, st);
        std::string pf = st->cur_meta().id;
        std::thread([hwnd, st, pf, raw]() {
          MuzikoClient cli; std::vector<VIPStatus> next; std::string err;
          bool ok = cli.save_vip(pf, raw, "", next, err);
          if (!st->alive.load()) return;
          {
            std::lock_guard<std::mutex> lk(st->mu);
            st->pending_save_ok = ok; st->pending_clear_cloud = true;
            st->pending_vips = std::move(next); st->pending_save_err = err;
            st->pending_save_toast = tr_u8("平台账号凭据已更新", "Account credentials updated");
          }
          if (st->alive.load()) PostMessageW(hwnd, kMsgVipSaved, 0, 0);
        }).detach();
        return 0;
      }
      break;
    }
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

struct VipRowUi {
  RECT card_rc{}, badge_rc{}, dot_rc{}, text_rc{};
  COLORREF tint_color = RGB(140, 145, 155);
  bool logged_in = false, is_stamp = false;
  std::wstring badge_text, status_text;
  HWND btn_action = nullptr, btn_logout = nullptr;
};

struct VipDialogState : DialogBase {
  ServiceSummary summary;
  std::vector<SourceMeta> sources;
  std::vector<VIPStatus> vip_list;
  VipUpdatedCallback on_updated;

  int scroll_y = 0, content_h = 0;
  RECT list_vp_rc{};
  std::vector<VipRowUi> rows;
  HFONT f_body = nullptr, f_bold = nullptr, f_small = nullptr, f_badge = nullptr, f_stamp = nullptr;
  HWND lbl_list_desc = nullptr;
  bool busy_logout = false;

  std::mutex mu;
  std::vector<VIPStatus> pending_vips;
  std::string pending_save_err, pending_save_toast;
  bool pending_save_ok = false, pending_clear_cloud = false;
};

void vip_layout_and_sync(HWND hwnd, const std::shared_ptr<VipDialogState>& st) {
  auto S = [&](int d) { return st->S(d); };
  RECT cli{}; GetClientRect(hwnd, &cli);
  int cw = cli.right - cli.left, ch = cli.bottom - cli.top, pad = S(22);

  int desc_h = S(34);
  MoveWindow(st->lbl_list_desc, pad, S(14), cw - pad * 2, desc_h, FALSE);
  st->list_vp_rc = {pad, S(14) + desc_h + S(10), cw - pad, ch - S(18)};
  int row_h = S(64), row_gap = S(10), bh = S(28), bgap = S(6);
  int total_slots = std::max<int>(1, static_cast<int>(st->sources.size()));
  st->content_h = total_slots * (row_h + row_gap) - row_gap;
  if (st->content_h < 0) st->content_h = 0;
  int vp_h = st->list_vp_rc.bottom - st->list_vp_rc.top;
  st->scroll_y = std::clamp(st->scroll_y, 0, (std::max)(0, st->content_h - vp_h));
  st->update_overlay_sb(hwnd, st->content_h, vp_h, st->scroll_y, st->list_vp_rc.top, false);

  int y = st->list_vp_rc.top - st->scroll_y;
  int card_w = st->list_vp_rc.right - st->list_vp_rc.left;
  for (size_t i = 0; i < st->sources.size() && i < st->rows.size(); ++i) {
    const auto& m = st->sources[i];
    auto& row = st->rows[i];
    auto it = std::find_if(st->vip_list.begin(), st->vip_list.end(), [&](const VIPStatus& v) { return v.platform == m.id && v.logged_in; });
    row.logged_in = (it != st->vip_list.end());
    std::string tstate = row.logged_in ? (it->token_state.empty() ? "untested" : it->token_state) : "none";
    row.tint_color = vip_status_color(st->tg, tstate, row.logged_in);

    std::string sh = m.short_name.empty() ? provider_short_name(m.id) : m.short_name;
    bool alnum = sh.size() >= 3 && sh.size() <= 4 && std::all_of(sh.begin(), sh.end(), [](unsigned char c) { return std::isalnum(c) != 0; });
    row.is_stamp = alnum;
    row.badge_text = alnum ? utf8_to_wide(sh.substr(0, 2) + "\n" + sh.substr(2)) : utf8_to_wide(sh);

    row.status_text = vip_format_summary(row.logged_in ? &(*it) : nullptr, st->summary.read_only);

    row.card_rc = {st->list_vp_rc.left, y, st->list_vp_rc.left + card_w, y + row_h};
    int bsz = S(42), bx0 = row.card_rc.left + S(12), by0 = y + (row_h - bsz) / 2;
    row.badge_rc = {bx0, by0, bx0 + bsz, by0 + bsz};

    int rx = row.card_rc.right - S(12), btn_y = y + (row_h - bh) / 2;
    bool vis = (row.card_rc.bottom > st->list_vp_rc.top && row.card_rc.top < st->list_vp_rc.bottom);
    if (row.btn_logout) ShowWindow(row.btn_logout, SW_HIDE);
    if (!st->summary.read_only) {
      if (row.logged_in && row.btn_logout) {
        int lw = S(58); rx -= lw;
        MoveWindow(row.btn_logout, rx, btn_y, lw, bh, FALSE);
        ShowWindow(row.btn_logout, vis ? SW_SHOW : SW_HIDE);
        EnableWindow(row.btn_logout, !st->busy_logout);
        rx -= bgap;
      }
      if (row.btn_action) {
        int aw = S(60); rx -= aw;
        SetWindowTextW(row.btn_action, row.logged_in ? tr(L"更新", L"Update") : tr(L"登录", L"Sign in"));
        MoveWindow(row.btn_action, rx, btn_y, aw, bh, FALSE);
        ShowWindow(row.btn_action, vis ? SW_SHOW : SW_HIDE);
        EnableWindow(row.btn_action, !st->busy_logout);
        rx -= S(8);
      }
    }
    int tx0 = row.badge_rc.right + S(10);
    if (row.logged_in) {
      int dsz = S(6), dy0 = y + (row_h - dsz) / 2;
      row.dot_rc = {tx0, dy0, tx0 + dsz, dy0 + dsz};
      tx0 += dsz + S(6);
    } else {
      row.dot_rc = {};
    }
    row.text_rc = {tx0, y + S(8), (std::max)(tx0 + S(40), rx), y + row_h - S(8)};
    y += row_h + row_gap;
  }
  RedrawWindow(hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
}

LRESULT vip_msg(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, const std::shared_ptr<VipDialogState>& st) {
  switch (msg) {
    case WM_CREATE: {
      st->init_theme(hwnd);
      auto S = [&](int d) { return st->S(d); };
      st->f_body = st->fonts.add(13, st->dpi);
      st->f_bold = st->fonts.add(15, st->dpi, FW_BOLD);
      st->f_small = st->fonts.add(12, st->dpi);
      st->f_badge = st->fonts.add(13, st->dpi, FW_BOLD);
      st->f_stamp = st->fonts.add(11, st->dpi, FW_BOLD);
      RECT cli{}; GetClientRect(hwnd, &cli);
      int cw = cli.right - cli.left, pad = S(22);

      st->lbl_list_desc = mk_static(hwnd, *st,
          st->summary.read_only
              ? tr(L"平台账号凭据由主用户统一管理，当前可查看登录状态", L"Account cookies are managed by the primary user; view status here")
              : tr(L"支持扫码或输入凭据登录各平台账号，解锁高音质、云歌单与推送", L"Sign in with QR or Cookie to unlock higher quality, cloud playlists, and push"),
          pad, S(16), cw - pad * 2, S(36), st->f_small, false, true);

      st->rows.resize(st->sources.size());
      st->sb_on_scroll = [st](HWND h, int ny) {
        st->scroll_y = ny;
        vip_layout_and_sync(h, st);
        st->update_overlay_sb(h, st->content_h, st->list_vp_rc.bottom - st->list_vp_rc.top, st->scroll_y, st->list_vp_rc.top, true);
      };
      vip_layout_and_sync(hwnd, st);

      std::thread([hwnd, st]() {
        MuzikoClient cli; std::vector<VIPStatus> fresh; std::string err;
        if (cli.fetch_vips(fresh, err) && st->alive.load()) {
          { std::lock_guard<std::mutex> lk(st->mu); st->pending_vips = std::move(fresh); }
          if (st->alive.load()) PostMessageW(hwnd, kMsgVipRefreshed, 1, 0);
        }
      }).detach();
      return 0;
    }
    case kMsgVipRefreshed: {
      std::vector<VIPStatus> fresh;
      { std::lock_guard<std::mutex> lk(st->mu); fresh = std::move(st->pending_vips); }
      if (wp != 0) {
        st->vip_list = std::move(fresh);
        if (st->on_updated) st->on_updated(st->vip_list, false, "", false);
        vip_layout_and_sync(hwnd, st);
      }
      return 0;
    }
    case kMsgVipSaved: {
      bool ok = false, clr = false; std::vector<VIPStatus> next_vips; std::string err, toast;
      {
        std::lock_guard<std::mutex> lk(st->mu);
        ok = st->pending_save_ok; clr = st->pending_clear_cloud;
        next_vips = std::move(st->pending_vips); err = std::move(st->pending_save_err); toast = std::move(st->pending_save_toast);
      }
      st->busy_logout = false;
      if (ok) {
        st->vip_list = std::move(next_vips);
        if (st->on_updated) st->on_updated(st->vip_list, clr, toast, false);
        vip_layout_and_sync(hwnd, st);
      } else {
        if (st->on_updated && !err.empty()) st->on_updated(st->vip_list, false, err, true);
        show_notice(hwnd, tr(L"平台账号", L"Accounts"), utf8_to_wide(err.empty() ? tr_u8("操作失败", "Operation failed") : err));
        vip_layout_and_sync(hwnd, st);
      }
      return 0;
    }
    case WM_PAINT: {
      BufferedPaint bp(hwnd, *st);
      HDC hdc = bp.dc();
      int saved = SaveDC(hdc);
      IntersectClipRect(hdc, st->list_vp_rc.left, st->list_vp_rc.top, st->list_vp_rc.right, st->list_vp_rc.bottom);
      SetBkMode(hdc, TRANSPARENT);
      for (const auto& row : st->rows) {
        if (row.card_rc.bottom <= st->list_vp_rc.top || row.card_rc.top >= st->list_vp_rc.bottom) continue;
        draw_round_box(hdc, row.card_rc, st->S(14), st->tg.card, st->tg.border, 1.0f);
        COLORREF badge_bg = row.logged_in ? blend_rgb(st->tg.card, row.tint_color, 0.14f) : st->tg.surface;
        draw_round_box(hdc, row.badge_rc, st->S(12), badge_bg, row.logged_in ? badge_bg : st->tg.border, row.logged_in ? 0.0f : 1.0f);
        HGDIOBJ old_f = SelectObject(hdc, row.is_stamp ? st->f_stamp : st->f_badge);
        SetTextColor(hdc, row.logged_in ? row.tint_color : st->tg.text_sec);
        RECT brc = row.badge_rc;
        if (row.is_stamp) {
          RECT calc = brc; DrawTextW(hdc, row.badge_text.c_str(), -1, &calc, DT_CALCRECT | DT_CENTER | DT_NOPREFIX);
          int bh = calc.bottom - calc.top, top_off = ((brc.bottom - brc.top) - bh) / 2;
          brc.top += top_off; brc.bottom = brc.top + bh;
          DrawTextW(hdc, row.badge_text.c_str(), -1, &brc, DT_CENTER | DT_NOPREFIX);
        } else {
          DrawTextW(hdc, row.badge_text.c_str(), -1, &brc, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
        }
        if (row.logged_in && row.dot_rc.right > row.dot_rc.left) {
          draw_round_box(hdc, row.dot_rc, (row.dot_rc.bottom - row.dot_rc.top) / 2, row.tint_color, row.tint_color, 0.0f);
        }
        SelectObject(hdc, st->f_small);
        SetTextColor(hdc, row.logged_in ? row.tint_color : st->tg.text_sec);
        RECT trc = row.text_rc, tcalc = trc;
        DrawTextW(hdc, row.status_text.c_str(), -1, &tcalc, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX);
        int th = (std::min)(static_cast<int>(trc.bottom - trc.top), static_cast<int>(tcalc.bottom - tcalc.top));
        trc.top += ((trc.bottom - trc.top) - th) / 2; trc.bottom = trc.top + th;
        DrawTextW(hdc, row.status_text.c_str(), -1, &trc, DT_LEFT | DT_WORDBREAK | DT_NOPREFIX | DT_END_ELLIPSIS);
        SelectObject(hdc, old_f);
      }
      RestoreDC(hdc, saved);
      return 0;
    }
    case WM_MOUSEWHEEL: {
      int vp_h = st->list_vp_rc.bottom - st->list_vp_rc.top;
      if (st->content_h > vp_h) {
        int next_y = std::clamp(st->scroll_y - GET_WHEEL_DELTA_WPARAM(wp) / 3, 0, st->content_h - vp_h);
        if (next_y != st->scroll_y) {
          st->scroll_y = next_y;
          vip_layout_and_sync(hwnd, st);
          st->update_overlay_sb(hwnd, st->content_h, vp_h, st->scroll_y, st->list_vp_rc.top, true);
        }
      }
      return 0;
    }
    case WM_COMMAND: {
      if (LOWORD(wp) == IDCANCEL) { st->close_now(hwnd); return 0; }
      break;
    }
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

constexpr UINT kMsgTfQrLoaded = WM_APP + 65, kMsgTfPolled = WM_APP + 66, kMsgTfCopyDone = WM_APP + 67, kMsgTfImportDone = WM_APP + 68;
constexpr UINT_PTR kTimerTfPoll = 703;
constexpr int kIdTfTabQr = 4101, kIdTfTabText = 4102, kIdTfOpenUrl = 4103, kIdTfCopy = 4104, kIdTfImport = 4105, kIdTfEdit = 4106;

struct TransferDialogState : DialogBase {
  std::string kind, session_id, open_url, pending_err, pending_copy;
  std::vector<uint8_t> pending_png;
  TransferStartResult pending_start;
  TransferPollResult pending_poll;
  TransferImportResult pending_import;
  bool qr_failed = false, qr_loading = false, text_failed = false, is_refresh = false, has_lan = true, copying = false, importing = false;
  int tab = 0;
  RECT tab_seg_rc{}, edit_card_rc{};
  HFONT f_small = nullptr;
  HWND btn_tab_qr = nullptr, btn_tab_text = nullptr, hwnd_qr_status = nullptr, btn_open_url = nullptr;
  HWND hwnd_text_hint = nullptr, hwnd_edit = nullptr, hwnd_text_status = nullptr, btn_copy = nullptr, btn_import = nullptr;
  QrBox qr;
  std::function<void(const TransferImportResult&)> on_imported;
  std::function<void(const std::string&)> on_copy;
  std::atomic<bool> polling{false};
  std::atomic<int> gen{0};
  std::mutex mu;
  bool is_danger_static(HWND c) const override { return (c == hwnd_qr_status && qr_failed) || (c == hwnd_text_status && text_failed); }
  void on_destroy(HWND hwnd) override { ++gen; KillTimer(hwnd, kTimerTfPoll); polling.store(false); qr_loading = false; session_id.clear(); qr.release(); }
};

void stop_transfer_session(HWND hwnd, const std::shared_ptr<TransferDialogState>& st) {
  ++st->gen; KillTimer(hwnd, kTimerTfPoll); st->polling.store(false); st->qr_loading = false; st->session_id.clear();
}

void start_transfer_qr(HWND hwnd, const std::shared_ptr<TransferDialogState>& st, bool refresh = false) {
  stop_transfer_session(hwnd, st); st->qr_failed = false; st->qr_loading = true; st->is_refresh = refresh;
  st->qr.loading = true; st->qr.failed = false; st->qr.expired = false;
  if (!refresh) st->qr.release();
  set_text_redraw(st->hwnd_qr_status, refresh ? tr(L"正在刷新二维码…", L"Refreshing QR code…") : tr(L"正在准备…", L"Preparing…"));
  InvalidateRect(hwnd, &st->qr.rect, FALSE);
  int my_gen = ++st->gen;
  std::thread([hwnd, st, kind = st->kind, my_gen]() {
    MuzikoClient cli; TransferStartResult res; std::string err; bool ok = cli.transfer_start(kind, res, err);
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
  SendMessageW(hwnd, WM_SETREDRAW, FALSE, 0);
  bool qr = (st->tab == 0);
  ShowWindow(st->hwnd_qr_status, qr ? SW_SHOW : SW_HIDE);
  ShowWindow(st->btn_open_url, (qr && !st->open_url.empty()) ? SW_SHOW : SW_HIDE);
  for (HWND h : {st->hwnd_text_hint, st->hwnd_edit, st->hwnd_text_status, st->btn_copy, st->btn_import}) ShowWindow(h, qr ? SW_HIDE : SW_SHOW);
  if (qr) start_transfer_qr(hwnd, st, false); else stop_transfer_session(hwnd, st);
  SendMessageW(hwnd, WM_SETREDRAW, TRUE, 0);
  RedrawWindow(hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
}

LRESULT transfer_dialog_msg(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, const std::shared_ptr<TransferDialogState>& st) {
  switch (msg) {
    case WM_CREATE: {
      st->init_theme(hwnd);
      auto S = [&](int d) { return st->S(d); };
      HFONT font = st->fonts.add(13, st->dpi);
      st->f_small = st->fonts.add(12, st->dpi);
      RECT rc{}; GetClientRect(hwnd, &rc);
      int cw = rc.right - rc.left, ch = rc.bottom - rc.top, pad = S(22), seg_y = S(12);
      RECT ra{}, rb{}; layout_header_seg(cw, seg_y, st->dpi, st->tab_seg_rc, ra, rb);
      int content_top = st->tab_seg_rc.bottom + S(12);
      st->btn_tab_qr = mk_btn(hwnd, tr(L"扫码", L"Scan"), ra.left, ra.top, ra.right - ra.left, ra.bottom - ra.top, kIdTfTabQr, font);
      st->btn_tab_text = mk_btn(hwnd, tr(L"天书", L"Tianshu"), rb.left, rb.top, rb.right - rb.left, rb.bottom - rb.top, kIdTfTabText, font);
      int bh = S(34), by = ch - S(18) - bh, open_w = is_zh() ? S(128) : S(172);
      int stage_h = (std::max)(S(200), by - S(12) - content_top);
      int status_h = S(24), gap_s = S(12);
      int qr_sz = std::clamp(stage_h - status_h - gap_s - S(12), S(160), S(264));
      int qr_y = content_top + (std::max)(0, (stage_h - (qr_sz + gap_s + status_h)) / 2);
      int qr_x = (cw - qr_sz) / 2;
      st->qr.rect = {qr_x, qr_y, qr_x + qr_sz, qr_y + qr_sz};
      st->hwnd_qr_status = mk_static(hwnd, *st, tr(L"正在准备…", L"Preparing…"), pad, qr_y + qr_sz + gap_s, cw - pad * 2, status_h, st->f_small, false, true, SS_CENTER);
      st->btn_open_url = mk_btn(hwnd, tr(L"打开迁移页", L"Open Transfer Page"), (cw - open_w) / 2, by, open_w, bh, kIdTfOpenUrl, font);
      const wchar_t* thint = (st->kind == "vip") ? tr(L"复制平台账号天书，或粘贴导入（含凭据，请勿泄露）", L"Copy account Tianshu, or paste to import (contains credentials)")
                           : (st->kind == "sources" ? tr(L"复制动态音源天书，或粘贴天书 / JSON / 链接导入", L"Copy sources Tianshu, or paste Tianshu / JSON / URL")
                                                    : tr(L"复制用户数据天书，或粘贴天书 / JSON 导入", L"Copy user data Tianshu, or paste Tianshu / JSON"));
      st->hwnd_text_hint = mk_static(hwnd, *st, thint, pad, content_top, cw - pad * 2, S(22), st->f_small, false, true);
      int edit_y = content_top + S(28), card_h = by - edit_y - S(34), ep = S(10);
      st->edit_card_rc = {pad, edit_y, cw - pad, edit_y + card_h};
      st->hwnd_edit = mk_ctrl(hwnd, L"EDIT", L"", WS_TABSTOP | ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN | WS_VSCROLL,
                              st->edit_card_rc.left + ep, st->edit_card_rc.top + ep,
                              (st->edit_card_rc.right - st->edit_card_rc.left) - ep * 2,
                              (st->edit_card_rc.bottom - st->edit_card_rc.top) - ep * 2, font, kIdTfEdit);
      SendMessageW(st->hwnd_edit, EM_SETLIMITTEXT, 0, 0);
      attach_multiline_placeholder(st->hwnd_edit, tr(L"粘贴天书或 JSON 导入", L"Paste Tianshu or JSON to import"),
                                   mix_colorref(st->tg.surface, st->tg.text_sec, 0.72f), st->dpi);
      st->hwnd_text_status = mk_static(hwnd, *st, L"", pad, edit_y + card_h + S(6), cw - pad * 2, S(22), st->f_small, false, true);
      st->btn_copy = mk_btn(hwnd, tr(L"复制天书", L"Copy Tianshu"), pad, by, S(96), bh, kIdTfCopy, font);
      st->btn_import = mk_btn(hwnd, tr(L"导入", L"Import"), cw - pad - S(84), by, S(84), bh, kIdTfImport, font);
      EnableWindow(st->btn_import, FALSE);
      sync_transfer_tab(hwnd, st);
      return 0;
    }
    case WM_PAINT: {
      BufferedPaint bp(hwnd, *st);
      { COLORREF tbg = seg_track_bg(st->tg, false); draw_round_box(bp.dc(), st->tab_seg_rc, (st->tab_seg_rc.bottom - st->tab_seg_rc.top) / 2, tbg, tbg, 0); }
      if (st->tab == 0 && st->has_lan) {
        st->qr.paint(bp.dc(), st->dpi, st->tg, st->f_small);
      } else if (st->tab == 1 && st->edit_card_rc.right > st->edit_card_rc.left) {
        bool focused = (GetFocus() == st->hwnd_edit);
        draw_round_box(bp.dc(), st->edit_card_rc, st->S(12), st->tg.surface, focused ? st->tg.accent : st->tg.border, 1);
      }
      return 0;
    }
    case WM_MOUSEMOVE:
      if (st->tab == 0 && st->has_lan) st->qr.update_hover(hwnd, lp);
      break;
    case WM_MOUSELEAVE:
      st->qr.clear_hover(hwnd);
      break;
    case WM_SETCURSOR: if (st->tab == 0 && st->has_lan && !st->qr_loading && LOWORD(lp) == HTCLIENT && st->qr.hit_cursor(hwnd)) { SetCursor(LoadCursorW(nullptr, IDC_HAND)); return TRUE; } break;
    case WM_LBUTTONUP: if (st->tab == 0 && st->has_lan && !st->qr_loading && st->qr.hit_lp(lp)) { start_transfer_qr(hwnd, st, true); return 0; } break;
    case kMsgTfQrLoaded: {
      if (static_cast<int>(wp) != st->gen.load()) return 0;
      st->qr_loading = false; st->qr.loading = false;
      TransferStartResult sr; std::vector<uint8_t> png; std::string err;
      { std::lock_guard<std::mutex> lk(st->mu); sr = std::move(st->pending_start); png = std::move(st->pending_png); err = st->pending_err; }
      if (!lp || sr.id.empty()) { st->qr_failed = true; st->qr.failed = true; st->open_url.clear(); ShowWindow(st->btn_open_url, SW_HIDE); set_text_redraw(st->hwnd_qr_status, utf8_to_wide(err).c_str()); InvalidateRect(hwnd, &st->qr.rect, FALSE); return 0; }
      st->qr_failed = false; st->qr.failed = false; st->qr.expired = false; st->session_id = sr.id; st->has_lan = sr.has_lan && !png.empty();
      st->open_url = !sr.local_url.empty() ? sr.local_url : sr.url;
      ShowWindow(st->btn_open_url, (st->tab == 0 && !st->open_url.empty()) ? SW_SHOW : SW_HIDE);
      if (st->has_lan) st->qr.set_png(png); else st->qr.release();
      set_text_redraw(st->hwnd_qr_status, st->has_lan
          ? tr(L"其他设备扫码导出或导入数据", L"Scan from another device to transfer")
          : tr(L"未检测到局域网，可点击下方打开迁移页", L"No LAN detected, click below to open transfer page"));
      if (st->tab == 0) InvalidateRect(hwnd, &st->qr.rect, FALSE);
      SetTimer(hwnd, kTimerTfPoll, 1500, nullptr);
      return 0;
    }
    case WM_TIMER:
      if (wp == kTimerTfPoll && !st->session_id.empty() && !st->polling.exchange(true)) {
        std::thread([hwnd, st, sid = st->session_id, g = st->gen.load()]() {
          MuzikoClient cli; TransferPollResult pr; std::string err; bool ok = cli.transfer_poll(sid, pr, err);
          st->polling.store(false);
          if (!ok || !st->alive.load() || st->gen.load() != g) return;
          { std::lock_guard<std::mutex> lk(st->mu); st->pending_poll = std::move(pr); }
          if (st->alive.load()) PostMessageW(hwnd, kMsgTfPolled, static_cast<WPARAM>(g), 0);
        }).detach();
      }
      return 0;
    case kMsgTfPolled: {
      if (static_cast<int>(wp) != st->gen.load()) return 0;
      TransferPollResult pr; { std::lock_guard<std::mutex> lk(st->mu); pr = std::move(st->pending_poll); }
      if (pr.received) { if (pr.kind.empty()) pr.kind = st->kind; if (st->on_imported) st->on_imported(pr); SetWindowTextW(st->hwnd_qr_status, tr(L"已接收数据，可继续传输或关闭窗口", L"Data received, continue or close")); }
      else if (pr.status == "expired") { stop_transfer_session(hwnd, st); st->qr.expired = true; SetWindowTextW(st->hwnd_qr_status, tr(L"二维码已过期，点击二维码刷新", L"QR code expired, click to refresh")); InvalidateRect(hwnd, &st->qr.rect, FALSE); }
      return 0;
    }
    case kMsgTfCopyDone: {
      st->copying = false; EnableWindow(st->btn_copy, TRUE); SendMessageW(st->hwnd_edit, EM_SETREADONLY, st->importing ? TRUE : FALSE, 0);
      std::string txt, err; { std::lock_guard<std::mutex> lk(st->mu); txt = std::move(st->pending_copy); err = st->pending_err; }
      st->text_failed = !(lp && !txt.empty());
      if (!st->text_failed) { if (st->on_copy) st->on_copy(txt); set_text_redraw(st->hwnd_text_status, tr(L"已复制天书", L"Tianshu copied")); }
      else set_text_redraw(st->hwnd_text_status, utf8_to_wide(err.empty() ? tr_u8("当前暂无可导出内容", "Nothing to export") : err).c_str());
      return 0;
    }
    case kMsgTfImportDone: {
      st->importing = false; SendMessageW(st->hwnd_edit, EM_SETREADONLY, st->copying ? TRUE : FALSE, 0);
      EnableWindow(st->btn_import, has_non_space(read_edit_text(st->hwnd_edit)) ? TRUE : FALSE);
      if (lp) {
        st->text_failed = false; TransferImportResult ir; { std::lock_guard<std::mutex> lk(st->mu); ir = std::move(st->pending_import); }
        if (ir.kind.empty()) ir.kind = st->kind;
        if (st->on_imported) st->on_imported(ir);
        st->close_now(hwnd);
      } else {
        std::string err; { std::lock_guard<std::mutex> lk(st->mu); err = st->pending_err; }
        st->text_failed = true; set_text_redraw(st->hwnd_text_status, utf8_to_wide(err.empty() ? tr_u8("导入失败", "Import failed") : err).c_str());
      }
      return 0;
    }
    case WM_DRAWITEM:
      if (lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp); int id = static_cast<int>(dis->CtlID);
        if (id == kIdTfTabQr || id == kIdTfTabText) draw_seg_item(dis, st->tg, st->dpi, st->tab == (id == kIdTfTabText ? 1 : 0), seg_track_bg(st->tg, false), true);
        else draw_themed_button(dis, st->tg, id == kIdTfImport ? BtnStyle::Primary : BtnStyle::Secondary, st->dpi, false, false,
                                id == kIdTfCopy ? BtnIcon::Copy : (id == kIdTfOpenUrl ? BtnIcon::Safari : BtnIcon::None));
        return TRUE;
      }
      break;
    case WM_COMMAND: {
      int id = LOWORD(wp);
      if (id == kIdTfEdit && HIWORD(wp) == EN_CHANGE) {
        st->text_failed = false; if (!st->copying && !st->importing) SetWindowTextW(st->hwnd_text_status, L"");
        EnableWindow(st->btn_import, (!st->importing && has_non_space(read_edit_text(st->hwnd_edit))) ? TRUE : FALSE); InvalidateRect(st->btn_import, nullptr, FALSE); return 0;
      }
      if ((id == kIdTfTabQr && st->tab != 0) || (id == kIdTfTabText && st->tab != 1)) { st->tab = id == kIdTfTabText ? 1 : 0; sync_transfer_tab(hwnd, st); return 0; }
      if (id == kIdTfOpenUrl) { open_http_url_u8(hwnd, st->open_url); return 0; }
      if (id == kIdTfCopy && !st->copying) {
        st->copying = true; st->text_failed = false; EnableWindow(st->btn_copy, FALSE); SendMessageW(st->hwnd_edit, EM_SETREADONLY, TRUE, 0);
        set_text_redraw(st->hwnd_text_status, tr(L"正在导出…", L"Exporting…"));
        std::thread([hwnd, st, kind = st->kind]() {
          MuzikoClient cli; TransferExportResult res; std::string err; bool ok = cli.transfer_export(kind, res, err);
          if (!st->alive.load()) return;
          { std::lock_guard<std::mutex> lk(st->mu); st->pending_copy = (ok && !res.empty) ? res.tianshu : ""; st->pending_err = ok ? (res.empty ? tr_u8("当前暂无可导出内容", "Nothing to export") : "") : (err.empty() ? tr_u8("导出失败", "Export failed") : err); }
          if (st->alive.load()) PostMessageW(hwnd, kMsgTfCopyDone, 0, (ok && !res.empty) ? 1 : 0);
        }).detach();
        return 0;
      }
      if (id == kIdTfImport && !st->importing) {
        std::string raw = trim_ascii_ws(wide_to_utf8(read_edit_text(st->hwnd_edit)));
        if (raw.empty()) return 0;
        st->importing = true; st->text_failed = false; EnableWindow(st->btn_import, FALSE); SendMessageW(st->hwnd_edit, EM_SETREADONLY, TRUE, 0);
        set_text_redraw(st->hwnd_text_status, tr(L"正在导入…", L"Importing…"));
        std::thread([hwnd, st, kind = st->kind, raw]() {
          MuzikoClient cli; TransferImportResult ir; std::string err; bool ok = cli.transfer_import(kind, raw, ir, err);
          if (!st->alive.load()) return;
          { std::lock_guard<std::mutex> lk(st->mu); st->pending_import = std::move(ir); st->pending_err = ok ? "" : (err.empty() ? tr_u8("导入失败", "Import failed") : err); }
          if (st->alive.load()) PostMessageW(hwnd, kMsgTfImportDone, 0, ok ? 1 : 0);
        }).detach();
        return 0;
      }
      if (id == IDCANCEL) { st->close_now(hwnd); return 0; }
      break;
    }
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

// ============================================================================
// 动态音源管理弹窗 (show_sources_dialog)
// ============================================================================

constexpr UINT kMsgSrcOpDone = WM_APP + 69;
constexpr UINT_PTR kTimerSrcCopied = 704;
constexpr WORD kIdSrcCopy = 1001, kIdSrcReset = 1003, kIdSrcTabSw = 1007, kIdSrcTabEd = 1008;

struct SourcesDialogState : DialogBase {
  MuzikoClient::SourcesResult res, pending_res;
  std::string pending_err, pending_keep_id;
  bool pending_exit_edit = false, pending_is_save = false, pending_is_init = false, pending_copy_after = false;
  RECT tab_seg_rc{}, list_rc{}, edit_card_rc{};
  HWND ed_hint = nullptr, ed = nullptr;
  HWND btn_tab_sw = nullptr, btn_tab_ed = nullptr;
  HWND btn_cp = nullptr, btn_reset = nullptr, btn_save = nullptr;
  HFONT font = nullptr, bold_font = nullptr, btn_font = nullptr;
  int scroll_y = 0, content_h = 0, hover_row = -1, hover_btn = 0;
  bool edit_mode = false, busy = false, saving = false, loaded = false, changed = false;
  std::function<void(const std::string&)> on_copy;
  std::function<void(const MuzikoClient::SourcesResult&)> on_saved;
  std::mutex mu;

  static std::string group_of(const std::string& id) {
    if (id.find('.') != std::string::npos) return {};
    auto pos = id.find(':'); return pos == std::string::npos ? "_tab" : id.substr(0, pos);
  }
  static std::string raw_or_empty_obj(std::string raw) { return trim_ascii_ws(raw).empty() ? "{}" : std::move(raw); }
  std::string read_editor_text() const { return normalize_lf(wide_to_utf8(read_edit_text(ed))); }
  int row_h() const { return S(36); }
  int list_pad_x() const { return S(14); }
  int list_pad_y() const { return S(6); }
  RECT row_rect(int idx) const {
    int y = list_rc.top + list_pad_y() + idx * row_h() - scroll_y;
    return {list_rc.left, y, list_rc.right, y + row_h()};
  }
  void row_caps(int idx, bool& has_grp, bool& can_up, bool& can_dn, bool& can_del) const {
    has_grp = can_up = can_dn = can_del = false;
    if (idx < 0 || idx >= static_cast<int>(res.rows.size())) return;
    const std::string& id = res.rows[static_cast<size_t>(idx)].id;
    can_del = (id != "library");
    std::string g = group_of(id);
    if (g.empty()) return;
    has_grp = true;
    for (int i = idx - 1; i >= 0; --i) if (group_of(res.rows[static_cast<size_t>(i)].id) == g) { can_up = true; break; }
    for (int i = idx + 1; i < static_cast<int>(res.rows.size()); ++i) if (group_of(res.rows[static_cast<size_t>(i)].id) == g) { can_dn = true; break; }
  }
  RECT row_btn_rect(const RECT& r, int btn) const {
    int bw = S(24), gap = S(6), pad_r = list_pad_x();
    int x = r.right - pad_r - (4 - btn) * bw - (3 - btn) * gap;
    int y = r.top + (r.bottom - r.top - bw) / 2;
    return {x, y, x + bw, y + bw};
  }
  void hit_test(POINT pt, int& out_row, int& out_btn) const {
    out_row = -1; out_btn = 0;
    if (edit_mode || !PtInRect(&list_rc, pt)) return;
    int rel_y = (pt.y - list_rc.top) + scroll_y - list_pad_y();
    int idx = (rel_y >= 0) ? (rel_y / row_h()) : -1;
    if (idx < 0 || idx >= static_cast<int>(res.rows.size())) return;
    out_row = idx;
    RECT r = row_rect(idx);
    bool hg = false, up = false, dn = false, del = false; row_caps(idx, hg, up, dn, del);
    for (int b = 1; b <= 3; ++b) {
      if (b < 3 && !hg) continue;
      RECT br = row_btn_rect(r, b);
      if (PtInRect(&br, pt)) {
        bool en = ((b == 1 && up) || (b == 2 && dn) || (b == 3 && del));
        out_btn = en ? b : 0;
        return;
      }
    }
    int btn_left = row_btn_rect(r, hg ? 1 : 3).left;
    if (pt.x >= r.left + list_pad_x() && pt.x < btn_left - S(4)) out_btn = 4;
  }
  void set_busy(HWND hwnd, bool on) {
    busy = on; BOOL ready = (!on && loaded) ? TRUE : FALSE;
    for (HWND b : {btn_cp, btn_reset, btn_tab_sw, btn_tab_ed, btn_save}) if (b) EnableWindow(b, ready);
    if (ed) SendMessageW(ed, EM_SETREADONLY, on ? TRUE : FALSE, 0);
    if (!edit_mode && hwnd) InvalidateRect(hwnd, &list_rc, FALSE);
  }
  void sync_view(HWND hwnd) {
    ShowWindow(ed_hint, edit_mode ? SW_SHOW : SW_HIDE); ShowWindow(ed, edit_mode ? SW_SHOW : SW_HIDE);
    if (btn_tab_sw) InvalidateRect(btn_tab_sw, nullptr, FALSE);
    if (btn_tab_ed) InvalidateRect(btn_tab_ed, nullptr, FALSE);
    int view_h = std::max<int>(1, list_rc.bottom - list_rc.top);
    content_h = res.rows.empty() ? 0 : (list_pad_y() * 2 + static_cast<int>(res.rows.size()) * row_h());
    scroll_y = std::clamp(scroll_y, 0, std::max<int>(0, content_h - view_h));
    if (edit_mode) { hover_row = -1; hover_btn = 0; update_overlay_sb(hwnd, 0, view_h, 0, list_rc.top, false); }
    else { update_overlay_sb(hwnd, content_h, view_h, scroll_y, list_rc.top, false); }
    if (hwnd) InvalidateRect(hwnd, &list_rc, FALSE);
  }
  void scroll_to(HWND hwnd, int ny, bool reveal = true) {
    int view_h = std::max<int>(1, list_rc.bottom - list_rc.top);
    ny = std::clamp(ny, 0, std::max<int>(0, content_h - view_h));
    if (ny == scroll_y) return;
    scroll_y = ny;
    POINT pt{};
    if (GetCursorPos(&pt) && ScreenToClient(hwnd, &pt)) hit_test(pt, hover_row, hover_btn);
    else { hover_row = -1; hover_btn = 0; }
    update_overlay_sb(hwnd, content_h, view_h, scroll_y, list_rc.top, reveal);
    InvalidateRect(hwnd, &list_rc, FALSE);
  }
  bool can_close() override { return !saving; }
  void on_destroy(HWND hwnd) override { KillTimer(hwnd, kTimerSrcCopied); }
};

void copy_sources_tianshu(HWND hwnd, const std::shared_ptr<SourcesDialogState>& st) {
  if (st->on_copy) st->on_copy(st->res.tianshu.empty() ? "{}" : st->res.tianshu);
  set_text_redraw(st->btn_cp, tr(L"已复制", L"Copied"), FALSE);
  SetTimer(hwnd, kTimerSrcCopied, 1500, nullptr);
}

void start_sources_op(HWND hwnd, const std::shared_ptr<SourcesDialogState>& st, MuzikoClient::SourcesRequest req,
                      const std::string& keep_id = "", bool exit_edit = false, bool is_save = false, bool is_init = false, bool copy_after = false) {
  if (st->busy) return;
  st->saving = is_save; st->set_busy(hwnd, true);
  std::thread([hwnd, st, req = std::move(req), keep_id, exit_edit, is_save, is_init, copy_after]() {
    MuzikoClient::SourcesResult next; std::string e; bool ok = MuzikoClient{}.manage_sources(req, next, e);
    if (!st->alive.load()) return;
    {
      std::lock_guard<std::mutex> lk(st->mu);
      st->pending_res = std::move(next); st->pending_err = std::move(e); st->pending_keep_id = keep_id;
      st->pending_exit_edit = exit_edit; st->pending_is_save = is_save; st->pending_is_init = is_init; st->pending_copy_after = copy_after;
    }
    if (st->alive.load()) PostMessageW(hwnd, kMsgSrcOpDone, ok ? 1 : 0, 0);
  }).detach();
}

LRESULT sources_dialog_msg(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, const std::shared_ptr<SourcesDialogState>& st) {
  switch (msg) {
    case WM_CREATE: {
      st->init_theme(hwnd);
      auto S = [&](int d) { return st->S(d); };
      st->font = st->fonts.add(13, st->dpi);
      st->bold_font = st->fonts.add(13, st->dpi, FW_SEMIBOLD);
      st->btn_font = st->fonts.add(11, st->dpi, FW_MEDIUM);
      HFONT mono_font = st->fonts.add(13, st->dpi, FW_NORMAL, false, L"Consolas");
      RECT rc{}; GetClientRect(hwnd, &rc);
      int cw = rc.right - rc.left, seg_y = S(12);
      RECT ra{}, rb{}; layout_header_seg(cw, seg_y, st->dpi, st->tab_seg_rc, ra, rb);
      st->btn_tab_sw = mk_btn(hwnd, tr(L"开关", L"Switches"), ra.left, ra.top, ra.right - ra.left, ra.bottom - ra.top, kIdSrcTabSw, st->font);
      st->btn_tab_ed = mk_btn(hwnd, tr(L"编辑", L"Edit"), rb.left, rb.top, rb.right - rb.left, rb.bottom - rb.top, kIdSrcTabEd, st->font);

      int pad = S(16), bh = S(34), bw = S(76), gap = S(6), body_w = cw - pad * 2, body_top = st->tab_seg_rc.bottom + S(12);
      int body_h = rc.bottom - body_top - pad * 2 - bh, hint_h = S(20), hint_gap = S(6);
      st->list_rc = {pad, body_top, pad + body_w, body_top + body_h};
      st->sb_on_scroll = [s = st.get()](HWND h, int ny) { if (!s->edit_mode) s->scroll_to(h, ny, true); };
      st->ed_hint = mk_static(hwnd, *st, tr(L"编辑 muziko.src JSON，或直接粘贴天书 / 配置链接", L"Edit muziko.src JSON, or paste Tianshu / config URL"), pad, body_top, body_w, hint_h, st->font, false, true);
      int ed_top = body_top + hint_h + hint_gap, ed_h = body_h - hint_h - hint_gap, ep = S(10);
      st->edit_card_rc = {pad, ed_top, pad + body_w, ed_top + ed_h};
      st->ed = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | WS_TABSTOP | WS_VSCROLL | WS_HSCROLL | ES_MULTILINE | ES_AUTOVSCROLL | ES_AUTOHSCROLL | ES_WANTRETURN,
                               st->edit_card_rc.left + ep, st->edit_card_rc.top + ep,
                               (st->edit_card_rc.right - st->edit_card_rc.left) - ep * 2,
                               (st->edit_card_rc.bottom - st->edit_card_rc.top) - ep * 2, hwnd, nullptr, nullptr, nullptr);
      SetWindowTheme(st->ed, st->tg.is_dark ? L"DarkMode_Explorer" : L"Explorer", nullptr);
      SendMessageW(st->ed, WM_SETFONT, reinterpret_cast<WPARAM>(mono_font ? mono_font : st->font), TRUE); SendMessageW(st->ed, EM_SETLIMITTEXT, 0, 0);
      attach_multiline_placeholder(st->ed, tr(L"输入 JSON，或粘贴天书 / 配置链接", L"Enter JSON, or paste Tianshu / config URL"),
                                   mix_colorref(st->tg.surface, st->tg.text_sec, 0.72f), st->dpi);
      int by = rc.bottom - pad - bh;
      st->btn_cp = mk_btn(hwnd, tr(L"天书", L"Tianshu"), pad, by, bw, bh, kIdSrcCopy, st->font);
      st->btn_reset = mk_btn(hwnd, tr(L"默认", L"Default"), pad + bw + gap, by, bw, bh, kIdSrcReset, st->font);
      st->btn_save = mk_btn(hwnd, tr(L"保存", L"Save"), cw - pad - bw, by, bw, bh, IDOK, st->font);
      if (st->loaded) {
        SetWindowTextW(st->ed, utf8_to_wide(to_crlf(st->res.json)).c_str());
        st->set_busy(hwnd, false);
        st->sync_view(hwnd);
      } else {
        st->sync_view(hwnd);
        start_sources_op(hwnd, st, {}, "", false, false, true);
      }
      return 0;
    }
    case WM_PAINT: {
      BufferedPaint bp(hwnd, *st);
      HDC hdc = bp.dc();
      auto S = [&](int d) { return st->S(d); };
      { COLORREF tbg = seg_track_bg(st->tg, false); draw_round_box(hdc, st->tab_seg_rc, (st->tab_seg_rc.bottom - st->tab_seg_rc.top) / 2, tbg, tbg, 0); }
      if (st->edit_mode && st->edit_card_rc.right > st->edit_card_rc.left) {
        bool focused = (GetFocus() == st->ed);
        draw_round_box(hdc, st->edit_card_rc, S(12), st->tg.surface, focused ? st->tg.accent : st->tg.border, 1);
      }
      if (!st->edit_mode) {
        draw_round_box(hdc, st->list_rc, S(16), st->tg.card, st->tg.border, 1);
        int saved = SaveDC(hdc);
        RECT inner = st->list_rc; InflateRect(&inner, -1, -1);
        IntersectClipRect(hdc, inner.left, inner.top, inner.right, inner.bottom);
        SetBkMode(hdc, TRANSPARENT);
        int px = st->list_pad_x();
        static const wchar_t* kGlyphs[3] = {L"↑", L"↓", L"✕"};
        for (int i = 0; i < static_cast<int>(st->res.rows.size()); ++i) {
          RECT dr = st->row_rect(i);
          if (dr.bottom <= inner.top || dr.top >= inner.bottom) continue;
          const auto& row = st->res.rows[static_cast<size_t>(i)];
          bool hg = false, up = false, dn = false, del = false;
          st->row_caps(i, hg, up, dn, del);
          if (i > 0) {
            RECT sep{dr.left + px, dr.top, dr.right - px, dr.top + 1};
            FillRect(hdc, &sep, st->tg.br_border);
          }
          if (!st->busy && st->hover_row == i && st->hover_btn == 4) {
            RECT hrc{dr.left + S(6), dr.top + S(2), dr.right - S(6), dr.bottom - S(2)};
            draw_round_box(hdc, hrc, S(8), st->tg.hover, st->tg.hover, 0);
          }
          int cbsz = S(16), cby = dr.top + (dr.bottom - dr.top - cbsz) / 2;
          RECT cb{dr.left + px, cby, dr.left + px + cbsz, cby + cbsz};
          if (row.on) {
            draw_round_box(hdc, cb, S(4), st->tg.accent, st->tg.accent, 0);
            DialogD2D::get().run(hdc, cb, [&](ID2D1DCRenderTarget* rt, ID2D1SolidColorBrush* br, float w, float h) {
              br->SetColor(col_to_d2d(st->tg.on_accent, 1.0f));
              float sw = std::max<float>(1.5f, 1.6f * static_cast<float>(st->dpi) / 96.0f);
              ID2D1StrokeStyle* sst = DialogD2D::get().round_stroke.Get();
              rt->DrawLine(D2D1::Point2F(w * 0.24f, h * 0.52f), D2D1::Point2F(w * 0.44f, h * 0.72f), br, sw, sst);
              rt->DrawLine(D2D1::Point2F(w * 0.44f, h * 0.72f), D2D1::Point2F(w * 0.78f, h * 0.30f), br, sw, sst);
            });
          } else {
            COLORREF cb_stroke = mix_colorref(st->tg.border, st->tg.text_sec, 0.35f);
            draw_round_box(hdc, cb, S(4), st->tg.card, cb_stroke, 1);
          }
          int level = (row.id.find('.') != std::string::npos) ? 2 : (row.id.find(':') != std::string::npos ? 1 : 0);
          int btn_left = st->row_btn_rect(dr, hg ? 1 : 3).left;
          RECT trc{cb.right + S(8), dr.top, btn_left - S(8), dr.bottom};
          HGDIOBJ old_f = SelectObject(hdc, level == 0 ? st->bold_font : st->font);
          SetTextColor(hdc, level == 2 ? st->tg.text_sec : st->tg.text);
          std::wstring lbl = utf8_to_wide(row.label);
          DrawTextW(hdc, lbl.c_str(), -1, &trc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
          SelectObject(hdc, st->btn_font);
          for (int b = 1; b <= 3; ++b) {
            if (b < 3 && !hg) continue;
            bool en = !st->busy && st->loaded && ((b == 1 && up) || (b == 2 && dn) || (b == 3 && del));
            bool hov = en && st->hover_row == i && st->hover_btn == b;
            RECT br = st->row_btn_rect(dr, b);
            COLORREF bfill = hov ? st->tg.hover : (en ? st->tg.bg : mix_colorref(st->tg.card, st->tg.bg, 0.45f));
            COLORREF bstroke = hov ? mix_colorref(st->tg.border, st->tg.text_sec, 0.30f)
                                   : (en ? st->tg.border : mix_colorref(st->tg.card, st->tg.border, 0.50f));
            draw_round_box(hdc, br, S(6), bfill, bstroke, 1);
            COLORREF fg = !en ? mix_colorref(st->tg.card, st->tg.text_sec, 0.35f)
                              : (hov ? (b == 3 ? st->tg.danger : st->tg.text) : st->tg.text_sec);
            SetTextColor(hdc, fg);
            DrawTextW(hdc, kGlyphs[b - 1], -1, &br, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
          }
          SelectObject(hdc, old_f);
        }
        int max_scroll = std::max<int>(0, st->content_h - std::max<int>(1, st->list_rc.bottom - st->list_rc.top));
        if (st->scroll_y > 2) { RECT et{inner.left, inner.top, inner.right, inner.top + 1}; FillRect(hdc, &et, st->tg.br_border); }
        if (st->scroll_y < max_scroll - 2) { RECT eb{inner.left, inner.bottom - 1, inner.right, inner.bottom}; FillRect(hdc, &eb, st->tg.br_border); }
        RestoreDC(hdc, saved);
      }
      return 0;
    }
    case WM_MOUSEMOVE:
      if (!st->edit_mode && !st->busy && st->loaded) {
        int nr = -1, nb = 0;
        st->hit_test({static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))}, nr, nb);
        if (nr != st->hover_row || nb != st->hover_btn) {
          st->hover_row = nr; st->hover_btn = nb;
          InvalidateRect(hwnd, &st->list_rc, FALSE);
        }
      }
      return 0;
    case WM_MOUSELEAVE:
      if (st->hover_row != -1 || st->hover_btn != 0) {
        st->hover_row = -1; st->hover_btn = 0;
        if (!st->edit_mode) InvalidateRect(hwnd, &st->list_rc, FALSE);
      }
      return 0;
    case WM_SETCURSOR:
      if (!st->edit_mode && !st->busy && st->loaded && LOWORD(lp) == HTCLIENT) {
        POINT pt{};
        if (GetCursorPos(&pt) && ScreenToClient(hwnd, &pt)) {
          int nr = -1, nb = 0; st->hit_test(pt, nr, nb);
          if (nb > 0) { SetCursor(LoadCursorW(nullptr, IDC_HAND)); return TRUE; }
        }
      }
      break;
    case WM_LBUTTONUP:
      if (!st->edit_mode && !st->busy && st->loaded) {
        int nr = -1, nb = 0;
        st->hit_test({static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))}, nr, nb);
        if (nr >= 0 && nr < static_cast<int>(st->res.rows.size()) && nb > 0) {
          std::string tid = st->res.rows[static_cast<size_t>(nr)].id;
          MuzikoClient::SourcesRequest req; req.raw = st->res.json.empty() ? "{}" : st->res.json; req.preview = true;
          if (nb == 4) req.toggle = tid;
          else if (nb == 1) req.move = tid + ":up";
          else if (nb == 2) req.move = tid + ":down";
          else if (nb == 3) { if (tid == "library") return 0; req.del = tid; }
          start_sources_op(hwnd, st, std::move(req), tid);
          return 0;
        }
      }
      break;
    case WM_MOUSEWHEEL:
    case WM_VSCROLL:
      if (!st->edit_mode && st->content_h > (st->list_rc.bottom - st->list_rc.top)) {
        int view_h = st->list_rc.bottom - st->list_rc.top;
        st->scroll_to(hwnd, compute_vscroll_pos(hwnd, msg, wp, st->scroll_y, st->content_h, view_h, st->dpi, 36), true);
        return 0;
      }
      break;
    case WM_DRAWITEM:
      if (lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp);
        if (dis->CtlID == kIdSrcTabSw || dis->CtlID == kIdSrcTabEd) {
          bool active = (dis->CtlID == kIdSrcTabSw) ? !st->edit_mode : st->edit_mode;
          draw_seg_item(dis, st->tg, st->dpi, active, seg_track_bg(st->tg, false), true);
          return TRUE;
        }
        draw_themed_button(dis, st->tg, dis->CtlID == IDOK ? BtnStyle::Primary : BtnStyle::Secondary, st->dpi);
        return TRUE;
      }
      break;
    case WM_TIMER:
      if (wp == kTimerSrcCopied) { KillTimer(hwnd, kTimerSrcCopied); set_text_redraw(st->btn_cp, tr(L"天书", L"Tianshu"), FALSE); return 0; }
      break;
    case kMsgSrcOpDone: {
      MuzikoClient::SourcesResult next; std::string err, keep_id; bool exit_edit = false, is_save = false, is_init = false, copy_after = false;
      {
        std::lock_guard<std::mutex> lk(st->mu);
        next = std::move(st->pending_res); err = std::move(st->pending_err); keep_id = std::move(st->pending_keep_id);
        exit_edit = st->pending_exit_edit; is_save = st->pending_is_save; is_init = st->pending_is_init; copy_after = st->pending_copy_after;
      }
      st->saving = false;
      if (!wp) {
        st->set_busy(hwnd, false);
        show_notice(hwnd, tr(L"动态音源", L"Sources"), utf8_to_wide(err.empty() ? (is_init ? tr_u8("加载失败", "Load failed") : tr_u8("操作失败", "Operation failed")) : err));
        if (is_init) st->close_now(hwnd); else if (!st->edit_mode) st->sync_view(hwnd);
        return 0;
      }
      st->loaded = true; st->res = std::move(next);
      if (is_save) { st->changed = true; if (st->on_saved) st->on_saved(st->res); st->close_now(hwnd); return 0; }
      if (exit_edit) st->edit_mode = false;
      SetWindowTextW(st->ed, utf8_to_wide(to_crlf(st->res.json)).c_str());
      st->sync_view(hwnd); st->set_busy(hwnd, false);
      if (copy_after) copy_sources_tianshu(hwnd, st);
      return 0;
    }
    case WM_COMMAND: {
      WORD id = LOWORD(wp);
      if (id == IDCANCEL) { if (!st->saving) st->close_now(hwnd); return 0; }
      if (st->busy || !st->loaded) return 0;
      if (id == kIdSrcCopy) {
        if (st->edit_mode) if (std::string raw = st->read_editor_text(); raw != normalize_lf(st->res.json)) {
          MuzikoClient::SourcesRequest req; req.raw = SourcesDialogState::raw_or_empty_obj(std::move(raw)); req.preview = true;
          start_sources_op(hwnd, st, std::move(req), "", false, false, false, true); return 0;
        }
        copy_sources_tianshu(hwnd, st); return 0;
      }
      if (id == kIdSrcReset) { MuzikoClient::SourcesRequest req; req.use_default = true; req.preview = true; start_sources_op(hwnd, st, std::move(req)); return 0; }
      if ((id == kIdSrcTabSw && st->edit_mode) || (id == kIdSrcTabEd && !st->edit_mode)) {
        if (!st->edit_mode) { st->edit_mode = true; SetWindowTextW(st->ed, utf8_to_wide(to_crlf(st->res.json)).c_str()); st->sync_view(hwnd); }
        else if (std::string raw = st->read_editor_text(); raw == normalize_lf(st->res.json)) { st->edit_mode = false; st->sync_view(hwnd); }
        else { MuzikoClient::SourcesRequest req; req.raw = SourcesDialogState::raw_or_empty_obj(std::move(raw)); req.preview = true; start_sources_op(hwnd, st, std::move(req), "", true); }
        return 0;
      }
      if (id == IDOK) {
        MuzikoClient::SourcesRequest req; req.raw = st->edit_mode ? SourcesDialogState::raw_or_empty_obj(st->read_editor_text()) : (st->res.json.empty() ? "{}" : st->res.json);
        start_sources_op(hwnd, st, std::move(req), "", false, true); return 0;
      }
      break;
    }
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

// ============================================================================
// 主题化「软件更新」弹窗 (WinHTTP + CNG SHA-256 + 原地替换 + MSFTEDIT RTF)
// ============================================================================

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
  DWORD tls = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 | kTls13, redir = WINHTTP_OPTION_REDIRECT_POLICY_DISALLOW_HTTPS_TO_HTTP, status = 0, ssz = sizeof(status);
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
  created = true; std::vector<char> buf(65536); uint64_t last_rep = 0; on_progress(0, total);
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
  auto escape_cmd_val = [](const std::wstring& w, std::string& out) -> bool {
    std::string u8 = wide_to_utf8(w);
    if (u8.empty()) return false;
    out.clear(); out.reserve(u8.size() + 8);
    for (char ch : u8) {
      if (ch == '\r' || ch == '\n' || ch == '"') return false;
      if (ch == '%') out += "%%";
      else out.push_back(ch);
    }
    return true;
  };
  std::string src_esc, dst_esc;
  if (!escape_cmd_val(downloaded_exe, src_esc) || !escape_cmd_val(cur_exe, dst_esc)) {
    err_out = tr_u8("更新路径包含不支持的特殊字符", "Update path contains unsupported characters");
    return false;
  }
  std::error_code ec; DWORD pid = GetCurrentProcessId();
  auto script = std::filesystem::temp_directory_path(ec) / (L"muziko_updater_" + std::to_wstring(pid) + L".cmd");
  std::ostringstream bat;
  bat << "@echo off\r\nchcp 65001 >nul\r\nsetlocal\r\nset \"PID=" << pid << "\"\r\nset \"SRC=" << src_esc << "\"\r\nset \"DST=" << dst_esc
      << "\"\r\nset /a WAITS=0\r\n:wait_loop\r\ntasklist /FI \"PID eq %PID%\" /FO CSV /NH 2>nul | find \"\\\"%PID%\\\"\" >nul\r\n"
      << "if not errorlevel 1 (\r\nset /a WAITS+=1\r\nif %WAITS% LSS 30 (\r\nping -n 2 127.0.0.1 >nul\r\ngoto wait_loop\r\n)\r\n)\r\n"
      << "set /a RETRIES=0\r\n:move_loop\r\nmove /y \"%SRC%\" \"%DST%\" >nul 2>&1\r\nif errorlevel 1 (\r\nset /a RETRIES+=1\r\nif %RETRIES% LSS 15 (\r\nping -n 2 127.0.0.1 >nul\r\ngoto move_loop\r\n)\r\ndel /f /q \"%SRC%\" >nul 2>&1\r\nstart \"\" \"%DST%\"\r\ndel /f /q \"%~f0\" >nul 2>&1\r\nexit /b 1\r\n)\r\nstart \"\" \"%DST%\"\r\ndel /f /q \"%~f0\" >nul 2>&1\r\n";
  if (std::ofstream ofs(script, std::ios::binary | std::ios::trunc); !(ofs << bat.str()).flush()) { err_out = tr_u8("写入更新脚本失败", "Failed to write updater script"); return false; }
  std::wstring cmd = L"cmd.exe /c \"" + script.wstring() + L"\"";
  STARTUPINFOW si{}; si.cb = sizeof(si); si.dwFlags = STARTF_USESHOWWINDOW; si.wShowWindow = SW_HIDE; PROCESS_INFORMATION pi{};
  if (!CreateProcessW(nullptr, cmd.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW | DETACHED_PROCESS, nullptr, nullptr, &si, &pi)) {
    std::filesystem::remove(script, ec); err_out = tr_u8("启动更新脚本失败", "Failed to launch updater script"); return false;
  }
  CloseHandle(pi.hThread); CloseHandle(pi.hProcess); return true;
}

struct UpdateDialogState : DialogBase {
  UpdateInfo info;
  UpdateDialogAction action = UpdateDialogAction::Close;
  bool busy = false, is_error = false, finished_restart = false;
  float progress = 0.0f;
  std::shared_ptr<std::atomic<bool>> cancel = std::make_shared<std::atomic<bool>>(false);
  mutable std::mutex mu;
  std::wstring status_text;
  RECT ver_card_rc{}, notes_rc{}, prog_rc{};
  HFONT f_ver_bold = nullptr, f_ver_small = nullptr;
  HWND lbl_status = nullptr, ed_notes = nullptr, btn_ignore = nullptr, btn_cancel = nullptr, btn_action = nullptr;

  bool can_close() override { std::lock_guard<std::mutex> lk(mu); return !busy; }

  void sync_ui(HWND hwnd) {
    bool b = false, r = false; std::wstring s;
    { std::lock_guard<std::mutex> lk(mu); b = busy; r = finished_restart; s = status_text; }
    set_text_redraw(lbl_status, s.c_str());
    if (btn_ignore) EnableWindow(btn_ignore, !b);
    if (btn_action) { EnableWindow(btn_action, !b); SetWindowTextW(btn_action, b ? tr(L"更新中…", L"Updating…") : (info.can_in_place_exe_update() ? tr(L"立即更新", L"Update Now") : tr(L"前往下载", L"Download"))); }
    if (btn_cancel) SetWindowTextW(btn_cancel, b ? tr(L"取消下载", L"Cancel") : tr(L"稍后", L"Later"));
    InvalidateRect(hwnd, &prog_rc, FALSE);
    if (r) { action = UpdateDialogAction::AppliedAndRestart; close_now(hwnd); }
  }
  bool custom_static_color(HWND c, HDC hdc, LRESULT& out) const override {
    if (!tg.br_card || c != ed_notes) return false;
    SetTextColor(hdc, tg.text); SetBkColor(hdc, tg.card); out = reinterpret_cast<LRESULT>(tg.br_card); return true;
  }
  bool is_danger_static(HWND c) const override { if (c != lbl_status) return false; std::lock_guard<std::mutex> lk(mu); return is_error; }
  void on_destroy(HWND) override { cancel->store(true); }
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
    wchar_t cur_buf[4096]{}; DWORD cn = GetModuleFileNameW(nullptr, cur_buf, 4096);
    std::wstring cur_exe = (cn > 0 && cn < 4096) ? std::wstring(cur_buf, cn) : L"";
    std::error_code ec; std::wstring fname = L"muziko_update_" + std::to_wstring(GetCurrentProcessId()) + L".exe.tmp";
    std::filesystem::path temp_p;
    bool dir_writable = false;
    if (!cur_exe.empty()) {
      auto same = std::filesystem::path(cur_exe).parent_path() / fname;
      if (std::ofstream probe(same, std::ios::binary | std::ios::trunc); probe.is_open()) {
        probe.close(); std::filesystem::remove(same, ec); temp_p = same; dir_writable = true;
      }
    }
    if (!dir_writable) {
      post(false, true, 0.0f, tr(L"当前安装目录不可写，请点击「查看发布页」手动下载更新", L"Install folder is not writable. Please open Release Page to download manually."));
      return;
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
  if (is_zh()) { const std::string f = "Full Changelog", t = "完整变更记录"; for (size_t p = 0; (p = md.find(f, p)) != std::string::npos; p += t.size()) md.replace(p, f.size(), t); }
  return md;
}

std::string markdown_to_rtf(const std::string& md, const DialogThemeGdi& tg) {
  auto rgb = [](COLORREF c) { return "\\red" + std::to_string(GetRValue(c)) + "\\green" + std::to_string(GetGValue(c)) + "\\blue" + std::to_string(GetBValue(c)) + ";"; };
  auto esc = [](std::string& o, const std::string& u8) {
    for (wchar_t wc : utf8_to_wide(u8)) {
      if (wc == L'\\' || wc == L'{' || wc == L'}') { o.push_back('\\'); o.push_back(static_cast<char>(wc)); }
      else if (wc >= 0x20 && wc < 0x7f) o.push_back(static_cast<char>(wc));
      else if (wc >= 0x80) o += "\\u" + std::to_string(static_cast<int16_t>(wc)) + "?";
    }
  };
  auto inline_md = [&](std::string& o, const std::string& s) {
    for (size_t i = 0, n = s.size(); i < n;) {
      if (s[i] == '`') if (size_t e = s.find('`', i + 1); e != std::string::npos) { o += "{\\f1\\fs18\\cf3 "; esc(o, s.substr(i + 1, e - i - 1)); o += "}"; i = e + 1; continue; }
      if (i + 1 < n && s[i] == '*' && s[i + 1] == '*') if (size_t e = s.find("**", i + 2); e != std::string::npos) { o += "{\\b "; esc(o, s.substr(i + 2, e - i - 2)); o += "}"; i = e + 2; continue; }
      if (s[i] == '[') if (size_t rb = s.find("](", i + 1); rb != std::string::npos) if (size_t rp = s.find(')', rb + 2); rp != std::string::npos) { o += "{\\cf3 "; esc(o, s.substr(i + 1, rb - i - 1)); o += "}"; i = rp + 1; continue; }
      size_t j = i + 1;
      while (j < n && s[j] != '`' && s[j] != '[' && !(j + 1 < n && s[j] == '*' && s[j + 1] == '*')) ++j;
      esc(o, s.substr(i, j - i)); i = j;
    }
  };
  std::string out = "{\\rtf1\\ansi\\ansicpg65001\\uc1\\deff0{\\fonttbl{\\f0\\fnil\\fcharset134 Microsoft YaHei UI;}{\\f1\\fmodern\\fcharset0 Consolas;}}{\\colortbl;" + rgb(tg.text) + rgb(tg.text_sec) + rgb(tg.accent) + "}";
  std::istringstream iss(md); std::string line; bool first = true;
  while (std::getline(iss, line)) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    size_t sp = 0; while (sp < line.size() && line[sp] == ' ') ++sp;
    if (sp == line.size()) { if (!first) out += "\\pard\\sa40\\fs10\\par\n"; continue; }
    if (line[sp] == '#') {
      size_t h = sp; while (h < line.size() && line[h] == '#') ++h;
      size_t level = h - sp; while (h < line.size() && line[h] == ' ') ++h;
      out += (first ? "\\pard\\sa60\\f0\\b" : "\\pard\\sb120\\sa60\\f0\\b");
      out += (level <= 1 ? "\\fs23\\cf1 " : (level == 2 ? "\\fs21\\cf1 " : "\\fs20\\cf1 "));
      inline_md(out, line.substr(h)); out += "\\b0\\fs19\\par\n";
    } else if (sp + 1 < line.size() && (line[sp] == '-' || line[sp] == '*' || line[sp] == '+') && line[sp + 1] == ' ') {
      out += "\\pard\\li" + std::to_string(240 + static_cast<int>(sp) * 60) + "\\fi-150\\sa50\\sl260\\slmult1\\f0\\fs19\\cf2\\u8226? \\cf1 ";
      inline_md(out, line.substr(sp + 2)); out += "\\par\n";
    } else {
      out += "\\pard\\sa60\\sl260\\slmult1\\f0\\fs19\\cf1 "; inline_md(out, line.substr(sp)); out += "\\par\n";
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

LRESULT update_dialog_msg(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, const std::shared_ptr<UpdateDialogState>& st) {
  switch (msg) {
    case WM_CREATE: {
      st->init_theme(hwnd);
      auto S = [&](int d) { return st->S(d); };
      st->f_ver_bold = st->fonts.add(15, st->dpi, FW_SEMIBOLD);
      st->f_ver_small = st->fonts.add(12, st->dpi, FW_SEMIBOLD);
      HFONT f2 = st->fonts.add(13, st->dpi), f3 = st->fonts.add(12, st->dpi);
      RECT cli{}; GetClientRect(hwnd, &cli);
      int pad = S(20), cw = cli.right - pad * 2, bh = S(34), sh = S(18), ph = S(6), in = S(12);
      int fy = cli.bottom - pad - bh, py = fy - S(14) - ph, sy = py - S(6) - sh;
      st->ver_card_rc = {pad, S(14), pad + cw, S(76)};
      st->notes_rc = {pad, st->ver_card_rc.bottom + S(12), pad + cw, std::max<int>(st->ver_card_rc.bottom + S(100), sy - S(10))};
      std::string notes_md = st->info.release_notes.empty() ? tr_u8("暂无更新说明。", "No release notes provided.") : normalize_release_notes(st->info.release_notes);
      static HMODULE msftedit = LoadLibraryW(L"Msftedit.dll");
      int nx = st->notes_rc.left + in, ny = st->notes_rc.top + in, nw = st->notes_rc.right - st->notes_rc.left - in * 2, nh = st->notes_rc.bottom - st->notes_rc.top - in * 2;
      if (msftedit) st->ed_notes = CreateWindowExW(0, MSFTEDIT_CLASS, L"", WS_CHILD | WS_VISIBLE | WS_VSCROLL | ES_MULTILINE | ES_READONLY | ES_AUTOVSCROLL, nx, ny, nw, nh, hwnd, nullptr, nullptr, nullptr);
      if (st->ed_notes) {
        SendMessageW(st->ed_notes, EM_SETBKGNDCOLOR, 0, static_cast<LPARAM>(st->tg.card));
        std::string rtf = markdown_to_rtf(notes_md, st->tg); RtfStreamBuf sbuf{rtf.data(), rtf.size(), 0};
        EDITSTREAM es{reinterpret_cast<DWORD_PTR>(&sbuf), 0, rtf_stream_cb};
        SendMessageW(st->ed_notes, EM_STREAMIN, SF_RTF, reinterpret_cast<LPARAM>(&es)); SendMessageW(st->ed_notes, EM_SETSEL, 0, 0);
      } else {
        std::wstring notes = utf8_to_wide(to_crlf(notes_md));
        st->ed_notes = mk_ctrl(hwnd, L"EDIT", notes.c_str(), WS_VSCROLL | ES_MULTILINE | ES_READONLY | ES_AUTOVSCROLL, nx, ny, nw, nh, f2);
      }
      if (st->ed_notes) SetWindowTheme(st->ed_notes, st->tg.is_dark ? L"DarkMode_Explorer" : L"Explorer", nullptr);
      st->lbl_status = mk_static(hwnd, *st, L"", pad, sy, cw, sh, f3, false, true, SS_ENDELLIPSIS);
      st->prog_rc = {pad, py, pad + cw, py + ph};
      int gap = S(8), w_ign = is_zh() ? S(92) : S(106), w_can = is_zh() ? S(76) : S(80), w_act = is_zh() ? S(96) : S(108);
      if (w_ign * 2 + w_can + w_act + gap * 3 > cw) {
        gap = S(6);
        int bw = (std::max)(S(56), (cw - gap * 3) / 4);
        w_ign = w_can = w_act = bw;
      }
      int rx = pad + cw - w_act;
      st->btn_ignore = mk_btn(hwnd, tr(L"忽略此版本", L"Ignore"), pad, fy, w_ign, bh, kIdUpdIgnore, f2);
      HWND btn_rel = mk_btn(hwnd, tr(L"查看发布页", L"Release Page"), pad + w_ign + gap, fy, w_ign, bh, kIdUpdRelease, f2);
      if (st->info.release_url.empty()) EnableWindow(btn_rel, FALSE);
      st->btn_cancel = mk_btn(hwnd, tr(L"稍后", L"Later"), rx - gap - w_can, fy, w_can, bh, IDCANCEL, f2);
      st->btn_action = mk_btn(hwnd, st->info.can_in_place_exe_update() ? tr(L"立即更新", L"Update Now") : tr(L"前往下载", L"Download"), rx, fy, w_act, bh, kIdUpdAction, f2);
      return 0;
    }
    case WM_APP_UPD_STATE: st->sync_ui(hwnd); return 0;
    case WM_PAINT: {
      BufferedPaint bp(hwnd, *st);
      HDC hdc = bp.dc();
      auto S = [&](int d) { return st->S(d); };
      // macOS-aligned version summary card
      draw_round_box(hdc, st->ver_card_rc, S(14), st->tg.card, st->tg.border, 1.0f);
      SetBkMode(hdc, TRANSPARENT);
      std::wstring cur_v = format_version(st->info.current_version.empty() ? APP_VERSION : st->info.current_version);
      std::wstring new_v = format_version(st->info.latest_version);
      int vx = st->ver_card_rc.left + S(16), vy = st->ver_card_rc.top + S(11);
      HGDIOBJ old_f = SelectObject(hdc, st->f_ver_bold);
      SetTextColor(hdc, st->tg.text);
      std::wstring ver_line = cur_v + L"  →  " + new_v;
      RECT vrc{vx, vy, st->ver_card_rc.right - S(84), vy + S(22)};
      RECT vcalc = vrc;
      DrawTextW(hdc, ver_line.c_str(), -1, &vcalc, DT_CALCRECT | DT_SINGLELINE | DT_NOPREFIX);
      DrawTextW(hdc, ver_line.c_str(), -1, &vrc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
      // "最新" accentSoft pill
      std::wstring pill = tr(L"最新", L"NEW");
      SelectObject(hdc, st->f_ver_small);
      RECT pcalc{0, 0, S(80), S(20)};
      DrawTextW(hdc, pill.c_str(), -1, &pcalc, DT_CALCRECT | DT_SINGLELINE | DT_NOPREFIX);
      int pw = (pcalc.right - pcalc.left) + S(16), ph_p = S(20);
      int px = std::min<int>(vcalc.right + S(10), st->ver_card_rc.right - S(16) - pw);
      RECT pill_rc{px, vy + S(1), px + pw, vy + S(1) + ph_p};
      draw_round_box(hdc, pill_rc, ph_p / 2, st->tg.accent_soft, st->tg.accent_soft, 0.0f);
      SetTextColor(hdc, st->tg.accent);
      DrawTextW(hdc, pill.c_str(), -1, &pill_rc, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
      // Meta row: published date · asset size
      std::wstring meta;
      if (!st->info.published_at.empty()) meta += tr(L"发布于 ", L"Published ") + utf8_to_wide(st->info.published_at.substr(0, 10));
      if (st->info.asset_size > 0) { if (!meta.empty()) meta += L"  ·  "; meta += format_bytes_w(st->info.asset_size); }
      if (!meta.empty()) {
        SetTextColor(hdc, st->tg.text_sec);
        RECT mrc{vx, vy + S(25), st->ver_card_rc.right - S(16), st->ver_card_rc.bottom - S(8)};
        DrawTextW(hdc, meta.c_str(), -1, &mrc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
      }
      SelectObject(hdc, old_f);

      draw_round_box(hdc, st->notes_rc, S(14), st->tg.card, st->tg.border, 1.0f);
      float prog = 0.0f; bool busy = false; { std::lock_guard<std::mutex> lk(st->mu); prog = st->progress; busy = st->busy; }
      if (busy || prog > 0.0f) {
        int rad = std::max<int>(2, (st->prog_rc.bottom - st->prog_rc.top) / 2);
        draw_round_box(hdc, st->prog_rc, rad, st->tg.border, st->tg.border, 0.0f);
        if (prog > 0.0f) {
          RECT frc = st->prog_rc;
          frc.right = std::min<int>(st->prog_rc.right, st->prog_rc.left + std::max<int>(rad * 2, static_cast<int>(std::lround((st->prog_rc.right - st->prog_rc.left) * std::clamp(prog, 0.0f, 1.0f)))));
          draw_round_box(hdc, frc, rad, st->tg.accent, st->tg.accent, 0.0f);
        }
      }
      return 0;
    }
    case WM_DRAWITEM:
      if (lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp); int id = static_cast<int>(dis->CtlID);
        draw_themed_button(dis, st->tg, id == kIdUpdAction ? BtnStyle::Primary : (id == kIdUpdIgnore ? BtnStyle::Subtle : BtnStyle::Secondary), st->dpi);
        return TRUE;
      }
      break;
    case WM_COMMAND: {
      int id = LOWORD(wp);
      if (id == IDCANCEL) { bool b = false; { std::lock_guard<std::mutex> lk(st->mu); b = st->busy; } if (b) st->cancel->store(true); else st->close_now(hwnd); return 0; }
      if (id == kIdUpdIgnore) { st->action = UpdateDialogAction::IgnoreVersion; st->close_now(hwnd); return 0; }
      if (id == kIdUpdRelease) { open_http_url_u8(hwnd, st->info.release_url); return 0; }
      if (id == kIdUpdAction) {
        if (st->info.can_in_place_exe_update()) start_in_place_update_worker(hwnd, st);
        else { open_http_url_u8(hwnd, !st->info.download_url.empty() ? st->info.download_url : st->info.release_url); st->close_now(hwnd); }
        return 0;
      }
      break;
    }
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

}  // namespace

// ============================================================================
// 公开 API 实现
// ============================================================================

void set_dialog_theme(const ThemePalette& pal) {
  std::lock_guard<std::mutex> lk(dialog_theme_mutex());
  dialog_theme_storage() = pal; dialog_theme_initialized() = true;
}

const ThemePalette& current_dialog_theme() {
  std::lock_guard<std::mutex> lk(dialog_theme_mutex());
  if (!dialog_theme_initialized()) { dialog_theme_storage() = resolve_theme("auto"); dialog_theme_initialized() = true; }
  return dialog_theme_storage();
}

bool pick_folder(HWND owner, const std::wstring& title, std::string& path_utf8_out) {
  std::wstring wpath;
  bool ok = run_file_dialog<IFileOpenDialog>(CLSID_FileOpenDialog, owner, title, [](IFileOpenDialog* dlg) {
    DWORD opts = 0; dlg->GetOptions(&opts); dlg->SetOptions(opts | FOS_PICKFOLDERS | FOS_PATHMUSTEXIST);
  }, wpath);
  if (ok) path_utf8_out = wide_to_utf8(wpath);
  return ok && !path_utf8_out.empty();
}

bool prompt_text(HWND owner, const std::wstring& title, const std::wstring& label,
                 const std::string& initial_utf8, bool multiline, std::string& value_utf8_out,
                 bool allow_empty, const std::wstring& placeholder, const std::wstring& action_label,
                 const std::wstring& action_url, const std::wstring& ok_label, const std::wstring& ok_empty_label,
                 std::function<bool(const std::string&, std::string&)> on_submit) {
  auto st = std::make_shared<TextPromptState>();
  st->label = label; st->value = utf8_to_wide(initial_utf8); st->placeholder = placeholder;
  st->action_label = action_label; st->action_url = action_url; st->ok_label = ok_label; st->ok_empty_label = ok_empty_label;
  st->on_submit = std::move(on_submit); st->multiline = multiline; st->allow_empty = allow_empty;
  if (!run_modal_dialog(owner, L"MuzikoPromptDialogClass", modal_wnd_proc<TextPromptState, prompt_msg>, title, 460, multiline ? 240 : (label.empty() ? 136 : 172),
                        WS_POPUP | WS_CAPTION | WS_SYSMENU, st,
                        [multiline](HWND dlg, const MSG& m) {
                          if (!multiline && m.message == WM_KEYDOWN && m.wParam == VK_RETURN) { SendMessageW(dlg, WM_COMMAND, IDOK, 0); return true; }
                          return false;
                        }, true) || !st->accepted) return false;
  value_utf8_out = wide_to_utf8(st->value);
  return true;
}

AboutAction show_about(HWND owner, const ServiceSummary& summary, const UserStore& personal,
                       std::wstring* out_cmd, AboutLiveCallback on_live_cmd,
                       const UpdateInfo* available_update, AboutUpdateCheckedCallback on_update_checked) {
  auto st = std::make_shared<AboutDialogState>();
  st->summary = summary; st->live_summary = &summary; st->cur_theme = personal.theme.empty() ? "auto" : personal.theme;
  st->cur_quality = personal.quality; st->cur_close = ConfigStore::load().close_behavior;
  st->cur_proxy = personal.force_proxy; st->cur_auto_check_update = personal.auto_check_update;
  if (available_update && available_update->has_update && !available_update->latest_version.empty()) {
    st->has_available_update = true; st->available_version = available_update->latest_version; st->available_update_info = *available_update;
  }
  st->on_live_cmd = std::move(on_live_cmd); st->on_update_checked = std::move(on_update_checked);

  if (bool is_rem = summary.is_remote(); !is_rem || summary.remote_error.empty()) {
    json::Value about_res; bool about_ok = false;
    auto fetch_about = [](json::Value& out) { std::string err; return MuzikoClient::invoke("about", {}, out, err); };
    if (!is_rem) about_ok = fetch_about(about_res);
    else {
      auto prom = std::make_shared<std::promise<std::pair<bool, json::Value>>>();
      auto cancelled = std::make_shared<std::atomic<bool>>(false);
      auto fut = prom->get_future();
      std::thread([prom, cancelled, fetch_about]() {
        json::Value res; bool ok = (!cancelled->load() && MuzikoBridge::instance().is_open()) ? fetch_about(res) : false;
        if (!cancelled->load()) prom->set_value({ok, std::move(res)});
      }).detach();
      if (fut.wait_for(std::chrono::milliseconds(1200)) == std::future_status::ready) { auto [ok, res] = fut.get(); about_ok = ok; about_res = std::move(res); }
      else cancelled->store(true);
    }
    if (about_ok) if (auto rows = about_res.get("rows"); rows && rows->as_array()) {
      for (const auto& item : *rows->as_array()) {
        auto r = item.as_array(); if (!r || r->size() < 2) continue;
        std::string k = (*r)[0].as_string(), v = (*r)[1].as_string(), u = r->size() > 2 ? (*r)[2].as_string() : "";
        if (k.empty()) continue;
        if (k == "程序版本" || k == "版本" || k == "Version") v = wide_to_utf8(format_version(v));
        st->info_rows.push_back({utf8_to_wide(k), utf8_to_wide(v), utf8_to_wide(u)});
      }
    }
  }
  run_modal_dialog(owner, L"MuzikoAboutSettingsDlg", modal_wnd_proc<AboutDialogState, about_msg>, tr(L"偏好设置", L"Settings"), 600, 640, WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_VSCROLL, st, WS_EX_COMPOSITED);
  if (st->action == AboutAction::Command && out_cmd) *out_cmd = st->clicked_cmd;
  return st->action;
}

void show_vip_dialog(HWND owner, const ServiceSummary& summary, const std::vector<VIPStatus>& vip_list, VipUpdatedCallback on_updated) {
  auto vips = summary.vip_sources(); if (vips.empty()) return;
  if (!summary.read_only) {
    auto st = std::make_shared<VipFlatDialogState>();
    st->sources = std::move(vips); st->vip_list = vip_list; st->on_updated = std::move(on_updated);
    run_modal_dialog(owner, L"MuzikoVipFlatDlg", modal_wnd_proc<VipFlatDialogState, vip_flat_msg>, tr(L"平台账号", L"Accounts"), 500, 500, WS_POPUP | WS_CAPTION | WS_SYSMENU, st, WS_EX_COMPOSITED);
    return;
  }
  auto st = std::make_shared<VipDialogState>();
  st->summary = summary; st->sources = std::move(vips); st->vip_list = vip_list; st->on_updated = std::move(on_updated);
  int rows_n = std::max<int>(1, static_cast<int>(st->sources.size()));
  int dyn_h = 76 + rows_n * 64 + (rows_n - 1) * 10;
  run_modal_dialog(owner, L"MuzikoVipAccountsDlg", modal_wnd_proc<VipDialogState, vip_msg>, tr(L"平台账号", L"Accounts"), 500, dyn_h, WS_POPUP | WS_CAPTION | WS_SYSMENU, st, WS_EX_COMPOSITED);
}

bool confirm_action(HWND owner, const std::wstring& title, const std::wstring& message,
                    const std::wstring& ok_label, const std::wstring& alt_label, bool* alt_out) {
  auto st = std::make_shared<ConfirmState>(); st->message = message; st->ok_label = ok_label; st->alt_label = alt_label;
  run_modal_dialog(owner, L"MuzikoConfirmDlg", modal_wnd_proc<ConfirmState, confirm_msg>, title, 420, 160, WS_POPUP | WS_CAPTION | WS_SYSMENU, st,
                   [&st](HWND dlg, const MSG& m) {
                     if (m.message == WM_KEYDOWN && m.wParam == VK_RETURN) { HWND f = GetFocus(); SendMessageW(dlg, WM_COMMAND, f == st->btn_yes ? IDYES : (st->btn_alt && f == st->btn_alt ? IDRETRY : IDNO), 0); return true; }
                     return false;
                   });
  if (alt_out) *alt_out = st->alt_clicked;
  return st->accepted;
}

QRLoginOutcome show_qr_login(HWND owner, const SourceMeta& meta, std::vector<VIPStatus>& vips_out) {
  auto st = std::make_shared<QRDialogState>();
  st->platform = meta.id; st->platform_name = utf8_to_wide(meta.name.empty() ? provider_short_name(meta.id) : meta.name);
  run_modal_dialog(owner, L"MuzikoQRLoginDlg", modal_wnd_proc<QRDialogState, qr_dialog_msg>, tr(L"扫码登录 · ", L"QR Sign In · ") + st->platform_name, 500, 500, WS_POPUP | WS_CAPTION | WS_SYSMENU, st, WS_EX_COMPOSITED);
  if (st->outcome == QRLoginOutcome::Succeeded && st->has_result_vips) vips_out = std::move(st->result_vips);
  return st->outcome;
}

bool show_transfer_dialog(HWND owner, const std::string& kind, std::function<void(const TransferImportResult&)> on_imported, std::function<void(const std::string&)> on_copy) {
  auto st = std::make_shared<TransferDialogState>();
  st->kind = kind; st->on_imported = std::move(on_imported); st->on_copy = std::move(on_copy);
  std::wstring title = (kind == "vip") ? tr(L"平台账号迁移", L"Platform Accounts Transfer") : (kind == "sources" ? tr(L"动态音源迁移", L"Dynamic Sources Transfer") : tr(L"用户数据迁移", L"User Data Transfer"));
  run_modal_dialog(owner, L"MuzikoTransferDlg", modal_wnd_proc<TransferDialogState, transfer_dialog_msg>, title, 500, 500, WS_POPUP | WS_CAPTION | WS_SYSMENU, st, WS_EX_COMPOSITED);
  return true;
}

bool show_sources_dialog(HWND owner, bool initial_edit, bool& changed_out, std::function<void(const std::string&)> on_copy, std::function<void(const MuzikoClient::SourcesResult&)> on_saved) {
  changed_out = false;
  auto st = std::make_shared<SourcesDialogState>();
  st->edit_mode = initial_edit; st->on_copy = std::move(on_copy); st->on_saved = std::move(on_saved);
  { auto prom = std::make_shared<std::promise<std::pair<bool, MuzikoClient::SourcesResult>>>();
    auto cancelled = std::make_shared<std::atomic<bool>>(false);
    auto fut = prom->get_future();
    std::thread([prom, cancelled]() { MuzikoClient::SourcesResult res; std::string e; bool ok = !cancelled->load() && MuzikoClient{}.manage_sources({}, res, e); if (!cancelled->load()) prom->set_value({ok, std::move(res)}); }).detach();
    if (fut.wait_for(std::chrono::milliseconds(350)) == std::future_status::ready) { auto [ok, res] = fut.get(); if (ok) { st->res = std::move(res); st->loaded = true; } }
    else cancelled->store(true);
  }
  run_modal_dialog(owner, L"MuzikoSourcesDlg", modal_wnd_proc<SourcesDialogState, sources_dialog_msg>, tr(L"动态音源", L"Sources"), 500, 520, WS_POPUP | WS_CAPTION | WS_SYSMENU, st, WS_EX_COMPOSITED, true);
  changed_out = st->changed;
  return st->loaded;
}

AddToPlaylistResult show_add_to_playlist_dialog(HWND owner, const TrackItem& track, const std::vector<PlaylistInfo>& playlists) {
  auto st = std::make_shared<AddToPlaylistState>();
  st->track = track; st->playlists = playlists;
  std::string tkey = track.canonical_key(); st->contains_track.reserve(playlists.size());
  for (const auto& pl : playlists) st->contains_track.push_back(std::any_of(pl.items.begin(), pl.items.end(), [&](const TrackItem& it) { return it.canonical_key() == tkey; }));
  int dlg_h = playlists.empty() ? 200 : std::clamp<int>(190 + static_cast<int>(playlists.size()) * 48, 260, 420);
  run_modal_dialog(owner, L"MuzikoAddToPlaylistDlg", modal_wnd_proc<AddToPlaylistState, add_pl_msg>, tr(L"加入歌单", L"Add to Playlist"), 420, dlg_h, WS_POPUP | WS_CAPTION | WS_SYSMENU, st,
                   [&st](HWND dlg, const MSG& m) {
                     if (m.message == WM_KEYDOWN && m.wParam == VK_RETURN && GetFocus() == st->hwnd_edit) { SendMessageW(dlg, WM_COMMAND, kIdAddPlCreate, 0); return true; }
                     return false;
                   });
  return st->result;
}

void show_track_info(HWND owner, const TrackItem& track, const TrackInfoOptions& opts) {
  auto st = std::make_shared<TrackInfoState>(); st->track = track; st->opts = opts;
  auto add_row = [&](const wchar_t* label, const std::string& val, bool copyable = true, bool is_placeholder = false) {
    if (!val.empty()) st->rows.push_back({label, utf8_to_wide(val), copyable ? val : "", copyable, is_placeholder, {}});
  };
  add_row(tr(L"曲目标题", L"Title"), track.title); add_row(tr(L"歌手频道", L"Artist"), track.artist); add_row(tr(L"所属专辑", L"Album"), track.album);
  std::string kind_lbl = track.kind == "library" ? tr_u8("曲库", "Library") : (track.kind == "online" ? tr_u8("发现", "Discover") : (track.kind == "podcast" ? tr_u8("播客", "Podcast") : (track.kind == "radio" ? tr_u8("电台", "Radio") : track.kind)));
  add_row(tr(L"来源类型", L"Source"), track.source.empty() ? kind_lbl : (kind_lbl + " · " + provider_short_name(track.source) + " (" + track.source + ")"), false);
  add_row(tr(L"曲目编号", L"Item ID"), track.rid); add_row(tr(L"曲库目录", L"Folder"), track.dir); add_row(tr(L"会员标识", L"Access"), track.vip_tag, false);

  std::string tech;
  auto push_tech = [&](const std::string& s) { if (!s.empty()) { if (!tech.empty()) tech += " · "; tech += s; } };
  if (opts.has_quality && track.kind == "online") push_tech(quality_label(opts.quality));
  if (!track.codec.empty()) { std::string up = track.codec; for (char& ch : up) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch))); push_tech(up); }
  if (track.bitrate > 0) push_tech(std::to_string(track.bitrate) + " kbps");
  if (opts.is_proxied) push_tech(tr_u8("代理", "Proxy"));
  add_row(tr(L"音频参数", L"Audio"), tech, false);
  add_row(tr(L"曲目时长", L"Length"), track.duration, false); add_row(tr(L"发布时间", L"Date"), track.pub_date, false);
  if (!track.country.empty()) {
    std::string rname = TrackItem::region_badge_name(track.country, track.kind == "radio");
    std::string up_code = track.country;
    for (char& ch : up_code) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
    add_row(tr(L"国家地区", L"Region"), rname == track.country ? rname : (rname + " (" + up_code + ")"), false);
  }
  add_row(tr(L"所属分类", L"Genre"), track.category, false); add_row(tr(L"曲目标签", L"Tags"), track.tags, false); add_row(tr(L"本地路径", L"File"), track.local_file());
  if (!opts.playback_url.empty()) add_row(opts.is_proxied ? tr(L"代理地址", L"Proxy") : tr(L"播放地址", L"Stream"), opts.playback_url);
  if (opts.is_proxied && track.kind == "online" && !track.source.empty() && !track.rid.empty()) add_row(tr(L"原始地址", L"Origin"), tr_u8("正在解析真实源地址…", "Resolving origin URL…"), false, true);
  if (!track.url.empty() && track.url != opts.playback_url) add_row(tr(L"曲目地址", L"Track"), track.url);
  if (!track.direct_url.empty() && track.direct_url != track.url && track.direct_url != opts.playback_url) add_row(tr(L"直链地址", L"Direct"), track.direct_url);
  if (!track.raw_url.empty() && track.raw_url != track.url && track.raw_url != track.direct_url && track.raw_url != opts.playback_url) add_row(tr(L"来源地址", L"Link"), track.raw_url);
  add_row(tr(L"封面链接", L"Cover"), track.pic);
  run_modal_dialog(owner, L"MuzikoTrackInfoDlg", modal_wnd_proc<TrackInfoState, track_info_msg>, tr(L"曲目详情", L"Track Info"), 500, 520, WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_VSCROLL, st);
}

UpdateDialogAction show_update_dialog(HWND owner, const UpdateInfo& info) {
  auto st = std::make_shared<UpdateDialogState>(); st->info = info;
  run_modal_dialog(owner, L"MuzikoUpdateDlg", modal_wnd_proc<UpdateDialogState, update_dialog_msg>, tr(L"发现新版本", L"Update Available"), 500, 420, WS_POPUP | WS_CAPTION | WS_SYSMENU, st);
  return st->action;
}

namespace {

constexpr UINT_PTR kTimerGlobalToastHide = 9101;

struct GlobalToastState {
  HWND hwnd = nullptr;
  HWND anchor = nullptr;
  std::string msg;
  bool is_error = false;
  bool persist = false;
  bool dismissible = false;
  bool visible = false;
  UINT dpi = 96;
  int w = 0;
  int h = 0;
};

GlobalToastState& global_toast() {
  static GlobalToastState s;
  return s;
}

HWND resolve_toast_anchor(HWND fallback) {
  HWND active = GetActiveWindow();
  if (active && IsWindow(active) && IsWindowVisible(active)) {
    DWORD pid = 0;
    GetWindowThreadProcessId(active, &pid);
    if (pid == GetCurrentProcessId() && active != global_toast().hwnd) return active;
  }
  if (fallback && IsWindow(fallback)) {
    HWND pop = GetLastActivePopup(fallback);
    if (pop && IsWindow(pop) && IsWindowVisible(pop) && pop != global_toast().hwnd) return pop;
    if (IsWindowVisible(fallback)) return fallback;
  }
  if (global_toast().anchor && IsWindow(global_toast().anchor) && IsWindowVisible(global_toast().anchor)) {
    return global_toast().anchor;
  }
  return nullptr;
}

void position_toast_window(HWND hwnd, HWND anchor, int pw, int ph) {
  RECT wr{};
  if (anchor && IsWindow(anchor) && IsWindowVisible(anchor)) {
    GetWindowRect(anchor, &wr);
  } else {
    wr = monitor_work_rect(hwnd);
  }
  RECT work = monitor_work_rect(anchor && IsWindow(anchor) ? anchor : hwnd);
  int x = wr.left + (wr.right - wr.left - pw) / 2;
  int y = wr.top + (wr.bottom - wr.top - ph) / 2;
  if (anchor && IsWindow(anchor)) {
    RECT cli{};
    if (GetClientRect(anchor, &cli)) {
      POINT pt{cli.left, cli.top};
      ClientToScreen(anchor, &pt);
      x = pt.x + ((cli.right - cli.left) - pw) / 2;
      y = pt.y + ((cli.bottom - cli.top) - ph) / 2;
    }
  }
  x = std::clamp<int>(x, work.left + 8, std::max<int>(work.left + 8, work.right - pw - 8));
  y = std::clamp<int>(y, work.top + 8, std::max<int>(work.top + 8, work.bottom - ph - 8));
  SetWindowPos(hwnd, HWND_TOPMOST, x, y, pw, ph, SWP_NOACTIVATE | SWP_SHOWWINDOW);
}

void render_toast_layered(GlobalToastState& ts) {
  if (!ts.hwnd || !ts.visible || ts.msg.empty()) return;
  HWND anchor = resolve_toast_anchor(ts.anchor);
  if (anchor) ts.anchor = anchor;
  UINT dpi = GetDpiForWindow(anchor && IsWindow(anchor) ? anchor : ts.hwnd);
  if (dpi == 0) dpi = 96;
  ts.dpi = dpi;

  std::wstring wt = utf8_to_wide((ts.persist && ts.dismissible) ? (ts.msg + "  ×") : ts.msg);
  if (wt.empty()) return;

  Microsoft::WRL::ComPtr<ID2D1Factory> d2d_fac;
  Microsoft::WRL::ComPtr<IDWriteFactory> dw_fac;
  if (FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, d2d_fac.GetAddressOf())) ||
      FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory), reinterpret_cast<IUnknown**>(dw_fac.GetAddressOf())))) {
    return;
  }

  float font_sz = static_cast<float>(scale_px(13, dpi));
  Microsoft::WRL::ComPtr<IDWriteTextFormat> fmt;
  if (FAILED(dw_fac->CreateTextFormat(L"Microsoft YaHei UI", nullptr, DWRITE_FONT_WEIGHT_MEDIUM,
                                      DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                      font_sz, L"", fmt.GetAddressOf())) || !fmt) {
    return;
  }
  fmt->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
  fmt->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
  fmt->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);

  float max_tw = static_cast<float>(scale_px(480, dpi));
  Microsoft::WRL::ComPtr<IDWriteTextLayout> lay;
  float text_w = static_cast<float>(wt.size()) * font_sz;
  if (SUCCEEDED(dw_fac->CreateTextLayout(wt.c_str(), static_cast<UINT32>(wt.size()), fmt.Get(), max_tw, static_cast<float>(scale_px(36, dpi)), lay.GetAddressOf())) && lay) {
    DWRITE_TEXT_METRICS tm{};
    if (SUCCEEDED(lay->GetMetrics(&tm))) text_w = std::ceil(tm.widthIncludingTrailingWhitespace);
  }

  int pad_x = scale_px(20, dpi);
  int pill_h = scale_px(38, dpi);
  int pill_w = std::clamp<int>(static_cast<int>(text_w) + pad_x * 2, scale_px(120, dpi), scale_px(520, dpi));
  int shadow_pad = scale_px(10, dpi);
  int bw = pill_w + shadow_pad * 2;
  int bh = pill_h + shadow_pad * 2;
  ts.w = bw;
  ts.h = bh;

  BITMAPINFO bmi{};
  bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bmi.bmiHeader.biWidth = bw;
  bmi.bmiHeader.biHeight = -bh;
  bmi.bmiHeader.biPlanes = 1;
  bmi.bmiHeader.biBitCount = 32;
  bmi.bmiHeader.biCompression = BI_RGB;

  void* bits = nullptr;
  HDC screen_dc = GetDC(nullptr);
  HDC mem_dc = CreateCompatibleDC(screen_dc);
  HBITMAP dib = CreateDIBSection(screen_dc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
  if (!dib || !mem_dc) {
    if (dib) DeleteObject(dib);
    if (mem_dc) DeleteDC(mem_dc);
    if (screen_dc) ReleaseDC(nullptr, screen_dc);
    return;
  }
  std::memset(bits, 0, static_cast<size_t>(bw) * static_cast<size_t>(bh) * 4);
  HGDIOBJ old_bmp = SelectObject(mem_dc, dib);

  D2D1_RENDER_TARGET_PROPERTIES props = D2D1::RenderTargetProperties(
      D2D1_RENDER_TARGET_TYPE_DEFAULT,
      D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED),
      96.0f, 96.0f);
  Microsoft::WRL::ComPtr<ID2D1DCRenderTarget> rt;
  if (SUCCEEDED(d2d_fac->CreateDCRenderTarget(&props, rt.GetAddressOf())) && rt) {
    RECT rc{0, 0, bw, bh};
    if (SUCCEEDED(rt->BindDC(mem_dc, &rc))) {
      const ThemePalette& pal = current_dialog_theme();
      float r = static_cast<float>(pill_h) * 0.5f;
      float l = static_cast<float>(shadow_pad);
      float t = static_cast<float>(shadow_pad);
      float ri = l + static_cast<float>(pill_w);
      float b = t + static_cast<float>(pill_h);

      rt->BeginDraw();
      rt->Clear(D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.0f));
      Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> br;
      if (SUCCEEDED(rt->CreateSolidColorBrush(D2D1::ColorF(0, 0, 0, 0.16f), br.GetAddressOf())) && br) {
        rt->FillRoundedRectangle(D2D1::RoundedRect({l, t + static_cast<float>(scale_px(3, dpi)), ri, b + static_cast<float>(scale_px(3, dpi))}, r, r), br.Get());
        D2D1_COLOR_F bg = ts.is_error ? pal.danger : pal.text_primary;
        bg.a = 0.96f;
        br->SetColor(bg);
        rt->FillRoundedRectangle(D2D1::RoundedRect({l, t, ri, b}, r, r), br.Get());
        D2D1_COLOR_F fg = ts.is_error ? D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f) : pal.bg;
        fg.a = 1.0f;
        br->SetColor(fg);
        rt->DrawText(wt.c_str(), static_cast<UINT32>(wt.size()), fmt.Get(), {l + pad_x * 0.5f, t, ri - pad_x * 0.5f, b}, br.Get(), D2D1_DRAW_TEXT_OPTIONS_CLIP);
      }
      rt->EndDraw();
    }
  }

  position_toast_window(ts.hwnd, anchor, bw, bh);
  POINT pt_src{0, 0};
  SIZE sz{bw, bh};
  BLENDFUNCTION bf{AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
  UpdateLayeredWindow(ts.hwnd, screen_dc, nullptr, &sz, mem_dc, &pt_src, 0, &bf, ULW_ALPHA);

  SelectObject(mem_dc, old_bmp);
  DeleteObject(dib);
  DeleteDC(mem_dc);
  ReleaseDC(nullptr, screen_dc);
}

LRESULT CALLBACK toast_wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto& ts = global_toast();
  switch (msg) {
    case WM_TIMER:
      if (wp == kTimerGlobalToastHide) {
        hide_toast();
        return 0;
      }
      break;
    case WM_LBUTTONUP:
      if (ts.persist && ts.dismissible) {
        hide_toast();
        return 0;
      }
      break;
    case WM_SETCURSOR:
      if (ts.persist && ts.dismissible && LOWORD(lp) == HTCLIENT) {
        SetCursor(LoadCursorW(nullptr, IDC_HAND));
        return TRUE;
      }
      break;
    case WM_MOUSEACTIVATE:
      return MA_NOACTIVATE;
    default:
      break;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

HWND ensure_toast_window() {
  auto& ts = global_toast();
  if (ts.hwnd && IsWindow(ts.hwnd)) return ts.hwnd;
  static bool reg = false;
  HINSTANCE inst = GetModuleHandleW(nullptr);
  if (!reg) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = toast_wnd_proc;
    wc.hInstance = inst;
    wc.lpszClassName = L"MuzikoToastPopup";
    RegisterClassExW(&wc);
    reg = true;
  }
  ts.hwnd = CreateWindowExW(
      WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TOPMOST | WS_EX_TRANSPARENT,
      L"MuzikoToastPopup", L"", WS_POPUP,
      0, 0, 1, 1, nullptr, nullptr, inst, nullptr);
  return ts.hwnd;
}

}  // namespace

void show_toast(HWND owner, const std::string& msg, bool is_error, bool persist, bool dismissible) {
  if (msg.empty()) return;
  HWND hwnd = ensure_toast_window();
  if (!hwnd) return;
  auto& ts = global_toast();
  if (owner && IsWindow(owner)) ts.anchor = owner;
  ts.msg = msg;
  ts.is_error = is_error;
  ts.persist = persist;
  ts.dismissible = dismissible;
  ts.visible = true;
  LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
  if (persist && dismissible) ex &= ~WS_EX_TRANSPARENT;
  else ex |= WS_EX_TRANSPARENT;
  SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex);
  KillTimer(hwnd, kTimerGlobalToastHide);
  render_toast_layered(ts);
  if (!persist) {
    UINT dur = (is_error || utf8_to_wide(msg).size() >= 20) ? 3500U : 2000U;
    SetTimer(hwnd, kTimerGlobalToastHide, dur, nullptr);
  }
}

void hide_toast() {
  auto& ts = global_toast();
  ts.visible = false;
  ts.msg.clear();
  if (ts.hwnd && IsWindow(ts.hwnd)) {
    KillTimer(ts.hwnd, kTimerGlobalToastHide);
    ShowWindow(ts.hwnd, SW_HIDE);
  }
}

void sync_toast_theme() {
  auto& ts = global_toast();
  if (ts.visible && ts.hwnd && IsWindow(ts.hwnd)) render_toast_layered(ts);
}

void sync_toast_pos(HWND anchor) {
  auto& ts = global_toast();
  if (!ts.visible || !ts.hwnd || !IsWindow(ts.hwnd)) return;
  HWND target = resolve_toast_anchor(anchor ? anchor : ts.anchor);
  if (target) ts.anchor = target;
  if (ts.w > 0 && ts.h > 0) position_toast_window(ts.hwnd, target, ts.w, ts.h);
}

bool is_toast_visible() {
  return global_toast().visible;
}

}  // namespace muziko::dialogs
