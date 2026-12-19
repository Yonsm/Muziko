#include "ui/dialogs_internal.hpp"

#include <bcrypt.h>
#include <richedit.h>
#include <winhttp.h>

#include <cctype>
#include <cstring>
#include <cwchar>
#include <filesystem>
#include <fstream>
#include <sstream>

namespace muziko::dialogs {
using namespace detail;
namespace {

// ============================================================================
// 主题化「软件更新」弹窗 (WinHTTP + CNG SHA-256 + 原地替换 + MSFTEDIT RTF)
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

bool download_and_verify_winhttp(const std::string& url, const std::wstring& dest_path, int64_t fallback_total,
                                 std::string expected_sha, const std::shared_ptr<std::atomic<bool>>& cancel,
                                 const std::function<void(int64_t, int64_t)>& on_progress, std::string& err_out) {
  expected_sha = trim_ascii_ws(std::move(expected_sha));
  for (char& c : expected_sha) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  if (expected_sha.rfind("sha256:", 0) == 0) expected_sha = trim_ascii_ws(expected_sha.substr(7));
  std::wstring wurl = utf8_to_wide(url);
  URL_COMPONENTSW uc{}; uc.dwStructSize = sizeof(uc);
  uc.dwSchemeLength = uc.dwHostNameLength = uc.dwUrlPathLength = uc.dwExtraInfoLength = static_cast<DWORD>(-1);
  if (wurl.empty() || !WinHttpCrackUrl(wurl.c_str(), static_cast<DWORD>(wurl.size()), 0, &uc) || !uc.dwHostNameLength) { err_out = tr_u8("无效的下载地址", "Invalid download URL"); return false; }
  std::wstring host(uc.lpszHostName, uc.dwHostNameLength), path(uc.lpszUrlPath, uc.dwUrlPathLength);
  if (uc.dwExtraInfoLength) path.append(uc.lpszExtraInfo, uc.dwExtraInfoLength);
  if (path.empty()) path = L"/";

  HINTERNET sess = WinHttpOpen(L"Muziko-Updater/1.0", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nullptr, nullptr, 0);
  if (!sess) sess = WinHttpOpen(L"Muziko-Updater/1.0", WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, nullptr, nullptr, 0);
  HINTERNET conn = nullptr, req = nullptr; BCRYPT_ALG_HANDLE alg = nullptr; BCRYPT_HASH_HANDLE hash = nullptr;
  std::ofstream ofs; bool created = false;
  auto cleanup = [&](bool rm) {
    if (ofs.is_open()) ofs.close();
    if (rm && created) { std::error_code ec; std::filesystem::remove(std::filesystem::path(dest_path), ec); }
    if (hash) BCryptDestroyHash(hash); if (alg) BCryptCloseAlgorithmProvider(alg, 0);
    if (req) WinHttpCloseHandle(req); if (conn) WinHttpCloseHandle(conn); if (sess) WinHttpCloseHandle(sess);
  };
  auto fail = [&](std::string msg) { err_out = std::move(msg); cleanup(true); return false; };
  if (!sess) return fail(tr_u8("初始化 WinHTTP 失败", "Failed to initialize WinHTTP"));
  WinHttpSetTimeouts(sess, 15000, 15000, 30000, 60000);
#ifndef WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3
  constexpr DWORD kTls13 = 0x00002000;
#else
  constexpr DWORD kTls13 = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3;
#endif
  DWORD tls = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 | kTls13, redir = WINHTTP_OPTION_REDIRECT_POLICY_DISALLOW_HTTPS_TO_HTTP, status = 0, ssz = sizeof(status);
  if (!WinHttpSetOption(sess, WINHTTP_OPTION_SECURE_PROTOCOLS, &tls, sizeof(tls))) { tls = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2; WinHttpSetOption(sess, WINHTTP_OPTION_SECURE_PROTOCOLS, &tls, sizeof(tls)); }
  if (!(conn = WinHttpConnect(sess, host.c_str(), uc.nPort, 0))) return fail(tr_u8("连接下载服务器失败", "Failed to connect to download server"));
  if (!(req = WinHttpOpenRequest(conn, L"GET", path.c_str(), nullptr, WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, uc.nScheme == INTERNET_SCHEME_HTTPS ? WINHTTP_FLAG_SECURE : 0)))
    return fail(tr_u8("创建下载请求失败", "Failed to create HTTP request"));
  WinHttpSetOption(req, WINHTTP_OPTION_REDIRECT_POLICY, &redir, sizeof(redir));
  if (!WinHttpSendRequest(req, WINHTTP_NO_ADDITIONAL_HEADERS, 0, nullptr, 0, 0, 0) || !WinHttpReceiveResponse(req, nullptr)) return fail(tr_u8("下载请求失败，请检查网络连接", "Download request failed"));
  if (!WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, nullptr, &status, &ssz, nullptr) || status != 200)
    return fail(std::string(tr_u8("服务器返回异常状态：", "Unexpected HTTP status: ")) + std::to_string(status));

  DWORD obj_len = 0, hash_len = 0, cb = 0; std::vector<UCHAR> obj, digest;
  if (!expected_sha.empty() && (BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0) < 0 ||
      BCryptGetProperty(alg, BCRYPT_OBJECT_LENGTH, reinterpret_cast<PUCHAR>(&obj_len), sizeof(obj_len), &cb, 0) < 0 ||
      BCryptGetProperty(alg, BCRYPT_HASH_LENGTH, reinterpret_cast<PUCHAR>(&hash_len), sizeof(hash_len), &cb, 0) < 0 || !obj_len || !hash_len ||
      (obj.resize(obj_len), digest.resize(hash_len), BCryptCreateHash(alg, &hash, obj.data(), obj_len, nullptr, 0, 0) < 0)))
    return fail(tr_u8("初始化 SHA-256 校验失败", "Failed to initialize SHA-256"));

  int64_t total = fallback_total, downloaded = 0; wchar_t lbuf[64]{}; DWORD lsz = sizeof(lbuf);
  if (WinHttpQueryHeaders(req, WINHTTP_QUERY_CONTENT_LENGTH, nullptr, lbuf, &lsz, nullptr)) if (int64_t p = _wtoi64(lbuf); p > 0) total = p;
  ofs.open(std::filesystem::path(dest_path), std::ios::binary | std::ios::trunc);
  if (!ofs) return fail(tr_u8("无法创建临时安装包文件", "Failed to create temporary file"));
  created = true; std::vector<char> buf(65536); uint64_t last_rep = 0; on_progress(0, total);
  for (DWORD avail = 0, got = 0;;) {
    if (cancel->load()) return fail(tr_u8("已取消下载", "Download cancelled"));
    if (!WinHttpQueryDataAvailable(req, &avail)) return fail(tr_u8("读取下载流失败", "Failed to read download stream"));
    if (!avail) break;
    if (!WinHttpReadData(req, buf.data(), std::min<DWORD>(avail, static_cast<DWORD>(buf.size())), &got)) return fail(tr_u8("下载中断，请重试", "Download interrupted"));
    if (!got) break;
    if (!ofs.write(buf.data(), static_cast<std::streamsize>(got))) return fail(tr_u8("写入临时文件失败（磁盘空间不足）", "Failed to write temporary file"));
    if (hash && BCryptHashData(hash, reinterpret_cast<PUCHAR>(buf.data()), got, 0) < 0) return fail(tr_u8("计算 SHA-256 失败", "SHA-256 hashing failed"));
    downloaded += got;
    if (uint64_t now = GetTickCount64(); now - last_rep >= 80 || (total > 0 && downloaded >= total)) { last_rep = now; on_progress(downloaded, total); }
  }
  ofs.flush();
  if (downloaded <= 0) return fail(tr_u8("下载的文件为空", "Downloaded file is empty"));
  if (hash) {
    if (BCryptFinishHash(hash, digest.data(), hash_len, 0) < 0) return fail(tr_u8("完成 SHA-256 校验失败", "Failed to finalize SHA-256 hash"));
    std::string hex; hex.reserve(digest.size() * 2);
    for (UCHAR b : digest) { hex.push_back("0123456789abcdef"[b >> 4]); hex.push_back("0123456789abcdef"[b & 0xF]); }
    if (hex != expected_sha) return fail(tr_u8("SHA-256 校验不匹配，已删除下载文件", "SHA-256 mismatch; downloaded file removed"));
  }
  cleanup(false); on_progress(downloaded, total > 0 ? total : downloaded);
  return true;
}

bool launch_in_place_update_script(const std::wstring& downloaded_exe, const std::wstring& cur_exe, std::string& err_out) {
  if (cur_exe.empty()) { err_out = tr_u8("无法获取当前程序路径", "Failed to resolve current executable path"); return false; }
  auto escape_cmd_val = [](const std::wstring& w, std::string& out) -> bool {
    std::string u8 = wide_to_utf8(w);
    if (u8.empty()) return false;
    out.clear(); out.reserve(u8.size() + 8);
    for (char ch : u8) {
      if (ch == '\r' || ch == '\n' || ch == '"') return false;
      if (ch == '%') out += "%%";
      else out.push_back(ch);
    }
    return true;
  };
  std::string src_esc, dst_esc;
  if (!escape_cmd_val(downloaded_exe, src_esc) || !escape_cmd_val(cur_exe, dst_esc)) {
    err_out = tr_u8("更新路径包含不支持的特殊字符", "Update path contains unsupported characters");
    return false;
  }
  std::error_code ec; DWORD pid = GetCurrentProcessId();
  auto script = std::filesystem::temp_directory_path(ec) / (L"muziko_updater_" + std::to_wstring(pid) + L".cmd");
  std::ostringstream bat;
  bat << "@echo off\r\nchcp 65001 >nul\r\nsetlocal\r\nset \"PID=" << pid << "\"\r\nset \"SRC=" << src_esc << "\"\r\nset \"DST=" << dst_esc
      << "\"\r\nset /a WAITS=0\r\n:wait_loop\r\ntasklist /FI \"PID eq %PID%\" /FO CSV /NH 2>nul | find \"\"\"%PID%\"\"\" >nul\r\n"
      << "if not errorlevel 1 (\r\nset /a WAITS+=1\r\nif %WAITS% LSS 30 (\r\nping -n 2 127.0.0.1 >nul\r\ngoto wait_loop\r\n)\r\n)\r\n"
      << "set /a RETRIES=0\r\n:move_loop\r\nmove /y \"%SRC%\" \"%DST%\" >nul 2>&1\r\nif errorlevel 1 (\r\nset /a RETRIES+=1\r\nif %RETRIES% LSS 15 (\r\nping -n 2 127.0.0.1 >nul\r\ngoto move_loop\r\n)\r\ndel /f /q \"%SRC%\" >nul 2>&1\r\nstart \"\" \"%DST%\"\r\ndel /f /q \"%~f0\" >nul 2>&1\r\nexit /b 1\r\n)\r\nstart \"\" \"%DST%\"\r\ndel /f /q \"%~f0\" >nul 2>&1\r\n";
  if (std::ofstream ofs(script, std::ios::binary | std::ios::trunc); !(ofs << bat.str()).flush()) { err_out = tr_u8("写入更新脚本失败", "Failed to write updater script"); return false; }
  std::wstring cmd = L"cmd.exe /c \"" + script.wstring() + L"\"";
  STARTUPINFOW si{}; si.cb = sizeof(si); si.dwFlags = STARTF_USESHOWWINDOW; si.wShowWindow = SW_HIDE; PROCESS_INFORMATION pi{};
  if (!CreateProcessW(nullptr, cmd.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW | DETACHED_PROCESS, nullptr, nullptr, &si, &pi)) {
    std::filesystem::remove(script, ec); err_out = tr_u8("启动更新脚本失败", "Failed to launch updater script"); return false;
  }
  CloseHandle(pi.hThread); CloseHandle(pi.hProcess); return true;
}

struct UpdateDialogState : DialogBase {
  UpdateInfo info;
  UpdateDialogAction action = UpdateDialogAction::Close;
  bool busy = false, is_error = false, finished_restart = false;
  float progress = 0.0f;
  std::shared_ptr<std::atomic<bool>> cancel = std::make_shared<std::atomic<bool>>(false);
  mutable std::mutex mu;
  std::wstring status_text;
  RECT ver_card_rc{}, notes_rc{}, prog_rc{};
  HFONT f_ver_bold = nullptr, f_ver_small = nullptr;
  HWND lbl_status = nullptr, ed_notes = nullptr, btn_ignore = nullptr, btn_cancel = nullptr, btn_action = nullptr;

  bool can_close() override { std::lock_guard<std::mutex> lk(mu); return !busy; }

  void sync_ui(HWND hwnd) {
    bool b = false, r = false; std::wstring s;
    { std::lock_guard<std::mutex> lk(mu); b = busy; r = finished_restart; s = status_text; }
    set_text_redraw(lbl_status, s.c_str());
    if (btn_ignore) EnableWindow(btn_ignore, !b);
    if (btn_action) { EnableWindow(btn_action, !b); SetWindowTextW(btn_action, b ? tr(L"更新中…", L"Updating…") : (info.can_in_place_exe_update() ? tr(L"立即更新", L"Update Now") : tr(L"前往下载", L"Download"))); }
    if (btn_cancel) SetWindowTextW(btn_cancel, b ? tr(L"取消下载", L"Cancel") : tr(L"稍后", L"Later"));
    InvalidateRect(hwnd, &prog_rc, FALSE);
    if (r) { action = UpdateDialogAction::AppliedAndRestart; close_now(hwnd); }
  }
  bool custom_static_color(HWND c, HDC hdc, LRESULT& out) const override {
    if (!tg.br_card || c != ed_notes) return false;
    SetTextColor(hdc, tg.text); SetBkColor(hdc, tg.card); out = reinterpret_cast<LRESULT>(tg.br_card); return true;
  }
  bool is_danger_static(HWND c) const override { if (c != lbl_status) return false; std::lock_guard<std::mutex> lk(mu); return is_error; }
  void on_destroy(HWND) override { cancel->store(true); }
};

void start_in_place_update_worker(HWND hwnd, std::shared_ptr<UpdateDialogState> st) {
  auto cancel = st->cancel = std::make_shared<std::atomic<bool>>(false);
  auto post = [hwnd, st](bool busy, bool err, float prog, std::wstring txt, bool restart = false) {
    { std::lock_guard<std::mutex> lk(st->mu); st->busy = busy; st->is_error = err; st->progress = prog; st->status_text = std::move(txt); st->finished_restart = restart; }
    if (st->alive.load() && IsWindow(hwnd)) PostMessageW(hwnd, WM_APP_UPD_STATE, 0, 0);
  };
  post(true, false, 0.0f, tr(L"正在连接下载服务器…", L"Connecting to download server…"));
  st->sync_ui(hwnd);
  UpdateInfo info = st->info;
  std::thread([cancel, info, post]() {
    wchar_t cur_buf[4096]{}; DWORD cn = GetModuleFileNameW(nullptr, cur_buf, 4096);
    std::wstring cur_exe = (cn > 0 && cn < 4096) ? std::wstring(cur_buf, cn) : L"";
    std::error_code ec; std::wstring fname = L"muziko_update_" + std::to_wstring(GetCurrentProcessId()) + L".exe.tmp";
    std::filesystem::path temp_p;
    bool dir_writable = false;
    if (!cur_exe.empty()) {
      auto same = std::filesystem::path(cur_exe).parent_path() / fname;
      if (std::ofstream probe(same, std::ios::binary | std::ios::trunc); probe.is_open()) {
        probe.close(); std::filesystem::remove(same, ec); temp_p = same; dir_writable = true;
      }
    }
    if (!dir_writable) {
      post(false, true, 0.0f, tr(L"当前安装目录不可写，请点击「查看发布页」手动下载更新", L"Install folder is not writable. Please open Release Page to download manually."));
      return;
    }
    std::string err;
    bool ok = download_and_verify_winhttp(info.download_url, temp_p.wstring(), info.asset_size, info.sha256, cancel, [&](int64_t got, int64_t total) {
      float p = total > 0 ? std::clamp(static_cast<float>(got) / total, 0.0f, 1.0f) : 0.0f;
      post(true, false, p, std::wstring(tr(L"正在下载更新 ", L"Downloading ")) +
          (total > 0 ? std::to_wstring(static_cast<int>(std::lround(p * 100.0f))) + L"% (" + format_bytes_w(got) + L" / " + format_bytes_w(total) + L")" : format_bytes_w(got)));
    }, err);
    if (!ok) { post(false, !cancel->load(), 0.0f, utf8_to_wide(err.empty() ? tr_u8("下载失败", "Download failed") : err)); return; }
    if (cancel->load()) { std::filesystem::remove(temp_p, ec); post(false, false, 0.0f, tr(L"已取消更新", L"Update cancelled")); return; }
    post(true, false, 1.0f, tr(L"校验通过，正在准备替换并重启…", L"Verified. Preparing to restart…"));
    if (!launch_in_place_update_script(temp_p.wstring(), cur_exe, err)) { std::filesystem::remove(temp_p, ec); post(false, true, 0.0f, utf8_to_wide(err)); return; }
    post(false, false, 1.0f, tr(L"正在重启应用…", L"Restarting…"), true);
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
      int pad = S(20), cw = cli.right - pad * 2, bh = S(34), sh = S(18), ph = S(6), in = S(12);
      int fy = cli.bottom - pad - bh, py = fy - S(14) - ph, sy = py - S(6) - sh;
      st->ver_card_rc = {pad, S(14), pad + cw, S(76)};
      st->notes_rc = {pad, st->ver_card_rc.bottom + S(12), pad + cw, std::max<int>(st->ver_card_rc.bottom + S(100), sy - S(10))};
      std::string notes_md = st->info.release_notes.empty() ? tr_u8("暂无更新说明。", "No release notes provided.") : normalize_release_notes(st->info.release_notes);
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
      st->lbl_status = mk_static(hwnd, *st, L"", pad, sy, cw, sh, f3, false, true, SS_ENDELLIPSIS);
      st->prog_rc = {pad, py, pad + cw, py + ph};
      int gap = S(8), w_ign = is_zh() ? S(92) : S(106), w_rel = w_ign, w_can = is_zh() ? S(76) : S(80), w_act = is_zh() ? S(96) : S(108);
      HFONT bf = f2;
      if (w_ign + w_rel + w_can + w_act + gap * 3 > cw) {
        bf = f3;
        gap = S(6);
        int avail = cw - gap * 3;
        w_can = S(60);
        w_act = is_zh() ? S(68) : S(78);
        int rem = avail - w_can - w_act;
        if (rem >= S(100)) {
          w_ign = is_zh() ? rem / 2 : (std::min)(S(56), rem * 2 / 5);
          w_rel = rem - w_ign;
        } else {
          w_ign = w_rel = w_can = w_act = (std::max)(S(40), avail / 4);
        }
      }
      int rx = pad + cw - w_act;
      st->btn_ignore = mk_btn(hwnd, tr(L"忽略此版本", L"Ignore"), pad, fy, w_ign, bh, kIdUpdIgnore, bf);
      HWND btn_rel = mk_btn(hwnd, tr(L"查看发布页", L"Release Page"), pad + w_ign + gap, fy, w_rel, bh, kIdUpdRelease, bf);
      if (st->info.release_url.empty()) EnableWindow(btn_rel, FALSE);
      st->btn_cancel = mk_btn(hwnd, tr(L"稍后", L"Later"), rx - gap - w_can, fy, w_can, bh, IDCANCEL, bf);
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
      // Meta row: published date · asset size
      std::wstring meta;
      if (!st->info.published_at.empty()) meta += tr(L"发布于 ", L"Published ") + utf8_to_wide(st->info.published_at.substr(0, 10));
      if (st->info.asset_size > 0) { if (!meta.empty()) meta += L"  ·  "; meta += format_bytes_w(st->info.asset_size); }
      if (!meta.empty()) {
        SetTextColor(hdc, st->tg.text_sec);
        RECT mrc{vx, vy + S(25), st->ver_card_rc.right - S(16), st->ver_card_rc.bottom - S(8)};
        DrawTextW(hdc, meta.c_str(), -1, &mrc, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
      }
      SelectObject(hdc, old_f);

      draw_round_box(hdc, st->notes_rc, S(14), st->tg.card, st->tg.border, 1.0f);
      float prog = 0.0f; bool busy = false; { std::lock_guard<std::mutex> lk(st->mu); prog = st->progress; busy = st->busy; }
      if (busy || prog > 0.0f) {
        int rad = std::max<int>(2, (st->prog_rc.bottom - st->prog_rc.top) / 2);
        draw_round_box(hdc, st->prog_rc, rad, st->tg.border, st->tg.border, 0.0f);
        if (prog > 0.0f) {
          RECT frc = st->prog_rc;
          frc.right = std::min<int>(st->prog_rc.right, st->prog_rc.left + std::max<int>(rad * 2, static_cast<int>(std::lround((st->prog_rc.right - st->prog_rc.left) * std::clamp(prog, 0.0f, 1.0f)))));
          draw_round_box(hdc, frc, rad, st->tg.accent, st->tg.accent, 0.0f);
        }
      }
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
      if (id == IDCANCEL) { bool b = false; { std::lock_guard<std::mutex> lk(st->mu); b = st->busy; } if (b) st->cancel->store(true); else st->close_now(hwnd); return 0; }
      if (id == kIdUpdIgnore) { st->action = UpdateDialogAction::IgnoreVersion; st->close_now(hwnd); return 0; }
      if (id == kIdUpdRelease) { open_http_url_u8(hwnd, st->info.release_url); return 0; }
      if (id == kIdUpdAction) {
        if (st->info.can_in_place_exe_update()) start_in_place_update_worker(hwnd, st);
        else { open_http_url_u8(hwnd, !st->info.download_url.empty() ? st->info.download_url : st->info.release_url); st->close_now(hwnd); }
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
  run_modal_dialog(owner, L"MuzikoUpdateDlg", modal_wnd_proc<UpdateDialogState, update_dialog_msg>, tr(L"发现新版本", L"Update Available"), 500, 420, WS_POPUP | WS_CAPTION | WS_SYSMENU, st);
  return st->action;
}


}  // namespace muziko::dialogs
