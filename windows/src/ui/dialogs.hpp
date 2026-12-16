#pragma once

#include "core/models.hpp"
#include "core/muziko_client.hpp"
#include "store/config_store.hpp"
#include "store/user_store.hpp"
#include "ui/theme.hpp"

#include <windows.h>

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace muziko::dialogs {

/// 更新全局弹窗深浅色主题色板（同步暗黑标题栏、背景色、自绘按钮与输入控件配色）。
void set_dialog_theme(const ThemePalette& pal);

/// 获取当前全局弹窗主题色板（未显式设置时默认解析系统主题）。
const ThemePalette& current_dialog_theme();

/// 全局最高优先级顶置 Toast 浮窗（不抢焦点、不穿透遮挡、跟随活动窗口顶部居中）。
void show_toast(HWND owner, const std::string& msg, bool is_error = false, bool persist = false, bool dismissible = true);
void hide_toast();
void sync_toast_theme();
void sync_toast_pos(HWND anchor = nullptr);
bool is_toast_visible();

/// 去除字符串首尾 ASCII 空白字符（空格、制表符、换行符）。
inline std::string trim_ascii_ws(std::string s) {
  size_t b = s.find_first_not_of(" \t\r\n");
  if (b == std::string::npos) return {};
  size_t e = s.find_last_not_of(" \t\r\n");
  return s.substr(b, e - b + 1);
}

/// 系统原生文件夹选择对话框（IFileOpenDialog）。
bool pick_folder(HWND owner, const std::wstring& title, std::string& path_utf8_out);

/// 主题化文本输入对话框（使用 Win32 原生 EDIT 控件，100% 兼容中文 IME 与无障碍）。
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

/// 设置弹窗实时回调：返回 true 表示调用方已实时处理该指令且保持设置窗口打开；
/// 返回 false 则按兼容逻辑关闭窗口并返回 AboutAction::Command。
using AboutLiveCallback = std::function<bool(HWND about_hwnd, const std::wstring& cmd)>;

/// 设置弹窗内手动检查更新完成回调，用于同步主窗口的可用更新状态与提示。
using AboutUpdateCheckedCallback =
    std::function<void(bool ok, const UpdateInfo& info, const std::string& err)>;

/// 主题化关于与设置对话框（对标 macOS SettingsView，支持实时切换主题/音质/关闭行为/代理、远程网页与切换连接）。
AboutAction show_about(HWND owner, const ServiceSummary& summary,
                       const UserStore& personal,
                       std::wstring* out_cmd = nullptr,
                       AboutLiveCallback on_live_cmd = nullptr,
                       const UpdateInfo* available_update = nullptr,
                       AboutUpdateCheckedCallback on_update_checked = nullptr);

enum class UpdateDialogAction { Close = 0, IgnoreVersion, AppliedAndRestart };
UpdateDialogAction show_update_dialog(HWND owner, const UpdateInfo& info);

/// 平台账号弹窗实时更新回调：同步最新 vip_list、清理云歌单缓存并触发 Toast。
using VipUpdatedCallback = std::function<void(const std::vector<VIPStatus>& vip_list, bool clear_cloud,
                                              const std::string& toast_msg, bool is_error)>;

/// 主题化平台账号对话框（完全对标 macOS AppleVIPSheet：列表 + 扫码 + 凭据二级页面）。
void show_vip_dialog(HWND owner, const ServiceSummary& summary,
                     const std::vector<VIPStatus>& vip_list,
                     VipUpdatedCallback on_updated = nullptr);

/// 主题化确认框（可选 ok_label 自定义确认文案，alt_label + alt_out 提供第 3 个危险动作按钮）。
bool confirm_action(HWND owner, const std::wstring& title, const std::wstring& message,
                    const std::wstring& ok_label = L"", const std::wstring& alt_label = L"", bool* alt_out = nullptr);

enum class QRLoginOutcome {
  Cancelled = 0,
  Succeeded,
  UseManual,
};

/// 主题化扫码登录对话框（显示服务端生成的二维码 PNG 并每 2 秒轮询登录状态）。
QRLoginOutcome show_qr_login(HWND owner, const SourceMeta& meta,
                             std::vector<VIPStatus>& vips_out);

/// 主题化数据迁移对话框（扫码 / 天书双模式，支持 user / vip / sources，多笔连续接收）。
bool show_transfer_dialog(HWND owner, const std::string& kind,
                          std::function<void(const TransferImportResult&)> on_imported,
                          std::function<void(const std::string&)> on_copy = nullptr);

/// 主题化动态音源管理对话框。
bool show_sources_dialog(HWND owner, bool initial_edit, bool& changed_out,
                         std::function<void(const std::string&)> on_copy = nullptr,
                         std::function<void(const MuzikoClient::SourcesResult&)> on_saved = nullptr);

struct AddToPlaylistResult {
  bool accepted = false;
  bool create_new = false;  // true: 新建歌单并加入；false: 加入已有歌单
  std::string playlist_id;  // create_new == false 时有效
  std::string new_name;     // create_new == true 时有效
};

/// 主题化「加入歌单」对话框（顶部内联新建歌单输入 + 下方可滚动展示全部自建歌单，支持 50 个歌单）。
AddToPlaylistResult show_add_to_playlist_dialog(
    HWND owner, const TrackItem& track,
    const std::vector<PlaylistInfo>& playlists);

struct TrackInfoOptions {
  std::string playback_url;
  bool is_proxied = false;
  bool has_quality = false;
  AudioQuality quality = AudioQuality::High;
  std::function<void(const std::string&)> on_copy;
};

/// 主题化可滚动「曲目详情」对话框（逐行点击复制、底部复制全部、真实播放地址与代理原始地址异步解析）。
void show_track_info(HWND owner, const TrackItem& track,
                     const TrackInfoOptions& opts = {});

}  // namespace muziko::dialogs
