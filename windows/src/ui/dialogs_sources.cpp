#include "ui/dialogs_internal.hpp"

namespace muziko::dialogs {
using namespace detail;
namespace {

// ============================================================================
// 动态音源管理弹窗 (show_sources_dialog)
// ============================================================================

constexpr UINT kMsgSrcOpDone = WM_APP + 69;
constexpr UINT_PTR kTimerSrcCopied = 704;
constexpr WORD kIdSrcCopy = 1001, kIdSrcReset = 1003, kIdSrcTabSw = 1007, kIdSrcTabEd = 1008;

struct SourcesDialogState : DialogBase {
  MuzikoClient::SourcesResult res, pending_res;
  std::string pending_err, pending_keep_id;
  bool pending_exit_edit = false, pending_is_save = false, pending_copy_after = false;
  RECT tab_seg_rc{}, list_rc{}, edit_card_rc{};
  HWND ed_hint = nullptr, ed = nullptr;
  HWND btn_tab_sw = nullptr, btn_tab_ed = nullptr;
  HWND btn_cp = nullptr, btn_reset = nullptr, btn_save = nullptr;
  HFONT font = nullptr, bold_font = nullptr, btn_font = nullptr;
  int scroll_y = 0, content_h = 0, hover_row = -1, hover_btn = 0;
  bool edit_mode = false, busy = false, saving = false, changed = false;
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
    busy = on; BOOL ready = !on ? TRUE : FALSE;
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
  void invalidate_row(HWND hwnd, int idx) const {
    if (edit_mode || !hwnd || idx < 0 || idx >= static_cast<int>(res.rows.size())) return;
    RECT r = row_rect(idx), clip{};
    if (IntersectRect(&clip, &r, &list_rc)) InvalidateRect(hwnd, &clip, FALSE);
  }
  bool can_close() override { return !saving; }
  void on_destroy(HWND hwnd) override {
    KillTimer(hwnd, kTimerSrcCopied);
  }
};

void copy_sources_tianshu(HWND hwnd, const std::shared_ptr<SourcesDialogState>& st) {
  if (st->on_copy) st->on_copy(st->res.tianshu.empty() ? "{}" : st->res.tianshu);
  set_text_redraw(st->btn_cp, tr(L"已复制", L"Copied"), FALSE);
  SetTimer(hwnd, kTimerSrcCopied, 1500, nullptr);
}

void start_sources_op(HWND hwnd, const std::shared_ptr<SourcesDialogState>& st, MuzikoClient::SourcesRequest req,
                      const std::string& keep_id = "", bool exit_edit = false, bool is_save = false, bool copy_after = false) {
  if (st->busy) return;
  st->saving = is_save; st->set_busy(hwnd, true);
  std::thread([hwnd, st, req = std::move(req), keep_id, exit_edit, is_save, copy_after]() {
    MuzikoClient::SourcesResult next; std::string e; bool ok = MuzikoClient{}.manage_sources(req, next, e);
    if (!st->alive.load()) return;
    {
      std::lock_guard<std::mutex> lk(st->mu);
      st->pending_res = std::move(next); st->pending_err = std::move(e); st->pending_keep_id = keep_id;
      st->pending_exit_edit = exit_edit; st->pending_is_save = is_save; st->pending_copy_after = copy_after;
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
      SetWindowTextW(st->ed, utf8_to_wide(to_crlf(st->res.json)).c_str());
      st->set_busy(hwnd, false);
      st->sync_view(hwnd);
      return 0;
    }
    case WM_PAINT: {
      BufferedPaint bp(hwnd, *st);
      HDC hdc = bp.dc();
      auto S = [&](int d) { return st->S(d); };
      { COLORREF tbg = seg_track_bg(st->tg, false); draw_round_box(hdc, st->tab_seg_rc, (st->tab_seg_rc.bottom - st->tab_seg_rc.top) / 2, tbg, tbg, 0); }
      if (st->edit_mode && st->edit_card_rc.right > st->edit_card_rc.left) {
        draw_round_box(hdc, st->edit_card_rc, S(12), st->tg.surface, st->tg.border, 1);
      }
      if (!st->edit_mode) {
        RECT inner = st->list_rc; InflateRect(&inner, -1, -1);
        int px = st->list_pad_x();
        int cbsz = S(16);
        int max_scroll = std::max<int>(0, st->content_h - std::max<int>(1, st->list_rc.bottom - st->list_rc.top));
        float ox = -static_cast<float>(st->list_rc.left), oy = -static_cast<float>(st->list_rc.top);
        auto to_f = [&](const RECT& r, float inset = 0.0f) {
          return D2D1::RectF(static_cast<float>(r.left) + ox + inset, static_cast<float>(r.top) + oy + inset,
                             static_cast<float>(r.right) + ox - inset, static_cast<float>(r.bottom) + oy - inset);
        };
        DialogD2D::get().run(hdc, st->list_rc, [&](ID2D1DCRenderTarget* rt, ID2D1SolidColorBrush* br, float w, float h) {
          float rad = std::min<float>(static_cast<float>(S(16)), std::min<float>(w, h) * 0.5f);
          D2D1_ROUNDED_RECT outer = D2D1::RoundedRect(D2D1::RectF(0.5f, 0.5f, w - 0.5f, h - 0.5f), rad, rad);
          br->SetColor(col_to_d2d(st->tg.card, 1.0f));
          rt->FillRoundedRectangle(outer, br);
          br->SetColor(col_to_d2d(st->tg.border, 1.0f));
          rt->DrawRoundedRectangle(outer, br, 1.0f);
          rt->PushAxisAlignedClip(D2D1::RectF(1.0f, 1.0f, w - 1.0f, h - 1.0f), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
          float hov_r = static_cast<float>(S(8));
          float cb_r = static_cast<float>(S(4));
          float btn_r = static_cast<float>(S(6));
          float chk_sw = std::max<float>(1.5f, 1.6f * static_cast<float>(st->dpi) / 96.0f);
          ID2D1StrokeStyle* sst = DialogD2D::get().round_stroke.Get();
          COLORREF cb_stroke = mix_colorref(st->tg.border, st->tg.text_sec, 0.35f);
          for (int i = 0; i < static_cast<int>(st->res.rows.size()); ++i) {
            RECT dr = st->row_rect(i);
            if (dr.bottom <= inner.top || dr.top >= inner.bottom) continue;
            const auto& row = st->res.rows[static_cast<size_t>(i)];
            bool hg = false, up = false, dn = false, del = false;
            st->row_caps(i, hg, up, dn, del);
            if (i > 0) {
              br->SetColor(col_to_d2d(st->tg.border, 1.0f));
              rt->FillRectangle(D2D1::RectF(static_cast<float>(dr.left + px) + ox, static_cast<float>(dr.top) + oy,
                                            static_cast<float>(dr.right - px) + ox, static_cast<float>(dr.top + 1) + oy), br);
            }
            if (!st->busy && st->hover_row == i && st->hover_btn == 4) {
              RECT hrc{dr.left + S(6), dr.top + S(2), dr.right - S(6), dr.bottom - S(2)};
              br->SetColor(col_to_d2d(st->tg.hover, 1.0f));
              rt->FillRoundedRectangle(D2D1::RoundedRect(to_f(hrc), hov_r, hov_r), br);
            }
            int cby = dr.top + (dr.bottom - dr.top - cbsz) / 2;
            RECT cb{dr.left + px, cby, dr.left + px + cbsz, cby + cbsz};
            if (row.on) {
              br->SetColor(col_to_d2d(st->tg.accent, 1.0f));
              rt->FillRoundedRectangle(D2D1::RoundedRect(to_f(cb), cb_r, cb_r), br);
              br->SetColor(col_to_d2d(st->tg.on_accent, 1.0f));
              float cx0 = static_cast<float>(cb.left) + ox, cy0 = static_cast<float>(cb.top) + oy, cw = static_cast<float>(cbsz);
              rt->DrawLine(D2D1::Point2F(cx0 + cw * 0.24f, cy0 + cw * 0.52f), D2D1::Point2F(cx0 + cw * 0.44f, cy0 + cw * 0.72f), br, chk_sw, sst);
              rt->DrawLine(D2D1::Point2F(cx0 + cw * 0.44f, cy0 + cw * 0.72f), D2D1::Point2F(cx0 + cw * 0.78f, cy0 + cw * 0.30f), br, chk_sw, sst);
            } else {
              D2D1_ROUNDED_RECT cbr = D2D1::RoundedRect(to_f(cb, 0.5f), cb_r, cb_r);
              br->SetColor(col_to_d2d(st->tg.card, 1.0f));
              rt->FillRoundedRectangle(cbr, br);
              br->SetColor(col_to_d2d(cb_stroke, 1.0f));
              rt->DrawRoundedRectangle(cbr, br, 1.0f);
            }
            for (int b = 1; b <= 3; ++b) {
              if (b < 3 && !hg) continue;
              bool en = !st->busy && ((b == 1 && up) || (b == 2 && dn) || (b == 3 && del));
              bool hov = en && st->hover_row == i && st->hover_btn == b;
              RECT brc = st->row_btn_rect(dr, b);
              COLORREF bfill = hov ? st->tg.hover : (en ? st->tg.bg : mix_colorref(st->tg.card, st->tg.bg, 0.45f));
              COLORREF bstroke = hov ? mix_colorref(st->tg.border, st->tg.text_sec, 0.30f)
                                     : (en ? st->tg.border : mix_colorref(st->tg.card, st->tg.border, 0.50f));
              D2D1_ROUNDED_RECT brr = D2D1::RoundedRect(to_f(brc, 0.5f), btn_r, btn_r);
              br->SetColor(col_to_d2d(bfill, 1.0f));
              rt->FillRoundedRectangle(brr, br);
              br->SetColor(col_to_d2d(bstroke, 1.0f));
              rt->DrawRoundedRectangle(brr, br, 1.0f);
            }
          }
          br->SetColor(col_to_d2d(st->tg.border, 1.0f));
          if (st->scroll_y > 2) rt->FillRectangle(D2D1::RectF(1.0f, 1.0f, w - 1.0f, 2.0f), br);
          if (st->scroll_y < max_scroll - 2) rt->FillRectangle(D2D1::RectF(1.0f, h - 2.0f, w - 1.0f, h - 1.0f), br);
          rt->PopAxisAlignedClip();
        });
        int saved = SaveDC(hdc);
        IntersectClipRect(hdc, inner.left, inner.top, inner.right, inner.bottom);
        SetBkMode(hdc, TRANSPARENT);
        static const wchar_t* kGlyphs[3] = {L"↑", L"↓", L"✕"};
        for (int i = 0; i < static_cast<int>(st->res.rows.size()); ++i) {
          RECT dr = st->row_rect(i);
          if (dr.bottom <= inner.top || dr.top >= inner.bottom) continue;
          const auto& row = st->res.rows[static_cast<size_t>(i)];
          bool hg = false, up = false, dn = false, del = false;
          st->row_caps(i, hg, up, dn, del);
          int level = (row.id.find('.') != std::string::npos) ? 2 : (row.id.find(':') != std::string::npos ? 1 : 0);
          int btn_left = st->row_btn_rect(dr, hg ? 1 : 3).left;
          RECT trc{dr.left + px + cbsz + S(8), dr.top, btn_left - S(8), dr.bottom};
          HGDIOBJ old_f = SelectObject(hdc, level == 0 ? st->bold_font : st->font);
          SetTextColor(hdc, level == 2 ? st->tg.text_sec : st->tg.text);
          std::wstring lbl = utf8_to_wide(row.label);
          DrawTextW(hdc, lbl.c_str(), -1, &trc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
          SelectObject(hdc, st->btn_font);
          for (int b = 1; b <= 3; ++b) {
            if (b < 3 && !hg) continue;
            bool en = !st->busy && ((b == 1 && up) || (b == 2 && dn) || (b == 3 && del));
            bool hov = en && st->hover_row == i && st->hover_btn == b;
            RECT brc = st->row_btn_rect(dr, b);
            COLORREF fg = !en ? mix_colorref(st->tg.card, st->tg.text_sec, 0.35f)
                              : (hov ? (b == 3 ? st->tg.danger : st->tg.text) : st->tg.text_sec);
            SetTextColor(hdc, fg);
            DrawTextW(hdc, kGlyphs[b - 1], -1, &brc, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
          }
          SelectObject(hdc, old_f);
        }
        RestoreDC(hdc, saved);
      }
      return 0;
    }
    case WM_MOUSEMOVE:
      if (!st->edit_mode && !st->busy) {
        int nr = -1, nb = 0;
        st->hit_test({static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))}, nr, nb);
        if (nr != st->hover_row || nb != st->hover_btn) {
          int prev_row = st->hover_row;
          st->hover_row = nr; st->hover_btn = nb;
          st->invalidate_row(hwnd, prev_row);
          if (nr != prev_row) st->invalidate_row(hwnd, nr);
        }
      }
      return 0;
    case WM_MOUSELEAVE:
      if (st->hover_row != -1 || st->hover_btn != 0) {
        int prev_row = st->hover_row;
        st->hover_row = -1; st->hover_btn = 0;
        st->invalidate_row(hwnd, prev_row);
      }
      return 0;
    case WM_SETCURSOR:
      if (!st->edit_mode && !st->busy && LOWORD(lp) == HTCLIENT) {
        POINT pt{};
        if (GetCursorPos(&pt) && ScreenToClient(hwnd, &pt)) {
          int nr = -1, nb = 0; st->hit_test(pt, nr, nb);
          if (nb > 0) { SetCursor(LoadCursorW(nullptr, IDC_HAND)); return TRUE; }
        }
      }
      break;
    case WM_LBUTTONUP:
      if (!st->edit_mode && !st->busy) {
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
      MuzikoClient::SourcesResult next; std::string err, keep_id; bool exit_edit = false, is_save = false, copy_after = false;
      {
        std::lock_guard<std::mutex> lk(st->mu);
        next = std::move(st->pending_res); err = std::move(st->pending_err); keep_id = std::move(st->pending_keep_id);
        exit_edit = st->pending_exit_edit; is_save = st->pending_is_save; copy_after = st->pending_copy_after;
      }
      st->saving = false;
      if (!wp) {
        st->set_busy(hwnd, false);
        show_notice(hwnd, tr(L"动态音源", L"Sources"), utf8_to_wide(err.empty() ? tr_u8("操作失败", "Operation failed") : err));
        if (!st->edit_mode) st->sync_view(hwnd);
        return 0;
      }
      st->res = std::move(next);
      if (is_save) { st->changed = true; if (st->on_saved) st->on_saved(st->res); st->close_now(hwnd); return 0; }
      if (exit_edit) st->edit_mode = false;
      if (st->edit_mode) SetWindowTextW(st->ed, utf8_to_wide(to_crlf(st->res.json)).c_str());
      st->sync_view(hwnd); st->set_busy(hwnd, false);
      if (copy_after) copy_sources_tianshu(hwnd, st);
      return 0;
    }
    case WM_COMMAND: {
      WORD id = LOWORD(wp);
      if (id == IDCANCEL) { if (!st->saving) st->close_now(hwnd); return 0; }
      if (st->busy) return 0;
      if (id == kIdSrcCopy) {
        if (st->edit_mode) if (std::string raw = st->read_editor_text(); raw != normalize_lf(st->res.json)) {
          MuzikoClient::SourcesRequest req; req.raw = SourcesDialogState::raw_or_empty_obj(std::move(raw)); req.preview = true;
          start_sources_op(hwnd, st, std::move(req), "", false, false, true); return 0;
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


}  // namespace

bool show_sources_dialog(HWND owner, bool initial_edit, bool& changed_out, std::function<void(const std::string&)> on_copy, std::function<void(const MuzikoClient::SourcesResult&)> on_saved) {
  changed_out = false;
  static bool s_opening = false;
  if (s_opening) return false;
  s_opening = true;
  struct OpeningGuard { bool& f; ~OpeningGuard() { f = false; } } guard{s_opening};
  struct InitFetch {
    MuzikoClient::SourcesResult res;
    std::string err;
    bool ok = false;
    HANDLE evt = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    ~InitFetch() { if (evt) CloseHandle(evt); }
  };
  auto fetch = std::make_shared<InitFetch>();
  if (!fetch->evt) {
    fetch->ok = MuzikoClient{}.manage_sources({}, fetch->res, fetch->err);
  } else {
    std::thread([fetch]() {
      fetch->ok = MuzikoClient{}.manage_sources({}, fetch->res, fetch->err);
      SetEvent(fetch->evt);
    }).detach();
    const ULONGLONG deadline = GetTickCount64() + 6000ULL;
    bool timed_out = false;
    for (;;) {
      ULONGLONG now = GetTickCount64();
      if (now >= deadline) { timed_out = true; break; }
      DWORD wait_ms = static_cast<DWORD>(deadline - now);
      DWORD wr = MsgWaitForMultipleObjects(1, &fetch->evt, FALSE, wait_ms, QS_ALLINPUT);
      if (wr == WAIT_OBJECT_0 || wr == WAIT_FAILED) break;
      if (wr == WAIT_TIMEOUT) { timed_out = true; break; }
      MSG msg{};
      while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
        if (msg.message == WM_QUIT) {
          PostQuitMessage(static_cast<int>(msg.wParam));
          return false;
        }
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
      }
    }
    if (timed_out) {
      if (owner && !IsWindow(owner)) return false;
      show_notice(owner, tr(L"动态音源", L"Sources"), tr(L"加载超时，请稍后重试。", L"Load timed out. Please try again."));
      return false;
    }
  }
  if (owner && !IsWindow(owner)) return false;
  if (!fetch->ok) {
    show_notice(owner, tr(L"动态音源", L"Sources"), utf8_to_wide(fetch->err.empty() ? tr_u8("加载失败", "Load failed") : fetch->err));
    return false;
  }
  auto st = std::make_shared<SourcesDialogState>();
  st->res = std::move(fetch->res);
  st->edit_mode = initial_edit; st->on_copy = std::move(on_copy); st->on_saved = std::move(on_saved);
  RECT orc{};
  int sh = 520;
  if (owner && GetClientRect(owner, &orc)) {
    UINT odpi = GetDpiForWindow(owner);
    if (!odpi) odpi = 96;
    int oh = MulDiv(orc.bottom - orc.top, 96, static_cast<int>(odpi));
    sh = std::clamp(oh - 48, 520, 760);
  }
  run_modal_dialog(owner, L"MuzikoSourcesDlg", modal_wnd_proc<SourcesDialogState, sources_dialog_msg>, tr(L"动态音源", L"Sources"), 500, sh, WS_POPUP | WS_CAPTION | WS_SYSMENU, st, WS_EX_COMPOSITED, true);
  changed_out = st->changed;
  return true;
}

}  // namespace muziko::dialogs
