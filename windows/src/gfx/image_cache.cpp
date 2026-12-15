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

using Microsoft::WRL::ComPtr;

constexpr int64_t kFailCooldownMs = 60000;
constexpr int64_t kDiskPruneIntervalMs = 5LL * 60 * 1000;
constexpr uint32_t kDiskPruneWriteBatch = 32;
constexpr size_t kMaxCoverBytes = 4 * 1024 * 1024;
constexpr uint64_t kTicksPerSec = 10000000ULL;

struct FileHandle {
  HANDLE h = INVALID_HANDLE_VALUE;
  ~FileHandle() { if (h != INVALID_HANDLE_VALUE) CloseHandle(h); }
  explicit operator bool() const { return h != INVALID_HANDLE_VALUE; }
};

struct WinHttpHandle {
  HINTERNET h = nullptr;
  ~WinHttpHandle() { if (h) WinHttpCloseHandle(h); }
  explicit operator bool() const { return h != nullptr; }
};

int64_t now_ms() { return static_cast<int64_t>(GetTickCount64()); }

uint64_t ft_to_u64(const FILETIME& ft) {
  return (static_cast<uint64_t>(ft.dwHighDateTime) << 32) | ft.dwLowDateTime;
}

uint64_t now_ft_u64() {
  FILETIME ft{};
  GetSystemTimeAsFileTime(&ft);
  return ft_to_u64(ft);
}

char ascii_lower(char c) {
  return (c >= 'A' && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c;
}

bool starts_with_ci(const std::string& s, const char* prefix) {
  for (size_t i = 0; prefix[i]; ++i) {
    if (i >= s.size() || ascii_lower(s[i]) != ascii_lower(prefix[i])) return false;
  }
  return true;
}

std::string normalize_cache_url(const std::string& raw) {
  size_t b = 0, e = raw.size();
  auto ws = [](char c) { return c == ' ' || c == '\t' || c == '\r' || c == '\n'; };
  while (b < e && ws(raw[b])) ++b;
  while (e > b && ws(raw[e - 1])) --e;
  std::string url = raw.substr(b, e - b);
  if (size_t hash = url.find('#'); hash != std::string::npos) url.resize(hash);
  if (starts_with_ci(url, "http://") || starts_with_ci(url, "https://")) {
    if (size_t sep = url.find("://"); sep != std::string::npos) {
      for (size_t i = 0; i < sep; ++i) url[i] = ascii_lower(url[i]);
      size_t host_end = url.find_first_of("/?", sep + 3);
      if (host_end == std::string::npos) host_end = url.size();
      for (size_t i = sep + 3; i < host_end; ++i) url[i] = ascii_lower(url[i]);
    }
  }
  return url;
}

std::wstring build_disk_cache_filename(const std::string& url, bool hd) {
  std::string key = (hd ? "hd|" : "std|") + normalize_cache_url(url);
  uint64_t h = 0xcbf29ce484222325ULL;
  for (unsigned char b : key) h = (h ^ b) * 0x100000001b3ULL;
  static constexpr wchar_t kHex[] = L"0123456789abcdef";
  std::wstring name(16, L'0');
  for (int i = 15; i >= 0; --i, h >>= 4) name[static_cast<size_t>(i)] = kHex[h & 0xFULL];
  return name + L".img";
}

std::wstring resolve_default_cache_dir() {
  std::wstring data_dir = ConfigStore::app_data_dir();
  std::filesystem::path base;
  if (!data_dir.empty()) {
    base = data_dir;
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
  return (back == L'\\' || back == L'/') ? (dir + file) : (dir + L"\\" + file);
}

bool ends_with_w(const std::wstring& s, const wchar_t* suffix) {
  size_t n = wcslen(suffix);
  return s.size() >= n && s.compare(s.size() - n, n, suffix) == 0;
}

bool read_disk_cache_file(const std::wstring& path, std::vector<uint8_t>& out) {
  bool should_touch = false;
  {
    FileHandle f{CreateFileW(path.c_str(), GENERIC_READ,
                             FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                             OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_SEQUENTIAL_SCAN, nullptr)};
    if (!f) return false;
    LARGE_INTEGER sz{};
    if (!GetFileSizeEx(f.h, &sz) || sz.QuadPart <= 0 ||
        static_cast<uint64_t>(sz.QuadPart) > kMaxCoverBytes) {
      return false;
    }
    out.resize(static_cast<size_t>(sz.QuadPart));
    for (size_t off = 0; off < out.size();) {
      DWORD chunk = static_cast<DWORD>(std::min<size_t>(out.size() - off, 64 * 1024));
      DWORD rd = 0;
      if (!ReadFile(f.h, out.data() + off, chunk, &rd, nullptr) || rd == 0) {
        out.clear();
        return false;
      }
      off += rd;
    }
    FILETIME mtime{};
    if (GetFileTime(f.h, nullptr, nullptr, &mtime)) {
      uint64_t now = now_ft_u64(), wt = ft_to_u64(mtime);
      should_touch = (now > wt && (now - wt) > 3600ULL * kTicksPerSec);
    }
  }
  if (should_touch) {
    FileHandle fw{CreateFileW(path.c_str(), FILE_WRITE_ATTRIBUTES,
                              FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                              OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr)};
    if (fw) {
      FILETIME now{};
      GetSystemTimeAsFileTime(&now);
      SetFileTime(fw.h, nullptr, &now, &now);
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
  std::filesystem::create_directories(cache_dir, ec);
  static std::atomic<uint64_t> tmp_seq{0};
  std::wstring tmp_path =
      join_path(cache_dir, filename + L"." + std::to_wstring(GetCurrentThreadId()) + L"." +
                               std::to_wstring(tmp_seq.fetch_add(1, std::memory_order_relaxed)) +
                               L".tmp");
  bool ok = true;
  {
    FileHandle f{CreateFileW(tmp_path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                             FILE_ATTRIBUTE_NORMAL, nullptr)};
    if (!f) return false;
    for (size_t off = 0; off < data.size();) {
      DWORD chunk = static_cast<DWORD>(std::min<size_t>(data.size() - off, 64 * 1024));
      DWORD wr = 0;
      if (!WriteFile(f.h, data.data() + off, chunk, &wr, nullptr) || wr != chunk) {
        ok = false;
        break;
      }
      off += wr;
    }
  }
  if (!ok || !MoveFileExW(tmp_path.c_str(), join_path(cache_dir, filename).c_str(),
                          MOVEFILE_REPLACE_EXISTING)) {
    DeleteFileW(tmp_path.c_str());
    return false;
  }
  return true;
}

void prune_disk_cache_dir(const std::wstring& cache_dir, const std::atomic<bool>& alive) {
  if (cache_dir.empty() || !alive.load()) return;
  WIN32_FIND_DATAW fd{};
  HANDLE hf = FindFirstFileW(join_path(cache_dir, L"*").c_str(), &fd);
  if (hf == INVALID_HANDLE_VALUE) return;

  struct Entry {
    std::wstring path;
    uint64_t size = 0;
    uint64_t ts = 0;
  };
  std::vector<Entry> entries;
  uint64_t total_bytes = 0, now = now_ft_u64();
  constexpr uint64_t kStaleTmpTicks = 5ULL * 60 * kTicksPerSec;

  do {
    if (!alive.load()) break;
    if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) continue;
    std::wstring name(fd.cFileName);
    if (name == L"." || name == L"..") continue;
    uint64_t wt = ft_to_u64(fd.ftLastWriteTime);
    if (ends_with_w(name, L".tmp")) {
      if (now > wt && (now - wt) > kStaleTmpTicks) DeleteFileW(join_path(cache_dir, name).c_str());
      continue;
    }
    if (!ends_with_w(name, L".img")) continue;
    uint64_t sz = (static_cast<uint64_t>(fd.nFileSizeHigh) << 32) | fd.nFileSizeLow;
    total_bytes += sz;
    entries.push_back({join_path(cache_dir, name), sz, std::max(wt, ft_to_u64(fd.ftLastAccessTime))});
  } while (FindNextFileW(hf, &fd));
  FindClose(hf);

  if (!alive.load() || (total_bytes <= ImageCache::kMaxDiskCacheBytes &&
                        entries.size() <= ImageCache::kMaxDiskCacheFiles)) {
    return;
  }
  std::sort(entries.begin(), entries.end(),
            [](const Entry& a, const Entry& b) { return a.ts < b.ts; });
  size_t remaining = entries.size();
  for (const auto& e : entries) {
    if (!alive.load() || (total_bytes <= ImageCache::kMaxDiskCacheBytes &&
                          remaining <= ImageCache::kMaxDiskCacheFiles)) {
      break;
    }
    if (DeleteFileW(e.path.c_str())) {
      total_bytes = total_bytes >= e.size ? total_bytes - e.size : 0;
      if (remaining > 0) --remaining;
    }
  }
}

bool http_get_bytes(HINTERNET session, const std::string& url_utf8, const std::atomic<bool>& alive,
                    std::vector<uint8_t>& out) {
  if (!alive.load() || !session) return false;
  std::wstring url_w = utf8_to_wide(url_utf8);
  wchar_t host[256] = {}, path[2048] = {}, extra[2048] = {};
  URL_COMPONENTS uc{};
  uc.dwStructSize = sizeof(uc);
  uc.lpszHostName = host;
  uc.dwHostNameLength = ARRAYSIZE(host);
  uc.lpszUrlPath = path;
  uc.dwUrlPathLength = ARRAYSIZE(path);
  uc.lpszExtraInfo = extra;
  uc.dwExtraInfoLength = ARRAYSIZE(extra);
  if (!WinHttpCrackUrl(url_w.c_str(), 0, 0, &uc)) return false;
  if (auto* hash = wcschr(extra, L'#')) *hash = L'\0';

  WinHttpHandle conn{WinHttpConnect(session, host, uc.nPort, 0)};
  if (!conn) return false;
  DWORD flags = (uc.nScheme == INTERNET_SCHEME_HTTPS) ? WINHTTP_FLAG_SECURE : 0;
  std::wstring full_path = std::wstring(path) + extra;
  WinHttpHandle req{WinHttpOpenRequest(conn.h, L"GET", full_path.c_str(), nullptr,
                                       WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, flags)};
  if (!req) return false;

  DWORD redir = WINHTTP_OPTION_REDIRECT_POLICY_ALWAYS;
  WinHttpSetOption(req.h, WINHTTP_OPTION_REDIRECT_POLICY, &redir, sizeof(redir));
  if (!alive.load() ||
      !WinHttpSendRequest(req.h, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0) ||
      !alive.load() || !WinHttpReceiveResponse(req.h, nullptr)) {
    return false;
  }
  DWORD status = 0, sz = sizeof(status);
  WinHttpQueryHeaders(req.h, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                      WINHTTP_HEADER_NAME_BY_INDEX, &status, &sz, WINHTTP_NO_HEADER_INDEX);
  if (status < 200 || status >= 300) return false;

  out.clear();
  for (DWORD avail = 0; alive.load() && WinHttpQueryDataAvailable(req.h, &avail) && avail > 0;) {
    if (out.size() + avail > kMaxCoverBytes) return false;
    size_t old_sz = out.size();
    out.resize(old_sz + avail);
    DWORD rd = 0;
    if (!WinHttpReadData(req.h, out.data() + old_sz, avail, &rd)) return false;
    out.resize(old_sz + rd);
  }
  return alive.load() && !out.empty();
}

bool decode_bytes_wic_threadlocal(const std::vector<uint8_t>& raw, UINT max_dim, UINT& width_out,
                                  UINT& height_out, std::vector<uint8_t>& bgra_out) {
  if (raw.empty()) return false;
  ComPtr<IWICImagingFactory> wic;
  ComPtr<IStream> stream;
  ComPtr<IWICBitmapDecoder> decoder;
  ComPtr<IWICBitmapFrameDecode> frame;
  UINT w = 0, h = 0;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(wic.GetAddressOf())))) {
    return false;
  }
  stream.Attach(SHCreateMemStream(raw.data(), static_cast<UINT>(raw.size())));
  if (!stream ||
      FAILED(wic->CreateDecoderFromStream(stream.Get(), nullptr, WICDecodeMetadataCacheOnDemand,
                                          decoder.GetAddressOf())) ||
      FAILED(decoder->GetFrame(0, frame.GetAddressOf())) ||
      FAILED(frame->GetSize(&w, &h)) || w == 0 || h == 0 || w > 16384 || h > 16384) {
    return false;
  }

  ComPtr<IWICBitmapSource> src = frame;
  if (w > max_dim || h > max_dim) {
    UINT nw = w >= h ? max_dim : std::max<UINT>(1, static_cast<UINT>(static_cast<uint64_t>(w) * max_dim / h));
    UINT nh = h > w ? max_dim : std::max<UINT>(1, static_cast<UINT>(static_cast<uint64_t>(h) * max_dim / w));
    ComPtr<IWICBitmapScaler> scaler;
    if (FAILED(wic->CreateBitmapScaler(scaler.GetAddressOf())) ||
        FAILED(scaler->Initialize(frame.Get(), nw, nh, WICBitmapInterpolationModeFant))) {
      return false;
    }
    src = scaler;
    w = nw;
    h = nh;
  }

  ComPtr<IWICFormatConverter> conv;
  if (FAILED(wic->CreateFormatConverter(conv.GetAddressOf())) ||
      FAILED(conv->Initialize(src.Get(), GUID_WICPixelFormat32bppPBGRA, WICBitmapDitherTypeNone,
                              nullptr, 0.0, WICBitmapPaletteTypeCustom))) {
    return false;
  }
  width_out = w;
  height_out = h;
  bgra_out.resize(static_cast<size_t>(w) * h * 4);
  return SUCCEEDED(
      conv->CopyPixels(nullptr, w * 4, static_cast<UINT>(bgra_out.size()), bgra_out.data()));
}

}  // namespace

ImageCache::ImageCache() : state_(std::make_shared<SharedState>()) {}
ImageCache::~ImageCache() { shutdown(); }

void ImageCache::set_cache_dir(const std::wstring& dir) {
  if (!dir.empty()) {
    std::error_code ec;
    std::filesystem::create_directories(dir, ec);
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
      std::filesystem::create_directories(state_->cache_dir, ec);
    }
    cache_dir = state_->cache_dir;
  }
  sync_device(dc, device_gen);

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
                        [this] { return state_->active_workers.load() == 0; });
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
  ComPtr<ID2D1Bitmap1> bmp;
  if (FAILED(dc_->CreateBitmap(D2D1::SizeU(img.width, img.height), img.bgra.data(), img.width * 4,
                               &props, bmp.GetAddressOf()))) {
    return nullptr;
  }
  ID2D1Bitmap* raw = bmp.Get();
  gpu_cache_[img.key] = std::move(bmp);
  return raw;
}

void ImageCache::put_cpu_lru(DecodedImage img) {
  std::string key = img.key;
  if (auto it = cpu_cache_.find(key); it != cpu_cache_.end()) {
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

  if (auto git = gpu_cache_.find(cache_key); git != gpu_cache_.end()) {
    if (auto cit = cpu_cache_.find(cache_key); cit != cpu_cache_.end()) {
      cpu_lru_.splice(cpu_lru_.begin(), cpu_lru_, cit->second.second);
    }
    return git->second.Get();
  }
  if (auto cit = cpu_cache_.find(cache_key); cit != cpu_cache_.end()) {
    cpu_lru_.splice(cpu_lru_.begin(), cpu_lru_, cit->second.second);
    return upload_to_gpu(cit->second.first);
  }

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
        st->cv.wait(lock, [&] { return !st->alive.load() || !st->queue.empty(); });
        if (!st->alive.load()) break;
        task = std::move(st->queue.back());
        st->queue.pop_back();
      }
      const auto& [key, is_local] = task;
      bool hd = key.rfind("hd:", 0) == 0;
      std::string fetch_key = hd ? key.substr(3) : key;
      UINT max_dim = hd ? kHdCoverMaxDim : kStdCoverMaxDim;
      bool is_http = fetch_key.rfind("http://", 0) == 0 || fetch_key.rfind("https://", 0) == 0;

      std::vector<uint8_t> raw;
      DecodedImage decoded;
      bool decoded_ok = false, from_network = false;
      std::wstring cache_dir, cache_file;
      std::string err;

      if (is_local_cover_uri(fetch_key) || (!is_http && is_local)) {
        MuzikoClient client;
        if (client.fetch_local_pic_bytes(fetch_key, raw, err) && st->alive.load()) {
          decoded_ok = decode_bytes_wic_threadlocal(raw, max_dim, decoded.width, decoded.height,
                                                    decoded.bgra);
        }
      } else if (is_http) {
        HINTERNET sess = nullptr;
        {
          std::lock_guard<std::mutex> lk(st->mu);
          sess = static_cast<HINTERNET>(st->http_session);
          cache_dir = st->cache_dir;
        }
        if (!cache_dir.empty()) {
          cache_file = build_disk_cache_filename(fetch_key, hd);
          std::wstring full_path = join_path(cache_dir, cache_file);
          if (read_disk_cache_file(full_path, raw) && st->alive.load()) {
            decoded_ok = decode_bytes_wic_threadlocal(raw, max_dim, decoded.width, decoded.height,
                                                      decoded.bgra);
            if (!decoded_ok) {
              DeleteFileW(full_path.c_str());
              raw.clear();
            }
          }
        }
        if (!decoded_ok && st->alive.load() && http_get_bytes(sess, fetch_key, st->alive, raw)) {
          decoded_ok = decode_bytes_wic_threadlocal(raw, max_dim, decoded.width, decoded.height,
                                                    decoded.bgra);
          from_network = decoded_ok;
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
            if (HWND hwnd = st->hwnd.load()) PostMessageW(hwnd, WM_APP_IMAGE_READY, 0, 0);
          }
        }
        if (from_network && st->alive.load() && !cache_dir.empty() && !cache_file.empty() &&
            write_disk_cache_atomic(cache_dir, cache_file, raw)) {
          uint32_t writes = st->disk_writes_since_prune.fetch_add(1) + 1;
          int64_t elapsed = now_ms() - st->last_prune_ms.load();
          if (((writes >= kDiskPruneWriteBatch && elapsed >= kDiskPruneIntervalMs) ||
               writes >= kDiskPruneWriteBatch * 2) &&
              !st->prune_running.exchange(true)) {
            prune_disk_cache_dir(cache_dir, st->alive);
            st->last_prune_ms.store(now_ms());
            st->disk_writes_since_prune.store(0);
            st->prune_running.store(false);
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
              it = (ts - it->second >= kFailCooldownMs) ? st->failed_at.erase(it) : std::next(it);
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
    if (auto it = cpu_cache_.find(key); it != cpu_cache_.end()) upload_to_gpu(it->second.first);
  }
}

}  // namespace muziko
