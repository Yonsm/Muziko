#include "ui/dialogs_internal.hpp"

#include <wincodec.h>
#include <cstring>
#include <cwchar>

namespace muziko::dialogs {
using namespace detail;
namespace {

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


}  // namespace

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

bool show_transfer_dialog(HWND owner, const std::string& kind, std::function<void(const TransferImportResult&)> on_imported, std::function<void(const std::string&)> on_copy) {
  auto st = std::make_shared<TransferDialogState>();
  st->kind = kind; st->on_imported = std::move(on_imported); st->on_copy = std::move(on_copy);
  std::wstring title = (kind == "vip") ? tr(L"平台账号迁移", L"Platform Accounts Transfer") : (kind == "sources" ? tr(L"动态音源迁移", L"Dynamic Sources Transfer") : tr(L"用户数据迁移", L"User Data Transfer"));
  run_modal_dialog(owner, L"MuzikoTransferDlg", modal_wnd_proc<TransferDialogState, transfer_dialog_msg>, title, 500, 500, WS_POPUP | WS_CAPTION | WS_SYSMENU, st, WS_EX_COMPOSITED);
  return true;
}

}  // namespace muziko::dialogs
