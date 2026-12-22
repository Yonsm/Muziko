#include "ui/main_window_internal.hpp"
#include "core/muziko_bridge.hpp"
#include "ui/dialogs.hpp"

#include <dwmapi.h>
#include <imm.h>
#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <thread>

namespace muziko {

MainWindow::MainWindow()
    : gate_(std::make_shared<TaskGate>()),
      config_(ConfigStore::load()),
      player_(user_store_) {}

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
  HICON big_ico = static_cast<HICON>(LoadImageW(
      hinst, MAKEINTRESOURCEW(101), IMAGE_ICON,
      GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), LR_SHARED));
  HICON sm_ico = static_cast<HICON>(LoadImageW(
      hinst, MAKEINTRESOURCEW(101), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_SHARED));
  if (!big_ico) big_ico = LoadIconW(nullptr, IDI_APPLICATION);
  if (!sm_ico) sm_ico = big_ico;
  wc.hIcon = big_ico;
  wc.hIconSm = sm_ico;
  wc.lpszClassName = cls;
  RegisterClassExW(&wc);

  hwnd_ = CreateWindowExW(
      0, cls, tr(L"Muziko · 众乐乐", L"Muziko"),
      WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, CW_USEDEFAULT, CW_USEDEFAULT,
      config_.window_w, config_.window_h,
      nullptr, nullptr, hinst, this);
  if (!hwnd_) return false;

  int show = (config_.window_max && ncmdshow != SW_SHOWMINIMIZED && ncmdshow != SW_SHOWMINNOACTIVE) ? SW_SHOWMAXIMIZED : ncmdshow;
  bool placed = false;
  if (config_.window_x != INT_MIN) {
    LONG ws_off_x = 0, ws_off_y = 0;
    if (HMONITOR pri = MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY)) {
      MONITORINFO pmi{}; pmi.cbSize = sizeof(pmi);
      if (GetMonitorInfoW(pri, &pmi)) {
        ws_off_x = pmi.rcWork.left - pmi.rcMonitor.left;
        ws_off_y = pmi.rcWork.top - pmi.rcMonitor.top;
      }
    }
    RECT screen_rc{
        config_.window_x + ws_off_x,
        config_.window_y + ws_off_y,
        config_.window_x + config_.window_w + ws_off_x,
        config_.window_y + config_.window_h + ws_off_y};
    if (HMONITOR mon = MonitorFromRect(&screen_rc, MONITOR_DEFAULTTONEAREST)) {
      MONITORINFO mi{}; mi.cbSize = sizeof(mi);
      if (GetMonitorInfoW(mon, &mi)) {
        const RECT& work = mi.rcWork;
        LONG work_w = work.right - work.left;
        LONG work_h = work.bottom - work.top;
        LONG w = std::clamp<LONG>(screen_rc.right - screen_rc.left, std::min<LONG>(360, work_w), work_w);
        LONG h = std::clamp<LONG>(screen_rc.bottom - screen_rc.top, std::min<LONG>(480, work_h), work_h);
        screen_rc.left = std::clamp<LONG>(screen_rc.left, work.left, std::max<LONG>(work.left, work.right - w));
        screen_rc.top = std::clamp<LONG>(screen_rc.top, work.top, std::max<LONG>(work.top, work.bottom - h));
        screen_rc.right = screen_rc.left + w;
        screen_rc.bottom = screen_rc.top + h;
      }
      RECT rc{
          screen_rc.left - ws_off_x,
          screen_rc.top - ws_off_y,
          screen_rc.right - ws_off_x,
          screen_rc.bottom - ws_off_y};
      WINDOWPLACEMENT wp{sizeof(wp), 0, static_cast<UINT>(show), {-1, -1}, {-1, -1}, rc};
      placed = SetWindowPlacement(hwnd_, &wp) != FALSE;
    }
  } else {
    // 首次启动：按目标显示器 DPI 将默认逻辑内容区（DIP）换算为外框物理像素并居中，小屏直接贴合工作区
    UINT dpi = GetDpiForWindow(hwnd_);
    float scale = dpi > 0 ? (static_cast<float>(dpi) / 96.0f) : 1.0f;
    RECT rc{0, 0, static_cast<LONG>(std::lround(config_.window_w * scale)),
            static_cast<LONG>(std::lround(config_.window_h * scale))};
    AdjustWindowRectExForDpi(&rc, WS_OVERLAPPEDWINDOW, FALSE, 0, dpi ? dpi : 96);
    LONG w = rc.right - rc.left;
    LONG h = rc.bottom - rc.top;
    if (HMONITOR mon = MonitorFromWindow(hwnd_, MONITOR_DEFAULTTOPRIMARY)) {
      MONITORINFO mi{}; mi.cbSize = sizeof(mi);
      if (GetMonitorInfoW(mon, &mi)) {
        const RECT& work = mi.rcWork;
        LONG work_w = work.right - work.left;
        LONG work_h = work.bottom - work.top;
        w = std::min<LONG>(w, work_w);
        h = std::min<LONG>(h, work_h);
        LONG x = work.left + std::max<LONG>(0, (work_w - w) / 2);
        LONG y = work.top + std::max<LONG>(0, (work_h - h) / 2);
        SetWindowPos(hwnd_, nullptr, x, y, w, h, SWP_NOZORDER | SWP_NOACTIVATE);
      }
    }
  }
  if (!placed) ShowWindow(hwnd_, show);
  UpdateWindow(hwnd_);
  PostMessageW(hwnd_, WM_APP_INIT_PLAYER, 0, 0);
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
  if (msg == WM_GETMINMAXINFO) {
    auto* mmi = reinterpret_cast<MINMAXINFO*>(lp);
    UINT dpi = hwnd ? GetDpiForWindow(hwnd) : 96;
    if (dpi == 0) dpi = 96;
    RECT rc{0, 0, MulDiv(360, static_cast<int>(dpi), 96), MulDiv(480, static_cast<int>(dpi), 96)};
    AdjustWindowRectExForDpi(&rc, WS_OVERLAPPEDWINDOW, FALSE, 0, dpi);
    mmi->ptMinTrackSize.x = rc.right - rc.left;
    mmi->ptMinTrackSize.y = rc.bottom - rc.top;
    return 0;
  }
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
  static const UINT kWmTaskbarCreated = RegisterWindowMessageW(L"TaskbarCreated");
  if (kWmTaskbarCreated && msg == kWmTaskbarCreated) { setup_tray(); return 0; }
  switch (msg) {
    case WM_CREATE:
      ImmAssociateContext(hwnd_, nullptr);
      on_create();
      return 0;
    case WM_SIZE:
      if (wp != SIZE_MINIMIZED) {
        on_resize(LOWORD(lp), HIWORD(lp));
        dialogs::sync_toast_pos(hwnd_);
        if (IsWindowVisible(hwnd_) && ((wp == SIZE_MAXIMIZED && !config_.window_max) || (wp == SIZE_RESTORED && config_.window_max))) {
          save_window_placement();
        }
      }
      return 0;
    case WM_MOVE:
      if (!IsIconic(hwnd_)) dialogs::sync_toast_pos(hwnd_);
      return 0;
    case WM_EXITSIZEMOVE:
      if (IsWindowVisible(hwnd_)) save_window_placement();
      return 0;
    case WM_DPICHANGED:
      on_dpi_changed(HIWORD(wp), reinterpret_cast<const RECT*>(lp));
      return 0;
    case WM_ERASEBKGND:
      return 1;
    case WM_SETCURSOR: {
      if (LOWORD(lp) == HTCLIENT) {
        bool hand = popup_menu_.hover_idx >= 0 || brand_hover_ || ov_top_hover_ > 0 ||
                    np_hover_btn_ > 0 || lyric_hover_idx_ >= 0 || q_filter_hover_ > 0 ||
                    source_bar_hover_idx_ >= 0 || chip_bar_hover_ > 0 ||
                    search_clear_hover_ || search_submit_hover_ ||
                    search_hist_hover_idx_ >= 0 || search_hist_hover_clear_ ||
                    dock_hover_action_ != DockHitAction::None ||
                    ((overlay_ == OverlayMode::None || np_queue_visible()) && list_.hover_idx() >= 0);
        SetCursor(LoadCursorW(nullptr, hand ? IDC_HAND : IDC_ARROW));
        return TRUE;
      }
      break;
    }
    case WM_CTLCOLOREDIT: {
      if (reinterpret_cast<HWND>(lp) == search_edit_ && search_edit_brush_) {
        HDC hdc = reinterpret_cast<HDC>(wp);
        SetTextColor(hdc, d2d_to_colorref(theme_.text_primary));
        SetBkColor(hdc, d2d_to_colorref(theme_.card));
        SetBkMode(hdc, OPAQUE);
        return reinterpret_cast<LRESULT>(search_edit_brush_);
      }
      break;
    }
    case WM_DROPFILES:
      on_drop_files(reinterpret_cast<HDROP>(wp));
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
    case WM_MOUSELEAVE: {
      bool changed = list_.on_mouse_leave();
      sync_scrollbar_timer();
      if (popup_menu_.open && popup_menu_.hover_idx != -1) {
        popup_menu_.hover_idx = -1;
        changed = true;
      }
      if (search_clear_hover_ || search_submit_hover_ || dock_hover_action_ != DockHitAction::None ||
          search_hist_hover_idx_ != -1 || search_hist_hover_del_ || search_hist_hover_clear_ ||
          brand_hover_ || lyric_hover_idx_ != -1 || ov_top_hover_ != 0 || np_hover_btn_ != 0 || q_filter_hover_ != 0 ||
          source_bar_hover_idx_ != -1 || chip_bar_hover_ != 0) {
        search_clear_hover_ = false;
        search_submit_hover_ = false;
        dock_hover_action_ = DockHitAction::None;
        search_hist_hover_idx_ = -1;
        search_hist_hover_del_ = false;
        search_hist_hover_clear_ = false;
        brand_hover_ = false;
        lyric_hover_idx_ = -1;
        ov_top_hover_ = 0;
        np_hover_btn_ = 0;
        q_filter_hover_ = 0;
        source_bar_hover_idx_ = -1;
        chip_bar_hover_ = 0;
        changed = true;
      }
      if (changed) invalidate(false);
      return 0;
    }
    case WM_LBUTTONDOWN: {
      float scale = 96.0f / d2d_.dpi();
      float mx = GET_X_LPARAM(lp) * scale, my = GET_Y_LPARAM(lp) * scale;
      if (popup_menu_.open && popup_menu_lbutton_down(mx, my)) return 0;
      on_lbutton_down(mx, my);
      return 0;
    }
    case WM_LBUTTONUP:
      on_lbutton_up();
      return 0;
    case WM_CAPTURECHANGED:
      if (dock_drag_ != DockDragMode::None) {
        dock_drag_ = DockDragMode::None;
        invalidate(false);
      }
      if (queue_drag_pending_) {
        cancel_queue_drag();
        invalidate(false);
      }
      return 0;
    case WM_RBUTTONUP: {
      if (popup_menu_.open) {
        close_popup_menu();
        invalidate(false);
        return 0;
      }
      float scale = 96.0f / d2d_.dpi();
      on_rbutton_up(GET_X_LPARAM(lp) * scale, GET_Y_LPARAM(lp) * scale);
      return 0;
    }
    case WM_XBUTTONUP:
      if (GET_XBUTTON_WPARAM(wp) == XBUTTON1) {
        if (popup_menu_.open) { close_popup_menu(); invalidate(false); return TRUE; }
        if (overlay_ != OverlayMode::None) { close_overlay(); return TRUE; }
      }
      break;
    case WM_MOUSEWHEEL:
      if (popup_menu_.open && popup_menu_wheel(GET_WHEEL_DELTA_WPARAM(wp))) return 0;
      on_mouse_wheel(GET_WHEEL_DELTA_WPARAM(wp));
      return 0;
    case WM_ACTIVATE:
      if (LOWORD(wp) == WA_INACTIVE && popup_menu_.open) {
        close_popup_menu();
        invalidate(false);
      }
      break;
    case WM_KILLFOCUS:
      if (popup_menu_.open) {
        close_popup_menu();
        invalidate(false);
      }
      break;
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
        case APPCOMMAND_BROWSER_BACKWARD:
          if (popup_menu_.open) { close_popup_menu(); invalidate(false); return TRUE; }
          if (overlay_ != OverlayMode::None) { close_overlay(); return TRUE; }
          break;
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
      if (wp == VK_ESCAPE && popup_menu_.open) {
        close_popup_menu();
        invalidate(false);
        return 0;
      }
      if (ctrl && alt && !shift) {
        if (wp == VK_LEFT || wp == VK_RIGHT) {
          if (const auto* ct = player_.current_track(); ct && ct->kind != "radio" && player_.duration() > 0.1) {
            player_.seek(player_.position() + (wp == VK_RIGHT ? 1.0 : -1.0) * (ct->kind == "podcast" ? 15.0 : 5.0));
          }
          return 0;
        }
        if (wp == 'D' && !rep) {
          if (summary_.can_write_library() && !batch_dl_running_) {
            if (np_queue_visible()) start_batch_download(user_store_.queue);
            else if (overlay_ == OverlayMode::None && list_.has_downloadable()) start_batch_download(list_.items());
          }
          return 0;
        }
        break;
      }
      if (alt) break;
      if (ctrl && shift) {
        if (wp == 'D' && !rep) {
          if (const auto* ct = player_.current_track(); ct && summary_.can_write_library() && ct->is_downloadable() && !batch_dl_running_) {
            start_batch_download({*ct});
          }
          return 0;
        }
        if (wp == 'M' && !rep) {
          player_.toggle_mute();
          return 0;
        }
        break;
      }
      auto toggle_lyrics = [&]() {
        if (overlay_ != OverlayMode::None && np_is_three_col()) {
          close_overlay();
          return;
        }
        if (overlay_ == OverlayMode::Lyrics) {
          const TrackItem* ct = player_.current_track();
          bool can_lrc = ct && ct->kind != "radio" && ct->kind != "podcast";
          if (d2d_.dip_width() < 720.0f && !lyrics_in_cover_ && can_lrc) {
            lyrics_in_cover_ = true;
            start_body_anim(130.0f);
            invalidate(false);
          } else {
            close_overlay();
          }
        } else {
          const TrackItem* ct = player_.current_track();
          if (!ct || ct->kind == "radio" || ct->kind == "podcast") return;
          open_overlay_lyrics(true);
        }
      };
      if (ctrl && !shift) {
        if (wp == VK_UP || wp == VK_DOWN) { player_.set_volume(user_store_.volume + (wp == VK_UP ? 0.05 : -0.05)); return 0; }
        if (wp == VK_LEFT && !rep) { player_.play_previous(); return 0; }
        if (wp == VK_RIGHT && !rep) { player_.play_next(false); return 0; }
        if (wp == VK_OEM_COMMA && !rep) { on_command(kCmdAbout); return 0; }
        if (wp == 'I' && !rep) { if (const auto* ct = player_.current_track()) show_track_info(*ct); return 0; }
        if (wp == 'D' && !rep) { if (const auto* ct = player_.current_track()) toggle_track_favorite(*ct); return 0; }
        if (wp == 'L' && !rep) { toggle_lyrics(); return 0; }
        if (wp == 'U' && !rep) {
          if (overlay_ == OverlayMode::Queue || (overlay_ != OverlayMode::None && np_is_three_col())) close_overlay();
          else open_overlay_queue(true);
          return 0;
        }
        if (wp == 'W' && !rep) { PostMessageW(hwnd_, WM_CLOSE, 0, 0); return 0; }
        if (wp == 'Q' && !rep) { really_quit_ = true; DestroyWindow(hwnd_); return 0; }
        if (wp == 'F' && !rep) { focus_search_bar(); return 0; }
        if (wp == 'R' && !rep) { refresh_current_tab(); return 0; }
        if (wp >= '1' && wp <= '5' && !rep) {
          size_t idx = static_cast<size_t>(wp - '1');
          const auto& tabs = dock_.tab_order();
          if (idx < tabs.size()) { if (overlay_ != OverlayMode::None) close_overlay(true); switch_tab(tabs[idx]); }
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
        if (search_history_open_) { search_history_open_ = false; invalidate(false); return 0; }
        if (overlay_ != OverlayMode::None) { close_overlay(); return 0; }
        if (!search_query_.empty() || !get_search_edit_text().empty()) { clear_inline_search(); return 0; }
        break;
      }
      if (wp == VK_SPACE) { trigger_play_or_fallback(); return 0; }
      if (wp == VK_LEFT) { player_.play_previous(); return 0; }
      if (wp == VK_RIGHT) { player_.play_next(false); return 0; }
      if (wp == 'M') { player_.toggle_mute(); return 0; }
      if (wp == 'F') { if (const auto* ct = player_.current_track()) toggle_track_favorite(*ct); return 0; }
      if (wp == 'I') { if (const auto* ct = player_.current_track()) show_track_info(*ct); return 0; }
      if (wp == 'L') { toggle_lyrics(); return 0; }
      if (wp == 'Q') {
        if (overlay_ == OverlayMode::Queue || (overlay_ != OverlayMode::None && np_is_three_col())) close_overlay();
        else open_overlay_queue(true);
        return 0;
      }
      if (wp == VK_OEM_2) { focus_search_bar(); return 0; }
      break;
    }
    case WM_TIMER:
      if (wp == kTimerPlayback) {
        player_.tick();
        if (np_cover_visible()) {
          int rem = player_.sleep_remaining_secs();
          if (rem != last_sleep_rem_secs_) {
            last_sleep_rem_secs_ = rem;
            invalidate(false);
          }
        }
        uint64_t now = GetTickCount64();
        bool boot_due = boot_connecting_ && !boot_bar_timer_active_ && now - boot_started_ms_ >= 2000;
        bool tab_due = scan_bar_delay_ms_ > 0 && !scan_bar_since_ms_ && now >= scan_bar_delay_ms_;
        bool buf_due = player_.is_buffering();
        if (boot_due || tab_due || buf_due) {
          if (boot_due) boot_bar_timer_active_ = true;
          SetTimer(hwnd_, kTimerRescan, 32, nullptr);
          invalidate(false);
        }
      } else if (wp == kTimerInertia) {
        float prev_sy = list_.scroll_y();
        bool keep = list_.step_inertia();
        if (overlay_ == OverlayMode::None && std::fabs(list_.scroll_y() - prev_sy) > 0.01f) sync_search_edit_layout();
        if (chip_scroll_anim_) {
          float diff = chip_scroll_target_x_ - chip_scroll_x_;
          if (std::fabs(diff) < 0.6f) {
            chip_scroll_x_ = chip_scroll_target_x_;
            chip_scroll_anim_ = false;
          } else {
            chip_scroll_x_ += diff * 0.28f;
            keep = true;
          }
        }
        if (overlay_anim_active_) {
          float t = static_cast<float>(GetTickCount64() - overlay_anim_start_ms_) / overlay_anim_dur_;
          if (t >= 1.0f) {
            if (overlay_closing_) {
              if (!keep) stop_inertia_timer();
              finish_close_overlay();
              return 0;
            }
            overlay_anim_ = 1.0f;
            overlay_anim_active_ = false;
          } else {
            float inv = 1.0f - std::clamp(t, 0.0f, 1.0f);
            overlay_anim_ = overlay_closing_ ? (inv * inv * inv) : (1.0f - inv * inv * inv);
            keep = true;
          }
        }
        if (keep) {
          start_inertia_timer();
        } else if (uint32_t wait_ms = list_.scrollbar_wait_ms(); wait_ms > 0U) {
          if (inertia_timer_ms_ != wait_ms) {
            SetTimer(hwnd_, kTimerInertia, wait_ms, nullptr);
            inertia_timer_ms_ = wait_ms;
          }
        } else {
          stop_inertia_timer();
        }
        invalidate(false);
      } else if (wp == kTimerSearchDebounce) {
        KillTimer(hwnd_, kTimerSearchDebounce);
        if (active_tab_ == MainTab::Library && overlay_ == OverlayMode::None) {
          search_query_ = get_search_edit_text();
          tab_queries_[static_cast<size_t>(MainTab::Library)] = search_query_;
          load_library(search_query_, local_dir_filter_);
        }
      } else if (wp == kTimerRescan) {
        uint64_t now = GetTickCount64();
        if (local_scanning_ && active_tab_ == MainTab::Library && now >= next_scan_poll_ms_) {
          next_scan_poll_ms_ = now + 800;
          load_library(search_query_, local_dir_filter_);
        }
        bool cover_anim = false;
        if (np_cover_visible()) {
          float target_s = (player_.is_playing() || player_.is_buffering()) ? 1.0f : 0.94f;
          float diff = target_s - np_cover_scale_;
          if (diff > 0.0013f || diff < -0.0013f) { np_cover_scale_ += diff * 0.22f; cover_anim = true; }
          else if (diff != 0.0f) { np_cover_scale_ = target_s; cover_anim = true; }
        }
        np_cover_anim_ = cover_anim;
        bool show_boot = boot_connecting_ && now - boot_started_ms_ >= 2000;
        bool show_skel = list_.is_loading() && list_.items().empty() && !list_.has_error();
        bool buffering = player_.is_buffering();
        bool need_anim = cover_anim || buffering || show_skel || list_.has_loading_feed() || show_boot || (tab_bar_active(now) && ((scan_bar_delay_ms_ > 0 && now >= scan_bar_delay_ms_) || now < scan_bar_hide_ms_ || (tab_loading_since_ms_ > 0 && now - tab_loading_since_ms_ >= 5000)));
        if (need_anim) {
          invalidate(false);
        } else if (!local_scanning_ && !boot_connecting_ && !buffering && !show_skel && !list_.has_loading_feed() && tab_loading_since_ms_ == 0 && scan_bar_delay_ms_ == 0 && now >= scan_bar_hide_ms_) {
          boot_bar_timer_active_ = false;
          KillTimer(hwnd_, kTimerRescan);
          invalidate(false);
        }
      } else if (wp == kTimerUpdateCheck) {
        KillTimer(hwnd_, kTimerUpdateCheck);
        int64_t now = std::chrono::duration_cast<std::chrono::seconds>(std::chrono::system_clock::now().time_since_epoch()).count();
        if (user_store_.auto_check_update && (config_.last_update_check_at <= 0 || now - config_.last_update_check_at >= 604800)) check_for_updates(false, false);
      }
      return 0;
    case WM_COMMAND:
      if (LOWORD(wp) == kCtrlSearchEdit) {
        WORD code = HIWORD(wp);
        if (code == EN_CHANGE) {
          on_search_edit_changed();
        } else if (code == EN_SETFOCUS) {
          search_focused_ = true;
          if (get_search_edit_text().empty() && !current_search_history().empty()) {
            search_history_open_ = true;
          }
          invalidate(false);
        } else if (code == EN_KILLFOCUS) {
          search_focused_ = false;
          search_history_open_ = false;
          search_hist_hover_idx_ = -1;
          search_hist_hover_del_ = false;
          search_hist_hover_clear_ = false;
          invalidate(false);
        }
        return 0;
      }
      on_command(LOWORD(wp));
      return 0;
    case WM_SETTINGCHANGE: {
      const wchar_t* area = reinterpret_cast<const wchar_t*>(lp);
      bool is_color_set = (area && _wcsicmp(area, L"ImmersiveColorSet") == 0);
      bool is_auto_theme = (user_store_.theme.empty() || user_store_.theme == "gold-auto" || user_store_.theme == "auto" || user_store_.theme == "mint-auto");
      if (is_color_set || is_auto_theme) {
        ThemePalette next = resolve_theme(user_store_.theme);
        if (next.id != theme_.id || next.is_dark != theme_.is_dark) {
          theme_ = std::move(next);
          reset_gradient_brushes();
          sync_search_edit_theme();
          apply_titlebar_theme();
          dialogs::set_dialog_theme(theme_);
          dialogs::sync_toast_theme();
          invalidate(false);
        }
      }
      return 0;
    }
    case WM_CLOSE:
      if (!really_quit_) {
        bool hide_to_tray = false;
        if (config_.close_behavior == CloseBehavior::MinimizeToTray) {
          hide_to_tray = true;
        } else if (config_.close_behavior == CloseBehavior::Smart) {
          hide_to_tray = (player_.is_playing() || player_.is_buffering());
        }
        if (hide_to_tray) {
          ShowWindow(hwnd_, SW_HIDE);
          return 0;
        }
      }
      DestroyWindow(hwnd_);
      return 0;
    case WM_DESTROY:
      dialogs::hide_toast();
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
        player_.on_media_event(static_cast<DWORD>(wp), static_cast<uint32_t>(lp));
      }
      return 0;
    case WM_APP_NETWORK_CHANGE:
      if (gate_->alive.load()) {
        player_.on_network_change();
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
        restore_and_activate();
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
      restore_and_activate();
      return 0;
    case WM_APP_INIT_PLAYER:
      if (gate_->alive.load() && !player_.ensure_init()) {
        show_toast(tr_u8("Windows Media Foundation 音频引擎初始化失败", "Windows Media Foundation audio engine init failed"), true);
      }
      return 0;
    default:
      break;
  }
  return DefWindowProcW(hwnd_, msg, wp, lp);
}

namespace {

std::vector<MainTab> parse_tab_order(const std::string& raw) {
  std::vector<MainTab> out;
  size_t pos = 0;
  while (pos < raw.size()) {
    size_t comma = raw.find(',', pos);
    std::string k = raw.substr(pos, comma == std::string::npos ? std::string::npos : comma - pos);
    if (k == "library" || k == "online" || k == "podcast" || k == "radio" || k == "mine") {
      MainTab t = tab_from_key(k);
      if (std::find(out.begin(), out.end(), t) == out.end()) out.push_back(t);
    }
    if (comma == std::string::npos) break;
    pos = comma + 1;
  }
  return out;
}

std::string format_tab_order(const std::vector<MainTab>& order) {
  std::string out;
  for (size_t i = 0; i < order.size(); ++i) {
    if (i > 0) out.push_back(',');
    out += tab_key(order[i]);
  }
  return out;
}

}  // namespace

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
    active_tab_ = tab_from_key(user_store_.tab);
    active_online_source_ = user_store_.online_source;
    if (auto cached_tabs = parse_tab_order(config_.tab_order); !cached_tabs.empty()) {
      if (std::find(cached_tabs.begin(), cached_tabs.end(), MainTab::Mine) == cached_tabs.end()) {
        cached_tabs.push_back(MainTab::Mine);
      }
      if (std::find(cached_tabs.begin(), cached_tabs.end(), active_tab_) == cached_tabs.end()) {
        active_tab_ = cached_tabs.front();
      }
      dock_.set_tab_order(std::move(cached_tabs));
    }
  } else {
    show_toast(err, true);
    std::wstring werr = utf8_to_wide(err);
    MessageBoxW(hwnd_, werr.c_str(), tr(L"Muziko 核心加载失败", L"Muziko Core Load Failed"), MB_OK | MB_ICONERROR);
  }
  theme_ = resolve_theme(user_store_.theme);
  reset_gradient_brushes();

  apply_titlebar_theme();
  apply_window_icons(GetDpiForWindow(hwnd_));
  dialogs::set_dialog_theme(theme_);
  dialogs::sync_toast_theme();

  player_.configure(
      hwnd_,
      [this]() { invalidate(active_tab_ == MainTab::Podcast); },
      [this](const std::string& m, bool e) { show_toast(m, e); });

  setup_tray();
  DragAcceptFiles(hwnd_, TRUE);
  create_search_edit();
  if (search_edit_) {
    SendMessageW(search_edit_, EM_SETCUEBANNER, TRUE,
                 reinterpret_cast<LPARAM>(search_placeholder_for_tab(active_tab_)));
  }
  list_.set_on_near_bottom([this]() {
    if (overlay_ != OverlayMode::None) return;
    if (active_tab_ == MainTab::Library && local_has_more_ && !local_loading_more_) {
      load_more_library();
    } else if (active_tab_ == MainTab::Discover && board_has_more_ && !board_loading_more_) {
      load_more_board();
    }
  });
  layout();
  SetTimer(hwnd_, kTimerPlayback, 250, nullptr);
  if (user_store_.mine_tab == "podcast") mine_sub_ = MineSubTab::Podcast;
  else if (user_store_.mine_tab == "radio") mine_sub_ = MineSubTab::Radio;
  else if (user_store_.mine_tab == "hist") mine_sub_ = MineSubTab::History;
  else if (user_store_.mine_tab == "localpls") mine_sub_ = MineSubTab::LocalPlaylists;
  else if (user_store_.mine_tab.rfind("cloud:", 0) == 0 && user_store_.mine_tab.size() > 6) {
    mine_sub_ = MineSubTab::CloudPlaylists;
    active_cloud_source_ = user_store_.mine_tab.substr(6);
  }
  else mine_sub_ = MineSubTab::Favorites;

  if (core_ok) {
    if (active_tab_ == MainTab::Mine &&
        (mine_sub_ == MineSubTab::Favorites || mine_sub_ == MineSubTab::History || mine_sub_ == MineSubTab::LocalPlaylists)) {
      load_mine();
    } else {
      list_.set_empty_state(L"", L"");
    }
    bootstrap_health();
    SetTimer(hwnd_, kTimerUpdateCheck, 9000, nullptr);
  }
}

void MainWindow::clear_remote_caches() {
  ++req_gen_;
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
  active_podcast_cat_.clear();
  radio_boards_.clear();
  radio_all_stations_.clear();
  radio_categories_.clear();
  active_radio_cat_.clear();
  cloud_playlists_.clear();
  cloud_errors_.clear();
  cloud_loading_.clear();
  active_playlist_key_.clear();
  active_queue_title_.clear();
  active_queue_playlist_id_.clear();
  queue_sort_mode_.clear();
  queue_unplayed_only_ = false;
  for (bool& loaded : tab_loaded_) loaded = false;
  for (auto& q : tab_queries_) q.clear();
  search_query_.clear();
  set_search_edit_text("");
  chips_cached_ = false;
  source_bar_cached_ = false;
}

void MainWindow::apply_loaded_summary(ServiceSummary sum, std::optional<std::vector<VIPStatus>> vips,
                                      const std::string& focus, bool preserve_connection) {
  if (preserve_connection) {
    ++boot_gen_;
    boot_connecting_ = false;
    boot_bar_timer_active_ = false;
    if (!vips.has_value()) vips_loaded_ = true;
    sum.root_dir = summary_.root_dir;
    sum.remote_url = summary_.remote_url;
    sum.read_only = summary_.read_only;
  }
  summary_ = std::move(sum);
  if (!summary_.remote_error.empty()) {
    std::string msg = std::string(tr_u8("无法连接远程服务：", "Cannot connect to remote server: ")) + summary_.remote_error;
    if (active_tab_ != MainTab::Mine) list_.set_error(msg);
    show_toast(msg, true);
    invalidate();
    return;
  }
  list_.set_error("");
  if (vips.has_value()) {
    vips_ = std::move(*vips);
    vips_loaded_ = true;
  }
  if (summary_.library_scanning) sync_scan_bar(true);
  enabled_podcast_sources_ = summary_.podcast_sources;
  enabled_radio_sources_ = summary_.radio_sources;
  if (!active_online_source_.empty() &&
      std::find(summary_.online_sources.begin(), summary_.online_sources.end(), active_online_source_) == summary_.online_sources.end()) {
    active_online_source_.clear();
  }
  std::vector<MainTab> order;
  for (const auto& s : summary_.sources) {
    MainTab tab;
    bool ok_tab = false;
    if (s == "library") { tab = MainTab::Library; ok_tab = true; }
    else if (s == "online" && !summary_.online_sources.empty()) { tab = MainTab::Discover; ok_tab = true; }
    else if (s == "radio" && !enabled_radio_sources_.empty()) { tab = MainTab::Radio; ok_tab = true; }
    else if (s == "podcast" && !enabled_podcast_sources_.empty()) { tab = MainTab::Podcast; ok_tab = true; }
    if (ok_tab && std::find(order.begin(), order.end(), tab) == order.end()) order.push_back(tab);
  }
  order.push_back(MainTab::Mine);
  if (std::find(order.begin(), order.end(), active_tab_) == order.end() && !order.empty()) {
    active_tab_ = order.front();
  }
  dock_.set_tab_order(order);
  if (std::string serialized = format_tab_order(order); serialized != config_.tab_order) {
    config_.tab_order = std::move(serialized);
    ConfigStore::save(config_);
  }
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
    active_radio_board_.clear();
    changed = true;
  }
  if (!focus.empty()) {
    auto sep = focus.find(':');
    std::string ftab = sep == std::string::npos ? focus : focus.substr(0, sep);
    std::string fid = sep == std::string::npos ? "" : focus.substr(sep + 1);
    if (ftab == "online" && !summary_.online_sources.empty()) {
      if (!fid.empty() && std::find(summary_.online_sources.begin(), summary_.online_sources.end(), fid) != summary_.online_sources.end()) {
        active_online_source_ = fid; user_store_.online_source = fid;
      }
      active_tab_ = MainTab::Discover; user_store_.tab = "online"; changed = true;
    } else if (ftab == "podcast" && !enabled_podcast_sources_.empty()) {
      if (!fid.empty() && std::find(enabled_podcast_sources_.begin(), enabled_podcast_sources_.end(), fid) != enabled_podcast_sources_.end()) {
        user_store_.podcast_source = fid;
      }
      active_tab_ = MainTab::Podcast; user_store_.tab = "podcast"; changed = true;
    } else if (ftab == "radio" && !enabled_radio_sources_.empty()) {
      if (!fid.empty() && std::find(enabled_radio_sources_.begin(), enabled_radio_sources_.end(), fid) != enabled_radio_sources_.end()) {
        user_store_.radio_source = fid;
        active_radio_board_.clear();
      }
      active_tab_ = MainTab::Radio; user_store_.tab = "radio"; changed = true;
    } else if (ftab == "library" && std::find(order.begin(), order.end(), MainTab::Library) != order.end()) {
      active_tab_ = MainTab::Library; user_store_.tab = "library"; changed = true;
    }
  }
  if (changed) user_store_.save();
  if (search_edit_) {
    SendMessageW(search_edit_, EM_SETCUEBANNER, TRUE,
                 reinterpret_cast<LPARAM>(search_placeholder_for_tab(active_tab_)));
  }
  reload_current_tab();
  invalidate();
}

void MainWindow::bootstrap_health(const std::string& focus) {
  uint32_t gen = ++boot_gen_;
  vips_loaded_ = false;
  boot_connecting_ = true;
  boot_bar_timer_active_ = false;
  boot_started_ms_ = GetTickCount64();
  run_bg_task([this, gen, focus]() -> std::function<void()> {
    MuzikoClient cli;
    ServiceSummary sum;
    std::string err;
    bool ok = cli.fetch_health(sum, err);
    return [this, gen, focus, ok, err, sum = std::move(sum)]() mutable {
      if (gen != boot_gen_) return;
      boot_connecting_ = false;
      boot_bar_timer_active_ = false;
      if (!ok) {
        std::string msg = std::string(tr_u8("初始化失败：", "Initialization failed: ")) + (err.empty() ? std::string(tr_u8("连接核心失败", "Failed to connect to core")) : err);
        vips_loaded_ = true;
        if (active_tab_ == MainTab::Mine) load_mine();
        else list_.set_error(msg);
        show_toast(msg, true);
        invalidate();
        return;
      }
      bool ok_remote = sum.remote_error.empty();
      apply_loaded_summary(std::move(sum), std::nullopt, focus, false);
      if (ok_remote) {
        run_bg_task([this, gen]() -> std::function<void()> {
          MuzikoClient vcli;
          std::vector<VIPStatus> vips;
          std::string verr;
          bool ok_v = vcli.fetch_vips(vips, verr);
          return [this, gen, ok_v, vips = std::move(vips)]() mutable {
            if (gen != boot_gen_) return;
            if (ok_v) vips_ = std::move(vips);
            vips_loaded_ = true;
            if (active_tab_ == MainTab::Mine) load_mine();
            else invalidate(false);
          };
        });
      } else {
        vips_loaded_ = true;
        if (active_tab_ == MainTab::Mine) load_mine();
      }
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

void MainWindow::start_inertia_timer() {
  if (hwnd_ && inertia_timer_ms_ != 16U) {
    SetTimer(hwnd_, kTimerInertia, 16, nullptr);
    inertia_timer_ms_ = 16U;
  }
}

void MainWindow::stop_inertia_timer() {
  if (hwnd_ && inertia_timer_ms_ != 0U) {
    KillTimer(hwnd_, kTimerInertia);
    inertia_timer_ms_ = 0U;
  }
}

void MainWindow::sync_scrollbar_timer() {
  if (!hwnd_ || inertia_timer_ms_ == 16U) return;
  uint32_t wait_ms = list_.scrollbar_wait_ms();
  if (wait_ms > 0U && inertia_timer_ms_ != wait_ms) {
    SetTimer(hwnd_, kTimerInertia, wait_ms, nullptr);
    inertia_timer_ms_ = wait_ms;
  } else if (wait_ms == 0U && inertia_timer_ms_ > 16U) {
    stop_inertia_timer();
  }
}

void MainWindow::on_destroy() {
  // 1. 立即关闭门控，阻止所有后台线程继续向已销毁窗口投递或回调
  ++req_gen_;
  batch_dl_cancel_->store(true);
  gate_->alive.store(false);
  gate_->hwnd.store(nullptr);

  KillTimer(hwnd_, kTimerPlayback);
  stop_inertia_timer();
  KillTimer(hwnd_, kTimerRescan);
  KillTimer(hwnd_, kTimerSearchDebounce);
  KillTimer(hwnd_, kTimerUpdateCheck);

  // 2. 依次收束托盘、播放引擎、封面缓存、存储落盘与后台任务
  remove_tray();
  if (win_icon_big_) { DestroyIcon(win_icon_big_); win_icon_big_ = nullptr; }
  if (win_icon_sm_) { DestroyIcon(win_icon_sm_); win_icon_sm_ = nullptr; }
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
  search_hist_fmt_.Reset();
  search_bar_fmt_.Reset();
  np_title_fmt_.Reset();
  np_sub_fmt_.Reset();
  np_tag_fmt_.Reset();
  menu_fmt_.Reset();
  if (search_edit_font_) { DeleteObject(search_edit_font_); search_edit_font_ = nullptr; }
  if (search_edit_brush_) { DeleteObject(search_edit_brush_); search_edit_brush_ = nullptr; }
  search_edit_ = nullptr;
  search_edit_orig_proc_ = nullptr;
  list_.reset_device_resources();
  dock_.reset_device_resources();
  d2d_.shutdown();
  MuzikoBridge::instance().close();
  hwnd_ = nullptr;
}

void MainWindow::save_window_placement() {
  if (!hwnd_ || !IsWindowVisible(hwnd_)) return;
  WINDOWPLACEMENT wp{}; wp.length = sizeof(wp);
  if (!GetWindowPlacement(hwnd_, &wp)) return;
  const RECT& r = wp.rcNormalPosition;
  int nx = config_.window_x, ny = config_.window_y, nw = config_.window_w, nh = config_.window_h;
  if (r.right - r.left >= 360 && r.bottom - r.top >= 480) {
    nx = r.left; ny = r.top; nw = r.right - r.left; nh = r.bottom - r.top;
  }
  bool nmax = IsZoomed(hwnd_) != FALSE;
  if (nx == config_.window_x && ny == config_.window_y && nw == config_.window_w && nh == config_.window_h && nmax == config_.window_max) return;
  config_.window_x = nx; config_.window_y = ny; config_.window_w = nw; config_.window_h = nh; config_.window_max = nmax;
  ConfigStore::save(config_);
}

void MainWindow::on_resize(UINT w_px, UINT h_px) {
  close_popup_menu();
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
  apply_window_icons(new_dpi);
  img_cache_.sync_device(d2d_.dc(), d2d_.device_generation());
  sync_search_edit_font();
  layout();
  invalidate(false);
}

void MainWindow::layout() {
  float w = d2d_.dip_width();
  float h = d2d_.dip_height();
  bool show_browse = (overlay_ == OverlayMode::None);
  bool has_chips = show_browse && (!get_chips().empty() || is_chip_skeleton_active());
  last_layout_overlay_ = overlay_;
  last_layout_has_chips_ = has_chips;
  last_layout_queue_filter_ = false;
  float search_h = show_browse ? kSearchSectionH : 0.0f;
  float chip_bar_h = has_chips ? kChipSectionH : 0.0f;
  float hpad = (w <= DockBar::kCompactMaxW) ? 12.0f : 16.0f;
  float dock_h = DockBar::height_for_width(w);
  float dock_bot = h - 12.0f;
  float dock_top = std::max(kTopBarH, dock_bot - dock_h);
  float dock_clear = (h - dock_top) + 14.0f;
  dock_.set_bounds(D2D1::RectF(hpad, dock_top, w - hpad, dock_bot), w);
  list_.set_scrollbar_right(w - 3.0f);
  if (np_queue_visible()) {
    if (!list_.queue_mode()) {
      list_.set_queue_mode(true);
      rebuild_queue_list(false);
    }
    list_.set_top_inset(16.0f);
    if (w >= 720.0f) {
      D2D1_RECT_F qrc = np_queue_card_rect(w, h);
      list_.set_bounds(qrc);
    } else {
      list_.set_bounds(D2D1::RectF(14.0f, kTopBarH, w - 14.0f, h));
    }
    list_.set_bottom_inset(dock_clear);
  } else {
    if (overlay_ != OverlayMode::None && list_.queue_mode()) {
      list_.set_queue_mode(false);
    }
    list_.set_top_inset(show_browse ? (kTopBarH + search_h + chip_bar_h) : 0.0f);
    list_.set_bounds(D2D1::RectF(18.0f, show_browse ? 0.0f : (kTopBarH + 4.0f), w - 18.0f, h));
    list_.set_bottom_inset(dock_clear);
  }
  sync_search_edit_layout();
}

void MainWindow::invalidate(bool dirty_chips) {
  if (dirty_chips) {
    chips_cached_ = false;
    source_bar_cached_ = false;
    sync_search_edit_layout();
  }
  if (hwnd_ && gate_->alive.load()) {
    bool has_chips = (overlay_ == OverlayMode::None) && (!get_chips().empty() || is_chip_skeleton_active());
    if (overlay_ != last_layout_overlay_ || has_chips != last_layout_has_chips_) {
      layout();
    }
    InvalidateRect(hwnd_, nullptr, FALSE);
  }
}

void MainWindow::show_toast(const std::string& msg, bool is_error, bool persist) {
  if (msg.empty()) return;
  dialogs::show_toast(hwnd_, msg, is_error, persist, persist && !exporting_);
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

void MainWindow::apply_titlebar_theme() {
  if (!hwnd_) return;
  BOOL dark_bar = theme_.is_dark ? TRUE : FALSE;
  if (FAILED(DwmSetWindowAttribute(hwnd_, 20, &dark_bar, sizeof(dark_bar)))) {
    DwmSetWindowAttribute(hwnd_, 19, &dark_bar, sizeof(dark_bar));
  }
  COLORREF cap_col = d2d_to_colorref(theme_.bg);
  COLORREF txt_col = d2d_to_colorref(theme_.text_primary);
  DwmSetWindowAttribute(hwnd_, 35 /* DWMWA_CAPTION_COLOR */, &cap_col, sizeof(cap_col));
  DwmSetWindowAttribute(hwnd_, 36 /* DWMWA_TEXT_COLOR */, &txt_col, sizeof(txt_col));
}

void MainWindow::apply_window_icons(UINT dpi) {
  if (!hwnd_) return;
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  UINT eff_dpi = dpi ? dpi : 96;
  int big_sz = GetSystemMetricsForDpi(SM_CXICON, eff_dpi);
  int sm_sz = GetSystemMetricsForDpi(SM_CXSMICON, eff_dpi);
  HICON new_big = static_cast<HICON>(LoadImageW(hinst, MAKEINTRESOURCEW(101), IMAGE_ICON, big_sz, big_sz, 0));
  HICON new_sm = static_cast<HICON>(LoadImageW(hinst, MAKEINTRESOURCEW(101), IMAGE_ICON, sm_sz, sm_sz, 0));
  if (new_big) {
    SendMessageW(hwnd_, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(new_big));
    if (win_icon_big_) DestroyIcon(win_icon_big_);
    win_icon_big_ = new_big;
  }
  if (new_sm) {
    SendMessageW(hwnd_, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(new_sm));
    if (win_icon_sm_) DestroyIcon(win_icon_sm_);
    win_icon_sm_ = new_sm;
  }
  if (tray_added_) {
    HICON new_tray = static_cast<HICON>(LoadImageW(hinst, MAKEINTRESOURCEW(101), IMAGE_ICON, sm_sz, sm_sz, 0));
    if (new_tray) {
      NOTIFYICONDATAW nid{};
      nid.cbSize = sizeof(nid);
      nid.hWnd = hwnd_;
      nid.uID = 1;
      nid.uFlags = NIF_ICON;
      nid.hIcon = new_tray;
      Shell_NotifyIconW(NIM_MODIFY, &nid);
      if (tray_icon_) DestroyIcon(tray_icon_);
      tray_icon_ = new_tray;
    }
  }
}

void MainWindow::setup_tray() {
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = hwnd_;
  nid.uID = 1;
  nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  nid.uCallbackMessage = WM_APP_TRAY_ICON;
  UINT dpi = hwnd_ ? GetDpiForWindow(hwnd_) : 96;
  int sm_sz = GetSystemMetricsForDpi(SM_CXSMICON, dpi ? dpi : 96);
  if (tray_icon_) { DestroyIcon(tray_icon_); tray_icon_ = nullptr; }
  tray_icon_ = static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(101), IMAGE_ICON, sm_sz, sm_sz, 0));
  nid.hIcon = tray_icon_ ? tray_icon_ : LoadIconW(nullptr, IDI_APPLICATION);
  wcscpy_s(nid.szTip, tr(L"Muziko · 众乐乐", L"Muziko"));
  tray_added_ = Shell_NotifyIconW(NIM_ADD, &nid) != FALSE;
}

void MainWindow::remove_tray() {
  if (tray_added_) {
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(nid);
    nid.hWnd = hwnd_;
    nid.uID = 1;
    Shell_NotifyIconW(NIM_DELETE, &nid);
    tray_added_ = false;
  }
  if (tray_icon_) {
    DestroyIcon(tray_icon_);
    tray_icon_ = nullptr;
  }
}

static std::wstring truncate_tray_title(const std::wstring& text, double max_units = 10.0) {
  double units = 0.0;
  std::wstring out;
  for (wchar_t ch : text) {
    double w = (ch < 128) ? 0.55 : 1.0;
    if (units + w > max_units) return out + L"…";
    units += w;
    out.push_back(ch);
  }
  return out;
}

void MainWindow::show_tray_menu() {
  POINT pt{};
  GetCursorPos(&pt);
  HMENU menu = CreatePopupMenu();
  const TrackItem* cur = player_.current_track();
  std::wstring cur_label;
  if (cur) {
    std::string full = cur->artist.empty() ? cur->title : (cur->title + " · " + cur->artist);
    cur_label = truncate_tray_title(utf8_to_wide(full), 10.0);
  } else {
    cur_label = tr(L"未在播放", L"Not Playing");
  }
  AppendMenuW(menu, MF_STRING | MF_DISABLED | MF_GRAYED, 0, cur_label.c_str());
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  bool playing_or_loading = player_.is_playing() || player_.is_buffering();
  AppendMenuW(menu, MF_STRING, kCmdTrayPlayPause, playing_or_loading ? tr(L"暂停", L"Pause") : tr(L"播放", L"Play"));
  UINT q_flags = MF_STRING | (user_store_.queue.empty() ? (MF_DISABLED | MF_GRAYED) : 0);
  AppendMenuW(menu, q_flags, kCmdTrayPrev, tr(L"上一首", L"Previous"));
  AppendMenuW(menu, q_flags, kCmdTrayNext, tr(L"下一首", L"Next"));
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kCmdTrayShow, tr(L"打开窗口", L"Open Window"));
  AppendMenuW(menu, MF_STRING, kCmdTrayQuit, tr(L"退出众乐乐", L"Quit Muziko"));
  SetForegroundWindow(hwnd_);
  TrackPopupMenu(menu, TPM_RIGHTALIGN | TPM_BOTTOMALIGN, pt.x, pt.y, 0, hwnd_, nullptr);
  PostMessageW(hwnd_, WM_NULL, 0, 0);
  DestroyMenu(menu);
}

void MainWindow::reload_after_store_reset() {
  theme_ = resolve_theme(user_store_.theme);
  reset_gradient_brushes();
  sync_search_edit_theme();
  apply_titlebar_theme();
  dialogs::set_dialog_theme(theme_);
  dialogs::sync_toast_theme();
  player_.on_queue_replaced();
  clear_queue_context();
  cloud_playlists_.clear();
  bootstrap_health();
  if (active_tab_ == MainTab::Mine) load_mine();
  else invalidate();
}

void MainWindow::apply_transfer_imported(const TransferImportResult& res) {
  if (res.kind == "user") {
    user_store_.reload_from_core();
    reload_after_store_reset();
    show_toast(tr_u8("已导入用户数据", "User data imported"), false);
  } else if (res.kind == "vip") {
    if (res.has_vips) vips_ = res.vips;
    else bootstrap_health();
    cloud_playlists_.clear();
    if (active_tab_ == MainTab::Discover) load_discover();
    else tab_loaded(MainTab::Discover) = false;
    if (active_tab_ == MainTab::Mine) load_mine();
    invalidate(true);
    show_toast(tr_u8("已导入平台账号", "Platform accounts imported"), false);
  } else if (res.kind == "sources") {
    clear_remote_caches();
    bootstrap_health(res.health_focus);
    show_toast(res.health_message.empty() ? tr_u8("已导入动态音源", "Dynamic sources imported") : res.health_message, false);
    invalidate();
  }
}

void MainWindow::handle_scheme_url(const std::wstring& uri, bool probe) {
  std::string raw = wide_to_utf8(uri);
  run_bg_task([this, raw, probe]() -> std::function<void()> {
    MuzikoClient cli; TransferImportResult res; std::string err;
    bool ok = cli.transfer_import("", raw, res, err, probe);
    return [this, res = std::move(res), err = std::move(err), ok, probe]() {
      if (!ok) { show_toast(err.empty() ? tr_u8("导入失败", "Import failed") : err, true); return; }
      if (res.kind.empty()) return;
      if (probe) {
        search_query_.clear();
        tab_queries_[static_cast<size_t>(active_tab_)].clear();
        set_search_edit_text("");
        if (active_tab_ == MainTab::Mine) load_mine();
      }
      apply_transfer_imported(res);
    };
  });
}

bool MainWindow::has_visible_update() const {
  return available_update_ && available_update_->has_update && !available_update_->latest_version.empty() &&
         available_update_->latest_version != user_store_.ignored_update_version;
}

void MainWindow::check_for_updates(bool manual, bool force) {
  if (manual) show_toast(tr_u8("正在检查更新…", "Checking for updates…"), false);
  if (update_checking_) return;
  update_checking_ = true;
  run_bg_task([this, manual, force]() -> std::function<void()> {
    MuzikoClient cli; UpdateInfo info; std::string err;
    bool ok = cli.check_update(force, info, err);
    return [this, manual, ok, info = std::move(info), err = std::move(err)]() mutable {
      update_checking_ = false;
      if (!ok) { if (manual) show_toast(err.empty() ? tr_u8("检查更新失败", "Update check failed") : err, true); return; }
      config_.last_update_check_at = std::chrono::duration_cast<std::chrono::seconds>(std::chrono::system_clock::now().time_since_epoch()).count();
      ConfigStore::save(config_);
      bool show = info.has_update && !info.latest_version.empty() && (manual || info.latest_version != user_store_.ignored_update_version);
      if (manual && show && user_store_.ignored_update_version == info.latest_version) {
        user_store_.ignored_update_version.clear(); user_store_.save();
      }
      if (show) available_update_ = info; else available_update_.reset();
      invalidate(false);
      if (manual) { if (show) open_update_dialog(info); else show_toast(tr_u8("当前已是最新版本", "You're up to date"), false); }
    };
  });
}

void MainWindow::open_update_dialog(const UpdateInfo& info) {
  auto act = dialogs::show_update_dialog(hwnd_, info);
  if (act == dialogs::UpdateDialogAction::IgnoreVersion) {
    user_store_.ignored_update_version = info.latest_version; user_store_.save();
    available_update_.reset(); invalidate(false);
    show_toast(tr_u8("已忽略此版本更新提醒", "Ignored this version"), false);
  } else if (act == dialogs::UpdateDialogAction::AppliedAndRestart) {
    really_quit_ = true; DestroyWindow(hwnd_);
  }
}

}  // namespace muziko
