#include "audio/smtc.hpp"
#include "core/muziko_bridge.hpp"

#include <objidl.h>
#include <roapi.h>
#include <systemmediatransportcontrolsinterop.h>
#include <windows.foundation.h>
#include <windows.media.h>
#include <windows.storage.streams.h>
#include <winstring.h>
#include <wrl/client.h>

#include <atomic>
#include <string_view>

namespace muziko {

using ABI::Windows::Foundation::ITypedEventHandler;
using ABI::Windows::Foundation::IUriRuntimeClass;
using ABI::Windows::Foundation::IUriRuntimeClassFactory;
using ABI::Windows::Media::ISystemMediaTransportControls;
using ABI::Windows::Media::ISystemMediaTransportControlsButtonPressedEventArgs;
using ABI::Windows::Media::ISystemMediaTransportControlsDisplayUpdater;
using ABI::Windows::Media::MediaPlaybackStatus;
using ABI::Windows::Media::MediaPlaybackType;
using ABI::Windows::Media::SystemMediaTransportControls;
using ABI::Windows::Media::SystemMediaTransportControlsButton;
using ABI::Windows::Media::SystemMediaTransportControlsButtonPressedEventArgs;
using ABI::Windows::Storage::Streams::IRandomAccessStreamReference;
using ABI::Windows::Storage::Streams::IRandomAccessStreamReferenceStatics;
using Microsoft::WRL::ComPtr;

namespace {

using ButtonPressedHandlerInterface =
    ITypedEventHandler<SystemMediaTransportControls*,
                       SystemMediaTransportControlsButtonPressedEventArgs*>;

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

struct SmtcGate {
  std::atomic<bool> alive{true};
  SmtcController::ActionCallback on_play;
  SmtcController::ActionCallback on_pause;
  SmtcController::ActionCallback on_next;
  SmtcController::ActionCallback on_prev;
  SmtcController::ActionCallback on_stop;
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

}  // namespace

struct SmtcController::Impl {
  ComPtr<ISystemMediaTransportControls> smtc;
  EventRegistrationToken btn_token{};
  bool has_token = false;
  std::shared_ptr<SmtcGate> gate;
};

SmtcController::SmtcController() : impl_(std::make_unique<Impl>()) {}
SmtcController::~SmtcController() { shutdown(); }

bool SmtcController::init(HWND hwnd, ActionCallback on_play, ActionCallback on_pause,
                          ActionCallback on_next, ActionCallback on_prev,
                          ActionCallback on_stop) {
  shutdown();
  if (!hwnd) return false;
  auto gate = std::make_shared<SmtcGate>();
  gate->on_play = std::move(on_play);
  gate->on_pause = std::move(on_pause);
  gate->on_next = std::move(on_next);
  gate->on_prev = std::move(on_prev);
  gate->on_stop = std::move(on_stop);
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
  return true;
}

void SmtcController::shutdown() {
  if (!impl_) return;
  if (impl_->gate) {
    impl_->gate->alive.store(false);
    impl_->gate.reset();
  }
  if (impl_->smtc) {
    if (impl_->has_token) {
      impl_->smtc->remove_ButtonPressed(impl_->btn_token);
      impl_->has_token = false;
    }
    impl_->smtc.Reset();
  }
}

void SmtcController::update_track(const TrackItem* track, bool is_playing,
                                  const std::string& cover_url) {
  if (!impl_ || !impl_->smtc) return;
  update_playback_state(is_playing, track == nullptr);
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
    std::wstring artist = utf8_to_wide(track->artist.empty() ? tr_u8("众乐乐", "Muziko") : track->artist);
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
  bool thumb_set = false;
  if (art.rfind("http://", 0) == 0 || art.rfind("https://", 0) == 0) {
    ComPtr<IUriRuntimeClassFactory> uri_factory;
    ComPtr<IUriRuntimeClass> uri;
    ComPtr<IRandomAccessStreamReferenceStatics> ras_statics;
    ComPtr<IRandomAccessStreamReference> thumb;
    std::wstring wart = utf8_to_wide(art);
    if (SUCCEEDED(get_activation_factory(RuntimeClass_Windows_Foundation_Uri,
                                         uri_factory.GetAddressOf())) &&
        SUCCEEDED(uri_factory->CreateUri(HStringRef(wart).get(),
                                         uri.GetAddressOf())) &&
        SUCCEEDED(get_activation_factory(
            RuntimeClass_Windows_Storage_Streams_RandomAccessStreamReference,
            ras_statics.GetAddressOf())) &&
        SUCCEEDED(ras_statics->CreateFromUri(uri.Get(), thumb.GetAddressOf())) && thumb) {
      updater->put_Thumbnail(thumb.Get());
      thumb_set = true;
    }
  }
  if (!thumb_set) {
    updater->put_Thumbnail(nullptr);
  }
  updater->Update();
}

void SmtcController::update_playback_state(bool is_playing, bool stopped) {
  if (!impl_ || !impl_->smtc) return;
  MediaPlaybackStatus st = stopped
                               ? MediaPlaybackStatus::MediaPlaybackStatus_Stopped
                               : (is_playing ? MediaPlaybackStatus::MediaPlaybackStatus_Playing
                                             : MediaPlaybackStatus::MediaPlaybackStatus_Paused);
  impl_->smtc->put_PlaybackStatus(st);
}

}  // namespace muziko
