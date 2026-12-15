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
#include <vector>

namespace muziko {

using ABI::Windows::Foundation::IAsyncOperation;
using ABI::Windows::Foundation::IAsyncOperationCompletedHandler;
using ABI::Windows::Foundation::ITypedEventHandler;
using ABI::Windows::Foundation::IUriRuntimeClass;
using ABI::Windows::Foundation::IUriRuntimeClassFactory;
using ABI::Windows::Foundation::TimeSpan;
using ABI::Windows::Media::IPlaybackPositionChangeRequestedEventArgs;
using ABI::Windows::Media::ISystemMediaTransportControls;
using ABI::Windows::Media::ISystemMediaTransportControls2;
using ABI::Windows::Media::ISystemMediaTransportControlsButtonPressedEventArgs;
using ABI::Windows::Media::ISystemMediaTransportControlsDisplayUpdater;
using ABI::Windows::Media::ISystemMediaTransportControlsTimelineProperties;
using ABI::Windows::Media::MediaPlaybackStatus;
using ABI::Windows::Media::MediaPlaybackType;
using ABI::Windows::Media::PlaybackPositionChangeRequestedEventArgs;
using ABI::Windows::Media::SystemMediaTransportControls;
using ABI::Windows::Media::SystemMediaTransportControlsButton;
using ABI::Windows::Media::SystemMediaTransportControlsButtonPressedEventArgs;
using ABI::Windows::Storage::Streams::IDataWriter;
using ABI::Windows::Storage::Streams::IDataWriterFactory;
using ABI::Windows::Storage::Streams::IOutputStream;
using ABI::Windows::Storage::Streams::IRandomAccessStream;
using ABI::Windows::Storage::Streams::IRandomAccessStreamReference;
using ABI::Windows::Storage::Streams::IRandomAccessStreamReferenceStatics;
using Microsoft::WRL::ComPtr;

namespace {

using ButtonPressedHandlerInterface =
    ITypedEventHandler<SystemMediaTransportControls*,
                       SystemMediaTransportControlsButtonPressedEventArgs*>;

using PositionChangeHandlerInterface =
    ITypedEventHandler<SystemMediaTransportControls*,
                       PlaybackPositionChangeRequestedEventArgs*>;

constexpr double kTicksPerSecond = 10000000.0;

TimeSpan seconds_to_timespan(double sec) {
  if (!std::isfinite(sec) || sec <= 0.0) return TimeSpan{0};
  constexpr double kMaxSec = 9.0e11;
  double clamped = std::min(sec, kMaxSec);
  return TimeSpan{static_cast<INT64>(std::llround(clamped * kTicksPerSecond))};
}

bool is_http_url(const std::string& s) {
  return s.rfind("http://", 0) == 0 || s.rfind("https://", 0) == 0;
}

bool is_windows_abs_path(const std::string& s) {
  return s.size() >= 3 && std::isalpha(static_cast<unsigned char>(s[0])) &&
         s[1] == ':' && (s[2] == '\\' || s[2] == '/');
}

bool is_local_art_source(const std::string& art, const TrackItem* track) {
  if (art.empty() || is_http_url(art)) return false;
  if (is_local_cover_uri(art) || is_windows_abs_path(art)) return true;
  return track && track->kind == "library";
}

// 轻量栈上 HSTRING 引用包装，替代 WRL HStringReference，兼容 MinGW 与 MSVC。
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
HRESULT get_activation_factory(std::wstring_view runtime_class, T** out) {
  return RoGetActivationFactory(HStringRef(runtime_class).get(), __uuidof(T),
                                reinterpret_cast<void**>(out));
}

struct AsyncWaitState {
  std::mutex mu;
  std::condition_variable cv;
  bool done = false;
  AsyncStatus status = AsyncStatus::Started;
};

template <typename TResult>
class AsyncOpCompletedHandler final : public IAsyncOperationCompletedHandler<TResult> {
 public:
  explicit AsyncOpCompletedHandler(std::shared_ptr<AsyncWaitState> state)
      : state_(std::move(state)) {}

  STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, __uuidof(IAgileObject)) ||
        IsEqualIID(riid, __uuidof(IAsyncOperationCompletedHandler<TResult>))) {
      *ppv = static_cast<IAsyncOperationCompletedHandler<TResult>*>(this);
      AddRef();
      return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
  }

  STDMETHODIMP_(ULONG) AddRef() override {
    return static_cast<ULONG>(InterlockedIncrement(&ref_));
  }

  STDMETHODIMP_(ULONG) Release() override {
    LONG left = InterlockedDecrement(&ref_);
    if (left == 0) delete this;
    return static_cast<ULONG>(left);
  }

  STDMETHODIMP Invoke(IAsyncOperation<TResult>*, AsyncStatus status) override {
    if (state_) {
      {
        std::lock_guard<std::mutex> lk(state_->mu);
        state_->status = status;
        state_->done = true;
      }
      state_->cv.notify_all();
    }
    return S_OK;
  }

 private:
  LONG ref_ = 1;
  std::shared_ptr<AsyncWaitState> state_;
};

template <typename TResult>
bool wait_async_op(IAsyncOperation<TResult>* op, DWORD timeout_ms = 5000) {
  if (!op) return false;
  auto state = std::make_shared<AsyncWaitState>();
  ComPtr<AsyncOpCompletedHandler<TResult>> handler;
  handler.Attach(new AsyncOpCompletedHandler<TResult>(state));
  if (FAILED(op->put_Completed(handler.Get()))) return false;
  std::unique_lock<std::mutex> lk(state->mu);
  if (!state->cv.wait_for(lk, std::chrono::milliseconds(timeout_ms),
                          [&state]() { return state->done; })) {
    return false;
  }
  if (state->status != AsyncStatus::Completed) return false;
  if constexpr (std::is_same_v<TResult, bool>) {
    boolean res = FALSE;
    return SUCCEEDED(op->GetResults(&res));
  } else {
    TResult res{};
    return SUCCEEDED(op->GetResults(&res));
  }
}

bool create_stream_thumb_from_bytes(const std::vector<uint8_t>& bytes,
                                    ComPtr<IRandomAccessStreamReference>& out_thumb) {
  if (bytes.empty() || bytes.size() > 64u * 1024u * 1024u) return false;

  ComPtr<IInspectable> stream_insp;
  ComPtr<IRandomAccessStream> stream;
  if (FAILED(RoActivateInstance(
          HStringRef(RuntimeClass_Windows_Storage_Streams_InMemoryRandomAccessStream).get(),
          stream_insp.GetAddressOf())) ||
      !stream_insp || FAILED(stream_insp.As(&stream)) || !stream) {
    return false;
  }

  ComPtr<IOutputStream> out_stream;
  if (FAILED(stream->GetOutputStreamAt(0, out_stream.GetAddressOf())) || !out_stream) {
    return false;
  }

  ComPtr<IDataWriterFactory> writer_factory;
  ComPtr<IDataWriter> writer;
  if (FAILED(get_activation_factory(RuntimeClass_Windows_Storage_Streams_DataWriter,
                                    writer_factory.GetAddressOf())) ||
      !writer_factory ||
      FAILED(writer_factory->CreateDataWriter(out_stream.Get(), writer.GetAddressOf())) ||
      !writer) {
    return false;
  }

  if (FAILED(writer->WriteBytes(static_cast<UINT32>(bytes.size()),
                                const_cast<BYTE*>(bytes.data())))) {
    return false;
  }

  ComPtr<IAsyncOperation<UINT32>> store_op;
  if (FAILED(writer->StoreAsync(store_op.GetAddressOf())) || !store_op ||
      !wait_async_op(store_op.Get())) {
    return false;
  }

  ComPtr<IAsyncOperation<bool>> flush_op;
  if (SUCCEEDED(writer->FlushAsync(flush_op.GetAddressOf())) && flush_op) {
    wait_async_op(flush_op.Get());
  }

  // 分离底层流，避免 writer 释放时关闭 InMemoryRandomAccessStream。
  ComPtr<IOutputStream> detached;
  writer->DetachStream(detached.GetAddressOf());
  writer.Reset();
  detached.Reset();
  out_stream.Reset();

  if (FAILED(stream->Seek(0))) return false;

  ComPtr<IRandomAccessStreamReferenceStatics> ras_statics;
  ComPtr<IRandomAccessStreamReference> thumb;
  if (FAILED(get_activation_factory(
          RuntimeClass_Windows_Storage_Streams_RandomAccessStreamReference,
          ras_statics.GetAddressOf())) ||
      !ras_statics ||
      FAILED(ras_statics->CreateFromStream(stream.Get(), thumb.GetAddressOf())) ||
      !thumb) {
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
  SmtcController::ActionCallback on_play;
  SmtcController::ActionCallback on_pause;
  SmtcController::ActionCallback on_next;
  SmtcController::ActionCallback on_prev;
  SmtcController::ActionCallback on_stop;
  SmtcController::SeekCallback on_seek;
};

// 纯 COM 实现的 WinRT 按钮事件回调，不依赖 wrl/event.h 与 wrl/implements.h。
class ButtonPressedHandler final : public ButtonPressedHandlerInterface {
 public:
  explicit ButtonPressedHandler(std::shared_ptr<SmtcGate> gate) : gate_(std::move(gate)) {}

  STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, __uuidof(IAgileObject)) ||
        IsEqualIID(riid, __uuidof(ButtonPressedHandlerInterface))) {
      *ppv = static_cast<ButtonPressedHandlerInterface*>(this);
      AddRef();
      return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
  }

  STDMETHODIMP_(ULONG) AddRef() override {
    return static_cast<ULONG>(InterlockedIncrement(&ref_));
  }

  STDMETHODIMP_(ULONG) Release() override {
    LONG left = InterlockedDecrement(&ref_);
    if (left == 0) delete this;
    return static_cast<ULONG>(left);
  }

  STDMETHODIMP Invoke(ISystemMediaTransportControls*,
                      ISystemMediaTransportControlsButtonPressedEventArgs* args) override {
    if (!gate_ || !gate_->alive.load() || !args) return S_OK;
    SystemMediaTransportControlsButton btn{};
    if (SUCCEEDED(args->get_Button(&btn))) {
      switch (btn) {
        case ABI::Windows::Media::SystemMediaTransportControlsButton_Play:
          if (gate_->on_play) gate_->on_play();
          break;
        case ABI::Windows::Media::SystemMediaTransportControlsButton_Pause:
          if (gate_->on_pause) gate_->on_pause();
          break;
        case ABI::Windows::Media::SystemMediaTransportControlsButton_Stop:
          if (gate_->on_stop) gate_->on_stop();
          else if (gate_->on_pause) gate_->on_pause();
          break;
        case ABI::Windows::Media::SystemMediaTransportControlsButton_Next:
          if (gate_->on_next) gate_->on_next();
          break;
        case ABI::Windows::Media::SystemMediaTransportControlsButton_Previous:
          if (gate_->on_prev) gate_->on_prev();
          break;
        default:
          break;
      }
    }
    return S_OK;
  }

 private:
  LONG ref_ = 1;
  std::shared_ptr<SmtcGate> gate_;
};

// 纯 COM 实现的 WinRT 进度条拖动事件回调。
class PositionChangeHandler final : public PositionChangeHandlerInterface {
 public:
  explicit PositionChangeHandler(std::shared_ptr<SmtcGate> gate) : gate_(std::move(gate)) {}

  STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, __uuidof(IAgileObject)) ||
        IsEqualIID(riid, __uuidof(PositionChangeHandlerInterface))) {
      *ppv = static_cast<PositionChangeHandlerInterface*>(this);
      AddRef();
      return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
  }

  STDMETHODIMP_(ULONG) AddRef() override {
    return static_cast<ULONG>(InterlockedIncrement(&ref_));
  }

  STDMETHODIMP_(ULONG) Release() override {
    LONG left = InterlockedDecrement(&ref_);
    if (left == 0) delete this;
    return static_cast<ULONG>(left);
  }

  STDMETHODIMP Invoke(ISystemMediaTransportControls*,
                      IPlaybackPositionChangeRequestedEventArgs* args) override {
    if (!gate_ || !gate_->alive.load() || !args) return S_OK;
    TimeSpan requested{};
    if (SUCCEEDED(args->get_RequestedPlaybackPosition(&requested))) {
      double sec = static_cast<double>(requested.Duration) / kTicksPerSecond;
      if (!std::isfinite(sec) || sec < 0.0) sec = 0.0;
      if (gate_->on_seek) gate_->on_seek(sec);
    }
    return S_OK;
  }

 private:
  LONG ref_ = 1;
  std::shared_ptr<SmtcGate> gate_;
};

}  // namespace

struct SmtcController::Impl {
  ComPtr<ISystemMediaTransportControls> smtc;
  ComPtr<ISystemMediaTransportControls2> smtc2;
  EventRegistrationToken btn_token{};
  bool has_token = false;
  EventRegistrationToken pos_token{};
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

  ComPtr<ISystemMediaTransportControlsInterop> interop;
  HRESULT hr = get_activation_factory(
      RuntimeClass_Windows_Media_SystemMediaTransportControls, interop.GetAddressOf());
  if (FAILED(hr) || !interop) return false;

  hr = interop->GetForWindow(hwnd, IID_PPV_ARGS(impl_->smtc.GetAddressOf()));
  if (FAILED(hr) || !impl_->smtc) return false;

  impl_->smtc->put_IsEnabled(TRUE);
  impl_->smtc->put_IsPlayEnabled(TRUE);
  impl_->smtc->put_IsPauseEnabled(TRUE);
  impl_->smtc->put_IsNextEnabled(TRUE);
  impl_->smtc->put_IsPreviousEnabled(TRUE);
  impl_->smtc->put_IsStopEnabled(TRUE);

  ComPtr<ButtonPressedHandlerInterface> handler;
  handler.Attach(new ButtonPressedHandler(gate));
  if (SUCCEEDED(impl_->smtc->add_ButtonPressed(handler.Get(), &impl_->btn_token))) {
    impl_->has_token = true;
  }

  if (SUCCEEDED(impl_->smtc.As(&impl_->smtc2)) && impl_->smtc2 && gate->on_seek) {
    ComPtr<PositionChangeHandlerInterface> pos_handler;
    pos_handler.Attach(new PositionChangeHandler(gate));
    if (SUCCEEDED(impl_->smtc2->add_PlaybackPositionChangeRequested(pos_handler.Get(),
                                                                    &impl_->pos_token))) {
      impl_->has_pos_token = true;
    }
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
                             [&gate]() { return gate->active_workers.load() == 0; });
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
    ComPtr<ISystemMediaTransportControlsDisplayUpdater> updater;
    if (FAILED(impl_->smtc->get_DisplayUpdater(updater.GetAddressOf())) || !updater) return;
    if (!track) {
      updater->ClearAll();
      updater->Update();
      return;
    }
    updater->put_Type(MediaPlaybackType::MediaPlaybackType_Music);
    ComPtr<ABI::Windows::Media::IMusicDisplayProperties> music;
    if (SUCCEEDED(updater->get_MusicProperties(music.GetAddressOf())) && music) {
      std::wstring title = utf8_to_wide(track->title);
      std::wstring artist =
          utf8_to_wide(track->artist.empty() ? tr_u8("众乐乐", "Muziko") : track->artist);
      std::wstring album = utf8_to_wide(track->album);
      music->put_Title(HStringRef(title).get());
      music->put_Artist(HStringRef(artist).get());
      if (!album.empty()) {
        ComPtr<ABI::Windows::Media::IMusicDisplayProperties2> music2;
        if (SUCCEEDED(music.As(&music2)) && music2) {
          music2->put_AlbumTitle(HStringRef(album).get());
        }
      }
    }

    std::string art = !cover_url.empty() ? cover_url : track->pic;
    if (art.empty() && track->kind == "library" && track->has_cover && !track->rid.empty()) {
      art = "/pic?file=" + track->rid;
    }

    bool thumb_set = false;
    if (is_http_url(art)) {
      ComPtr<IUriRuntimeClassFactory> uri_factory;
      ComPtr<IUriRuntimeClass> uri;
      ComPtr<IRandomAccessStreamReferenceStatics> ras_statics;
      ComPtr<IRandomAccessStreamReference> thumb;
      std::wstring wart = utf8_to_wide(art);
      if (SUCCEEDED(get_activation_factory(RuntimeClass_Windows_Foundation_Uri,
                                           uri_factory.GetAddressOf())) &&
          SUCCEEDED(uri_factory->CreateUri(HStringRef(wart).get(), uri.GetAddressOf())) &&
          SUCCEEDED(get_activation_factory(
              RuntimeClass_Windows_Storage_Streams_RandomAccessStreamReference,
              ras_statics.GetAddressOf())) &&
          SUCCEEDED(ras_statics->CreateFromUri(uri.Get(), thumb.GetAddressOf())) && thumb) {
        updater->put_Thumbnail(thumb.Get());
        thumb_set = true;
      }
    } else if (is_local_art_source(art, track)) {
      local_art = art;
    }

    if (!thumb_set) {
      updater->put_Thumbnail(nullptr);
    }
    updater->Update();
  }

  if (!local_art.empty()) {
    ComPtr<ISystemMediaTransportControls> smtc_ref = impl_->smtc;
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

      if (!gate->alive.load() || gate->thumb_gen.load(std::memory_order_acquire) != gen) return;

      std::vector<uint8_t> bytes;
      std::string err;
      if (!MuzikoBridge::instance().read_library_pic(art, bytes, err) || bytes.empty()) return;
      if (!gate->alive.load() || gate->thumb_gen.load(std::memory_order_acquire) != gen) return;

      HRESULT ro_hr = RoInitialize(RO_INIT_MULTITHREADED);
      struct RoGuard {
        bool need_uninit = false;
        ~RoGuard() {
          if (need_uninit) RoUninitialize();
        }
      } ro_guard{SUCCEEDED(ro_hr)};

      if (FAILED(ro_hr) && ro_hr != RPC_E_CHANGED_MODE) return;

      ComPtr<IRandomAccessStreamReference> thumb;
      if (!create_stream_thumb_from_bytes(bytes, thumb) || !thumb) return;

      std::lock_guard<std::mutex> lk(gate->updater_mu);
      if (!gate->alive.load() || gate->thumb_gen.load(std::memory_order_acquire) != gen) return;
      ComPtr<ISystemMediaTransportControlsDisplayUpdater> updater;
      if (SUCCEEDED(smtc_ref->get_DisplayUpdater(updater.GetAddressOf())) && updater) {
        updater->put_Thumbnail(thumb.Get());
        updater->Update();
      }
    }).detach();
  }
}

void SmtcController::update_playback_state(bool is_playing, bool stopped) {
  if (!impl_ || !impl_->smtc) return;
  MediaPlaybackStatus st = stopped
                               ? MediaPlaybackStatus::MediaPlaybackStatus_Stopped
                               : (is_playing ? MediaPlaybackStatus::MediaPlaybackStatus_Playing
                                             : MediaPlaybackStatus::MediaPlaybackStatus_Paused);
  impl_->smtc->put_PlaybackStatus(st);
}

void SmtcController::update_timeline(double position_sec, double duration_sec, bool is_live) {
  if (!impl_ || !impl_->smtc2) return;
  ComPtr<IInspectable> insp;
  ComPtr<ISystemMediaTransportControlsTimelineProperties> timeline;
  if (FAILED(RoActivateInstance(
          HStringRef(RuntimeClass_Windows_Media_SystemMediaTransportControlsTimelineProperties)
              .get(),
          insp.GetAddressOf())) ||
      !insp || FAILED(insp.As(&timeline)) || !timeline) {
    return;
  }

  TimeSpan zero{0};
  timeline->put_StartTime(zero);
  timeline->put_MinSeekTime(zero);
  if (is_live || !std::isfinite(duration_sec) || duration_sec <= 0.0) {
    timeline->put_Position(zero);
    timeline->put_MaxSeekTime(zero);
    timeline->put_EndTime(zero);
  } else {
    double pos = std::clamp(std::isfinite(position_sec) ? position_sec : 0.0, 0.0, duration_sec);
    TimeSpan dur_ts = seconds_to_timespan(duration_sec);
    timeline->put_Position(seconds_to_timespan(pos));
    timeline->put_MaxSeekTime(dur_ts);
    timeline->put_EndTime(dur_ts);
  }
  impl_->smtc2->UpdateTimelineProperties(timeline.Get());
}

}  // namespace muziko
