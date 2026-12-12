#include "gfx/image_cache.hpp"
#include "core/muziko_bridge.hpp"
#include "core/muziko_client.hpp"

#include <shlwapi.h>
#include <wincodec.h>
#include <winhttp.h>

#include <chrono>
#include <thread>

namespace muziko {

namespace {

constexpr int64_t kFailCooldownMs = 60000;

int64_t now_ms() {
  return static_cast<int64_t>(GetTickCount64());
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

void ImageCache::init(HWND notify_hwnd, ID2D1DeviceContext* dc, uint64_t device_gen) {
  state_->alive.store(true);
  state_->hwnd.store(notify_hwnd);
  {
    std::lock_guard<std::mutex> lock(state_->mu);
    if (!state_->http_session) {
      HINTERNET sess = WinHttpOpen(
          L"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
          WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
      if (sess) WinHttpSetTimeouts(sess, 3000, 3000, 3000, 5000);
      state_->http_session = sess;
    }
  }
  sync_device(dc, device_gen);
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

      std::vector<uint8_t> raw;
      bool ok = false;
      std::string err;
      if (is_local_cover_uri(fetch_key)) {
        MuzikoClient client;
        ok = client.fetch_local_pic_bytes(fetch_key, raw, err);
      } else if (fetch_key.rfind("http://", 0) == 0 || fetch_key.rfind("https://", 0) == 0) {
        HINTERNET sess = nullptr;
        {
          std::lock_guard<std::mutex> lk(st->mu);
          sess = static_cast<HINTERNET>(st->http_session);
        }
        ok = http_get_bytes(sess, fetch_key, st->alive, raw);
      } else if (is_local) {
        MuzikoClient client;
        ok = client.fetch_local_pic_bytes(fetch_key, raw, err);
      }

      DecodedImage decoded;
      if (ok && st->alive.load() &&
          decode_bytes_wic_threadlocal(raw, hd ? 512 : 160, decoded.width, decoded.height, decoded.bgra)) {
        decoded.key = key;
        std::lock_guard<std::mutex> lock(st->mu);
        st->inflight.erase(key);
        st->failed_at.erase(key);
        if (st->alive.load()) {
          st->pending_upload.push_back(std::move(decoded));
          HWND hwnd = st->hwnd.load();
          if (hwnd) PostMessageW(hwnd, WM_APP_IMAGE_READY, 0, 0);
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
