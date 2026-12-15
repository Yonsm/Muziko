#include "ui/dialogs.hpp"
#include "core/muziko_bridge.hpp"
#include "core/muziko_client.hpp"

#include <commctrl.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cwchar>
#include <future>
#include <memory>
#include <mutex>
#include <sstream>
#include <thread>
#include <vector>

namespace muziko::dialogs {

namespace {

constexpr UINT kMsgPromptSubmitDone = WM_APP + 55;
constexpr UINT_PTR kTimerPromptBusy = 702;

struct TextPromptState {
  std::wstring label;
  std::wstring value;
  std::wstring placeholder;
  std::wstring action_label;
  std::wstring action_url;
  std::wstring ok_label;
  std::wstring ok_empty_label;
  std::function<bool(const std::string&, std::string&)> on_submit;
  bool multiline = false;
  bool allow_empty = true;
  bool accepted = false;
  bool done = false;
  bool busy = false;
  bool err_is_danger = true;
  UINT dpi = 96;
  HWND hwnd_edit = nullptr;
  HWND hwnd_err = nullptr;
  HWND hwnd_ok = nullptr;
  HWND hwnd_cancel = nullptr;
  HFONT font = nullptr;
  std::atomic<bool> alive{true};
  std::mutex err_mu;
  std::string pending_err;
};

int scale_px(int dip, UINT dpi) {
  return MulDiv(dip, static_cast<int>(dpi), 96);
}

POINT center_dialog_pos(HWND owner, int w, int h) {
  MONITORINFO mi{sizeof(mi)};
  RECT rc{}, work{0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};
  if (HMONITOR m = MonitorFromWindow(owner, MONITOR_DEFAULTTONEAREST); m && GetMonitorInfoW(m, &mi)) work = mi.rcWork;
  if (!owner || !GetWindowRect(owner, &rc)) rc = work;
  return {std::clamp<int>((rc.left + rc.right - w) / 2, work.left, std::max<int>(work.left, work.right - w)),
          std::clamp<int>((rc.top + rc.bottom - h) / 2, work.top, std::max<int>(work.top, work.bottom - h))};
}

std::wstring read_edit_text(HWND edit) {
  int len = GetWindowTextLengthW(edit);
  std::wstring buf(static_cast<size_t>(len + 1), L'\0');
  GetWindowTextW(edit, buf.data(), len + 1);
  buf.resize(static_cast<size_t>(len));
  return buf;
}

std::string normalize_lf(std::string s) {
  std::string out;
  out.reserve(s.size());
  for (size_t i = 0; i < s.size(); ++i) {
    if (s[i] == '\r' && i + 1 < s.size() && s[i + 1] == '\n') continue;
    out.push_back(s[i]);
  }
  return out;
}

std::string to_crlf(const std::string& s) {
  std::string out;
  out.reserve(s.size() + s.size() / 16);
  for (size_t i = 0; i < s.size(); ++i) {
    if (s[i] == '\n' && (i == 0 || s[i - 1] != '\r')) out.push_back('\r');
    out.push_back(s[i]);
  }
  return out;
}

bool is_http_url(const wchar_t* u) {
  return u && (_wcsnicmp(u, L"http://", 7) == 0 || _wcsnicmp(u, L"https://", 8) == 0);
}

std::wstring escape_td_xml(const std::wstring& s) {
  std::wstring out;
  out.reserve(s.size());
  for (wchar_t c : s) {
    switch (c) {
      case L'&': out += L"&amp;"; break;
      case L'<': out += L"&lt;"; break;
      case L'>': out += L"&gt;"; break;
      case L'"': out += L"&quot;"; break;
      default: out.push_back(c); break;
    }
  }
  return out;
}

bool has_non_space(const std::wstring& s) {
  return std::any_of(s.begin(), s.end(), [](wchar_t c) { return !iswspace(c); });
}

std::wstring resolve_ok_label(const TextPromptState* st, const std::wstring& text) {
  if (!has_non_space(text) && !st->ok_empty_label.empty()) return st->ok_empty_label;
  if (!st->ok_label.empty()) return st->ok_label;
  return tr(L"确定", L"OK");
}

LRESULT CALLBACK prompt_wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<TextPromptState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  switch (msg) {
    case WM_NCCREATE:
      SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
      return TRUE;
    case WM_CREATE: {
      if (!st) return -1;
      UINT dpi = st->dpi ? st->dpi : 96;

      st->font = CreateFontW(-scale_px(15, dpi), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                             DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                             CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_SWISS,
                             L"Microsoft YaHei UI");

      int pad = scale_px(16, dpi), content_w = scale_px(408, dpi), edit_y = scale_px(16, dpi);
      if (!st->label.empty()) {
        int label_h = scale_px(22, dpi);
        if (HDC hdc = GetDC(hwnd)) {
          HGDIOBJ old = SelectObject(hdc, st->font);
          RECT calc{0, 0, content_w, 0};
          DrawTextW(hdc, st->label.c_str(), -1, &calc, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX);
          SelectObject(hdc, old);
          ReleaseDC(hwnd, hdc);
          label_h = std::clamp<int>(calc.bottom, label_h, scale_px(120, dpi));
        }
        HWND lbl = CreateWindowExW(0, L"STATIC", st->label.c_str(),
                                   WS_CHILD | WS_VISIBLE | SS_NOPREFIX,
                                   pad, scale_px(14, dpi), content_w, label_h,
                                   hwnd, nullptr, nullptr, nullptr);
        SendMessageW(lbl, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
        edit_y = scale_px(22, dpi) + label_h;
      }

      DWORD edit_style = WS_CHILD | WS_VISIBLE | WS_BORDER | WS_TABSTOP | ES_AUTOHSCROLL;
      int edit_h = scale_px(28, dpi);
      if (st->multiline) {
        edit_style = WS_CHILD | WS_VISIBLE | WS_BORDER | WS_TABSTOP |
                     ES_MULTILINE | ES_AUTOVSCROLL | ES_AUTOHSCROLL | WS_VSCROLL | WS_HSCROLL;
        edit_h = scale_px(96, dpi);
      }
      st->hwnd_edit = CreateWindowExW(WS_EX_CLIENTEDGE, L"EDIT", st->multiline ? L"" : st->value.c_str(),
                                      edit_style, pad, edit_y, content_w, edit_h,
                                      hwnd, reinterpret_cast<HMENU>(101), nullptr, nullptr);
      SendMessageW(st->hwnd_edit, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
      if (st->multiline) {
        SendMessageW(st->hwnd_edit, EM_SETLIMITTEXT, 0, 0);
        if (!st->value.empty()) SetWindowTextW(st->hwnd_edit, st->value.c_str());
      }
      if (!st->placeholder.empty() && !st->multiline) {
        SendMessageW(st->hwnd_edit, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(st->placeholder.c_str()));
      }

      int btn_y = edit_y + edit_h + scale_px(14, dpi), btn_w = scale_px(82, dpi), btn_h = scale_px(30, dpi);
      if (st->on_submit) {
        st->hwnd_err = CreateWindowExW(0, L"STATIC", L"", WS_CHILD | SS_NOPREFIX | SS_CENTERIMAGE | SS_ENDELLIPSIS,
                                       pad, btn_y, scale_px(228, dpi), btn_h,
                                       hwnd, nullptr, nullptr, nullptr);
        SendMessageW(st->hwnd_err, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
      }
      if (!st->action_label.empty() && !st->action_url.empty()) {
        HWND act_btn = CreateWindowExW(0, L"BUTTON", st->action_label.c_str(),
                                       WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON,
                                       pad, btn_y, scale_px(128, dpi), btn_h, hwnd,
                                       reinterpret_cast<HMENU>(102), nullptr, nullptr);
        SendMessageW(act_btn, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
      }
      std::wstring init_ok = resolve_ok_label(st.get(), st->value);
      st->hwnd_ok = CreateWindowExW(0, L"BUTTON", init_ok.c_str(),
                                    WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_DEFPUSHBUTTON,
                                    scale_px(252, dpi), btn_y, btn_w, btn_h, hwnd,
                                    reinterpret_cast<HMENU>(IDOK), nullptr, nullptr);
      st->hwnd_cancel = CreateWindowExW(0, L"BUTTON", tr(L"取消", L"Cancel"),
                                        WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON,
                                        scale_px(342, dpi), btn_y, btn_w, btn_h, hwnd,
                                        reinterpret_cast<HMENU>(IDCANCEL), nullptr, nullptr);
      SendMessageW(st->hwnd_ok, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
      SendMessageW(st->hwnd_cancel, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
      if (!st->allow_empty) EnableWindow(st->hwnd_ok, has_non_space(st->value) ? TRUE : FALSE);

      RECT win_rc{}, cli_rc{};
      GetWindowRect(hwnd, &win_rc);
      GetClientRect(hwnd, &cli_rc);
      if (int extra = (btn_y + btn_h + scale_px(16, dpi)) - (cli_rc.bottom - cli_rc.top); extra > 0) {
        SetWindowPos(hwnd, nullptr, win_rc.left, win_rc.top - extra / 2,
                     win_rc.right - win_rc.left, (win_rc.bottom - win_rc.top) + extra,
                     SWP_NOZORDER | SWP_NOACTIVATE);
      }
      if (st->value.empty()) SetFocus(st->hwnd_edit);
      return 0;
    }
    case WM_CTLCOLORSTATIC:
      if (st && st->hwnd_err && reinterpret_cast<HWND>(lp) == st->hwnd_err) {
        SetTextColor(reinterpret_cast<HDC>(wp), st->err_is_danger ? RGB(217, 45, 32) : GetSysColor(COLOR_GRAYTEXT));
        SetBkMode(reinterpret_cast<HDC>(wp), TRANSPARENT);
        return reinterpret_cast<LRESULT>(GetSysColorBrush(COLOR_WINDOW));
      }
      break;
    case WM_TIMER:
      if (wp == kTimerPromptBusy && st) {
        KillTimer(hwnd, kTimerPromptBusy);
        if (st->busy && st->hwnd_err) {
          st->err_is_danger = false;
          SetWindowTextW(st->hwnd_err, has_non_space(st->value) ? tr(L"正在检查连接…", L"Checking connection…") : tr(L"正在切回内置核心…", L"Switching to built-in core…"));
          ShowWindow(st->hwnd_err, SW_SHOW);
          InvalidateRect(st->hwnd_err, nullptr, TRUE);
        }
        return 0;
      }
      break;
    case kMsgPromptSubmitDone:
      if (st) {
        KillTimer(hwnd, kTimerPromptBusy);
        st->busy = false;
        if (wp) {
          st->accepted = true;
          st->done = true;
          DestroyWindow(hwnd);
        } else {
          std::string err;
          { std::lock_guard<std::mutex> lk(st->err_mu); err = st->pending_err; }
          SendMessageW(st->hwnd_edit, EM_SETREADONLY, FALSE, 0);
          if (st->hwnd_err) {
            st->err_is_danger = true;
            SetWindowTextW(st->hwnd_err, utf8_to_wide(err.empty() ? tr_u8("连接失败", "Connection failed") : err).c_str());
            ShowWindow(st->hwnd_err, SW_SHOW);
            InvalidateRect(st->hwnd_err, nullptr, TRUE);
          }
          SetFocus(st->hwnd_edit);
        }
      }
      return 0;
    case WM_COMMAND:
      if (LOWORD(wp) == 102 && st && is_http_url(st->action_url.c_str())) {
        ShellExecuteW(hwnd, L"open", st->action_url.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
        return 0;
      }
      if (LOWORD(wp) == 101 && HIWORD(wp) == EN_CHANGE && st && st->hwnd_ok) {
        if (!st->busy) {
          if (st->hwnd_err) ShowWindow(st->hwnd_err, SW_HIDE);
          std::wstring cur = read_edit_text(st->hwnd_edit);
          if (!st->allow_empty) EnableWindow(st->hwnd_ok, has_non_space(cur) ? TRUE : FALSE);
          if (!st->ok_label.empty() || !st->ok_empty_label.empty()) {
            std::wstring lbl = resolve_ok_label(st.get(), cur);
            SetWindowTextW(st->hwnd_ok, lbl.c_str());
          }
        }
        return 0;
      }
      if (LOWORD(wp) == IDOK && st) {
        if (st->busy) return 0;
        if (!st->allow_empty && st->hwnd_ok && !IsWindowEnabled(st->hwnd_ok)) return 0;
        st->value = read_edit_text(st->hwnd_edit);
        if (st->on_submit) {
          st->busy = true;
          SendMessageW(st->hwnd_edit, EM_SETREADONLY, TRUE, 0);
          SetTimer(hwnd, kTimerPromptBusy, 150, nullptr);
          std::string utf8 = wide_to_utf8(st->value);
          std::thread([hwnd, st, utf8]() {
            std::string err;
            bool ok = st->on_submit(utf8, err);
            if (!st->alive.load()) return;
            if (!ok) { std::lock_guard<std::mutex> lk(st->err_mu); st->pending_err = err; }
            PostMessageW(hwnd, kMsgPromptSubmitDone, ok ? 1 : 0, 0);
          }).detach();
          return 0;
        }
        st->accepted = true;
        st->done = true;
        DestroyWindow(hwnd);
        return 0;
      }
      if (LOWORD(wp) == IDCANCEL && st) {
        if (st->busy) return 0;
        st->accepted = false;
        st->done = true;
        DestroyWindow(hwnd);
        return 0;
      }
      break;
    case WM_CLOSE:
      if (st && st->busy) return 0;
      if (st) {
        st->accepted = false;
        st->done = true;
      }
      DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      KillTimer(hwnd, kTimerPromptBusy);
      if (st) {
        st->alive.store(false);
        if (st->font) {
          DeleteObject(st->font);
          st->font = nullptr;
        }
      }
      return 0;
    default:
      break;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

template <typename DialogT, typename ConfigureFn>
bool run_file_dialog(REFCLSID clsid, HWND owner, const std::wstring& title,
                     ConfigureFn configure, std::wstring& path_out) {
  Microsoft::WRL::ComPtr<DialogT> dlg;
  if (FAILED(CoCreateInstance(clsid, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(dlg.GetAddressOf())))) return false;
  configure(dlg.Get());
  dlg->SetTitle(title.c_str());
  if (FAILED(dlg->Show(owner))) return false;
  Microsoft::WRL::ComPtr<IShellItem> item;
  PWSTR path = nullptr;
  if (FAILED(dlg->GetResult(item.GetAddressOf())) || !item ||
      FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) || !path) return false;
  path_out = path;
  CoTaskMemFree(path);
  return !path_out.empty();
}

}  // namespace

bool pick_folder(HWND owner, const std::wstring& title, std::string& path_utf8_out) {
  std::wstring wpath;
  bool ok = run_file_dialog<IFileOpenDialog>(CLSID_FileOpenDialog, owner, title, [](IFileOpenDialog* dlg) {
    DWORD opts = 0;
    dlg->GetOptions(&opts);
    dlg->SetOptions(opts | FOS_PICKFOLDERS | FOS_PATHMUSTEXIST);
  }, wpath);
  if (ok) path_utf8_out = wide_to_utf8(wpath);
  return ok && !path_utf8_out.empty();
}


bool prompt_text(HWND owner, const std::wstring& title, const std::wstring& label,
                 const std::string& initial_utf8, bool multiline,
                 std::string& value_utf8_out, bool allow_empty,
                 const std::wstring& placeholder,
                 const std::wstring& action_label,
                 const std::wstring& action_url,
                 const std::wstring& ok_label,
                 const std::wstring& ok_empty_label,
                 std::function<bool(const std::string&, std::string&)> on_submit) {
  static bool registered = false;
  const wchar_t* cls_name = L"MuzikoPromptDialogClass";
  if (!registered) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = prompt_wnd_proc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    wc.lpszClassName = cls_name;
    RegisterClassExW(&wc);
    registered = true;
  }

  auto st = std::make_shared<TextPromptState>();
  st->label = label;
  st->value = utf8_to_wide(initial_utf8);
  st->placeholder = placeholder;
  st->action_label = action_label;
  st->action_url = action_url;
  st->ok_label = ok_label;
  st->ok_empty_label = ok_empty_label;
  st->on_submit = std::move(on_submit);
  st->multiline = multiline;
  st->allow_empty = allow_empty;
  st->dpi = owner ? GetDpiForWindow(owner) : 96;

  int w = scale_px(456, st->dpi);
  int h = scale_px(multiline ? 240 : (label.empty() ? 136 : 172), st->dpi);
  POINT p = center_dialog_pos(owner, w, h);
  HWND dlg = CreateWindowExW(
      WS_EX_DLGMODALFRAME, cls_name, title.c_str(),
      WS_POPUP | WS_CAPTION | WS_SYSMENU,
      p.x, p.y, w, h, owner, nullptr, GetModuleHandleW(nullptr), &st);
  if (!dlg) return false;

  if (owner) EnableWindow(owner, FALSE);
  ShowWindow(dlg, SW_SHOW);
  UpdateWindow(dlg);

  MSG msg{};
  BOOL gm = 1;
  while (!st->done && (gm = GetMessageW(&msg, nullptr, 0, 0)) > 0) {
    if (!multiline && msg.message == WM_KEYDOWN && msg.wParam == VK_RETURN) {
      SendMessageW(dlg, WM_COMMAND, IDOK, 0);
      continue;
    }
    if (msg.message == WM_KEYDOWN && msg.wParam == VK_ESCAPE) {
      SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0);
      continue;
    }
    if (!IsDialogMessageW(dlg, &msg)) {
      TranslateMessage(&msg);
      DispatchMessageW(&msg);
    }
  }
  st->alive.store(false);
  if (IsWindow(dlg)) {
    DestroyWindow(dlg);
  }
  if (gm == 0) {
    PostQuitMessage(static_cast<int>(msg.wParam));
  }

  if (owner) {
    EnableWindow(owner, TRUE);
    SetForegroundWindow(owner);
    SetActiveWindow(owner);
    SetFocus(owner);
  }
  if (!st->accepted) return false;
  value_utf8_out = wide_to_utf8(st->value);
  return true;
}


namespace {

HRESULT CALLBACK about_task_cb(HWND hwnd, UINT msg, WPARAM, LPARAM lp, LONG_PTR ref) {
  if (msg == TDN_HYPERLINK_CLICKED && lp) {
    const wchar_t* url = reinterpret_cast<LPCWSTR>(lp);
    if (wcsncmp(url, L"cmd:", 4) == 0 && ref) {
      *reinterpret_cast<std::wstring*>(ref) = url + 4;
      SendMessageW(hwnd, TDM_CLICK_BUTTON, IDCLOSE, 0);
    } else if (is_http_url(url)) {
      ShellExecuteW(hwnd, L"open", url, nullptr, nullptr, SW_SHOWNORMAL);
    }
  }
  return S_OK;
}

}  // namespace

AboutAction show_about(HWND owner, const ServiceSummary& summary,
                       const UserStore& personal,
                       std::wstring* out_cmd) {
  bool is_rem = summary.is_remote();
  std::wstring mode_str = is_rem
                              ? (summary.read_only ? tr(L"远程 · 只读", L"Remote · Read-only") : tr(L"远程服务", L"Remote Service"))
                              : tr(L"内置核心", L"Built-in Core");
  if (is_rem && !summary.remote_error.empty()) mode_str += tr(L"（未连接）", L" (Disconnected)");
  auto link_opt = [](const wchar_t* cmd, const std::wstring& label, bool active) {
    return std::wstring(L"<a href=\"cmd:") + cmd + L"\">" + label + (active ? L" ✓" : L"") + L"</a>";
  };
  std::wostringstream ss;
  ss << tr(L"【应用设置】\n", L"[Settings]\n")
     << tr(L"界面主题：", L"Theme: ")
     << link_opt(L"theme:fam_red", tr(L"绯红", L"Crimson"), personal.theme == "auto" || personal.theme == "porcelain" || personal.theme == "obsidian" || personal.theme.empty()) << L"  "
     << link_opt(L"theme:fam_green", tr(L"翠微", L"Mint"), personal.theme == "mint-auto" || personal.theme == "mint" || personal.theme == "forest") << L"  "
     << link_opt(L"theme:paper", tr(L"素笺", L"Paper"), personal.theme == "paper") << L"  |  "
     << (personal.theme == "paper"
             ? tr(L"浅色  暗色  自动\n", L"Light  Dark  Auto\n")
             : (link_opt(L"theme:mode_light", tr(L"浅色", L"Light"), personal.theme == "porcelain" || personal.theme == "mint") + L"  " +
                link_opt(L"theme:mode_dark", tr(L"暗色", L"Dark"), personal.theme == "obsidian" || personal.theme == "forest") + L"  " +
                link_opt(L"theme:mode_auto", tr(L"自动", L"Auto"), personal.theme == "auto" || personal.theme == "mint-auto" || personal.theme.empty()) + L"\n"))
     << tr(L"播放音质：", L"Audio Quality: ")
     << link_opt(L"qual:standard", tr(L"标准", L"Standard"), personal.quality == AudioQuality::Standard) << L"  "
     << link_opt(L"qual:high", tr(L"极高", L"High"), personal.quality == AudioQuality::High) << L"  "
     << link_opt(L"qual:lossless", tr(L"无损", L"Lossless"), personal.quality == AudioQuality::Lossless) << L"\n";
  if (summary.read_only) {
    ss << tr(L"动态音源：由主用户管理\n", L"Sources: Managed by host\n");
  } else {
    ss << tr(L"动态音源：<a href=\"cmd:src_sw\">管理</a>  <a href=\"cmd:tf:sources\">迁移</a>\n", L"Sources: <a href=\"cmd:src_sw\">Manage</a>  <a href=\"cmd:tf:sources\">Transfer</a>\n");
  }
  if (!summary.vip_sources().empty()) {
    ss << tr(L"平台账号：<a href=\"cmd:vip\">", L"Accounts: <a href=\"cmd:vip\">") << (summary.read_only ? tr(L"查看", L"View") : tr(L"管理", L"Manage")) << L"</a>";
    if (!summary.read_only) ss << tr(L"  <a href=\"cmd:tf:vip\">迁移</a>", L"  <a href=\"cmd:tf:vip\">Transfer</a>");
    ss << L"\n";
  }
  ss << tr(L"用户数据：<a href=\"cmd:clear\">清除</a>  <a href=\"cmd:tf:user\">迁移</a>\n", L"User Data: <a href=\"cmd:clear\">Clear</a>  <a href=\"cmd:tf:user\">Transfer</a>\n");
  ss << tr(L"核心服务：", L"Core Service: ");
  if (is_rem) {
    if (!summary.remote_url.empty()) {
      ss << L"<a href=\"cmd:copy_core\">" << escape_td_xml(utf8_to_wide(summary.remote_url)) << L"</a>";
    } else {
      ss << tr(L"远程服务", L"Remote Service");
    }
    if (!summary.remote_error.empty()) {
      ss << tr(L"（未连接）", L" (Disconnected)");
    } else if (summary.read_only) {
      ss << tr(L" · 只读", L" · Read-only");
    }
  } else {
    ss << mode_str << tr(L"  <a href=\"cmd:pick_dir\">选择目录</a>", L"  <a href=\"cmd:pick_dir\">Choose Folder</a>");
  }
  ss << L"\n";
  if (!is_rem && !summary.root_dir.empty()) {
    ss << tr(L"曲库目录：", L"Music Folder: ") << escape_td_xml(utf8_to_wide(summary.root_dir)) << L"\n";
  }
  if (is_rem) {
    ss << tr(L"服务代理：<a href=\"cmd:proxy\">", L"Server Proxy: <a href=\"cmd:proxy\">") << (personal.force_proxy ? tr(L"开启", L"On") : tr(L"关闭", L"Off")) << L"</a>\n";
  }
  if (!is_rem || summary.remote_error.empty()) {
    json::Value about_res;
    bool about_ok = false;
    auto fetch_about = [](json::Value& out) {
      std::string err;
      return MuzikoClient::invoke("about", {}, out, err);
    };
    if (!is_rem) {
      about_ok = fetch_about(about_res);
    } else {
      auto prom = std::make_shared<std::promise<std::pair<bool, json::Value>>>();
      auto cancelled = std::make_shared<std::atomic<bool>>(false);
      auto fut = prom->get_future();
      std::thread([prom, cancelled, fetch_about]() {
        json::Value res;
        bool ok = (!cancelled->load() && MuzikoBridge::instance().is_open()) ? fetch_about(res) : false;
        if (!cancelled->load()) prom->set_value({ok, std::move(res)});
      }).detach();
      if (fut.wait_for(std::chrono::milliseconds(400)) == std::future_status::ready) {
        auto [ok, res] = fut.get();
        about_ok = ok;
        about_res = std::move(res);
      } else {
        cancelled->store(true);
      }
    }
    if (about_ok) {
      if (auto rows = about_res.get("rows"); rows && rows->as_array() && !rows->as_array()->empty()) {
        ss << tr(L"\n【应用信息】\n", L"\n[App Info]\n");
        for (const auto& item : *rows->as_array()) {
          auto r = item.as_array();
          if (!r || r->size() < 2) continue;
          std::string k = (*r)[0].as_string(), v = (*r)[1].as_string();
          std::string u = r->size() > 2 ? (*r)[2].as_string() : "";
          if (k.empty()) continue;
          std::wstring wk = escape_td_xml(utf8_to_wide(k));
          std::wstring wv = escape_td_xml(utf8_to_wide(v));
          std::wstring wu = utf8_to_wide(u);
          ss << wk << tr(L"：", L": ");
          if (!wu.empty() && is_http_url(wu.c_str())) ss << L"<a href=\"" << escape_td_xml(wu) << L"\">" << wv << L" ↗</a>\n";
          else ss << wv << L"\n";
        }
      }
    }
  }
  ss << tr(L"\n【快捷按键】\n"
     L"播放 / 暂停：Space      上首 / 下首：← / →\n"
     L"快退 / 快进：Shift+←/→  音量 / 静音：Ctrl+↑↓ / M\n"
     L"歌词 / 队列：L / Q      收藏曲目：F\n"
     L"切页 / 搜索：Ctrl+1–5 / /  关闭 / 返回：Esc",
     L"\n[Shortcuts]\n"
     L"Play / Pause: Space     Prev / Next: ← / →\n"
     L"Seek: Shift+←/→         Volume / Mute: Ctrl+↑↓ / M\n"
     L"Lyrics / Queue: L / Q   Favorite: F\n"
     L"Tabs / Search: Ctrl+1–5 / /  Close / Back: Esc");

  std::wstring content = ss.str();
  std::wstring clicked_cmd;
  constexpr int kBtnSwitch = 1001;
  constexpr int kBtnOpenWeb = 1002;
  TASKDIALOG_BUTTON btns[2]{};
  UINT btn_count = 0;
  if (is_rem) btns[btn_count++] = {kBtnOpenWeb, tr(L"打开远程网页 ↗", L"Open Web UI ↗")};
  btns[btn_count++] = {kBtnSwitch, tr(L"切换核心服务", L"Switch Core")};
  TASKDIALOGCONFIG cfg{};
  cfg.cbSize = sizeof(cfg);
  cfg.hwndParent = owner;
  cfg.dwFlags = TDF_ENABLE_HYPERLINKS | TDF_ALLOW_DIALOG_CANCELLATION | TDF_POSITION_RELATIVE_TO_WINDOW;
  cfg.dwCommonButtons = TDCBF_CLOSE_BUTTON;
  cfg.pszWindowTitle = tr(L"偏好设置 · 众乐乐", L"Settings · Muziko");
  cfg.pszMainInstruction = tr(L"Muziko · 众乐乐", L"Muziko");
  cfg.pszContent = content.c_str();
  cfg.pButtons = btns;
  cfg.cButtons = btn_count;
  cfg.nDefaultButton = IDCLOSE;
  cfg.pfCallback = about_task_cb;
  cfg.lpCallbackData = reinterpret_cast<LONG_PTR>(&clicked_cmd);

  int pressed = IDCLOSE;
  if (SUCCEEDED(TaskDialogIndirect(&cfg, &pressed, nullptr, nullptr))) {
    if (!clicked_cmd.empty()) {
      if (out_cmd) *out_cmd = clicked_cmd;
      return AboutAction::Command;
    }
    if (pressed == kBtnOpenWeb && !summary.remote_url.empty()) {
      std::wstring u = utf8_to_wide(summary.remote_url);
      if (is_http_url(u.c_str())) ShellExecuteW(owner, L"open", u.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
      return AboutAction::Close;
    }
    if (pressed == kBtnSwitch) return AboutAction::SwitchCore;
  }
  return AboutAction::Close;
}

std::wstring show_vip_dialog(HWND owner, const ServiceSummary& summary,
                             const std::vector<VIPStatus>& vip_list) {
  auto vips = summary.vip_sources();
  std::wostringstream ss;
  ss << (summary.read_only
             ? tr(L"当前连接为只读模式，平台账号由主用户统一管理。\n\n", L"Read-only mode: platform accounts are managed by the host.\n\n")
             : tr(L"支持扫码或输入凭据登录各平台账号，解锁高音质、云歌单与推送。\n\n", L"Sign in with QR or Cookie to unlock high quality audio and cloud playlists.\n\n"));
  for (size_t i = 0; i < vips.size(); ++i) {
    if (i > 0) ss << L"\n";
    const auto& m = vips[i];
    auto it = std::find_if(vip_list.begin(), vip_list.end(),
                           [&](const VIPStatus& v) { return v.platform == m.id && v.logged_in; });
    bool logged = (it != vip_list.end());
    const wchar_t* st = !logged ? tr(L"未登录", L"Not signed in")
                      : (it->token_state == "valid" ? tr(L"有效", L"Valid") : (it->token_state == "invalid" ? tr(L"已失效", L"Expired") : tr(L"待验证", L"Unverified")));
    ss << escape_td_xml(utf8_to_wide(m.name.empty() ? m.id : m.name)) << tr(L"（", L" (") << st << tr(L"）", L")");
    if (!summary.read_only) {
      if (m.supports_qr) ss << L"  <a href=\"cmd:qr:" << i << tr(L"\">扫码登录</a>", L"\">Scan</a>");
      ss << L"  <a href=\"cmd:manual:" << i << tr(L"\">输入凭据</a>", L"\">Cookie</a>");
      if (logged) ss << L"  <a href=\"cmd:logout:" << i << tr(L"\">退出</a>", L"\">Sign Out</a>");
    }
  }
  std::wstring content = ss.str(), clicked;
  TASKDIALOGCONFIG cfg{};
  cfg.cbSize = sizeof(cfg);
  cfg.hwndParent = owner;
  cfg.dwFlags = TDF_ENABLE_HYPERLINKS | TDF_ALLOW_DIALOG_CANCELLATION | TDF_POSITION_RELATIVE_TO_WINDOW;
  cfg.dwCommonButtons = TDCBF_CLOSE_BUTTON;
  cfg.pszWindowTitle = tr(L"平台账号 · 众乐乐", L"Accounts · Muziko");
  cfg.pszContent = content.c_str();
  cfg.pfCallback = about_task_cb;
  cfg.lpCallbackData = reinterpret_cast<LONG_PTR>(&clicked);
  TaskDialogIndirect(&cfg, nullptr, nullptr, nullptr);
  return clicked;
}

bool confirm_action(HWND owner, const std::wstring& title, const std::wstring& message) {
  return MessageBoxW(owner, message.c_str(), title.c_str(),
                     MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2) == IDYES;
}

namespace {

std::vector<uint8_t> decode_base64(const std::string& in) {
  std::vector<uint8_t> out;
  out.reserve(in.size() * 3 / 4);
  int val = 0, valb = -8;
  for (unsigned char c : in) {
    int d = (c >= 'A' && c <= 'Z') ? c - 'A' : (c >= 'a' && c <= 'z') ? c - 'a' + 26
          : (c >= '0' && c <= '9') ? c - '0' + 52 : (c == '+') ? 62 : (c == '/') ? 63 : -1;
    if (d < 0) continue;
    val = (val << 6) + d;
    if ((valb += 6) >= 0) {
      out.push_back(static_cast<uint8_t>((val >> valb) & 0xFF));
      valb -= 8;
    }
  }
  return out;
}

HBITMAP decode_png_hbitmap(const std::vector<uint8_t>& bytes, int& w_out, int& h_out) {
  w_out = h_out = 0;
  if (bytes.empty()) return nullptr;
  using Microsoft::WRL::ComPtr;
  ComPtr<IWICImagingFactory> fac;
  ComPtr<IWICStream> stream;
  ComPtr<IWICBitmapDecoder> dec;
  ComPtr<IWICBitmapFrameDecode> frame;
  ComPtr<IWICFormatConverter> conv;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&fac))) ||
      FAILED(fac->CreateStream(&stream)) ||
      FAILED(stream->InitializeFromMemory(const_cast<BYTE*>(bytes.data()), static_cast<DWORD>(bytes.size()))) ||
      FAILED(fac->CreateDecoderFromStream(stream.Get(), nullptr, WICDecodeMetadataCacheOnLoad, &dec)) ||
      FAILED(dec->GetFrame(0, &frame)) || FAILED(fac->CreateFormatConverter(&conv)) ||
      FAILED(conv->Initialize(frame.Get(), GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone, nullptr, 0.0, WICBitmapPaletteTypeCustom)))
    return nullptr;
  UINT w = 0, h = 0;
  conv->GetSize(&w, &h);
  if (!w || !h) return nullptr;
  BITMAPINFO bmi{};
  bmi.bmiHeader = {sizeof(BITMAPINFOHEADER), static_cast<LONG>(w), -static_cast<LONG>(h), 1, 32, BI_RGB, 0, 0, 0, 0, 0};
  void* bits = nullptr;
  HBITMAP bmp = CreateDIBSection(nullptr, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
  if (!bmp || !bits || FAILED(conv->CopyPixels(nullptr, w * 4, w * h * 4, static_cast<BYTE*>(bits)))) {
    if (bmp) DeleteObject(bmp);
    return nullptr;
  }
  w_out = static_cast<int>(w);
  h_out = static_cast<int>(h);
  return bmp;
}

void paint_qr_box(HDC hdc, const RECT& r, HBITMAP bmp, int bw, int bh, UINT dpi) {
  FillRect(hdc, &r, static_cast<HBRUSH>(GetStockObject(WHITE_BRUSH)));
  FrameRect(hdc, &r, static_cast<HBRUSH>(GetStockObject(LTGRAY_BRUSH)));
  if (!bmp || bw <= 0 || bh <= 0) return;
  HDC mem = CreateCompatibleDC(hdc);
  HGDIOBJ old = SelectObject(mem, bmp);
  SetStretchBltMode(hdc, COLORONCOLOR);
  int p = scale_px(12, dpi);
  StretchBlt(hdc, r.left + p, r.top + p, (r.right - r.left) - p * 2, (r.bottom - r.top) - p * 2,
             mem, 0, 0, bw, bh, SRCCOPY);
  SelectObject(mem, old);
  DeleteDC(mem);
}

constexpr UINT kMsgQrLoaded = WM_APP + 61, kMsgQrPolled = WM_APP + 62;
constexpr UINT_PTR kTimerQrPoll = 701;
constexpr int kIdQrManual = 4002;

struct QRDialogState {
  std::string platform, session_id, pending_sid, pending_err;
  std::wstring platform_name;
  std::vector<uint8_t> pending_png;
  std::vector<VIPStatus> result_vips;
  VIPQRPoll pending_poll;
  bool has_result_vips = false, done = false, is_failed = false, is_refresh = false;
  QRLoginOutcome outcome = QRLoginOutcome::Cancelled;
  UINT dpi = 96;
  HFONT font = nullptr;
  HWND hwnd_status = nullptr;
  HBITMAP qr_bmp = nullptr;
  int qr_w = 0, qr_h = 0;
  RECT qr_rect{};
  std::atomic<bool> alive{true}, polling{false};
  std::atomic<int> gen{0};
  std::mutex mu;
};

void start_qr_fetch(HWND hwnd, const std::shared_ptr<QRDialogState>& st, bool refresh = false) {
  KillTimer(hwnd, kTimerQrPoll);
  st->session_id.clear();
  st->is_failed = false;
  st->is_refresh = refresh;
  SetWindowTextW(st->hwnd_status, refresh ? tr(L"正在刷新二维码…", L"Refreshing QR code…") : tr(L"正在获取二维码…", L"Fetching QR code…"));
  InvalidateRect(st->hwnd_status, nullptr, TRUE);
  int my_gen = ++st->gen;
  std::thread([hwnd, st, pf = st->platform, my_gen]() {
    MuzikoClient cli; VIPQRStart res; std::string err;
    bool ok = cli.start_vip_qr(pf, res, err);
    if (!st->alive.load() || st->gen.load() != my_gen) return;
    {
      std::lock_guard<std::mutex> lk(st->mu);
      st->pending_sid = ok ? res.id : "";
      st->pending_png = ok ? decode_base64(res.image_b64) : std::vector<uint8_t>{};
      st->pending_err = ok ? "" : (err.empty() ? tr_u8("获取二维码失败", "Failed to get QR code") : err);
    }
    if (st->alive.load()) PostMessageW(hwnd, kMsgQrLoaded, static_cast<WPARAM>(my_gen), ok ? 1 : 0);
  }).detach();
}

LRESULT CALLBACK qr_dialog_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<QRDialogState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  switch (msg) {
    case WM_NCCREATE:
      SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
      return TRUE;
    case WM_CREATE: {
      if (!st) return -1;
      st->dpi = GetDpiForWindow(hwnd);
      auto S = [&](int d) { return scale_px(d, st->dpi); };
      NONCLIENTMETRICSW ncm{sizeof(ncm)};
      SystemParametersInfoW(SPI_GETNONCLIENTMETRICS, sizeof(ncm), &ncm, 0);
      ncm.lfMessageFont.lfHeight = -S(13);
      st->font = CreateFontIndirectW(&ncm.lfMessageFont);
      RECT rc{}; GetClientRect(hwnd, &rc);
      int cw = rc.right - rc.left, ch = rc.bottom - rc.top, pad = S(22), qr_sz = S(288);
      int qr_x = (cw - qr_sz) / 2, qr_y = S(48);
      st->qr_rect = {qr_x, qr_y, qr_x + qr_sz, qr_y + qr_sz};
      auto mk = [&](const wchar_t* cls, const wchar_t* txt, DWORD style, int x, int y, int w, int h, int id) {
        HWND c = CreateWindowExW(0, cls, txt, WS_CHILD | WS_VISIBLE | style, x, y, w, h, hwnd,
                                 id ? reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)) : nullptr, nullptr, nullptr);
        SendMessageW(c, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
        return c;
      };
      std::wstring qr_hint = tr(L"使用 ", L"Scan with ") + st->platform_name + tr(L" 扫描二维码登录（点击二维码刷新）", L" to sign in (click QR to refresh)");
      mk(L"STATIC", qr_hint.c_str(), SS_CENTER, pad, S(18), cw - pad * 2, S(22), 0);
      st->hwnd_status = mk(L"STATIC", tr(L"正在获取二维码…", L"Fetching QR code…"), SS_CENTER, pad, qr_y + qr_sz + S(12), cw - pad * 2, S(24), 0);
      int bh = S(30), by = ch - S(18) - bh;
      mk(L"BUTTON", tr(L"凭据", L"Cookie"), WS_TABSTOP | BS_PUSHBUTTON, pad, by, S(84), bh, kIdQrManual);
      mk(L"BUTTON", tr(L"关闭", L"Close"), WS_TABSTOP | BS_PUSHBUTTON, cw - pad - S(76), by, S(76), bh, IDCANCEL);
      start_qr_fetch(hwnd, st, false);
      return 0;
    }
    case WM_PAINT: {
      PAINTSTRUCT ps{}; HDC hdc = BeginPaint(hwnd, &ps);
      if (st) paint_qr_box(hdc, st->qr_rect, st->qr_bmp, st->qr_w, st->qr_h, st->dpi);
      EndPaint(hwnd, &ps);
      return 0;
    }
    case WM_SETCURSOR:
      if (st && LOWORD(lp) == HTCLIENT) {
        POINT pt{};
        if (GetCursorPos(&pt) && ScreenToClient(hwnd, &pt) && PtInRect(&st->qr_rect, pt)) {
          SetCursor(LoadCursorW(nullptr, IDC_HAND));
          return TRUE;
        }
      }
      break;
    case WM_LBUTTONUP:
      if (st) {
        POINT pt{static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))};
        if (PtInRect(&st->qr_rect, pt)) { start_qr_fetch(hwnd, st, true); return 0; }
      }
      break;
    case kMsgQrLoaded: {
      if (!st || static_cast<int>(wp) != st->gen.load()) return 0;
      std::string sid, err; std::vector<uint8_t> png;
      { std::lock_guard<std::mutex> lk(st->mu); sid = st->pending_sid; png = std::move(st->pending_png); err = st->pending_err; }
      if (!lp || sid.empty()) {
        st->is_failed = true;
        SetWindowTextW(st->hwnd_status, utf8_to_wide(err).c_str());
        InvalidateRect(st->hwnd_status, nullptr, TRUE);
        return 0;
      }
      st->session_id = sid;
      if (st->qr_bmp) DeleteObject(st->qr_bmp);
      st->qr_bmp = decode_png_hbitmap(png, st->qr_w, st->qr_h);
      SetWindowTextW(st->hwnd_status, st->is_refresh ? tr(L"二维码已刷新，等待扫码…", L"QR refreshed, waiting for scan…") : tr(L"等待扫码…", L"Waiting for scan…"));
      InvalidateRect(hwnd, &st->qr_rect, FALSE);
      SetTimer(hwnd, kTimerQrPoll, 2000, nullptr);
      return 0;
    }
    case WM_TIMER:
      if (wp == kTimerQrPoll && st && !st->session_id.empty() && !st->polling.exchange(true)) {
        std::thread([hwnd, st, pf = st->platform, sid = st->session_id, g = st->gen.load()]() {
          MuzikoClient cli; VIPQRPoll pr; std::string err;
          bool ok = cli.poll_vip_qr(pf, sid, pr, err);
          st->polling.store(false);
          if (!ok || !st->alive.load() || st->gen.load() != g) return;
          { std::lock_guard<std::mutex> lk(st->mu); st->pending_poll = std::move(pr); }
          if (st->alive.load()) PostMessageW(hwnd, kMsgQrPolled, static_cast<WPARAM>(g), 0);
        }).detach();
      }
      return 0;
    case kMsgQrPolled: {
      if (!st || static_cast<int>(wp) != st->gen.load()) return 0;
      VIPQRPoll pr;
      { std::lock_guard<std::mutex> lk(st->mu); pr = std::move(st->pending_poll); }
      if (pr.status == "scanned") {
        SetWindowTextW(st->hwnd_status, tr(L"已扫码，请在其他设备上确认登录", L"Scanned, confirm sign-in on your device"));
      } else if (pr.status == "expired" || pr.status == "failed") {
        KillTimer(hwnd, kTimerQrPoll);
        st->session_id.clear();
        st->is_failed = (pr.status == "failed");
        SetWindowTextW(st->hwnd_status, st->is_failed
            ? utf8_to_wide(pr.message.empty() ? tr_u8("扫码受限，请改用「凭据」登录", "QR login restricted, use Cookie instead") : pr.message).c_str()
            : tr(L"二维码已过期，点击二维码刷新", L"QR code expired, click to refresh"));
        InvalidateRect(st->hwnd_status, nullptr, TRUE);
      } else if (pr.status == "ok") {
        KillTimer(hwnd, kTimerQrPoll);
        if (pr.has_vips) { st->has_result_vips = true; st->result_vips = std::move(pr.vips); }
        st->outcome = QRLoginOutcome::Succeeded; st->done = true; DestroyWindow(hwnd);
      }
      return 0;
    }
    case WM_CTLCOLORSTATIC:
      if (st && st->is_failed && reinterpret_cast<HWND>(lp) == st->hwnd_status) {
        SetTextColor(reinterpret_cast<HDC>(wp), RGB(217, 45, 32));
        SetBkMode(reinterpret_cast<HDC>(wp), TRANSPARENT);
        return reinterpret_cast<LRESULT>(GetSysColorBrush(COLOR_WINDOW));
      }
      break;
    case WM_COMMAND:
      if (st && (LOWORD(wp) == kIdQrManual || LOWORD(wp) == IDCANCEL)) {
        st->outcome = (LOWORD(wp) == kIdQrManual) ? QRLoginOutcome::UseManual : QRLoginOutcome::Cancelled;
        st->done = true; DestroyWindow(hwnd); return 0;
      }
      break;
    case WM_CLOSE:
      if (st) { st->outcome = QRLoginOutcome::Cancelled; st->done = true; }
      DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      KillTimer(hwnd, kTimerQrPoll);
      if (st) {
        st->alive.store(false);
        if (st->qr_bmp) { DeleteObject(st->qr_bmp); st->qr_bmp = nullptr; }
        if (st->font) { DeleteObject(st->font); st->font = nullptr; }
      }
      return 0;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

constexpr UINT kMsgTfQrLoaded = WM_APP + 65, kMsgTfPolled = WM_APP + 66;
constexpr UINT kMsgTfCopyDone = WM_APP + 67, kMsgTfImportDone = WM_APP + 68;
constexpr UINT_PTR kTimerTfPoll = 703;
constexpr int kIdTfTabQr = 4101, kIdTfTabText = 4102;
constexpr int kIdTfOpenUrl = 4103, kIdTfCopy = 4104, kIdTfImport = 4105, kIdTfEdit = 4106;

struct TransferDialogState {
  std::string kind, session_id, open_url, pending_err, pending_copy;
  std::vector<uint8_t> pending_png;
  TransferStartResult pending_start;
  TransferPollResult pending_poll;
  TransferImportResult pending_import;
  bool done = false;
  bool qr_failed = false, text_failed = false, is_refresh = false, has_lan = true, copying = false, importing = false;
  int tab = 0;  // 0 = 扫码, 1 = 天书
  UINT dpi = 96;
  HFONT font = nullptr;
  HWND btn_tab_qr = nullptr, btn_tab_text = nullptr;
  HWND hwnd_qr_hint = nullptr, hwnd_qr_status = nullptr, btn_open_url = nullptr;
  HWND hwnd_text_hint = nullptr, hwnd_edit = nullptr, hwnd_text_status = nullptr;
  HWND btn_copy = nullptr, btn_import = nullptr;
  HBITMAP qr_bmp = nullptr;
  int qr_w = 0, qr_h = 0;
  RECT qr_rect{};
  std::function<void(const TransferImportResult&)> on_imported;
  std::function<void(const std::string&)> on_copy;
  std::atomic<bool> alive{true}, polling{false};
  std::atomic<int> gen{0};
  std::mutex mu;
};

void stop_transfer_session(HWND hwnd, const std::shared_ptr<TransferDialogState>& st) {
  ++st->gen;
  KillTimer(hwnd, kTimerTfPoll);
  st->polling.store(false);
  st->session_id.clear();
}

void start_transfer_qr(HWND hwnd, const std::shared_ptr<TransferDialogState>& st, bool refresh = false) {
  stop_transfer_session(hwnd, st);
  st->qr_failed = false;
  st->is_refresh = refresh;
  SetWindowTextW(st->hwnd_qr_status, refresh ? tr(L"正在刷新二维码…", L"Refreshing QR code…") : tr(L"正在准备…", L"Preparing…"));
  InvalidateRect(st->hwnd_qr_status, nullptr, TRUE);
  int my_gen = ++st->gen;
  std::thread([hwnd, st, kind = st->kind, my_gen]() {
    MuzikoClient cli; TransferStartResult res; std::string err;
    bool ok = cli.transfer_start(kind, res, err);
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
  bool qr = (st->tab == 0);
  ShowWindow(st->hwnd_qr_hint, qr ? SW_SHOW : SW_HIDE);
  ShowWindow(st->hwnd_qr_status, qr ? SW_SHOW : SW_HIDE);
  ShowWindow(st->btn_open_url, (qr && !st->open_url.empty()) ? SW_SHOW : SW_HIDE);
  ShowWindow(st->hwnd_text_hint, qr ? SW_HIDE : SW_SHOW);
  ShowWindow(st->hwnd_edit, qr ? SW_HIDE : SW_SHOW);
  ShowWindow(st->hwnd_text_status, qr ? SW_HIDE : SW_SHOW);
  ShowWindow(st->btn_copy, qr ? SW_HIDE : SW_SHOW);
  ShowWindow(st->btn_import, qr ? SW_HIDE : SW_SHOW);
  SetWindowTextW(st->btn_tab_qr, qr ? tr(L"扫码 ✓", L"Scan ✓") : tr(L"扫码", L"Scan"));
  SetWindowTextW(st->btn_tab_text, qr ? tr(L"天书", L"Tianshu") : tr(L"天书 ✓", L"Tianshu ✓"));
  if (qr) start_transfer_qr(hwnd, st, false);
  else stop_transfer_session(hwnd, st);
  InvalidateRect(hwnd, nullptr, TRUE);
}

LRESULT CALLBACK transfer_dialog_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<TransferDialogState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  switch (msg) {
    case WM_NCCREATE:
      SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
      return TRUE;
    case WM_CREATE: {
      if (!st) return -1;
      st->dpi = GetDpiForWindow(hwnd);
      auto S = [&](int d) { return scale_px(d, st->dpi); };
      NONCLIENTMETRICSW ncm{sizeof(ncm)};
      SystemParametersInfoW(SPI_GETNONCLIENTMETRICS, sizeof(ncm), &ncm, 0);
      ncm.lfMessageFont.lfHeight = -S(13);
      st->font = CreateFontIndirectW(&ncm.lfMessageFont);
      RECT rc{}; GetClientRect(hwnd, &rc);
      int cw = rc.right - rc.left, ch = rc.bottom - rc.top, pad = S(22);
      auto mk = [&](const wchar_t* cls, const wchar_t* txt, DWORD style, int x, int y, int w, int h, int id, DWORD ex = 0) {
        HWND c = CreateWindowExW(ex, cls, txt, WS_CHILD | WS_VISIBLE | style, x, y, w, h, hwnd,
                                 id ? reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)) : nullptr, nullptr, nullptr);
        SendMessageW(c, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
        return c;
      };
      int tab_w = S(84), tab_h = S(28), tab_gap = S(8), tab_x = (cw - tab_w * 2 - tab_gap) / 2;
      st->btn_tab_qr = mk(L"BUTTON", tr(L"扫码 ✓", L"Scan ✓"), WS_TABSTOP | BS_PUSHBUTTON, tab_x, S(14), tab_w, tab_h, kIdTfTabQr);
      st->btn_tab_text = mk(L"BUTTON", tr(L"天书", L"Tianshu"), WS_TABSTOP | BS_PUSHBUTTON, tab_x + tab_w + tab_gap, S(14), tab_w, tab_h, kIdTfTabText);
      int qr_sz = S(288), qr_x = (cw - qr_sz) / 2, qr_y = S(78);
      st->qr_rect = {qr_x, qr_y, qr_x + qr_sz, qr_y + qr_sz};
      st->hwnd_qr_hint = mk(L"STATIC", tr(L"其他设备扫码导出或导入数据（点击二维码刷新）", L"Scan from another device to transfer (click QR to refresh)"), SS_CENTER, pad, S(50), cw - pad * 2, S(22), 0);
      st->hwnd_qr_status = mk(L"STATIC", tr(L"正在准备…", L"Preparing…"), SS_CENTER, pad, qr_y + qr_sz + S(10), cw - pad * 2, S(22), 0);
      int bh = S(30), by = ch - S(18) - bh;
      int open_w = is_zh() ? S(116) : S(156);
      st->btn_open_url = mk(L"BUTTON", tr(L"打开迁移页 ↗", L"Open Transfer Page ↗"), WS_TABSTOP | BS_PUSHBUTTON, (cw - open_w) / 2, by, open_w, bh, kIdTfOpenUrl);
      const wchar_t* thint = (st->kind == "vip") ? tr(L"复制平台账号天书，或粘贴导入（含凭据，请勿泄露）", L"Copy account Tianshu, or paste to import (contains credentials)")
                           : (st->kind == "sources") ? tr(L"复制动态音源天书，或粘贴天书 / JSON / 链接导入", L"Copy sources Tianshu, or paste Tianshu / JSON / URL")
                           : tr(L"复制用户数据天书，或粘贴天书 / JSON 导入", L"Copy user data Tianshu, or paste Tianshu / JSON");
      st->hwnd_text_hint = mk(L"STATIC", thint, SS_LEFT, pad, S(52), cw - pad * 2, S(22), 0);
      int edit_y = S(78), edit_h = by - edit_y - S(34);
      st->hwnd_edit = mk(L"EDIT", L"", WS_BORDER | WS_TABSTOP | ES_MULTILINE | ES_AUTOVSCROLL | ES_AUTOHSCROLL | WS_VSCROLL | WS_HSCROLL,
                         pad, edit_y, cw - pad * 2, edit_h, kIdTfEdit, WS_EX_CLIENTEDGE);
      SendMessageW(st->hwnd_edit, EM_SETLIMITTEXT, 0, 0);
      st->hwnd_text_status = mk(L"STATIC", L"", SS_LEFT, pad, edit_y + edit_h + S(6), cw - pad * 2, S(22), 0);
      st->btn_copy = mk(L"BUTTON", tr(L"复制天书", L"Copy Tianshu"), WS_TABSTOP | BS_PUSHBUTTON, pad, by, S(92), bh, kIdTfCopy);
      st->btn_import = mk(L"BUTTON", tr(L"导入", L"Import"), WS_TABSTOP | BS_DEFPUSHBUTTON, cw - pad - S(82), by, S(82), bh, kIdTfImport);
      EnableWindow(st->btn_import, FALSE);
      sync_transfer_tab(hwnd, st);
      return 0;
    }
    case WM_PAINT: {
      PAINTSTRUCT ps{}; HDC hdc = BeginPaint(hwnd, &ps);
      if (st && st->tab == 0 && st->has_lan) paint_qr_box(hdc, st->qr_rect, st->qr_bmp, st->qr_w, st->qr_h, st->dpi);
      EndPaint(hwnd, &ps);
      return 0;
    }
    case WM_SETCURSOR:
      if (st && st->tab == 0 && st->has_lan && LOWORD(lp) == HTCLIENT) {
        POINT pt{};
        if (GetCursorPos(&pt) && ScreenToClient(hwnd, &pt) && PtInRect(&st->qr_rect, pt)) {
          SetCursor(LoadCursorW(nullptr, IDC_HAND));
          return TRUE;
        }
      }
      break;
    case WM_LBUTTONUP:
      if (st && st->tab == 0 && st->has_lan) {
        POINT pt{static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))};
        if (PtInRect(&st->qr_rect, pt)) { start_transfer_qr(hwnd, st, true); return 0; }
      }
      break;
    case kMsgTfQrLoaded: {
      if (!st || static_cast<int>(wp) != st->gen.load()) return 0;
      TransferStartResult sr; std::vector<uint8_t> png; std::string err;
      { std::lock_guard<std::mutex> lk(st->mu); sr = std::move(st->pending_start); png = std::move(st->pending_png); err = st->pending_err; }
      if (!lp || sr.id.empty()) {
        st->qr_failed = true;
        st->open_url.clear();
        ShowWindow(st->btn_open_url, SW_HIDE);
        SetWindowTextW(st->hwnd_qr_status, utf8_to_wide(err).c_str());
        InvalidateRect(st->hwnd_qr_status, nullptr, TRUE);
        return 0;
      }
      st->qr_failed = false;
      st->session_id = sr.id;
      st->has_lan = sr.has_lan && !png.empty();
      st->open_url = !sr.local_url.empty() ? sr.local_url : sr.url;
      ShowWindow(st->btn_open_url, (st->tab == 0 && !st->open_url.empty()) ? SW_SHOW : SW_HIDE);
      if (st->qr_bmp) DeleteObject(st->qr_bmp);
      st->qr_bmp = st->has_lan ? decode_png_hbitmap(png, st->qr_w, st->qr_h) : nullptr;
      SetWindowTextW(st->hwnd_qr_status,
                     st->has_lan ? (st->is_refresh ? tr(L"二维码已刷新，等待扫码…", L"QR refreshed, waiting for scan…") : tr(L"等待扫码…", L"Waiting for scan…"))
                                 : tr(L"未检测到局域网，可点击下方打开迁移页", L"No LAN detected, click below to open transfer page"));
      InvalidateRect(st->hwnd_qr_status, nullptr, TRUE);
      if (st->tab == 0) InvalidateRect(hwnd, &st->qr_rect, TRUE);
      SetTimer(hwnd, kTimerTfPoll, 1500, nullptr);
      return 0;
    }
    case WM_TIMER:
      if (wp == kTimerTfPoll && st && !st->session_id.empty() && !st->polling.exchange(true)) {
        std::thread([hwnd, st, sid = st->session_id, g = st->gen.load()]() {
          MuzikoClient cli; TransferPollResult pr; std::string err;
          bool ok = cli.transfer_poll(sid, pr, err);
          st->polling.store(false);
          if (!ok || !st->alive.load() || st->gen.load() != g) return;
          { std::lock_guard<std::mutex> lk(st->mu); st->pending_poll = std::move(pr); }
          if (st->alive.load()) PostMessageW(hwnd, kMsgTfPolled, static_cast<WPARAM>(g), 0);
        }).detach();
      }
      return 0;
    case kMsgTfPolled: {
      if (!st || static_cast<int>(wp) != st->gen.load()) return 0;
      TransferPollResult pr;
      { std::lock_guard<std::mutex> lk(st->mu); pr = std::move(st->pending_poll); }
      if (pr.received) {
        if (pr.kind.empty()) pr.kind = st->kind;
        if (st->on_imported) st->on_imported(pr);
        SetWindowTextW(st->hwnd_qr_status, tr(L"已接收数据，可继续传输或关闭窗口", L"Data received, continue or close"));
      } else if (pr.status == "expired") {
        stop_transfer_session(hwnd, st);
        SetWindowTextW(st->hwnd_qr_status, tr(L"二维码已过期，点击二维码刷新", L"QR code expired, click to refresh"));
      }
      return 0;
    }
    case kMsgTfCopyDone: {
      if (!st) return 0;
      st->copying = false;
      EnableWindow(st->btn_copy, TRUE);
      SendMessageW(st->hwnd_edit, EM_SETREADONLY, st->importing ? TRUE : FALSE, 0);
      std::string txt, err;
      { std::lock_guard<std::mutex> lk(st->mu); txt = std::move(st->pending_copy); err = st->pending_err; }
      if (lp && !txt.empty()) {
        st->text_failed = false;
        if (st->on_copy) st->on_copy(txt);
        SetWindowTextW(st->hwnd_text_status, tr(L"已复制天书", L"Tianshu copied"));
      } else {
        st->text_failed = true;
        SetWindowTextW(st->hwnd_text_status, utf8_to_wide(err.empty() ? tr_u8("当前暂无可导出内容", "Nothing to export") : err).c_str());
      }
      InvalidateRect(st->hwnd_text_status, nullptr, TRUE);
      return 0;
    }
    case kMsgTfImportDone: {
      if (!st) return 0;
      st->importing = false;
      SendMessageW(st->hwnd_edit, EM_SETREADONLY, st->copying ? TRUE : FALSE, 0);
      EnableWindow(st->btn_import, has_non_space(read_edit_text(st->hwnd_edit)) ? TRUE : FALSE);
      if (lp) {
        st->text_failed = false;
        TransferImportResult ir;
        { std::lock_guard<std::mutex> lk(st->mu); ir = std::move(st->pending_import); }
        if (ir.kind.empty()) ir.kind = st->kind;
        if (st->on_imported) st->on_imported(ir);
        st->done = true; DestroyWindow(hwnd);
      } else {
        std::string err;
        { std::lock_guard<std::mutex> lk(st->mu); err = st->pending_err; }
        st->text_failed = true;
        SetWindowTextW(st->hwnd_text_status, utf8_to_wide(err.empty() ? tr_u8("导入失败", "Import failed") : err).c_str());
        InvalidateRect(st->hwnd_text_status, nullptr, TRUE);
      }
      return 0;
    }
    case WM_CTLCOLORSTATIC:
      if (st) {
        HWND target = reinterpret_cast<HWND>(lp);
        if ((target == st->hwnd_qr_status && st->qr_failed) ||
            (target == st->hwnd_text_status && st->text_failed)) {
          SetTextColor(reinterpret_cast<HDC>(wp), RGB(217, 45, 32));
          SetBkMode(reinterpret_cast<HDC>(wp), TRANSPARENT);
          return reinterpret_cast<LRESULT>(GetSysColorBrush(COLOR_WINDOW));
        }
      }
      break;
    case WM_COMMAND: {
      if (!st) break;
      int id = LOWORD(wp);
      if (id == kIdTfEdit && HIWORD(wp) == EN_CHANGE) {
        st->text_failed = false;
        if (!st->copying && !st->importing) SetWindowTextW(st->hwnd_text_status, L"");
        EnableWindow(st->btn_import, (!st->importing && has_non_space(read_edit_text(st->hwnd_edit))) ? TRUE : FALSE);
        return 0;
      }
      if (id == kIdTfTabQr && st->tab != 0) { st->tab = 0; sync_transfer_tab(hwnd, st); return 0; }
      if (id == kIdTfTabText && st->tab != 1) { st->tab = 1; sync_transfer_tab(hwnd, st); return 0; }
      if (id == kIdTfOpenUrl && !st->open_url.empty()) {
        std::wstring u = utf8_to_wide(st->open_url);
        if (is_http_url(u.c_str())) ShellExecuteW(hwnd, L"open", u.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
        return 0;
      }
      if (id == kIdTfCopy && !st->copying) {
        st->copying = true;
        st->text_failed = false;
        EnableWindow(st->btn_copy, FALSE);
        SendMessageW(st->hwnd_edit, EM_SETREADONLY, TRUE, 0);
        SetWindowTextW(st->hwnd_text_status, tr(L"正在导出…", L"Exporting…"));
        InvalidateRect(st->hwnd_text_status, nullptr, TRUE);
        std::thread([hwnd, st, kind = st->kind]() {
          MuzikoClient cli; TransferExportResult res; std::string err;
          bool ok = cli.transfer_export(kind, res, err);
          if (!st->alive.load()) return;
          {
            std::lock_guard<std::mutex> lk(st->mu);
            st->pending_copy = (ok && !res.empty) ? res.tianshu : "";
            st->pending_err = ok ? (res.empty ? tr_u8("当前暂无可导出内容", "Nothing to export") : "") : (err.empty() ? tr_u8("导出失败", "Export failed") : err);
          }
          if (st->alive.load()) PostMessageW(hwnd, kMsgTfCopyDone, 0, (ok && !res.empty) ? 1 : 0);
        }).detach();
        return 0;
      }
      if (id == kIdTfImport && !st->importing) {
        std::string raw = trim_ascii_ws(wide_to_utf8(read_edit_text(st->hwnd_edit)));
        if (raw.empty()) return 0;
        st->importing = true;
        st->text_failed = false;
        EnableWindow(st->btn_import, FALSE);
        SendMessageW(st->hwnd_edit, EM_SETREADONLY, TRUE, 0);
        SetWindowTextW(st->hwnd_text_status, tr(L"正在导入…", L"Importing…"));
        InvalidateRect(st->hwnd_text_status, nullptr, TRUE);
        std::thread([hwnd, st, kind = st->kind, raw]() {
          MuzikoClient cli; TransferImportResult ir; std::string err;
          bool ok = cli.transfer_import(kind, raw, ir, err);
          if (!st->alive.load()) return;
          {
            std::lock_guard<std::mutex> lk(st->mu);
            st->pending_import = std::move(ir);
            st->pending_err = ok ? "" : (err.empty() ? tr_u8("导入失败", "Import failed") : err);
          }
          if (st->alive.load()) PostMessageW(hwnd, kMsgTfImportDone, 0, ok ? 1 : 0);
        }).detach();
        return 0;
      }
      if (id == IDCANCEL) { st->done = true; DestroyWindow(hwnd); return 0; }
      break;
    }
    case WM_CLOSE:
      if (st) st->done = true;
      DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      if (st) {
        st->alive.store(false);
        stop_transfer_session(hwnd, st);
        if (st->qr_bmp) { DeleteObject(st->qr_bmp); st->qr_bmp = nullptr; }
        if (st->font) { DeleteObject(st->font); st->font = nullptr; }
      }
      return 0;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

}  // namespace

QRLoginOutcome show_qr_login(HWND owner, const SourceMeta& meta, std::vector<VIPStatus>& vips_out) {
  static bool reg = false;
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  if (!reg) {
    WNDCLASSEXW wc{sizeof(wc)};
    wc.lpfnWndProc = qr_dialog_proc; wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    wc.lpszClassName = L"MuzikoQRLoginDlg";
    RegisterClassExW(&wc); reg = true;
  }
  UINT dpi = owner ? GetDpiForWindow(owner) : 96;
  int w = scale_px(500, dpi), h = scale_px(500, dpi);
  POINT p = center_dialog_pos(owner, w, h);
  auto st = std::make_shared<QRDialogState>();
  st->platform = meta.id;
  st->platform_name = utf8_to_wide(meta.name.empty() ? provider_short_name(meta.id) : meta.name);
  std::wstring title = tr(L"扫码登录 · ", L"QR Sign In · ") + st->platform_name;
  if (owner) EnableWindow(owner, FALSE);
  HWND dlg = CreateWindowExW(WS_EX_DLGMODALFRAME, L"MuzikoQRLoginDlg", title.c_str(),
                             WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_VISIBLE,
                             p.x, p.y, w, h, owner, nullptr, hinst, &st);
  MSG m{};
  BOOL gm = 1;
  while (!st->done && IsWindow(dlg) && (gm = GetMessageW(&m, nullptr, 0, 0)) > 0) {
    if (m.message == WM_KEYDOWN && m.wParam == VK_ESCAPE) { SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0); continue; }
    if (!IsDialogMessageW(dlg, &m)) { TranslateMessage(&m); DispatchMessageW(&m); }
  }
  st->alive.store(false);
  if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(m.wParam));
  if (owner) { EnableWindow(owner, TRUE); SetForegroundWindow(owner); }
  if (st->outcome == QRLoginOutcome::Succeeded && st->has_result_vips) vips_out = std::move(st->result_vips);
  return st->outcome;
}

bool show_transfer_dialog(HWND owner, const std::string& kind,
                          std::function<void(const TransferImportResult&)> on_imported,
                          std::function<void(const std::string&)> on_copy) {
  static bool reg = false;
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  if (!reg) {
    WNDCLASSEXW wc{sizeof(wc)};
    wc.lpfnWndProc = transfer_dialog_proc; wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    wc.lpszClassName = L"MuzikoTransferDlg";
    RegisterClassExW(&wc); reg = true;
  }
  UINT dpi = owner ? GetDpiForWindow(owner) : 96;
  int w = scale_px(500, dpi), h = scale_px(500, dpi);
  POINT p = center_dialog_pos(owner, w, h);
  auto st = std::make_shared<TransferDialogState>();
  st->kind = kind;
  st->on_imported = std::move(on_imported);
  st->on_copy = std::move(on_copy);
  std::wstring title = (kind == "vip") ? tr(L"平台账号 · 迁移", L"Accounts · Transfer") : ((kind == "sources") ? tr(L"动态音源 · 迁移", L"Sources · Transfer") : tr(L"用户数据 · 迁移", L"User Data · Transfer"));
  if (owner) EnableWindow(owner, FALSE);
  HWND dlg = CreateWindowExW(WS_EX_DLGMODALFRAME, L"MuzikoTransferDlg", title.c_str(),
                             WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_VISIBLE,
                             p.x, p.y, w, h, owner, nullptr, hinst, &st);
  MSG m{};
  BOOL gm = 1;
  while (!st->done && IsWindow(dlg) && (gm = GetMessageW(&m, nullptr, 0, 0)) > 0) {
    if (m.message == WM_KEYDOWN && m.wParam == VK_ESCAPE) { SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0); continue; }
    if (!IsDialogMessageW(dlg, &m)) { TranslateMessage(&m); DispatchMessageW(&m); }
  }
  st->alive.store(false);
  if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(m.wParam));
  if (owner) { EnableWindow(owner, TRUE); SetForegroundWindow(owner); }
  return true;
}

namespace {

constexpr UINT kMsgSrcOpDone = WM_APP + 69;
constexpr UINT_PTR kTimerSrcCopied = 704;
constexpr WORD kIdSrcCopy = 1001, kIdSrcSwitch = 1002, kIdSrcReset = 1003;
constexpr WORD kIdSrcUp = 1004, kIdSrcDown = 1005, kIdSrcDel = 1006;

struct SourcesDialogState {
  MuzikoClient::SourcesResult res;
  MuzikoClient::SourcesResult pending_res;
  std::string pending_err, pending_keep_id;
  bool pending_exit_edit = false, pending_is_save = false, pending_is_init = false, pending_copy_after = false;
  HWND lv = nullptr, ed_hint = nullptr, ed = nullptr;
  HWND btn_cp = nullptr, btn_reset = nullptr, btn_sw = nullptr;
  HWND btn_up = nullptr, btn_dn = nullptr, btn_del = nullptr, btn_save = nullptr, prev_focus = nullptr;
  HFONT font = nullptr, bold_font = nullptr;
  bool edit_mode = false, syncing = false, busy = false, saving = false, loaded = false, done = false, changed = false;
  std::function<void(const std::string&)> on_copy;
  std::function<void(const MuzikoClient::SourcesResult&)> on_saved;
  std::atomic<bool> alive{true};
  std::mutex mu;

  static std::string group_of(const std::string& id) {
    if (id.find('.') != std::string::npos) return {};
    auto pos = id.find(':');
    return pos == std::string::npos ? "_tab" : id.substr(0, pos);
  }

  int selected_row() const {
    int sel = ListView_GetNextItem(lv, -1, LVNI_SELECTED);
    if (sel < 0) sel = ListView_GetNextItem(lv, -1, LVNI_FOCUSED);
    return (sel >= 0 && sel < static_cast<int>(res.rows.size())) ? sel : -1;
  }

  void sync_buttons() {
    bool show = !edit_mode;
    ShowWindow(btn_up, show ? SW_SHOW : SW_HIDE);
    ShowWindow(btn_dn, show ? SW_SHOW : SW_HIDE);
    ShowWindow(btn_del, show ? SW_SHOW : SW_HIDE);
    if (!show) return;
    int sel = (!busy && loaded) ? selected_row() : -1;
    bool can_up = false, can_dn = false, can_del = (sel >= 0 && res.rows[static_cast<size_t>(sel)].id != "library");
    if (sel >= 0) {
      std::string g = group_of(res.rows[static_cast<size_t>(sel)].id);
      if (!g.empty()) {
        for (int i = sel - 1; i >= 0; --i) {
          if (group_of(res.rows[static_cast<size_t>(i)].id) == g) { can_up = true; break; }
        }
        for (int i = sel + 1; i < static_cast<int>(res.rows.size()); ++i) {
          if (group_of(res.rows[static_cast<size_t>(i)].id) == g) { can_dn = true; break; }
        }
      }
    }
    EnableWindow(btn_up, can_up ? TRUE : FALSE);
    EnableWindow(btn_dn, can_dn ? TRUE : FALSE);
    EnableWindow(btn_del, can_del ? TRUE : FALSE);
  }

  void set_busy(bool on) {
    if (on) {
      prev_focus = GetFocus();
    }
    busy = on;
    BOOL ready = (!on && loaded) ? TRUE : FALSE;
    if (btn_cp) EnableWindow(btn_cp, ready);
    if (btn_reset) EnableWindow(btn_reset, ready);
    if (btn_sw) EnableWindow(btn_sw, ready);
    if (btn_save) EnableWindow(btn_save, ready);
    if (lv) EnableWindow(lv, !on ? TRUE : FALSE);
    if (ed) SendMessageW(ed, EM_SETREADONLY, on ? TRUE : FALSE, 0);
    sync_buttons();
    if (!on) {
      HWND target = prev_focus;
      prev_focus = nullptr;
      if (target && IsWindow(target) && IsWindowVisible(target) && IsWindowEnabled(target)) {
        SetFocus(target);
      } else if (!edit_mode && lv && IsWindowVisible(lv) && IsWindowEnabled(lv)) {
        SetFocus(lv);
      }
    }
  }

  std::string read_editor_text() const {
    return normalize_lf(wide_to_utf8(read_edit_text(ed)));
  }

  static std::string raw_or_empty_obj(std::string raw) {
    return trim_ascii_ws(raw).empty() ? "{}" : std::move(raw);
  }

  void sync_view(const std::string& keep_id = "") {
    ShowWindow(lv, edit_mode ? SW_HIDE : SW_SHOW);
    ShowWindow(ed_hint, edit_mode ? SW_SHOW : SW_HIDE);
    ShowWindow(ed, edit_mode ? SW_SHOW : SW_HIDE);
    SetWindowTextW(btn_sw, edit_mode ? tr(L"开关", L"Switches") : tr(L"编辑", L"Edit"));
    if (edit_mode) { sync_buttons(); return; }
    syncing = true;
    int top = ListView_GetTopIndex(lv);
    int sel = selected_row();
    std::string sel_id = !keep_id.empty() ? keep_id : (sel >= 0 ? res.rows[static_cast<size_t>(sel)].id : "");
    SendMessageW(lv, WM_SETREDRAW, FALSE, 0);
    ListView_DeleteAllItems(lv);
    int next_sel = -1;
    for (int i = 0; i < static_cast<int>(res.rows.size()); ++i) {
      const auto& r = res.rows[static_cast<size_t>(i)];
      std::wstring lbl = utf8_to_wide(r.label);
      LVITEMW it{}; it.mask = LVIF_TEXT; it.iItem = i; it.pszText = lbl.data();
      ListView_InsertItem(lv, &it);
      ListView_SetCheckState(lv, i, r.on ? TRUE : FALSE);
      if (!sel_id.empty() && r.id == sel_id) next_sel = i;
    }
    if (next_sel >= 0) ListView_SetItemState(lv, next_sel, LVIS_FOCUSED | LVIS_SELECTED, LVIS_FOCUSED | LVIS_SELECTED);
    SendMessageW(lv, WM_SETREDRAW, TRUE, 0);
    if (top > 0 && !res.rows.empty()) ListView_EnsureVisible(lv, (std::min)(top, static_cast<int>(res.rows.size()) - 1), FALSE);
    InvalidateRect(lv, nullptr, TRUE);
    syncing = false;
    sync_buttons();
  }
};

void copy_sources_tianshu(HWND hwnd, const std::shared_ptr<SourcesDialogState>& st) {
  if (st->on_copy) st->on_copy(st->res.tianshu.empty() ? "{}" : st->res.tianshu);
  SetWindowTextW(st->btn_cp, tr(L"已复制", L"Copied"));
  SetTimer(hwnd, kTimerSrcCopied, 1500, nullptr);
}

void start_sources_op(HWND hwnd, const std::shared_ptr<SourcesDialogState>& st,
                      MuzikoClient::SourcesRequest req, const std::string& keep_id = "",
                      bool exit_edit = false, bool is_save = false, bool is_init = false, bool copy_after = false) {
  if (st->busy) return;
  st->saving = is_save;
  st->set_busy(true);
  std::thread([hwnd, st, req = std::move(req), keep_id, exit_edit, is_save, is_init, copy_after]() {
    MuzikoClient::SourcesResult next;
    std::string e;
    bool ok = MuzikoClient{}.manage_sources(req, next, e);
    if (!st->alive.load()) return;
    {
      std::lock_guard<std::mutex> lk(st->mu);
      st->pending_res = std::move(next);
      st->pending_err = std::move(e);
      st->pending_keep_id = keep_id;
      st->pending_exit_edit = exit_edit;
      st->pending_is_save = is_save;
      st->pending_is_init = is_init;
      st->pending_copy_after = copy_after;
    }
    if (st->alive.load()) PostMessageW(hwnd, kMsgSrcOpDone, ok ? 1 : 0, 0);
  }).detach();
}

LRESULT CALLBACK sources_dialog_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  auto* holder = reinterpret_cast<std::shared_ptr<SourcesDialogState>*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  auto st = holder ? *holder : nullptr;
  if (msg == WM_NCCREATE) {
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
    return TRUE;
  }
  if (!st) return DefWindowProcW(hwnd, msg, wp, lp);
  if (msg == WM_TIMER && wp == kTimerSrcCopied) {
    KillTimer(hwnd, kTimerSrcCopied);
    SetWindowTextW(st->btn_cp, tr(L"天书", L"Tianshu"));
    return 0;
  }
  if (msg == kMsgSrcOpDone) {
    MuzikoClient::SourcesResult next;
    std::string err, keep_id;
    bool exit_edit = false, is_save = false, is_init = false, copy_after = false;
    {
      std::lock_guard<std::mutex> lk(st->mu);
      next = std::move(st->pending_res);
      err = std::move(st->pending_err);
      keep_id = std::move(st->pending_keep_id);
      exit_edit = st->pending_exit_edit;
      is_save = st->pending_is_save;
      is_init = st->pending_is_init;
      copy_after = st->pending_copy_after;
    }
    st->saving = false;
    if (!wp) {
      st->set_busy(false);
      MessageBoxW(hwnd, utf8_to_wide(err.empty() ? (is_init ? tr_u8("加载失败", "Load failed") : tr_u8("操作失败", "Operation failed")) : err).c_str(), tr(L"动态音源", L"Sources"), MB_OK | MB_ICONERROR);
      if (is_init) {
        st->done = true;
        DestroyWindow(hwnd);
      } else if (!st->edit_mode) {
        st->sync_view(keep_id);
      }
      return 0;
    }
    st->loaded = true;
    st->res = std::move(next);
    if (is_save) {
      st->changed = true;
      if (st->on_saved) st->on_saved(st->res);
      st->done = true;
      DestroyWindow(hwnd);
      return 0;
    }
    if (exit_edit) st->edit_mode = false;
    SetWindowTextW(st->ed, utf8_to_wide(to_crlf(st->res.json)).c_str());
    st->sync_view(keep_id);
    st->set_busy(false);
    if (copy_after) copy_sources_tianshu(hwnd, st);
    return 0;
  }
  if (msg == WM_CTLCOLORSTATIC && reinterpret_cast<HWND>(lp) == st->ed_hint) {
    SetTextColor(reinterpret_cast<HDC>(wp), GetSysColor(COLOR_GRAYTEXT));
    SetBkMode(reinterpret_cast<HDC>(wp), TRANSPARENT);
    return reinterpret_cast<LRESULT>(GetSysColorBrush(COLOR_WINDOW));
  }
  if (msg == WM_NOTIFY) {
    auto* hdr = reinterpret_cast<NMHDR*>(lp);
    if (hdr->hwndFrom == st->lv && hdr->code == NM_CUSTOMDRAW) {
      auto* cd = reinterpret_cast<NMLVCUSTOMDRAW*>(lp);
      if (cd->nmcd.dwDrawStage == CDDS_PREPAINT) return CDRF_NOTIFYITEMDRAW;
      if (cd->nmcd.dwDrawStage == CDDS_ITEMPREPAINT) {
        size_t idx = static_cast<size_t>(cd->nmcd.dwItemSpec);
        if (idx < st->res.rows.size()) {
          const auto& id = st->res.rows[idx].id;
          if (id.find('.') != std::string::npos) {
            cd->clrText = GetSysColor(COLOR_GRAYTEXT);
          } else if (id.find(':') == std::string::npos && st->bold_font) {
            SelectObject(cd->nmcd.hdc, st->bold_font);
            return CDRF_NEWFONT;
          }
        }
        return CDRF_DODEFAULT;
      }
    }
    if (!st->syncing && !st->busy && st->loaded && hdr->hwndFrom == st->lv && hdr->code == LVN_ITEMCHANGED) {
      auto* nlv = reinterpret_cast<NMLISTVIEW*>(lp);
      UINT prev_chk = (nlv->uOldState & LVIS_STATEIMAGEMASK) >> 12;
      UINT cur_chk = (nlv->uNewState & LVIS_STATEIMAGEMASK) >> 12;
      if (prev_chk != 0 && cur_chk != 0 && prev_chk != cur_chk && nlv->iItem >= 0 && nlv->iItem < static_cast<int>(st->res.rows.size())) {
        std::string tid = st->res.rows[static_cast<size_t>(nlv->iItem)].id;
        MuzikoClient::SourcesRequest req;
        req.raw = st->res.json.empty() ? "{}" : st->res.json;
        req.toggle = tid;
        req.preview = true;
        start_sources_op(hwnd, st, std::move(req), tid);
      } else if ((nlv->uChanged & LVIF_STATE) && ((nlv->uOldState ^ nlv->uNewState) & (LVIS_SELECTED | LVIS_FOCUSED))) {
        st->sync_buttons();
      }
    } else if (!st->syncing && !st->busy && st->loaded && hdr->hwndFrom == st->lv && hdr->code == NM_DBLCLK) {
      auto* act = reinterpret_cast<NMITEMACTIVATE*>(lp);
      LVHITTESTINFO ht{}; ht.pt = act->ptAction;
      int idx = ListView_HitTest(st->lv, &ht);
      if (idx >= 0 && !(ht.flags & LVHT_ONITEMSTATEICON)) ListView_SetCheckState(st->lv, idx, !ListView_GetCheckState(st->lv, idx));
    }
  }
  if (msg == WM_COMMAND) {
    WORD id = LOWORD(wp);
    if (id == IDCANCEL) { if (st->saving) return 0; st->done = true; DestroyWindow(hwnd); return 0; }
    if (st->busy || !st->loaded) return 0;
    if (id == kIdSrcCopy) {
      if (st->edit_mode) {
        std::string raw = st->read_editor_text();
        if (raw != normalize_lf(st->res.json)) {
          MuzikoClient::SourcesRequest req;
          req.raw = SourcesDialogState::raw_or_empty_obj(std::move(raw));
          req.preview = true;
          start_sources_op(hwnd, st, std::move(req), "", false, false, false, true);
          return 0;
        }
      }
      copy_sources_tianshu(hwnd, st);
      return 0;
    }
    if (id == kIdSrcReset) {
      MuzikoClient::SourcesRequest req;
      req.use_default = true;
      req.preview = true;
      start_sources_op(hwnd, st, std::move(req));
      return 0;
    }
    if (id == kIdSrcUp || id == kIdSrcDown || id == kIdSrcDel) {
      int sel = st->selected_row();
      if (sel < 0 || st->edit_mode) return 0;
      std::string tid = st->res.rows[static_cast<size_t>(sel)].id;
      if (id == kIdSrcDel && tid == "library") return 0;
      MuzikoClient::SourcesRequest req;
      req.raw = st->res.json.empty() ? "{}" : st->res.json;
      req.preview = true;
      std::string keep = tid;
      if (id == kIdSrcDel) {
        req.del = tid;
        keep.clear();
        for (size_t i = static_cast<size_t>(sel) + 1; i < st->res.rows.size(); ++i) {
          const auto& rid = st->res.rows[i].id;
          if (rid.rfind(tid + ":", 0) != 0 && rid.rfind(tid + ".", 0) != 0) { keep = rid; break; }
        }
        if (keep.empty() && sel > 0) keep = st->res.rows[static_cast<size_t>(sel - 1)].id;
      } else {
        req.move = tid + (id == kIdSrcUp ? ":up" : ":down");
      }
      start_sources_op(hwnd, st, std::move(req), keep);
      return 0;
    }
    if (id == kIdSrcSwitch) {
      if (!st->edit_mode) {
        st->edit_mode = true;
        SetWindowTextW(st->ed, utf8_to_wide(to_crlf(st->res.json)).c_str());
        st->sync_view();
      } else {
        std::string raw = st->read_editor_text();
        if (raw == normalize_lf(st->res.json)) {
          st->edit_mode = false;
          st->sync_view();
        } else {
          MuzikoClient::SourcesRequest req;
          req.raw = SourcesDialogState::raw_or_empty_obj(std::move(raw));
          req.preview = true;
          start_sources_op(hwnd, st, std::move(req), "", true);
        }
      }
      return 0;
    }
    if (id == IDOK) {
      MuzikoClient::SourcesRequest req;
      req.raw = st->edit_mode ? SourcesDialogState::raw_or_empty_obj(st->read_editor_text()) : (st->res.json.empty() ? "{}" : st->res.json);
      start_sources_op(hwnd, st, std::move(req), "", false, true);
      return 0;
    }
  }
  if (msg == WM_CLOSE) { if (st->saving) return 0; st->done = true; DestroyWindow(hwnd); return 0; }
  if (msg == WM_DESTROY) {
    KillTimer(hwnd, kTimerSrcCopied);
    st->alive.store(false);
    if (st->font) { DeleteObject(st->font); st->font = nullptr; }
    if (st->bold_font) { DeleteObject(st->bold_font); st->bold_font = nullptr; }
    return 0;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

}  // namespace

bool show_sources_dialog(HWND owner, bool initial_edit, bool& changed_out,
                         std::function<void(const std::string&)> on_copy,
                         std::function<void(const MuzikoClient::SourcesResult&)> on_saved) {
  changed_out = false;
  auto st = std::make_shared<SourcesDialogState>();
  st->edit_mode = initial_edit;
  st->on_copy = std::move(on_copy);
  st->on_saved = std::move(on_saved);
  static bool reg = false;
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  if (!reg) {
    WNDCLASSEXW wc{sizeof(wc)};
    wc.hInstance = hinst; wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1); wc.lpszClassName = L"MuzikoSourcesDlg";
    wc.lpfnWndProc = sources_dialog_proc;
    RegisterClassExW(&wc); reg = true;
  }
  UINT dpi = owner ? GetDpiForWindow(owner) : 96;
  int w = scale_px(560, dpi), h = scale_px(560, dpi), pad = scale_px(12, dpi), bh = scale_px(30, dpi), bw = scale_px(72, dpi), iw = scale_px(32, dpi), gap = scale_px(6, dpi);
  NONCLIENTMETRICSW ncm{sizeof(ncm)};
  SystemParametersInfoW(SPI_GETNONCLIENTMETRICS, sizeof(ncm), &ncm, 0);
  ncm.lfMessageFont.lfHeight = -scale_px(13, dpi);
  st->font = CreateFontIndirectW(&ncm.lfMessageFont);
  LOGFONTW bold_lf = ncm.lfMessageFont;
  bold_lf.lfWeight = FW_SEMIBOLD;
  st->bold_font = CreateFontIndirectW(&bold_lf);
  POINT p = center_dialog_pos(owner, w, h);
  if (owner) EnableWindow(owner, FALSE);
  HWND dlg = CreateWindowExW(WS_EX_DLGMODALFRAME, L"MuzikoSourcesDlg", tr(L"动态音源", L"Sources"), WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_VISIBLE, p.x, p.y, w, h, owner, nullptr, hinst, &st);
  if (!dlg) {
    if (st->font) { DeleteObject(st->font); st->font = nullptr; }
    if (st->bold_font) { DeleteObject(st->bold_font); st->bold_font = nullptr; }
    if (owner) EnableWindow(owner, TRUE);
    return false;
  }
  RECT rc{}; GetClientRect(dlg, &rc);
  int body_w = rc.right - pad * 2, body_h = rc.bottom - pad * 3 - bh;
  int hint_h = scale_px(20, dpi), hint_gap = scale_px(6, dpi);
  st->lv = CreateWindowExW(WS_EX_CLIENTEDGE, WC_LISTVIEWW, L"", WS_CHILD | WS_TABSTOP | LVS_REPORT | LVS_NOCOLUMNHEADER | LVS_SINGLESEL | LVS_SHOWSELALWAYS, pad, pad, body_w, body_h, dlg, nullptr, hinst, nullptr);
  ListView_SetExtendedListViewStyle(st->lv, LVS_EX_CHECKBOXES | LVS_EX_FULLROWSELECT);
  LVCOLUMNW col{}; col.mask = LVCF_WIDTH; col.cx = body_w - scale_px(24, dpi);
  ListView_InsertColumn(st->lv, 0, &col);
  st->ed_hint = CreateWindowExW(0, L"STATIC", tr(L"编辑 muziko.src JSON，或直接粘贴天书 / 配置链接", L"Edit muziko.src JSON, or paste Tianshu / config URL"),
                                WS_CHILD | SS_LEFT | SS_NOPREFIX, pad, pad, body_w, hint_h, dlg, nullptr, hinst, nullptr);
  st->ed = CreateWindowExW(WS_EX_CLIENTEDGE, L"EDIT", L"", WS_CHILD | WS_TABSTOP | WS_VSCROLL | WS_HSCROLL | ES_MULTILINE | ES_AUTOVSCROLL | ES_AUTOHSCROLL | ES_WANTRETURN,
                           pad, pad + hint_h + hint_gap, body_w, body_h - hint_h - hint_gap, dlg, nullptr, hinst, nullptr);
  SendMessageW(st->ed, EM_SETLIMITTEXT, 0, 0);
  int by = rc.bottom - pad - bh;
  st->btn_cp = CreateWindowExW(0, L"BUTTON", tr(L"天书", L"Tianshu"), WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON, pad, by, bw, bh, dlg, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(kIdSrcCopy)), hinst, nullptr);
  st->btn_reset = CreateWindowExW(0, L"BUTTON", tr(L"默认", L"Default"), WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON, pad + bw + gap, by, bw, bh, dlg, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(kIdSrcReset)), hinst, nullptr);
  int ix = pad + (bw + gap) * 2 + gap;
  st->btn_up = CreateWindowExW(0, L"BUTTON", L"↑", WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON, ix, by, iw, bh, dlg, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(kIdSrcUp)), hinst, nullptr);
  st->btn_dn = CreateWindowExW(0, L"BUTTON", L"↓", WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON, ix + iw + gap, by, iw, bh, dlg, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(kIdSrcDown)), hinst, nullptr);
  st->btn_del = CreateWindowExW(0, L"BUTTON", L"✕", WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON, ix + (iw + gap) * 2, by, iw, bh, dlg, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(kIdSrcDel)), hinst, nullptr);
  st->btn_sw = CreateWindowExW(0, L"BUTTON", initial_edit ? tr(L"开关", L"Switches") : tr(L"编辑", L"Edit"), WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON, rc.right - pad - bw * 2 - gap, by, bw, bh, dlg, reinterpret_cast<HMENU>(static_cast<UINT_PTR>(kIdSrcSwitch)), hinst, nullptr);
  st->btn_save = CreateWindowExW(0, L"BUTTON", tr(L"保存", L"Save"), WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_DEFPUSHBUTTON, rc.right - pad - bw, by, bw, bh, dlg, reinterpret_cast<HMENU>(IDOK), hinst, nullptr);
  if (st->font) {
    for (HWND c : {st->lv, st->ed_hint, st->ed, st->btn_cp, st->btn_reset, st->btn_up, st->btn_dn, st->btn_del, st->btn_sw, st->btn_save}) {
      SendMessageW(c, WM_SETFONT, reinterpret_cast<WPARAM>(st->font), TRUE);
    }
  }
  st->sync_view();
  start_sources_op(dlg, st, {}, "", false, false, true);
  MSG m{};
  BOOL gm = 1;
  while (!st->done && IsWindow(dlg) && (gm = GetMessageW(&m, nullptr, 0, 0)) > 0) {
    if (m.message == WM_KEYDOWN && m.wParam == VK_ESCAPE) {
      SendMessageW(dlg, WM_COMMAND, IDCANCEL, 0);
      continue;
    }
    if (!st->edit_mode && !st->busy && st->loaded && m.hwnd == st->lv) {
      if (m.message == WM_SYSKEYDOWN && (m.wParam == VK_UP || m.wParam == VK_DOWN)) {
        SendMessageW(dlg, WM_COMMAND, m.wParam == VK_UP ? kIdSrcUp : kIdSrcDown, 0);
        continue;
      }
      if (m.message == WM_KEYDOWN && m.wParam == VK_DELETE) {
        SendMessageW(dlg, WM_COMMAND, kIdSrcDel, 0);
        continue;
      }
    }
    if (!IsDialogMessageW(dlg, &m)) { TranslateMessage(&m); DispatchMessageW(&m); }
  }
  st->alive.store(false);
  if (IsWindow(dlg)) DestroyWindow(dlg);
  if (gm == 0) PostQuitMessage(static_cast<int>(m.wParam));
  if (st->font) { DeleteObject(st->font); st->font = nullptr; }
  if (st->bold_font) { DeleteObject(st->bold_font); st->bold_font = nullptr; }
  if (owner) { EnableWindow(owner, TRUE); SetForegroundWindow(owner); }
  changed_out = st->changed;
  return st->loaded;
}

}  // namespace muziko::dialogs
