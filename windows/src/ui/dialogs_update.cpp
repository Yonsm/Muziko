#include "ui/dialogs_internal.hpp"
#include "core/muziko_bridge.hpp"
#include "core/muziko_client.hpp"

#include <richedit.h>

#include <cstring>
#include <cwchar>
#include <filesystem>
#include <fstream>
#include <sstream>

namespace muziko::dialogs {
using namespace detail;
namespace {

// ============================================================================
// 主题化「软件更新」弹窗 (Go 统一更新下载 + 原地替换 + MSFTEDIT RTF)
// ============================================================================

constexpr UINT WM_APP_UPD_STATE = WM_APP + 240;
enum UpdateCtrlId : int { kIdUpdIgnore = 6701, kIdUpdRelease = 6702, kIdUpdAction = 6703 };

std::wstring format_bytes_w(int64_t b) {
  if (b <= 0) return L"";
  wchar_t buf[48]{};
  if (b >= 1048576) std::swprintf(buf, 48, L"%.1f MB", b / 1048576.0);
  else if (b >= 1024) std::swprintf(buf, 48, L"%.0f KB", b / 1024.0);
  else std::swprintf(buf, 48, L"%lld B", static_cast<long long>(b));
  return buf;
}

bool launch_self_updater(const std::wstring& downloaded_tmp, const std::wstring& cur_exe, std::string& err_out) {
  if (cur_exe.empty()) { err_out = tr_u8("无法获取当前程序路径", "Failed to resolve current executable path"); return false; }
  DWORD pid = GetCurrentProcessId();
  std::filesystem::path cur_path(cur_exe);
  std::wstring ext = cur_path.extension().wstring();
  if (ext.empty()) ext = L".exe";
  // 避免文件名包含 update/updater/setup/install 等 Windows UAC 安装器启发式关键词，防止无 manifest 的目标程序触发 ERROR_ELEVATION_REQUIRED(740)
  std::filesystem::path updater_path = cur_path.parent_path() / (L".muziko_stage_" + std::to_wstring(pid) + ext);
  if (!MoveFileExW(downloaded_tmp.c_str(), updater_path.c_str(), MOVEFILE_REPLACE_EXISTING)) {
    err_out = tr_u8("准备更新程序失败", "Failed to prepare updater executable");
    return false;
  }
  std::wstring cmd = L"\"" + updater_path.wstring() + L"\" --apply-update " + std::to_wstring(pid) + L" \"" + cur_exe + L"\"";
  STARTUPINFOW si{}; si.cb = sizeof(si);
  PROCESS_INFORMATION pi{};
  if (!CreateProcessW(updater_path.c_str(), cmd.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi)) {
    DWORD gle = GetLastError();
    std::error_code ec;
    std::filesystem::remove(updater_path, ec);
    err_out = std::string(tr_u8("启动更新程序失败", "Failed to launch updater executable")) + " (" + std::to_string(gle) + ")";
    return false;
  }
  CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
  return true;
}

struct UpdateDialogState : DialogBase {
  UpdateInfo info;
  UpdateDialogAction action = UpdateDialogAction::Close;
  bool busy = false, is_error = false, finished_restart = false;
  mutable std::mutex mu;
  std::wstring status_text;
  RECT ver_card_rc{}, notes_rc{};
  HFONT f_ver_bold = nullptr, f_ver_small = nullptr;
  HWND lbl_status = nullptr, ed_notes = nullptr, btn_ignore = nullptr, btn_action = nullptr;

  bool can_close() override { std::lock_guard<std::mutex> lk(mu); return !busy; }

  void sync_ui(HWND hwnd) {
    bool b = false, r = false; std::wstring s;
    { std::lock_guard<std::mutex> lk(mu); b = busy; r = finished_restart; s = status_text; }
    set_text_redraw(lbl_status, s.c_str());
    if (btn_ignore) EnableWindow(btn_ignore, !b);
    if (btn_action) {
      EnableWindow(btn_action, !b);
      SetWindowTextW(btn_action, b ? tr(L"正在更新…", L"Updating…") : (info.can_in_place_exe_update() ? tr(L"立即更新", L"Update Now") : tr(L"前往下载", L"Download")));
    }
    if (r) { action = UpdateDialogAction::AppliedAndRestart; close_now(hwnd); }
  }
  bool custom_static_color(HWND c, HDC hdc, LRESULT& out) const override {
    if (!tg.br_card || c != ed_notes) return false;
    SetTextColor(hdc, tg.text); SetBkColor(hdc, tg.card); out = reinterpret_cast<LRESULT>(tg.br_card); return true;
  }
  bool is_danger_static(HWND c) const override { if (c != lbl_status) return false; std::lock_guard<std::mutex> lk(mu); return is_error; }
};

void start_in_place_update_worker(HWND hwnd, std::shared_ptr<UpdateDialogState> st) {
  auto post = [hwnd, st](bool busy, bool err, std::wstring txt, bool restart = false) {
    { std::lock_guard<std::mutex> lk(st->mu); st->busy = busy; st->is_error = err; st->status_text = std::move(txt); st->finished_restart = restart; }
    if (st->alive.load() && IsWindow(hwnd)) PostMessageW(hwnd, WM_APP_UPD_STATE, 0, 0);
  };
  post(true, false, tr(L"正在下载并校验更新…", L"Downloading and verifying update…"));
  UpdateInfo info = st->info;
  std::thread([info, post]() {
    wchar_t cur_buf[4096]{}; DWORD cn = GetModuleFileNameW(nullptr, cur_buf, 4096);
    std::wstring cur_exe = (cn > 0 && cn < 4096) ? std::wstring(cur_buf, cn) : L"";
    std::error_code ec;
    std::filesystem::path temp_p;
    if (!cur_exe.empty()) {
      auto same = std::filesystem::path(cur_exe).parent_path() / (L".muziko_dl_" + std::to_wstring(GetCurrentProcessId()) + L".tmp");
      if (std::ofstream probe(same, std::ios::binary | std::ios::trunc); probe.is_open()) {
        probe.close(); std::filesystem::remove(same, ec); temp_p = same;
      }
    }
    if (temp_p.empty()) {
      post(false, true, tr(L"当前安装目录不可写，请点击「查看发布页」手动下载更新", L"Install folder is not writable. Please open Release Page to download manually."));
      return;
    }
    std::string err;
    if (!MuzikoClient().download_update(info.download_url, wide_to_utf8(temp_p.wstring()), info.sha256, err)) {
      std::filesystem::remove(temp_p, ec);
      post(false, true, utf8_to_wide(err.empty() ? tr_u8("下载失败", "Download failed") : err));
      return;
    }
    if (!launch_self_updater(temp_p.wstring(), cur_exe, err)) {
      std::filesystem::remove(temp_p, ec);
      post(false, true, utf8_to_wide(err));
      return;
    }
    post(false, false, tr(L"正在重启应用…", L"Restarting…"), true);
  }).detach();
}

std::string normalize_release_notes(std::string md) {
  if (is_zh()) { const std::string f = "Full Changelog", t = "完整变更记录"; for (size_t p = 0; (p = md.find(f, p)) != std::string::npos; p += t.size()) md.replace(p, f.size(), t); }
  return md;
}

std::string markdown_to_rtf(const std::string& md, const DialogThemeGdi& tg) {
  auto rgb = [](COLORREF c) { return "\\red" + std::to_string(GetRValue(c)) + "\\green" + std::to_string(GetGValue(c)) + "\\blue" + std::to_string(GetBValue(c)) + ";"; };
  auto esc = [](std::string& o, const std::string& u8) {
    for (wchar_t wc : utf8_to_wide(u8)) {
      if (wc == L'\\' || wc == L'{' || wc == L'}') { o.push_back('\\'); o.push_back(static_cast<char>(wc)); }
      else if (wc >= 0x20 && wc < 0x7f) o.push_back(static_cast<char>(wc));
      else if (wc >= 0x80) o += "\\u" + std::to_string(static_cast<int16_t>(wc)) + "?";
    }
  };
  auto inline_md = [&](std::string& o, const std::string& s) {
    for (size_t i = 0, n = s.size(); i < n;) {
      if (s[i] == '`') if (size_t e = s.find('`', i + 1); e != std::string::npos) { o += "{\\f1\\fs18\\cf3 "; esc(o, s.substr(i + 1, e - i - 1)); o += "}"; i = e + 1; continue; }
      if (i + 1 < n && s[i] == '*' && s[i + 1] == '*') if (size_t e = s.find("**", i + 2); e != std::string::npos) { o += "{\\b "; esc(o, s.substr(i + 2, e - i - 2)); o += "}"; i = e + 2; continue; }
      if (s[i] == '[') if (size_t rb = s.find("](", i + 1); rb != std::string::npos) if (size_t rp = s.find(')', rb + 2); rp != std::string::npos) { o += "{\\cf3 "; esc(o, s.substr(i + 1, rb - i - 1)); o += "}"; i = rp + 1; continue; }
      size_t j = i + 1;
      while (j < n && s[j] != '`' && s[j] != '[' && !(j + 1 < n && s[j] == '*' && s[j + 1] == '*')) ++j;
      esc(o, s.substr(i, j - i)); i = j;
    }
  };
  std::string out = "{\\rtf1\\ansi\\ansicpg65001\\uc1\\deff0{\\fonttbl{\\f0\\fnil\\fcharset134 Microsoft YaHei UI;}{\\f1\\fmodern\\fcharset0 Consolas;}}{\\colortbl;" + rgb(tg.text) + rgb(tg.text_sec) + rgb(tg.accent) + "}";
  std::istringstream iss(md); std::string line; bool first = true;
  while (std::getline(iss, line)) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    size_t sp = 0; while (sp < line.size() && line[sp] == ' ') ++sp;
    if (sp == line.size()) { if (!first) out += "\\pard\\sa40\\fs10\\par\n"; continue; }
    if (line[sp] == '#') {
      size_t h = sp; while (h < line.size() && line[h] == '#') ++h;
      size_t level = h - sp; while (h < line.size() && line[h] == ' ') ++h;
      out += (first ? "\\pard\\sa60\\f0\\b" : "\\pard\\sb120\\sa60\\f0\\b");
      out += (level <= 1 ? "\\fs23\\cf1 " : (level == 2 ? "\\fs21\\cf1 " : "\\fs20\\cf1 "));
      inline_md(out, line.substr(h)); out += "\\b0\\fs19\\par\n";
    } else if (sp + 1 < line.size() && (line[sp] == '-' || line[sp] == '*' || line[sp] == '+') && line[sp + 1] == ' ') {
      out += "\\pard\\li" + std::to_string(240 + static_cast<int>(sp) * 60) + "\\fi-150\\sa50\\sl260\\slmult1\\f0\\fs19\\cf2\\u8226? \\cf1 ";
      inline_md(out, line.substr(sp + 2)); out += "\\par\n";
    } else {
      out += "\\pard\\sa60\\sl260\\slmult1\\f0\\fs19\\cf1 "; inline_md(out, line.substr(sp)); out += "\\par\n";
    }
    first = false;
  }
  return out + "}";
}

struct RtfStreamBuf { const char* data; size_t len, pos; };
DWORD CALLBACK rtf_stream_cb(DWORD_PTR cookie, LPBYTE buf, LONG cb, LONG* pcb) {
  auto* s = reinterpret_cast<RtfStreamBuf*>(cookie);
  LONG n = static_cast<LONG>(std::min<size_t>(static_cast<size_t>(std::max<LONG>(0, cb)), s->len - s->pos));
  if (n > 0) { std::memcpy(buf, s->data + s->pos, static_cast<size_t>(n)); s->pos += static_cast<size_t>(n); }
  if (pcb) *pcb = n;
  return 0;
}

LRESULT update_dialog_msg(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, const std::shared_ptr<UpdateDialogState>& st) {
  switch (msg) {
    case WM_CREATE: {
      st->init_theme(hwnd);
      auto S = [&](int d) { return st->S(d); };
      st->f_ver_bold = st->fonts.add(15, st->dpi, FW_SEMIBOLD);
      st->f_ver_small = st->fonts.add(12, st->dpi, FW_SEMIBOLD);
      HFONT f2 = st->fonts.add(13, st->dpi), f3 = st->fonts.add(12, st->dpi);
      RECT cli{}; GetClientRect(hwnd, &cli);
      int pad = S(20), cw = cli.right - pad * 2, bh = S(34), sh = S(32), in = S(12);
      int fy = cli.bottom - pad - bh, sy = fy - S(8) - sh;
      st->ver_card_rc = {pad, S(14), pad + cw, S(76)};
      st->notes_rc = {pad, st->ver_card_rc.bottom + S(12), pad + cw, std::max<int>(st->ver_card_rc.bottom + S(100), sy - S(8))};
      std::string notes_md = st->info.release_notes.empty() ? tr_u8("暂无更新说明", "No release notes") : normalize_release_notes(st->info.release_notes);
      static HMODULE msftedit = LoadLibraryW(L"Msftedit.dll");
      int nx = st->notes_rc.left + in, ny = st->notes_rc.top + in, nw = st->notes_rc.right - st->notes_rc.left - in * 2, nh = st->notes_rc.bottom - st->notes_rc.top - in * 2;
      if (msftedit) st->ed_notes = CreateWindowExW(0, MSFTEDIT_CLASS, L"", WS_CHILD | WS_VISIBLE | WS_VSCROLL | ES_MULTILINE | ES_READONLY | ES_AUTOVSCROLL, nx, ny, nw, nh, hwnd, nullptr, nullptr, nullptr);
      if (st->ed_notes) {
        SendMessageW(st->ed_notes, EM_SETBKGNDCOLOR, 0, static_cast<LPARAM>(st->tg.card));
        std::string rtf = markdown_to_rtf(notes_md, st->tg); RtfStreamBuf sbuf{rtf.data(), rtf.size(), 0};
        EDITSTREAM es{reinterpret_cast<DWORD_PTR>(&sbuf), 0, rtf_stream_cb};
        SendMessageW(st->ed_notes, EM_STREAMIN, SF_RTF, reinterpret_cast<LPARAM>(&es)); SendMessageW(st->ed_notes, EM_SETSEL, 0, 0);
      } else {
        std::wstring notes = utf8_to_wide(to_crlf(notes_md));
        st->ed_notes = mk_ctrl(hwnd, L"EDIT", notes.c_str(), WS_VSCROLL | ES_MULTILINE | ES_READONLY | ES_AUTOVSCROLL, nx, ny, nw, nh, f2);
      }
      if (st->ed_notes) SetWindowTheme(st->ed_notes, st->tg.is_dark ? L"DarkMode_Explorer" : L"Explorer", nullptr);
      st->lbl_status = mk_static(hwnd, *st, L"", pad, sy, cw, sh, f3, false, true);
      int gap = S(8), w_ign = is_zh() ? S(96) : S(92), w_rel = is_zh() ? S(96) : S(112), w_act = is_zh() ? S(100) : S(114);
      HFONT bf = f2;
      if (w_ign + w_rel + w_act + gap * 2 > cw) {
        bf = f3;
        gap = S(6);
        int avail = cw - gap * 2;
        w_ign = (std::max)(S(56), avail * 28 / 100);
        w_rel = (std::max)(S(64), avail * 34 / 100);
        w_act = (std::max)(S(64), avail - w_ign - w_rel);
      }
      int rx = pad + cw - w_act;
      st->btn_ignore = mk_btn(hwnd, tr(L"忽略此版本", L"Ignore"), pad, fy, w_ign, bh, kIdUpdIgnore, bf);
      HWND btn_rel = mk_btn(hwnd, tr(L"查看发布页", L"Release Page"), pad + w_ign + gap, fy, w_rel, bh, kIdUpdRelease, bf);
      if (st->info.release_url.empty()) EnableWindow(btn_rel, FALSE);
      st->btn_action = mk_btn(hwnd, st->info.can_in_place_exe_update() ? tr(L"立即更新", L"Update Now") : tr(L"前往下载", L"Download"), rx, fy, w_act, bh, kIdUpdAction, bf);
      return 0;
    }
    case WM_APP_UPD_STATE: st->sync_ui(hwnd); return 0;
    case WM_PAINT: {
      BufferedPaint bp(hwnd, *st);
      HDC hdc = bp.dc();
      auto S = [&](int d) { return st->S(d); };
      // macOS-aligned version summary card
      draw_round_box(hdc, st->ver_card_rc, S(14), st->tg.card, st->tg.border, 1.0f);
      SetBkMode(hdc, TRANSPARENT);
      std::wstring cur_v = utf8_to_wide(st->info.current_version.empty() ? APP_VERSION : st->info.current_version);
      std::wstring new_v = utf8_to_wide(st->info.latest_version);
      int vx = st->ver_card_rc.left + S(16), vy = st->ver_card_rc.top + S(11);
      HGDIOBJ old_f = SelectObject(hdc, st->f_ver_bold);
      SetTextColor(hdc, st->tg.text);
      std::wstring ver_line = cur_v + L"  →  " + new_v;
      RECT vrc{vx, vy, st->ver_card_rc.right - S(84), vy + S(22)};
      RECT vcalc = vrc;
      DrawTextW(hdc, ver_line.c_str(), -1, &vcalc, DT_CALCRECT | DT_SINGLELINE | DT_NOPREFIX);
      DrawTextW(hdc, ver_line.c_str(), -1, &vrc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
      // "最新" accentSoft pill
      std::wstring pill = tr(L"最新", L"NEW");
      SelectObject(hdc, st->f_ver_small);
      RECT pcalc{0, 0, S(80), S(20)};
      DrawTextW(hdc, pill.c_str(), -1, &pcalc, DT_CALCRECT | DT_SINGLELINE | DT_NOPREFIX);
      int pw = (pcalc.right - pcalc.left) + S(16), ph_p = S(20);
      int px = std::min<int>(vcalc.right + S(10), st->ver_card_rc.right - S(16) - pw);
      RECT pill_rc{px, vy + S(1), px + pw, vy + S(1) + ph_p};
      draw_round_box(hdc, pill_rc, ph_p / 2, st->tg.accent_soft, st->tg.accent_soft, 0.0f);
      SetTextColor(hdc, st->tg.accent);
      DrawTextW(hdc, pill.c_str(), -1, &pill_rc, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
      // Meta row: published date · asset name · asset size
      std::wstring meta;
      if (!st->info.published_at.empty()) meta += tr(L"发布于 ", L"Published ") + utf8_to_wide(st->info.published_at.substr(0, 10));
      if (!st->info.asset_name.empty()) { if (!meta.empty()) meta += L"  ·  "; meta += utf8_to_wide(st->info.asset_name); }
      if (st->info.asset_size > 0) { if (!meta.empty()) meta += L"  ·  "; meta += format_bytes_w(st->info.asset_size); }
      if (!meta.empty()) {
        SetTextColor(hdc, st->tg.text_sec);
        RECT mrc{vx, vy + S(25), st->ver_card_rc.right - S(16), st->ver_card_rc.bottom - S(8)};
        DrawTextW(hdc, meta.c_str(), -1, &mrc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
      }
      SelectObject(hdc, old_f);

      draw_round_box(hdc, st->notes_rc, S(14), st->tg.card, st->tg.border, 1.0f);
      return 0;
    }
    case WM_DRAWITEM:
      if (lp) {
        auto* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lp); int id = static_cast<int>(dis->CtlID);
        draw_themed_button(dis, st->tg, id == kIdUpdAction ? BtnStyle::Primary : (id == kIdUpdIgnore ? BtnStyle::Subtle : BtnStyle::Secondary), st->dpi);
        return TRUE;
      }
      break;
    case WM_COMMAND: {
      int id = LOWORD(wp);
      if (id == IDCANCEL) { if (st->can_close()) st->close_now(hwnd); return 0; }
      if (id == kIdUpdIgnore) { if (!st->can_close()) return 0; st->action = UpdateDialogAction::IgnoreVersion; st->close_now(hwnd); return 0; }
      if (id == kIdUpdRelease) { open_http_url_u8(hwnd, st->info.release_url); return 0; }
      if (id == kIdUpdAction) {
        if (!st->can_close()) return 0;
        if (st->info.can_in_place_exe_update()) start_in_place_update_worker(hwnd, st);
        else open_http_url_u8(hwnd, "https://muziko.me/#download");
        return 0;
      }
      break;
    }
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}


}  // namespace

UpdateDialogAction show_update_dialog(HWND owner, const UpdateInfo& info) {
  auto st = std::make_shared<UpdateDialogState>(); st->info = info;
  run_modal_dialog(owner, L"MuzikoUpdateDlg", modal_wnd_proc<UpdateDialogState, update_dialog_msg>, tr(L"发现新版本", L"Update Available"), 500, 620, WS_POPUP | WS_CAPTION | WS_SYSMENU, st, 0, true);
  return st->action;
}


}  // namespace muziko::dialogs
