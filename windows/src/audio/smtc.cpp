#include "audio/smtc.hpp"
#include "core/muziko_bridge.hpp"

#include <asyncinfo.h>
#include <objidl.h>
#include <roapi.h>
#include <systemmediatransportcontrolsinterop.h>
#include <windows.foundation.h>
#include <windows.media.h>
#include <windows.storage.streams.h>
#include <winstring.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <string_view>
#include <thread>
#include <type_traits>
#include <vector>

namespace muziko {

namespace {

namespace awf = ABI::Windows::Foundation;
namespace awm = ABI::Windows::Media;
namespace aws = ABI::Windows::Storage::Streams;
using Microsoft::WRL::ComPtr;

using ButtonPressedIface =
    awf::ITypedEventHandler<awm::SystemMediaTransportControls*,
                            awm::SystemMediaTransportControlsButtonPressedEventArgs*>;
using PositionChangeIface =
    awf::ITypedEventHandler<awm::SystemMediaTransportControls*,
                            awm::PlaybackPositionChangeRequestedEventArgs*>;

constexpr double kTicksPerSecond = 10000000.0;

awf::TimeSpan seconds_to_timespan(double sec) {
  if (!std::isfinite(sec) || sec <= 0.0) return awf::TimeSpan{0};
  return awf::TimeSpan{static_cast<INT64>(std::llround(std::min(sec, 9.0e11) * kTicksPerSecond))};
}

bool is_http_url(const std::string& s) {
  return s.rfind("http://", 0) == 0 || s.rfind("https://", 0) == 0;
}

bool is_windows_abs_path(const std::string& s) {
  return s.size() >= 3 && std::isalpha(static_cast<unsigned char>(s[0])) && s[1] == ':' &&
         (s[2] == '\\' || s[2] == '/');
}

bool is_local_art_source(const std::string& art, const TrackItem* track) {
  if (art.empty() || is_http_url(art)) return false;
  return is_local_cover_uri(art) || is_windows_abs_path(art) || (track && track->kind == "library");
}

// 轻量栈上 HSTRING 引用包装，兼容 MinGW 与 MSVC。
class HStringRef {
 public:
  explicit HStringRef(std::wstring_view sv) {
    WindowsCreateStringReference(sv.empty() ? L"" : sv.data(), static_cast<UINT32>(sv.size()),
                                 &header_, &hstr_);
  }
  HStringRef(const HStringRef&) = delete;
  HStringRef& operator=(const HStringRef&) = delete;
  HSTRING get() const { return hstr_; }

 private:
  HSTRING_HEADER header_{};
  HSTRING hstr_ = nullptr;
};

template <typename T>
ComPtr<T> get_factory(std::wstring_view cls) {
  ComPtr<T> out;
  RoGetActivationFactory(HStringRef(cls).get(), __uuidof(T),
                         reinterpret_cast<void**>(out.GetAddressOf()));
  return out;
}

template <typename T>
ComPtr<T> activate_instance(std::wstring_view cls) {
  ComPtr<IInspectable> insp;
  ComPtr<T> out;
  if (SUCCEEDED(RoActivateInstance(HStringRef(cls).get(), insp.GetAddressOf())) && insp) {
    insp.As(&out);
  }
  return out;
}

// 统一纯 COM 回调模板（实现 IUnknown + IAgileObject + Iface），不依赖 wrl/event.h。
template <typename Iface, typename A, typename B, typename Fn>
class ComHandler final : public Iface {
 public:
  explicit ComHandler(Fn fn) : fn_(std::move(fn)) {}

  STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, __uuidof(IAgileObject)) ||
        IsEqualIID(riid, __uuidof(Iface))) {
      *ppv = static_cast<Iface*>(this);
      AddRef();
      return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
  }

  STDMETHODIMP_(ULONG) AddRef() override { return static_cast<ULONG>(InterlockedIncrement(&ref_)); }

  STDMETHODIMP_(ULONG) Release() override {
    LONG left = InterlockedDecrement(&ref_);
    if (left == 0) delete this;
    return static_cast<ULONG>(left);
  }

  STDMETHODIMP Invoke(A a, B b) override { return fn_(a, b); }

 private:
  LONG ref_ = 1;
  Fn fn_;
};

template <typename Iface, typename A, typename B, typename Fn>
ComPtr<Iface> make_handler(Fn&& fn) {
  ComPtr<Iface> p;
  p.Attach(new ComHandler<Iface, A, B, std::decay_t<Fn>>(std::forward<Fn>(fn)));
  return p;
}

template <typename TResult>
bool wait_async_op(awf::IAsyncOperation<TResult>* op, DWORD timeout_ms = 5000) {
  if (!op) return false;
  struct WaitState {
    std::mutex mu;
    std::condition_variable cv;
    bool done = false;
    AsyncStatus status = AsyncStatus::Started;
  };
  auto st = std::make_shared<WaitState>();
  auto handler = make_handler<awf::IAsyncOperationCompletedHandler<TResult>,
                              awf::IAsyncOperation<TResult>*, AsyncStatus>(
      [st](awf::IAsyncOperation<TResult>*, AsyncStatus s) {
        {
          std::lock_guard<std::mutex> lk(st->mu);
          st->status = s;
          st->done = true;
        }
        st->cv.notify_all();
        return S_OK;
      });
  if (FAILED(op->put_Completed(handler.Get()))) return false;
  std::unique_lock<std::mutex> lk(st->mu);
  if (!st->cv.wait_for(lk, std::chrono::milliseconds(timeout_ms), [&st] { return st->done; }) ||
      st->status != AsyncStatus::Completed) {
    return false;
  }
  if constexpr (std::is_same_v<TResult, bool>) {
    boolean res = FALSE;
    return SUCCEEDED(op->GetResults(&res));
  } else {
    TResult res{};
    return SUCCEEDED(op->GetResults(&res));
  }
}

bool create_stream_thumb_from_bytes(const std::vector<uint8_t>& bytes,
                                    ComPtr<aws::IRandomAccessStreamReference>& out_thumb) {
  if (bytes.empty() || bytes.size() > 64u * 1024u * 1024u) return false;
  auto stream = activate_instance<aws::IRandomAccessStream>(
      RuntimeClass_Windows_Storage_Streams_InMemoryRandomAccessStream);
  ComPtr<aws::IOutputStream> out_stream;
  auto wf = get_factory<aws::IDataWriterFactory>(RuntimeClass_Windows_Storage_Streams_DataWriter);
  ComPtr<aws::IDataWriter> writer;
  if (!stream || FAILED(stream->GetOutputStreamAt(0, out_stream.GetAddressOf())) || !out_stream ||
      !wf || FAILED(wf->CreateDataWriter(out_stream.Get(), writer.GetAddressOf())) || !writer) {
    return false;
  }
  if (FAILED(writer->WriteBytes(static_cast<UINT32>(bytes.size()),
                                const_cast<BYTE*>(bytes.data())))) {
    return false;
  }
  ComPtr<awf::IAsyncOperation<UINT32>> store_op;
  if (FAILED(writer->StoreAsync(store_op.GetAddressOf())) || !wait_async_op(store_op.Get())) {
    return false;
  }
  ComPtr<awf::IAsyncOperation<bool>> flush_op;
  if (SUCCEEDED(writer->FlushAsync(flush_op.GetAddressOf())) && flush_op) {
    wait_async_op(flush_op.Get());
  }
  // 分离底层流，避免 writer 释放时关闭 InMemoryRandomAccessStream。
  ComPtr<aws::IOutputStream> detached;
  writer->DetachStream(detached.GetAddressOf());
  writer.Reset();
  detached.Reset();
  out_stream.Reset();

  if (FAILED(stream->Seek(0))) return false;
  auto ras = get_factory<aws::IRandomAccessStreamReferenceStatics>(
      RuntimeClass_Windows_Storage_Streams_RandomAccessStreamReference);
  ComPtr<aws::IRandomAccessStreamReference> thumb;
  if (!ras || FAILED(ras->CreateFromStream(stream.Get(), thumb.GetAddressOf())) || !thumb) {
    return false;
  }
  out_thumb = std::move(thumb);
  return true;
}

struct SmtcGate {
  std::atomic<bool> alive{true};
  std::atomic<uint64_t> thumb_gen{0};
  std::atomic<int> active_workers{0};
  std::mutex worker_mu;
  std::condition_variable worker_cv;
  std::mutex updater_mu;
  SmtcController::ActionCallback on_play, on_pause, on_next, on_prev, on_stop;
  SmtcController::SeekCallback on_seek;
};

}  // namespace

struct SmtcController::Impl {
  ComPtr<awm::ISystemMediaTransportControls> smtc;
  ComPtr<awm::ISystemMediaTransportControls2> smtc2;
  EventRegistrationToken btn_token{};
  EventRegistrationToken pos_token{};
  bool has_token = false;
  bool has_pos_token = false;
  std::shared_ptr<SmtcGate> gate;
};

SmtcController::SmtcController() : impl_(std::make_unique<Impl>()) {}
SmtcController::~SmtcController() { shutdown(); }

bool SmtcController::init(HWND hwnd, ActionCallback on_play, ActionCallback on_pause,
                          ActionCallback on_next, ActionCallback on_prev,
                          ActionCallback on_stop, SeekCallback on_seek) {
  shutdown();
  if (!hwnd) return false;
  auto gate = std::make_shared<SmtcGate>();
  gate->on_play = std::move(on_play);
  gate->on_pause = std::move(on_pause);
  gate->on_next = std::move(on_next);
  gate->on_prev = std::move(on_prev);
  gate->on_stop = std::move(on_stop);
  gate->on_seek = std::move(on_seek);
  impl_->gate = gate;

  auto interop = get_factory<ISystemMediaTransportControlsInterop>(
      RuntimeClass_Windows_Media_SystemMediaTransportControls);
  if (!interop || FAILED(interop->GetForWindow(hwnd, IID_PPV_ARGS(impl_->smtc.GetAddressOf()))) ||
      !impl_->smtc) {
    return false;
  }

  impl_->smtc->put_IsEnabled(TRUE);
  impl_->smtc->put_IsPlayEnabled(TRUE);
  impl_->smtc->put_IsPauseEnabled(TRUE);
  impl_->smtc->put_IsNextEnabled(TRUE);
  impl_->smtc->put_IsPreviousEnabled(TRUE);
  impl_->smtc->put_IsStopEnabled(TRUE);

  auto btn_handler =
      make_handler<ButtonPressedIface, awm::ISystemMediaTransportControls*,
                   awm::ISystemMediaTransportControlsButtonPressedEventArgs*>(
          [gate](awm::ISystemMediaTransportControls*,
                 awm::ISystemMediaTransportControlsButtonPressedEventArgs* args) {
            if (!gate || !gate->alive.load() || !args) return S_OK;
            awm::SystemMediaTransportControlsButton btn{};
            if (SUCCEEDED(args->get_Button(&btn))) {
              switch (btn) {
                case awm::SystemMediaTransportControlsButton_Play:
                  if (gate->on_play) gate->on_play();
                  break;
                case awm::SystemMediaTransportControlsButton_Pause:
                  if (gate->on_pause) gate->on_pause();
                  break;
                case awm::SystemMediaTransportControlsButton_Stop:
                  if (gate->on_stop) gate->on_stop();
                  else if (gate->on_pause) gate->on_pause();
                  break;
                case awm::SystemMediaTransportControlsButton_Next:
                  if (gate->on_next) gate->on_next();
                  break;
                case awm::SystemMediaTransportControlsButton_Previous:
                  if (gate->on_prev) gate->on_prev();
                  break;
                default:
                  break;
              }
            }
            return S_OK;
          });
  impl_->has_token = SUCCEEDED(impl_->smtc->add_ButtonPressed(btn_handler.Get(), &impl_->btn_token));

  if (SUCCEEDED(impl_->smtc.As(&impl_->smtc2)) && impl_->smtc2 && gate->on_seek) {
    auto pos_handler =
        make_handler<PositionChangeIface, awm::ISystemMediaTransportControls*,
                     awm::IPlaybackPositionChangeRequestedEventArgs*>(
            [gate](awm::ISystemMediaTransportControls*,
                   awm::IPlaybackPositionChangeRequestedEventArgs* args) {
              if (!gate || !gate->alive.load() || !args) return S_OK;
              awf::TimeSpan req{};
              if (SUCCEEDED(args->get_RequestedPlaybackPosition(&req))) {
                double sec = static_cast<double>(req.Duration) / kTicksPerSecond;
                if (!std::isfinite(sec) || sec < 0.0) sec = 0.0;
                if (gate->on_seek) gate->on_seek(sec);
              }
              return S_OK;
            });
    impl_->has_pos_token = SUCCEEDED(
        impl_->smtc2->add_PlaybackPositionChangeRequested(pos_handler.Get(), &impl_->pos_token));
  }
  return true;
}

void SmtcController::shutdown() {
  if (!impl_) return;
  auto gate = impl_->gate;
  if (gate) {
    gate->alive.store(false);
    gate->thumb_gen.fetch_add(1, std::memory_order_acq_rel);
  }
  if (impl_->smtc2) {
    if (impl_->has_pos_token) {
      impl_->smtc2->remove_PlaybackPositionChangeRequested(impl_->pos_token);
      impl_->has_pos_token = false;
    }
    impl_->smtc2.Reset();
  }
  if (impl_->smtc) {
    if (impl_->has_token) {
      impl_->smtc->remove_ButtonPressed(impl_->btn_token);
      impl_->has_token = false;
    }
    impl_->smtc.Reset();
  }
  if (gate) {
    std::unique_lock<std::mutex> lock(gate->worker_mu);
    gate->worker_cv.wait_for(lock, std::chrono::milliseconds(400),
                             [&gate] { return gate->active_workers.load() == 0; });
    impl_->gate.reset();
  }
}

void SmtcController::update_track(const TrackItem* track, bool is_playing,
                                  const std::string& cover_url) {
  if (!impl_ || !impl_->smtc || !impl_->gate) return;
  update_playback_state(is_playing, track == nullptr);

  auto gate = impl_->gate;
  uint64_t gen = gate->thumb_gen.fetch_add(1, std::memory_order_acq_rel) + 1;
  std::string local_art;
  {
    std::lock_guard<std::mutex> lk(gate->updater_mu);
    ComPtr<awm::ISystemMediaTransportControlsDisplayUpdater> updater;
    if (FAILED(impl_->smtc->get_DisplayUpdater(updater.GetAddressOf())) || !updater) return;
    if (!track) {
      updater->ClearAll();
      updater->Update();
      return;
    }
    updater->put_Type(awm::MediaPlaybackType::MediaPlaybackType_Music);
    ComPtr<awm::IMusicDisplayProperties> music;
    if (SUCCEEDED(updater->get_MusicProperties(music.GetAddressOf())) && music) {
      std::wstring title = utf8_to_wide(track->title);
      std::wstring artist =
          utf8_to_wide(track->artist.empty() ? tr_u8("众乐乐", "Muziko") : track->artist);
      std::wstring album = utf8_to_wide(track->album);
      music->put_Title(HStringRef(title).get());
      music->put_Artist(HStringRef(artist).get());
      if (!album.empty()) {
        ComPtr<awm::IMusicDisplayProperties2> music2;
        if (SUCCEEDED(music.As(&music2)) && music2) music2->put_AlbumTitle(HStringRef(album).get());
      }
    }

    std::string art = !cover_url.empty() ? cover_url : track->pic;
    if (art.empty() && track->kind == "library" && track->has_cover && !track->rid.empty()) {
      art = "/pic?file=" + track->rid;
    }

    bool thumb_set = false;
    if (is_http_url(art)) {
      std::wstring wart = utf8_to_wide(art);
      auto uri_f = get_factory<awf::IUriRuntimeClassFactory>(RuntimeClass_Windows_Foundation_Uri);
      auto ras = get_factory<aws::IRandomAccessStreamReferenceStatics>(
          RuntimeClass_Windows_Storage_Streams_RandomAccessStreamReference);
      ComPtr<awf::IUriRuntimeClass> uri;
      ComPtr<aws::IRandomAccessStreamReference> thumb;
      if (uri_f && ras &&
          SUCCEEDED(uri_f->CreateUri(HStringRef(wart).get(), uri.GetAddressOf())) &&
          SUCCEEDED(ras->CreateFromUri(uri.Get(), thumb.GetAddressOf())) && thumb) {
        updater->put_Thumbnail(thumb.Get());
        thumb_set = true;
      }
    } else if (is_local_art_source(art, track)) {
      local_art = art;
    }
    if (!thumb_set) updater->put_Thumbnail(nullptr);
    updater->Update();
  }

  if (local_art.empty()) return;
  ComPtr<awm::ISystemMediaTransportControls> smtc_ref = impl_->smtc;
  gate->active_workers.fetch_add(1, std::memory_order_acq_rel);
  std::thread([gate, smtc_ref, gen, art = std::move(local_art)]() {
    struct WorkerGuard {
      std::shared_ptr<SmtcGate> g;
      ~WorkerGuard() {
        if (g->active_workers.fetch_sub(1, std::memory_order_acq_rel) == 1) {
          std::lock_guard<std::mutex> lk(g->worker_mu);
          g->worker_cv.notify_all();
        }
      }
    } guard{gate};

    auto stale = [&] {
      return !gate->alive.load() || gate->thumb_gen.load(std::memory_order_acquire) != gen;
    };
    if (stale()) return;

    std::vector<uint8_t> bytes;
    std::string err;
    if (!MuzikoBridge::instance().read_library_pic(art, bytes, err) || bytes.empty() || stale()) {
      return;
    }
    HRESULT ro_hr = RoInitialize(RO_INIT_MULTITHREADED);
    struct RoGuard {
      bool uninit;
      ~RoGuard() { if (uninit) RoUninitialize(); }
    } ro_guard{SUCCEEDED(ro_hr)};
    if (FAILED(ro_hr) && ro_hr != RPC_E_CHANGED_MODE) return;

    ComPtr<aws::IRandomAccessStreamReference> thumb;
    if (!create_stream_thumb_from_bytes(bytes, thumb) || !thumb) return;

    std::lock_guard<std::mutex> lk(gate->updater_mu);
    if (stale()) return;
    ComPtr<awm::ISystemMediaTransportControlsDisplayUpdater> updater;
    if (SUCCEEDED(smtc_ref->get_DisplayUpdater(updater.GetAddressOf())) && updater) {
      updater->put_Thumbnail(thumb.Get());
      updater->Update();
    }
  }).detach();
}

void SmtcController::update_playback_state(bool is_playing, bool stopped) {
  if (!impl_ || !impl_->smtc) return;
  auto st = stopped ? awm::MediaPlaybackStatus::MediaPlaybackStatus_Stopped
                    : (is_playing ? awm::MediaPlaybackStatus::MediaPlaybackStatus_Playing
                                  : awm::MediaPlaybackStatus::MediaPlaybackStatus_Paused);
  impl_->smtc->put_PlaybackStatus(st);
}

void SmtcController::update_timeline(double position_sec, double duration_sec, bool is_live) {
  if (!impl_ || !impl_->smtc2) return;
  auto timeline = activate_instance<awm::ISystemMediaTransportControlsTimelineProperties>(
      RuntimeClass_Windows_Media_SystemMediaTransportControlsTimelineProperties);
  if (!timeline) return;

  awf::TimeSpan zero{0};
  timeline->put_StartTime(zero);
  timeline->put_MinSeekTime(zero);
  if (is_live || !std::isfinite(duration_sec) || duration_sec <= 0.0) {
    timeline->put_Position(zero);
    timeline->put_MaxSeekTime(zero);
    timeline->put_EndTime(zero);
  } else {
    double pos = std::clamp(std::isfinite(position_sec) ? position_sec : 0.0, 0.0, duration_sec);
    awf::TimeSpan dur = seconds_to_timespan(duration_sec);
    timeline->put_Position(seconds_to_timespan(pos));
    timeline->put_MaxSeekTime(dur);
    timeline->put_EndTime(dur);
  }
  impl_->smtc2->UpdateTimelineProperties(timeline.Get());
}

}  // namespace muziko
