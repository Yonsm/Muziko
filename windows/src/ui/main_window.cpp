#include "ui/main_window.hpp"
#include "core/muziko_bridge.hpp"
#include "ui/dialogs.hpp"

#include <dwmapi.h>
#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cctype>
#include <chrono>
#include <thread>
#include <unordered_set>

namespace muziko {

namespace {

constexpr UINT_PTR kTimerPlayback = 1;
constexpr UINT_PTR kTimerInertia = 2;
constexpr UINT_PTR kTimerRescan = 3;

constexpr WORD kCmdTrayShow = 5001;
constexpr WORD kCmdTrayPlayPause = 5002;
constexpr WORD kCmdTrayNext = 5003;
constexpr WORD kCmdTrayQuit = 5004;

constexpr WORD kCmdThemeAuto = 5100;
constexpr WORD kCmdThemePorcelain = 5101;
constexpr WORD kCmdThemeMint = 5102;
constexpr WORD kCmdThemePaper = 5103;
constexpr WORD kCmdThemeObsidian = 5104;
constexpr WORD kCmdThemeForest = 5105;
constexpr WORD kCmdThemeMintAuto = 5106;

constexpr WORD kCmdQualStandard = 5150;
constexpr WORD kCmdQualHigh = 5151;
constexpr WORD kCmdQualLossless = 5152;

constexpr WORD kCmdPickMusicDir = 5201;
constexpr WORD kCmdAbout = 5206;
constexpr WORD kCmdNewPlaylist = 5208;
constexpr WORD kCmdClearPersonal = 5213;
constexpr WORD kCmdToggleProxy = 5215;
constexpr WORD kCmdVipBase = 5230;
constexpr WORD kCmdVipManualBase = 5264;
constexpr WORD kCmdVipLogoutBase = 5296;

constexpr WORD kCmdPodCountryBase = 5500;
constexpr WORD kCmdPodBoardBase = 5550;
constexpr WORD kCmdRadioCountryBase = 5600;



constexpr const char* kRadioCategories[] = {
    "", "音乐", "国际", "交通", "新闻", "文艺", "综合",
};

struct UiTaskPayload {
  std::function<void()> fn;
};

int64_t now_unix_sec() {
  return std::chrono::duration_cast<std::chrono::seconds>(
             std::chrono::system_clock::now().time_since_epoch())
      .count();
}

/// 在构造期完成个人数据与偏好加载，供 player_/theme_ 直接使用。

const char* tab_key(MainTab tab) {
  switch (tab) {
    case MainTab::Library: return "library";
    case MainTab::Podcast: return "podcast";
    case MainTab::Radio: return "radio";
    case MainTab::Mine: return "mine";
    default: return "online";
  }
}

MainTab tab_from_key(const std::string& key) {
  if (key == "library") return MainTab::Library;
  if (key == "podcast") return MainTab::Podcast;
  if (key == "radio") return MainTab::Radio;
  if (key == "mine") return MainTab::Mine;
  return MainTab::Discover;
}

bool is_episode_finished(const UserStore& personal, const TrackItem& ep) {
  auto it = personal.progress.find(ep.canonical_key());
  return it != personal.progress.end() && it->second.played;
}


TrackItem feed_to_row(const PodcastFeed& f) {
  TrackItem row;
  row.kind = "podcast_feed";
  row.rid = f.id;
  row.title = f.name;
  row.artist = f.category.empty() ? "播客频道" : f.category;
  row.category = f.category;
  row.url = f.url;
  row.pic = f.pic;
  row.source = f.source;
  row.key = "podcast_feed:" + (f.url.empty() ? f.id : f.url);
  return row;
}

const wchar_t* sort_label_w(const std::string& s) {
  if (s == "title") return L"标题升序";
  if (s == "title_desc") return L"标题降序";
  if (s == "artist") return L"歌手升序";
  if (s == "artist_desc") return L"歌手降序";
  return L"默认排序";
}

std::string next_sort_mode(const std::string& cur, bool allow_default = true) {
  if (cur == "title") return "title_desc";
  if (cur == "title_desc") return "artist";
  if (cur == "artist") return "artist_desc";
  if (cur == "artist_desc") return allow_default ? "" : "title";
  return "title";
}

void sort_tracks_range(std::vector<TrackItem>::iterator first, std::vector<TrackItem>::iterator last, const std::string& sort, int* cur_idx = nullptr) {
  if ((sort != "title" && sort != "title_desc" && sort != "artist" && sort != "artist_desc") || last - first < 2) return;
  auto cmp = [](const std::string& a, const std::string& b) {
    std::wstring wa = utf8_to_wide(a), wb = utf8_to_wide(b);
    int r = CompareStringEx(L"zh-CN", NORM_IGNORECASE | SORT_DIGITSASNUMBERS,
                            wa.c_str(), static_cast<int>(wa.size()),
                            wb.c_str(), static_cast<int>(wb.size()),
                            nullptr, nullptr, 0);
    return r ? r : (wa < wb ? CSTR_LESS_THAN : (wa > wb ? CSTR_GREATER_THAN : CSTR_EQUAL));
  };
  bool by_artist = sort.starts_with("artist");
  int want = sort.ends_with("_desc") ? CSTR_GREATER_THAN : CSTR_LESS_THAN;
  auto less = [&](const TrackItem& a, const TrackItem& b) {
    if (by_artist) {
      int r = cmp(a.artist.empty() ? a.title : a.artist, b.artist.empty() ? b.title : b.artist);
      if (r != CSTR_EQUAL) return r == want;
    }
    return cmp(a.title, b.title) == want;
  };
  if (!cur_idx || *cur_idx < 0 || *cur_idx >= static_cast<int>(last - first)) { std::stable_sort(first, last, less); return; }
  struct Tagged { TrackItem item; bool cur; };
  std::vector<Tagged> buf;
  buf.reserve(static_cast<size_t>(last - first));
  for (auto it = first; it != last; ++it) buf.push_back({std::move(*it), (it - first) == *cur_idx});
  std::stable_sort(buf.begin(), buf.end(), [&](const Tagged& a, const Tagged& b) { return less(a.item, b.item); });
  auto it = first;
  for (size_t i = 0; i < buf.size(); ++i, ++it) { if (buf[i].cur) *cur_idx = static_cast<int>(i); *it = std::move(buf[i].item); }
}

void sort_local_items(std::vector<TrackItem>& list, const std::string& sort) {
  if (sort.empty() || list.size() < 2) return;
  auto mid = std::stable_partition(list.begin(), list.end(), [](const TrackItem& t) { return t.kind == "playlist"; });
  sort_tracks_range(list.begin(), mid, sort.ends_with("_desc") ? "title_desc" : "title");
  sort_tracks_range(mid, list.end(), sort);
}

std::string podcast_country_label(const std::string& code) {
  return code.empty() ? "中国" : TrackItem::region_badge_name(code, false);
}

std::string podcast_board_label(const std::string& genre,
                                const std::vector<PodcastBoard>& boards) {
  for (const auto& b : boards) if (b.id == genre) return b.name;
  return "总榜";
}

std::string radio_country_label(const std::string& code,
                                const std::vector<CountryOption>& countries) {
  if (code.empty()) return "全球";
  std::string mapped = TrackItem::region_badge_name(code, true);
  if (_stricmp(mapped.c_str(), code.c_str()) != 0) return mapped;
  for (const auto& c : countries) if (c.id == code) return c.name;
  return code;
}

float chip_width(const std::wstring& label) {
  return (std::min)(150.0f, static_cast<float>(label.size()) * 13.0f + 24.0f);
}

template <typename Chip>
int hit_test_chip(const std::vector<Chip>& chips, float scroll_x, float dip_x) {
  float cx = 18.0f - scroll_x;
  for (size_t i = 0; i < chips.size(); ++i) {
    float cw = chip_width(chips[i].label);
    if (dip_x >= cx && dip_x <= cx + cw) return static_cast<int>(i);
    cx += cw + 8.0f;
  }
  return -1;
}

}  // namespace

MainWindow::MainWindow()
    : gate_(std::make_shared<TaskGate>()),
      config_(ConfigStore::load()),
      player_(user_store_),
      theme_(resolve_theme(user_store_.theme)) {}

MainWindow::~MainWindow() {
  if (gate_) {
    gate_->alive.store(false);
    gate_->hwnd.store(nullptr);
  }
}

bool MainWindow::create(HINSTANCE hinst, int ncmdshow) {
  const wchar_t* cls = L"MuzikoMainWindowClass";
  WNDCLASSEXW wc{};
  wc.cbSize = sizeof(wc);
  wc.style = CS_HREDRAW | CS_VREDRAW;
  wc.lpfnWndProc = wnd_proc;
  wc.hInstance = hinst;
  wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  HICON app_icon = LoadIconW(hinst, MAKEINTRESOURCEW(101));
  if (!app_icon) app_icon = LoadIconW(nullptr, IDI_APPLICATION);
  wc.hIcon = app_icon;
  wc.hIconSm = app_icon;
  wc.lpszClassName = cls;
  RegisterClassExW(&wc);

  hwnd_ = CreateWindowExW(
      WS_EX_NOREDIRECTIONBITMAP, cls, L"Muziko · 众乐乐",
      WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT,
      config_.window_w, config_.window_h,
      nullptr, nullptr, hinst, this);
  if (!hwnd_) return false;

  ShowWindow(hwnd_, ncmdshow);
  UpdateWindow(hwnd_);
  return true;
}

int MainWindow::run_loop() {
  MSG msg{};
  while (GetMessageW(&msg, nullptr, 0, 0)) {
    TranslateMessage(&msg);
    DispatchMessageW(&msg);
  }
  return static_cast<int>(msg.wParam);
}

LRESULT CALLBACK MainWindow::wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  MainWindow* self = nullptr;
  if (msg == WM_NCCREATE) {
    auto* cs = reinterpret_cast<CREATESTRUCTW*>(lp);
    self = static_cast<MainWindow*>(cs->lpCreateParams);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
    self->hwnd_ = hwnd;
  } else {
    self = reinterpret_cast<MainWindow*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  }
  if (self) return self->handle_msg(msg, wp, lp);
  return DefWindowProcW(hwnd, msg, wp, lp);
}

LRESULT MainWindow::handle_msg(UINT msg, WPARAM wp, LPARAM lp) {
  switch (msg) {
    case WM_CREATE:
      on_create();
      return 0;
    case WM_GETMINMAXINFO: {
      auto* mmi = reinterpret_cast<MINMAXINFO*>(lp);
      float scale = hwnd_ ? (static_cast<float>(GetDpiForWindow(hwnd_)) / 96.0f) : 1.0f;
      mmi->ptMinTrackSize.x = static_cast<LONG>(640.0f * scale);
      mmi->ptMinTrackSize.y = static_cast<LONG>(520.0f * scale);
      return 0;
    }
    case WM_SIZE:
      if (wp != SIZE_MINIMIZED) {
        on_resize(LOWORD(lp), HIWORD(lp));
      }
      return 0;
    case WM_DPICHANGED:
      on_dpi_changed(HIWORD(wp), reinterpret_cast<const RECT*>(lp));
      return 0;
    case WM_PAINT: {
      PAINTSTRUCT ps{};
      BeginPaint(hwnd_, &ps);
      on_paint();
      EndPaint(hwnd_, &ps);
      return 0;
    }
    case WM_MOUSEMOVE: {
      float scale = 96.0f / d2d_.dpi();
      on_mouse_move(GET_X_LPARAM(lp) * scale, GET_Y_LPARAM(lp) * scale);
      return 0;
    }
    case WM_MOUSELEAVE:
      if (list_.on_mouse_leave()) invalidate(false);
      return 0;
    case WM_LBUTTONDOWN: {
      float scale = 96.0f / d2d_.dpi();
      float mx = GET_X_LPARAM(lp) * scale, my = GET_Y_LPARAM(lp) * scale;
      if (!toast_msg_.empty() && toast_until_ms_ == 0 && !exporting_ && mx >= toast_rc_.left && mx <= toast_rc_.right && my >= toast_rc_.top && my <= toast_rc_.bottom) { toast_msg_.clear(); invalidate(false); return 0; }
      on_lbutton_down(mx, my);
      return 0;
    }
    case WM_RBUTTONUP: {
      float scale = 96.0f / d2d_.dpi();
      on_rbutton_up(GET_X_LPARAM(lp) * scale, GET_Y_LPARAM(lp) * scale);
      return 0;
    }
    case WM_MOUSEWHEEL:
      on_mouse_wheel(GET_WHEEL_DELTA_WPARAM(wp));
      return 0;
    case WM_APPCOMMAND: {
      switch (GET_APPCOMMAND_LPARAM(lp)) {
        case APPCOMMAND_MEDIA_PLAY_PAUSE:
          trigger_play_or_fallback();
          return TRUE;
        case APPCOMMAND_MEDIA_PLAY:
          if (player_.current_track() != nullptr) player_.play();
          else trigger_play_or_fallback();
          return TRUE;
        case APPCOMMAND_MEDIA_PAUSE:
          player_.pause();
          return TRUE;
        case APPCOMMAND_MEDIA_STOP:
          player_.stop();
          return TRUE;
        case APPCOMMAND_MEDIA_NEXTTRACK:
          player_.play_next(false);
          return TRUE;
        case APPCOMMAND_MEDIA_PREVIOUSTRACK:
          player_.play_previous();
          return TRUE;
        default:
          break;
      }
      break;
    }
    case WM_KEYDOWN: {
      bool ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
      bool alt = (GetKeyState(VK_MENU) & 0x8000) != 0;
      bool shift = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
      bool rep = (lp & (1 << 30)) != 0;
      if (alt) break;
      if (ctrl && !shift) {
        if (wp == VK_UP || wp == VK_DOWN) { player_.set_volume(user_store_.volume + (wp == VK_UP ? 0.05 : -0.05)); return 0; }
        if (wp == VK_LEFT && !rep) { player_.play_previous(); return 0; }
        if (wp == VK_RIGHT && !rep) { player_.play_next(false); return 0; }
        if (wp == 'F' && !rep) { open_search_dialog(); return 0; }
        if (wp == 'R' && !rep) { refresh_current_tab(); return 0; }
        if (wp >= '1' && wp <= '5' && !rep) {
          size_t idx = static_cast<size_t>(wp - '1');
          const auto& tabs = dock_.tab_order();
          if (idx < tabs.size()) { if (overlay_ != OverlayMode::None) overlay_ = OverlayMode::None; switch_tab(tabs[idx]); }
          return 0;
        }
        break;
      }
      if (shift && !ctrl) {
        if (wp == VK_LEFT || wp == VK_RIGHT) {
          if (const auto* ct = player_.current_track(); ct && ct->kind != "radio" && player_.duration() > 0.1) {
            player_.seek(player_.position() + (wp == VK_RIGHT ? 1.0 : -1.0) * (ct->kind == "podcast" ? 15.0 : 5.0));
          }
          return 0;
        }
        break;
      }
      if (ctrl || shift || rep) break;
      if (wp == VK_F5) { refresh_current_tab(); return 0; }
      if (wp == VK_ESCAPE) {
        if (overlay_ != OverlayMode::None) { OverlayMode prev = overlay_; overlay_ = OverlayMode::None; if (prev == OverlayMode::Queue) restore_or_reload_current_tab(); else invalidate(); return 0; }
        if (!search_query_.empty()) { search_query_.clear(); tab_queries_[static_cast<size_t>(active_tab_)].clear(); reload_current_tab(); return 0; }
        break;
      }
      if (wp == VK_SPACE) { trigger_play_or_fallback(); return 0; }
      if (wp == VK_LEFT) { player_.play_previous(); return 0; }
      if (wp == VK_RIGHT) { player_.play_next(false); return 0; }
      if (wp == 'M') { player_.toggle_mute(); return 0; }
      if (wp == 'F') { if (const auto* ct = player_.current_track()) toggle_track_favorite(*ct); return 0; }
      if (wp == 'L') { if (overlay_ == OverlayMode::Lyrics) overlay_ = OverlayMode::None; else { lyrics_in_cover_ = true; overlay_ = OverlayMode::Lyrics; } invalidate(); return 0; }
      if (wp == 'Q') {
        if (overlay_ == OverlayMode::Queue) { overlay_ = OverlayMode::None; restore_or_reload_current_tab(); }
        else { overlay_ = OverlayMode::Queue; list_.set_empty_state(L"暂无曲目", L""); set_list_items(user_store_.queue); invalidate(); }
        return 0;
      }
      if (wp == VK_OEM_2) { open_search_dialog(); return 0; }
      break;
    }
    case WM_TIMER:
      if (wp == kTimerPlayback) {
        player_.tick();
        uint64_t now = GetTickCount64();
        bool boot_due = boot_connecting_ && !boot_bar_timer_active_ && now - boot_started_ms_ >= 2000;
        bool tab_due = scan_bar_delay_ms_ > 0 && !scan_bar_since_ms_ && now >= scan_bar_delay_ms_;
        if (boot_due || tab_due) {
          if (boot_due) boot_bar_timer_active_ = true;
          SetTimer(hwnd_, kTimerRescan, 32, nullptr);
          invalidate(false);
        }
        if (!toast_msg_.empty() && toast_until_ms_ > 0 && static_cast<int64_t>(GetTickCount64()) > toast_until_ms_) {
          toast_msg_.clear();
          invalidate(false);
        }
      } else if (wp == kTimerInertia) {
        if (!list_.step_inertia()) {
          KillTimer(hwnd_, kTimerInertia);
        }
        if (overlay_ == OverlayMode::None && list_.is_near_bottom()) {
          if (active_tab_ == MainTab::Library && local_has_more_ && !local_loading_more_) {
            load_more_library();
          } else if (active_tab_ == MainTab::Discover && search_query_.empty() &&
                     board_has_more_ && !board_loading_more_) {
            load_more_board();
          }
        }
        invalidate(false);
      } else if (wp == kTimerRescan) {
        uint64_t now = GetTickCount64();
        if (local_scanning_ && active_tab_ == MainTab::Library && now >= next_scan_poll_ms_) {
          next_scan_poll_ms_ = now + 800;
          load_library(search_query_, local_dir_filter_);
        }
        bool cover_anim = false;
        if (overlay_ == OverlayMode::Lyrics) {
          float target_s = (player_.is_playing() || player_.is_buffering()) ? 1.0f : 0.94f;
          float diff = target_s - np_cover_scale_;
          if (diff > 0.0013f || diff < -0.0013f) { np_cover_scale_ += diff * 0.22f; cover_anim = true; }
          else if (diff != 0.0f) { np_cover_scale_ = target_s; cover_anim = true; }
        }
        np_cover_anim_ = cover_anim;
        bool show_boot = boot_connecting_ && now - boot_started_ms_ >= 2000;
        bool need_anim = cover_anim || list_.has_loading_feed() || show_boot || (tab_bar_active(now) && ((scan_bar_delay_ms_ > 0 && now >= scan_bar_delay_ms_) || now < scan_bar_hide_ms_ || (tab_loading_since_ms_ > 0 && now - tab_loading_since_ms_ >= 5000)));
        if (need_anim) {
          invalidate(false);
        } else if (!local_scanning_ && !boot_connecting_ && !list_.has_loading_feed() && tab_loading_since_ms_ == 0 && scan_bar_delay_ms_ == 0 && now >= scan_bar_hide_ms_) {
          boot_bar_timer_active_ = false;
          KillTimer(hwnd_, kTimerRescan);
          invalidate(false);
        }
      }
      return 0;
    case WM_COMMAND:
      on_command(LOWORD(wp));
      return 0;
    case WM_CLOSE:
      if (config_.minimize_to_tray && !really_quit_) {
        ShowWindow(hwnd_, SW_HIDE);
        return 0;
      }
      DestroyWindow(hwnd_);
      return 0;
    case WM_DESTROY:
      on_destroy();
      PostQuitMessage(0);
      return 0;
    case WM_APP_IMAGE_READY:
      if (gate_->alive.load()) {
        img_cache_.sync_device(d2d_.dc(), d2d_.device_generation());
        img_cache_.flush_pending();
        invalidate(false);
      }
      return 0;
    case WM_APP_PLAYBACK_EVENT:
      if (gate_->alive.load()) {
        player_.on_media_event(static_cast<DWORD>(wp));
      }
      return 0;
    case WM_APP_RESOLVE_RESULT: {
      auto* rp = reinterpret_cast<ResolvePayload*>(lp);
      if (rp) {
        if (gate_->alive.load()) {
          player_.on_resolve_result(rp->seq, rp->ok, rp->uri, rp->err);
        }
        delete rp;
      }
      return 0;
    }
    case WM_APP_LYRIC_RESULT: {
      auto* lrc = reinterpret_cast<LyricLinesPayload*>(lp);
      if (lrc) {
        if (gate_->alive.load()) {
          player_.on_lyric_result(lrc->seq, std::move(lrc->lines));
        }
        delete lrc;
      }
      return 0;
    }
    case WM_APP_PIC_RESULT: {
      auto* sp = reinterpret_cast<StringPayload*>(lp);
      if (sp) {
        if (gate_->alive.load()) {
          player_.on_pic_result(sp->seq, sp->text);
          if (auto cur = player_.current_track(); cur && !sp->text.empty()) {
            const std::string key = cur->canonical_key();
            for (auto* vec : {&discover_tracks_, &local_tracks_}) {
              for (auto& t : *vec) if (t.pic.empty() && t.canonical_key() == key) t.pic = sp->text;
            }
            if (list_.update_item_pic(key, sp->text)) invalidate(false);
          }
        }
        delete sp;
      }
      return 0;
    }
    case WM_APP_TASK_DONE: {
      auto* tp = reinterpret_cast<UiTaskPayload*>(lp);
      if (tp) {
        if (gate_->alive.load() && tp->fn) tp->fn();
        delete tp;
      }
      return 0;
    }
    case WM_APP_TRAY_ICON:
      if (lp == WM_LBUTTONUP || lp == WM_LBUTTONDBLCLK) {
        ShowWindow(hwnd_, SW_SHOW);
        ShowWindow(hwnd_, SW_RESTORE);
        SetForegroundWindow(hwnd_);
        SetFocus(hwnd_);
      } else if (lp == WM_RBUTTONUP) {
        show_tray_menu();
      }
      return 0;
    case WM_COPYDATA: {
      auto* cds = reinterpret_cast<const COPYDATASTRUCT*>(lp);
      if (cds && cds->dwData == kCopyDataSchemeUrl && cds->lpData && cds->cbData >= sizeof(wchar_t)) {
        const auto* p = reinterpret_cast<const wchar_t*>(cds->lpData);
        if (size_t n = wcsnlen(p, cds->cbData / sizeof(wchar_t)); n > 0) handle_scheme_url(std::wstring(p, n));
        return TRUE;
      }
      break;
    }
    case WM_APP_ACTIVATE_EXISTING:
      ShowWindow(hwnd_, SW_SHOW);
      ShowWindow(hwnd_, SW_RESTORE);
      SetForegroundWindow(hwnd_);
      SetFocus(hwnd_);
      return 0;
    default:
      break;
  }
  return DefWindowProcW(hwnd_, msg, wp, lp);
}

void MainWindow::on_create() {
  gate_->alive.store(true);
  gate_->hwnd.store(hwnd_);

  RECT rc{};
  GetClientRect(hwnd_, &rc);
  float dpi = static_cast<float>(GetDpiForWindow(hwnd_));
  d2d_.init(hwnd_, static_cast<UINT>(rc.right - rc.left),
            static_cast<UINT>(rc.bottom - rc.top), dpi);
  img_cache_.init(hwnd_, d2d_.dc(), d2d_.device_generation());

  std::string err;
  bool core_ok = MuzikoBridge::instance().open(config_.music_dir, err);
  if (core_ok) {
    user_store_.load();
    theme_ = resolve_theme(user_store_.theme);
    reset_gradient_brushes();
  } else {
    show_toast(err, true);
    std::wstring werr = utf8_to_wide(err);
    MessageBoxW(hwnd_, werr.c_str(), L"Muziko 核心加载失败", MB_OK | MB_ICONERROR);
  }

  BOOL dark_bar = theme_.is_dark ? TRUE : FALSE;
  DwmSetWindowAttribute(hwnd_, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */,
                        &dark_bar, sizeof(dark_bar));

  if (!player_.init(
          hwnd_,
          [this]() { invalidate(active_tab_ == MainTab::Podcast); },
          [this](const std::string& m, bool e) { show_toast(m, e); })) {
    show_toast("Windows Media Foundation 音频引擎初始化失败", true);
  }

  setup_tray();
  layout();
  SetTimer(hwnd_, kTimerPlayback, 250, nullptr);
  if (user_store_.mine_tab == "podcast") mine_sub_ = MineSubTab::Podcast;
  else if (user_store_.mine_tab == "radio") mine_sub_ = MineSubTab::Radio;
  else if (user_store_.mine_tab == "hist") mine_sub_ = MineSubTab::History;
  else if (user_store_.mine_tab == "localpls") mine_sub_ = MineSubTab::LocalPlaylists;
  else if (user_store_.mine_tab.rfind("cloud:", 0) == 0) { mine_sub_ = MineSubTab::CloudPlaylists; active_cloud_source_ = user_store_.mine_tab.substr(6); }
  else mine_sub_ = MineSubTab::Favorites;

  if (core_ok) {
    active_tab_ = tab_from_key(user_store_.tab);
    active_online_source_ = user_store_.online_source;
    bootstrap_health();
  }
}

void MainWindow::clear_remote_caches() {
  boards_.clear();
  active_board_id_.clear();
  discover_tracks_.clear();
  local_dir_filter_.clear();
  local_dirs_.clear();
  local_dir_counts_.clear();
  raw_local_tracks_.clear();
  local_tracks_.clear();
  feeds_.clear();
  podcast_boards_.clear();
  radio_boards_.clear();
  radio_all_stations_.clear();
  cloud_playlists_.clear();
  active_playlist_key_.clear();
  active_queue_title_.clear();
  queue_sort_mode_.clear();
  for (bool& loaded : tab_loaded_) loaded = false;
  for (auto& q : tab_queries_) q.clear();
  search_query_.clear();
  chips_cached_ = false;
}

void MainWindow::bootstrap_health(bool focus_added) {
  uint32_t gen = ++boot_gen_;
  boot_connecting_ = true;
  boot_bar_timer_active_ = false;
  boot_started_ms_ = GetTickCount64();
  run_bg_task([this, gen, focus_added]() -> std::function<void()> {
    MuzikoClient cli;
    ServiceSummary sum;
    std::vector<VIPStatus> vips;
    std::string err, verr;
    bool ok = cli.fetch_health(sum, err);
    if (ok && sum.remote_error.empty()) cli.fetch_vips(vips, verr);
    return [this, gen, focus_added, ok, err, sum = std::move(sum), vips = std::move(vips)]() mutable {
      if (gen != boot_gen_) return;
      boot_connecting_ = false;
      boot_bar_timer_active_ = false;
      if (!ok) {
        invalidate();
        return;
      }
      ServiceSummary prev_sum = focus_added ? summary_ : ServiceSummary{};
      summary_ = std::move(sum);
      if (!summary_.remote_error.empty()) {
        invalidate();
        return;
      }
      vips_ = std::move(vips);
      if (summary_.library_scanning) sync_scan_bar(true);
      enabled_podcast_sources_ = summary_.podcast_sources;
      enabled_radio_sources_ = summary_.radio_sources;
      if (!active_online_source_.empty() &&
          std::find(summary_.online_sources.begin(), summary_.online_sources.end(), active_online_source_) == summary_.online_sources.end()) {
        active_online_source_.clear();
      }
      std::vector<MainTab> order;
      order.push_back(MainTab::Library);
      for (const auto& s : summary_.sources) {
        MainTab tab;
        bool ok_tab = false;
        if (s == "online" && !summary_.online_sources.empty()) { tab = MainTab::Discover; ok_tab = true; }
        else if (s == "radio" && !enabled_radio_sources_.empty()) { tab = MainTab::Radio; ok_tab = true; }
        else if (s == "podcast" && !enabled_podcast_sources_.empty()) { tab = MainTab::Podcast; ok_tab = true; }
        if (ok_tab && std::find(order.begin(), order.end(), tab) == order.end()) order.push_back(tab);
      }
      order.push_back(MainTab::Mine);
      if (std::find(order.begin(), order.end(), active_tab_) == order.end() && !order.empty()) {
        active_tab_ = order.front();
      }
      dock_.set_tab_order(std::move(order));
      bool changed = false;
      if (!enabled_podcast_sources_.empty() &&
          std::find(enabled_podcast_sources_.begin(), enabled_podcast_sources_.end(), user_store_.podcast_source) == enabled_podcast_sources_.end()) {
        user_store_.podcast_source = enabled_podcast_sources_.front();
        changed = true;
      }
      std::string radio_region_id = summary_.feed_region_id("radio");
      if (!enabled_radio_sources_.empty() &&
          std::find(enabled_radio_sources_.begin(), enabled_radio_sources_.end(), user_store_.radio_source) == enabled_radio_sources_.end()) {
        user_store_.radio_source = enabled_radio_sources_.front();
        active_radio_board_ = (!radio_region_id.empty() && user_store_.radio_source == radio_region_id) ? "hot" : "";
        changed = true;
      }
      if (focus_added) {
        auto first_new = [](const std::vector<std::string>& cur, const std::vector<std::string>& old) -> std::string {
          for (const auto& id : cur) if (std::find(old.begin(), old.end(), id) == old.end()) return id;
          return "";
        };
        for (const auto& s : summary_.sources) {
          std::string id = (s == "online") ? first_new(summary_.online_sources, prev_sum.online_sources)
                         : (s == "podcast") ? first_new(enabled_podcast_sources_, prev_sum.podcast_sources)
                         : (s == "radio") ? first_new(enabled_radio_sources_, prev_sum.radio_sources) : "";
          if (id.empty()) continue;
          if (s == "online") { active_online_source_ = id; user_store_.online_source = id; active_tab_ = MainTab::Discover; }
          else if (s == "podcast") { user_store_.podcast_source = id; active_tab_ = MainTab::Podcast; }
          else { user_store_.radio_source = id; active_radio_board_ = (!radio_region_id.empty() && id == radio_region_id) ? "hot" : ""; active_tab_ = MainTab::Radio; }
          changed = true; break;
        }
      }
      if (changed) user_store_.save();
      reload_current_tab();
      invalidate();
    };
  });
}


void MainWindow::drain_app_messages() {
  MSG msg{};
  while (PeekMessageW(&msg, hwnd_, WM_APP, WM_APP + 200, PM_REMOVE)) {
    if (msg.message == WM_APP_TASK_DONE) {
      delete reinterpret_cast<UiTaskPayload*>(msg.lParam);
    } else if (msg.message == WM_APP_RESOLVE_RESULT) {
      delete reinterpret_cast<ResolvePayload*>(msg.lParam);
    } else if (msg.message == WM_APP_LYRIC_RESULT) {
      delete reinterpret_cast<LyricLinesPayload*>(msg.lParam);
    } else if (msg.message == WM_APP_PIC_RESULT) {
      delete reinterpret_cast<StringPayload*>(msg.lParam);
    }
  }
}

void MainWindow::on_destroy() {
  // 1. 立即关闭门控，阻止所有后台线程继续向已销毁窗口投递或回调
  ++req_gen_;
  batch_dl_cancel_->store(true);
  gate_->alive.store(false);
  gate_->hwnd.store(nullptr);

  KillTimer(hwnd_, kTimerPlayback);
  KillTimer(hwnd_, kTimerInertia);
  KillTimer(hwnd_, kTimerRescan);

  WINDOWPLACEMENT wp{};
  wp.length = sizeof(wp);
  if (GetWindowPlacement(hwnd_, &wp)) {
    const RECT& rc = wp.rcNormalPosition;
    config_.window_w = rc.right - rc.left;
    config_.window_h = rc.bottom - rc.top;
    ConfigStore::save(config_);
  }

  // 2. 依次收束托盘、播放引擎、封面缓存、存储落盘与后台任务
  remove_tray();
  player_.shutdown();
  img_cache_.shutdown();
  {
    json::Value flush_res;
    std::string flush_err;
    MuzikoBridge::instance().invoke("store_flush", {}, flush_res, flush_err);
  }

  {
    std::unique_lock<std::mutex> lock(gate_->mu);
    gate_->cv.wait_for(lock, std::chrono::milliseconds(800),
                       [this]() { return gate_->active_workers.load() == 0; });
  }

  // 3. 清理消息队列中残留的堆载荷，避免退出泄漏
  drain_app_messages();

  brush_.Reset();
  reset_gradient_brushes();
  title_fmt_.Reset();
  btn_fmt_.Reset();
  lrc_fmt_.Reset();
  lrc_active_fmt_.Reset();
  list_.reset_device_resources();
  dock_.reset_device_resources();
  d2d_.shutdown();
  MuzikoBridge::instance().close();
  hwnd_ = nullptr;
}

void MainWindow::on_resize(UINT w_px, UINT h_px) {
  float dpi = static_cast<float>(GetDpiForWindow(hwnd_));
  uint64_t prev_gen = d2d_.device_generation();
  d2d_.resize(w_px, h_px, dpi);
  if (d2d_.device_generation() != prev_gen) {
    reset_gradient_brushes();
    list_.reset_device_resources();
    dock_.reset_device_resources();
  }
  img_cache_.sync_device(d2d_.dc(), d2d_.device_generation());
  layout();
  invalidate(false);
}

void MainWindow::on_dpi_changed(UINT new_dpi, const RECT* suggested) {
  if (suggested) {
    SetWindowPos(hwnd_, nullptr, suggested->left, suggested->top,
                 suggested->right - suggested->left,
                 suggested->bottom - suggested->top,
                 SWP_NOZORDER | SWP_NOACTIVATE);
  }
  d2d_.set_dpi(static_cast<float>(new_dpi));
  img_cache_.sync_device(d2d_.dc(), d2d_.device_generation());
  layout();
  invalidate(false);
}

void MainWindow::layout() {
  float w = d2d_.dip_width();
  float h = d2d_.dip_height();
  float top_bar_h = 54.0f;
  float chip_bar_h = get_chips().empty() ? 0.0f : 38.0f;
  float dock_h = DockBar::height_for_width(w);
  float dock_top = std::max(top_bar_h + chip_bar_h + 60.0f, h - dock_h);
  dock_.set_bounds(D2D1::RectF(0.0f, dock_top, w, h));
  list_.set_bounds(D2D1::RectF(10.0f, top_bar_h + chip_bar_h, w - 10.0f, dock_top - 4.0f));
}

void MainWindow::invalidate(bool dirty_chips) {
  if (dirty_chips) chips_cached_ = false;
  if (hwnd_ && gate_->alive.load()) InvalidateRect(hwnd_, nullptr, FALSE);
}

void MainWindow::show_toast(const std::string& msg, bool is_error, bool persist) {
  if (msg.empty()) return;
  toast_msg_ = msg;
  toast_err_ = is_error;
  toast_until_ms_ = persist ? 0 : static_cast<int64_t>(GetTickCount64()) + ((is_error || utf8_to_wide(msg).size() >= 20) ? 3500 : 2000);
  invalidate(false);
}

void MainWindow::run_bg_task(std::function<std::function<void()>()> work) {
  if (!gate_ || !gate_->alive.load()) return;
  auto g = gate_;
  g->active_workers.fetch_add(1);
  std::thread([g, work = std::move(work)]() mutable {
    struct Guard {
      std::shared_ptr<TaskGate> gate;
      ~Guard() {
        int rem = gate->active_workers.fetch_sub(1) - 1;
        if (rem == 0) {
          std::lock_guard<std::mutex> lk(gate->mu);
          gate->cv.notify_all();
        }
      }
    } guard{g};

    if (!g->alive.load()) return;
    std::function<void()> ui_fn = work();
    if (!g->alive.load() || !ui_fn) return;
    HWND target = g->hwnd.load();
    if (!target) return;
    auto* tp = new UiTaskPayload{std::move(ui_fn)};
    if (!PostMessageW(target, WM_APP_TASK_DONE, 0, reinterpret_cast<LPARAM>(tp))) {
      delete tp;
    }
  }).detach();
}

bool MainWindow::ensure_paint_resources() {
  ID2D1DeviceContext* dc = d2d_.dc();
  IDWriteFactory1* dw = d2d_.dwrite();
  if (!dc || !dw) return false;
  uint32_t gen = d2d_.device_generation();
  if (!brush_ || paint_res_gen_ != gen) {
    brush_.Reset();
    if (FAILED(dc->CreateSolidColorBrush(theme_.text_primary, brush_.GetAddressOf())) || !brush_) {
      return false;
    }
    paint_res_gen_ = gen;
  }
  if (!title_fmt_) {
    if (FAILED(dw->CreateTextFormat(L"Microsoft YaHei UI", nullptr, DWRITE_FONT_WEIGHT_BOLD,
                                    DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                    16.0f, L"zh-CN", title_fmt_.GetAddressOf())) || !title_fmt_) {
      return false;
    }
    title_fmt_->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
  }
  if (!make_text_format(dw, DWRITE_FONT_WEIGHT_MEDIUM, 12.5f, true, false, btn_fmt_)) return false;
  if (!make_text_format(dw, DWRITE_FONT_WEIGHT_MEDIUM, 19.0f, true, true, lrc_fmt_)) return false;
  if (!make_text_format(dw, DWRITE_FONT_WEIGHT_SEMI_BOLD, 21.0f, true, true, lrc_active_fmt_)) return false;
  return true;
}

const std::vector<MainWindow::ChipItem>& MainWindow::get_chips() {
  if (!chips_cached_) {
    cached_chips_ = build_chips();
    chips_cached_ = true;
    int active_idx = -1;
    for (int i = static_cast<int>(cached_chips_.size()) - 1; i >= 0; --i) {
      if (cached_chips_[static_cast<size_t>(i)].selected) { active_idx = i; break; }
    }
    std::wstring active_label = active_idx >= 0 ? cached_chips_[static_cast<size_t>(active_idx)].label : L"";
    if (active_tab_ != last_active_chip_tab_ || active_idx != last_active_chip_idx_ || active_label != last_active_chip_label_) {
      last_active_chip_tab_ = active_tab_;
      last_active_chip_idx_ = active_idx;
      last_active_chip_label_ = active_label;
      if (active_idx >= 0) ensure_chip_visible(active_idx);
    }
  }
  return cached_chips_;
}

void MainWindow::ensure_chip_visible(int idx) {
  const auto& chips = get_chips();
  float vis_w = d2d_.dip_width() - 36.0f;
  if (idx < 0 || idx >= static_cast<int>(chips.size()) || vis_w <= 0.0f) return;
  float total_w = 0.0f, target_l = 0.0f, target_r = 0.0f;
  for (size_t i = 0; i < chips.size(); ++i) {
    float cw = chip_width(chips[i].label);
    if (static_cast<int>(i) == idx) { target_l = total_w; target_r = total_w + cw; }
    total_w += cw + 8.0f;
  }
  chip_max_scroll_ = (std::max)(0.0f, total_w - 8.0f - vis_w);
  chip_scroll_x_ = std::clamp(chip_scroll_x_, 0.0f, chip_max_scroll_);
  if (chip_max_scroll_ <= 0.0f) return;
  if (target_l - 12.0f < chip_scroll_x_) chip_scroll_x_ = std::clamp(target_l - 12.0f, 0.0f, chip_max_scroll_);
  else if (target_r + 12.0f > chip_scroll_x_ + vis_w) chip_scroll_x_ = std::clamp(target_r + 12.0f - vis_w, 0.0f, chip_max_scroll_);
}

std::vector<MainWindow::ChipItem> MainWindow::build_chips() {
  std::vector<ChipItem> chips;
  auto menu_pt = [this](float dip_x) {
    POINT pt{static_cast<LONG>(dip_x * d2d_.dpi() / 96.0f), static_cast<LONG>(88.0f * d2d_.dpi() / 96.0f)};
    ClientToScreen(hwnd_, &pt);
    return pt;
  };
  if (active_tab_ == MainTab::Discover) {
    auto load_board = [this](const std::string& bid, bool clear_query) {
      active_board_id_ = bid;
      if (clear_query) search_query_.clear();
      board_offset_ = 0;
      board_has_more_ = true;
      board_loading_more_ = false;
      sync_list_footer();
      tab_loaded(MainTab::Discover) = false;
      set_tab_loading(MainTab::Discover, true);
      invalidate();
      uint32_t gen = ++req_gen_;
      run_bg_task([this, gen, bid]() -> std::function<void()> {
        MuzikoClient cli;
        std::vector<TrackItem> items;
        bool has_more = false;
        std::string err;
        cli.fetch_board_tracks(bid, 30, 0, items, has_more, err);
        return [this, gen, has_more, items = std::move(items), err]() mutable {
          if (gen != req_gen_) return;
          set_tab_loading(MainTab::Discover, false);
          list_.set_error((!err.empty() && items.empty()) ? ("加载失败：" + err) : "");
          if (!err.empty() && !items.empty()) show_toast(err, true);
          board_offset_ = static_cast<int>(items.size());
          board_has_more_ = has_more && board_offset_ < 500;
          discover_tracks_ = std::move(items);
          tab_loaded(MainTab::Discover) = err.empty() || !discover_tracks_.empty();
          set_list_items(discover_tracks_);
          invalidate();
        };
      });
    };
    if (summary_.online_sources.size() > 1) {
      auto select_source = [this, load_board](const std::string& src) {
        if (active_online_source_ == src) return;
        active_online_source_ = src;
        user_store_.online_source = src;
        user_store_.save();
        if (!search_query_.empty()) {
          load_discover();
          return;
        }
        std::string next_bid;
        for (const auto& b : boards_) {
          if (src.empty() || b.source == src) {
            if (b.id == active_board_id_) { next_bid = b.id; break; }
            if (next_bid.empty()) next_bid = b.id;
          }
        }
        if (next_bid.empty() || next_bid == active_board_id_) {
          invalidate();
          return;
        }
        load_board(next_bid, false);
      };
      chips.push_back({L"全部", active_online_source_.empty(), [select_source](float) { select_source(""); }});
      for (const auto& src : summary_.online_sources) {
        chips.push_back({utf8_to_wide(summary_.source_short_name(src)), active_online_source_ == src,
                         [select_source, src](float) { select_source(src); }});
      }
    }
    if (!search_query_.empty()) {
      chips.push_back({L"搜索结果 · " + std::to_wstring(list_.items().size()), true, [](float) {}});
    }
    size_t added_boards = 0;
    for (size_t i = 0; i < boards_.size() && added_boards < 12; ++i) {
      if (!active_online_source_.empty() && boards_[i].source != active_online_source_) continue;
      ++added_boards;
      std::string bid = boards_[i].id;
      chips.push_back({utf8_to_wide(boards_[i].name), search_query_.empty() && bid == active_board_id_, [load_board, bid](float) { load_board(bid, true); }});
    }
  } else if (active_tab_ == MainTab::Library && !local_dirs_.empty()) {
    auto ait = local_dir_counts_.find("");
    int all_n = (ait != local_dir_counts_.end() && ait->second > 0) ? ait->second : local_total_;
    chips.push_back({utf8_to_wide("全部 (" + std::to_string(all_n) + ")"), local_dir_filter_.empty(), [this](float) { load_library(search_query_, ""); }});
    for (const auto& dir : local_dirs_) {
      std::wstring label = (dir == ".") ? L"曲库" : utf8_to_wide(dir);
      auto cit = local_dir_counts_.find(dir);
      if (cit != local_dir_counts_.end() && cit->second > 0) label += L" (" + std::to_wstring(cit->second) + L")";
      chips.push_back({std::move(label), dir == local_dir_filter_, [this, dir](float) { load_library(search_query_, dir); }});
    }
  } else if (active_tab_ == MainTab::Podcast) {
    {
      bool is_remote = summary_.feed_is_remote("podcast", user_store_.podcast_source);
      std::string pod_region_id = summary_.feed_region_id("podcast");
      if (enabled_podcast_sources_.size() > 1) {
        for (const auto& src : enabled_podcast_sources_) {
          chips.push_back({utf8_to_wide(summary_.podcast_source_label(src)), user_store_.podcast_source == src, [this, src](float) {
            if (user_store_.podcast_source != src) {
              user_store_.podcast_source = src;
              user_store_.save();
              load_podcasts();
            }
          }});
        }
      }
      if (!pod_region_id.empty() && user_store_.podcast_source == pod_region_id) {
        chips.push_back({utf8_to_wide(podcast_country_label(user_store_.podcast_country) + " ▾"), false, [this, menu_pt](float x) { open_podcast_country_menu(menu_pt(x)); }});
      }
      if (!search_query_.empty()) {
        chips.push_back({L"搜索结果 · " + std::to_wstring(feeds_.size()), true, [](float) {}});
      }
      if (is_remote && !podcast_boards_.empty()) {
        chips.push_back({utf8_to_wide(podcast_board_label(active_podcast_genre_, podcast_boards_) + " ▾"), false, [this, menu_pt](float x) { open_podcast_board_menu(menu_pt(x)); }});
      }
    }
  } else if (active_tab_ == MainTab::Radio) {
    std::string radio_region_id = summary_.feed_region_id("radio");
    if (enabled_radio_sources_.size() > 1) {
      for (const auto& src : enabled_radio_sources_) {
        chips.push_back({utf8_to_wide(summary_.radio_source_label(src)), user_store_.radio_source == src, [this, src, radio_region_id](float) {
          if (user_store_.radio_source != src) {
            user_store_.radio_source = src;
            user_store_.save();
            radio_boards_.clear();
            active_radio_board_ = (!radio_region_id.empty() && src == radio_region_id) ? "hot" : "";
            load_radios();
          }
        }});
      }
    }
    if (!radio_region_id.empty() && user_store_.radio_source == radio_region_id) {
      chips.push_back({utf8_to_wide(radio_country_label(user_store_.radio_country, radio_countries_) + " ▾"), false, [this, menu_pt](float x) { open_radio_country_menu(menu_pt(x)); }});
    }
    if (!search_query_.empty()) {
      chips.push_back({L"搜索结果 · " + std::to_wstring(list_.items().size()), true, [](float) {}});
    }
    if (summary_.feed_is_remote("radio", user_store_.radio_source)) {
      for (size_t i = 0; i < radio_boards_.size() && i < 12; ++i) {
        std::string bid = radio_boards_[i].id;
        chips.push_back({utf8_to_wide(radio_boards_[i].name), search_query_.empty() && bid == active_radio_board_, [this, bid](float) { active_radio_board_ = bid; load_radios(); }});
      }
    } else {
      for (const char* cat : kRadioCategories) {
        std::string c(cat);
        chips.push_back({utf8_to_wide(c.empty() ? "全部" : c), search_query_.empty() && active_radio_cat_ == c, [this, c](float) { search_query_.clear(); active_radio_cat_ = c; apply_radio_filter(); }});
      }
    }
  } else if (active_tab_ == MainTab::Mine) {
    chips.push_back({L"最近播放", mine_sub_ == MineSubTab::History, [this](float) { show_mine_sub(MineSubTab::History); }});
    std::string fav_lbl = user_store_.favorites.empty() ? "音乐收藏" : ("音乐收藏 (" + std::to_string(user_store_.favorites.size()) + ")");
    chips.push_back({utf8_to_wide(fav_lbl), mine_sub_ == MineSubTab::Favorites, [this](float) { show_mine_sub(MineSubTab::Favorites); }});
    size_t pod_n = user_store_.podcast_subs.size() + user_store_.podcast_fav_episodes.size();
    if (!enabled_podcast_sources_.empty() && pod_n > 0) {
      chips.push_back({utf8_to_wide("播客收藏 (" + std::to_string(pod_n) + ")"), mine_sub_ == MineSubTab::Podcast, [this](float) { show_mine_sub(MineSubTab::Podcast); }});
    }
    if (!enabled_radio_sources_.empty() && !user_store_.radio_subs.empty()) {
      chips.push_back({utf8_to_wide("电台收藏 (" + std::to_string(user_store_.radio_subs.size()) + ")"), mine_sub_ == MineSubTab::Radio, [this](float) { show_mine_sub(MineSubTab::Radio); }});
    }
    std::string local_lbl = user_store_.playlists.empty() ? "自建歌单" : ("自建歌单 (" + std::to_string(user_store_.playlists.size()) + ")");
    chips.push_back({utf8_to_wide(local_lbl), mine_sub_ == MineSubTab::LocalPlaylists, [this](float) { show_mine_sub(MineSubTab::LocalPlaylists); }});
    for (const auto& src : logged_in_cloud_playlist_sources()) {
      std::string lbl;
      for (const auto& m : summary_.source_meta) if (m.id == src && !m.playlist_name.empty()) { lbl = m.playlist_name; break; }
      if (lbl.empty()) lbl = provider_short_name(src);
      auto cit = cloud_playlists_.find(src);
      if (cit != cloud_playlists_.end() && !cit->second.empty()) lbl += " (" + std::to_string(cit->second.size()) + ")";
      chips.push_back({utf8_to_wide(lbl), mine_sub_ == MineSubTab::CloudPlaylists && active_cloud_source_ == src, [this, src](float) {
        active_cloud_source_ = src; mine_sub_ = MineSubTab::CloudPlaylists; user_store_.mine_tab = "cloud:" + src; user_store_.save();
        if (cloud_playlists_.find(src) == cloud_playlists_.end()) load_cloud_playlists(src);
        load_mine();
      }});
    }
  }
  return chips;
}

void MainWindow::on_paint() {
  img_cache_.sync_device(d2d_.dc(), d2d_.device_generation());
  if (!d2d_.begin_draw()) return;
  ID2D1DeviceContext* dc = d2d_.dc();
  IDWriteFactory1* dw = d2d_.dwrite();
  dc->Clear(theme_.bg);
  if (!ensure_paint_resources()) {
    d2d_.end_draw();
    return;
  }

  float w = d2d_.dip_width();
  auto* brush = brush_.Get();
  auto* title_fmt = title_fmt_.Get();
  auto* btn_fmt = btn_fmt_.Get();

  // 顶部标题栏
  const wchar_t* page_titles[] = {L"发现音乐", L"本地曲库", L"故事播客", L"网络电台", L"我的音乐"};
  std::wstring hdr = page_titles[static_cast<int>(active_tab_)];
  if (overlay_ == OverlayMode::Lyrics) hdr = L"播放中";
  else if (overlay_ == OverlayMode::Queue) {
    size_t qn = user_store_.queue.size();
    int qi = user_store_.queue_index;
    std::wstring cnt = (qn > 0 && qi >= 0 && qi < static_cast<int>(qn)) ? (std::to_wstring(qi + 1) + L"/" + std::to_wstring(qn)) : std::to_wstring(qn);
    hdr = L"队列 (" + cnt + L")";
  }

  brush->SetColor(theme_.text_primary);
  dc->DrawText(hdr.c_str(), static_cast<UINT32>(hdr.size()),
               title_fmt, D2D1::RectF(18.0f, 8.0f, 260.0f, 46.0f), brush);

  // 顶部右侧操作区：搜索 + 统一三横（☰）菜单圆钮
  bool is_narrow = (w < 720.0f);
  float search_w = is_narrow ? 56.0f : 72.0f;
  float search_right = w - 62.0f;
  {
    D2D1_RECT_F s_rc{search_right - search_w, 9.0f, search_right, 45.0f};
    brush->SetColor(theme_.card);
    dc->FillRoundedRectangle(D2D1::RoundedRect(s_rc, 18.0f, 18.0f), brush);
    brush->SetColor(theme_.border);
    dc->DrawRoundedRectangle(D2D1::RoundedRect(s_rc, 18.0f, 18.0f), brush, 1.0f);
    brush->SetColor(theme_.text_primary);
    dc->DrawText(L"搜索", 2, btn_fmt, s_rc, brush);
  }
  {
    D2D1_RECT_F m_rc{w - 54.0f, 9.0f, w - 18.0f, 45.0f};
    brush->SetColor(D2D1::ColorF(theme_.text_primary.r, theme_.text_primary.g, theme_.text_primary.b, theme_.is_dark ? 0.035f : 0.028f));
    dc->FillRoundedRectangle(D2D1::RoundedRect(m_rc, 18.0f, 18.0f), brush);
    brush->SetColor(theme_.text_secondary);
    float mx1 = m_rc.left + 10.0f, mx2 = m_rc.right - 10.0f;
    for (float dy : {-5.0f, 0.0f, 5.0f}) {
      float my = 27.0f + dy;
      dc->DrawLine(D2D1::Point2F(mx1, my), D2D1::Point2F(mx2, my), brush, 1.85f);
    }
  }

  // 芯片栏（与 on_lbutton_down 共享 build_chips，支持小窗滚轮横滑）
  const std::vector<ChipItem>* paint_chips = overlay_ == OverlayMode::None ? &get_chips() : nullptr;
  float cx = 18.0f - chip_scroll_x_;
  float total_chip_w = 0.0f;
  dc->PushAxisAlignedClip(D2D1::RectF(18.0f, 52.0f, w - 18.0f, 84.0f), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
  if (paint_chips) {
    for (const auto& chip : *paint_chips) {
      float cw = chip_width(chip.label);
      if (cx + cw >= 18.0f && cx <= w - 18.0f) {
        D2D1_RECT_F rc{cx, 54.0f, cx + cw, 82.0f};
        brush->SetColor(chip.selected ? theme_.accent_soft : theme_.surface);
        dc->FillRoundedRectangle(D2D1::RoundedRect(rc, 14.0f, 14.0f), brush);
        brush->SetColor(chip.selected ? theme_.accent : theme_.text_secondary);
        dc->DrawText(chip.label.c_str(), static_cast<UINT32>(chip.label.size()), btn_fmt, rc, brush);
      }
      cx += cw + 8.0f;
      total_chip_w += cw + 8.0f;
    }
  }
  chip_max_scroll_ = std::max(0.0f, total_chip_w - 8.0f - (w - 36.0f));
  if (chip_scroll_x_ > chip_max_scroll_) chip_scroll_x_ = chip_max_scroll_;
  if (paint_chips && chip_max_scroll_ > 2.0f) {
    auto draw_fade = [&](float x0, float x1, bool left_opaque, Microsoft::WRL::ComPtr<ID2D1LinearGradientBrush>& gb) {
      if (!gb) {
        D2D1_COLOR_F solid = theme_.bg, clear = theme_.bg;
        clear.a = 0.0f;
        D2D1_GRADIENT_STOP stops[2] = {{0.0f, left_opaque ? solid : clear}, {1.0f, left_opaque ? clear : solid}};
        Microsoft::WRL::ComPtr<ID2D1GradientStopCollection> col;
        if (SUCCEEDED(dc->CreateGradientStopCollection(stops, 2, &col)))
          dc->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties({0.0f, 68.0f}, {1.0f, 68.0f}), col.Get(), &gb);
      }
      if (gb) {
        gb->SetStartPoint({x0, 68.0f});
        gb->SetEndPoint({x1, 68.0f});
        dc->FillRectangle(D2D1::RectF(x0, 52.0f, x1, 84.0f), gb.Get());
      }
    };
    if (chip_scroll_x_ > 2.0f) draw_fade(18.0f, 44.0f, true, chip_fade_l_);
    if (chip_scroll_x_ < chip_max_scroll_ - 2.0f) draw_fade(w - 44.0f, w - 18.0f, false, chip_fade_r_);
  }
  dc->PopAxisAlignedClip();


  // 主体内容：播放/歌词覆盖层（宽屏左大封面+右歌词；窄屏点击封面↔歌词切换）或虚拟化曲目列表
  slow_cancel_rc_ = {};
  dl_cancel_rc_ = {};
  if (overlay_ != OverlayMode::Lyrics) {
    np_cover_scale_ = (player_.is_playing() || player_.is_buffering()) ? 1.0f : 0.94f;
    np_cover_anim_ = false;
  } else {
    D2D1_RECT_F rc = list_.bounds();
    float rc_w = rc.right - rc.left;
    float rc_h = rc.bottom - rc.top;
    const TrackItem* cur_tr = player_.current_track();
    auto draw_cover_block = [&](D2D1_RECT_F area) {
      float aw = area.right - area.left;
      float ah = area.bottom - area.top;
      float side = std::clamp(std::min(aw - 32.0f, ah - 76.0f), 120.0f, 280.0f);
      float cx = area.left + (aw - side) * 0.5f;
      float cy = area.top + std::max(12.0f, (ah - side - 56.0f) * 0.5f);
      D2D1_RECT_F cov_rc{cx, cy, cx + side, cy + side};
      float target_s = (player_.is_playing() || player_.is_buffering()) ? 1.0f : 0.94f;
      if (!np_cover_anim_ && target_s != np_cover_scale_) { np_cover_anim_ = true; SetTimer(hwnd_, kTimerRescan, 16, nullptr); }
      float inset = side * (1.0f - np_cover_scale_) * 0.5f;
      D2D1_RECT_F draw_rc{cov_rc.left + inset, cov_rc.top + inset, cov_rc.right - inset, cov_rc.bottom - inset};
      ID2D1Bitmap* bmp = nullptr;
      if (cur_tr) {
        std::string pic_key = !player_.active_cover().empty()
                                  ? player_.active_cover()
                                  : (!cur_tr->pic.empty() ? cur_tr->pic : ((cur_tr->kind == "library" && cur_tr->has_cover) ? cur_tr->rid : std::string()));
        bmp = img_cache_.get_or_request(pic_key, cur_tr->kind == "library", true);
      }
      if (bmp) {
        dc->DrawBitmap(bmp, draw_rc);
      } else {
        draw_cover_placeholder(dc, brush, dock_.icons(), draw_rc, 18.0f * np_cover_scale_, cur_tr ? cur_tr->kind : "", theme_, true);
      }
      std::wstring t_title = cur_tr ? utf8_to_wide(cur_tr->title) : L"未在播放";
      std::wstring t_sub = cur_tr ? (utf8_to_wide(cur_tr->artist) + (player_.is_proxied() ? L" · 代理" : L"")) : L"选择曲目、播客或电台开始聆听";
      brush->SetColor(theme_.text_primary);
      dc->DrawText(t_title.c_str(), static_cast<UINT32>(t_title.size()), btn_fmt,
                   D2D1::RectF(area.left + 16.0f, cov_rc.bottom + 12.0f, area.right - 16.0f, cov_rc.bottom + 36.0f), brush);
      brush->SetColor(theme_.text_secondary);
      dc->DrawText(t_sub.c_str(), static_cast<UINT32>(t_sub.size()), btn_fmt,
                   D2D1::RectF(area.left + 16.0f, cov_rc.bottom + 36.0f, area.right - 16.0f, cov_rc.bottom + 58.0f), brush);
    };
    auto draw_lyrics_block = [&](D2D1_RECT_F area) {
      const auto& lrc = player_.lyrics();
      if (lrc.empty()) {
        brush->SetColor(theme_.text_secondary);
        const wchar_t* no_lrc = L"暂无同步歌词";
        dc->DrawText(no_lrc, static_cast<UINT32>(wcslen(no_lrc)), btn_fmt, area, brush);
      } else {
        int visible_rows = 4;
        int start = compute_lyric_start(area, lrc, nullptr, &visible_rows);
        int end = std::min(static_cast<int>(lrc.size()) - 1, start + visible_rows);
        float y = area.top + 20.0f;
        int cur_lrc = player_.active_lyric_idx();
        for (int i = start; i <= end && y + 34.0f <= area.bottom; ++i) {
          bool hl = (i == cur_lrc);
          D2D1_COLOR_F col = hl ? theme_.lyric_active : theme_.text_secondary;
          if (!hl) col.a *= (cur_lrc >= 0 && (i == cur_lrc - 1 || i == cur_lrc + 1)) ? 0.7f : 0.4f;
          brush->SetColor(col);
          std::wstring wt = utf8_to_wide(lrc[static_cast<size_t>(i)].text);
          dc->DrawText(wt.c_str(), static_cast<UINT32>(wt.size()), hl ? lrc_active_fmt_.Get() : lrc_fmt_.Get(),
                       D2D1::RectF(area.left + 20.0f, y, area.right - 20.0f, y + 34.0f), brush);
          y += 38.0f;
        }
      }
    };
    bool can_lrc = cur_tr && cur_tr->kind != "radio" && cur_tr->kind != "podcast";
    if (!is_narrow && rc_w >= 640.0f) {
      float split_x = rc.left + 320.0f;
      draw_cover_block(D2D1::RectF(rc.left, rc.top, split_x, rc.bottom));
      draw_lyrics_block(D2D1::RectF(split_x + 12.0f, rc.top, rc.right, rc.bottom));
    } else if (lyrics_in_cover_ && can_lrc) {
      draw_lyrics_block(rc);
    } else {
      draw_cover_block(rc);
    }
  } else {
    std::string active_key;
    if (auto cur = player_.current_track()) active_key = cur->canonical_key();
    uint64_t now_ms = GetTickCount64();
    bool show_boot_bar = boot_connecting_ && (now_ms - boot_started_ms_ >= 2000);
    bool show_sweep = (scan_bar_delay_ms_ > 0 && now_ms >= scan_bar_delay_ms_) || (now_ms < scan_bar_hide_ms_);
    if (scan_bar_delay_ms_ > 0 && now_ms >= scan_bar_delay_ms_ && !scan_bar_since_ms_) scan_bar_since_ms_ = now_ms;
    bool is_queue = (overlay_ == OverlayMode::Queue);
    bool show_badge = is_queue || active_tab_ == MainTab::Mine ||
                      (active_tab_ == MainTab::Discover && !search_query_.empty() &&
                       active_online_source_.empty() && summary_.online_sources.size() > 1);
    list_.render(dc, dw, img_cache_, theme_, active_key, &vips_, is_queue, show_badge);
    if (show_boot_bar || (show_sweep && tab_bar_active(now_ms))) {
      float bar_w = (std::max)(80.0f, w * 0.38f), eased = 0.5f - 0.5f * std::cos((static_cast<float>(now_ms % 1150) / 1150.0f) * 3.14159265f);
      float x0 = -bar_w + (w + bar_w) * eased;
      if (!sweep_brush_) {
        D2D1_GRADIENT_STOP stops[3] = {{0.0f, D2D1::ColorF(theme_.accent.r, theme_.accent.g, theme_.accent.b, 0.0f)}, {0.5f, theme_.accent}, {1.0f, D2D1::ColorF(theme_.accent.r, theme_.accent.g, theme_.accent.b, 0.0f)}};
        Microsoft::WRL::ComPtr<ID2D1GradientStopCollection> sc;
        if (SUCCEEDED(dc->CreateGradientStopCollection(stops, 3, sc.GetAddressOf())))
          dc->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties({0.0f, 52.0f}, {1.0f, 52.0f}), sc.Get(), sweep_brush_.GetAddressOf());
      }
      if (sweep_brush_) {
        sweep_brush_->SetStartPoint({x0, 52.0f}); sweep_brush_->SetEndPoint({x0 + bar_w, 52.0f});
        dc->FillRectangle(D2D1::RectF(x0, 52.0f, x0 + bar_w, 54.0f), sweep_brush_.Get());
      }
    }
    bool show_dl = toast_msg_.empty() && batch_dl_running_;
    bool show_slow = !show_dl && toast_msg_.empty() && tab_loading_since_ms_ > 0 && active_tab_ == tab_loading_tab_ && now_ms - tab_loading_since_ms_ >= 5000;
    if (show_dl || show_slow) {
      std::wstring wt = show_dl ? utf8_to_wide(batch_dl_status_.empty() ? "下载中…" : batch_dl_status_) : L"网络较慢";
      float pill_w = show_dl ? 176.0f : 158.0f;
      float x = w * 0.5f - pill_w * 0.5f;
      D2D1_RECT_F bar{x, 10.0f, x + pill_w, 44.0f}, brc{x + pill_w - 60.0f, 14.0f, x + pill_w - 8.0f, 40.0f};
      brush->SetColor(theme_.surface); dc->FillRoundedRectangle(D2D1::RoundedRect(bar, 17.0f, 17.0f), brush);
      if (show_dl) {
        float pct = std::clamp(batch_dl_progress_, 0.06f, 1.0f);
        brush->SetColor(theme_.accent);
        dc->FillRoundedRectangle(D2D1::RoundedRect({x + 14.0f, 41.5f, x + 14.0f + (pill_w - 28.0f) * pct, 44.0f}, 1.25f, 1.25f), brush);
      }
      brush->SetColor(theme_.border); dc->DrawRoundedRectangle(D2D1::RoundedRect(bar, 17.0f, 17.0f), brush, 1.0f);
      brush->SetColor(show_dl ? theme_.text_primary : theme_.text_secondary); dc->DrawText(wt.c_str(), static_cast<UINT32>(wt.size()), btn_fmt, {x + 12.0f, 10.0f, brc.left - 6.0f, 44.0f}, brush);
      (show_dl ? dl_cancel_rc_ : slow_cancel_rc_) = brc;
      brush->SetColor(theme_.surface_hover); dc->FillRoundedRectangle(D2D1::RoundedRect(brc, 13.0f, 13.0f), brush);
      brush->SetColor(show_dl ? theme_.danger : theme_.text_primary); dc->DrawText(L"取消", 2, btn_fmt, brc, brush);
    }
  }

  // 底部合一 Dock
  dock_.render(dc, dw, img_cache_, theme_, active_tab_, player_, user_store_);

  // Toast 提示条（顶栏正中，与顶栏 36px 按钮齐平，按文案自适应宽度）
  toast_rc_ = {};
  if (!toast_msg_.empty()) {
    std::wstring wt = utf8_to_wide((toast_until_ms_ == 0 && !exporting_) ? (toast_msg_ + "  ×") : toast_msg_);
    float tw = std::clamp(static_cast<float>(wt.size()) * 14.0f + 44.0f, 120.0f, std::min(520.0f, w - 40.0f));
    D2D1_RECT_F trc{w * 0.5f - tw * 0.5f, 9.0f, w * 0.5f + tw * 0.5f, 45.0f};
    toast_rc_ = trc;
    brush->SetColor(toast_err_ ? theme_.danger : theme_.text_primary);
    dc->FillRoundedRectangle(D2D1::RoundedRect(trc, 18.0f, 18.0f), brush);
    brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f));
    dc->DrawText(wt.c_str(), static_cast<UINT32>(wt.size()), btn_fmt, trc, brush);
  }

  bool recreated = false;
  d2d_.end_draw(&recreated);
  if (recreated) {
    // 设备丢失并重建后，立即丢弃旧 GPU 位图与缓存画刷（保留 CPU 解码缓存）并重绘一帧
    reset_gradient_brushes();
    list_.reset_device_resources();
    dock_.reset_device_resources();
    img_cache_.sync_device(d2d_.dc(), d2d_.device_generation());
    invalidate(false);
  }
}

void MainWindow::on_mouse_move(float dip_x, float dip_y) {
  last_mouse_y_ = dip_y;
  TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd_, 0};
  TrackMouseEvent(&tme);
  if (overlay_ != OverlayMode::Lyrics && list_.on_mouse_move(dip_x, dip_y)) {
    invalidate(false);
  }
}

int MainWindow::compute_lyric_start(const D2D1_RECT_F& area, const std::vector<LyricLine>& lrc,
                                    int* max_start_out, int* visible_rows_out) {
  auto cur_tr = player_.current_track();
  std::string cur_key = cur_tr ? cur_tr->canonical_key() : "";
  if (cur_key != last_lyric_track_key_) {
    last_lyric_track_key_ = cur_key;
    lyric_scroll_offset_ = 0;
    lyric_manual_until_ms_ = 0;
  }
  int visible_rows = std::max(4, static_cast<int>((area.bottom - area.top - 32.0f) / 38.0f));
  int max_start = std::max(0, static_cast<int>(lrc.size()) - visible_rows);
  if (max_start_out) *max_start_out = max_start;
  if (visible_rows_out) *visible_rows_out = visible_rows;
  int cur = std::max(0, player_.active_lyric_idx());
  int auto_start = std::clamp(cur - visible_rows / 2, 0, max_start);
  int start = (GetTickCount64() < lyric_manual_until_ms_)
                  ? std::clamp(lyric_scroll_offset_, 0, max_start)
                  : auto_start;
  lyric_scroll_offset_ = start;
  return start;
}

void MainWindow::on_mouse_wheel(short delta) {
  if (overlay_ == OverlayMode::Lyrics) {
    D2D1_RECT_F rc = list_.bounds();
    bool narrow = (d2d_.dip_width() < 720.0f) || ((rc.right - rc.left) < 640.0f);
    if (narrow && !lyrics_in_cover_) return;
    const auto& lrc = player_.lyrics();
    if (!lrc.empty()) {
      int max_start = 0;
      int start = compute_lyric_start(rc, lrc, &max_start);
      int step = (delta > 0) ? -2 : 2;
      lyric_scroll_offset_ = std::clamp(start + step, 0, max_start);
      lyric_manual_until_ms_ = GetTickCount64() + 4000;
      invalidate(false);
    }
    return;
  }
  if (overlay_ == OverlayMode::None && last_mouse_y_ >= 50.0f && last_mouse_y_ <= 86.0f && chip_max_scroll_ > 0.0f) {
    chip_scroll_x_ = std::clamp(chip_scroll_x_ - static_cast<float>(delta) * 0.5f, 0.0f, chip_max_scroll_);
    invalidate(false);
    return;
  }
  list_.on_wheel(static_cast<float>(delta));
  SetTimer(hwnd_, kTimerInertia, 16, nullptr);
}

void MainWindow::on_lbutton_down(float dip_x, float dip_y) {
  float w = d2d_.dip_width();
  if (dl_cancel_rc_.right > dl_cancel_rc_.left && dip_x >= dl_cancel_rc_.left && dip_x <= dl_cancel_rc_.right && dip_y >= dl_cancel_rc_.top && dip_y <= dl_cancel_rc_.bottom) {
    if (batch_dl_running_) {
      ++batch_dl_seq_;
      batch_dl_running_ = false;
      batch_dl_progress_ = 0.0f;
      batch_dl_status_.clear();
      batch_dl_cancel_->store(true);
      show_toast("已取消下载", false);
      invalidate(false);
      json::Value out; std::string err; MuzikoBridge::instance().invoke("cancel_downloads", {}, out, err);
    }
    return;
  }
  if (slow_cancel_rc_.right > slow_cancel_rc_.left && dip_x >= slow_cancel_rc_.left && dip_x <= slow_cancel_rc_.right && dip_y >= slow_cancel_rc_.top && dip_y <= slow_cancel_rc_.bottom) {
    ++req_gen_; set_tab_loading(active_tab_, false);
    board_loading_more_ = false; local_loading_more_ = false; sync_list_footer();
    if (list_.items().empty()) list_.set_empty_state(L"已取消加载", L"");
    invalidate(); return;
  }

  // 顶部按钮点击：搜索 + 右上角 ☰ 菜单
  if (dip_y >= 9.0f && dip_y <= 45.0f) {
    if (dip_x >= w - 54.0f && dip_x <= w - 18.0f) {
      POINT pt{static_cast<LONG>((w - 18.0f) * d2d_.dpi() / 96.0f),
               static_cast<LONG>(48.0f * d2d_.dpi() / 96.0f)};
      ClientToScreen(hwnd_, &pt);
      open_header_menu(pt);
      return;
    }
    bool is_narrow = (w < 720.0f);
    float search_w = is_narrow ? 56.0f : 72.0f;
    float search_right = w - 62.0f;
    if (dip_x >= search_right - search_w && dip_x <= search_right) {
      open_search_dialog();
      return;
    }
  }

  // 芯片栏点击（与 on_paint 共享缓存的 get_chips）
  if (overlay_ == OverlayMode::None && dip_y >= 54.0f && dip_y <= 82.0f && dip_x >= 18.0f && dip_x <= w - 18.0f) {
    const auto& chips = get_chips();
    int idx = hit_test_chip(chips, chip_scroll_x_, dip_x);
    if (idx >= 0) {
      float prev_scroll = chip_scroll_x_;
      ensure_chip_visible(idx);
      auto fn = chips[static_cast<size_t>(idx)].on_click;
      if (fn) fn(dip_x);
      if (chip_scroll_x_ != prev_scroll) invalidate(false);
      return;
    }
  }


  // Dock 栏点击
  auto dhit = dock_.hit_test(dip_x, dip_y);
  switch (dhit.action) {
    case DockHitAction::TabDiscover: switch_tab(MainTab::Discover); return;
    case DockHitAction::TabLibrary: switch_tab(MainTab::Library); return;
    case DockHitAction::TabPodcast: switch_tab(MainTab::Podcast); return;
    case DockHitAction::TabRadio: switch_tab(MainTab::Radio); return;
    case DockHitAction::TabMine: switch_tab(MainTab::Mine); return;
    case DockHitAction::ToggleFav:
      if (const auto* cur = player_.current_track()) toggle_track_favorite(*cur);
      return;
    case DockHitAction::Prev: player_.play_previous(); return;
    case DockHitAction::PlayPause:
      trigger_play_or_fallback();
      return;
    case DockHitAction::Next: player_.play_next(false); return;
    case DockHitAction::Seek:
      if (player_.duration() > 0.1) player_.seek(dhit.seek_ratio * player_.duration());
      return;
    case DockHitAction::OpenNowPlaying: {
      if (overlay_ == OverlayMode::Lyrics) {
        overlay_ = OverlayMode::None;
      } else {
        const TrackItem* tr = player_.current_track();
        bool has_cover = !player_.active_cover().empty() ||
                         (tr && (!tr->pic.empty() || (tr->kind == "library" && tr->has_cover)));
        bool can_lrc = tr && tr->kind != "radio" && tr->kind != "podcast";
        lyrics_in_cover_ = !has_cover && can_lrc;
        overlay_ = OverlayMode::Lyrics;
      }
      invalidate();
      return;
    }
    case DockHitAction::ToggleLyrics: {
      const TrackItem* tr = player_.current_track();
      if (!tr || tr->kind == "radio" || tr->kind == "podcast") return;
      if (overlay_ == OverlayMode::Lyrics) {
        overlay_ = OverlayMode::None;
      } else {
        lyrics_in_cover_ = true;
        overlay_ = OverlayMode::Lyrics;
      }
      invalidate();
      return;
    }
    case DockHitAction::ToggleQueue:
      if (overlay_ == OverlayMode::Queue) {
        overlay_ = OverlayMode::None;
        restore_or_reload_current_tab();
      } else {
        overlay_ = OverlayMode::Queue;
        list_.set_empty_state(L"暂无曲目", L"");
        set_list_items(user_store_.queue);
        invalidate();
      }
      return;
    case DockHitAction::CycleMode: player_.cycle_play_mode(); return;
    case DockHitAction::CycleSpeed: player_.cycle_speed(); return;
    case DockHitAction::CycleSleep: player_.cycle_sleep_timer(); return;
    case DockHitAction::ToggleMute: player_.toggle_mute(); return;
    case DockHitAction::SetVolume: player_.set_volume(dhit.seek_ratio); return;
    default: break;
  }

  // 播放/歌词覆盖层点击：窄屏封面↔歌词切换，歌词行点击跳转进度
  if (overlay_ == OverlayMode::Lyrics) {
    D2D1_RECT_F rc = list_.bounds();
    bool narrow = (w < 720.0f) || ((rc.right - rc.left) < 640.0f);
    if (dip_x >= rc.left && dip_x <= rc.right && dip_y >= rc.top && dip_y <= rc.bottom) {
      const TrackItem* tr = player_.current_track();
      bool can_lrc = tr && tr->kind != "radio" && tr->kind != "podcast";
      if (narrow && !lyrics_in_cover_) {
        if (!can_lrc) return;
        lyrics_in_cover_ = true;
        invalidate();
        return;
      }
      float lrc_left = narrow ? rc.left : (rc.left + 332.0f);
      const auto& lrc = player_.lyrics();
      if (!lrc.empty() && dip_x >= lrc_left && dip_y >= rc.top + 20.0f) {
        int start = compute_lyric_start(rc, lrc);
        int row = static_cast<int>((dip_y - (rc.top + 20.0f)) / 38.0f);
        int idx = start + row;
        if (idx >= 0 && idx < static_cast<int>(lrc.size())) {
          lyric_manual_until_ms_ = 0;
          player_.seek(lrc[static_cast<size_t>(idx)].time_sec);
          return;
        }
      }
      if (narrow && lyrics_in_cover_) {
        lyrics_in_cover_ = false;
        invalidate();
      }
    }
    return;
  }

  // 列表点击
  auto lhit = list_.hit_test(dip_x, dip_y);
  if (lhit.action == ListHitAction::EmptyAction) {
    if (active_tab_ == MainTab::Library && overlay_ == OverlayMode::None) {
      on_command(kCmdPickMusicDir);
    }
    return;
  }
  if (lhit.action == ListHitAction::FooterAction && overlay_ == OverlayMode::None) {
    if (active_tab_ == MainTab::Library) load_more_library();
    else if (active_tab_ == MainTab::Discover && search_query_.empty()) load_more_board();
    return;
  }
  if (lhit.index >= 0 && lhit.index < static_cast<int>(list_.items().size())) {
    const TrackItem& t = list_.items()[static_cast<size_t>(lhit.index)];
    if (lhit.action == ListHitAction::PlayCover) {
      if (t.kind == "podcast_feed") {
        open_podcast_feed({t.rid.empty() ? t.url : t.rid, t.title, t.category.empty() ? "播客" : t.category, t.url, t.pic, t.source}, false);
      } else if (t.kind == "playlist") {
        open_collection_item(t, false);
      } else {
        auto cur = player_.current_track();
        if (cur && cur->canonical_key() == t.canonical_key()) player_.toggle_play();
        else if (t.kind == "radio") { queue_sort_mode_.clear(); player_.play_list({t}, 0); }
        else if (player_.play_insert_next(t)) active_queue_title_.clear();
      }
    } else if (lhit.action == ListHitAction::RowAction) {
      if (overlay_ == OverlayMode::Queue) {
        if (active_playlist_key_.rfind("_local:", 0) == 0 && lhit.index < static_cast<int>(user_store_.queue.size())) {
          user_store_.remove_from_playlist(active_playlist_key_.substr(7), user_store_.queue[static_cast<size_t>(lhit.index)].canonical_key());
        }
        active_queue_title_.clear();
        player_.remove_from_queue(lhit.index);
        set_list_items(user_store_.queue, false);
        invalidate();
      } else {
        on_rbutton_up(dip_x, dip_y, true);
      }
    } else if (lhit.action == ListHitAction::PlayRow) {
      if (t.kind == "podcast_feed") {
        open_podcast_feed({t.rid.empty() ? t.url : t.rid, t.title, t.category.empty() ? "播客" : t.category, t.url, t.pic, t.source}, true);
      } else if (t.kind == "playlist") {
        open_collection_item(t, true);
      } else {
        auto cur = player_.current_track();
        if (cur && cur->canonical_key() == t.canonical_key()) {
          if (player_.is_playing() || player_.is_buffering()) {
            overlay_ = OverlayMode::Lyrics;
            invalidate();
          } else {
            player_.play();
          }
        } else {
          play_list_row(lhit.index);
        }
      }
    }
  }
}

void MainWindow::copy_to_clipboard(const std::string& utf8) {
  if (utf8.empty()) return;
  std::wstring w = utf8_to_wide(utf8);
  if (!OpenClipboard(hwnd_)) return;
  EmptyClipboard();
  size_t bytes = (w.size() + 1) * sizeof(wchar_t);
  HGLOBAL hmem = GlobalAlloc(GMEM_MOVEABLE, bytes);
  if (hmem) {
    void* dst = GlobalLock(hmem);
    if (dst) {
      wcscpy_s(static_cast<wchar_t*>(dst), w.size() + 1, w.c_str());
      GlobalUnlock(hmem);
      SetClipboardData(CF_UNICODETEXT, hmem);
    } else {
      GlobalFree(hmem);
    }
  }
  CloseClipboard();
  show_toast("已复制", false);
}

void MainWindow::show_track_info(const TrackItem& t) {
  std::string out;
  auto add = [&](const char* lbl, const std::string& val) {
    if (val.empty()) return;
    if (!out.empty()) out += "\r\n";
    out += lbl; out += ": "; out += val;
  };
  add("曲目标题", t.title);
  add("歌手频道", t.artist);
  add("所属专辑", t.album);
  std::string kind_lbl = t.kind == "library" ? "曲库" : (t.kind == "online" ? "发现" : (t.kind == "podcast" ? "播客" : (t.kind == "radio" ? "电台" : t.kind)));
  std::string src_lbl = t.source.empty() ? kind_lbl : (kind_lbl + " · " + provider_short_name(t.source) + " (" + t.source + ")");
  add("来源类型", src_lbl);
  add("曲目编号", t.rid);
  add("曲库目录", t.dir);
  add("会员标识", t.vip_tag);
  const TrackItem* cur = player_.current_track();
  bool is_cur = cur && cur->canonical_key() == t.canonical_key();
  std::string tech;
  auto push_tech = [&](const std::string& s) { if (s.empty()) return; if (!tech.empty()) tech += " · "; tech += s; };
  if (is_cur && t.kind == "online") push_tech(quality_label(user_store_.quality));
  if (!t.codec.empty()) {
    std::string up = t.codec;
    for (char& ch : up) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
    push_tech(up);
  }
  if (t.bitrate > 0) push_tech(std::to_string(t.bitrate) + " kbps");
  if (is_cur && player_.is_proxied()) push_tech("代理");
  add("音频参数", tech);
  add("曲目时长", t.duration);
  add("发布时间", t.pub_date);
  if (!t.country.empty()) add("国家地区", TrackItem::region_badge_name(t.country, t.kind == "radio"));
  add("所属分类", t.category);
  add("曲目标签", t.tags);
  add("本地路径", t.local_file());
  add("曲目地址", t.url);
  if (t.direct_url != t.url) add("直链地址", t.direct_url);
  if (t.raw_url != t.url && t.raw_url != t.direct_url) add("来源地址", t.raw_url);
  add("封面链接", t.pic);
  auto present = [this, out, t](const std::string& origin_url) {
    std::string body = out;
    if (!origin_url.empty() && origin_url != t.url && origin_url != t.direct_url && origin_url != t.raw_url) {
      if (!body.empty()) body += "\r\n";
      body += "原始地址: " + origin_url;
    }
    std::string ignored;
    if (dialogs::prompt_text(hwnd_, L"曲目详情", L"可自由选择复制单行，或点击「复制全部」", body, true, ignored, true, L"", L"", L"", L"复制全部", L"复制全部")) {
      copy_to_clipboard(body);
    }
  };
  if (is_cur && player_.is_proxied() && t.kind == "online" && !t.source.empty() && !t.rid.empty()) {
    if (track_info_loading_) return;
    track_info_loading_ = true;
    std::string src = t.source, rid = t.rid, qual = quality_to_raw(user_store_.quality);
    run_bg_task([this, present, src, rid, qual]() -> std::function<void()> {
      json::Object args{{"kind", "online"}, {"source", src}, {"rid", rid}, {"quality", qual}};
      json::Value res; std::string err;
      std::string origin;
      if (MuzikoBridge::instance().invoke("url", args, res, err)) origin = res.str("url");
      return [this, present, origin]() { track_info_loading_ = false; present(origin); };
    });
    return;
  }
  present("");
}

void MainWindow::on_rbutton_up(float dip_x, float dip_y, bool align_right) {
  if (overlay_ == OverlayMode::Lyrics) return;
  if (overlay_ == OverlayMode::None && dip_y >= 54.0f && dip_y <= 82.0f) return;
  auto lhit = list_.hit_test(dip_x, dip_y);
  if (lhit.index < 0 || lhit.index >= static_cast<int>(list_.items().size())) return;
  const TrackItem t = list_.items()[static_cast<size_t>(lhit.index)];
  POINT pt{};
  GetCursorPos(&pt);
  UINT pop_flags = TPM_RETURNCMD | TPM_RIGHTBUTTON | (align_right ? TPM_RIGHTALIGN : 0);
  HMENU menu = CreatePopupMenu();
  if (t.kind == "podcast_feed") {
    bool sub = user_store_.is_podcast_subscribed(t.url);
    AppendMenuW(menu, MF_STRING, 1, L"立即播放");
    if (summary_.can_write_library()) AppendMenuW(menu, MF_STRING, 4, L"下载频道");
    AppendMenuW(menu, MF_STRING, 2, sub ? L"取消订阅" : L"订阅频道");
    if (!t.url.empty()) AppendMenuW(menu, MF_STRING, 3, L"复制链接");
    SetForegroundWindow(hwnd_);
    int cmd = TrackPopupMenu(menu, pop_flags, pt.x, pt.y, 0, hwnd_, nullptr);
    DestroyMenu(menu);
    PodcastFeed feed{t.rid.empty() ? t.url : t.rid, t.title, t.category.empty() ? "播客" : t.category, t.url, t.pic, t.source};
    if (cmd == 1) open_podcast_feed(feed, false);
    else if (cmd == 4) {
      run_bg_task([this, fid = feed.id, furl = feed.url]() -> std::function<void()> {
        MuzikoClient cli; PodcastFeed dummy; std::vector<TrackItem> eps; std::string err;
        cli.fetch_podcast_episodes(fid, furl, dummy, eps, err);
        return [this, eps = std::move(eps), err]() mutable {
          if (!err.empty() || eps.empty()) show_toast(err.empty() ? "该播客暂无内容" : err, !err.empty());
          else start_batch_download(std::move(eps));
        };
      });
    } else if (cmd == 2) {
      bool added = user_store_.toggle_podcast_sub(feed);
      show_toast(added ? ("已订阅：" + feed.name) : ("已取消订阅：" + feed.name), false);
      if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::Podcast) load_mine();
      else invalidate();
    } else if (cmd == 3) copy_to_clipboard(t.url);
    return;
  }
  if (t.kind == "playlist") {
    bool is_libdir = (t.source == "_libdir");
    bool is_local = (t.source == "_local");
    const PlaylistInfo* local_pl = nullptr;
    if (is_local) {
      for (const auto& p : user_store_.playlists) if (p.id == t.rid) { local_pl = &p; break; }
    }
    AppendMenuW(menu, MF_STRING, 1, L"立即播放");
    if (is_libdir && !summary_.is_remote() && !summary_.root_dir.empty()) AppendMenuW(menu, MF_STRING, 5, L"打开目录");
    bool has_dl = !is_libdir && summary_.can_write_library() &&
        (!is_local || (local_pl && std::any_of(local_pl->items.begin(), local_pl->items.end(), [](const TrackItem& x) { return x.is_downloadable(); })));
    if (has_dl) AppendMenuW(menu, MF_STRING, 2, L"下载歌单");
    bool is_online_pl = !is_local && !is_libdir;
    if (is_online_pl) AppendMenuW(menu, MF_STRING, 15, L"存为歌单");
    auto exp_srcs = exportable_playlist_sources();
    if (is_online_pl) exp_srcs.erase(std::remove(exp_srcs.begin(), exp_srcs.end(), t.source), exp_srcs.end());
    bool can_push = !exporting_ && !exp_srcs.empty() &&
        ((local_pl && std::any_of(local_pl->items.begin(), local_pl->items.end(), [](const TrackItem& x) { return x.kind != "radio" && x.kind != "podcast"; })) ||
         (is_libdir && !is_podcast_dir(t.rid)) || is_online_pl);
    if (can_push) {
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      for (size_t i = 0; i < exp_srcs.size(); ++i) {
        AppendMenuW(menu, MF_STRING, static_cast<UINT_PTR>(20 + i), utf8_to_wide("推至" + provider_short_name(exp_srcs[i])).c_str());
      }
    }
    if (local_pl) {
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      AppendMenuW(menu, MF_STRING, 3, L"重新命名");
      AppendMenuW(menu, MF_STRING, 4, L"删除歌单");
    }
    SetForegroundWindow(hwnd_);
    int cmd = TrackPopupMenu(menu, pop_flags, pt.x, pt.y, 0, hwnd_, nullptr);
    DestroyMenu(menu);
    if (cmd == 1) {
      open_collection_item(t, false);
    } else if (cmd == 5 && is_libdir && !summary_.root_dir.empty()) {
      std::string p = (t.rid.empty() || t.rid == "." || t.rid == "*") ? summary_.root_dir : (summary_.root_dir + "\\" + t.rid);
      std::replace(p.begin(), p.end(), '/', '\\');
      ShellExecuteW(hwnd_, L"open", utf8_to_wide(p).c_str(), nullptr, nullptr, SW_SHOWNORMAL);
    } else if (cmd == 2) {
      std::string dl_dir = "歌单/" + (local_pl ? local_pl->name : t.title);
      if (local_pl) start_batch_download(local_pl->items, dl_dir);
      else {
        std::string src = t.source, id = t.rid;
        run_bg_task([this, src, id, dl_dir]() -> std::function<void()> {
          MuzikoClient cli; TrackItem pl; std::vector<TrackItem> tracks; std::string err;
          bool ok = cli.fetch_online_playlist_detail(src, id, "", 200, 0, pl, tracks, err);
          return [this, ok, tracks = std::move(tracks), err, dl_dir]() mutable {
            if (!ok || tracks.empty()) show_toast(err.empty() ? "该歌单暂无曲目" : err, !err.empty());
            else start_batch_download(tracks, dl_dir);
          };
        });
      }
    } else if (cmd == 3 && local_pl) {
      std::string next_name;
      if (dialogs::prompt_text(hwnd_, L"重新命名歌单", L"", local_pl->name, false, next_name, false, L"歌单名称") && !next_name.empty()) {
        if (!user_store_.rename_playlist(local_pl->id, next_name)) show_toast("已存在同名歌单", true);
        else load_mine();
      }
    } else if (cmd == 4 && local_pl) {
      if (dialogs::confirm_action(hwnd_, L"删除歌单", utf8_to_wide("确定删除歌单「" + local_pl->name + "」吗？"))) {
        user_store_.delete_playlist(local_pl->id);
        load_mine();
      }
    } else if (cmd == 15) {
      std::string src = t.source, id = t.rid, fb = t.title;
      show_toast("正在存为歌单…");
      run_bg_task([this, src, id, fb]() -> std::function<void()> {
        MuzikoClient cli; TrackItem pl; std::vector<TrackItem> tracks; std::string err;
        bool ok = cli.fetch_online_playlist_detail(src, id, "", 100, 0, pl, tracks, err);
        std::string name = !fb.empty() ? fb : (!pl.title.empty() ? pl.title : "自建歌单");
        return [this, ok, name, tracks = std::move(tracks), err]() mutable {
          if (!ok || tracks.empty()) { show_toast(err.empty() ? "该歌单暂无曲目" : err, !err.empty()); return; }
          std::string pid = user_store_.create_playlist(name);
          if (pid.empty()) { show_toast("已存在同名歌单", true); return; }
          user_store_.add_tracks_to_playlist(pid, tracks);
          if (active_tab_ == MainTab::Mine) load_mine(); else invalidate(true);
          show_toast("已存为歌单「" + name + "」（" + std::to_string(tracks.size()) + " 首）");
        };
      });
    } else if (cmd >= 20 && cmd < 20 + static_cast<int>(exp_srcs.size()) && can_push) {
      const auto& src = exp_srcs[static_cast<size_t>(cmd - 20)];
      if (is_libdir) export_playlist_async(src, "", {}, t.rid);
      else if (local_pl) export_playlist_async(src, local_pl->name, local_pl->items, "");
      else export_playlist_async(src, t.title, {}, "", t.source, t.rid);
    }
    return;
  }
  bool is_radio = (t.kind == "radio");
  bool fav = is_radio ? user_store_.is_radio_subscribed(t.canonical_key(), t.url) : user_store_.is_favorite(t.canonical_key());
  const wchar_t* fav_label = is_radio ? L"收藏电台" : L"加入收藏";
  AppendMenuW(menu, MF_STRING, 1, L"立即播放");
  if (overlay_ != OverlayMode::Queue && !is_radio) AppendMenuW(menu, MF_STRING, 2, L"下一首播");
  AppendMenuW(menu, MF_STRING, 3, fav ? L"取消收藏" : fav_label);
  HMENU pl_sub = nullptr;
  if (!is_radio) {
    if (user_store_.playlists.empty()) {
      AppendMenuW(menu, MF_STRING, 4, L"加入歌单");
    } else {
      pl_sub = CreatePopupMenu();
      for (size_t i = 0; i < user_store_.playlists.size() && i < 32; ++i) {
        AppendMenuW(pl_sub, MF_STRING, static_cast<UINT_PTR>(100 + i), utf8_to_wide(user_store_.playlists[i].name).c_str());
      }
      AppendMenuW(pl_sub, MF_SEPARATOR, 0, nullptr);
      AppendMenuW(pl_sub, MF_STRING, 4, L"新建歌单");
      AppendMenuW(menu, MF_POPUP, reinterpret_cast<UINT_PTR>(pl_sub), L"加入歌单");
    }
  }
  if (summary_.can_write_library() && t.is_downloadable()) AppendMenuW(menu, MF_STRING, 5, t.kind == "podcast" ? L"下载单集" : L"下载歌曲");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, 7, L"曲目详情");
  if (overlay_ == OverlayMode::Queue) {
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, 8, L"移出队列");
  } else if (summary_.can_write_library() && t.kind == "library" && !t.local_file().empty()) {
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, 10, L"从曲库删除");
  }
  SetForegroundWindow(hwnd_);
  int cmd = TrackPopupMenu(menu, pop_flags, pt.x, pt.y, 0, hwnd_, nullptr);
  DestroyMenu(menu);
  if (cmd == 1) {
    play_list_row(lhit.index);
  } else if (cmd == 2) {
    if (player_.enqueue_next(t)) active_queue_title_.clear(); invalidate();
  } else if (cmd == 3) {
    toggle_track_favorite(t);
  } else if (cmd == 4) {
    std::string name;
    if (dialogs::prompt_text(hwnd_, L"新建歌单并加入", L"", "", false, name, false, L"歌单名称") && !name.empty()) {
      std::string pl_id = user_store_.create_playlist(name);
      if (pl_id.empty()) { show_toast("已存在同名歌单", true); return; }
      user_store_.add_to_playlist(pl_id, t);
      show_toast("已加入歌单：" + name, false);
      if (active_tab_ == MainTab::Mine) load_mine();
    }
  } else if (cmd >= 100 && cmd < 132) {
    size_t pidx = static_cast<size_t>(cmd - 100);
    if (pidx < user_store_.playlists.size()) {
      user_store_.add_to_playlist(user_store_.playlists[pidx].id, t);
      show_toast("已加入歌单：" + user_store_.playlists[pidx].name, false);
      if (active_tab_ == MainTab::Mine) load_mine();
    }
  } else if (cmd == 5) {
    start_batch_download({t});
  } else if (cmd == 7) {
    show_track_info(t);
  } else if (cmd == 8) {
    if (active_playlist_key_.rfind("_local:", 0) == 0 && lhit.index < static_cast<int>(user_store_.queue.size())) {
      user_store_.remove_from_playlist(active_playlist_key_.substr(7), user_store_.queue[static_cast<size_t>(lhit.index)].canonical_key());
    }
    active_queue_title_.clear(); player_.remove_from_queue(lhit.index); set_list_items(user_store_.queue, false); invalidate();
  } else if (cmd == 10) {
    confirm_delete_local_track(t);
  }
}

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
  list_.set_empty_state(L"正在扫描曲库...", L"");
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
  bool same_tab = active_tab_ == tab;
  if (same_tab) {
    if (overlay_ != OverlayMode::None) {
      OverlayMode prev = overlay_;
      overlay_ = OverlayMode::None;
      if (prev == OverlayMode::Queue) restore_or_reload_current_tab();
      else invalidate();
      return;
    }
    if (list_.scroll_y() > 4.0f) {
      list_.scroll_to_top();
      tab_scroll_y_[static_cast<size_t>(tab)] = 0.0f;
      invalidate(false);
    }
    return;
  }
  tab_queries_[static_cast<size_t>(active_tab_)] = search_query_;
  tab_scroll_y_[static_cast<size_t>(active_tab_)] = list_.scroll_y();
  search_query_ = tab_queries_[static_cast<size_t>(tab)];
  active_tab_ = tab;
  if (tab != tab_loading_tab_ && !(tab == MainTab::Library && local_scanning_)) scan_bar_hide_ms_ = 0;
  chips_cached_ = false;
  chip_scroll_x_ = 0.0f;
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
  restore_or_reload_current_tab();
}

void MainWindow::restore_or_reload_current_tab() {
  if (active_tab_ != MainTab::Mine && (!tab_loaded(active_tab_) || (active_tab_ == MainTab::Library && (local_scanning_ || batch_dl_running_)))) {
    tab_scroll_y_[static_cast<size_t>(active_tab_)] = 0.0f;
    reload_current_tab();
    return;
  }
  ++req_gen_;
  board_loading_more_ = false;
  local_loading_more_ = false;
  set_tab_loading(tab_loading_tab_, false);
  list_.set_error("");
  list_.set_empty_state(L"暂无曲目", L"");
  switch (active_tab_) {
    case MainTab::Discover: set_list_items(discover_tracks_); break;
    case MainTab::Library:
      if (!summary_.is_remote() && search_query_.empty() && local_dir_filter_.empty())
        list_.set_empty_state(L"暂无本地音频", L"选择目录");
      else
        list_.set_empty_state(summary_.is_remote() ? L"远程曲库暂无音频" : L"没有匹配的曲目", L"");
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
  list_.set_empty_state(L"暂无曲目", L"");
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
    cloud_playlists_.erase(active_cloud_source_); load_cloud_playlists(active_cloud_source_, true); return;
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
  }
  run_bg_task([this, gen, q, src, pl_bid]() -> std::function<void()> {
    MuzikoClient cli;
    std::string err;
    if (!q.empty()) {
      std::vector<TrackItem> tracks;
      bool has_more = false;
      if (!pl_bid.empty()) {
        cli.fetch_board_tracks(pl_bid, 30, 0, tracks, has_more, err, q);
      } else {
        cli.search_online(src, q, 60, tracks, err);
      }
      return [this, gen, tracks = std::move(tracks), has_more, err]() mutable {
        if (gen != req_gen_) return;
        set_tab_loading(MainTab::Discover, false);
        if (!err.empty()) show_toast(err, true);
        board_offset_ = static_cast<int>(tracks.size());
        board_has_more_ = has_more && board_offset_ < 500;
        discover_tracks_ = std::move(tracks);
        tab_loaded(MainTab::Discover) = err.empty() || !discover_tracks_.empty();
        set_list_items(discover_tracks_);
        invalidate();
      };
    }
    BoardsResult boot;
    cli.fetch_boards_with_first(30, boot, err);
    std::string bid;
    if (!src.empty()) {
      for (const auto& b : boot.boards) {
        if (b.source == src) { bid = b.id; break; }
      }
    }
    if (bid.empty()) {
      bid = !boot.first_board_id.empty() ? boot.first_board_id : (boot.boards.empty() ? "" : boot.boards[0].id);
    }
    if ((boot.first_board_id != bid || boot.tracks.empty()) && !bid.empty()) {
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
      list_.set_error((!err.empty() && tracks.empty()) ? ("加载失败：" + err) : "");
      if (!err.empty() && !tracks.empty()) show_toast(err, true);
      discover_tracks_ = std::move(tracks);
      tab_loaded(MainTab::Discover) = err.empty() || !discover_tracks_.empty();
      set_list_items(discover_tracks_);
      invalidate();
    };
  });
}

static std::vector<TrackItem> dedup_append(std::vector<TrackItem>& dst, std::vector<TrackItem>& src) {
  std::unordered_set<std::string> seen;
  seen.reserve(dst.size());
  for (const auto& t : dst) seen.insert(t.canonical_key());
  std::vector<TrackItem> fresh;
  for (auto& t : src) if (seen.insert(t.canonical_key()).second) fresh.push_back(std::move(t));
  if (!fresh.empty()) dst.insert(dst.end(), fresh.begin(), fresh.end());
  return fresh;
}

void MainWindow::sync_list_footer() {
  bool is_queue = (overlay_ == OverlayMode::Queue);
  if (!is_queue && active_tab_ == MainTab::Discover && search_query_.empty() && board_has_more_ && !discover_tracks_.empty()) {
    list_.set_footer(board_loading_more_ ? L"加载中..." : L"加载更多", board_loading_more_);
  } else if (!is_queue && active_tab_ == MainTab::Library && local_has_more_ && !local_tracks_.empty()) {
    int rem = (std::max)(1, local_total_ - local_offset_);
    list_.set_footer(local_loading_more_ ? L"加载中..." : (L"加载更多（剩余 " + std::to_wstring(rem) + L" 首）"), local_loading_more_);
  } else {
    list_.set_footer(L"", false);
  }
}

void MainWindow::load_more_board() {
  if (active_board_id_.empty() || board_loading_more_ || !board_has_more_ || board_offset_ >= 500) return;
  board_loading_more_ = true;
  sync_list_footer();
  invalidate();
  uint32_t gen = req_gen_.load();
  std::string bid = active_board_id_;
  int off = board_offset_;
  run_bg_task([this, gen, bid, off]() -> std::function<void()> {
    MuzikoClient cli;
    std::vector<TrackItem> more;
    bool has_more = false;
    std::string err;
    cli.fetch_board_tracks(bid, 30, off, more, has_more, err);
    return [this, gen, has_more, more = std::move(more), err = std::move(err)]() mutable {
      if (gen != req_gen_) return;
      board_loading_more_ = false;
      if (!err.empty()) { sync_list_footer(); show_toast("加载失败：" + err, true); invalidate(); return; }
      board_offset_ += static_cast<int>(more.size());
      board_has_more_ = has_more && !more.empty() && board_offset_ < 500;
      auto fresh = dedup_append(discover_tracks_, more);
      append_list_items(std::move(fresh));
      invalidate();
    };
  });
}

void MainWindow::load_library(const std::string& q, const std::string& dir) {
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
        list_.set_empty_state(L"暂无曲目", L"");
        show_toast(err, true);
        return;
      }
      if (page.has_transfer) {
        search_query_.clear();
        apply_transfer_imported(page.transfer.kind, page.transfer.vips, page.transfer.has_vips);
        if (page.transfer.kind != "sources") load_library();
        return;
      }
      local_dirs_ = std::move(page.dirs);
      local_dir_counts_ = std::move(page.dir_counts);
      local_scanning_ = page.scanning;
      if (local_scanning_) next_scan_poll_ms_ = GetTickCount64() + 800;
      sync_scan_bar(local_scanning_);
      if (local_scanning_) {
        list_.set_empty_state(L"正在扫描曲库...", L"");
      } else if (!summary_.is_remote() && q.empty() && dir.empty()) {
        list_.set_empty_state(L"暂无本地音频", L"选择目录");
      } else {
        list_.set_empty_state(summary_.is_remote() ? L"远程曲库暂无音频" : L"没有匹配的曲目", L"");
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
      if (!err.empty()) { sync_list_footer(); show_toast("加载失败：" + err, true); invalidate(); return; }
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
  std::vector<TrackItem> rows;
  rows.reserve(feeds_.size());
  for (const auto& f : feeds_) rows.push_back(feed_to_row(f));
  set_list_items(std::move(rows));
  invalidate();
}

void MainWindow::open_podcast_feed(const PodcastFeed& f, bool open_queue) {
  const auto* cur = player_.current_track();
  if (cur && cur->kind == "podcast" && !cur->feed_url.empty() && cur->feed_url == f.url && user_store_.queue.size() > 1 &&
      std::all_of(user_store_.queue.begin(), user_store_.queue.end(), [&](const TrackItem& it) { return it.kind == "podcast" && it.feed_url == f.url; })) {
    if (open_queue) {
      overlay_ = OverlayMode::Queue;
      list_.set_empty_state(L"暂无曲目", L"");
      set_list_items(user_store_.queue);
      invalidate();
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
    else if (!user_store_.podcast_fav_episodes.empty()) { active_playlist_key_.clear(); active_queue_title_.clear(); queue_sort_mode_.clear(); player_.play_list(user_store_.podcast_fav_episodes, 0); }
    else show_toast("暂无可播放内容", false);
    return;
  }
  if (list_.items().empty()) { show_toast("暂无可播放内容", false); return; }
  const auto& first = list_.items()[0];
  if (first.kind == "podcast_feed") {
    load_podcast_episodes({first.rid.empty() ? first.url : first.rid, first.title,
                           first.category.empty() ? "播客" : first.category, first.url, first.pic, first.source},
                          true);
  } else {
    active_playlist_key_.clear(); active_queue_title_.clear(); queue_sort_mode_.clear();
    if (first.kind == "radio") player_.play_list({first}, 0);
    else player_.play_list(list_.items(), 0);
  }
}

void MainWindow::toggle_track_favorite(const TrackItem& t) {
  if (t.kind == "radio") {
    bool added = user_store_.toggle_radio_sub(t);
    show_toast(added ? "已收藏电台" : "已取消电台收藏", false);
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
        show_toast("该播客暂无内容，已隐藏", false);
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
      active_playlist_key_.clear(); active_queue_title_.clear(); queue_sort_mode_.clear();
      player_.play_list(eps, start_idx >= 0 ? start_idx : 0);
      if (open_queue) {
        overlay_ = OverlayMode::Queue;
        list_.set_empty_state(L"暂无曲目", L"");
        set_list_items(user_store_.queue);
        invalidate();
      }
    };
  });
}

void MainWindow::load_podcasts() {
  if (active_tab_ == MainTab::Podcast) search_query_.clear();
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
      list_.set_error((!err.empty() && feeds_.empty()) ? ("加载失败：" + err) : "");
      if (!err.empty() && !feeds_.empty()) show_toast(err, true);
      tab_loaded(MainTab::Podcast) = err.empty() || !feeds_.empty();
      apply_podcast_filter();
    };
  });
}

void MainWindow::apply_radio_filter() {
  if (summary_.feed_is_remote("radio", user_store_.radio_source) || active_radio_cat_.empty()) {
    set_list_items(radio_all_stations_);
  } else {
    std::vector<TrackItem> filtered;
    for (const auto& s : radio_all_stations_) {
      std::string cat = s.category.empty() ? "综合" : s.category;
      if (cat == active_radio_cat_) filtered.push_back(s);
    }
    set_list_items(std::move(filtered));
  }
  invalidate();
}

void MainWindow::load_radios() {
  if (active_tab_ == MainTab::Radio) search_query_.clear();
  uint32_t gen = ++req_gen_;
  tab_loaded(MainTab::Radio) = false;
  set_tab_loading(MainTab::Radio, true);
  std::string src = user_store_.radio_source;
  bool is_remote = summary_.feed_is_remote("radio", src);
  std::string radio_region_id = summary_.feed_region_id("radio");
  bool is_region = !radio_region_id.empty() && src == radio_region_id;
  std::string board = (is_region && active_radio_board_.empty()) ? "hot" : active_radio_board_;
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
        if (!err.empty()) show_toast(err, true);
        if (!res.boards.empty()) {
          radio_boards_ = std::move(res.boards);
          if (active_radio_board_.empty()) {
            active_radio_board_ = radio_boards_[0].id;
          }
        }
        if (is_region && !res.countries.empty()) radio_countries_ = std::move(res.countries);
        radio_all_stations_ = std::move(res.stations);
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
      if (!err.empty()) show_toast(err, true);
      radio_all_stations_ = std::move(items);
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
  if (src.empty() || summary_.read_only) return;
  run_bg_task([this, src, refresh]() -> std::function<void()> {
    MuzikoClient cli; std::vector<TrackItem> list; bool has_more = false; std::string err;
    bool ok = cli.fetch_online_playlists(src, "", true, 50, 0, list, has_more, err, refresh);
    return [this, src, ok, err = std::move(err), list = std::move(list)]() mutable {
      cloud_playlists_[src] = std::move(list);
      if (!ok && !err.empty()) show_toast(err, true);
      if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::CloudPlaylists && active_cloud_source_ == src) load_mine();
    };
  });
}

void MainWindow::open_collection_item(const TrackItem& item, bool open_queue) {
  std::string pl_key = item.source + ":" + item.rid;
  if (pl_key != ":" && active_playlist_key_ == pl_key && !user_store_.queue.empty()) {
    if (open_queue) { overlay_ = OverlayMode::Queue; set_list_items(user_store_.queue, false); invalidate(); }
    else { player_.toggle_play(); }
    return;
  }
  if (item.source == "_local") {
    for (const auto& pl : user_store_.playlists) {
      if (pl.id == item.rid) {
        if (pl.items.empty()) { show_toast("歌单还是空的", false); return; }
        auto items = pl.items;
        sort_tracks_range(items.begin(), items.end(), user_store_.sort);
        player_.play_list(items, 0);
        active_playlist_key_ = pl_key;
        active_queue_title_ = pl.name;
        queue_sort_mode_.clear();
        if (open_queue) { overlay_ = OverlayMode::Queue; set_list_items(user_store_.queue, false); invalidate(); }
        return;
      }
    }
    return;
  }
  std::string src = item.source, id = item.rid, fallback_title = item.title, sort = user_store_.sort;
  run_bg_task([this, src, id, pl_key, fallback_title, open_queue, sort]() -> std::function<void()> {
    MuzikoClient cli; TrackItem pl; std::vector<TrackItem> tracks; std::string err;
    bool ok = cli.fetch_online_playlist_detail(src, id, "", 100, 0, pl, tracks, err);
    std::string q_title = !fallback_title.empty() ? fallback_title : pl.title;
    return [this, ok, pl_key, q_title, tracks = std::move(tracks), err, open_queue, sort]() mutable {
      if (!ok || tracks.empty()) { show_toast(err.empty() ? "该歌单暂无曲目" : err, !err.empty()); return; }
      sort_tracks_range(tracks.begin(), tracks.end(), sort);
      player_.play_list(tracks, 0);
      active_playlist_key_ = pl_key;
      active_queue_title_ = q_title;
      queue_sort_mode_.clear();
      if (open_queue) { overlay_ = OverlayMode::Queue; set_list_items(user_store_.queue, false); invalidate(); }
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

void MainWindow::open_header_menu(POINT pt) {
  HMENU menu = CreatePopupMenu();
  bool has_top = false;
  std::vector<TrackItem> playable;
  std::vector<std::string> exp;
  std::string cur_dir = local_dir_filter_.empty() ? "*" : local_dir_filter_;
  bool can_push_lib = false;
  if (overlay_ == OverlayMode::Lyrics) {
    const TrackItem* cur_tr = player_.current_track();
    if (cur_tr) {
      AppendMenuW(menu, MF_STRING, 120, L"曲目详情"); has_top = true;
      if (summary_.can_write_library()) {
        if (cur_tr->is_downloadable()) AppendMenuW(menu, MF_STRING | (batch_dl_running_ ? MF_GRAYED : 0), 121, L"下载歌曲");
        else if (cur_tr->kind == "library" && !cur_tr->local_file().empty()) AppendMenuW(menu, MF_STRING, 122, L"删除曲目");
      }
    }
  } else if (overlay_ == OverlayMode::Queue) {
    if (!user_store_.queue.empty()) {
      bool is_pod_q = std::any_of(user_store_.queue.begin(), user_store_.queue.end(), [](const TrackItem& x) { return x.kind == "podcast"; });
      bool has_music = std::any_of(user_store_.queue.begin(), user_store_.queue.end(), [](const TrackItem& x) { return x.kind != "radio" && x.kind != "podcast"; });
      bool has_dl = summary_.can_write_library() && std::any_of(user_store_.queue.begin(), user_store_.queue.end(), [](const TrackItem& x) { return x.is_downloadable(); });
      if (!is_pod_q && has_music) { AppendMenuW(menu, MF_STRING, 130, L"存为歌单"); has_top = true; }
      if (has_dl) { AppendMenuW(menu, MF_STRING | (batch_dl_running_ ? MF_GRAYED : 0), 131, L"下载全部"); has_top = true; }
      if (user_store_.queue.size() >= 2) {
        if (has_top) AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        AppendMenuW(menu, MF_STRING, 132, L"打乱队列");
        AppendMenuW(menu, MF_STRING, 134, sort_label_w(queue_sort_mode_));
        has_top = true;
      }
      if (has_top) AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      AppendMenuW(menu, MF_STRING, 133, L"清空队列"); has_top = true;
    }
  } else {
    if (active_tab_ == MainTab::Discover || active_tab_ == MainTab::Library ||
        (active_tab_ == MainTab::Mine && (mine_sub_ == MineSubTab::Favorites || mine_sub_ == MineSubTab::History ||
         (mine_sub_ == MineSubTab::Podcast && user_store_.podcast_subs.empty())))) {
      for (const auto& t : list_.items()) {
        if (t.kind != "playlist" && t.kind != "podcast_feed" && t.kind != "radio") playable.push_back(t);
      }
    }
    bool is_cloud = (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::CloudPlaylists && !active_cloud_source_.empty());
    bool has_all_lib = (active_tab_ == MainTab::Library && cur_dir == "*" && !list_.items().empty());
    if (!playable.empty() || has_all_lib) { AppendMenuW(menu, MF_STRING, 100, L"播放全部"); has_top = true; }
    else if ((active_tab_ == MainTab::Podcast || active_tab_ == MainTab::Radio) && list_.items().size() > 1) { AppendMenuW(menu, MF_STRING, 108, L"随机播放"); has_top = true; }
    bool can_dl = summary_.can_write_library() &&
        ((active_tab_ == MainTab::Discover) ||
         (active_tab_ == MainTab::Mine && mine_sub_ != MineSubTab::Radio && mine_sub_ != MineSubTab::LocalPlaylists && mine_sub_ != MineSubTab::CloudPlaylists)) &&
        list_.has_downloadable();
    if (can_dl) { AppendMenuW(menu, MF_STRING | (batch_dl_running_ ? MF_GRAYED : 0), 101, L"下载全部"); has_top = true; }
    if (active_tab_ != MainTab::Mine || is_cloud) { AppendMenuW(menu, MF_STRING, 102, L"刷新列表"); has_top = true; }
    if (active_tab_ == MainTab::Library && !summary_.is_remote() && !summary_.root_dir.empty()) { AppendMenuW(menu, MF_STRING, 103, L"打开目录"); has_top = true; }
    else if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::LocalPlaylists) { AppendMenuW(menu, MF_STRING, 104, L"新建歌单"); has_top = true; }
    if (active_tab_ == MainTab::Library || active_tab_ == MainTab::Mine) {
      AppendMenuW(menu, MF_STRING, 107, sort_label_w(user_store_.sort)); has_top = true;
    }
    if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::History && !user_store_.history.empty()) {
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      AppendMenuW(menu, MF_STRING, 106, L"清空历史"); has_top = true;
    }
    can_push_lib = (active_tab_ == MainTab::Library && (!playable.empty() || has_all_lib) && !is_podcast_dir(cur_dir));
    bool can_push_fav = (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::Favorites &&
        std::any_of(user_store_.favorites.begin(), user_store_.favorites.end(), [](const TrackItem& x) { return x.kind != "radio" && x.kind != "podcast"; }));
    if (!exporting_ && (can_push_lib || can_push_fav)) exp = exportable_playlist_sources();
    if (!exp.empty()) {
      if (has_top) AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      for (size_t i = 0; i < exp.size(); ++i) AppendMenuW(menu, MF_STRING, static_cast<UINT_PTR>(200 + i), utf8_to_wide("推至" + provider_short_name(exp[i])).c_str());
      has_top = true;
    }
  }
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, static_cast<UINT_PTR>(kCmdAbout), L"偏好设置");
  SetForegroundWindow(hwnd_);
  int cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTALIGN | TPM_RIGHTBUTTON, pt.x, pt.y, 0, hwnd_, nullptr);
  DestroyMenu(menu);
  if (cmd <= 0) return;
  if (cmd == 100 && (!playable.empty() || (active_tab_ == MainTab::Library && cur_dir == "*" && !list_.items().empty()))) {
    if (playable.empty()) {
      TrackItem lib_all; lib_all.kind = "playlist"; lib_all.source = "_libdir"; lib_all.rid = "*"; lib_all.title = "曲库";
      open_collection_item(lib_all, false);
    } else {
      active_playlist_key_.clear(); active_queue_title_.clear(); queue_sort_mode_.clear();
      if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::History) {
        if (playable[0].kind == "podcast") player_.play_list({playable[0]}, 0);
        else {
          std::vector<TrackItem> music;
          for (const auto& t : playable) if (t.kind != "podcast") music.push_back(t);
          if (!music.empty()) player_.play_list(music, 0);
        }
      } else player_.play_list(playable, 0);
    }
  } else if (cmd == 101 && !batch_dl_running_) {
    std::string dir;
    if (active_tab_ == MainTab::Discover && search_query_.empty()) {
      for (const auto& b : boards_) if (b.id == active_board_id_) { dir = "榜单/" + b.name; break; }
    } else if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::Favorites) dir = "歌单/音乐收藏";
    start_batch_download(list_.items(), dir);
  } else if (cmd == 102) {
    refresh_current_tab();
  } else if (cmd == 108 && list_.items().size() > 1) {
    const auto& t = list_.items()[static_cast<size_t>(GetTickCount64()) % list_.items().size()];
    if (active_tab_ == MainTab::Podcast) open_podcast_feed({t.rid.empty() ? t.url : t.rid, t.title, t.category.empty() ? "播客" : t.category, t.url, t.pic, t.source}, false);
    else player_.play_list({t}, 0);
  } else if (cmd == 103 && !summary_.root_dir.empty()) {
    std::string p = (local_dir_filter_.empty() || local_dir_filter_ == ".") ? summary_.root_dir : (summary_.root_dir + "\\" + local_dir_filter_);
    std::replace(p.begin(), p.end(), '/', '\\');
    ShellExecuteW(hwnd_, L"open", utf8_to_wide(p).c_str(), nullptr, nullptr, SW_SHOWNORMAL);
  } else if (cmd == 104) {
    on_command(kCmdNewPlaylist);
  } else if (cmd == 106 && MessageBoxW(hwnd_, L"确定清空最近播放记录？此操作不可撤销。", L"清空最近播放", MB_OKCANCEL | MB_ICONWARNING) == IDOK) {
    user_store_.clear_history(); load_mine(); show_toast("已清空最近播放");
  } else if (cmd == 107) {
    user_store_.sort = next_sort_mode(user_store_.sort);
    user_store_.save();
    active_playlist_key_.clear();
    local_tracks_ = raw_local_tracks_;
    sort_local_items(local_tracks_, user_store_.sort);
    if (active_tab_ == MainTab::Library) { set_list_items(local_tracks_); invalidate(); }
    else if (active_tab_ == MainTab::Mine) load_mine();
  } else if (cmd == 120) {
    if (const auto* t = player_.current_track()) show_track_info(*t);
  } else if (cmd == 121 && !batch_dl_running_) {
    if (const auto* t = player_.current_track()) start_batch_download({*t});
  } else if (cmd == 122) {
    if (const auto* t = player_.current_track()) confirm_delete_local_track(*t);
  } else if (cmd == 130) {
    std::vector<TrackItem> music;
    for (const auto& x : user_store_.queue) if (x.kind != "radio" && x.kind != "podcast") music.push_back(x);
    if (music.empty()) return;
    std::string name;
    if (dialogs::prompt_text(hwnd_, L"存为歌单", L"", active_queue_title_, false, name, false, L"歌单名称") && !name.empty()) {
      std::string pid = user_store_.create_playlist(name);
      if (pid.empty()) { show_toast("已存在同名歌单", true); return; }
      user_store_.add_tracks_to_playlist(pid, music);
      if (active_tab_ == MainTab::Mine) load_mine(); else invalidate(true);
      show_toast("已存为歌单「" + name + "」（" + std::to_string(music.size()) + " 首）");
    }
  } else if (cmd == 131 && !batch_dl_running_) {
    start_batch_download(user_store_.queue);
  } else if (cmd == 132 && user_store_.queue.size() >= 2) {
    queue_sort_mode_.clear(); player_.shuffle_queue(); set_list_items(user_store_.queue); show_toast("已随机打乱待播队列");
  } else if (cmd == 134 && user_store_.queue.size() >= 2) {
    queue_sort_mode_ = next_sort_mode(queue_sort_mode_, false);
    sort_tracks_range(user_store_.queue.begin(), user_store_.queue.end(), queue_sort_mode_, &user_store_.queue_index);
    active_playlist_key_.clear(); active_queue_title_.clear(); user_store_.save_queue(); set_list_items(user_store_.queue);
    show_toast(std::string("队列已按") + (queue_sort_mode_.starts_with("artist") ? "歌手" : "标题") + (queue_sort_mode_.ends_with("_desc") ? "降序" : "升序"));
  } else if (cmd == 133) {
    active_playlist_key_.clear(); active_queue_title_.clear(); queue_sort_mode_.clear(); player_.clear_queue(); set_list_items(user_store_.queue); show_toast("已清空播放队列");
  } else if (cmd >= 200 && cmd < 200 + static_cast<int>(exp.size())) {
    const auto& s = exp[static_cast<size_t>(cmd - 200)];
    if (can_push_lib) export_playlist_async(s, "", {}, cur_dir);
    else export_playlist_async(s, "音乐收藏", user_store_.favorites, "");
  } else {
    on_command(static_cast<WORD>(cmd));
  }
}


void MainWindow::export_playlist_async(const std::string& target_source, const std::string& name,
                                       const std::vector<TrackItem>& tracks, const std::string& dir,
                                       const std::string& from_source, const std::string& from_id) {
  if (exporting_) return;
  exporting_ = true;
  std::string sl = provider_short_name(target_source);
  show_toast("正在推至" + sl + "…", false, true);
  auto done = std::make_shared<std::atomic<bool>>(false);
  run_bg_task([this, g = gate_, target_source, done]() -> std::function<void()> {
    std::string last;
    MuzikoClient cli;
    while (!done->load() && g->alive.load()) {
      std::this_thread::sleep_for(std::chrono::milliseconds(800));
      if (done->load() || !g->alive.load()) break;
      std::string prog = cli.fetch_export_progress(target_source, "zh");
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
    bool ok = cli.export_playlist(target_source, name, tracks, msg, err, dir, "zh", from_source, from_id);
    done->store(true);
    return [this, ok, target_source, sl, msg = std::move(msg), err]() {
      exporting_ = false;
      if (ok) cloud_playlists_.erase(target_source);
      show_toast(ok ? (msg.empty() ? ("已推至" + sl) : msg) : ("推送失败：" + err), !ok, true);
    };
  });
}

void MainWindow::load_mine() {
  bool has_pod = !user_store_.podcast_subs.empty() || !user_store_.podcast_fav_episodes.empty();
  auto csrcs = logged_in_cloud_playlist_sources();
  if ((mine_sub_ == MineSubTab::CloudPlaylists && std::find(csrcs.begin(), csrcs.end(), active_cloud_source_) == csrcs.end()) ||
      (mine_sub_ == MineSubTab::Podcast && (enabled_podcast_sources_.empty() || !has_pod)) ||
      (mine_sub_ == MineSubTab::Radio && (enabled_radio_sources_.empty() || user_store_.radio_subs.empty()))) {
    mine_sub_ = MineSubTab::History;
    user_store_.mine_tab = "hist";
  }
  std::vector<TrackItem> rows;
  if (mine_sub_ == MineSubTab::LocalPlaylists) {
    for (const auto& pl : user_store_.playlists) {
      TrackItem row; row.kind = "playlist"; row.source = "_local"; row.rid = pl.id;
      row.title = pl.name;
      row.artist = pl.items.empty() ? "空歌单" : (std::to_string(pl.items.size()) + " 首");
      for (const auto& it : pl.items) if (!it.pic.empty()) { row.pic = it.pic; break; }
      rows.push_back(std::move(row));
    }
  } else if (mine_sub_ == MineSubTab::CloudPlaylists) {
    auto cit = cloud_playlists_.find(active_cloud_source_);
    if (cit != cloud_playlists_.end()) rows = cit->second;
    else if (!active_cloud_source_.empty()) load_cloud_playlists(active_cloud_source_);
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
    list_.set_empty_state((mine_sub_ == MineSubTab::LocalPlaylists || mine_sub_ == MineSubTab::CloudPlaylists) ? L"没有匹配的歌单" : L"没有匹配的曲目", L"");
  } else if (mine_sub_ == MineSubTab::LocalPlaylists) {
    list_.set_empty_state(L"暂无自建歌单，点击右上角菜单「新建歌单」即可创建", L"");
  } else if (mine_sub_ == MineSubTab::CloudPlaylists) {
    list_.set_empty_state(L"暂无云端歌单", L"");
  } else {
    list_.set_empty_state(L"暂无曲目", L"");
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
  mine_sub_ = sub;
  std::string key = "fav";
  if (sub == MineSubTab::Podcast) key = "podcast";
  else if (sub == MineSubTab::Radio) key = "radio";
  else if (sub == MineSubTab::History) key = "hist";
  else if (sub == MineSubTab::LocalPlaylists) key = "localpls";
  if (user_store_.mine_tab != key) {
    user_store_.mine_tab = key;
    user_store_.save();
  }
  load_mine();
}

void MainWindow::open_search_dialog() {
  std::wstring hint = L"输入搜索内容；留空恢复默认";
  std::wstring placeholder = (active_tab_ == MainTab::Podcast)
                                 ? L"播客或链接"
                                 : (active_tab_ == MainTab::Radio
                                        ? L"电台或链接"
                                        : (active_tab_ == MainTab::Library
                                               ? L"歌曲、歌手或音源"
                                               : (active_tab_ == MainTab::Mine ? L"筛选当前列表" : L"歌曲或歌手")));
  const auto& hist = (active_tab_ == MainTab::Podcast)
                         ? user_store_.podcast_history
                         : (active_tab_ == MainTab::Radio ? user_store_.radio_history
                                                          : user_store_.search_history);
  if (active_tab_ != MainTab::Mine && !hist.empty()) {
    hint += L"｜最近：";
    for (size_t i = 0; i < hist.size() && i < 4; ++i) {
      if (i > 0) hint += L"、";
      hint += utf8_to_wide(hist[i]);
    }
  }
  std::string out;
  if (!dialogs::prompt_text(hwnd_, active_tab_ == MainTab::Mine ? L"筛选当前列表" : L"搜索音乐 / 播客 / 电台", hint, search_query_, false, out, true, placeholder)) {
    return;
  }
  overlay_ = OverlayMode::None;

  bool has_url = out.find("http://") != std::string::npos || out.find("https://") != std::string::npos;
  search_query_ = ((active_tab_ == MainTab::Podcast || active_tab_ == MainTab::Radio) && has_url) ? "" : out;
  if (!out.empty() && !has_url) {
    if (active_tab_ == MainTab::Podcast) user_store_.record_podcast_search(out);
    else if (active_tab_ == MainTab::Radio) user_store_.record_radio_search(out);
    else if (active_tab_ != MainTab::Library && active_tab_ != MainTab::Mine) user_store_.record_search(out);
  }

  if (active_tab_ == MainTab::Library) {
    load_library(search_query_, local_dir_filter_);
  } else if (active_tab_ == MainTab::Podcast) {
    if (out.empty()) {
      load_podcasts();
      return;
    }
    uint32_t gen = ++req_gen_;
    set_tab_loading(MainTab::Podcast, true);
    std::string country = user_store_.podcast_country;
    run_bg_task([this, gen, out, country]() -> std::function<void()> {
      MuzikoClient cli;
      PodcastResolveResult res;
      std::string err;
      bool ok = cli.resolve_podcast_input(out, 24, country, res, err);
      return [this, gen, ok, res = std::move(res), err]() mutable {
        if (gen != req_gen_) return;
        set_tab_loading(MainTab::Podcast, false);
        if (!ok) { show_toast(err, true); return; }
        if (res.mode == "list") {
          for (const auto& f : res.list) user_store_.add_podcast_sub(f);
          load_podcasts();
          show_toast("已导入 " + std::to_string(res.list.size()) + " 个播客源", false);
          return;
        }
        if (res.mode == "single" && res.has_feed) {
          user_store_.add_podcast_sub(res.feed);
          show_toast("已订阅：" + res.feed.name, false);
          open_podcast_feed(res.feed, true);
          return;
        }
        if (res.list.empty()) { show_toast("未找到匹配的播客节目", false); return; }
        feeds_ = std::move(res.list);
        tab_loaded(MainTab::Podcast) = true;
        apply_podcast_filter();
      };
    });
  } else if (active_tab_ == MainTab::Radio) {
    std::string radio_region_id = summary_.feed_region_id("radio");
    bool is_non_region_remote = summary_.feed_is_remote("radio", user_store_.radio_source) && user_store_.radio_source != radio_region_id;
    if (out.empty()) {
      load_radios();
    } else if (!has_url && is_non_region_remote) {
      auto to_lower = [](std::string s) {
        for (char& ch : s) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
        return s;
      };
      std::string kw = to_lower(out);
      std::vector<TrackItem> filtered;
      for (const auto& st : radio_all_stations_) {
        if (to_lower(st.title).find(kw) != std::string::npos ||
            to_lower(st.category).find(kw) != std::string::npos ||
            to_lower(st.tags).find(kw) != std::string::npos) {
          filtered.push_back(st);
        }
      }
      set_list_items(std::move(filtered));
      invalidate();
    } else {
      uint32_t gen = ++req_gen_;
      set_tab_loading(MainTab::Radio, true);
      std::string country = user_store_.radio_country;
      run_bg_task([this, gen, out, country, radio_region_id]() -> std::function<void()> {
        MuzikoClient cli;
        RadioResolveResult res;
        std::string err;
        bool ok = cli.resolve_radio_input(out, 40, country, res, err);
        if (res.mode == "search") {
          for (auto& st : res.list) {
            if (st.source.empty()) st.source = radio_region_id;
            if (st.country.empty()) st.country = country;
          }
        }
        return [this, gen, ok, res = std::move(res), err]() mutable {
          if (gen != req_gen_) return;
          set_tab_loading(MainTab::Radio, false);
          if (!ok) { show_toast(err, true); return; }
          if (res.mode == "list") {
            int added = 0;
            for (const auto& st : res.list) {
              if (!user_store_.is_radio_subscribed(st.canonical_key(), st.url)) {
                user_store_.toggle_radio_sub(st);
                ++added;
              }
            }
            load_radios();
            show_toast("已导入 " + std::to_string(added) + " 个电台", false);
            return;
          }
          if (res.mode == "single" && !res.list.empty()) {
            const auto& st = res.list[0];
            if (!user_store_.is_radio_subscribed(st.canonical_key(), st.url)) {
              user_store_.toggle_radio_sub(st);
            }
            load_radios();
            show_toast("已收藏电台：" + st.title, false);
            return;
          }
          radio_all_stations_ = std::move(res.list);
          tab_loaded(MainTab::Radio) = true;
          set_list_items(radio_all_stations_);
          invalidate();
        };
      });
    }
  } else if (active_tab_ == MainTab::Mine) {
    load_mine();
  } else if (has_url) {
    search_query_.clear();
    show_toast("正在解析歌单链接…");
    run_bg_task([this, out]() -> std::function<void()> {
      MuzikoClient cli; TrackItem pl; std::vector<TrackItem> tracks; std::string err;
      bool ok = cli.fetch_online_playlist_detail("", "", out, 100, 0, pl, tracks, err);
      return [this, ok, pl, tracks = std::move(tracks), err]() mutable {
        if (!ok || tracks.empty()) { show_toast(err.empty() ? "未解析到可播放曲目" : err, true); return; }
        player_.play_list(tracks, 0);
        if (!pl.source.empty() && !pl.rid.empty()) active_playlist_key_ = pl.source + ":" + pl.rid;
        active_queue_title_ = pl.title;
        queue_sort_mode_.clear();
        overlay_ = OverlayMode::Queue;
        set_list_items(user_store_.queue, false);
        invalidate();
        show_toast("已加载「" + (pl.title.empty() ? std::string("在线歌单") : pl.title) + "」（" + std::to_string(tracks.size()) + " 首）");
      };
    });
  } else {
    tab_loaded(MainTab::Discover) = false;
    switch_tab(MainTab::Discover);
  }
}

void MainWindow::open_music_folder_picker() {
  std::string folder;
  if (!dialogs::pick_folder(hwnd_, L"选择本地曲库文件夹", folder)) return;
  config_.music_dir = folder;
  ConfigStore::save(config_);
  std::string err;
  if (!MuzikoBridge::instance().open(config_.music_dir, err)) {
    show_toast(err, true);
  } else {
    search_query_.clear();
    tab_loaded(MainTab::Library) = false;
    show_toast("已切换曲库目录：" + folder, false);
    load_library("", "");
  }
}

void MainWindow::open_podcast_country_menu(POINT screen_pt) {
  auto regions = summary_.feed_regions("podcast");
  if (regions.empty()) return;
  HMENU menu = CreatePopupMenu();
  for (size_t i = 0; i < regions.size() && i < 64; ++i) {
    UINT flags = MF_STRING | (user_store_.podcast_country == regions[i] ? MF_CHECKED : 0);
    AppendMenuW(menu, flags, static_cast<UINT_PTR>(kCmdPodCountryBase + i),
                utf8_to_wide(TrackItem::region_badge_name(regions[i], false)).c_str());
  }
  SetForegroundWindow(hwnd_);
  TrackPopupMenu(menu, TPM_LEFTALIGN | TPM_TOPALIGN, screen_pt.x, screen_pt.y, 0, hwnd_, nullptr);
  DestroyMenu(menu);
}

void MainWindow::open_podcast_board_menu(POINT screen_pt) {
  HMENU menu = CreatePopupMenu();
  for (size_t i = 0; i < podcast_boards_.size() && i < 40; ++i) {
    UINT flags = MF_STRING | (active_podcast_genre_ == podcast_boards_[i].id ? MF_CHECKED : 0);
    AppendMenuW(menu, flags, static_cast<UINT_PTR>(kCmdPodBoardBase + i),
                utf8_to_wide(podcast_boards_[i].name).c_str());
  }
  SetForegroundWindow(hwnd_);
  TrackPopupMenu(menu, TPM_LEFTALIGN | TPM_TOPALIGN, screen_pt.x, screen_pt.y, 0, hwnd_, nullptr);
  DestroyMenu(menu);
}

void MainWindow::open_radio_country_menu(POINT screen_pt) {
  HMENU menu = CreatePopupMenu();
  AppendMenuW(menu, MF_STRING | (user_store_.radio_country.empty() ? MF_CHECKED : 0),
              kCmdRadioCountryBase, L"全球");
  for (size_t i = 0; i < radio_countries_.size() && i < 50; ++i) {
    if (radio_countries_[i].id.empty()) continue;
    UINT flags = MF_STRING | (user_store_.radio_country == radio_countries_[i].id ? MF_CHECKED : 0);
    AppendMenuW(menu, flags, static_cast<UINT_PTR>(kCmdRadioCountryBase + 1 + i),
                utf8_to_wide(radio_countries_[i].name).c_str());
  }
  SetForegroundWindow(hwnd_);
  TrackPopupMenu(menu, TPM_LEFTALIGN | TPM_TOPALIGN, screen_pt.x, screen_pt.y, 0, hwnd_, nullptr);
  DestroyMenu(menu);
}

void MainWindow::confirm_delete_local_track(const TrackItem& t) {
  std::string rel = t.local_file(), key = t.canonical_key();
  if (!dialogs::confirm_action(hwnd_, L"删除曲目", L"确定永久删除「" + utf8_to_wide(t.title) + L"」？此操作不可撤销。")) return;
  run_bg_task([this, rel, key, title = t.title]() -> std::function<void()> {
    MuzikoClient cli; std::string err;
    bool ok = cli.delete_local_track(rel, err);
    return [this, ok, err, key, title]() {
      if (!ok) { show_toast("删除失败：" + err, true); return; }
      for (int i = 0; i < static_cast<int>(user_store_.queue.size()); ++i) {
        if (user_store_.queue[static_cast<size_t>(i)].canonical_key() == key) { active_queue_title_.clear(); player_.remove_from_queue(i); break; }
      }
      show_toast("已删除：" + title, false);
      tab_loaded(MainTab::Library) = false;
      if (active_tab_ == MainTab::Library) load_library(search_query_, local_dir_filter_);
      invalidate();
    };
  });
}

void MainWindow::play_list_row(int idx) {
  if (idx < 0 || idx >= static_cast<int>(list_.items().size())) return;
  const TrackItem& t = list_.items()[static_cast<size_t>(idx)];
  if (overlay_ == OverlayMode::Queue) { player_.play_index(idx); return; }
  if (active_tab_ == MainTab::Discover && !search_query_.empty()) { if (player_.play_insert_next(t)) active_queue_title_.clear(); return; }
  active_playlist_key_.clear(); active_queue_title_.clear(); queue_sort_mode_.clear();
  if (t.kind == "radio" || (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::History && t.kind == "podcast")) {
    player_.play_list({t}, 0);
  } else if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::History) {
    std::vector<TrackItem> music; int m_idx = 0;
    for (int k = 0; k < static_cast<int>(list_.items().size()); ++k) {
      const auto& it = list_.items()[k];
      if (it.kind != "radio" && it.kind != "podcast") { if (k == idx) m_idx = static_cast<int>(music.size()); music.push_back(it); }
    }
    player_.play_list(music, m_idx);
  } else if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::Podcast && t.kind == "podcast") {
    std::vector<TrackItem> eps; int ep_idx = 0;
    for (int k = 0; k < static_cast<int>(list_.items().size()); ++k)
      if (list_.items()[k].kind == "podcast") { if (k == idx) ep_idx = static_cast<int>(eps.size()); eps.push_back(list_.items()[k]); }
    player_.play_list(eps, ep_idx);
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
    BOOL dark_bar = theme_.is_dark ? TRUE : FALSE;
    DwmSetWindowAttribute(hwnd_, 20, &dark_bar, sizeof(dark_bar));
  };
  auto reload_after_store_reset = [&]() {
    apply_theme();
    player_.on_queue_replaced();
    queue_sort_mode_.clear();
    cloud_playlists_.clear();
    bootstrap_health();
    if (active_tab_ == MainTab::Mine) load_mine();
    else invalidate();
  };

  if (id >= kCmdThemeAuto && id <= kCmdThemeMintAuto) {
    const char* names[] = {"auto", "porcelain", "mint", "paper", "obsidian", "forest", "mint-auto"};
    user_store_.theme = names[id - kCmdThemeAuto];
    user_store_.save();
    apply_theme();
    invalidate();
    return;
  }

  if (id >= kCmdQualStandard && id <= kCmdQualLossless) {
    AudioQuality q = AudioQuality::High;
    if (id == kCmdQualStandard) q = AudioQuality::Standard;
    else if (id == kCmdQualLossless) q = AudioQuality::Lossless;
    player_.set_quality(q);
    return;
  }

  if (id >= kCmdPodCountryBase && id < kCmdPodCountryBase + 64) {
    auto regions = summary_.feed_regions("podcast");
    size_t idx = static_cast<size_t>(id - kCmdPodCountryBase);
    if (idx < regions.size()) {
      user_store_.podcast_country = regions[idx];
      user_store_.save();
      load_podcasts();
    }
    return;
  }

  if (id >= kCmdPodBoardBase && id < kCmdPodBoardBase + 40) {
    size_t idx = static_cast<size_t>(id - kCmdPodBoardBase);
    if (idx < podcast_boards_.size()) {
      active_podcast_genre_ = podcast_boards_[idx].id;
      load_podcasts();
    }
    return;
  }

  if (id >= kCmdRadioCountryBase && id <= kCmdRadioCountryBase + 50) {
    if (id == kCmdRadioCountryBase) {
      user_store_.radio_country.clear();
    } else {
      size_t idx = static_cast<size_t>(id - kCmdRadioCountryBase - 1);
      if (idx < radio_countries_.size()) user_store_.radio_country = radio_countries_[idx].id;
    }
    user_store_.save();
    load_radios();
    return;
  }

  auto apply_platform_vip = [this](const std::string& platform, const std::string& cookie) {
    run_bg_task([this, platform, cookie]() -> std::function<void()> {
      MuzikoClient cli;
      std::vector<VIPStatus> vips;
      std::string err;
      bool ok = cookie.empty() ? cli.delete_vip(platform, vips, err)
                               : cli.save_vip(platform, cookie, "", vips, err);
      return [this, ok, err, vips = std::move(vips)]() mutable {
        if (ok) {
          vips_ = std::move(vips);
          if (active_tab_ == MainTab::Discover) load_discover(); else tab_loaded(MainTab::Discover) = false;
          invalidate(false);
        }
        show_toast(ok ? "平台账号凭据已更新" : err, !ok);
      };
    });
  };
  auto prompt_platform_vip = [this, apply_platform_vip](const SourceMeta& meta, bool force_manual) {
    if (!force_manual && meta.supports_qr) {
      std::vector<VIPStatus> qr_vips;
      auto outcome = dialogs::show_qr_login(hwnd_, meta, qr_vips);
      if (outcome == dialogs::QRLoginOutcome::Succeeded) {
        if (!qr_vips.empty()) vips_ = std::move(qr_vips);
        cloud_playlists_.clear();
        if (active_tab_ == MainTab::Discover) load_discover(); else tab_loaded(MainTab::Discover) = false;
        invalidate(false);
        show_toast("已登录：" + (meta.name.empty() ? provider_short_name(meta.id) : meta.name), false);
        return;
      }
      if (outcome == dialogs::QRLoginOutcome::Cancelled) return;
    }
    std::string platform = meta.id;
    std::wstring label = utf8_to_wide(meta.name.empty() ? provider_short_name(meta.id) : meta.name);
    std::string hint = (meta.manual_hint.empty() ? "粘贴平台凭据" : meta.manual_hint) + "；留空退出";
    std::string cur_cookie;
    for (const auto& v : vips_) {
      if (v.platform == platform) { cur_cookie = v.cookie; break; }
    }
    std::string cookie;
    std::wstring login_label = meta.login_url.empty() ? L"" : (L"打开" + label + L" ↗");
    if (dialogs::prompt_text(hwnd_, label, utf8_to_wide(hint), cur_cookie, true, cookie,
                             true, L"", login_label, utf8_to_wide(meta.login_url), L"保存", L"退出")) {
      apply_platform_vip(platform, cookie);
    }
  };

  switch (id) {
    case kCmdTrayShow:
      ShowWindow(hwnd_, SW_SHOW);
      ShowWindow(hwnd_, SW_RESTORE);
      SetForegroundWindow(hwnd_);
      SetFocus(hwnd_);
      break;
    case kCmdTrayPlayPause:
      trigger_play_or_fallback();
      break;
    case kCmdTrayNext:
      player_.play_next(false);
      break;
    case kCmdTrayQuit:
      really_quit_ = true;
      DestroyWindow(hwnd_);
      break;
    case kCmdPickMusicDir:
      open_music_folder_picker();
      break;
    case kCmdToggleProxy:
      user_store_.force_proxy = !user_store_.force_proxy;
      user_store_.save();
      show_toast(user_store_.force_proxy ? "已开启服务端代理" : "已关闭服务端代理，恢复直连", false);
      break;
    case kCmdClearPersonal:
      if (dialogs::confirm_action(hwnd_, L"清除数据",
                                  L"确定清空全部收藏、历史、歌单、进度与设置？此操作不可撤销。")) {
        if (!user_store_.clear_all()) {
          show_toast("清除数据失败", true);
          break;
        }
        RegDeleteTreeW(HKEY_CURRENT_USER, L"Software\\Classes\\muziko");
        reload_after_store_reset();
        show_toast("已清除本机数据", false);
      }
      break;
    case kCmdAbout: {
      std::wstring cmd;
      auto act = dialogs::show_about(hwnd_, summary_, user_store_, vips_, &cmd);
      if (act == dialogs::AboutAction::Command) {
        auto cur_t = user_store_.theme;
        bool cur_green = (cur_t == "mint" || cur_t == "forest" || cur_t == "mint-auto");
        bool cur_paper = (cur_t == "paper");
        int cur_mode = (cur_t == "porcelain" || cur_t == "mint") ? 0 : ((cur_t == "obsidian" || cur_t == "forest") ? 1 : 2);
        auto apply_pair = [&](bool green, int mode) {
          on_command(green ? (mode == 0 ? kCmdThemeMint : (mode == 1 ? kCmdThemeForest : kCmdThemeMintAuto)) : (mode == 0 ? kCmdThemePorcelain : (mode == 1 ? kCmdThemeObsidian : kCmdThemeAuto)));
        };
        if (cmd == L"theme:fam_red") apply_pair(false, cur_paper ? 2 : cur_mode);
        else if (cmd == L"theme:fam_green") apply_pair(true, cur_paper ? 2 : cur_mode);
        else if (cmd == L"theme:paper") on_command(kCmdThemePaper);
        else if (cmd == L"theme:mode_light" && !cur_paper) apply_pair(cur_green, 0);
        else if (cmd == L"theme:mode_dark" && !cur_paper) apply_pair(cur_green, 1);
        else if (cmd == L"theme:mode_auto" && !cur_paper) apply_pair(cur_green, 2);
        else if (cmd == L"qual:standard") on_command(kCmdQualStandard);
        else if (cmd == L"qual:high") on_command(kCmdQualHigh);
        else if (cmd == L"qual:lossless") on_command(kCmdQualLossless);
        else if (cmd == L"pick_dir") on_command(kCmdPickMusicDir);
        else if (cmd == L"proxy") on_command(kCmdToggleProxy);
        else if (cmd == L"clear") on_command(kCmdClearPersonal);
        else if (cmd == L"copy_core") copy_to_clipboard(summary_.remote_url);
        else if (cmd == L"src_sw" || cmd == L"src_ed") {
          bool changed = false;
          dialogs::show_sources_dialog(hwnd_, cmd == L"src_ed", changed, [this](const std::string& s) { copy_to_clipboard(s); });
          if (changed) { clear_remote_caches(); bootstrap_health(true); show_toast("音源配置已更新", false); invalidate(); }
        }
        else if (cmd.rfind(L"tf:", 0) == 0) {
          std::string kind = wide_to_utf8(cmd.substr(3));
          if (summary_.read_only && kind != "user") break;
          dialogs::show_transfer_dialog(
              hwnd_, kind,
              [this](const std::string& rk, const std::vector<VIPStatus>& new_vips, bool has_vips) {
                apply_transfer_imported(rk, new_vips, has_vips);
              },
              [this](const std::string& s) { copy_to_clipboard(s); });
        }
        else if (cmd.rfind(L"vip:", 0) == 0) on_command(static_cast<WORD>(kCmdVipBase + std::stoi(cmd.substr(4))));
        break;
      }
      if (act == dialogs::AboutAction::SwitchCore) {
        auto norm_core = [](std::string s) {
          size_t b = s.find_first_not_of(" \t\r\n");
          if (b == std::string::npos) return std::string{};
          s = s.substr(b, s.find_last_not_of(" \t\r\n") - b + 1);
          while (!s.empty() && s.back() == '/') s.pop_back();
          return s;
        };
        std::string prev_url = norm_core(summary_.remote_url);
        std::string url_in = summary_.remote_url;
        if (!dialogs::prompt_text(hwnd_, L"切换核心服务",
                                  L"输入远程服务地址；留空切回内置核心",
                                  url_in, false, url_in, true,
                                  L"[http://]host:port[/token]",
                                  L"", L"", L"连接远程", L"使用内置",
                                  [](const std::string& url, std::string& err) {
                                    return MuzikoClient{}.set_remote(url, err);
                                  })) {
          break;
        }
        if (norm_core(url_in) == prev_url) break;
        if (url_in.empty()) {
          summary_.remote_url.clear();
          summary_.remote_error.clear();
        }
        clear_remote_caches();
        layout();
        bootstrap_health();
        show_toast(url_in.empty() ? "已切回内置核心" : "已连接远程服务", false);
      }
      break;
    }

    case kCmdNewPlaylist: {
      std::string name;
      if (dialogs::prompt_text(hwnd_, L"新建歌单", L"", "", false, name, false, L"歌单名称") &&
          !name.empty()) {
        if (user_store_.create_playlist(name).empty()) show_toast("已存在同名歌单", true);
        else load_mine();
      }
      break;
    }

    default:
      if (!summary_.read_only) {
        auto vip_sources = summary_.vip_sources();
        if (id >= kCmdVipBase && id < kCmdVipBase + 32) {
          size_t v_idx = static_cast<size_t>(id - kCmdVipBase);
          if (v_idx < vip_sources.size()) {
            const auto& meta = vip_sources[v_idx];
            bool logged = std::any_of(vips_.begin(), vips_.end(), [&](const VIPStatus& v) { return v.platform == meta.id && v.logged_in; });
            prompt_platform_vip(meta, logged);
          }
        } else if (id >= kCmdVipManualBase && id < kCmdVipManualBase + 32) {
          size_t v_idx = static_cast<size_t>(id - kCmdVipManualBase);
          if (v_idx < vip_sources.size()) prompt_platform_vip(vip_sources[v_idx], true);
        } else if (id >= kCmdVipLogoutBase && id < kCmdVipLogoutBase + 32) {
          size_t v_idx = static_cast<size_t>(id - kCmdVipLogoutBase);
          if (v_idx < vip_sources.size()) apply_platform_vip(vip_sources[v_idx].id, "");
        }
      }
      break;
  }
}

void MainWindow::start_batch_download(std::vector<TrackItem> tracks, const std::string& dir) {
  if (!summary_.can_write_library()) return;
  if (batch_dl_running_) {
    show_toast("已有下载任务进行中", false);
    return;
  }
  std::vector<TrackItem> targets;
  std::unordered_set<std::string> seen;
  for (const auto& t : tracks) {
    if (!t.is_downloadable()) continue;
    if (seen.insert(t.canonical_key()).second) targets.push_back(t);
  }
  if (targets.empty()) {
    show_toast("没有可下载的在线曲目", false);
    return;
  }
  if (batch_dl_checking_) return;
  batch_dl_checking_ = true;
  run_bg_task([this, targets = std::move(targets), dir]() mutable -> std::function<void()> {
    MuzikoClient cli;
    auto exists = cli.check_downloaded(targets, dir);
    std::vector<TrackItem> pending;
    int skipped = 0;
    for (size_t i = 0; i < targets.size(); ++i) {
      if (i < exists.size() && exists[i]) ++skipped; else pending.push_back(std::move(targets[i]));
    }
    return [this, pending = std::move(pending), skipped, dir]() mutable {
      batch_dl_checking_ = false;
      if (batch_dl_running_) return;
      if (pending.empty()) {
        show_toast(skipped == 1 ? "该曲目已存在" : ("全部 " + std::to_string(skipped) + " 首曲目已存在"), false);
        return;
      }
      if (pending.size() > 1) {
        std::wstring msg = skipped > 0
            ? (L"即将下载 " + std::to_wstring(pending.size()) + L" 首在线曲目（已跳过 " + std::to_wstring(skipped) + L" 首已存在），是否继续？")
            : (L"即将下载 " + std::to_wstring(pending.size()) + L" 首在线曲目到本地曲库，是否继续？");
        if (!dialogs::confirm_action(hwnd_, L"确认批量下载", msg)) return;
      }
      uint32_t seq = ++batch_dl_seq_;
      batch_dl_running_ = true;
      batch_dl_progress_ = 0.06f;
      batch_dl_status_ = "下载中 1/" + std::to_string(pending.size());
      batch_dl_cancel_ = std::make_shared<std::atomic<bool>>(false);
      invalidate(false);
      auto g = gate_;
      auto cancel = batch_dl_cancel_;
      AudioQuality q = user_store_.quality;
      run_bg_task([this, g, cancel, seq, targets = std::move(pending), q, dir]() -> std::function<void()> {
        MuzikoClient cli;
        int ok_cnt = 0, fail_cnt = 0;
        std::string last_err;
        const int total = static_cast<int>(targets.size());
        for (int i = 0; i < total; ++i) {
          if (!g->alive.load() || cancel->load()) break;
          const auto& t = targets[static_cast<size_t>(i)];
          if (HWND target = g->hwnd.load(); target && g->alive.load()) {
            std::string prog = "下载中 " + std::to_string(i + 1) + "/" + std::to_string(total);
            float pct = std::max(0.06f, static_cast<float>(i) / static_cast<float>(total));
            auto* tp = new UiTaskPayload{[this, seq, prog, pct]() {
              if (batch_dl_seq_ == seq) { batch_dl_status_ = prog; batch_dl_progress_ = pct; invalidate(false); }
            }};
            if (!PostMessageW(target, WM_APP_TASK_DONE, 0, reinterpret_cast<LPARAM>(tp))) delete tp;
          }
          std::string saved, err;
          if (cli.download_track(t, q, saved, err, dir)) ++ok_cnt;
          else if (!cancel->load()) { ++fail_cnt; if (!err.empty()) last_err = err; }
        }
        if (!g->alive.load()) return {};
        return [this, seq, ok_cnt, fail_cnt, last_err]() {
          if (batch_dl_seq_ == seq) {
            batch_dl_running_ = false;
            batch_dl_progress_ = 0.0f;
            batch_dl_status_.clear();
            if (fail_cnt == 0 && ok_cnt > 0) show_toast("下载完成：共 " + std::to_string(ok_cnt) + " 首", false);
            else if (ok_cnt == 0 && fail_cnt > 0) show_toast("下载失败" + (last_err.empty() ? "" : ("：" + last_err)), true);
            else if (ok_cnt + fail_cnt > 0) show_toast("下载完成：成功 " + std::to_string(ok_cnt) + " 首，失败 " + std::to_string(fail_cnt) + " 首", false);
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

void MainWindow::setup_tray() {
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = hwnd_;
  nid.uID = 1;
  nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  nid.uCallbackMessage = WM_APP_TRAY_ICON;
  HICON tray_icon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(101));
  nid.hIcon = tray_icon ? tray_icon : LoadIconW(nullptr, IDI_APPLICATION);
  wcscpy_s(nid.szTip, L"Muziko · 众乐乐");
  tray_added_ = Shell_NotifyIconW(NIM_ADD, &nid) != FALSE;
}

void MainWindow::remove_tray() {
  if (!tray_added_) return;
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = hwnd_;
  nid.uID = 1;
  Shell_NotifyIconW(NIM_DELETE, &nid);
  tray_added_ = false;
}

void MainWindow::show_tray_menu() {
  POINT pt{};
  GetCursorPos(&pt);
  HMENU menu = CreatePopupMenu();
  AppendMenuW(menu, MF_STRING, kCmdTrayShow, L"显示主窗口");
  AppendMenuW(menu, MF_STRING, kCmdTrayPlayPause, player_.is_playing() ? L"暂停" : L"播放");
  AppendMenuW(menu, MF_STRING, kCmdTrayNext, L"下一首");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kCmdTrayQuit, L"退出 Muziko");
  SetForegroundWindow(hwnd_);
  TrackPopupMenu(menu, TPM_RIGHTALIGN | TPM_BOTTOMALIGN, pt.x, pt.y, 0, hwnd_, nullptr);
  DestroyMenu(menu);
}

void MainWindow::apply_transfer_imported(const std::string& rk, const std::vector<VIPStatus>& new_vips, bool has_vips) {
  if (rk == "user") {
    user_store_.reload_from_core();
    reload_after_store_reset();
    show_toast("已导入用户数据", false);
  } else if (rk == "vip") {
    if (has_vips) vips_ = new_vips;
    else bootstrap_health();
    cloud_playlists_.clear();
    if (active_tab_ == MainTab::Discover) load_discover();
    else tab_loaded(MainTab::Discover) = false;
    if (active_tab_ == MainTab::Mine) load_mine();
    invalidate(true);
    show_toast("已导入平台账号", false);
  } else if (rk == "sources") {
    clear_remote_caches();
    bootstrap_health(true);
    show_toast("已导入动态音源", false);
    invalidate();
  }
}

void MainWindow::handle_scheme_url(const std::wstring& uri) {
  std::string raw = wide_to_utf8(uri);
  run_async([this, raw]() -> std::function<void()> {
    MuzikoClient cli; TransferImportResult res; std::string err;
    bool ok = cli.transfer_import("", raw, res, err);
    return [this, res = std::move(res), err = std::move(err), ok]() {
      if (!ok) { show_toast(err.empty() ? "导入失败" : err, true); return; }
      apply_transfer_imported(res.kind, res.vips, res.has_vips);
    };
  });
}

}  // namespace muziko
