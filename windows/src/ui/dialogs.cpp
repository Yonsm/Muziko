#include "ui/dialogs_internal.hpp"

#include <shobjidl.h>

#include <cstring>

namespace muziko::dialogs {
namespace {

std::mutex& dialog_theme_mutex() { static std::mutex mu; return mu; }
ThemePalette& dialog_theme_storage() { static ThemePalette pal; return pal; }
bool& dialog_theme_initialized() { static bool init = false; return init; }

}  // namespace

namespace detail {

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

HFONT make_ui_font(int dip_size, UINT dpi, int weight, bool underline, const wchar_t* face) {
  return CreateFontW(-scale_px(dip_size, dpi), 0, 0, 0, weight, FALSE, underline ? TRUE : FALSE, FALSE,
                     DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_SWISS, face);
}

DialogD2D& DialogD2D::get() { static DialogD2D inst; return inst; }

bool DialogD2D::ensure() {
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

void draw_round_box(HDC hdc, const RECT& rc, int radius, COLORREF fill, COLORREF stroke, int stroke_w, bool dashed, float fill_alpha) {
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


void draw_themed_button(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg, BtnStyle style, UINT dpi,
                        bool active, bool on_card, BtnIcon icon) {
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

void draw_themed_button_spinner(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg, UINT dpi, int frame, bool on_card) {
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

void draw_theme_swatch(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg, COLORREF c1, COLORREF c2, bool active, UINT dpi, bool on_card) {
  if (!dis || !dis->hDC) return;
  MemDcGuard buf(dis->hDC, dis->rcItem);
  if (!buf.valid()) return;
  HDC hdc = buf.dc(); RECT lrc = buf.rc();
  bool disabled = (dis->itemState & ODS_DISABLED) != 0;
  bool hov = !disabled && is_btn_hovered(dis->hwndItem);
  COLORREF host = on_card ? tg.card : tg.bg;
  FillRect(hdc, &lrc, on_card ? tg.br_card : tg.br_bg);
  DialogD2D::get().run(hdc, lrc, [&](ID2D1DCRenderTarget* rt, ID2D1SolidColorBrush* br, float fw, float fh) {
    float cx = fw * 0.5f, cy = fh * 0.5f;
    float r = std::max<float>(4.0f, std::min<float>(fw, fh) * 0.5f - static_cast<float>(scale_px(4, dpi)));
    if ((active || hov) && !disabled) {
      br->SetColor(col_to_d2d(active ? tg.accent : tg.text_sec, active ? 1.0f : 0.45f));
      rt->DrawEllipse(D2D1::Ellipse({cx, cy}, r + static_cast<float>(scale_px(2, dpi)), r + static_cast<float>(scale_px(2, dpi))), br,
                      std::max<float>(1.6f, static_cast<float>(scale_px(2, dpi))));
    }
    COLORREF fc1 = disabled ? mix_colorref(host, c1, 0.32f) : c1;
    COLORREF fc2 = disabled ? mix_colorref(host, c2, 0.32f) : c2;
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
    br->SetColor(col_to_d2d((active && !disabled) ? host : tg.border, 1.0f));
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

static bool owner_client_screen_rect(HWND owner, RECT& out) {
  if (!owner || !IsWindow(owner) || !IsWindowVisible(owner) || IsIconic(owner)) return false;
  RECT cli{};
  if (!GetClientRect(owner, &cli) || cli.right <= cli.left || cli.bottom <= cli.top) return false;
  POINT pt{cli.left, cli.top};
  if (!ClientToScreen(owner, &pt)) return false;
  out = {pt.x, pt.y, pt.x + (cli.right - cli.left), pt.y + (cli.bottom - cli.top)};
  return true;
}

POINT center_dialog_pos(HWND owner, int w, int h) {
  RECT rc{}, work = monitor_work_rect(owner);
  if (!owner_client_screen_rect(owner, rc)) rc = work;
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

HWND mk_ctrl(HWND parent, const wchar_t* cls, const wchar_t* text, DWORD style, int x, int y, int w, int h, HFONT font, int id, DWORD ex) {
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
HWND mk_centered_single_edit(HWND parent, const wchar_t* text, const RECT& box, HFONT font, UINT dpi, int id, DWORD extra) {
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
  (void)focused;
  draw_round_box(hdc, box, scale_px(10, dpi), tg.surface, tg.border, 1);
}
HWND mk_static(HWND parent, DialogBase& base, const wchar_t* text, int x, int y, int w, int h, HFONT font, bool in_card, bool muted, DWORD extra) {
  HWND c = mk_ctrl(parent, L"STATIC", text, SS_NOPREFIX | extra, x, y, w, h, font);
  if (in_card) base.card_statics.push_back(c);
  if (muted) base.muted_statics.push_back(c);
  return c;
}

int measure_wrapped_text_h(HWND hwnd, HFONT font, const std::wstring& text, int width, int min_h, int max_h, int extra) {
  int h = min_h;
  if (HDC hdc = GetDC(hwnd)) {
    HGDIOBJ old = SelectObject(hdc, font);
    RECT calc{0, 0, width, 0}; DrawTextW(hdc, text.c_str(), -1, &calc, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX);
    SelectObject(hdc, old); ReleaseDC(hwnd, hdc);
    h = std::clamp<int>(calc.bottom + extra, min_h, max_h);
  }
  return h;
}

SIZE modal_max_client_px(HWND owner, HWND fallback, UINT dpi) {
  RECT nc{0, 0, 0, 0};
  AdjustWindowRectExForDpi(&nc, WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU, FALSE, 0, dpi);
  int nc_w = nc.right - nc.left, nc_h = nc.bottom - nc.top;
  int max_w = 0, max_h = 0;
  RECT orc{};
  if (owner_client_screen_rect(owner, orc) && (orc.bottom - orc.top) >= scale_px(360, dpi)) {
    max_w = (orc.right - orc.left) - nc_w - scale_px(24, dpi);
    max_h = (orc.bottom - orc.top) - nc_h - scale_px(16, dpi);
  }
  RECT work = monitor_work_rect(owner ? owner : fallback);
  int wa_w = (work.right - work.left) - nc_w - scale_px(24, dpi);
  int wa_h = (work.bottom - work.top) - nc_h - scale_px(48, dpi);
  if (wa_w > 0) max_w = (max_w > 0) ? (std::min)(max_w, wa_w) : wa_w;
  if (wa_h > 0) max_h = (max_h > 0) ? (std::min)(max_h, wa_h) : wa_h;
  return {max_w, max_h};
}

void fit_dialog_height(HWND hwnd, int target_cli_h, bool recenter) {
  RECT win_rc{}, cli_rc{}; GetWindowRect(hwnd, &win_rc); GetClientRect(hwnd, &cli_rc);
  int cur_cli_h = cli_rc.bottom - cli_rc.top;
  HWND owner = GetWindow(hwnd, GW_OWNER);
  UINT dpi = GetDpiForWindow(hwnd);
  if (!dpi) dpi = 96;
  int max_cli_h = static_cast<int>(modal_max_client_px(owner, hwnd, dpi).cy);
  if (max_cli_h > 0) target_cli_h = (std::min)(target_cli_h, (std::max)(scale_px(160, dpi), max_cli_h));
  if (target_cli_h == cur_cli_h) return;
  int new_w = win_rc.right - win_rc.left, new_h = target_cli_h + ((win_rc.bottom - win_rc.top) - cur_cli_h);
  if (recenter) {
    POINT cp = center_dialog_pos(owner, new_w, new_h);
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

bool handle_common_theme_msg(HWND /*hwnd*/, UINT msg, WPARAM wp, LPARAM lp, const DialogBase& base, LRESULT& out, bool is_danger_static) {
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

COLORREF seg_track_bg(const DialogThemeGdi& tg, bool on_card) {
  if (on_card) return tg.is_dark ? mix_colorref(tg.card, tg.border, 0.65f) : mix_colorref(tg.card, tg.border, 0.72f);
  return tg.seg_track;
}

void draw_seg_item(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg, UINT dpi, bool active, COLORREF track_bg, bool header_style,
                   bool has_dot, COLORREF dot_col) {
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
  }
  if (msg == WM_SIZE || msg == WM_SETTEXT || msg == WM_CHAR || msg == WM_KEYUP || msg == WM_PASTE || msg == WM_CUT || msg == WM_CLEAR || msg == WM_UNDO) { RECT r{}; SendMessageW(hwnd, EM_GETRECT, 0, reinterpret_cast<LPARAM>(&r)); bool need = SendMessageW(hwnd, EM_GETLINECOUNT, 0, 0) * scale_px(17, cue->dpi) > (r.bottom - r.top); if (need != ((GetWindowLongW(hwnd, GWL_STYLE) & WS_VSCROLL) != 0)) ShowScrollBar(hwnd, SB_VERT, need); }
  return res;
}

void attach_multiline_placeholder(HWND edit, const std::wstring& placeholder, COLORREF color, UINT dpi) {
  if (!edit || GetPropW(edit, kPropEditCue)) return;
  ShowScrollBar(edit, SB_VERT, FALSE);
  auto* cue = new MultilineEditCue{nullptr, placeholder, color, dpi};
  cue->orig = reinterpret_cast<WNDPROC>(SetWindowLongPtrW(edit, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(multiline_edit_cue_proc)));
  SetPropW(edit, kPropEditCue, reinterpret_cast<HANDLE>(cue));
}


}  // namespace detail

using namespace detail;
namespace {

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
      fit_dialog_height(hwnd, btn_y + bh + st->S(20));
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
        fit_dialog_height(hwnd, by + bh + pad);
        SetFocus(st->btn_yes);
      } else {
        if (!st->alt_label.empty()) st->btn_alt = mk_btn(hwnd, st->alt_label.c_str(), pad, by, bw, bh, IDRETRY, font);
        st->btn_yes = mk_btn(hwnd, st->ok_label.empty() ? tr(L"确定", L"Confirm") : st->ok_label.c_str(), cw - pad - bw * 2 - gap, by, bw, bh, IDYES, font);
        st->btn_no = mk_btn(hwnd, tr(L"取消", L"Cancel"), cw - pad - bw, by, bw, bh, IDNO, font);
        fit_dialog_height(hwnd, by + bh + pad);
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

}  // namespace

namespace detail {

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

}  // namespace detail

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

struct ToastD2D {
  Microsoft::WRL::ComPtr<IDWriteFactory> dw_fac;
  Microsoft::WRL::ComPtr<ID2D1DCRenderTarget> rt;
  Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> br;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> fmt;
  UINT fmt_dpi = 0;

  bool ensure(UINT dpi) {
    if (!DialogD2D::get().ensure() || !DialogD2D::get().factory) return false;
    if (!dw_fac && FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                                              reinterpret_cast<IUnknown**>(dw_fac.GetAddressOf())))) {
      return false;
    }
    if (!rt) {
      D2D1_RENDER_TARGET_PROPERTIES props = D2D1::RenderTargetProperties(
          D2D1_RENDER_TARGET_TYPE_DEFAULT,
          D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED),
          96.0f, 96.0f);
      if (FAILED(DialogD2D::get().factory->CreateDCRenderTarget(&props, rt.GetAddressOf())) || !rt) return false;
    }
    if (!br && FAILED(rt->CreateSolidColorBrush(D2D1::ColorF(0, 0, 0, 1), br.GetAddressOf()))) return false;
    if (!fmt || fmt_dpi != dpi) {
      fmt.Reset();
      float font_sz = static_cast<float>(scale_px(13, dpi));
      if (FAILED(dw_fac->CreateTextFormat(L"Microsoft YaHei UI", nullptr, DWRITE_FONT_WEIGHT_MEDIUM,
                                          DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                          font_sz, L"", fmt.GetAddressOf())) || !fmt) {
        return false;
      }
      fmt->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
      fmt->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
      fmt->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
      fmt_dpi = dpi;
    }
    return true;
  }

  void reset_target() { br.Reset(); rt.Reset(); }
  static ToastD2D& get() { static ToastD2D inst; return inst; }
};

void render_toast_layered(GlobalToastState& ts) {
  if (!ts.hwnd || !ts.visible || ts.msg.empty()) return;
  HWND anchor = resolve_toast_anchor(ts.anchor);
  if (anchor) ts.anchor = anchor;
  UINT dpi = GetDpiForWindow(anchor && IsWindow(anchor) ? anchor : ts.hwnd);
  if (dpi == 0) dpi = 96;
  ts.dpi = dpi;

  std::wstring wt = utf8_to_wide((ts.persist && ts.dismissible) ? (ts.msg + "  ×") : ts.msg);
  if (wt.empty()) return;

  auto& td = ToastD2D::get();
  if (!td.ensure(dpi)) return;

  float font_sz = static_cast<float>(scale_px(13, dpi));
  float max_tw = static_cast<float>(scale_px(480, dpi));
  Microsoft::WRL::ComPtr<IDWriteTextLayout> lay;
  float text_w = static_cast<float>(wt.size()) * font_sz;
  if (SUCCEEDED(td.dw_fac->CreateTextLayout(wt.c_str(), static_cast<UINT32>(wt.size()), td.fmt.Get(), max_tw, static_cast<float>(scale_px(36, dpi)), lay.GetAddressOf())) && lay) {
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

  RECT rc{0, 0, bw, bh};
  bool draw_ok = false;
  if (SUCCEEDED(td.rt->BindDC(mem_dc, &rc))) {
    const ThemePalette& pal = current_dialog_theme();
    float r = static_cast<float>(pill_h) * 0.5f;
    float l = static_cast<float>(shadow_pad);
    float t = static_cast<float>(shadow_pad);
    float ri = l + static_cast<float>(pill_w);
    float b = t + static_cast<float>(pill_h);

    td.rt->BeginDraw();
    td.rt->Clear(D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.0f));
    td.br->SetColor(D2D1::ColorF(0, 0, 0, 0.16f));
    td.rt->FillRoundedRectangle(D2D1::RoundedRect({l, t + static_cast<float>(scale_px(3, dpi)), ri, b + static_cast<float>(scale_px(3, dpi))}, r, r), td.br.Get());
    D2D1_COLOR_F bg = ts.is_error ? pal.danger : pal.text_primary;
    bg.a = 0.96f;
    td.br->SetColor(bg);
    td.rt->FillRoundedRectangle(D2D1::RoundedRect({l, t, ri, b}, r, r), td.br.Get());
    D2D1_COLOR_F fg = ts.is_error ? D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f) : pal.bg;
    fg.a = 1.0f;
    td.br->SetColor(fg);
    td.rt->DrawText(wt.c_str(), static_cast<UINT32>(wt.size()), td.fmt.Get(), {l + pad_x * 0.5f, t, ri - pad_x * 0.5f, b}, td.br.Get(), D2D1_DRAW_TEXT_OPTIONS_CLIP);
    HRESULT hr = td.rt->EndDraw();
    if (hr == D2DERR_RECREATE_TARGET) {
      td.reset_target();
    } else if (SUCCEEDED(hr)) {
      draw_ok = true;
    }
  }

  if (draw_ok) {
    position_toast_window(ts.hwnd, anchor, bw, bh);
    POINT pt_src{0, 0};
    SIZE sz{bw, bh};
    BLENDFUNCTION bf{AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
    UpdateLayeredWindow(ts.hwnd, screen_dc, nullptr, &sz, mem_dc, &pt_src, 0, &bf, ULW_ALPHA);
  }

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

void shutdown_d2d() {
  auto& td = ToastD2D::get();
  td.br.Reset();
  td.rt.Reset();
  td.fmt.Reset();
  td.dw_fac.Reset();
  td.fmt_dpi = 0;

  auto& dd = detail::DialogD2D::get();
  dd.brush.Reset();
  dd.rt.Reset();
  dd.round_stroke.Reset();
  dd.dash_stroke.Reset();
  dd.factory.Reset();
}

}  // namespace muziko::dialogs
