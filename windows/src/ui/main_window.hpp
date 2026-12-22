#pragma once

#include "audio/player.hpp"
#include "core/muziko_client.hpp"
#include "gfx/d2d_context.hpp"
#include "gfx/image_cache.hpp"
#include "store/config_store.hpp"
#include "store/user_store.hpp"
#include "ui/dock_bar.hpp"
#include "ui/theme.hpp"
#include "ui/virtual_list.hpp"

#include <windows.h>
#include <shellapi.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <unordered_set>
#include <vector>

namespace muziko {

inline constexpr UINT WM_APP_TASK_DONE = WM_APP + 106;
inline constexpr UINT WM_APP_TRAY_ICON = WM_APP + 107;
inline constexpr UINT WM_APP_ACTIVATE_EXISTING = WM_APP + 108;
inline constexpr UINT WM_APP_INIT_PLAYER = WM_APP + 110;
inline constexpr ULONG_PTR kCopyDataSchemeUrl = 0x4D5A4B31;

class MainWindow {
 public:
  MainWindow();
  ~MainWindow();

  bool create(HINSTANCE hinst, int ncmdshow);
  void handle_scheme_url(const std::wstring& uri, bool probe = false);
  int run_loop();

 private:
  enum class OverlayMode { None, Lyrics, Queue };
  enum class MineSubTab { Favorites, LocalPlaylists, CloudPlaylists, Podcast, Radio, History };
  enum class DockDragMode { None, Seek, Volume, NpVolume };
  enum class NpActionKind { Fav, Playlist, Download, Delete, Info, Mode, Speed, Sleep };
  struct NpActionBtn {
    NpActionKind kind;
    D2D1_RECT_F rc{};
    bool disabled = false;
  };
  struct ChipItem {
    std::wstring label;
    bool selected = false;
    std::function<void(float)> on_click;
  };
  struct SourceBarItem {
    std::wstring label;
    bool active = false;
    bool has_dropdown = false;
    bool multi = false;
    D2D1_RECT_F rc{};
    std::function<void()> on_activate;
    std::function<void(D2D1_RECT_F)> on_dropdown;
  };
  struct SourceBarState {
    bool is_standalone_drop = false;
    D2D1_RECT_F bar_rc{};
    std::vector<SourceBarItem> items;
    float right_edge = 18.0f;
  };
  struct PopupMenuItem {
    bool is_separator = false;
    bool disabled = false;
    bool checked = false;
    bool is_danger = false;
    std::wstring label;
    std::wstring badge;
    std::function<void()> on_click;
    IconKind icon = IconKind::Count;
  };
  struct PopupMenuState {
    bool open = false;
    D2D1_RECT_F rect{};
    std::vector<PopupMenuItem> items;
    int hover_idx = -1;
    float scroll_y = 0.0f;
    float max_scroll = 0.0f;
  };

  /// 后台任务生命周期门控：关窗时置 alive=false 并收束活跃 worker，
  /// 避免任何异步线程向已释放的 MainWindow 投递或执行回调。
  struct TaskGate {
    std::atomic<bool> alive{true};
    std::atomic<HWND> hwnd{nullptr};
    std::atomic<int> active_workers{0};
    std::mutex mu;
    std::condition_variable cv;
  };

  static LRESULT CALLBACK wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp);
  static LRESULT CALLBACK search_edit_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp);
  LRESULT handle_msg(UINT msg, WPARAM wp, LPARAM lp);

  void on_create();
  void on_destroy();
  void on_paint();
  void on_resize(UINT w_px, UINT h_px);
  void save_window_placement();
  void restore_and_activate() {
    if (!IsWindowVisible(hwnd_)) ShowWindow(hwnd_, SW_SHOW);
    if (IsIconic(hwnd_)) ShowWindow(hwnd_, SW_RESTORE);
    SetForegroundWindow(hwnd_);
    SetFocus(hwnd_);
  }
  void on_dpi_changed(UINT new_dpi, const RECT* suggested);
  void on_lbutton_down(float dip_x, float dip_y);
  void on_lbutton_up();
  void on_rbutton_up(float dip_x, float dip_y, bool align_right = false);
  void on_mouse_move(float dip_x, float dip_y);
  void on_mouse_wheel(short delta);
  void on_command(WORD id);
  void copy_to_clipboard(const std::string& utf8);
  void show_track_info(const TrackItem& t);
  void open_add_to_playlist_menu(const TrackItem& t, POINT screen_pt);

  void open_overlay_lyrics(bool prefer_lyrics_in_cover = false);
  void open_overlay_queue(bool scroll_to_current = true);
  void close_overlay(bool instant = false);
  void finish_close_overlay();
  bool np_is_three_col() const { return d2d_.dip_width() >= 1000.0f; }
  bool np_queue_visible() const { return overlay_ != OverlayMode::None && (np_is_three_col() || overlay_ == OverlayMode::Queue); }
  bool np_cover_visible() const { return overlay_ != OverlayMode::None && (d2d_.dip_width() >= 720.0f || overlay_ == OverlayMode::Lyrics); }
  D2D1_RECT_F np_queue_card_rect(float w, float dock_top) const;
  void apply_window_icons(UINT dpi);
  void apply_titlebar_theme();
  void rebuild_queue_list(bool reset_scroll = false);
  void locate_current_in_queue();
  void toggle_queue_locate_or_top();
  std::optional<PodcastFeed> queue_podcast_feed() const;
  bool queue_has_podcast_filter() const;
  int queue_real_index(int displayed_idx) const;
  void remove_queue_item_at(int real_idx);
  void clear_queue_context();
  void cancel_queue_drag();

  void layout();
  void invalidate(bool dirty_chips = true);
  void show_toast(const std::string& msg, bool is_error = false, bool persist = false);
  void reload_after_store_reset();
  bool handle_clear_data(HWND host);
  void apply_transfer_imported(const TransferImportResult& res);
  void drain_app_messages();
  bool ensure_paint_resources();
  const std::vector<ChipItem>& get_chips();
  std::vector<ChipItem> build_chips();
  const SourceBarState& get_source_bar();
  SourceBarState build_source_bar(float win_w);
  D2D1_RECT_F search_bar_rect() const;
  void apply_online_source(const std::string& src);
  void ensure_chip_visible(int idx, bool animate = true);
  int compute_lyric_start(const D2D1_RECT_F& area, const std::vector<LyricLine>& lrc,
                          int* max_start_out = nullptr, int* visible_rows_out = nullptr);

  void bootstrap_health(const std::string& focus = "");
  void apply_loaded_summary(ServiceSummary sum, std::optional<std::vector<VIPStatus>> vips,
                            const std::string& focus = "", bool preserve_connection = false);
  void clear_remote_caches();
  void start_body_anim(float dur_ms, float slide_px = 0.0f, bool closing = false);
  void switch_tab(MainTab tab);
  void sync_scan_bar(bool scanning);
  void rescan_library();
  void restore_or_reload_current_tab();
  void reload_current_tab();
  void refresh_current_tab();
  void load_discover();
  void sync_list_footer();
  void set_list_items(std::vector<TrackItem> items, bool reset_scroll = true) {
    list_.set_items(std::move(items), reset_scroll);
    sync_list_footer();
  }
  void append_list_items(std::vector<TrackItem> items) {
    if (!items.empty()) list_.append_items(std::move(items));
    sync_list_footer();
  }
  void load_more_board();
  void load_library(const std::string& q = "", const std::string& dir = "");
  void load_more_library();
  void load_podcasts();
  void load_podcast_episodes(const PodcastFeed& feed, bool open_queue = true);
  void open_podcast_feed(const PodcastFeed& feed, bool open_queue = true);
  void toggle_track_favorite(const TrackItem& t);
  void trigger_play_or_fallback();
  void apply_podcast_filter();
  void load_radios();
  void rebuild_radio_categories();
  void apply_radio_filter();
  void load_mine();
  void show_mine_sub(MineSubTab sub);
  std::vector<std::string> logged_in_cloud_playlist_sources() const;
  std::vector<std::string> exportable_playlist_sources() const;
  void load_cloud_playlists(const std::string& src, bool refresh = false);
  void open_collection_item(const TrackItem& item, bool open_queue);
  void export_playlist_async(const std::string& target_source, const std::string& name,
                             const std::vector<TrackItem>& tracks, const std::string& dir,
                             const std::string& from_source = "", const std::string& from_id = "");
  void open_header_menu(POINT pt);
  void open_sources_dialog(HWND host, bool initial_edit);
  void open_popup_menu(POINT screen_pt, bool align_right, std::vector<PopupMenuItem> items);
  void close_popup_menu();
  bool popup_menu_lbutton_down(float dip_x, float dip_y);
  bool popup_menu_mouse_move(float dip_x, float dip_y);
  bool popup_menu_wheel(short delta);
  void paint_popup_menu(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* brush);
  static bool is_podcast_dir(const std::string& dir);

  void create_search_edit();
  void sync_search_edit_font();
  void sync_search_edit_theme();
  bool popup_overlaps_search() const;
  void sync_search_edit_layout();
  void set_search_edit_text(const std::string& utf8);
  std::string read_search_edit_text() const;
  std::string get_search_edit_text() const;
  void start_inertia_timer();
  void stop_inertia_timer();
  void sync_scrollbar_timer();
  void focus_search_bar();
  void clear_inline_search();
  void submit_inline_search(const std::string& raw_input);
  void on_search_edit_changed();
  const std::vector<std::string>& current_search_history() const;
  D2D1_RECT_F search_history_popup_rect() const;
  void on_drop_files(HDROP hdrop);
  void open_music_folder_picker();
  void open_podcast_country_menu(POINT screen_pt, const std::string& source_id = "");
  void open_podcast_board_menu(POINT screen_pt);
  void open_radio_country_menu(POINT screen_pt, const std::string& source_id = "");
  void confirm_delete_local_track(const TrackItem& t);
  void play_list_row(int idx);
  void start_batch_download(std::vector<TrackItem> tracks, const std::string& dir = "");

  void setup_tray();
  void remove_tray();
  void show_tray_menu();

  bool has_visible_update() const;
  void check_for_updates(bool manual, bool force = false);
  void open_update_dialog(const UpdateInfo& info);

  /// 启动受 TaskGate 保护的后台任务；ui_fn 仅在窗口仍存活时于 UI 线程执行。
  void run_bg_task(std::function<std::function<void()>()> work);

  HWND hwnd_ = nullptr;
  std::shared_ptr<TaskGate> gate_;
  D2DContext d2d_;
  Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> brush_;
  Microsoft::WRL::ComPtr<ID2D1BitmapBrush> np_bmp_brush_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> title_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> btn_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> lrc_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> lrc_active_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> lrc_empty_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> search_hist_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> search_bar_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> np_title_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> np_sub_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> np_tag_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> menu_fmt_;
  uint32_t paint_res_gen_ = 0;
  ImageCache img_cache_;
  AppConfig config_;
  UserStore user_store_;
  PlaybackController player_;
  ThemePalette theme_;

  DockBar dock_;
  VirtualList list_;
  MainTab active_tab_ = MainTab::Discover;
  MineSubTab mine_sub_ = MineSubTab::Favorites;
  OverlayMode overlay_ = OverlayMode::None;
  bool overlay_anim_active_ = false;
  bool overlay_closing_ = false;
  float overlay_anim_ = 1.0f;
  float overlay_anim_dur_ = 210.0f;
  float overlay_anim_slide_ = 0.0f;
  uint64_t overlay_anim_start_ms_ = 0;
  bool lyrics_in_cover_ = false;
  int lyric_scroll_offset_ = 0;
  int lyric_hover_idx_ = -1;
  D2D1_RECT_F lyric_area_rc_{};
  uint64_t lyric_manual_until_ms_ = 0;
  std::string last_lyric_track_key_;

  // 内联搜索栏状态与原生 Win32 EDIT 子控件
  HWND search_edit_ = nullptr;
  WNDPROC search_edit_orig_proc_ = nullptr;
  HFONT search_edit_font_ = nullptr;
  HBRUSH search_edit_brush_ = nullptr;
  uint32_t inertia_timer_ms_ = 0;
  std::string search_edit_text_;
  bool search_focused_ = false;
  bool search_syncing_text_ = false;
  bool search_ime_composing_ = false;
  bool search_history_open_ = false;
  bool search_clear_hover_ = false;
  bool search_submit_hover_ = false;
  DockHitAction dock_hover_action_ = DockHitAction::None;
  int search_hist_hover_idx_ = -1;
  bool search_hist_hover_del_ = false;
  bool search_hist_hover_clear_ = false;
  RECT last_search_edit_px_{};
  bool last_search_edit_visible_ = false;
  OverlayMode last_layout_overlay_ = OverlayMode::None;
  bool last_layout_has_chips_ = false;
  bool last_layout_queue_filter_ = false;
  DockDragMode dock_drag_ = DockDragMode::None;

  // 覆盖层顶栏、沉浸播放页与队列交互状态
  D2D1_RECT_F brand_rc_{};
  bool brand_hover_ = false;
  D2D1_RECT_F ov_seg_cover_rc_{};
  D2D1_RECT_F ov_seg_playing_rc_{};
  D2D1_RECT_F ov_seg_queue_rc_{};
  D2D1_RECT_F ov_menu_rc_{};
  int ov_top_hover_ = 0;  // 0=none, 1=cover, 2=lyrics, 3=queue, 4=menu
  PopupMenuState popup_menu_;
  D2D1_RECT_F np_stage_rc_{};
  std::vector<NpActionBtn> np_actions_;
  D2D1_RECT_F np_vol_mute_rc_{};
  D2D1_RECT_F np_vol_slider_rc_{};
  int np_hover_btn_ = 0;  // 0=none, 8=mute, 9=vol, 100+i=np_actions_[i]
  int last_sleep_rem_secs_ = -1;

  // 队列筛选与拖拽排序状态
  bool queue_unplayed_only_ = false;
  std::vector<int> queue_row_map_;
  D2D1_RECT_F q_filter_all_rc_{};
  D2D1_RECT_F q_filter_unplayed_rc_{};
  int q_filter_hover_ = 0;  // 0=none, 1=all, 2=unplayed
  bool queue_drag_pending_ = false;
  bool queue_drag_active_ = false;
  int queue_drag_from_ = -1;
  int queue_drag_target_ = -1;
  float queue_drag_start_y_ = 0.0f;
  ListHitAction queue_drag_hit_action_ = ListHitAction::None;

  // 顶部工具栏与芯片筛选状态
  std::string search_query_;
  std::string active_online_source_;
  std::string local_dir_filter_;
  std::vector<BoardInfo> boards_;
  std::string active_board_id_;
  std::vector<TrackItem> discover_tracks_;
  std::vector<TrackItem> raw_local_tracks_;
  std::vector<TrackItem> local_tracks_;
  bool tab_loaded_[5] = {};
  std::string tab_queries_[5];
  float tab_scroll_y_[5] = {};
  bool& tab_loaded(MainTab tab) { return tab_loaded_[static_cast<size_t>(tab)]; }
  std::vector<VIPStatus> vips_;
  bool vips_loaded_ = false;
  std::vector<PodcastFeed> feeds_;
  std::vector<PodcastBoard> podcast_boards_;
  std::string active_podcast_genre_;
  std::string active_podcast_cat_;
  std::vector<RadioBoard> radio_boards_;
  std::string active_radio_board_;
  std::vector<CountryOption> radio_countries_;
  std::vector<TrackItem> radio_all_stations_;
  std::vector<std::string> radio_categories_;
  std::string active_radio_cat_;
  std::vector<std::string> local_dirs_;
  std::map<std::string, int> local_dir_counts_;
  std::string active_playlist_key_;
  std::string active_queue_title_;
  std::string active_queue_playlist_id_;
  std::string queue_sort_mode_;
  std::string active_cloud_source_;
  std::map<std::string, std::vector<TrackItem>> cloud_playlists_;
  std::map<std::string, std::string> cloud_errors_;
  std::unordered_set<std::string> cloud_loading_;
  std::vector<std::string> enabled_podcast_sources_;
  std::vector<std::string> enabled_radio_sources_;
  std::vector<ChipItem> cached_chips_;
  bool chips_cached_ = false;
  SourceBarState source_bar_;
  bool source_bar_cached_ = false;
  float source_bar_cache_w_ = 0.0f;
  int source_bar_hover_idx_ = -1;
  float chip_scroll_x_ = 0.0f;
  float chip_max_scroll_ = 0.0f;
  float chip_scroll_target_x_ = 0.0f;
  bool chip_scroll_anim_ = false;
  int chip_bar_hover_ = 0;  // 0=none, 1=bar, 2=left_arrow, 3=right_arrow
  bool is_chip_skeleton_active() const {
    if (overlay_ != OverlayMode::None || !search_query_.empty()) return false;
    bool busy = (tab_loading_since_ms_ > 0 && active_tab_ == tab_loading_tab_);
    if (!busy) return false;
    if (active_tab_ == MainTab::Discover) return boards_.empty();
    if (active_tab_ == MainTab::Podcast) return summary_.feed_is_remote("podcast", user_store_.podcast_source) && podcast_boards_.empty();
    if (active_tab_ == MainTab::Radio) return summary_.feed_is_remote("radio", user_store_.radio_source) && radio_boards_.empty();
    return false;
  }
  MainTab last_active_chip_tab_ = MainTab::Discover;
  int last_active_chip_idx_ = -1;
  std::wstring last_active_chip_label_;
  bool track_info_loading_ = false;
  float last_mouse_x_ = 0.0f;
  float last_mouse_y_ = 0.0f;

  // 分页与扫描状态
  int local_offset_ = 0;
  int local_total_ = 0;
  bool local_has_more_ = false;
  bool local_loading_more_ = false;
  bool local_scanning_ = false;
  uint64_t scan_bar_delay_ms_ = 0;
  uint64_t scan_bar_since_ms_ = 0;
  uint64_t scan_bar_hide_ms_ = 0;
  uint64_t next_scan_poll_ms_ = 0;
  MainTab tab_loading_tab_ = MainTab::Mine;
  uint64_t tab_loading_since_ms_ = 0;
  D2D1_RECT_F slow_cancel_rc_{};
  struct GradientBrushCache {
    Microsoft::WRL::ComPtr<ID2D1LinearGradientBrush> brush;
    D2D1_COLOR_F c0{}, c1{};
    bool valid = false;
    void reset() { brush.Reset(); valid = false; }
  };
  GradientBrushCache sweep_brush_, chip_fade_l_, chip_fade_r_, lrc_fade_;
  void reset_gradient_brushes() { sweep_brush_.reset(); chip_fade_l_.reset(); chip_fade_r_.reset(); lrc_fade_.reset(); }
  std::string cached_tag_key_;
  float cached_tag_dpi_ = 0.0f;
  std::vector<std::pair<std::wstring, float>> cached_tags_;
  float cached_brand_w_ = 0.0f;
  float cached_brand_dpi_ = 0.0f;
  bool cached_brand_zh_ = false;
  bool tab_bar_active(uint64_t now) const { return (active_tab_ == MainTab::Library && local_scanning_) || (tab_loading_since_ms_ > 0 && active_tab_ == tab_loading_tab_) || now < scan_bar_hide_ms_; }
  void set_tab_loading(MainTab tab, bool on) {
    if (on) { tab_loading_tab_ = tab; tab_loading_since_ms_ = GetTickCount64(); sync_scan_bar(true); }
    else if (tab == tab_loading_tab_) { tab_loading_since_ms_ = 0; sync_scan_bar(false); }
    list_.set_loading(tab_loading_since_ms_ > 0 && active_tab_ == tab_loading_tab_);
  }
  int board_offset_ = 0;
  bool board_has_more_ = false;
  bool board_loading_more_ = false;

  std::atomic<uint32_t> req_gen_{0};
  uint32_t boot_gen_ = 0;
  ServiceSummary summary_;
  bool boot_connecting_ = false;
  bool boot_bar_timer_active_ = false;
  bool np_cover_anim_ = false;
  float np_cover_scale_ = 0.94f;
  uint64_t boot_started_ms_ = 0;
  bool tray_added_ = false;
  HICON win_icon_big_ = nullptr;
  HICON win_icon_sm_ = nullptr;
  HICON tray_icon_ = nullptr;
  bool really_quit_ = false;
  bool exporting_ = false;
  bool batch_dl_running_ = false;
  bool batch_dl_checking_ = false;
  bool batch_dl_confirming_ = false;
  uint32_t batch_dl_seq_ = 0;
  float batch_dl_progress_ = 0.0f;
  std::string batch_dl_status_;
  std::shared_ptr<std::atomic<bool>> batch_dl_cancel_ = std::make_shared<std::atomic<bool>>(false);
  D2D1_RECT_F dl_cancel_rc_{};
  std::optional<UpdateInfo> available_update_;
  bool update_checking_ = false;
};

}  // namespace muziko
