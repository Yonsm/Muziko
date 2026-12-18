#include "ui/dialogs_internal.hpp"
#include "core/muziko_bridge.hpp"

#include <cctype>

namespace muziko::dialogs {
using namespace detail;
namespace {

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


}  // namespace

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

}  // namespace muziko::dialogs
