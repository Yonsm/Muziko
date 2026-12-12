#include "audio/smtc.hpp"
#include "core/muziko_bridge.hpp"

#include <systemmediatransportcontrolsinterop.h>
#include <windows.foundation.h>
#include <windows.media.h>
#include <windows.storage.streams.h>
#include <wrl/client.h>
#include <wrl/event.h>
#include <wrl/implements.h>
#include <wrl/wrappers/corewrappers.h>

#include <atomic>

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
using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HStringReference;

struct SmtcGate {
  std::atomic<bool> alive{true};
  SmtcController::ActionCallback on_play;
  SmtcController::ActionCallback on_pause;
  SmtcController::ActionCallback on_next;
  SmtcController::ActionCallback on_prev;
  SmtcController::ActionCallback on_stop;
};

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
  auto gate = std::make_shared<SmtcGate>();
  gate->on_play = std::move(on_play);
  gate->on_pause = std::move(on_pause);
  gate->on_next = std::move(on_next);
  gate->on_prev = std::move(on_prev);
  gate->on_stop = std::move(on_stop);
  impl_->gate = gate;

  ComPtr<ISystemMediaTransportControlsInterop> interop;
  HRESULT hr = ABI::Windows::Foundation::GetActivationFactory(
      HStringReference(RuntimeClass_Windows_Media_SystemMediaTransportControls).Get(),
      interop.GetAddressOf());
  if (FAILED(hr) || !interop) return false;

  hr = interop->GetForWindow(hwnd, IID_PPV_ARGS(impl_->smtc.GetAddressOf()));
  if (FAILED(hr) || !impl_->smtc) return false;

  impl_->smtc->put_IsEnabled(TRUE);
  impl_->smtc->put_IsPlayEnabled(TRUE);
  impl_->smtc->put_IsPauseEnabled(TRUE);
  impl_->smtc->put_IsNextEnabled(TRUE);
  impl_->smtc->put_IsPreviousEnabled(TRUE);
  impl_->smtc->put_IsStopEnabled(TRUE);

  auto handler = Callback<ITypedEventHandler<SystemMediaTransportControls*,
                                             SystemMediaTransportControlsButtonPressedEventArgs*>>(
      [gate](ISystemMediaTransportControls*,
             ISystemMediaTransportControlsButtonPressedEventArgs* args) -> HRESULT {
        if (!gate->alive.load() || !args) return S_OK;
        SystemMediaTransportControlsButton btn{};
        if (SUCCEEDED(args->get_Button(&btn))) {
          switch (btn) {
            case ABI::Windows::Media::SystemMediaTransportControlsButton_Play:
              if (gate->on_play) gate->on_play();
              break;
            case ABI::Windows::Media::SystemMediaTransportControlsButton_Pause:
              if (gate->on_pause) gate->on_pause();
              break;
            case ABI::Windows::Media::SystemMediaTransportControlsButton_Stop:
              if (gate->on_stop) gate->on_stop();
              else if (gate->on_pause) gate->on_pause();
              break;
            case ABI::Windows::Media::SystemMediaTransportControlsButton_Next:
              if (gate->on_next) gate->on_next();
              break;
            case ABI::Windows::Media::SystemMediaTransportControlsButton_Previous:
              if (gate->on_prev) gate->on_prev();
              break;
            default:
              break;
          }
        }
        return S_OK;
      });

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
    std::wstring artist = utf8_to_wide(track->artist.empty() ? "众乐乐" : track->artist);
    std::wstring album = utf8_to_wide(track->album);
    music->put_Title(HStringReference(title.c_str()).Get());
    music->put_Artist(HStringReference(artist.c_str()).Get());
    if (!album.empty()) {
      ComPtr<ABI::Windows::Media::IMusicDisplayProperties2> music2;
      if (SUCCEEDED(music.As(&music2)) && music2) {
        music2->put_AlbumTitle(HStringReference(album.c_str()).Get());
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
    if (SUCCEEDED(ABI::Windows::Foundation::GetActivationFactory(
            HStringReference(RuntimeClass_Windows_Foundation_Uri).Get(),
            uri_factory.GetAddressOf())) &&
        SUCCEEDED(uri_factory->CreateUri(HStringReference(wart.c_str()).Get(),
                                         uri.GetAddressOf())) &&
        SUCCEEDED(ABI::Windows::Foundation::GetActivationFactory(
            HStringReference(RuntimeClass_Windows_Storage_Streams_RandomAccessStreamReference).Get(),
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
