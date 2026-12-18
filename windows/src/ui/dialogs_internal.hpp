#pragma once

#include "ui/dialogs.hpp"
#include "core/muziko_bridge.hpp"
#include "core/muziko_client.hpp"

#include <commctrl.h>
#include <d2d1.h>
#include <dwrite.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <uxtheme.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cwctype>
#include <functional>
#include <initializer_list>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace muziko::dialogs::detail {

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

void apply_dark_titlebar(HWND hwnd, const DialogThemeGdi& tg);
inline int scale_px(int dip, UINT dpi) { return MulDiv(dip, static_cast<int>(dpi ? dpi : 96), 96); }
HFONT make_ui_font(int dip_size, UINT dpi, int weight = FW_NORMAL, bool underline = false, const wchar_t* face = L"Microsoft YaHei UI");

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


  static DialogD2D& get();
  bool ensure();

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

void draw_round_box(HDC hdc, const RECT& rc, int radius, COLORREF fill, COLORREF stroke, int stroke_w = 1, bool dashed = false, float fill_alpha = 1.0f);
void draw_focus_ring(HDC hdc, const RECT& rc, int radius, COLORREF accent, UINT dpi);
bool is_btn_hovered(HWND btn);
void attach_btn_hover(HWND btn);
void draw_d2d_btn_icon(HDC hdc, const RECT& bound, float cx, float cy, float d, BtnIcon icon, COLORREF fg, UINT dpi);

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
                        bool active = false, bool on_card = false, BtnIcon icon = BtnIcon::None);
void draw_themed_button_spinner(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg, UINT dpi, int frame, bool on_card = false);
void draw_theme_swatch(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg, COLORREF c1, COLORREF c2, bool active, UINT dpi, bool on_card = true);
COLORREF seg_track_bg(const DialogThemeGdi& tg, bool on_card);
void draw_seg_item(const DRAWITEMSTRUCT* dis, const DialogThemeGdi& tg, UINT dpi, bool active, COLORREF track_bg, bool header_style = false,
                   bool has_dot = false, COLORREF dot_col = 0);
inline void layout_header_seg(int cw, int seg_y, UINT dpi, RECT& track, RECT& a, RECT& b) {
  int seg_h = scale_px(34, dpi), pad = scale_px(3, dpi), gap = scale_px(3, dpi), tw = scale_px(80, dpi);
  int seg_w = tw * 2 + gap + pad * 2, seg_x = (cw - seg_w) / 2, ih = seg_h - pad * 2;
  track = {seg_x, seg_y, seg_x + seg_w, seg_y + seg_h};
  a = {seg_x + pad, seg_y + pad, seg_x + pad + tw, seg_y + pad + ih};
  b = {a.right + gap, seg_y + pad, a.right + gap + tw, seg_y + pad + ih};
}

void copy_utf8_to_clipboard(HWND owner, const std::string& utf8);
RECT monitor_work_rect(HWND hwnd);
POINT center_dialog_pos(HWND owner, int w, int h);
std::wstring read_edit_text(HWND edit);
std::string normalize_lf(std::string s);
std::string to_crlf(const std::string& s);
inline bool is_http_url(const wchar_t* u) { return u && (_wcsnicmp(u, L"http://", 7) == 0 || _wcsnicmp(u, L"https://", 8) == 0); }
inline void open_http_url(HWND hwnd, const std::wstring& u) { if (is_http_url(u.c_str())) ShellExecuteW(hwnd, L"open", u.c_str(), nullptr, nullptr, SW_SHOWNORMAL); }
inline void open_http_url_u8(HWND hwnd, const std::string& u8) { open_http_url(hwnd, utf8_to_wide(u8)); }
inline bool has_non_space(const std::wstring& s) { return std::any_of(s.begin(), s.end(), [](wchar_t c) { return !iswspace(c); }); }
inline void set_text_redraw(HWND h, const wchar_t* s, BOOL erase = FALSE) { if (h) { SetWindowTextW(h, s); InvalidateRect(h, nullptr, erase); } }
void attach_multiline_placeholder(HWND edit, const std::wstring& placeholder, COLORREF color, UINT dpi);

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

HWND mk_ctrl(HWND parent, const wchar_t* cls, const wchar_t* text, DWORD style, int x, int y, int w, int h, HFONT font, int id = 0, DWORD ex = 0);
HWND mk_btn(HWND parent, const wchar_t* text, int x, int y, int w, int h, int id, HFONT font);
HWND mk_centered_single_edit(HWND parent, const wchar_t* text, const RECT& box, HFONT font, UINT dpi, int id, DWORD extra = 0);
void paint_input_box(HDC hdc, const RECT& box, const DialogThemeGdi& tg, UINT dpi, bool focused);
HWND mk_static(HWND parent, DialogBase& base, const wchar_t* text, int x, int y, int w, int h, HFONT font, bool in_card = false, bool muted = false, DWORD extra = 0);
int measure_wrapped_text_h(HWND hwnd, HFONT font, const std::wstring& text, int width, int min_h, int max_h, int extra = 0);
void fit_dialog_height(HWND hwnd, int target_cli_h, bool recenter = true, bool only_grow = false);
int compute_vscroll_pos(HWND hwnd, UINT msg, WPARAM wp, int cur_y, int content_h, int view_h, UINT dpi, int wheel_step = 48);
bool handle_common_theme_msg(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, const DialogBase& base, LRESULT& out, bool is_danger_static = false);
void show_notice(HWND owner, const std::wstring& title, const std::wstring& message);

template <typename StateT>
std::shared_ptr<StateT> dialog_state_from(HWND hwnd, UINT msg, LPARAM lp) {
  if (msg == WM_NCCREATE) {
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
    return nullptr;
  }
  auto* holder = reinterpret_cast<std::shared_ptr<StateT>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  return holder ? *holder : nullptr;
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

}  // namespace muziko::dialogs::detail
