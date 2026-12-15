#pragma once

#include "core/models.hpp"
#include "core/muziko_client.hpp"
#include "store/user_store.hpp"

#include <windows.h>

#include <cstdint>
#include <functional>
#include <string>

namespace muziko::dialogs {

/// 去除字符串首尾 ASCII 空白字符（空格、制表符、换行符）。
inline std::string trim_ascii_ws(std::string s) {
  size_t b = s.find_first_not_of(" \t\r\n");
  if (b == std::string::npos) return {};
  size_t e = s.find_last_not_of(" \t\r\n");
  return s.substr(b, e - b + 1);
}

/// 系统原生文件夹选择对话框（IFileOpenDialog）。
bool pick_folder(HWND owner, const std::wstring& title, std::string& path_utf8_out);

/// 系统原生文本输入对话框（使用 Win32 原生 EDIT 控件，100% 兼容中文 IME 与无障碍）。
bool prompt_text(HWND owner, const std::wstring& title, const std::wstring& label,
                 const std::string& initial_utf8, bool multiline,
                 std::string& value_utf8_out, bool allow_empty = true,
                 const std::wstring& placeholder = L"",
                 const std::wstring& action_label = L"",
                 const std::wstring& action_url = L"",
                 const std::wstring& ok_label = L"",
                 const std::wstring& ok_empty_label = L"",
                 std::function<bool(const std::string&, std::string&)> on_submit = nullptr);

enum class AboutAction {
  Close = 0,
  SwitchCore,
  Command,
};

/// 系统原生关于与设置对话框（对标 macOS SettingsView，支持内联设置指令、远程网页与切换连接）。
AboutAction show_about(HWND owner, const ServiceSummary& summary,
                       const UserStore& personal,
                       std::wstring* out_cmd = nullptr);

/// 系统原生平台账号对话框（列出各平台状态，支持扫码登录 / 输入凭据 / 退出）。
std::wstring show_vip_dialog(HWND owner, const ServiceSummary& summary,
                             const std::vector<VIPStatus>& vip_list);

/// 系统原生确认框。
bool confirm_action(HWND owner, const std::wstring& title, const std::wstring& message);

enum class QRLoginOutcome {
  Cancelled = 0,
  Succeeded,
  UseManual,
};

/// 系统原生扫码登录对话框（显示服务端生成的二维码 PNG 并每 2 秒轮询登录状态）。
QRLoginOutcome show_qr_login(HWND owner, const SourceMeta& meta,
                             std::vector<VIPStatus>& vips_out);

/// 系统原生数据迁移对话框（扫码 / 天书双模式，支持 user / vip / sources，多笔连续接收）。
bool show_transfer_dialog(HWND owner, const std::string& kind,
                          std::function<void(const TransferImportResult&)> on_imported,
                          std::function<void(const std::string&)> on_copy = nullptr);

bool show_sources_dialog(HWND owner, bool initial_edit, bool& changed_out,
                         std::function<void(const std::string&)> on_copy = nullptr,
                         std::function<void(const MuzikoClient::SourcesResult&)> on_saved = nullptr);

}  // namespace muziko::dialogs
