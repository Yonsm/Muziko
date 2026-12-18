#include "ui/main_window_internal.hpp"
#include "core/muziko_bridge.hpp"
#include "ui/dialogs.hpp"

#include <dwmapi.h>
#include <shellapi.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <filesystem>
#include <unordered_set>

namespace muziko {

void MainWindow::open_header_menu(POINT pt) {
  std::vector<PopupMenuItem> items;
  bool has_top = false;
  auto add = [&](std::wstring lbl, std::function<void()> fn, IconKind icon = IconKind::Count,
                 bool dis = false, bool danger = false) {
    menu_add(items, std::move(lbl), std::move(fn), dis, false, danger, L"", icon);
  };

  if (overlay_ != OverlayMode::None) {
    if (overlay_ == OverlayMode::Lyrics) {
      if (const TrackItem* cur_tr = player_.current_track()) {
        TrackItem tc = *cur_tr;
        add(tr(L"曲目详情", L"Track Info"), [this, tc]() { show_track_info(tc); }, IconKind::Info);
        has_top = true;
        if (summary_.can_write_library()) {
          if (cur_tr->is_downloadable()) {
            add(tr(L"下载歌曲", L"Download Track"), [this, tc]() { if (!batch_dl_running_) start_batch_download({tc}); }, IconKind::Download, batch_dl_running_);
          } else if (cur_tr->kind == "library" && !cur_tr->local_file().empty()) {
            add(tr(L"删除曲目", L"Delete Track"), [this, tc]() { confirm_delete_local_track(tc); }, IconKind::Trash, false, true);
          }
        }
      }
    }
    if (np_queue_visible() && !user_store_.queue.empty()) {
      if (has_top) menu_sep(items);
      auto pod_feed = queue_podcast_feed();
      auto any_q = [&](auto pred) { return std::any_of(user_store_.queue.begin(), user_store_.queue.end(), pred); };
      bool is_pod_q = pod_feed.has_value() || any_q([](const TrackItem& x) { return x.kind == "podcast"; });
      bool has_music = any_q([](const TrackItem& x) { return x.kind != "radio" && x.kind != "podcast"; });
      bool has_dl = summary_.can_write_library() && any_q([](const TrackItem& x) { return x.is_downloadable(); });
      if (pod_feed) {
        add(queue_unplayed_only_ ? tr(L"显示全部", L"Show All") : tr(L"只看未听", L"Unplayed Only"), [this]() {
          queue_unplayed_only_ = !queue_unplayed_only_; rebuild_queue_list(false); invalidate(false);
        }, IconKind::Podcast);
        PodcastFeed pf = *pod_feed;
        bool sub = user_store_.is_podcast_subscribed(pf.url);
        add(sub ? tr(L"取消订阅", L"Unfollow") : tr(L"订阅频道", L"Follow Show"), [this, pf]() {
          bool added = user_store_.toggle_podcast_sub(pf);
          show_toast((added ? std::string(tr_u8("已订阅：", "Followed: ")) : std::string(tr_u8("已取消订阅：", "Unfollowed: "))) + pf.name, false);
          if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::Podcast) load_mine(); else invalidate(false);
        }, sub ? IconKind::HeartFill : IconKind::Heart);
        has_top = true;
      } else if (!is_pod_q && has_music) {
        add(tr(L"存为歌单", L"Save as Playlist"), [this]() {
          std::vector<TrackItem> music;
          for (const auto& x : user_store_.queue) if (x.kind != "radio" && x.kind != "podcast") music.push_back(x);
          if (music.empty()) return;
          std::string name;
          if (dialogs::prompt_text(hwnd_, tr(L"存为歌单", L"Save as Playlist"), L"", active_queue_title_, false, name, false, tr(L"歌单名称", L"Playlist name")) && !name.empty()) {
            std::string pid = user_store_.create_playlist(name);
            if (pid.empty()) { show_toast(tr_u8("已存在同名歌单", "Playlist with the same name already exists"), true); return; }
            user_store_.add_tracks_to_playlist(pid, music);
            if (active_tab_ == MainTab::Mine) load_mine(); else invalidate(true);
            show_toast(std::string(tr_u8("已存为歌单「", "Saved as playlist \"")) + name + tr_u8("」（", "\" (") + std::to_string(music.size()) + tr_u8(" 首）", " tracks)"));
          }
        }, IconKind::PlaylistAdd);
        has_top = true;
      }
      if (has_dl) {
        add(tr(L"下载全部", L"Download"), [this]() { if (!batch_dl_running_) start_batch_download(user_store_.queue); }, IconKind::Download, batch_dl_running_);
        has_top = true;
      }
      if (user_store_.queue_index >= 0 || user_store_.queue.size() >= 2) {
        if (has_top) menu_sep(items);
        if (user_store_.queue_index >= 0) add(tr(L"定位当前", L"Locate Current"), [this]() { locate_current_in_queue(); }, IconKind::Play);
        if (user_store_.queue.size() >= 2) {
          add(tr(L"打乱队列", L"Shuffle Queue"), [this]() {
            if (user_store_.queue.size() < 2) return;
            queue_sort_mode_.clear(); player_.shuffle_queue(); rebuild_queue_list(false);
            show_toast(tr_u8("已随机打乱待播队列", "Queue shuffled"));
          }, IconKind::Shuffle);
          add(sort_label_w(queue_sort_mode_), [this]() {
            if (user_store_.queue.size() < 2) return;
            queue_sort_mode_ = next_sort_mode(queue_sort_mode_, false);
            sort_tracks_range(user_store_.queue.begin(), user_store_.queue.end(), queue_sort_mode_, &user_store_.queue_index);
            active_playlist_key_.clear(); active_queue_title_.clear(); active_queue_playlist_id_.clear();
            user_store_.save_queue(); rebuild_queue_list(false);
            show_toast(std::string(tr_u8("队列已按", "Queue sorted by ")) + (queue_sort_mode_.starts_with("artist") ? tr_u8("歌手", "artist") : tr_u8("标题", "title")) + (queue_sort_mode_.ends_with("_desc") ? tr_u8("降序", " ↓") : tr_u8("升序", " ↑")));
          }, IconKind::Sort);
        }
        has_top = true;
      }
      if (has_top) menu_sep(items);
      add(tr(L"清空队列", L"Clear Queue"), [this]() {
        clear_queue_context(); player_.clear_queue(); rebuild_queue_list(true); show_toast(tr_u8("已清空播放队列", "Queue cleared"));
      }, IconKind::Trash, false, true);
      has_top = true;
    }
  } else {
    std::vector<TrackItem> playable;
    std::string cur_dir = local_dir_filter_.empty() ? "*" : local_dir_filter_;
    if (active_tab_ == MainTab::Discover || active_tab_ == MainTab::Library ||
        (active_tab_ == MainTab::Mine && (mine_sub_ == MineSubTab::Favorites || mine_sub_ == MineSubTab::History ||
         (mine_sub_ == MineSubTab::Podcast && user_store_.podcast_subs.empty())))) {
      for (const auto& t : list_.items())
        if (t.kind != "playlist" && t.kind != "podcast_feed" && t.kind != "radio") playable.push_back(t);
    }
    bool is_cloud = (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::CloudPlaylists && !active_cloud_source_.empty());
    bool has_all_lib = (active_tab_ == MainTab::Library && cur_dir == "*" && !list_.items().empty());
    if (!playable.empty() || has_all_lib) {
      add(tr(L"播放全部", L"Play"), [this, playable]() {
        if (playable.empty()) {
          TrackItem lib_all; lib_all.kind = "playlist"; lib_all.source = "_libdir"; lib_all.rid = "*"; lib_all.title = tr_u8("曲库", "Library");
          open_collection_item(lib_all, false);
        } else {
          clear_queue_context();
          if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::History) {
            if (playable[0].kind == "podcast") player_.play_list({playable[0]}, 0);
            else {
              std::vector<TrackItem> music;
              for (const auto& t : playable) if (t.kind != "podcast") music.push_back(t);
              if (!music.empty()) player_.play_list(music, 0);
            }
          } else player_.play_list(playable, 0);
        }
      }, IconKind::PlayStack);
      has_top = true;
    } else if ((active_tab_ == MainTab::Podcast || active_tab_ == MainTab::Radio) && list_.items().size() > 1) {
      add(tr(L"随机播放", L"Shuffle"), [this]() {
        if (list_.items().size() <= 1) return;
        const auto& t = list_.items()[static_cast<size_t>(GetTickCount64()) % list_.items().size()];
        if (active_tab_ == MainTab::Podcast) open_podcast_feed(track_to_podcast_feed(t), false);
        else player_.play_list({t}, 0);
      }, IconKind::Shuffle);
      has_top = true;
    }
    bool can_dl = summary_.can_write_library() &&
        (active_tab_ == MainTab::Discover ||
         (active_tab_ == MainTab::Mine && mine_sub_ != MineSubTab::Radio && mine_sub_ != MineSubTab::LocalPlaylists && mine_sub_ != MineSubTab::CloudPlaylists)) &&
        list_.has_downloadable();
    if (can_dl) {
      add(tr(L"下载全部", L"Download"), [this]() {
        if (batch_dl_running_) return;
        std::string dir;
        if (active_tab_ == MainTab::Discover && search_query_.empty()) {
          for (const auto& b : boards_) if (b.id == active_board_id_) { dir = std::string(tr_u8("榜单/", "Charts/")) + b.name; break; }
        } else if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::Favorites) dir = tr_u8("歌单/音乐收藏", "Playlists/Favorites");
        start_batch_download(list_.items(), dir);
      }, IconKind::Download, batch_dl_running_);
      has_top = true;
    }
    if (active_tab_ != MainTab::Mine || is_cloud) { add(tr(L"刷新列表", L"Refresh"), [this]() { refresh_current_tab(); }, IconKind::Repeat); has_top = true; }
    if (active_tab_ == MainTab::Library && !summary_.is_remote() && !summary_.root_dir.empty()) {
      add(tr(L"打开目录", L"Open Folder"), [this]() { open_local_folder(hwnd_, summary_.root_dir, local_dir_filter_); }, IconKind::Folder);
      has_top = true;
    } else if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::LocalPlaylists) {
      add(tr(L"新建歌单", L"New Playlist"), [this]() { on_command(kCmdNewPlaylist); }, IconKind::PlaylistAdd);
      has_top = true;
    }
    if (active_tab_ == MainTab::Library || active_tab_ == MainTab::Mine) {
      add(sort_label_w(user_store_.sort), [this]() {
        user_store_.sort = next_sort_mode(user_store_.sort);
        user_store_.save();
        active_playlist_key_.clear();
        local_tracks_ = raw_local_tracks_;
        sort_local_items(local_tracks_, user_store_.sort);
        if (active_tab_ == MainTab::Library) { set_list_items(local_tracks_); invalidate(); }
        else if (active_tab_ == MainTab::Mine) load_mine();
      }, IconKind::Sort);
      has_top = true;
    }
    if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::History && !user_store_.history.empty()) {
      menu_sep(items);
      add(tr(L"清空历史", L"Clear History"), [this]() {
        if (dialogs::confirm_action(hwnd_, tr(L"清空最近播放", L"Clear History"), tr(L"确定清空最近播放记录？此操作不可撤销。", L"Clear all playback history? This cannot be undone."))) {
          user_store_.clear_history(); load_mine(); show_toast(tr_u8("已清空最近播放", "History cleared"));
        }
      }, IconKind::Trash, false, true);
      has_top = true;
    }
    bool can_push_lib = (active_tab_ == MainTab::Library && (!playable.empty() || has_all_lib) && !is_podcast_dir(cur_dir));
    bool can_push_fav = (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::Favorites &&
        std::any_of(user_store_.favorites.begin(), user_store_.favorites.end(), [](const TrackItem& x) { return x.kind != "radio" && x.kind != "podcast"; }));
    if (!exporting_ && (can_push_lib || can_push_fav)) {
      auto exp = exportable_playlist_sources();
      if (!exp.empty()) {
        if (has_top) menu_sep(items);
        for (const auto& s : exp) {
          add(utf8_to_wide(std::string(tr_u8("推至", "Push to ")) + provider_short_name(s)), [this, s, can_push_lib, cur_dir]() {
            if (can_push_lib) export_playlist_async(s, "", {}, cur_dir);
            else export_playlist_async(s, tr_u8("音乐收藏", "Favorites"), user_store_.favorites, "");
          }, IconKind::ArrowUpRight);
        }
      }
    }
  }
  menu_sep(items);
  if (!summary_.read_only) add(tr(L"动态音源", L"Sources"), [this]() { on_command(kCmdSourcesDialog); }, IconKind::Sliders);
  if (!summary_.vip_sources().empty()) add(tr(L"平台账号", L"Accounts"), [this]() { on_command(kCmdVipDialog); }, IconKind::User);
  add(tr(L"偏好设置", L"Settings"), [this]() { on_command(kCmdAbout); }, IconKind::Gear);
  open_popup_menu(pt, true, std::move(items));
}

void MainWindow::open_sources_dialog(HWND host, bool initial_edit) {
  bool changed = false;
  dialogs::show_sources_dialog(host, initial_edit, changed,
      [this](const std::string& s) { copy_to_clipboard(s); },
      [this](const MuzikoClient::SourcesResult& res) {
        clear_remote_caches();
        if (res.has_health) apply_loaded_summary(res.health, res.has_health_vips ? res.health_vips : vips_, res.health_focus, true);
        else bootstrap_health(res.health_focus);
        show_toast(res.health_message.empty() ? tr_u8("音源配置已更新", "Source configuration updated") : res.health_message, false);
      });
}

LRESULT CALLBACK MainWindow::search_edit_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* self = reinterpret_cast<MainWindow*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (!self || !self->search_edit_orig_proc_) return DefWindowProcW(hwnd, msg, wp, lp);
  switch (msg) {
    case WM_IME_STARTCOMPOSITION: self->search_ime_composing_ = true; break;
    case WM_IME_ENDCOMPOSITION: {
      self->search_ime_composing_ = false;
      LRESULT r = CallWindowProcW(self->search_edit_orig_proc_, hwnd, msg, wp, lp);
      self->on_search_edit_changed();
      return r;
    }
    case WM_KEYDOWN:
      if ((GetKeyState(VK_CONTROL) & 0x8000) && wp == 'A') { SendMessageW(hwnd, EM_SETSEL, 0, -1); return 0; }
      if (wp == VK_F5 || ((GetKeyState(VK_CONTROL) & 0x8000) != 0 &&
          wp != 'C' && wp != 'V' && wp != 'X' && wp != 'Z' && wp != 'Y' &&
          wp != VK_LEFT && wp != VK_RIGHT && wp != VK_HOME && wp != VK_END &&
          wp != VK_BACK && wp != VK_DELETE && wp != VK_INSERT)) {
        if (self->handle_msg(WM_KEYDOWN, wp, lp) == 0) return 0;
      }
      if (wp == VK_RETURN && !self->search_ime_composing_) {
        std::string q = self->get_search_edit_text(); self->search_history_open_ = false;
        SetFocus(self->hwnd_); self->submit_inline_search(q); return 0;
      }
      if (wp == VK_ESCAPE && !self->search_ime_composing_) {
        if (self->search_history_open_) { self->search_history_open_ = false; self->invalidate(false); }
        else if (!self->get_search_edit_text().empty() || !self->search_query_.empty()) self->clear_inline_search();
        else SetFocus(self->hwnd_);
        return 0;
      }
      break;
    case WM_CHAR: if (wp == L'\r' || wp == L'\n' || wp == VK_ESCAPE) return 0; break;
    case WM_LBUTTONDOWN:
      if (self->get_search_edit_text().empty() && !self->current_search_history().empty()) { self->search_history_open_ = true; self->invalidate(false); }
      break;
    default: break;
  }
  return CallWindowProcW(self->search_edit_orig_proc_, hwnd, msg, wp, lp);
}

void MainWindow::create_search_edit() {
  if (search_edit_ || !hwnd_) return;
  search_edit_ = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | ES_LEFT | ES_AUTOHSCROLL, 0, 0, 100, 24,
                                 hwnd_, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(kCtrlSearchEdit)),
                                 GetModuleHandleW(nullptr), nullptr);
  if (!search_edit_) return;
  SetWindowLongPtrW(search_edit_, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
  search_edit_orig_proc_ = reinterpret_cast<WNDPROC>(SetWindowLongPtrW(search_edit_, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(search_edit_proc)));
  sync_search_edit_font();
  sync_search_edit_theme();
  SendMessageW(search_edit_, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(search_placeholder_for_tab(active_tab_)));
}

void MainWindow::sync_search_edit_font() {
  if (!search_edit_) return;
  int px = -static_cast<int>(std::lround(14.0f * d2d_.dpi() / 96.0f));
  HFONT nf = CreateFontW(px, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                         OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_SWISS, L"Microsoft YaHei UI");
  if (!nf) return;
  SendMessageW(search_edit_, WM_SETFONT, reinterpret_cast<WPARAM>(nf), TRUE);
  SendMessageW(search_edit_, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN, MAKELPARAM(0, 0));
  if (search_edit_font_) DeleteObject(search_edit_font_);
  search_edit_font_ = nf;
}

bool MainWindow::popup_overlaps_search() const {
  if (!popup_menu_.open) return false;
  D2D1_RECT_F s = search_bar_rect();
  const D2D1_RECT_F& p = popup_menu_.rect;
  return p.left < s.right && p.right > s.left && p.top < s.bottom && p.bottom > s.top;
}

void MainWindow::sync_search_edit_theme() {
  if (HBRUSH nb = CreateSolidBrush(d2d_to_colorref(theme_.card))) {
    if (search_edit_brush_) DeleteObject(search_edit_brush_);
    search_edit_brush_ = nb;
  }
  if (search_edit_) InvalidateRect(search_edit_, nullptr, TRUE);
}

void MainWindow::sync_search_edit_layout() {
  if (!search_edit_) return;
  const bool scrolled = (overlay_ == OverlayMode::None && list_.scroll_y() > 0.5f);
  if (overlay_ != OverlayMode::None || popup_overlaps_search() || scrolled) {
    if ((overlay_ != OverlayMode::None || scrolled) && GetFocus() == search_edit_) SetFocus(hwnd_);
    if (overlay_ != OverlayMode::None || scrolled) search_history_open_ = false;
    if (last_search_edit_visible_) { ShowWindow(search_edit_, SW_HIDE); last_search_edit_visible_ = false; }
    return;
  }
  float scale = d2d_.dpi() / 96.0f;
  D2D1_RECT_F s = search_bar_rect();
  float right_res = get_search_edit_text().empty() ? 38.0f : 72.0f;
  int box_top = static_cast<int>(std::lround(s.top * scale));
  int box_bot = static_cast<int>(std::lround(s.bottom * scale));
  int th = static_cast<int>(std::lround(18.0f * scale));
  if (search_edit_font_ && hwnd_) {
    if (HDC hdc = GetDC(hwnd_)) {
      HGDIOBJ old = SelectObject(hdc, search_edit_font_);
      TEXTMETRICW tm{};
      if (GetTextMetricsW(hdc, &tm) && tm.tmHeight > 0) th = tm.tmHeight;
      SelectObject(hdc, old);
      ReleaseDC(hwnd_, hdc);
    }
  }
  int x = static_cast<int>(std::lround((s.left + 16.0f) * scale));
  int y = box_top + (std::max)(2, (box_bot - box_top - th) / 2);
  int w = (std::max)(20, static_cast<int>(std::lround((s.right - s.left - 16.0f - right_res) * scale)));
  int h = (std::min)((std::max)(18, box_bot - y - 2), th + 2);
  RECT cur{x, y, x + w, y + h};
  if (!last_search_edit_visible_ || memcmp(&cur, &last_search_edit_px_, sizeof(RECT)) != 0) {
    MoveWindow(search_edit_, x, y, w, h, TRUE);
    last_search_edit_px_ = cur;
  }
  if (!last_search_edit_visible_) { ShowWindow(search_edit_, SW_SHOW); last_search_edit_visible_ = true; }
}

void MainWindow::set_search_edit_text(const std::string& utf8) {
  if (!search_edit_) return;
  search_syncing_text_ = true;
  SetWindowTextW(search_edit_, utf8_to_wide(utf8).c_str());
  search_syncing_text_ = false;
  sync_search_edit_layout();
  invalidate(false);
}

std::string MainWindow::get_search_edit_text() const {
  if (!search_edit_) return search_query_;
  int len = GetWindowTextLengthW(search_edit_);
  if (len <= 0) return {};
  std::wstring buf(static_cast<size_t>(len) + 1, L'\0');
  buf.resize(static_cast<size_t>((std::max)(0, GetWindowTextW(search_edit_, buf.data(), len + 1))));
  return wide_to_utf8(buf);
}

void MainWindow::focus_search_bar() {
  if (overlay_ != OverlayMode::None) close_overlay(true);
  if (!search_edit_) return;
  if (list_.scroll_y() > 0.5f) list_.scroll_to_top();
  sync_search_edit_layout();
  SetFocus(search_edit_);
  SendMessageW(search_edit_, EM_SETSEL, 0, -1);
  if (get_search_edit_text().empty() && !current_search_history().empty()) search_history_open_ = true;
  invalidate(false);
}

void MainWindow::clear_inline_search() {
  KillTimer(hwnd_, kTimerSearchDebounce);
  search_query_.clear();
  tab_queries_[static_cast<size_t>(active_tab_)].clear();
  search_history_open_ = false;
  set_search_edit_text("");
  if (GetFocus() == search_edit_) SetFocus(hwnd_);
  if (active_tab_ == MainTab::Library) load_library("", local_dir_filter_);
  else if (active_tab_ == MainTab::Mine) load_mine();
  else if (active_tab_ == MainTab::Podcast) load_podcasts();
  else if (active_tab_ == MainTab::Radio) load_radios();
  else load_discover();
}

void MainWindow::on_search_edit_changed() {
  if (search_syncing_text_ || search_ime_composing_) return;
  sync_search_edit_layout();
  std::string txt = get_search_edit_text();
  tab_queries_[static_cast<size_t>(active_tab_)] = txt;
  if (!txt.empty()) search_history_open_ = false;
  else if (search_focused_ && !current_search_history().empty()) search_history_open_ = true;
  if (active_tab_ == MainTab::Library) { SetTimer(hwnd_, kTimerSearchDebounce, 200, nullptr); invalidate(false); }
  else if (active_tab_ == MainTab::Mine) { search_query_ = txt; load_mine(); }
  else if (txt.empty() && !search_query_.empty()) { search_query_.clear(); reload_current_tab(); }
  else invalidate(false);
}

const std::vector<std::string>& MainWindow::current_search_history() const {
  static const std::vector<std::string> kEmpty;
  if (active_tab_ == MainTab::Discover) return user_store_.search_history;
  if (active_tab_ == MainTab::Podcast) return user_store_.podcast_history;
  if (active_tab_ == MainTab::Radio) return user_store_.radio_history;
  return kEmpty;
}

D2D1_RECT_F MainWindow::search_history_popup_rect() const {
  size_t count = std::min<size_t>(current_search_history().size(), 8);
  if (count == 0) return {};
  D2D1_RECT_F s = search_bar_rect();
  float h = 6.0f + static_cast<float>(count) * 34.0f + 9.0f + 34.0f + 6.0f;
  return D2D1::RectF(s.left, s.bottom + 4.0f, s.right, s.bottom + 4.0f + h);
}

void MainWindow::submit_inline_search(const std::string& raw_input) {
  KillTimer(hwnd_, kTimerSearchDebounce);
  std::string out = dialogs::trim_ascii_ws(raw_input);
  list_.set_queue_mode(false);
  cancel_queue_drag();
  overlay_ = OverlayMode::None;
  overlay_closing_ = false;
  overlay_anim_active_ = false;
  overlay_anim_ = 1.0f;
  search_history_open_ = false;

  bool has_url = out.find("http://") != std::string::npos || out.find("https://") != std::string::npos;
  bool url_feed = (active_tab_ == MainTab::Podcast || active_tab_ == MainTab::Radio) && has_url;
  search_query_ = url_feed ? "" : out;
  tab_queries_[static_cast<size_t>(active_tab_)] = search_query_;
  if (url_feed || out != raw_input) set_search_edit_text(search_query_);

  if (!out.empty() && !has_url) {
    if (active_tab_ == MainTab::Podcast) user_store_.record_podcast_search(out);
    else if (active_tab_ == MainTab::Radio) user_store_.record_radio_search(out);
    else if (active_tab_ != MainTab::Library && active_tab_ != MainTab::Mine) user_store_.record_search(out);
  }

  if (active_tab_ == MainTab::Library) {
    load_library(search_query_, local_dir_filter_);
  } else if (active_tab_ == MainTab::Podcast) {
    if (out.empty()) { load_podcasts(); return; }
    uint32_t gen = ++req_gen_;
    if (!has_url) { feeds_.clear(); list_.set_error(""); apply_podcast_filter(); }
    set_tab_loading(MainTab::Podcast, true);
    run_bg_task([this, gen, out, country = user_store_.podcast_country]() -> std::function<void()> {
      MuzikoClient cli; PodcastResolveResult res; std::string err;
      bool ok = cli.resolve_podcast_input(out, 24, country, res, err);
      return [this, gen, ok, res = std::move(res), err]() mutable {
        if (gen != req_gen_) return;
        set_tab_loading(MainTab::Podcast, false);
        if (!ok) {
          std::string msg = err.empty() ? tr_u8("搜索失败", "Search failed") : err;
          if (feeds_.empty()) { list_.set_error(msg); invalidate(); } else show_toast(msg, true);
          return;
        }
        list_.set_error("");
        if (res.mode == "list") {
          for (const auto& f : res.list) user_store_.add_podcast_sub(f);
          load_podcasts();
          show_toast(std::string(tr_u8("已导入 ", "Imported ")) + std::to_string(res.list.size()) + tr_u8(" 个播客源", " podcasts"), false);
        } else if (res.mode == "single" && res.has_feed) {
          user_store_.add_podcast_sub(res.feed);
          show_toast(std::string(tr_u8("已订阅：", "Followed: ")) + res.feed.name, false);
          open_podcast_feed(res.feed, true);
        } else if (res.list.empty()) {
          show_toast(tr_u8("未找到匹配的播客节目", "No matching podcasts found"), false);
        } else {
          feeds_ = std::move(res.list); tab_loaded(MainTab::Podcast) = true; apply_podcast_filter();
        }
      };
    });
  } else if (active_tab_ == MainTab::Radio) {
    std::string radio_region_id = summary_.feed_region_id("radio");
    bool is_non_region_remote = summary_.feed_is_remote("radio", user_store_.radio_source) && user_store_.radio_source != radio_region_id;
    if (out.empty()) {
      load_radios();
    } else if (!has_url && is_non_region_remote) {
      auto to_lower = [](std::string s) { for (char& ch : s) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch))); return s; };
      std::string kw = to_lower(out);
      std::vector<TrackItem> filtered;
      for (const auto& st : radio_all_stations_)
        if (to_lower(st.title).find(kw) != std::string::npos || to_lower(st.category).find(kw) != std::string::npos || to_lower(st.tags).find(kw) != std::string::npos)
          filtered.push_back(st);
      set_list_items(std::move(filtered)); invalidate();
    } else {
      uint32_t gen = ++req_gen_;
      if (!has_url) { radio_all_stations_.clear(); radio_categories_.clear(); list_.set_error(""); set_list_items(radio_all_stations_); }
      set_tab_loading(MainTab::Radio, true);
      run_bg_task([this, gen, out, country = user_store_.radio_country, radio_region_id]() -> std::function<void()> {
        MuzikoClient cli; RadioResolveResult res; std::string err;
        bool ok = cli.resolve_radio_input(out, 40, country, res, err);
        if (res.mode == "search") for (auto& st : res.list) { if (st.source.empty()) st.source = radio_region_id; if (st.country.empty()) st.country = country; }
        return [this, gen, ok, res = std::move(res), err]() mutable {
          if (gen != req_gen_) return;
          set_tab_loading(MainTab::Radio, false);
          if (!ok) {
            std::string msg = err.empty() ? tr_u8("搜索失败", "Search failed") : err;
            if (radio_all_stations_.empty()) { list_.set_error(msg); invalidate(); } else show_toast(msg, true);
            return;
          }
          list_.set_error("");
          if (res.mode == "list") {
            int added = 0;
            for (const auto& st : res.list) if (!user_store_.is_radio_subscribed(st.canonical_key(), st.url)) { user_store_.toggle_radio_sub(st); ++added; }
            load_radios();
            show_toast(std::string(tr_u8("已导入 ", "Imported ")) + std::to_string(added) + tr_u8(" 个电台", " radio stations"), false);
          } else if (res.mode == "single" && !res.list.empty()) {
            const auto& st = res.list[0];
            if (!user_store_.is_radio_subscribed(st.canonical_key(), st.url)) user_store_.toggle_radio_sub(st);
            load_radios();
            show_toast(std::string(tr_u8("已收藏电台：", "Favorited: ")) + st.title, false);
          } else {
            radio_all_stations_ = std::move(res.list); rebuild_radio_categories();
            tab_loaded(MainTab::Radio) = true; set_list_items(radio_all_stations_); invalidate();
          }
        };
      });
    }
  } else if (active_tab_ == MainTab::Mine) {
    load_mine();
    if (!out.empty() && list_.items().empty()) handle_scheme_url(utf8_to_wide(out), true);
  } else if (has_url) {
    search_query_.clear();
    tab_queries_[static_cast<size_t>(MainTab::Discover)].clear();
    set_search_edit_text("");
    show_toast(tr_u8("正在解析歌单链接…", "Resolving playlist link…"));
    run_bg_task([this, out]() -> std::function<void()> {
      MuzikoClient cli; TrackItem pl; std::vector<TrackItem> tracks; std::string err;
      bool ok = cli.fetch_online_playlist_detail("", "", out, 500, 0, pl, tracks, err);
      return [this, ok, pl, tracks = std::move(tracks), err]() mutable {
        if (!ok || tracks.empty()) { show_toast(err.empty() ? tr_u8("未解析到可播放曲目", "No playable tracks found") : err, true); return; }
        clear_queue_context();
        player_.play_list(tracks, 0);
        if (!pl.source.empty() && !pl.rid.empty()) active_playlist_key_ = pl.source + ":" + pl.rid;
        active_queue_title_ = pl.title;
        open_overlay_queue(true);
        show_toast(std::string(tr_u8("已加载「", "Loaded \"")) + (pl.title.empty() ? std::string(tr_u8("在线歌单", "Online Playlist")) : pl.title) + tr_u8("」（", "\" (") + std::to_string(tracks.size()) + tr_u8(" 首）", " tracks)"));
      };
    });
  } else {
    load_discover();
  }
}

void MainWindow::on_drop_files(HDROP hdrop) {
  if (!hdrop) return;
  UINT count = DragQueryFileW(hdrop, 0xFFFFFFFF, nullptr, 0);
  auto is_audio_ext = [](const std::filesystem::path& p) {
    static const std::unordered_set<std::wstring> kExts{L".mp3", L".flac", L".m4a", L".aac", L".ogg", L".opus", L".wav", L".wma", L".ape", L".alac", L".aiff", L".aif"};
    std::wstring ext = p.extension().wstring();
    for (wchar_t& c : ext) c = static_cast<wchar_t>(towlower(c));
    return kExts.count(ext) > 0;
  };
  std::vector<std::filesystem::path> audio_files;
  constexpr size_t kMaxDropTracks = 500;
  for (UINT i = 0; i < count && audio_files.size() < kMaxDropTracks; ++i) {
    UINT len = DragQueryFileW(hdrop, i, nullptr, 0);
    if (len == 0) continue;
    std::wstring wpath(static_cast<size_t>(len) + 1, L'\0');
    DragQueryFileW(hdrop, i, wpath.data(), len + 1);
    wpath.resize(len);
    DWORD attr = GetFileAttributesW(wpath.c_str());
    if (attr == INVALID_FILE_ATTRIBUTES) continue;
    std::filesystem::path fp(wpath);
    if (attr & FILE_ATTRIBUTE_DIRECTORY) {
      std::vector<std::filesystem::path> dir_files;
      std::error_code ec;
      for (auto it = std::filesystem::recursive_directory_iterator(fp, std::filesystem::directory_options::skip_permission_denied, ec);
           !ec && it != std::filesystem::recursive_directory_iterator(); it.increment(ec)) {
        if (it->is_regular_file(ec) && is_audio_ext(it->path())) {
          dir_files.push_back(it->path());
          if (dir_files.size() + audio_files.size() >= kMaxDropTracks) break;
        }
      }
      std::sort(dir_files.begin(), dir_files.end(), [](const auto& a, const auto& b) { return a.wstring() < b.wstring(); });
      audio_files.insert(audio_files.end(), dir_files.begin(), dir_files.end());
    } else if (is_audio_ext(fp)) {
      audio_files.push_back(std::move(fp));
    }
  }
  DragFinish(hdrop);
  if (audio_files.empty()) { show_toast(tr_u8("未发现可播放的音频文件", "No supported audio files found"), false); return; }

  std::vector<TrackItem> tracks;
  tracks.reserve(audio_files.size());
  for (const auto& fp : audio_files) {
    TrackItem t;
    std::string utf8_path = wide_to_utf8(fp.wstring());
    std::string uri = file_path_to_uri(utf8_path);
    t.key = "localfile:" + utf8_path; t.kind = "library"; t.title = wide_to_utf8(fp.stem().wstring()); t.url = uri; t.direct_url = uri;
    tracks.push_back(std::move(t));
  }
  clear_queue_context();
  player_.play_list(tracks, 0);
  show_toast(tracks.size() == 1 ? (std::string(tr_u8("正在播放：", "Playing: ")) + tracks[0].title)
                                : (std::string(tr_u8("已加载 ", "Loaded ")) + std::to_string(tracks.size()) + tr_u8(" 首音频", " tracks")), false);
}

void MainWindow::open_music_folder_picker() {
  std::string folder;
  if (!dialogs::pick_folder(hwnd_, tr(L"选择本地曲库文件夹", L"Select Local Library Folder"), folder)) return;
  config_.music_dir = folder;
  ConfigStore::save(config_);
  std::string err;
  if (!MuzikoBridge::instance().open(config_.music_dir, err)) { show_toast(err, true); return; }
  search_query_.clear();
  tab_queries_[static_cast<size_t>(MainTab::Library)].clear();
  set_search_edit_text("");
  tab_loaded(MainTab::Library) = false;
  show_toast(std::string(tr_u8("已切换曲库目录：", "Library folder changed: ")) + folder, false);
  load_library("", "");
}

void MainWindow::open_podcast_country_menu(POINT screen_pt, const std::string& source_id) {
  auto regions = summary_.feed_regions("podcast", source_id);
  if (regions.empty()) return;
  std::vector<PopupMenuItem> items;
  bool src_active = source_id.empty() || user_store_.podcast_source == source_id;
  for (size_t i = 0; i < regions.size() && i < 64; ++i) {
    std::string reg = regions[i];
    menu_add(items, utf8_to_wide(TrackItem::region_badge_name(reg, false)),
             [this, reg, source_id]() {
               if (!source_id.empty() && user_store_.podcast_source != source_id) {
                 user_store_.podcast_source = source_id;
                 active_podcast_cat_.clear();
               }
               user_store_.podcast_country = reg;
               user_store_.save();
               source_bar_cached_ = false;
               invalidate(true);
               load_podcasts();
             },
             false, src_active && user_store_.podcast_country == reg, false, region_flag_badge(reg));
  }
  open_popup_menu(screen_pt, false, std::move(items));
}

void MainWindow::open_podcast_board_menu(POINT screen_pt) {
  if (podcast_boards_.empty()) return;
  std::vector<PopupMenuItem> items;
  for (size_t i = 0; i < podcast_boards_.size() && i < 40; ++i) {
    std::string bid = podcast_boards_[i].id;
    menu_add(items, utf8_to_wide(podcast_boards_[i].name),
             [this, bid]() { active_podcast_genre_ = bid; load_podcasts(); },
             false, active_podcast_genre_ == bid);
  }
  open_popup_menu(screen_pt, false, std::move(items));
}

void MainWindow::open_radio_country_menu(POINT screen_pt, const std::string& source_id) {
  std::vector<PopupMenuItem> items;
  bool src_active = source_id.empty() || user_store_.radio_source == source_id;
  auto pick_country = [this, source_id](const std::string& cid) {
    if (!source_id.empty() && user_store_.radio_source != source_id) {
      user_store_.radio_source = source_id;
      radio_boards_.clear();
      active_radio_cat_.clear();
      active_radio_board_.clear();
    }
    user_store_.radio_country = cid;
    user_store_.save();
    source_bar_cached_ = false;
    invalidate(true);
    load_radios();
  };
  menu_add(items, tr(L"全球", L"Global"),
           [pick_country]() { pick_country(""); },
           false, src_active && user_store_.radio_country.empty(), false, L"");
  for (size_t i = 0; i < radio_countries_.size() && i < 50; ++i) {
    if (radio_countries_[i].id.empty()) continue;
    std::string cid = radio_countries_[i].id;
    menu_add(items, utf8_to_wide(radio_country_label(cid, radio_countries_)),
             [pick_country, cid]() { pick_country(cid); },
             false, src_active && user_store_.radio_country == cid, false, region_flag_badge(cid));
  }
  open_popup_menu(screen_pt, false, std::move(items));
}

void MainWindow::confirm_delete_local_track(const TrackItem& t) {
  std::string rel = t.local_file(), key = t.canonical_key(), title = t.title;
  if (!dialogs::confirm_action(hwnd_, tr(L"删除曲目", L"Delete Track"),
                               tr(L"确定永久删除「", L"Permanently delete \"") + utf8_to_wide(title) + tr(L"」？此操作不可撤销。", L"\"? This cannot be undone."))) return;
  run_bg_task([this, rel, key, title]() -> std::function<void()> {
    MuzikoClient cli; std::string err;
    bool ok = cli.delete_local_track(rel, err);
    return [this, ok, err, key, title]() {
      if (!ok) { show_toast(err.empty() ? tr_u8("删除失败", "Delete failed") : err, true); return; }
      for (int i = static_cast<int>(user_store_.queue.size()) - 1; i >= 0; --i) {
        if (user_store_.queue[static_cast<size_t>(i)].canonical_key() == key) { active_queue_title_.clear(); player_.remove_from_queue(i); }
      }
      user_store_.remove_track_references(key);
      user_store_.save();
      show_toast(std::string(tr_u8("已删除：", "Deleted: ")) + title, false);
      tab_loaded(MainTab::Library) = false;
      if (np_queue_visible()) rebuild_queue_list(false);
      else if (active_tab_ == MainTab::Library) load_library(search_query_, local_dir_filter_);
      else if (active_tab_ == MainTab::Mine) load_mine();
      invalidate();
    };
  });
}

void MainWindow::open_add_to_playlist_menu(const TrackItem& t, POINT) {
  if (t.kind == "radio") return;
  auto res = dialogs::show_add_to_playlist_dialog(hwnd_, t, user_store_.playlists);
  if (!res.accepted) return;
  std::string pl_id, pname;
  if (res.create_new) {
    if (res.new_name.empty()) return;
    pl_id = user_store_.create_playlist(res.new_name);
    if (pl_id.empty()) { show_toast(tr_u8("已存在同名歌单", "Playlist with the same name already exists"), true); return; }
    pname = res.new_name;
  } else if (!res.playlist_id.empty()) {
    pl_id = res.playlist_id;
    for (const auto& p : user_store_.playlists) if (p.id == pl_id) { pname = p.name; break; }
  } else {
    return;
  }
  user_store_.add_to_playlist(pl_id, t);
  show_toast(std::string(tr_u8("已加入歌单：", "Added to playlist: ")) + pname, false);
  if (active_tab_ == MainTab::Mine) load_mine(); else invalidate(true);
}

void MainWindow::start_body_anim(float dur_ms, float slide_px, bool closing) {
  BOOL anim = TRUE;
  SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &anim, 0);
  if (!hwnd_ || !anim) {
    if (closing) finish_close_overlay();
    else { overlay_anim_active_ = false; overlay_anim_ = 1.0f; }
    return;
  }
  overlay_closing_ = closing;
  overlay_anim_active_ = true;
  overlay_anim_ = closing ? 1.0f : 0.0f;
  overlay_anim_dur_ = dur_ms;
  overlay_anim_slide_ = slide_px;
  overlay_anim_start_ms_ = GetTickCount64();
  SetTimer(hwnd_, kTimerInertia, 16, nullptr);
}

void MainWindow::open_overlay_lyrics(bool prefer_lyrics_in_cover) {
  bool was_none = (overlay_ == OverlayMode::None) || overlay_closing_;
  overlay_closing_ = false;
  cancel_queue_drag();
  const TrackItem* cur = player_.current_track();
  lyrics_in_cover_ = prefer_lyrics_in_cover && cur && cur->kind != "radio" && cur->kind != "podcast";
  overlay_ = OverlayMode::Lyrics;
  bool show_q = np_queue_visible();
  list_.set_queue_mode(show_q);
  if (show_q) rebuild_queue_list(false);
  last_sleep_rem_secs_ = player_.sleep_remaining_secs();
  if (was_none || !np_is_three_col()) start_body_anim(was_none ? 210.0f : 130.0f, was_none ? 12.0f : 0.0f);
  layout();
  if (show_q) locate_current_in_queue();
  invalidate(false);
}

void MainWindow::open_overlay_queue(bool scroll_to_current) {
  bool was_none = (overlay_ == OverlayMode::None) || overlay_closing_;
  overlay_closing_ = false;
  cancel_queue_drag();
  overlay_ = OverlayMode::Queue;
  list_.set_queue_mode(true);
  rebuild_queue_list(false);
  if (was_none || !np_is_three_col()) start_body_anim(was_none ? 210.0f : 130.0f, was_none ? 12.0f : 0.0f);
  layout();
  if (scroll_to_current) locate_current_in_queue();
  invalidate(false);
}

void MainWindow::finish_close_overlay() {
  if (overlay_ == OverlayMode::None) return;
  bool had_q = (overlay_ == OverlayMode::Queue) || list_.queue_mode();
  overlay_closing_ = false;
  overlay_anim_active_ = false;
  overlay_anim_ = 1.0f;
  cancel_queue_drag();
  list_.set_queue_mode(false);
  overlay_ = OverlayMode::None;
  ov_top_hover_ = 0; np_hover_btn_ = 0; q_filter_hover_ = 0; lyric_hover_idx_ = -1;
  layout();
  start_body_anim(130.0f);
  if (had_q) restore_or_reload_current_tab(); else invalidate(false);
}

void MainWindow::close_overlay(bool instant) {
  if (overlay_ == OverlayMode::None) return;
  if (instant) { finish_close_overlay(); return; }
  if (overlay_closing_) return;
  cancel_queue_drag();
  start_body_anim(160.0f, 10.0f, true);
  invalidate(false);
}

std::optional<PodcastFeed> MainWindow::queue_podcast_feed() const {
  const TrackItem* ep = nullptr;
  if (const TrackItem* cur = player_.current_track(); cur && cur->kind == "podcast" && !cur->feed_url.empty()) ep = cur;
  else for (const auto& t : user_store_.queue) if (t.kind == "podcast" && !t.feed_url.empty()) { ep = &t; break; }
  if (!ep) return std::nullopt;
  return PodcastFeed{ep->feed_url, !ep->feed_name.empty() ? ep->feed_name : (!ep->artist.empty() ? ep->artist : ep->title),
                     ep->category, ep->feed_url, ep->pic, ep->source};
}

bool MainWindow::queue_has_podcast_filter() const {
  if (!np_queue_visible() || user_store_.queue.empty()) return false;
  return queue_podcast_feed().has_value() ||
         std::any_of(user_store_.queue.begin(), user_store_.queue.end(), [](const TrackItem& x) { return x.kind == "podcast"; });
}

void MainWindow::rebuild_queue_list(bool reset_scroll) {
  if (!np_queue_visible()) return;
  if (!queue_has_podcast_filter()) queue_unplayed_only_ = false;
  queue_row_map_.clear();
  std::vector<TrackItem> displayed;
  displayed.reserve(user_store_.queue.size());
  for (int i = 0; i < static_cast<int>(user_store_.queue.size()); ++i) {
    const auto& t = user_store_.queue[static_cast<size_t>(i)];
    if (queue_unplayed_only_ && t.kind == "podcast" && is_episode_finished(user_store_, t) && i != user_store_.queue_index) continue;
    queue_row_map_.push_back(i);
    displayed.push_back(t);
  }
  list_.set_empty_state(queue_unplayed_only_ ? tr(L"没有未听单集", L"No unplayed episodes") : tr(L"暂无曲目", L"No tracks"), L"");
  set_list_items(std::move(displayed), reset_scroll);
}

void MainWindow::locate_current_in_queue() {
  if (!np_queue_visible() || user_store_.queue_index < 0) return;
  for (int i = 0; i < static_cast<int>(queue_row_map_.size()); ++i) {
    if (queue_row_map_[static_cast<size_t>(i)] == user_store_.queue_index) {
      list_.scroll_to_index_centered(i); invalidate(false); return;
    }
  }
}

int MainWindow::queue_real_index(int displayed_idx) const {
  if (!np_queue_visible()) return displayed_idx;
  if (displayed_idx < 0 || displayed_idx >= static_cast<int>(queue_row_map_.size())) return -1;
  return queue_row_map_[static_cast<size_t>(displayed_idx)];
}

void MainWindow::remove_queue_item_at(int real_idx) {
  if (real_idx < 0 || real_idx >= static_cast<int>(user_store_.queue.size())) return;
  if (!active_queue_playlist_id_.empty())
    user_store_.remove_from_playlist(active_queue_playlist_id_, user_store_.queue[static_cast<size_t>(real_idx)].canonical_key());
  active_queue_title_.clear();
  player_.remove_from_queue(real_idx);
  if (user_store_.queue.empty()) clear_queue_context();
  if (np_queue_visible()) rebuild_queue_list(false);
  invalidate();
}

void MainWindow::clear_queue_context() {
  active_playlist_key_.clear(); active_queue_title_.clear(); active_queue_playlist_id_.clear();
  queue_sort_mode_.clear(); queue_unplayed_only_ = false;
}

void MainWindow::cancel_queue_drag() {
  queue_drag_pending_ = false; queue_drag_active_ = false;
  queue_drag_from_ = -1; queue_drag_target_ = -1;
  queue_drag_hit_action_ = ListHitAction::None;
  list_.set_drag_state(-1, -1);
}

void MainWindow::play_list_row(int idx) {
  if (idx < 0 || idx >= static_cast<int>(list_.items().size())) return;
  const TrackItem& t = list_.items()[static_cast<size_t>(idx)];
  if (np_queue_visible()) {
    if (int real_idx = queue_real_index(idx); real_idx >= 0) player_.play_index(real_idx);
    return;
  }
  if (active_tab_ == MainTab::Discover && !search_query_.empty()) { if (player_.play_insert_next(t)) active_queue_title_.clear(); return; }
  clear_queue_context();
  if (t.kind == "radio" || (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::History && t.kind == "podcast")) {
    player_.play_list({t}, 0);
  } else if (active_tab_ == MainTab::Mine && (mine_sub_ == MineSubTab::History || (mine_sub_ == MineSubTab::Podcast && t.kind == "podcast"))) {
    bool pod_only = (mine_sub_ == MineSubTab::Podcast);
    std::vector<TrackItem> sub; int sub_idx = 0;
    for (int k = 0; k < static_cast<int>(list_.items().size()); ++k) {
      const auto& it = list_.items()[static_cast<size_t>(k)];
      if (pod_only ? (it.kind == "podcast") : (it.kind != "radio" && it.kind != "podcast")) {
        if (k == idx) sub_idx = static_cast<int>(sub.size());
        sub.push_back(it);
      }
    }
    player_.play_list(sub, sub_idx);
  } else {
    player_.play_list(list_.items(), idx);
  }
}

void MainWindow::on_command(WORD id) {
  if (id == 4001) { player_.play(); return; }
  if (id == 4002) { player_.pause(); return; }
  if (id == 4003) { player_.play_next(false); return; }
  if (id == 4004) { player_.play_previous(); return; }
  if (id == 4005) { player_.stop(); return; }

  auto apply_theme = [&]() {
    theme_ = resolve_theme(user_store_.theme);
    reset_gradient_brushes();
    sync_search_edit_theme();
    apply_titlebar_theme();
    dialogs::set_dialog_theme(theme_);
  };
  auto set_theme = [&](const std::string& name) {
    user_store_.theme = name; user_store_.save(); apply_theme(); invalidate();
  };

  if (id >= kCmdThemeAuto && id <= kCmdThemeMintAuto) {
    static const char* kNames[] = {"auto", "porcelain", "mint", "paper", "obsidian", "forest", "mint-auto"};
    set_theme(kNames[id - kCmdThemeAuto]);
    return;
  }
  if (id >= kCmdQualStandard && id <= kCmdQualLossless) {
    player_.set_quality(id == kCmdQualStandard ? AudioQuality::Standard : (id == kCmdQualLossless ? AudioQuality::Lossless : AudioQuality::High));
    return;
  }
  if (id >= kCmdPodCountryBase && id < kCmdPodCountryBase + 64) {
    auto regions = summary_.feed_regions("podcast");
    if (size_t idx = static_cast<size_t>(id - kCmdPodCountryBase); idx < regions.size()) {
      user_store_.podcast_country = regions[idx]; user_store_.save(); source_bar_cached_ = false; invalidate(true); load_podcasts();
    }
    return;
  }
  if (id >= kCmdPodBoardBase && id < kCmdPodBoardBase + 40) {
    if (size_t idx = static_cast<size_t>(id - kCmdPodBoardBase); idx < podcast_boards_.size()) {
      active_podcast_genre_ = podcast_boards_[idx].id; load_podcasts();
    }
    return;
  }
  if (id >= kCmdRadioCountryBase && id <= kCmdRadioCountryBase + 50) {
    if (id == kCmdRadioCountryBase) user_store_.radio_country.clear();
    else if (size_t idx = static_cast<size_t>(id - kCmdRadioCountryBase - 1); idx < radio_countries_.size()) user_store_.radio_country = radio_countries_[idx].id;
    user_store_.save(); source_bar_cached_ = false; invalidate(true); load_radios();
    return;
  }

  switch (id) {
    case kCmdTrayShow: restore_and_activate(); break;
    case kCmdTrayPrev: player_.play_previous(); break;
    case kCmdTrayPlayPause: trigger_play_or_fallback(); break;
    case kCmdTrayNext: player_.play_next(false); break;
    case kCmdTrayQuit: really_quit_ = true; DestroyWindow(hwnd_); break;
    case kCmdPickMusicDir: open_music_folder_picker(); break;
    case kCmdToggleProxy:
      user_store_.force_proxy = !user_store_.force_proxy;
      user_store_.save();
      show_toast(user_store_.force_proxy ? tr_u8("已开启服务端代理", "Service proxy enabled") : tr_u8("已关闭服务端代理，恢复直连", "Service proxy disabled, direct connection"), false);
      break;
    case kCmdClearPersonal: {
      bool wipe_all = false;
      bool clear_ok = dialogs::confirm_action(hwnd_, tr(L"清除数据", L"Clear Data"),
          tr(L"「清空数据」仅清空本机收藏、历史、歌单、进度与设置；「彻底清理」将删除所有应用数据、账号凭据、自定义音源与缓存并退出（不影响本地曲库文件）。此操作不可撤销。",
             L"\"Clear Data\" resets local favorites, history, playlists, progress, and settings. \"Wipe All\" removes all app data, accounts, sources, and caches and quits (local music files are kept). This cannot be undone."),
          tr(L"清空数据", L"Clear Data"), tr(L"彻底清理", L"Wipe All"), &wipe_all);
      if (wipe_all) {
        remove_tray(); img_cache_.shutdown(); MuzikoBridge::instance().close();
        std::error_code ec; std::filesystem::remove_all(ConfigStore::app_data_dir(), ec);
        RegDeleteTreeW(HKEY_CURRENT_USER, L"Software\\Classes\\muziko");
        ExitProcess(0);
      }
      if (clear_ok) {
        if (!user_store_.clear_all()) { show_toast(tr_u8("清除数据失败", "Failed to clear data"), true); break; }
        reload_after_store_reset();
        show_toast(tr_u8("已清除本机数据", "Local data cleared"), false);
      }
      break;
    }
    case kCmdAbout: {
      dialogs::AboutLiveCallback live_cb = [&](HWND about_hwnd, const std::wstring& lcmd) -> bool {
        HWND host = about_hwnd ? about_hwnd : hwnd_;
        if (lcmd.rfind(L"theme:", 0) == 0) {
          const auto& cur_t = user_store_.theme;
          bool green = (cur_t == "mint" || cur_t == "forest" || cur_t == "mint-auto");
          bool paper = (cur_t == "paper");
          int mode = (cur_t == "porcelain" || cur_t == "mint") ? 0 : ((cur_t == "obsidian" || cur_t == "forest") ? 1 : 2);
          static const char* kPair[2][3] = {{"porcelain", "obsidian", "auto"}, {"mint", "forest", "mint-auto"}};
          if (lcmd == L"theme:fam_red") { set_theme(kPair[0][paper ? 2 : mode]); return true; }
          if (lcmd == L"theme:fam_green") { set_theme(kPair[1][paper ? 2 : mode]); return true; }
          if (lcmd == L"theme:paper") { set_theme("paper"); return true; }
          if (!paper && lcmd == L"theme:mode_light") { set_theme(kPair[green ? 1 : 0][0]); return true; }
          if (!paper && lcmd == L"theme:mode_dark") { set_theme(kPair[green ? 1 : 0][1]); return true; }
          if (!paper && lcmd == L"theme:mode_auto") { set_theme(kPair[green ? 1 : 0][2]); return true; }
          if (lcmd == L"theme:auto" || lcmd == L"theme:porcelain" || lcmd == L"theme:mint" ||
              lcmd == L"theme:obsidian" || lcmd == L"theme:forest" || lcmd == L"theme:mint-auto") {
            set_theme(wide_to_utf8(lcmd.substr(6))); return true;
          }
          return false;
        }
        if (lcmd == L"qual:standard" || lcmd == L"quality:standard") { player_.set_quality(AudioQuality::Standard); invalidate(false); return true; }
        if (lcmd == L"qual:high" || lcmd == L"quality:high") { player_.set_quality(AudioQuality::High); invalidate(false); return true; }
        if (lcmd == L"qual:lossless" || lcmd == L"quality:lossless") { player_.set_quality(AudioQuality::Lossless); invalidate(false); return true; }
        if (lcmd == L"proxy" || lcmd == L"proxy:toggle" || lcmd == L"proxy:on" || lcmd == L"proxy:off" || lcmd == L"proxy:1" || lcmd == L"proxy:0") {
          user_store_.force_proxy = (lcmd == L"proxy:on" || lcmd == L"proxy:1") ? true : ((lcmd == L"proxy:off" || lcmd == L"proxy:0") ? false : !user_store_.force_proxy);
          user_store_.save();
          show_toast(user_store_.force_proxy ? tr_u8("已开启服务端代理", "Service proxy enabled") : tr_u8("已关闭服务端代理，恢复直连", "Service proxy disabled, direct connection"), false);
          return true;
        }
        if (lcmd == L"close:smart" || lcmd == L"close:tray" || lcmd == L"close:exit") {
          config_.set_close_behavior(lcmd == L"close:smart" ? CloseBehavior::Smart : (lcmd == L"close:tray" ? CloseBehavior::MinimizeToTray : CloseBehavior::Exit));
          ConfigStore::save(config_); return true;
        }
        if (lcmd == L"auto_update:on" || lcmd == L"auto_update:off") {
          user_store_.auto_check_update = (lcmd == L"auto_update:on"); user_store_.save(); return true;
        }
        if (lcmd.rfind(L"ignore_update:", 0) == 0) {
          user_store_.ignored_update_version = wide_to_utf8(lcmd.substr(14)); user_store_.save();
          available_update_.reset(); invalidate(false); return true;
        }
        if (lcmd == L"copy_core") { copy_to_clipboard(summary_.remote_url); return true; }
        if (lcmd == L"src_sw" || lcmd == L"src_ed") { open_sources_dialog(host, lcmd == L"src_ed"); return true; }
        if (lcmd.rfind(L"tf:", 0) == 0) {
          std::string kind = wide_to_utf8(lcmd.substr(3));
          if (!summary_.read_only || kind == "user")
            dialogs::show_transfer_dialog(host, kind, [this](const TransferImportResult& res) { apply_transfer_imported(res); }, [this](const std::string& s) { copy_to_clipboard(s); });
          return true;
        }
        if (lcmd == L"vip") {
          if (!summary_.vip_sources().empty()) {
            dialogs::show_vip_dialog(host, summary_, vips_,
                [this](const std::vector<VIPStatus>& next_vips, bool clear_cloud, const std::string& toast_msg, bool is_err) {
                  vips_ = next_vips;
                  if (clear_cloud) cloud_playlists_.clear();
                  if (active_tab_ == MainTab::Discover) load_discover();
                  else tab_loaded(MainTab::Discover) = false;
                  if (!toast_msg.empty()) show_toast(toast_msg, is_err);
                  invalidate(false);
                });
          }
          return true;
        }
        if (lcmd == L"pick_dir") {
          std::string folder;
          if (dialogs::pick_folder(host, tr(L"选择本地曲库文件夹", L"Select Local Library Folder"), folder) && !folder.empty()) {
            config_.music_dir = folder; ConfigStore::save(config_);
            std::string err;
            if (!MuzikoBridge::instance().open(config_.music_dir, err)) { show_toast(err, true); return true; }
            summary_.root_dir = folder;
            search_query_.clear();
            tab_queries_[static_cast<size_t>(MainTab::Library)].clear();
            set_search_edit_text("");
            tab_loaded(MainTab::Library) = false;
            show_toast(std::string(tr_u8("已切换曲库目录：", "Library folder changed: ")) + folder, false);
            load_library("", "");
          }
          return true;
        }
        if (lcmd == L"clear") {
          bool wipe_all = false;
          bool clear_ok = dialogs::confirm_action(host, tr(L"清除数据", L"Clear Data"),
              tr(L"「清空数据」仅清空本机收藏、历史、歌单、进度与设置；「彻底清理」将删除所有应用数据、账号凭据、自定义音源与缓存并退出（不影响本地曲库文件）。此操作不可撤销。",
                 L"\"Clear Data\" resets local favorites, history, playlists, progress, and settings. \"Wipe All\" removes all app data, accounts, sources, and caches and quits (local music files are kept). This cannot be undone."),
              tr(L"清空数据", L"Clear Data"), tr(L"彻底清理", L"Wipe All"), &wipe_all);
          if (wipe_all) {
            remove_tray(); img_cache_.shutdown(); MuzikoBridge::instance().close();
            std::error_code ec; std::filesystem::remove_all(ConfigStore::app_data_dir(), ec);
            RegDeleteTreeW(HKEY_CURRENT_USER, L"Software\\Classes\\muziko");
            ExitProcess(0);
          }
          if (clear_ok) {
            if (!user_store_.clear_all()) show_toast(tr_u8("清除数据失败", "Failed to clear data"), true);
            else { reload_after_store_reset(); show_toast(tr_u8("已清除本机数据", "Local data cleared"), false); return false; }
          }
          return true;
        }
        if (lcmd == L"switch_core") {
          auto norm_core = [](std::string s) {
            s = dialogs::trim_ascii_ws(std::move(s));
            while (!s.empty() && s.back() == '/') s.pop_back();
            return s;
          };
          std::string prev_url = norm_core(summary_.remote_url), url_in = summary_.remote_url;
          if (dialogs::prompt_text(host, tr(L"切换核心服务", L"Switch Core Service"),
                                   tr(L"输入远程服务地址；留空切回内置核心", L"Enter remote service URL; leave blank for built-in core"),
                                   url_in, false, url_in, true, L"[http://]host:port[/token]", L"", L"",
                                   tr(L"连接远程", L"Connect"), tr(L"使用内置", L"Built-in"),
                                   [](const std::string& url, std::string& err) { return MuzikoClient{}.set_remote(url, err); })) {
            if (norm_core(url_in) != prev_url) {
              if (url_in.empty()) { summary_.remote_url.clear(); summary_.remote_error.clear(); }
              clear_remote_caches(); layout(); bootstrap_health();
              show_toast(url_in.empty() ? tr_u8("已切回内置核心", "Switched to built-in core") : tr_u8("已连接远程服务", "Connected to remote service"), false);
              return false;
            }
          }
          return true;
        }
        return false;
      };
      dialogs::AboutUpdateCheckedCallback on_upd_checked = [&](bool ok, const UpdateInfo& info, const std::string& err) {
        if (!ok) { show_toast(err.empty() ? tr_u8("检查更新失败", "Failed to check for updates") : err, true); return; }
        config_.last_update_check_at = std::chrono::duration_cast<std::chrono::seconds>(std::chrono::system_clock::now().time_since_epoch()).count();
        ConfigStore::save(config_);
        if (info.has_update && !info.latest_version.empty()) {
          available_update_ = info;
          if (user_store_.ignored_update_version == info.latest_version) { user_store_.ignored_update_version.clear(); user_store_.save(); }
        } else {
          available_update_.reset();
          show_toast(tr_u8("当前已是最新版本", "You're up to date"), false);
        }
        invalidate(false);
      };
      std::wstring cmd;
      auto act = dialogs::show_about(hwnd_, summary_, user_store_, &cmd, live_cb, has_visible_update() ? &*available_update_ : nullptr, on_upd_checked);
      if (act == dialogs::AboutAction::Command) {
        if (cmd == L"update_restarting") { really_quit_ = true; DestroyWindow(hwnd_); }
        else if (cmd == L"check_update") { if (has_visible_update()) open_update_dialog(*available_update_); else check_for_updates(true, true); }
      }
      break;
    }
    case kCmdNewPlaylist: {
      std::string name;
      if (dialogs::prompt_text(hwnd_, tr(L"新建歌单", L"New Playlist"), L"", "", false, name, false, tr(L"歌单名称", L"Playlist name")) && !name.empty()) {
        if (user_store_.create_playlist(name).empty()) show_toast(tr_u8("已存在同名歌单", "Playlist with the same name already exists"), true);
        else load_mine();
      }
      break;
    }
    case kCmdSourcesDialog:
      if (!summary_.read_only) open_sources_dialog(hwnd_, false);
      break;
    case kCmdVipDialog: {
      if (summary_.vip_sources().empty()) break;
      dialogs::show_vip_dialog(hwnd_, summary_, vips_,
          [this](const std::vector<VIPStatus>& next_vips, bool clear_cloud, const std::string& toast_msg, bool is_err) {
            vips_ = next_vips;
            if (clear_cloud) cloud_playlists_.clear();
            if (active_tab_ == MainTab::Discover) load_discover();
            else tab_loaded(MainTab::Discover) = false;
            invalidate(false);
            if (!toast_msg.empty()) show_toast(toast_msg, is_err);
          });
      break;
    }
    default: break;
  }
}

void MainWindow::start_batch_download(std::vector<TrackItem> tracks, const std::string& dir) {
  if (!summary_.can_write_library()) return;
  if (batch_dl_running_ || batch_dl_confirming_) { show_toast(tr_u8("已有下载任务进行中", "Download already in progress"), false); return; }
  std::vector<TrackItem> targets;
  std::unordered_set<std::string> seen;
  for (const auto& t : tracks) if (t.is_downloadable() && seen.insert(t.canonical_key()).second) targets.push_back(t);
  if (targets.empty()) { show_toast(tr_u8("没有可下载的在线曲目", "No downloadable tracks"), false); return; }
  if (batch_dl_checking_ || batch_dl_confirming_) return;
  batch_dl_checking_ = true;
  run_bg_task([this, targets = std::move(targets), dir]() mutable -> std::function<void()> {
    MuzikoClient cli;
    auto exists = cli.check_downloaded(targets, dir);
    std::vector<TrackItem> pending; int skipped = 0;
    for (size_t i = 0; i < targets.size(); ++i) {
      if (i < exists.size() && exists[i]) ++skipped; else pending.push_back(std::move(targets[i]));
    }
    return [this, pending = std::move(pending), skipped, dir]() mutable {
      batch_dl_checking_ = false;
      if (batch_dl_running_ || batch_dl_confirming_) return;
      if (pending.empty()) {
        show_toast(skipped == 1 ? tr_u8("该曲目已存在", "Track already exists") : (std::string(tr_u8("全部 ", "All ")) + std::to_string(skipped) + tr_u8(" 首曲目已存在", " tracks already exist")), false);
        return;
      }
      if (pending.size() > 1) {
        std::wstring msg = skipped > 0
            ? (tr(L"即将下载 ", L"Download ") + std::to_wstring(pending.size()) + tr(L" 首在线曲目（已跳过 ", L" tracks (skipped ") + std::to_wstring(skipped) + tr(L" 首已存在），是否继续？", L" existing)?"))
            : (tr(L"即将下载 ", L"Download ") + std::to_wstring(pending.size()) + tr(L" 首在线曲目到本地曲库，是否继续？", L" tracks to local library?"));
        batch_dl_confirming_ = true;
        bool confirmed = dialogs::confirm_action(hwnd_, tr(L"确认批量下载", L"Confirm Batch Download"), msg);
        batch_dl_confirming_ = false;
        if (!confirmed || batch_dl_running_ || !gate_->alive.load()) return;
      }
      uint32_t seq = ++batch_dl_seq_;
      batch_dl_running_ = true; batch_dl_progress_ = 0.06f;
      batch_dl_status_ = std::string(tr_u8("下载中 1/", "Downloading 1/")) + std::to_string(pending.size());
      batch_dl_cancel_ = std::make_shared<std::atomic<bool>>(false);
      invalidate(false);
      auto g = gate_; auto cancel = batch_dl_cancel_; AudioQuality q = user_store_.quality;
      run_bg_task([this, g, cancel, seq, targets = std::move(pending), q, dir]() -> std::function<void()> {
        MuzikoClient cli; int ok_cnt = 0, fail_cnt = 0; std::string last_err;
        const int total = static_cast<int>(targets.size());
        for (int i = 0; i < total; ++i) {
          if (!g->alive.load() || cancel->load()) break;
          if (HWND target = g->hwnd.load(); target && g->alive.load()) {
            std::string prog = std::string(tr_u8("下载中 ", "Downloading ")) + std::to_string(i + 1) + "/" + std::to_string(total);
            float pct = std::max(0.06f, static_cast<float>(i) / static_cast<float>(total));
            auto* tp = new UiTaskPayload{[this, seq, prog, pct]() {
              if (batch_dl_seq_ == seq) { batch_dl_status_ = prog; batch_dl_progress_ = pct; invalidate(false); }
            }};
            if (!PostMessageW(target, WM_APP_TASK_DONE, 0, reinterpret_cast<LPARAM>(tp))) delete tp;
          }
          std::string saved, err;
          if (cli.download_track(targets[static_cast<size_t>(i)], q, saved, err, dir)) ++ok_cnt;
          else if (!cancel->load()) { ++fail_cnt; if (!err.empty()) last_err = err; }
        }
        if (!g->alive.load()) return {};
        return [this, seq, ok_cnt, fail_cnt, last_err]() {
          if (batch_dl_seq_ == seq) {
            batch_dl_running_ = false; batch_dl_progress_ = 0.0f; batch_dl_status_.clear();
            if (fail_cnt == 0 && ok_cnt > 0) show_toast(std::string(tr_u8("下载完成：共 ", "Downloaded ")) + std::to_string(ok_cnt) + tr_u8(" 首", " tracks"), false);
            else if (ok_cnt == 0 && fail_cnt > 0) show_toast(std::string(tr_u8("下载失败", "Download failed")) + (last_err.empty() ? "" : (std::string(tr_u8("：", ": ")) + last_err)), true);
            else if (ok_cnt + fail_cnt > 0) show_toast(std::string(tr_u8("下载完成：成功 ", "Done: ")) + std::to_string(ok_cnt) + tr_u8(" 首，失败 ", " succeeded, ") + std::to_string(fail_cnt) + tr_u8(" 首", " failed"), false);
            invalidate(false);
          }
          if (ok_cnt > 0) {
            tab_loaded(MainTab::Library) = false;
            if (active_tab_ == MainTab::Library) load_library(search_query_, local_dir_filter_);
          }
        };
      });
    };
  });
}

}  // namespace muziko
