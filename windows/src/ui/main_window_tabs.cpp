#include "ui/main_window_internal.hpp"

#include <algorithm>
#include <cctype>
#include <chrono>
#include <string_view>
#include <thread>
#include <unordered_set>

namespace muziko {

void MainWindow::sync_scan_bar(bool scanning) {
  uint64_t now = GetTickCount64();
  if (scanning) {
    if (!scan_bar_since_ms_ && !scan_bar_delay_ms_) scan_bar_delay_ms_ = now + 2000;
    scan_bar_hide_ms_ = 0;
    if (scan_bar_since_ms_ || local_scanning_) SetTimer(hwnd_, kTimerRescan, 32, nullptr);
  } else {
    scan_bar_delay_ms_ = 0;
    if (scan_bar_since_ms_) {
      uint64_t elapsed = now - scan_bar_since_ms_;
      scan_bar_hide_ms_ = now + (elapsed < 1000 ? 1000 - elapsed : 0);
      scan_bar_since_ms_ = 0;
    } else {
      scan_bar_hide_ms_ = 0;
    }
  }
  invalidate(false);
}

void MainWindow::rescan_library() {
  if (!summary_.can_write_library()) { load_library(search_query_, local_dir_filter_); return; }
  local_scanning_ = true;
  list_.set_empty_state(tr(L"正在扫描曲库…", L"Scanning library…"), L"");
  sync_scan_bar(true);
  run_bg_task([this]() -> std::function<void()> {
    MuzikoClient cli; std::string err;
    cli.rescan(err);
    return [this]() {
      if (active_tab_ == MainTab::Library) {
        local_scanning_ = true;
        next_scan_poll_ms_ = GetTickCount64() + 800;
        sync_scan_bar(true);
        load_library(search_query_, local_dir_filter_);
      }
    };
  });
}

void MainWindow::switch_tab(MainTab tab) {
  close_popup_menu();
  bool same_tab = active_tab_ == tab;
  if (same_tab) {
    if (overlay_ != OverlayMode::None) {
      close_overlay();
      return;
    }
    if (list_.scroll_y() > 4.0f) {
      list_.smooth_scroll_to_top();
      tab_scroll_y_[static_cast<size_t>(tab)] = 0.0f;
      start_inertia_timer();
      invalidate(false);
    }
    return;
  }
  KillTimer(hwnd_, kTimerSearchDebounce);
  tab_queries_[static_cast<size_t>(active_tab_)] = search_edit_ ? get_search_edit_text() : search_query_;
  tab_scroll_y_[static_cast<size_t>(active_tab_)] = list_.scroll_y();
  search_query_ = tab_queries_[static_cast<size_t>(tab)];
  active_tab_ = tab;
  source_bar_cached_ = false;
  source_bar_hover_idx_ = -1;
  search_history_open_ = false;
  set_search_edit_text(search_query_);
  if (search_edit_) {
    SendMessageW(search_edit_, EM_SETCUEBANNER, TRUE,
                 reinterpret_cast<LPARAM>(search_placeholder_for_tab(active_tab_)));
  }
  if (tab != tab_loading_tab_ && !(tab == MainTab::Library && local_scanning_)) scan_bar_hide_ms_ = 0;
  chips_cached_ = false;
  chip_scroll_x_ = 0.0f;
  list_.set_queue_mode(false);
  cancel_queue_drag();
  overlay_ = OverlayMode::None;
  if (tab == MainTab::Mine) {
    auto csrcs = logged_in_cloud_playlist_sources();
    auto has = [&](const std::string& k) {
      if (k == "localpls") return true;
      if (k.rfind("cloud:", 0) == 0) return std::find(csrcs.begin(), csrcs.end(), k.substr(6)) != csrcs.end();
      return k == "hist" ? !user_store_.history.empty() : (k == "fav" ? !user_store_.favorites.empty() : (k == "podcast" ? !enabled_podcast_sources_.empty() && (!user_store_.podcast_subs.empty() || !user_store_.podcast_fav_episodes.empty()) : (k == "radio" && !enabled_radio_sources_.empty() && !user_store_.radio_subs.empty())));
    };
    std::string pick = has(user_store_.mine_tab) ? user_store_.mine_tab : "hist";
    if (!has(pick)) for (const char* k : {"hist", "fav", "localpls", "podcast", "radio"}) if (has(k)) { pick = k; break; }
    if (pick == "localpls") mine_sub_ = MineSubTab::LocalPlaylists;
    else if (pick.rfind("cloud:", 0) == 0) { mine_sub_ = MineSubTab::CloudPlaylists; active_cloud_source_ = pick.substr(6); }
    else mine_sub_ = pick == "fav" ? MineSubTab::Favorites : (pick == "podcast" ? MineSubTab::Podcast : (pick == "radio" ? MineSubTab::Radio : MineSubTab::History));
  }
  if (user_store_.tab != tab_key(tab)) {
    user_store_.tab = tab_key(tab);
    user_store_.save();
  }
  start_body_anim(130.0f);
  restore_or_reload_current_tab();
}

void MainWindow::restore_or_reload_current_tab() {
  set_tab_loading(tab_loading_tab_, false);
  list_.set_loading(false);
  if (active_tab_ != MainTab::Mine && (!tab_loaded(active_tab_) || (active_tab_ == MainTab::Library && (local_scanning_ || batch_dl_running_)))) {
    tab_scroll_y_[static_cast<size_t>(active_tab_)] = 0.0f;
    reload_current_tab();
    return;
  }
  ++req_gen_;
  board_loading_more_ = false;
  local_loading_more_ = false;
  list_.set_error("");
  list_.set_empty_state(tr(L"暂无曲目", L"No tracks"), L"");
  switch (active_tab_) {
    case MainTab::Discover: {
      bool has_board = std::any_of(boards_.begin(), boards_.end(), [this](const BoardInfo& b) { return active_online_source_.empty() || b.source == active_online_source_; });
      bool is_pl = std::any_of(boards_.begin(), boards_.end(), [this](const BoardInfo& b) { return b.id == active_board_id_ && b.is_playlists(); });
      if (search_query_.empty()) list_.set_empty_state(is_pl ? tr(L"暂无推荐歌单", L"No playlists available") : (has_board ? tr(L"选择榜单或输入歌名搜索", L"Pick a chart or search") : tr(L"输入歌名或歌手搜索", L"Search by song or artist")), L"");
      set_list_items(discover_tracks_);
      break;
    }
    case MainTab::Library:
      if (!summary_.is_remote() && search_query_.empty() && local_dir_filter_.empty())
        list_.set_empty_state(tr(L"暂无本地音频", L"No local audio"), tr(L"选择目录", L"Choose Folder"));
      else
        list_.set_empty_state(summary_.is_remote() ? tr(L"远程曲库暂无音频", L"No tracks in remote library") : tr(L"没有匹配的曲目", L"No matching tracks"), L"");
      set_list_items(local_tracks_);
      break;
    case MainTab::Podcast: apply_podcast_filter(); break;
    case MainTab::Radio: apply_radio_filter(); break;
    case MainTab::Mine: load_mine(); break;
  }
  list_.set_scroll_y(tab_scroll_y_[static_cast<size_t>(active_tab_)]);
  invalidate();
}

void MainWindow::reload_current_tab() {
  list_.set_error("");
  list_.set_empty_state(tr(L"暂无曲目", L"No tracks"), L"");
  invalidate();
  switch (active_tab_) {
    case MainTab::Discover: load_discover(); break;
    case MainTab::Library: load_library(search_query_, local_dir_filter_); break;
    case MainTab::Podcast: load_podcasts(); break;
    case MainTab::Radio: load_radios(); break;
    case MainTab::Mine: load_mine(); break;
  }
}

void MainWindow::refresh_current_tab() {
  if (overlay_ != OverlayMode::None) return;
  if (active_tab_ == MainTab::Library && summary_.can_write_library()) { rescan_library(); return; }
  if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::CloudPlaylists && !active_cloud_source_.empty()) {
    cloud_errors_.erase(active_cloud_source_); load_cloud_playlists(active_cloud_source_, true); return;
  }
  reload_current_tab();
}

void MainWindow::load_discover() {
  uint32_t gen = ++req_gen_;
  tab_loaded(MainTab::Discover) = false;
  set_tab_loading(MainTab::Discover, true);
  std::string q = search_query_;
  std::string src = active_online_source_;
  board_offset_ = 0;
  board_has_more_ = false;
  board_loading_more_ = false;
  sync_list_footer();
  std::string pl_bid;
  if (!q.empty()) {
    for (const auto& b : boards_) {
      if (b.id == active_board_id_ && b.is_playlists()) { pl_bid = b.id; break; }
    }
    discover_tracks_.clear();
    list_.set_error("");
    set_list_items(discover_tracks_);
    invalidate();
  } else if (discover_tracks_.empty()) {
    list_.set_error("");
    set_list_items(discover_tracks_);
    list_.set_loading(true);
    invalidate();
  }
  bool fetch_first = src.empty() || summary_.online_sources.empty() || src == summary_.online_sources.front();
  run_bg_task([this, gen, q, src, pl_bid, fetch_first]() -> std::function<void()> {
    MuzikoClient cli;
    std::string err;
    if (!q.empty()) {
      std::vector<TrackItem> tracks;
      std::vector<std::string> incomplete;
      bool has_more = false;
      if (!pl_bid.empty()) {
        cli.fetch_board_tracks(pl_bid, 30, 0, tracks, has_more, err, q);
      } else {
        cli.search_online(src, q, 30, 0, tracks, has_more, err, &incomplete);
      }
      bool is_search = pl_bid.empty();
      int max_off = is_search ? 300 : 500;
      return [this, gen, is_search, max_off, tracks = std::move(tracks), incomplete = std::move(incomplete), has_more, err]() mutable {
        if (gen != req_gen_) return;
        set_tab_loading(MainTab::Discover, false);
        list_.set_error((!err.empty() && tracks.empty()) ? err : "");
        list_.set_empty_state(is_search ? tr(L"未找到匹配结果", L"No matching results") : tr(L"没有匹配的歌单", L"No matching playlists"), L"");
        if (!err.empty() && !tracks.empty()) {
          show_toast(err, true);
        } else if (!tracks.empty() && !incomplete.empty()) {
          std::string names;
          for (size_t i = 0; i < incomplete.size(); ++i) {
            if (i > 0) names += tr_u8("、", ", ");
            names += provider_short_name(incomplete[i]);
          }
          show_toast(std::string(tr_u8("部分音源超时，已展示其余结果（", "Some sources timed out, showing partial results (")) + names + tr_u8("）", ")"), false);
        }
        board_offset_ = is_search ? 30 : static_cast<int>(tracks.size());
        board_has_more_ = has_more && !tracks.empty() && board_offset_ < max_off;
        discover_tracks_ = std::move(tracks);
        tab_loaded(MainTab::Discover) = err.empty() || !discover_tracks_.empty();
        set_list_items(discover_tracks_);
        invalidate();
      };
    }
    BoardsResult boot;
    cli.fetch_boards_with_first(fetch_first ? 30 : 0, boot, err);
    std::string bid;
    if (!src.empty()) {
      for (const auto& b : boot.boards) {
        if (b.source == src) { bid = b.id; break; }
      }
    }
    if (bid.empty() && src.empty()) {
      bid = !boot.first_board_id.empty() ? boot.first_board_id : (boot.boards.empty() ? "" : boot.boards[0].id);
    }
    if (bid.empty()) {
      boot.tracks.clear();
      boot.has_more = false;
    } else if (boot.first_board_id == bid && boot.tracks.empty() && !boot.first_error.empty()) {
      if (err.empty()) err = boot.first_error;
    } else if (boot.first_board_id != bid || boot.tracks.empty()) {
      cli.fetch_board_tracks(bid, 30, 0, boot.tracks, boot.has_more, err);
    }
    return [this, gen, bds = std::move(boot.boards), bid, has_more = boot.has_more,
            tracks = std::move(boot.tracks), err]() mutable {
      if (gen != req_gen_) return;
      set_tab_loading(MainTab::Discover, false);
      boards_ = std::move(bds);
      active_board_id_ = bid;
      board_offset_ = static_cast<int>(tracks.size());
      board_has_more_ = has_more && board_offset_ < 500;
      list_.set_error((!err.empty() && tracks.empty()) ? err : "");
      bool is_pl = std::any_of(boards_.begin(), boards_.end(), [&bid](const BoardInfo& b) { return b.id == bid && b.is_playlists(); });
      list_.set_empty_state(is_pl ? tr(L"暂无推荐歌单", L"No playlists available") : (bid.empty() ? tr(L"输入歌名或歌手搜索", L"Search by song or artist") : tr(L"选择榜单或输入歌名搜索", L"Pick a chart or search")), L"");
      if (!err.empty() && !tracks.empty()) show_toast(err, true);
      discover_tracks_ = std::move(tracks);
      tab_loaded(MainTab::Discover) = err.empty() || !discover_tracks_.empty();
      set_list_items(discover_tracks_);
      invalidate();
    };
  });
}

void MainWindow::sync_list_footer() {
  bool is_queue = (overlay_ == OverlayMode::Queue);
  if (!is_queue && active_tab_ == MainTab::Discover && board_has_more_ && !discover_tracks_.empty()) {
    list_.set_has_more(true);
    list_.set_footer(board_loading_more_ ? tr(L"加载中…", L"Loading…") : tr(L"加载更多", L"Load more"), board_loading_more_);
  } else if (!is_queue && active_tab_ == MainTab::Library && local_has_more_ && !local_tracks_.empty()) {
    int rem = (std::max)(1, local_total_ - local_offset_);
    list_.set_has_more(true);
    list_.set_footer(local_loading_more_ ? tr(L"加载中…", L"Loading…") : (tr(L"加载更多（剩余 ", L"Load more (") + std::to_wstring(rem) + tr(L" 首）", L" left)")), local_loading_more_);
  } else {
    list_.set_has_more(false);
    list_.set_footer(L"", false);
  }
}

void MainWindow::load_more_board() {
  bool is_pl = false;
  for (const auto& b : boards_) {
    if (b.id == active_board_id_ && b.is_playlists()) { is_pl = true; break; }
  }
  bool is_search = !search_query_.empty() && !is_pl;
  int max_off = is_search ? 300 : 500;
  if ((!is_search && active_board_id_.empty()) || board_loading_more_ || !board_has_more_ || board_offset_ >= max_off) return;
  board_loading_more_ = true;
  sync_list_footer();
  invalidate();
  uint32_t gen = req_gen_.load();
  std::string bid = active_board_id_;
  std::string q = search_query_;
  std::string src = active_online_source_;
  int off = board_offset_;
  run_bg_task([this, gen, is_search, max_off, bid, q, src, off]() -> std::function<void()> {
    MuzikoClient cli;
    std::vector<TrackItem> more;
    bool has_more = false;
    std::string err;
    if (is_search) cli.search_online(src, q, 30, off, more, has_more, err);
    else cli.fetch_board_tracks(bid, 30, off, more, has_more, err, q);
    return [this, gen, is_search, max_off, has_more, more = std::move(more), err = std::move(err)]() mutable {
      if (gen != req_gen_) return;
      board_loading_more_ = false;
      if (!err.empty()) { sync_list_footer(); show_toast(err, true); invalidate(); return; }
      board_offset_ += is_search ? 30 : static_cast<int>(more.size());
      auto fresh = dedup_append(discover_tracks_, more);
      bool added = !fresh.empty();
      board_has_more_ = has_more && (is_search ? added : !more.empty()) && board_offset_ < max_off;
      append_list_items(std::move(fresh));
      invalidate(is_search && added);
    };
  });
}

void MainWindow::load_library(const std::string& q, const std::string& dir) {
  set_tab_loading(MainTab::Library, false);
  list_.set_loading(false);
  local_dir_filter_ = dir;
  local_loading_more_ = false;
  sync_list_footer();
  tab_loaded(MainTab::Library) = false;
  uint32_t gen = ++req_gen_;
  run_bg_task([this, gen, q, dir]() -> std::function<void()> {
    MuzikoClient cli;
    LocalLibraryPage page;
    std::string err;
    cli.fetch_local(q, dir, 0, 200, true, page, err);
    return [this, gen, q, dir, page = std::move(page), err]() mutable {
      if (gen != req_gen_) return;
      if (!err.empty()) {
        local_scanning_ = false;
        sync_scan_bar(false);
        raw_local_tracks_.clear();
        local_tracks_.clear();
        list_.set_error(err);
        set_list_items(local_tracks_);
        invalidate();
        return;
      }
      list_.set_error("");
      if (page.has_transfer) {
        search_query_.clear();
        tab_queries_[static_cast<size_t>(MainTab::Library)].clear();
        set_search_edit_text("");
        apply_transfer_imported(page.transfer);
        if (page.transfer.kind != "sources") load_library();
        return;
      }
      local_dirs_ = std::move(page.dirs);
      local_dir_counts_ = std::move(page.dir_counts);
      local_scanning_ = page.scanning;
      if (local_scanning_) next_scan_poll_ms_ = GetTickCount64() + 800;
      sync_scan_bar(local_scanning_);
      if (local_scanning_) {
        list_.set_empty_state(tr(L"正在扫描曲库…", L"Scanning library…"), L"");
      } else if (!summary_.is_remote() && q.empty() && dir.empty()) {
        list_.set_empty_state(tr(L"暂无本地音频", L"No local audio"), tr(L"选择目录", L"Choose Folder"));
      } else {
        list_.set_empty_state(summary_.is_remote() ? tr(L"远程曲库暂无音频", L"No tracks in remote library") : tr(L"没有匹配的曲目", L"No matching tracks"), L"");
      }
      local_offset_ = static_cast<int>(page.tracks.size());
      local_total_ = page.total;
      local_has_more_ = local_offset_ < local_total_;
      raw_local_tracks_ = std::move(page.tracks);
      local_tracks_ = raw_local_tracks_;
      sort_local_items(local_tracks_, user_store_.sort);
      tab_loaded(MainTab::Library) = !local_scanning_;
      set_list_items(local_tracks_);
      invalidate();
    };
  });
}

void MainWindow::load_more_library() {
  if (local_loading_more_ || !local_has_more_) return;
  local_loading_more_ = true;
  sync_list_footer();
  invalidate();
  uint32_t gen = req_gen_.load();
  std::string q = search_query_;
  std::string dir = local_dir_filter_;
  int off = local_offset_;
  run_bg_task([this, gen, q, dir, off]() -> std::function<void()> {
    MuzikoClient cli;
    LocalLibraryPage page;
    std::string err;
    cli.fetch_local(q, dir, off, 200, false, page, err);
    return [this, gen, page = std::move(page), err = std::move(err)]() mutable {
      if (gen != req_gen_) return;
      local_loading_more_ = false;
      if (!err.empty()) { sync_list_footer(); show_toast(err, true); invalidate(); return; }
      local_offset_ += static_cast<int>(page.tracks.size());
      local_total_ = page.tracks.empty() ? local_offset_ : page.total;
      local_has_more_ = local_offset_ < local_total_ && !page.tracks.empty();
      auto fresh = dedup_append(raw_local_tracks_, page.tracks);
      sort_local_items(fresh, user_store_.sort);
      local_tracks_.insert(local_tracks_.end(), fresh.begin(), fresh.end());
      append_list_items(std::move(fresh));
      invalidate();
    };
  });
}

void MainWindow::apply_podcast_filter() {
  bool filter_cat = !summary_.feed_is_remote("podcast", user_store_.podcast_source) && search_query_.empty();
  if (filter_cat && !active_podcast_cat_.empty()) {
    bool found = std::any_of(feeds_.begin(), feeds_.end(),
                             [this](const PodcastFeed& f) { return f.category == active_podcast_cat_; });
    if (!found) active_podcast_cat_.clear();
  }
  std::vector<TrackItem> rows;
  rows.reserve(feeds_.size());
  for (const auto& f : feeds_) {
    if (filter_cat && !active_podcast_cat_.empty() && f.category != active_podcast_cat_) continue;
    rows.push_back(feed_to_row(f));
  }
  set_list_items(std::move(rows));
  invalidate();
}

void MainWindow::open_podcast_feed(const PodcastFeed& f, bool open_queue) {
  const auto* cur = player_.current_track();
  if (cur && cur->kind == "podcast" && !cur->feed_url.empty() && cur->feed_url == f.url && user_store_.queue.size() > 1 &&
      std::all_of(user_store_.queue.begin(), user_store_.queue.end(), [&](const TrackItem& it) { return it.kind == "podcast" && it.feed_url == f.url; })) {
    if (open_queue) {
      open_overlay_queue(true);
    } else {
      player_.toggle_play();
    }
    return;
  }
  load_podcast_episodes(f, open_queue);
}

void MainWindow::trigger_play_or_fallback() {
  if (player_.current_track() != nullptr) {
    player_.toggle_play();
    return;
  }
  if (overlay_ != OverlayMode::None) return;
  if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::Podcast) {
    if (!user_store_.podcast_subs.empty()) load_podcast_episodes(user_store_.podcast_subs[0], true);
    else if (!user_store_.podcast_fav_episodes.empty()) { clear_queue_context(); player_.play_list(user_store_.podcast_fav_episodes, 0); }
    else show_toast(tr_u8("暂无可播放内容", "Nothing to play"), false);
    return;
  }
  if (list_.items().empty()) { show_toast(tr_u8("暂无可播放内容", "Nothing to play"), false); return; }
  const auto& first = list_.items()[0];
  if (first.kind == "podcast_feed") {
    load_podcast_episodes({first.rid.empty() ? first.url : first.rid, first.title,
                           first.category.empty() ? tr_u8("播客", "Podcast") : first.category, first.url, first.pic, first.source},
                          false);
  } else if (first.kind == "playlist") {
    if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::LocalPlaylists) {
      for (const auto& pl : user_store_.playlists) {
        if (!pl.items.empty()) {
          TrackItem row; row.kind = "playlist"; row.source = "_local"; row.rid = pl.id; row.title = pl.name;
          open_collection_item(row, false);
          return;
        }
      }
      show_toast(tr_u8("暂无可播放内容", "Nothing to play"), false);
      return;
    }
    open_collection_item(first, false);
  } else {
    active_playlist_key_.clear(); active_queue_title_.clear(); queue_sort_mode_.clear();
    if (first.kind == "radio") player_.play_list({first}, 0);
    else player_.play_list(list_.items(), 0);
  }
}

void MainWindow::toggle_track_favorite(const TrackItem& t) {
  if (t.kind == "radio") {
    bool added = user_store_.toggle_radio_sub(t);
    show_toast(added ? tr_u8("已收藏电台", "Favorited") : tr_u8("已取消电台收藏", "Unfavorited"), false);
    if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::Radio) load_mine();
    else invalidate();
  } else {
    player_.toggle_favorite(t);
    if (active_tab_ == MainTab::Mine &&
        (mine_sub_ == MineSubTab::Favorites || (t.kind == "podcast" && mine_sub_ == MineSubTab::Podcast))) {
      load_mine();
    }
  }
}

void MainWindow::load_podcast_episodes(const PodcastFeed& feed, bool open_queue) {
  uint32_t gen = ++req_gen_;
  set_tab_loading(active_tab_, true);
  std::string fid = feed.id;
  std::string furl = feed.url;
  list_.set_loading_feed(furl);
  SetTimer(hwnd_, kTimerRescan, 16, nullptr);
  invalidate(false);
  run_bg_task([this, gen, fid, furl, open_queue]() -> std::function<void()> {
    MuzikoClient cli;
    PodcastFeed dummy;
    std::vector<TrackItem> eps;
    std::string err;
    cli.fetch_podcast_episodes(fid, furl, dummy, eps, err);
    return [this, gen, furl, open_queue, eps = std::move(eps), err]() mutable {
      if (gen != req_gen_) return;
      list_.set_loading_feed("");
      set_tab_loading(active_tab_, false);
      if (!err.empty()) { invalidate(false); show_toast(err, true); return; }
      if (eps.empty()) {
        feeds_.erase(std::remove_if(feeds_.begin(), feeds_.end(), [&](const PodcastFeed& f) { return f.url == furl; }), feeds_.end());
        show_toast(tr_u8("该播客暂无内容，已隐藏", "No episodes — hidden"), false);
        if (active_tab_ == MainTab::Podcast) apply_podcast_filter();
        return;
      }
      for (auto& ep : eps) {
        if (ep.source.empty()) ep.source = user_store_.podcast_source;
        if (ep.source == summary_.feed_region_id("podcast") && ep.country.empty()) ep.country = user_store_.podcast_country;
      }
      int start_idx = -1;
      for (const auto& h : user_store_.history) {
        for (int i = 0; i < static_cast<int>(eps.size()); ++i) {
          if (eps[static_cast<size_t>(i)].canonical_key() == h.canonical_key() && !is_episode_finished(user_store_, eps[static_cast<size_t>(i)])) {
            start_idx = i;
            break;
          }
        }
        if (start_idx >= 0) break;
      }
      if (start_idx < 0) {
        for (int i = 0; i < static_cast<int>(eps.size()); ++i) {
          if (!is_episode_finished(user_store_, eps[static_cast<size_t>(i)])) { start_idx = i; break; }
        }
      }
      clear_queue_context();
      player_.play_list(eps, start_idx >= 0 ? start_idx : 0);
      if (open_queue) {
        open_overlay_queue(true);
      }
    };
  });
}

void MainWindow::load_podcasts() {
  if (active_tab_ == MainTab::Podcast) {
    search_query_.clear();
    tab_queries_[static_cast<size_t>(MainTab::Podcast)].clear();
    set_search_edit_text("");
  }
  uint32_t gen = ++req_gen_;
  tab_loaded(MainTab::Podcast) = false;
  set_tab_loading(MainTab::Podcast, true);
  bool is_public = summary_.feed_is_remote("podcast", user_store_.podcast_source);
  std::string genre = active_podcast_genre_;
  std::string country = user_store_.podcast_country;
  std::vector<PodcastFeed> custom = user_store_.podcast_subs;
  run_bg_task([this, gen, is_public, genre, country, custom = std::move(custom)]() -> std::function<void()> {
    MuzikoClient cli;
    std::vector<PodcastBoard> bds;
    std::vector<PodcastFeed> fds;
    std::string err;
    if (is_public) {
      PodcastBoardsResult res;
      cli.fetch_podcast_boards(genre, 24, country, res, err);
      bds = std::move(res.boards);
      fds = std::move(res.feeds);
    } else {
      cli.fetch_podcasts(fds, err);
      for (const auto& cf : custom) {
        bool exists = false;
        for (const auto& f : fds) {
          if (f.id == cf.id || (!cf.url.empty() && f.url == cf.url)) { exists = true; break; }
        }
        if (!exists) fds.push_back(cf);
      }
    }
    return [this, gen, is_public, bds = std::move(bds), fds = std::move(fds), err]() mutable {
      if (gen != req_gen_) return;
      if (is_public && !bds.empty()) {
        podcast_boards_ = std::move(bds);
        if (active_podcast_genre_.empty()) active_podcast_genre_ = podcast_boards_[0].id;
      }
      set_tab_loading(MainTab::Podcast, false);
      feeds_ = std::move(fds);
      list_.set_error((!err.empty() && feeds_.empty()) ? err : "");
      if (!err.empty() && !feeds_.empty()) show_toast(err, true);
      tab_loaded(MainTab::Podcast) = err.empty() || !feeds_.empty();
      apply_podcast_filter();
    };
  });
}

void MainWindow::rebuild_radio_categories() {
  radio_categories_.clear();
  std::unordered_set<std::string_view> seen;
  for (const auto& s : radio_all_stations_) {
    if (!s.category.empty() && seen.insert(s.category).second) radio_categories_.push_back(s.category);
  }
  if (!active_radio_cat_.empty() &&
      std::find(radio_categories_.begin(), radio_categories_.end(), active_radio_cat_) == radio_categories_.end()) {
    active_radio_cat_.clear();
  }
}

void MainWindow::apply_radio_filter() {
  if (summary_.feed_is_remote("radio", user_store_.radio_source) || active_radio_cat_.empty()) {
    set_list_items(radio_all_stations_);
  } else {
    std::vector<TrackItem> filtered;
    for (const auto& s : radio_all_stations_) {
      if (s.category == active_radio_cat_) filtered.push_back(s);
    }
    set_list_items(std::move(filtered));
  }
  invalidate();
}

void MainWindow::load_radios() {
  if (active_tab_ == MainTab::Radio) {
    search_query_.clear();
    tab_queries_[static_cast<size_t>(MainTab::Radio)].clear();
    set_search_edit_text("");
  }
  uint32_t gen = ++req_gen_;
  tab_loaded(MainTab::Radio) = false;
  set_tab_loading(MainTab::Radio, true);
  std::string src = user_store_.radio_source;
  bool is_remote = summary_.feed_is_remote("radio", src);
  std::string radio_region_id = summary_.feed_region_id("radio");
  bool is_region = !radio_region_id.empty() && src == radio_region_id;
  std::string board = active_radio_board_;
  std::string country = is_region ? user_store_.radio_country : src;
  std::vector<TrackItem> subs = user_store_.radio_subs;
  run_bg_task([this, gen, src, is_remote, is_region, board, country, subs = std::move(subs)]() -> std::function<void()> {
    MuzikoClient cli;
    std::string err;
    if (is_remote) {
      RadioBoardsResult res;
      cli.fetch_radio_boards(board, 0, country, res, err);
      for (auto& st : res.stations) {
        if (st.source.empty()) st.source = src;
        if (is_region && st.country.empty()) st.country = country;
      }
      return [this, gen, is_region, res = std::move(res), err]() mutable {
        if (gen != req_gen_) return;
        set_tab_loading(MainTab::Radio, false);
        if (!res.boards.empty()) {
          radio_boards_ = std::move(res.boards);
          if (active_radio_board_.empty()) {
            active_radio_board_ = radio_boards_[0].id;
          }
        }
        if (is_region && !res.countries.empty()) radio_countries_ = std::move(res.countries);
        radio_all_stations_ = std::move(res.stations);
        list_.set_error((!err.empty() && radio_all_stations_.empty()) ? err : "");
        if (!err.empty() && !radio_all_stations_.empty()) show_toast(err, true);
        tab_loaded(MainTab::Radio) = err.empty() || !radio_all_stations_.empty();
        apply_radio_filter();
      };
    }
    std::vector<TrackItem> items;
    cli.fetch_radios(items, err);
    for (auto& it : items) if (it.source.empty()) it.source = src;
    for (const auto& s : subs) {
      bool exists = false;
      for (const auto& cur : items) {
        if (cur.canonical_key() == s.canonical_key() || (!s.url.empty() && cur.url == s.url)) {
          exists = true;
          break;
        }
      }
      if (!exists) items.push_back(s);
    }
    return [this, gen, items = std::move(items), err]() mutable {
      if (gen != req_gen_) return;
      set_tab_loading(MainTab::Radio, false);
      radio_all_stations_ = std::move(items);
      rebuild_radio_categories();
      list_.set_error((!err.empty() && radio_all_stations_.empty()) ? err : "");
      if (!err.empty() && !radio_all_stations_.empty()) show_toast(err, true);
      tab_loaded(MainTab::Radio) = err.empty() || !radio_all_stations_.empty();
      apply_radio_filter();
    };
  });
}

std::vector<std::string> MainWindow::logged_in_cloud_playlist_sources() const {
  std::vector<std::string> out;
  if (summary_.read_only) return out;
  for (const auto& m : summary_.source_meta) {
    if (!m.has_user_playlists) continue;
    if (std::any_of(vips_.begin(), vips_.end(), [&](const VIPStatus& v) { return v.platform == m.id && v.logged_in && v.token_state != "invalid"; })) out.push_back(m.id);
  }
  return out;
}

std::vector<std::string> MainWindow::exportable_playlist_sources() const {
  std::vector<std::string> out;
  if (summary_.read_only) return out;
  for (const auto& m : summary_.source_meta) {
    if (!m.can_export_playlist) continue;
    if (std::any_of(vips_.begin(), vips_.end(), [&](const VIPStatus& v) { return v.platform == m.id && v.logged_in && v.token_state != "invalid"; })) out.push_back(m.id);
  }
  return out;
}

void MainWindow::load_cloud_playlists(const std::string& src, bool refresh) {
  if (src.empty() || summary_.read_only || cloud_loading_.count(src)) return;
  cloud_loading_.insert(src);
  cloud_errors_.erase(src);
  if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::CloudPlaylists && active_cloud_source_ == src) {
    list_.set_loading(cloud_playlists_.find(src) == cloud_playlists_.end() || cloud_playlists_[src].empty());
    invalidate(false);
  }
  run_bg_task([this, src, refresh]() -> std::function<void()> {
    MuzikoClient cli; std::vector<TrackItem> list; bool has_more = false; std::string err;
    bool ok = cli.fetch_online_playlists(src, "", true, 50, 0, list, has_more, err, refresh);
    return [this, src, ok, err = std::move(err), list = std::move(list)]() mutable {
      cloud_loading_.erase(src);
      if (!ok) {
        std::string msg = err.empty() ? tr_u8("加载云端歌单失败", "Failed to load cloud playlists") : err;
        cloud_errors_[src] = msg;
        auto it = cloud_playlists_.find(src);
        if (it != cloud_playlists_.end() && !it->second.empty()) show_toast(msg, true);
      } else {
        cloud_errors_.erase(src);
        cloud_playlists_[src] = std::move(list);
      }
      if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::CloudPlaylists && active_cloud_source_ == src) load_mine();
    };
  });
}

void MainWindow::open_collection_item(const TrackItem& item, bool open_queue) {
  std::string pl_key = item.source + ":" + item.rid;
  if (pl_key != ":" && active_playlist_key_ == pl_key && !user_store_.queue.empty()) {
    if (open_queue) open_overlay_queue(true);
    else player_.toggle_play();
    return;
  }
  if (item.source == "_local") {
    for (const auto& pl : user_store_.playlists) {
      if (pl.id == item.rid) {
        if (pl.items.empty()) { show_toast(tr_u8("歌单还是空的", "Playlist is empty"), false); return; }
        auto items = pl.items;
        sort_tracks_range(items.begin(), items.end(), user_store_.sort);
        clear_queue_context();
        player_.play_list(items, 0);
        active_playlist_key_ = pl_key;
        active_queue_title_ = pl.name;
        active_queue_playlist_id_ = pl.id;
        invalidate(false);
        if (open_queue) open_overlay_queue(true);
        return;
      }
    }
    return;
  }
  uint32_t gen = ++req_gen_;
  list_.set_loading_feed(pl_key);
  SetTimer(hwnd_, kTimerRescan, 16, nullptr);
  invalidate(false);
  std::string src = item.source, id = item.rid, fallback_title = item.title, sort = user_store_.sort;
  run_bg_task([this, gen, src, id, pl_key, fallback_title, open_queue, sort]() -> std::function<void()> {
    MuzikoClient cli; TrackItem pl; std::vector<TrackItem> tracks; std::string err;
    bool ok = cli.fetch_online_playlist_detail(src, id, "", 500, 0, pl, tracks, err);
    std::string q_title = !fallback_title.empty() ? fallback_title : pl.title;
    return [this, gen, ok, pl_key, q_title, tracks = std::move(tracks), err, open_queue, sort]() mutable {
      if (gen != req_gen_) return;
      list_.set_loading_feed("");
      if (!ok || tracks.empty()) { invalidate(false); show_toast(err.empty() ? tr_u8("该歌单暂无曲目", "Playlist is empty") : err, !err.empty()); return; }
      sort_tracks_range(tracks.begin(), tracks.end(), sort);
      clear_queue_context();
      player_.play_list(tracks, 0);
      active_playlist_key_ = pl_key;
      active_queue_title_ = q_title;
      invalidate(false);
      if (open_queue) open_overlay_queue(true);
    };
  });
}

bool MainWindow::is_podcast_dir(const std::string& dir) {
  size_t s = dir.find_first_not_of("/ ");
  if (s == std::string::npos) return false;
  size_t e = dir.find('/', s);
  std::string seg = dir.substr(s, e == std::string::npos ? e : e - s);
  for (char& c : seg) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  return seg == "播客" || seg == "podcasts";
}

void MainWindow::export_playlist_async(const std::string& target_source, const std::string& name,
                                       const std::vector<TrackItem>& tracks, const std::string& dir,
                                       const std::string& from_source, const std::string& from_id) {
  if (exporting_) return;
  exporting_ = true;
  std::string sl = provider_short_name(target_source);
  show_toast(std::string(tr_u8("正在推至", "Pushing to ")) + sl + "…", false, true);
  auto done = std::make_shared<std::atomic<bool>>(false);
  run_bg_task([this, g = gate_, target_source, done]() -> std::function<void()> {
    std::string last;
    MuzikoClient cli;
    while (!done->load() && g->alive.load()) {
      std::this_thread::sleep_for(std::chrono::milliseconds(800));
      if (done->load() || !g->alive.load()) break;
      std::string prog = cli.fetch_export_progress(target_source);
      if (!prog.empty() && prog != last) {
        last = prog;
        if (HWND target = g->hwnd.load()) {
          auto* tp = new UiTaskPayload{[this, done, prog = std::move(prog)]() {
            if (!done->load()) show_toast(prog, false, true);
          }};
          if (!PostMessageW(target, WM_APP_TASK_DONE, 0, reinterpret_cast<LPARAM>(tp))) delete tp;
        }
      }
    }
    return {};
  });
  run_bg_task([this, target_source, sl, name, tracks, dir, from_source, from_id, done]() -> std::function<void()> {
    MuzikoClient cli; std::string msg, err;
    bool ok = cli.export_playlist(target_source, name, tracks, msg, err, dir, from_source, from_id);
    done->store(true);
    return [this, ok, target_source, sl, msg = std::move(msg), err]() {
      exporting_ = false;
      if (ok) cloud_playlists_.erase(target_source);
      show_toast(ok ? (msg.empty() ? (std::string(tr_u8("已推至", "Pushed to ")) + sl) : msg) : (err.empty() ? tr_u8("推送失败", "Push failed") : err), !ok, true);
    };
  });
}

void MainWindow::load_mine() {
  bool has_pod = !user_store_.podcast_subs.empty() || !user_store_.podcast_fav_episodes.empty();
  auto csrcs = logged_in_cloud_playlist_sources();
  bool summary_ok = !summary_.sources.empty() && summary_.remote_error.empty();
  if ((mine_sub_ == MineSubTab::CloudPlaylists && vips_loaded_ && std::find(csrcs.begin(), csrcs.end(), active_cloud_source_) == csrcs.end()) ||
      (mine_sub_ == MineSubTab::Podcast && ((summary_ok && enabled_podcast_sources_.empty()) || !has_pod)) ||
      (mine_sub_ == MineSubTab::Radio && ((summary_ok && enabled_radio_sources_.empty()) || user_store_.radio_subs.empty()))) {
    mine_sub_ = MineSubTab::History;
    user_store_.mine_tab = "hist";
  }
  std::vector<TrackItem> rows;
  if (mine_sub_ == MineSubTab::LocalPlaylists) {
    for (const auto& pl : user_store_.playlists) {
      TrackItem row; row.kind = "playlist"; row.source = "_local"; row.rid = pl.id;
      row.title = pl.name;
      row.artist = pl.items.empty() ? tr_u8("空歌单", "Empty") : (std::to_string(pl.items.size()) + tr_u8(" 首", " tracks"));
      for (const auto& it : pl.items) if (!it.pic.empty()) { row.pic = it.pic; break; }
      rows.push_back(std::move(row));
    }
  } else if (mine_sub_ == MineSubTab::CloudPlaylists) {
    auto cit = cloud_playlists_.find(active_cloud_source_);
    if (cit != cloud_playlists_.end()) rows = cit->second;
    else if (vips_loaded_ && !active_cloud_source_.empty() && cloud_errors_.find(active_cloud_source_) == cloud_errors_.end()) load_cloud_playlists(active_cloud_source_);
  } else if (mine_sub_ == MineSubTab::History) rows = user_store_.history;
  else if (mine_sub_ == MineSubTab::Radio) rows = user_store_.radio_subs;
  else if (mine_sub_ == MineSubTab::Podcast) {
    rows.reserve(user_store_.podcast_subs.size() + user_store_.podcast_fav_episodes.size());
    for (const auto& f : user_store_.podcast_subs) rows.push_back(feed_to_row(f));
    for (const auto& ep : user_store_.podcast_fav_episodes) rows.push_back(ep);
  } else rows = user_store_.favorites;
  if (!search_query_.empty()) {
    auto low = [](std::string s) { for (char& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c))); return s; };
    std::string kw = low(search_query_);
    std::vector<TrackItem> filtered;
    for (auto& it : rows) {
      if (low(it.title).find(kw) != std::string::npos || low(it.artist).find(kw) != std::string::npos || low(it.album).find(kw) != std::string::npos) filtered.push_back(std::move(it));
    }
    rows = std::move(filtered);
    list_.set_empty_state((mine_sub_ == MineSubTab::LocalPlaylists || mine_sub_ == MineSubTab::CloudPlaylists) ? tr(L"没有匹配的歌单", L"No matching playlists") : tr(L"没有匹配的曲目", L"No matching tracks"), L"");
  } else if (mine_sub_ == MineSubTab::LocalPlaylists) {
    list_.set_loading(false);
    list_.set_empty_state(tr(L"暂无自建歌单", L"No playlists yet"), L"");
  } else if (mine_sub_ == MineSubTab::CloudPlaylists) {
    bool is_cl_loading = !vips_loaded_ || (!active_cloud_source_.empty() && cloud_loading_.count(active_cloud_source_) > 0);
    list_.set_loading(is_cl_loading && rows.empty());
    if (is_cl_loading) {
      list_.set_empty_state(tr(L"正在加载云端歌单…", L"Loading cloud playlists…"), L"");
    } else {
      list_.set_empty_state(tr(L"暂无云端歌单", L"No cloud playlists"),
                            active_cloud_source_.empty() ? L"" : tr(L"重新加载", L"Reload"));
    }
  } else {
    list_.set_loading(false);
    list_.set_empty_state(tr(L"暂无曲目", L"No tracks"), L"");
  }
  if (mine_sub_ == MineSubTab::CloudPlaylists && rows.empty() && search_query_.empty()) {
    auto eit = cloud_errors_.find(active_cloud_source_);
    list_.set_error((eit != cloud_errors_.end() && !eit->second.empty()) ? eit->second : "");
  } else {
    list_.set_error("");
  }
  if (!user_store_.sort.empty()) {
    if (mine_sub_ == MineSubTab::Podcast) {
      auto mid = std::find_if(rows.begin(), rows.end(), [](const TrackItem& t) { return t.kind != "podcast_feed"; });
      sort_tracks_range(rows.begin(), mid, user_store_.sort);
      sort_tracks_range(mid, rows.end(), user_store_.sort);
    } else {
      sort_tracks_range(rows.begin(), rows.end(), user_store_.sort);
    }
  }
  set_list_items(std::move(rows));
  invalidate();
}

void MainWindow::show_mine_sub(MineSubTab sub) {
  bool changed = (mine_sub_ != sub) || (sub == MineSubTab::CloudPlaylists);
  mine_sub_ = sub;
  std::string key = "fav";
  if (sub == MineSubTab::Podcast) key = "podcast";
  else if (sub == MineSubTab::Radio) key = "radio";
  else if (sub == MineSubTab::History) key = "hist";
  else if (sub == MineSubTab::LocalPlaylists) key = "localpls";
  else if (sub == MineSubTab::CloudPlaylists) {
    if (active_cloud_source_.empty()) {
      auto csrcs = logged_in_cloud_playlist_sources();
      if (!csrcs.empty()) active_cloud_source_ = csrcs.front();
    }
    key = active_cloud_source_.empty() ? "fav" : ("cloud:" + active_cloud_source_);
  }
  if (user_store_.mine_tab != key) {
    user_store_.mine_tab = key;
    user_store_.save();
  }
  if (changed) start_body_anim(130.0f);
  load_mine();
}

}  // namespace muziko
