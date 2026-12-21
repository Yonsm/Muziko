#include "ui/dialogs_internal.hpp"
#include "core/muziko_bridge.hpp"

#include <chrono>
#include <future>

#ifndef APP_VERSION
#define APP_VERSION "dev"
#endif

namespace muziko::dialogs {
using namespace detail;
namespace {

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
  RECT theme_bar_rc{}, theme_sep_rc{};
  HWND lbl_theme_name = nullptr, btn_mode_light = nullptr, btn_mode_dark = nullptr, btn_mode_auto = nullptr, btn_copy_core = nullptr, btn_proxy = nullptr, lbl_music_dir = nullptr, btn_check_update = nullptr, lbl_check_status = nullptr;
  bool is_danger_static(HWND c) const override { return c == lbl_check_status && check_status_err; }
  void on_destroy(HWND hwnd) override {
    KillTimer(hwnd, kTimerAboutCopyReset); KillTimer(hwnd, kTimerAboutCheckSpin);
  }
};

std::string about_theme_family(const std::string& t) { return (t == "mint" || t == "forest" || t == "mint-auto") ? "green" : (t == "paper" ? "paper" : "red"); }
int about_theme_mode(const std::string& t) { return (t == "porcelain" || t == "mint") ? 0 : ((t == "obsidian" || t == "forest") ? 1 : 2); }
std::string compose_theme_name(const std::string& fam, int mode) {
  if (fam == "paper") return "paper";
  if (fam == "green") return mode == 0 ? "mint" : (mode == 1 ? "forest" : "mint-auto");
  return mode == 0 ? "porcelain" : (mode == 1 ? "obsidian" : "auto");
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


void about_scroll_to(HWND hwnd, AboutDialogState* st, int new_y) {
  int dy = st->scroll_y - new_y;
  if (dy == 0) return;
  st->scroll_y = new_y;
  struct CollectCtx { HWND parent; std::vector<HWND>* list; };
  std::vector<HWND> children;
  children.reserve(64);
  CollectCtx ctx{hwnd, &children};
  EnumChildWindows(hwnd, [](HWND c, LPARAM lp) -> BOOL {
    auto* ctx = reinterpret_cast<CollectCtx*>(lp);
    if (GetParent(c) == ctx->parent) ctx->list->push_back(c);
    return TRUE;
  }, reinterpret_cast<LPARAM>(&ctx));
  HDWP hdwp = children.empty() ? nullptr : BeginDeferWindowPos(static_cast<int>(children.size()));
  for (HWND c : children) {
    RECT rc{};
    if (!GetWindowRect(c, &rc)) continue;
    MapWindowPoints(HWND_DESKTOP, hwnd, reinterpret_cast<POINT*>(&rc), 2);
    if (hdwp) {
      hdwp = DeferWindowPos(hdwp, c, nullptr, rc.left, rc.top + dy, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOREDRAW);
    } else {
      SetWindowPos(c, nullptr, rc.left, rc.top + dy, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOREDRAW);
    }
  }
  if (hdwp) EndDeferWindowPos(hdwp);
  for (auto& r : st->card_rects) OffsetRect(&r, 0, dy);
  for (auto& r : st->sep_rects) OffsetRect(&r, 0, dy);
  for (auto& r : st->seg_rects) OffsetRect(&r, 0, dy);
  OffsetRect(&st->theme_bar_rc, 0, dy);
  OffsetRect(&st->theme_sep_rc, 0, dy);
  st->update_overlay_sb(hwnd, st->content_h, st->view_h, st->scroll_y, 0, true);
  RedrawWindow(hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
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
      const int btn_h = S(32), btn_w = S(78), act_gap = S(6);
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

      // Row 1: 界面主题（32px 胶囊外框 + 18px 双组圆点，对齐 DESIGN.md）
      begin_row(tr(L"界面主题", L"Theme"));
      {
        int bar_h = S(32), bar_pad_x = S(8), dot_sz = S(26), dot_gap = S(4), sep_gap_l = S(8), sep_gap_r = S(9);
        int dots_w = 6 * dot_sz + 4 * dot_gap + sep_gap_l + 1 + sep_gap_r;
        int bar_w = dots_w + bar_pad_x * 2, bar_x = ctrl_right - bar_w, bar_y = cur_y + (row_h - bar_h) / 2;
        st->theme_bar_rc = {bar_x, bar_y, bar_x + bar_w, bar_y + bar_h};
        int dx = bar_x + bar_pad_x, dy = bar_y + (bar_h - dot_sz) / 2;
        for (int id : {kIdAboutThemeRed, kIdAboutThemeGreen, kIdAboutThemePaper}) {
          mk_btn(hwnd, L"", dx, dy, dot_sz, dot_sz, id, f_small);
          dx += dot_sz + (id == kIdAboutThemePaper ? sep_gap_l : dot_gap);
        }
        st->theme_sep_rc = {dx, bar_y + S(8), dx + 1, bar_y + bar_h - S(8)};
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
        std::wstring chk_lbl = st->has_available_update ? utf8_to_wide(st->available_version) : std::wstring(tr(L"检查", L"Check"));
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

      HWND owner = GetWindow(hwnd, GW_OWNER);
      RECT work = monitor_work_rect(owner ? owner : hwnd);
      int max_view = std::max<int>(S(360), static_cast<int>((work.bottom - work.top) * 0.80));
      fit_dialog_height(hwnd, std::min<int>(st->content_h, max_view));
      RECT fitted_cli{};
      GetClientRect(hwnd, &fitted_cli);
      st->view_h = fitted_cli.bottom - fitted_cli.top;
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
      if (st->theme_bar_rc.right > st->theme_bar_rc.left) draw_round_box(hdc, st->theme_bar_rc, (st->theme_bar_rc.bottom - st->theme_bar_rc.top) / 2, st->tg.bg, st->tg.border, 1);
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
          draw_theme_swatch(dis, st->tg, kSw[idx][0], kSw[idx][1], act, st->dpi, false); return TRUE;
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
        std::wstring lbl = st->has_available_update ? utf8_to_wide(st->available_version) : std::wstring(tr(L"检查", L"Check"));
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
          show_toast(hwnd, tr_u8("已忽略此版本更新提醒", "Ignored this version"), false);
        } else if (act == UpdateDialogAction::AppliedAndRestart) {
          st->action = AboutAction::Command; st->clicked_cmd = L"update_restarting"; st->close_now(hwnd);
        }
      } else if (ok) {
        st->check_status_err = false;
        set_text_redraw(st->lbl_check_status, L"", FALSE);
        show_toast(hwnd, tr_u8("当前已是最新版本", "You're up to date"), false);
      } else {
        st->check_status_err = true;
        set_text_redraw(st->lbl_check_status, L"", FALSE);
        show_toast(hwnd, err.empty() ? tr_u8("检查更新失败", "Update check failed") : err, true);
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
            st->check_status_err = false; set_text_redraw(st->lbl_check_status, L"", FALSE);
            show_toast(hwnd, tr_u8("已忽略此版本更新提醒", "Ignored this version"), false);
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
          case kIdAboutAutoUpdate:
            st->cur_auto_check_update = !st->cur_auto_check_update;
            show_toast(hwnd, st->cur_auto_check_update ? tr_u8("已开启启动时自动检查更新", "Auto-check updates on launch enabled") : tr_u8("已关闭启动时自动检查更新", "Auto-check updates on launch disabled"), false);
            break;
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


}  // namespace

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

  if (!summary.is_remote() || summary.remote_error.empty()) {
    auto prom = std::make_shared<std::promise<std::vector<AboutInfoRow>>>();
    auto fut = prom->get_future();
    std::thread([prom]() {
      json::Value res; std::string err;
      bool ok = MuzikoBridge::instance().is_open() ? MuzikoClient::invoke("about", {}, res, err) : false;
      std::vector<AboutInfoRow> parsed;
      if (ok) if (auto rows = res.get("rows"); rows && rows->as_array()) {
        for (const auto& item : *rows->as_array()) {
          auto r = item.as_array(); if (!r || r->size() < 2) continue;
          std::string k = (*r)[0].as_string(), v = (*r)[1].as_string(), u = r->size() > 2 ? (*r)[2].as_string() : "";
          if (!k.empty()) parsed.push_back({utf8_to_wide(k), utf8_to_wide(v), utf8_to_wide(u)});
        }
      }
      prom->set_value(std::move(parsed));
    }).detach();
    if (fut.wait_for(std::chrono::milliseconds(2000)) == std::future_status::ready) {
      st->info_rows = fut.get();
    }
  }
  run_modal_dialog(owner, L"MuzikoAboutSettingsDlg", modal_wnd_proc<AboutDialogState, about_msg>, tr(L"偏好设置", L"Settings"), 600, 640, WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_VSCROLL, st, WS_EX_COMPOSITED);
  if (st->action == AboutAction::Command && out_cmd) *out_cmd = st->clicked_cmd;
  return st->action;
}

}  // namespace muziko::dialogs
