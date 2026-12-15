#include "gfx/image_cache.hpp"
#include "core/muziko_bridge.hpp"
#include "core/muziko_client.hpp"
#include "store/config_store.hpp"

#include <shlobj.h>
#include <shlwapi.h>
#include <wincodec.h>
#include <winhttp.h>

#include <algorithm>
#include <chrono>
#include <filesystem>
#include <thread>

namespace muziko {

namespace {

constexpr int64_t kFailCooldownMs = 60000;
constexpr int64_t kDiskPruneIntervalMs = 5LL * 60 * 1000;
constexpr uint32_t kDiskPruneWriteBatch = 32;
constexpr size_t kMaxCoverBytes = 4 * 1024 * 1024;
constexpr uint64_t kFileTimeTicksPerSec = 10000000ULL;

int64_t now_ms() {
  return static_cast<int64_t>(GetTickCount64());
}

uint64_t filetime_to_u64(const FILETIME& ft) {
  return (static_cast<uint64_t>(ft.dwHighDateTime) << 32) | static_cast<uint64_t>(ft.dwLowDateTime);
}

uint64_t current_filetime_u64() {
  FILETIME ft{};
  GetSystemTimeAsFileTime(&ft);
  return filetime_to_u64(ft);
}

char ascii_lower(char c) {
  return (c >= 'A' && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c;
}

bool starts_with_ci(const std::string& s, const char* prefix) {
  size_t i = 0;
  for (; prefix[i] != '\0'; ++i) {
    if (i >= s.size() || ascii_lower(s[i]) != ascii_lower(prefix[i])) return false;
  }
  return true;
}

std::string normalize_cache_url(const std::string& raw_url) {
  size_t begin = 0;
  size_t end = raw_url.size();
  while (begin < end && (raw_url[begin] == ' ' || raw_url[begin] == '\t' ||
                         raw_url[begin] == '\r' || raw_url[begin] == '\n')) {
    ++begin;
  }
  while (end > begin && (raw_url[end - 1] == ' ' || raw_url[end - 1] == '\t' ||
                         raw_url[end - 1] == '\r' || raw_url[end - 1] == '\n')) {
    --end;
  }
  std::string url = raw_url.substr(begin, end - begin);
  if (size_t hash = url.find('#'); hash != std::string::npos) {
    url.resize(hash);
  }
  if (starts_with_ci(url, "http://") || starts_with_ci(url, "https://")) {
    size_t scheme_end = url.find("://");
    if (scheme_end != std::string::npos) {
      for (size_t i = 0; i < scheme_end; ++i) {
        url[i] = ascii_lower(url[i]);
      }
      size_t host_start = scheme_end + 3;
      size_t host_end = url.find_first_of("/?", host_start);
      if (host_end == std::string::npos) host_end = url.size();
      for (size_t i = host_start; i < host_end; ++i) {
        url[i] = ascii_lower(url[i]);
      }
    }
  }
  return url;
}

uint64_t fnv1a_64(const std::string& data) {
  uint64_t h = 0xcbf29ce484222325ULL;
  for (unsigned char b : data) {
    h ^= static_cast<uint64_t>(b);
    h *= 0x100000001b3ULL;
  }
  return h;
}

std::wstring build_disk_cache_filename(const std::string& url, bool hd) {
  std::string key = (hd ? "hd|" : "std|") + normalize_cache_url(url);
  uint64_t hash = fnv1a_64(key);
  static constexpr wchar_t kHex[] = L"0123456789abcdef";
  std::wstring name(16, L'0');
  for (int i = 15; i >= 0; --i) {
    name[static_cast<size_t>(i)] = kHex[hash & 0xFULL];
    hash >>= 4;
  }
  name += L".img";
  return name;
}

std::wstring resolve_default_cache_dir() {
  std::wstring data_dir = ConfigStore::app_data_dir();
  std::filesystem::path base;
  if (!data_dir.empty()) {
    base = std::filesystem::path(data_dir);
  } else {
    PWSTR raw = nullptr;
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr, &raw)) && raw) {
      base = std::filesystem::path(raw) / L"Muziko";
      CoTaskMemFree(raw);
    } else {
      base = std::filesystem::path(L".") / L"Muziko";
    }
  }
  std::filesystem::path dir = base / L"cache" / L"covers";
  std::error_code ec;
  std::filesystem::create_directories(dir, ec);
  return dir.wstring();
}

std::wstring join_path(const std::wstring& dir, const std::wstring& file) {
  if (dir.empty()) return file;
  wchar_t back = dir.back();
  if (back == L'\\' || back == L'/') return dir + file;
  return dir + L"\\" + file;
}

bool ends_with_w(const std::wstring& s, const wchar_t* suffix) {
  size_t slen = wcslen(suffix);
  return s.size() >= slen && s.compare(s.size() - slen, slen, suffix) == 0;
}

bool read_disk_cache_file(const std::wstring& path, std::vector<uint8_t>& out) {
  HANDLE h = CreateFileW(path.c_str(), GENERIC_READ,
                         FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                         OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_SEQUENTIAL_SCAN, nullptr);
  if (h == INVALID_HANDLE_VALUE) return false;

  LARGE_INTEGER sz{};
  bool ok = false;
  if (GetFileSizeEx(h, &sz) && sz.QuadPart > 0 &&
      static_cast<uint64_t>(sz.QuadPart) <= kMaxCoverBytes) {
    out.resize(static_cast<size_t>(sz.QuadPart));
    size_t offset = 0;
    ok = true;
    while (offset < out.size()) {
      DWORD chunk = static_cast<DWORD>(std::min<size_t>(out.size() - offset, 64 * 1024));
      DWORD read_bytes = 0;
      if (!ReadFile(h, out.data() + offset, chunk, &read_bytes, nullptr) || read_bytes == 0) {
        ok = false;
        break;
      }
      offset += read_bytes;
    }
  }
  FILETIME mtime{};
  bool should_touch = false;
  if (ok && GetFileTime(h, nullptr, nullptr, &mtime)) {
    uint64_t now_ft = current_filetime_u64();
    uint64_t write_ft = filetime_to_u64(mtime);
    if (now_ft > write_ft && (now_ft - write_ft) > 3600ULL * kFileTimeTicksPerSec) {
      should_touch = true;
    }
  }
  CloseHandle(h);
  if (!ok) {
    out.clear();
    return false;
  }
  if (should_touch) {
    HANDLE hw = CreateFileW(path.c_str(), FILE_WRITE_ATTRIBUTES,
                            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                            OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (hw != INVALID_HANDLE_VALUE) {
      FILETIME now_ft{};
      GetSystemTimeAsFileTime(&now_ft);
      SetFileTime(hw, nullptr, &now_ft, &now_ft);
      CloseHandle(hw);
    }
  }
  return true;
}

bool write_disk_cache_atomic(const std::wstring& cache_dir, const std::wstring& filename,
                             const std::vector<uint8_t>& data) {
  if (cache_dir.empty() || filename.empty() || data.empty() || data.size() > kMaxCoverBytes) {
    return false;
  }
  std::error_code ec;
  std::filesystem::create_directories(std::filesystem::path(cache_dir), ec);

  static std::atomic<uint64_t> tmp_seq{0};
  uint64_t seq = tmp_seq.fetch_add(1, std::memory_order_relaxed);
  std::wstring tmp_name = filename + L"." + std::to_wstring(GetCurrentThreadId()) + L"." +
                          std::to_wstring(seq) + L".tmp";
  std::wstring tmp_path = join_path(cache_dir, tmp_name);
  std::wstring final_path = join_path(cache_dir, filename);

  HANDLE h = CreateFileW(tmp_path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                         FILE_ATTRIBUTE_NORMAL, nullptr);
  if (h == INVALID_HANDLE_VALUE) return false;

  size_t offset = 0;
  bool ok = true;
  while (offset < data.size()) {
    DWORD chunk = static_cast<DWORD>(std::min<size_t>(data.size() - offset, 64 * 1024));
    DWORD written = 0;
    if (!WriteFile(h, data.data() + offset, chunk, &written, nullptr) || written != chunk) {
      ok = false;
      break;
    }
    offset += written;
  }
  CloseHandle(h);
  if (!ok) {
    DeleteFileW(tmp_path.c_str());
    return false;
  }
  if (!MoveFileExW(tmp_path.c_str(), final_path.c_str(), MOVEFILE_REPLACE_EXISTING)) {
    DeleteFileW(tmp_path.c_str());
    return false;
  }
  return true;
}

void prune_disk_cache_dir(const std::wstring& cache_dir, const std::atomic<bool>& alive) {
  if (cache_dir.empty() || !alive.load()) return;

  struct Entry {
    std::wstring path;
    uint64_t size = 0;
    uint64_t ts = 0;
  };

  std::wstring pattern = join_path(cache_dir, L"*");
  WIN32_FIND_DATAW fd{};
  HANDLE hf = FindFirstFileW(pattern.c_str(), &fd);
  if (hf == INVALID_HANDLE_VALUE) return;

  std::vector<Entry> entries;
  uint64_t total_bytes = 0;
  uint64_t now_ft = current_filetime_u64();
  constexpr uint64_t kStaleTmpAgeTicks = 5ULL * 60 * kFileTimeTicksPerSec;

  do {
    if (!alive.load()) break;
    if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) continue;
    std::wstring name(fd.cFileName);
    if (name == L"." || name == L"..") continue;

    uint64_t write_ts = filetime_to_u64(fd.ftLastWriteTime);
    uint64_t access_ts = filetime_to_u64(fd.ftLastAccessTime);
    uint64_t ts = std::max(write_ts, access_ts);

    if (ends_with_w(name, L".tmp")) {
      if (now_ft > write_ts && (now_ft - write_ts) > kStaleTmpAgeTicks) {
        DeleteFileW(join_path(cache_dir, name).c_str());
      }
      continue;
    }
    if (!ends_with_w(name, L".img")) continue;

    uint64_t sz = (static_cast<uint64_t>(fd.nFileSizeHigh) << 32) |
                  static_cast<uint64_t>(fd.nFileSizeLow);
    total_bytes += sz;
    entries.push_back(Entry{join_path(cache_dir, name), sz, ts});
  } while (FindNextFileW(hf, &fd));
  FindClose(hf);

  if (!alive.load()) return;
  if (total_bytes <= ImageCache::kMaxDiskCacheBytes &&
      entries.size() <= ImageCache::kMaxDiskCacheFiles) {
    return;
  }

  std::sort(entries.begin(), entries.end(),
            [](const Entry& a, const Entry& b) { return a.ts < b.ts; });

  size_t remaining = entries.size();
  for (const auto& e : entries) {
    if (!alive.load()) break;
    if (total_bytes <= ImageCache::kMaxDiskCacheBytes &&
        remaining <= ImageCache::kMaxDiskCacheFiles) {
      break;
    }
    if (DeleteFileW(e.path.c_str())) {
      total_bytes = (total_bytes >= e.size) ? (total_bytes - e.size) : 0;
      if (remaining > 0) --remaining;
    }
  }
}

bool http_get_bytes(HINTERNET session, const std::string& url_utf8, const std::atomic<bool>& alive,
                    std::vector<uint8_t>& out) {
  if (!alive.load() || !session) return false;
  std::wstring url_w = utf8_to_wide(url_utf8);
  URL_COMPONENTS uc{};
  uc.dwStructSize = sizeof(uc);
  wchar_t host[256] = {};
  wchar_t path[2048] = {};
  wchar_t extra[2048] = {};
  uc.lpszHostName = host;
  uc.dwHostNameLength = ARRAYSIZE(host);
  uc.lpszUrlPath = path;
  uc.dwUrlPathLength = ARRAYSIZE(path);
  uc.lpszExtraInfo = extra;
  uc.dwExtraInfoLength = ARRAYSIZE(extra);
  if (!WinHttpCrackUrl(url_w.c_str(), 0, 0, &uc)) return false;
  if (auto* hash = wcschr(extra, L'#')) *hash = L'\0';

  HINTERNET conn = WinHttpConnect(session, host, uc.nPort, 0);
  if (!conn) return false;
  DWORD flags = (uc.nScheme == INTERNET_SCHEME_HTTPS) ? WINHTTP_FLAG_SECURE : 0;
  std::wstring full_path = std::wstring(path) + extra;
  HINTERNET req = WinHttpOpenRequest(conn, L"GET", full_path.c_str(), nullptr, WINHTTP_NO_REFERER,
                                     WINHTTP_DEFAULT_ACCEPT_TYPES, flags);
  if (!req) {
    WinHttpCloseHandle(conn);
    return false;
  }

  DWORD redirect_policy = WINHTTP_OPTION_REDIRECT_POLICY_ALWAYS;
  WinHttpSetOption(req, WINHTTP_OPTION_REDIRECT_POLICY, &redirect_policy, sizeof(redirect_policy));
  bool ok = alive.load() &&
            WinHttpSendRequest(req, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                               WINHTTP_NO_REQUEST_DATA, 0, 0, 0) &&
            alive.load() &&
            WinHttpReceiveResponse(req, nullptr);
  if (ok) {
    DWORD status = 0, sz = sizeof(status);
    WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                        WINHTTP_HEADER_NAME_BY_INDEX, &status, &sz, WINHTTP_NO_HEADER_INDEX);
    if (status >= 200 && status < 300) {
      out.clear();
      DWORD avail = 0;
      while (alive.load() && WinHttpQueryDataAvailable(req, &avail) && avail > 0) {
        if (out.size() + avail > 4 * 1024 * 1024) {
          ok = false;
          break;
        }
        size_t old_sz = out.size();
        out.resize(old_sz + avail);
        DWORD read = 0;
        if (!WinHttpReadData(req, out.data() + old_sz, avail, &read)) {
          ok = false;
          break;
        }
        out.resize(old_sz + read);
      }
      if (!alive.load()) ok = false;
    } else {
      ok = false;
    }
  }

  WinHttpCloseHandle(req);
  WinHttpCloseHandle(conn);
  return ok && !out.empty();
}

bool decode_bytes_wic_threadlocal(const std::vector<uint8_t>& raw,
                                  UINT max_dim, UINT& width_out, UINT& height_out,
                                  std::vector<uint8_t>& bgra_out) {
  if (raw.empty()) return false;
  Microsoft::WRL::ComPtr<IWICImagingFactory> wic;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(wic.GetAddressOf())))) {
    return false;
  }

  Microsoft::WRL::ComPtr<IStream> stream;
  stream.Attach(SHCreateMemStream(raw.data(), static_cast<UINT>(raw.size())));
  if (!stream) return false;

  Microsoft::WRL::ComPtr<IWICBitmapDecoder> decoder;
  if (FAILED(wic->CreateDecoderFromStream(stream.Get(), nullptr,
                                          WICDecodeMetadataCacheOnDemand,
                                          decoder.GetAddressOf()))) {
    return false;
  }
  Microsoft::WRL::ComPtr<IWICBitmapFrameDecode> frame;
  if (FAILED(decoder->GetFrame(0, frame.GetAddressOf()))) return false;

  UINT w = 0, h = 0;
  if (FAILED(frame->GetSize(&w, &h)) || w == 0 || h == 0 || w > 16384 || h > 16384) return false;

  Microsoft::WRL::ComPtr<IWICBitmapSource> src = frame;
  if (w > max_dim || h > max_dim) {
    UINT nw = w >= h ? max_dim : std::max<UINT>(1, static_cast<UINT>(static_cast<uint64_t>(w) * max_dim / h));
    UINT nh = h > w ? max_dim : std::max<UINT>(1, static_cast<UINT>(static_cast<uint64_t>(h) * max_dim / w));
    Microsoft::WRL::ComPtr<IWICBitmapScaler> scaler;
    if (FAILED(wic->CreateBitmapScaler(scaler.GetAddressOf())) ||
        FAILED(scaler->Initialize(frame.Get(), nw, nh, WICBitmapInterpolationModeFant))) {
      return false;
    }
    src = scaler;
    w = nw;
    h = nh;
  }

  Microsoft::WRL::ComPtr<IWICFormatConverter> conv;
  if (FAILED(wic->CreateFormatConverter(conv.GetAddressOf()))) return false;
  if (FAILED(conv->Initialize(src.Get(), GUID_WICPixelFormat32bppPBGRA,
                              WICBitmapDitherTypeNone, nullptr, 0.0,
                              WICBitmapPaletteTypeCustom))) {
    return false;
  }

  width_out = w;
  height_out = h;
  bgra_out.resize(static_cast<size_t>(w) * h * 4);
  return SUCCEEDED(conv->CopyPixels(nullptr, w * 4,
                                    static_cast<UINT>(bgra_out.size()), bgra_out.data()));
}

}  // namespace

ImageCache::ImageCache() : state_(std::make_shared<SharedState>()) {}

ImageCache::~ImageCache() { shutdown(); }

void ImageCache::set_cache_dir(const std::wstring& dir) {
  if (!dir.empty()) {
    std::error_code ec;
    std::filesystem::create_directories(std::filesystem::path(dir), ec);
  }
  std::lock_guard<std::mutex> lock(state_->mu);
  state_->cache_dir = dir;
}

void ImageCache::init(HWND notify_hwnd, ID2D1DeviceContext* dc, uint64_t device_gen) {
  state_->alive.store(true);
  state_->hwnd.store(notify_hwnd);
  std::wstring cache_dir;
  {
    std::lock_guard<std::mutex> lock(state_->mu);
    if (!state_->http_session) {
      HINTERNET sess = WinHttpOpen(
          L"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
          WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
      if (sess) WinHttpSetTimeouts(sess, 3000, 3000, 3000, 5000);
      state_->http_session = sess;
    }
    if (state_->cache_dir.empty()) {
      state_->cache_dir = resolve_default_cache_dir();
    } else {
      std::error_code ec;
      std::filesystem::create_directories(std::filesystem::path(state_->cache_dir), ec);
    }
    cache_dir = state_->cache_dir;
  }
  sync_device(dc, device_gen);

  // 启动后轻量异步清理本地磁盘缓存超限文件
  if (!cache_dir.empty() && !state_->prune_running.exchange(true)) {
    auto st = state_;
    std::thread([st, cache_dir]() {
      struct PruneGuard {
        std::shared_ptr<SharedState> s;
        ~PruneGuard() {
          s->last_prune_ms.store(now_ms());
          s->disk_writes_since_prune.store(0);
          s->prune_running.store(false);
        }
      } guard{st};
      prune_disk_cache_dir(cache_dir, st->alive);
    }).detach();
  }
}

void ImageCache::sync_device(ID2D1DeviceContext* dc, uint64_t device_gen) {
  if (dc_ != dc || gpu_gen_ != device_gen) {
    gpu_cache_.clear();
    dc_ = dc;
    gpu_gen_ = device_gen;
  }
}

ImageCache::SharedState::~SharedState() {
  if (http_session) {
    WinHttpCloseHandle(static_cast<HINTERNET>(http_session));
    http_session = nullptr;
  }
}

void ImageCache::shutdown() {
  if (state_) {
    state_->alive.store(false);
    state_->hwnd.store(nullptr);
    std::unique_lock<std::mutex> lock(state_->mu);
    state_->queue.clear();
    state_->inflight.clear();
    state_->pending_upload.clear();
    state_->failed_at.clear();
    state_->cv.notify_all();
    state_->cv.wait_for(lock, std::chrono::milliseconds(800),
                        [this]() { return state_->active_workers.load() == 0; });
    if (state_->http_session && state_->active_workers.load() == 0) {
      WinHttpCloseHandle(static_cast<HINTERNET>(state_->http_session));
      state_->http_session = nullptr;
    }
  }
  gpu_cache_.clear();
  cpu_cache_.clear();
  cpu_lru_.clear();
  dc_ = nullptr;
  gpu_gen_ = 0;
}

ID2D1Bitmap* ImageCache::upload_to_gpu(const DecodedImage& img) {
  if (!dc_ || img.width == 0 || img.height == 0 || img.bgra.empty()) return nullptr;
  D2D1_BITMAP_PROPERTIES1 props = D2D1::BitmapProperties1(
      D2D1_BITMAP_OPTIONS_NONE,
      D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED));
  Microsoft::WRL::ComPtr<ID2D1Bitmap1> bmp;
  if (FAILED(dc_->CreateBitmap(D2D1::SizeU(img.width, img.height), img.bgra.data(),
                               img.width * 4, &props, bmp.GetAddressOf()))) {
    return nullptr;
  }
  ID2D1Bitmap* raw = bmp.Get();
  gpu_cache_[img.key] = bmp;
  return raw;
}

void ImageCache::put_cpu_lru(DecodedImage img) {
  std::string key = img.key;
  auto it = cpu_cache_.find(key);
  if (it != cpu_cache_.end()) {
    it->second.first = std::move(img);
    cpu_lru_.splice(cpu_lru_.begin(), cpu_lru_, it->second.second);
    return;
  }
  if (cpu_cache_.size() >= kMaxBitmaps && !cpu_lru_.empty()) {
    std::string evict = cpu_lru_.back();
    cpu_lru_.pop_back();
    cpu_cache_.erase(evict);
    gpu_cache_.erase(evict);
  }
  cpu_lru_.push_front(key);
  cpu_cache_[key] = {std::move(img), cpu_lru_.begin()};
}

ID2D1Bitmap* ImageCache::get_or_request(const std::string& key, bool is_local_file, bool high_res) {
  if (key.empty() || !dc_ || !state_->alive.load()) return nullptr;
  std::string cache_key = high_res ? ("hd:" + key) : key;

  // 1. 优先命中当前渲染代际的 GPU 位图
  if (auto git = gpu_cache_.find(cache_key); git != gpu_cache_.end()) {
    if (auto cit = cpu_cache_.find(cache_key); cit != cpu_cache_.end()) {
      cpu_lru_.splice(cpu_lru_.begin(), cpu_lru_, cit->second.second);
    }
    return git->second.Get();
  }

  // 2. 命中 CPU 解码缓存（如 D2D 设备重建后）：立即懒上传，无需重新下载
  if (auto cit = cpu_cache_.find(cache_key); cit != cpu_cache_.end()) {
    cpu_lru_.splice(cpu_lru_.begin(), cpu_lru_, cit->second.second);
    return upload_to_gpu(cit->second.first);
  }

  // 3. 后台抓取（至多 kMaxWorkers 并发工作线程，LIFO 优先当前屏并限制队列长度）
  bool spawn = false;
  {
    std::lock_guard<std::mutex> lock(state_->mu);
    if (!state_->alive.load() || state_->inflight.count(cache_key)) return nullptr;
    if (auto fit = state_->failed_at.find(cache_key); fit != state_->failed_at.end()) {
      if (now_ms() - fit->second < kFailCooldownMs) return nullptr;
      state_->failed_at.erase(fit);
    }
    while (state_->queue.size() >= kMaxQueue) {
      state_->inflight.erase(state_->queue.front().first);
      state_->queue.pop_front();
    }
    state_->inflight.insert(cache_key);
    state_->queue.emplace_back(cache_key, is_local_file);
    if (state_->active_workers.load() < kMaxWorkers) {
      state_->active_workers.fetch_add(1);
      spawn = true;
    }
  }
  if (spawn) spawn_worker();
  state_->cv.notify_one();
  return nullptr;
}

void ImageCache::spawn_worker() {
  auto st = state_;
  std::thread([st]() {
    struct WorkerGuard {
      std::shared_ptr<SharedState> s;
      ~WorkerGuard() {
        if (s->active_workers.fetch_sub(1) == 1) {
          std::lock_guard<std::mutex> lk(s->mu);
          s->cv.notify_all();
        }
      }
    } guard{st};

    HRESULT hr_com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    for (;;) {
      std::pair<std::string, bool> task;
      {
        std::unique_lock<std::mutex> lock(st->mu);
        st->cv.wait(lock, [&]() { return !st->alive.load() || !st->queue.empty(); });
        if (!st->alive.load()) break;
        task = std::move(st->queue.back());
        st->queue.pop_back();
      }
      const auto& [key, is_local] = task;
      bool hd = key.rfind("hd:", 0) == 0;
      std::string fetch_key = hd ? key.substr(3) : key;
      UINT max_dim = hd ? kHdCoverMaxDim : kStdCoverMaxDim;

      std::vector<uint8_t> raw;
      DecodedImage decoded;
      bool decoded_ok = false;
      bool from_network = false;
      std::wstring cache_dir;
      std::wstring cache_file;
      std::string err;

      if (is_local_cover_uri(fetch_key)) {
        MuzikoClient client;
        if (client.fetch_local_pic_bytes(fetch_key, raw, err) && st->alive.load()) {
          decoded_ok = decode_bytes_wic_threadlocal(raw, max_dim, decoded.width, decoded.height,
                                                    decoded.bgra);
        }
      } else if (fetch_key.rfind("http://", 0) == 0 || fetch_key.rfind("https://", 0) == 0) {
        HINTERNET sess = nullptr;
        {
          std::lock_guard<std::mutex> lk(st->mu);
          sess = static_cast<HINTERNET>(st->http_session);
          cache_dir = st->cache_dir;
        }
        if (!cache_dir.empty()) {
          cache_file = build_disk_cache_filename(fetch_key, hd);
          std::wstring full_cache_path = join_path(cache_dir, cache_file);
          if (read_disk_cache_file(full_cache_path, raw) && st->alive.load()) {
            decoded_ok = decode_bytes_wic_threadlocal(raw, max_dim, decoded.width, decoded.height,
                                                      decoded.bgra);
            if (!decoded_ok) {
              // 清理损坏的磁盘缓存文件，回退网络拉取
              DeleteFileW(full_cache_path.c_str());
              raw.clear();
            }
          }
        }
        if (!decoded_ok && st->alive.load() && http_get_bytes(sess, fetch_key, st->alive, raw)) {
          decoded_ok = decode_bytes_wic_threadlocal(raw, max_dim, decoded.width, decoded.height,
                                                    decoded.bgra);
          from_network = decoded_ok;
        }
      } else if (is_local) {
        MuzikoClient client;
        if (client.fetch_local_pic_bytes(fetch_key, raw, err) && st->alive.load()) {
          decoded_ok = decode_bytes_wic_threadlocal(raw, max_dim, decoded.width, decoded.height,
                                                    decoded.bgra);
        }
      }

      if (decoded_ok && st->alive.load()) {
        decoded.key = key;
        {
          std::lock_guard<std::mutex> lock(st->mu);
          st->inflight.erase(key);
          st->failed_at.erase(key);
          if (st->alive.load()) {
            st->pending_upload.push_back(std::move(decoded));
            HWND hwnd = st->hwnd.load();
            if (hwnd) PostMessageW(hwnd, WM_APP_IMAGE_READY, 0, 0);
          }
        }
        // 网络拉取成功后在后台原子写盘，并在满足阈值时轻量清理超限文件
        if (from_network && st->alive.load() && !cache_dir.empty() && !cache_file.empty()) {
          if (write_disk_cache_atomic(cache_dir, cache_file, raw)) {
            uint32_t writes = st->disk_writes_since_prune.fetch_add(1) + 1;
            int64_t elapsed = now_ms() - st->last_prune_ms.load();
            if ((writes >= kDiskPruneWriteBatch && elapsed >= kDiskPruneIntervalMs) ||
                writes >= kDiskPruneWriteBatch * 2) {
              if (!st->prune_running.exchange(true)) {
                prune_disk_cache_dir(cache_dir, st->alive);
                st->last_prune_ms.store(now_ms());
                st->disk_writes_since_prune.store(0);
                st->prune_running.store(false);
              }
            }
          }
        }
      } else {
        std::lock_guard<std::mutex> lock(st->mu);
        st->inflight.erase(key);
        if (st->alive.load()) {
          int64_t ts = now_ms();
          st->failed_at[key] = ts;
          if (st->failed_at.size() > 200) {
            for (auto it = st->failed_at.begin(); it != st->failed_at.end();) {
              if (ts - it->second >= kFailCooldownMs) it = st->failed_at.erase(it);
              else ++it;
            }
            if (st->failed_at.size() > 200) st->failed_at.clear();
          }
        }
      }
    }
    if (SUCCEEDED(hr_com)) CoUninitialize();
  }).detach();
}

void ImageCache::flush_pending() {
  if (!state_->alive.load()) return;
  std::vector<DecodedImage> batch;
  {
    std::lock_guard<std::mutex> lock(state_->mu);
    batch.swap(state_->pending_upload);
  }
  for (auto& img : batch) {
    std::string key = img.key;
    put_cpu_lru(std::move(img));
    if (auto it = cpu_cache_.find(key); it != cpu_cache_.end()) {
      upload_to_gpu(it->second.first);
    }
  }
}

}  // namespace muziko
