#pragma once

#include <d2d1_1.h>
#include <windows.h>
#include <wrl/client.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <list>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <unordered_map>
#include <vector>

namespace muziko {

inline constexpr UINT WM_APP_IMAGE_READY = WM_APP + 101;

/// 区分 CPU 解码缓存、本地磁盘缓存与 GPU 渲染代际位图的线程安全 LRU 封面缓存。
/// - CPU 缓存独立于 D2D 设备，设备丢失重建后无需重新下载，按需懒上传。
/// - 本地磁盘缓存按规范化 URL + 档位哈希落盘，命中免网络请求并支持轻量淘汰。
/// - 后台抓取与 WIC 解码只持有 shared_ptr 状态，关窗时取消通知并安全收束。
class ImageCache {
 public:
  static constexpr size_t kMaxBitmaps = 240;
  static constexpr int kMaxWorkers = 4;
  static constexpr size_t kMaxQueue = 64;
  static constexpr UINT kStdCoverMaxDim = 160;
  static constexpr UINT kHdCoverMaxDim = 768;
  static constexpr uint64_t kMaxDiskCacheBytes = 64ULL * 1024 * 1024;
  static constexpr size_t kMaxDiskCacheFiles = 600;

  ImageCache();
  ~ImageCache();

  /// 可选：设置本地磁盘缓存目录（默认自动定位到当前运行数据目录下的 muziko.cover/）。
  void set_cache_dir(const std::wstring& dir);
  void init(HWND notify_hwnd, ID2D1DeviceContext* dc, uint64_t device_gen);
  /// 当 D2D 设备重建（device_gen 变化）时释放旧代际 GPU 位图，保留 CPU 解码数据。
  void sync_device(ID2D1DeviceContext* dc, uint64_t device_gen);
  /// 关窗时取消所有待投递任务、释放 GPU 位图并等待活跃 worker 短暂收束。
  void shutdown();

  /// 查询或异步请求封面；命中 GPU 或 CPU 缓存立即返回，否则后台抓取。
  ID2D1Bitmap* get_or_request(const std::string& key, bool is_local_file, bool high_res = false);

  /// 主线程收到 WM_APP_IMAGE_READY 后调用，将已解码像素落入 CPU 缓存并上传到当前 GPU 代际。
  void flush_pending();

 private:
  struct DecodedImage {
    std::string key;
    UINT width = 0;
    UINT height = 0;
    std::vector<uint8_t> bgra;
  };

  struct SharedState {
    std::atomic<bool> alive{true};
    std::atomic<HWND> hwnd{nullptr};
    std::atomic<int> active_workers{0};
    std::atomic<bool> prune_running{false};
    std::atomic<uint32_t> disk_writes_since_prune{0};
    std::atomic<int64_t> last_prune_ms{0};
    void* http_session = nullptr;
    std::wstring cache_dir;
    std::mutex mu;
    std::condition_variable cv;
    std::deque<std::pair<std::string, bool>> queue;
    std::set<std::string> inflight;
    std::unordered_map<std::string, int64_t> failed_at;
    std::vector<DecodedImage> pending_upload;
    ~SharedState();
  };

  void spawn_worker();
  ID2D1Bitmap* upload_to_gpu(const DecodedImage& img);
  void put_cpu_lru(DecodedImage img);

  std::shared_ptr<SharedState> state_;
  ID2D1DeviceContext* dc_ = nullptr;
  uint64_t gpu_gen_ = 0;

  // CPU 侧 LRU（独立于 D2D 设备生命周期）
  std::list<std::string> cpu_lru_;
  std::unordered_map<std::string,
                     std::pair<DecodedImage, std::list<std::string>::iterator>>
      cpu_cache_;

  // GPU 侧位图缓存（严格绑定 gpu_gen_，设备重建时清空）
  std::unordered_map<std::string, Microsoft::WRL::ComPtr<ID2D1Bitmap>> gpu_cache_;
};

}  // namespace muziko
