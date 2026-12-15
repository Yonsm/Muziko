#include "audio/player.hpp"
#include "core/muziko_bridge.hpp"

#include <audiosessiontypes.h>
#include <mfapi.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <random>
#include <thread>

namespace muziko {

namespace {

int random_index(int bound) {
  if (bound <= 1) return 0;
  thread_local std::mt19937 rng(std::random_device{}());
  std::uniform_int_distribution<int> dist(0, bound - 1);
  return dist(rng);
}

int64_t unix_now() {
  return std::chrono::duration_cast<std::chrono::seconds>(
             std::chrono::system_clock::now().time_since_epoch())
      .count();
}

// 最小纯 COM 回调实现，兼容 MinGW 与 MSVC，避免依赖 wrl/implements.h。
class EngineNotify final : public IMFMediaEngineNotify {
 public:
  explicit EngineNotify(std::shared_ptr<PlaybackController::WorkerGate> gate)
      : gate_(std::move(gate)) {}

  STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, IID_IMFMediaEngineNotify)) {
      *ppv = static_cast<IMFMediaEngineNotify*>(this);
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

  STDMETHODIMP EventNotify(DWORD event, DWORD_PTR, DWORD) override {
    if (gate_ && gate_->alive.load()) {
      HWND target = gate_->hwnd.load();
      uint32_t gen = gate_->source_gen.load(std::memory_order_acquire);
      if (target) PostMessageW(target, WM_APP_PLAYBACK_EVENT, static_cast<WPARAM>(event), static_cast<LPARAM>(gen));
    }
    return S_OK;
  }

 private:
  LONG ref_ = 1;
  std::shared_ptr<PlaybackController::WorkerGate> gate_;
};

}  // namespace

PlaybackController::PlaybackController(UserStore& store)
    : user_store_(store), gate_(std::make_shared<WorkerGate>()) {
  last_non_zero_vol_ = store.volume > 0.01 ? store.volume : 0.85;
}

PlaybackController::~PlaybackController() { shutdown(); }

bool PlaybackController::init(HWND hwnd, StateChangedCb on_change, ToastCb on_toast) {
  hwnd_ = hwnd;
  gate_->alive.store(true);
  gate_->hwnd.store(hwnd);
  on_change_ = std::move(on_change);
  on_toast_ = std::move(on_toast);
  last_non_zero_vol_ = user_store_.volume > 0.01 ? user_store_.volume : 0.85;

  if (!mf_started_) {
    if (FAILED(MFStartup(MF_VERSION))) return false;
    mf_started_ = true;
  }

  Microsoft::WRL::ComPtr<IMFMediaEngineClassFactory> factory;
  if (FAILED(CoCreateInstance(CLSID_MFMediaEngineClassFactory, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(factory.GetAddressOf())))) {
    shutdown();
    return false;
  }

  Microsoft::WRL::ComPtr<IMFAttributes> attrs;
  if (FAILED(MFCreateAttributes(attrs.GetAddressOf(), 2))) {
    shutdown();
    return false;
  }
  Microsoft::WRL::ComPtr<IMFMediaEngineNotify> notify;
  notify.Attach(new EngineNotify(gate_));
  attrs->SetUnknown(MF_MEDIA_ENGINE_CALLBACK, notify.Get());
  attrs->SetUINT32(MF_MEDIA_ENGINE_AUDIO_CATEGORY, AudioCategory_Media);

  if (FAILED(factory->CreateInstance(MF_MEDIA_ENGINE_AUDIOONLY, attrs.Get(),
                                     engine_.GetAddressOf()))) {
    shutdown();
    return false;
  }

  engine_->SetVolume(user_store_.volume);
  engine_->SetMuted(user_store_.muted() ? TRUE : FALSE);

  auto g = gate_;
  smtc_.init(
      hwnd,
      [g]() { if (g->alive.load()) if (HWND h = g->hwnd.load()) PostMessageW(h, WM_COMMAND, 4001, 0); },
      [g]() { if (g->alive.load()) if (HWND h = g->hwnd.load()) PostMessageW(h, WM_COMMAND, 4002, 0); },
      [g]() { if (g->alive.load()) if (HWND h = g->hwnd.load()) PostMessageW(h, WM_COMMAND, 4003, 0); },
      [g]() { if (g->alive.load()) if (HWND h = g->hwnd.load()) PostMessageW(h, WM_COMMAND, 4004, 0); },
      [g]() { if (g->alive.load()) if (HWND h = g->hwnd.load()) PostMessageW(h, WM_COMMAND, 4005, 0); });

  return true;
}

void PlaybackController::shutdown() {
  ++play_seq_;
  save_current_progress(true);
  if (gate_) {
    gate_->source_gen.fetch_add(1, std::memory_order_acq_rel);
    gate_->alive.store(false);
    gate_->hwnd.store(nullptr);
  }
  smtc_.shutdown();
  if (engine_) {
    engine_->Pause();
    engine_->SetSource(nullptr);
    engine_->Shutdown();
    engine_.Reset();
  }
  if (gate_) {
    std::unique_lock<std::mutex> lock(gate_->mu);
    gate_->cv.wait_for(lock, std::chrono::milliseconds(800),
                       [this]() { return gate_->active_workers.load() == 0; });
  }
  if (mf_started_) {
    MFShutdown();
    mf_started_ = false;
  }
  is_playing_ = false;
  is_buffering_ = false;
  playing_track_key_.clear();
  playing_track_kind_.clear();
  hwnd_ = nullptr;
}

void PlaybackController::stop_engine_audio() {
  if (gate_) gate_->source_gen.fetch_add(1, std::memory_order_acq_rel);
  if (engine_) {
    engine_->Pause();
    engine_->SetSource(nullptr);
  }
  is_playing_ = false;
  is_buffering_ = false;
  is_proxied_ = false;
  buffering_since_ = 0;
  position_ = 0.0;
  duration_ = 0.0;
  pending_resume_ = 0.0;
  playing_track_key_.clear();
  playing_track_kind_.clear();
}

const TrackItem* PlaybackController::current_track() const {
  if (user_store_.queue_index >= 0 &&
      user_store_.queue_index < static_cast<int>(user_store_.queue.size())) {
    return &user_store_.queue[static_cast<size_t>(user_store_.queue_index)];
  }
  return nullptr;
}

int PlaybackController::sleep_remaining_secs() const {
  if (sleep_minutes_ <= 0 || sleep_end_unix_ <= 0) return 0;
  int64_t diff = sleep_end_unix_ - unix_now();
  return diff > 0 ? static_cast<int>(diff) : 0;
}

void PlaybackController::play_list(const std::vector<TrackItem>& tracks, int start_index) {
  std::vector<TrackItem> playable;
  playable.reserve(std::min(tracks.size(), UserStore::kMaxQueue));
  int target_idx = 0;
  for (size_t i = 0; i < tracks.size() && playable.size() < UserStore::kMaxQueue; ++i) {
    if (tracks[i].kind == "playlist" || tracks[i].kind == "podcast_feed") continue;
    if (static_cast<int>(i) == start_index) target_idx = static_cast<int>(playable.size());
    playable.push_back(tracks[i]);
  }
  if (playable.empty()) {
    if (on_toast_) on_toast_(tr_u8("当前列表为空", "Queue is empty"), false);
    return;
  }
  // 必须在覆盖队列之前保存上一首的真实进度，避免把 A 的进度误写到新曲目 B
  save_current_progress(true);
  stop_engine_audio();

  user_store_.queue = std::move(playable);
  user_store_.queue_index = std::clamp(target_idx, 0, static_cast<int>(user_store_.queue.size()) - 1);
  user_store_.queue_time = 0.0;
  play_index(user_store_.queue_index);
}

bool PlaybackController::play_insert_next(const TrackItem& track) {
  if (user_store_.queue.empty()) {
    play_list({track}, 0);
    return true;
  }
  save_current_progress(true);
  std::string key = track.canonical_key();
  if (const auto* cur = current_track(); cur && cur->canonical_key() == key) {
    if (!is_playing()) play();
    return false;
  }
  stop_engine_audio();
  for (int i = static_cast<int>(user_store_.queue.size()) - 1; i >= 0; --i) {
    if (user_store_.queue[static_cast<size_t>(i)].canonical_key() == key) {
      user_store_.queue.erase(user_store_.queue.begin() + i);
      if (i < user_store_.queue_index) user_store_.queue_index--;
    }
  }
  int insert_at = std::clamp(user_store_.queue_index + 1, 0,
                             static_cast<int>(user_store_.queue.size()));
  user_store_.queue.insert(user_store_.queue.begin() + insert_at, track);
  user_store_.queue_index = insert_at;
  user_store_.queue_time = 0.0;
  play_index(insert_at);
  return true;
}

bool PlaybackController::enqueue_next(const TrackItem& track) {
  std::string key = track.canonical_key();
  if (user_store_.queue.empty()) {
    user_store_.queue.push_back(track);
    user_store_.queue_index = 0;
    user_store_.save_queue();
    if (on_toast_) on_toast_(std::string(tr_u8("已加入队列：", "Added to queue: ")) + track.title, false);
    if (on_change_) on_change_();
    return true;
  }
  if (const auto* cur = current_track(); cur && cur->canonical_key() == key) {
    if (on_toast_) on_toast_(std::string(tr_u8("当前正在播放：", "Now playing: ")) + track.title, false);
    return false;
  }
  for (int i = static_cast<int>(user_store_.queue.size()) - 1; i >= 0; --i) {
    if (user_store_.queue[static_cast<size_t>(i)].canonical_key() == key) {
      user_store_.queue.erase(user_store_.queue.begin() + i);
      if (i < user_store_.queue_index) user_store_.queue_index--;
    }
  }
  int insert_at = std::clamp(user_store_.queue_index + 1, 0,
                             static_cast<int>(user_store_.queue.size()));
  user_store_.queue.insert(user_store_.queue.begin() + insert_at, track);
  user_store_.save_queue();
  if (on_toast_) on_toast_(std::string(tr_u8("下一首播放：", "Playing next: ")) + track.title, false);
  if (on_change_) on_change_();
  return true;
}

void PlaybackController::remove_from_queue(int idx) {
  if (idx < 0 || idx >= static_cast<int>(user_store_.queue.size())) return;
  bool removing_current = (idx == user_store_.queue_index);
  if (removing_current) {
    save_current_progress(true);
    stop_engine_audio();
  }
  user_store_.queue.erase(user_store_.queue.begin() + idx);
  if (user_store_.queue.empty()) {
    clear_queue();
    return;
  }
  if (idx < user_store_.queue_index) {
    user_store_.queue_index--;
    user_store_.save_queue();
    if (on_change_) on_change_();
  } else if (removing_current) {
    user_store_.queue_time = 0.0;
    int target = std::clamp(idx, 0, static_cast<int>(user_store_.queue.size()) - 1);
    play_index(target);
  } else {
    user_store_.save_queue();
    if (on_change_) on_change_();
  }
}

void PlaybackController::shuffle_queue() {
  if (user_store_.queue.size() < 2) return;
  TrackItem cur;
  bool has_cur = false;
  if (user_store_.queue_index >= 0 &&
      user_store_.queue_index < static_cast<int>(user_store_.queue.size())) {
    cur = user_store_.queue[static_cast<size_t>(user_store_.queue_index)];
    user_store_.queue.erase(user_store_.queue.begin() + user_store_.queue_index);
    has_cur = true;
  }
  for (int i = static_cast<int>(user_store_.queue.size()) - 1; i > 0; --i) {
    int j = random_index(i + 1);
    std::swap(user_store_.queue[static_cast<size_t>(i)],
              user_store_.queue[static_cast<size_t>(j)]);
  }
  if (has_cur) {
    user_store_.queue.insert(user_store_.queue.begin(), std::move(cur));
    user_store_.queue_index = 0;
  }
  user_store_.save_queue();
  if (on_toast_) on_toast_(tr_u8("已随机打乱播放队列", "Queue shuffled"), false);
  if (on_change_) on_change_();
}

void PlaybackController::clear_queue() {
  // 递增 play_seq_ 使所有在途的慢取链（A/B）回调作废，不可复播
  ++play_seq_;
  save_current_progress(true);
  stop_engine_audio();

  user_store_.queue.clear();
  user_store_.queue_index = -1;
  user_store_.queue_time = 0.0;
  user_store_.save_queue();
  active_cover_.clear();
  lyrics_.clear();
  active_lyric_idx_ = -1;
  smtc_.update_track(nullptr, false);
  if (on_change_) on_change_();
}

void PlaybackController::on_queue_replaced() {
  ++play_seq_;
  stop_engine_audio();
  if (user_store_.volume > 0.001) last_non_zero_vol_ = user_store_.volume;
  if (engine_) {
    engine_->SetVolume(user_store_.volume);
    engine_->SetMuted(user_store_.muted() ? TRUE : FALSE);
  }
  const auto* track = current_track();
  active_cover_ = track ? track->pic : std::string{};
  lyrics_.clear();
  active_lyric_idx_ = -1;
  smtc_.update_track(track, false, active_cover_);
  if (on_change_) on_change_();
}

void PlaybackController::play_index(int idx, bool allow_queue_resume) {
  if (idx < 0 || idx >= static_cast<int>(user_store_.queue.size())) return;

  // 1. 先保存旧曲目进度并递增代际、立即停止旧音频（确保 APE/坏文件切换时旧音立刻停止）
  save_current_progress(true);
  double resume_from_queue = (allow_queue_resume && user_store_.queue_index == idx) ? user_store_.queue_time : 0.0;
  ++play_seq_;
  uint32_t seq = play_seq_;
  stop_engine_audio();

  user_store_.queue_index = idx;
  user_store_.queue_time = 0.0;
  user_store_.save_queue();

  TrackItem track = user_store_.queue[static_cast<size_t>(idx)];
  active_cover_ = track.pic;
  lyrics_.clear();
  active_lyric_idx_ = -1;
  retry_stage_ = 0;
  used_quality_fallback_ = false;

  if (!engine_) {
    smtc_.update_track(&track, false, active_cover_);
    if (on_toast_) on_toast_(std::string(tr_u8("音频引擎未就绪，无法播放：", "Audio engine not ready: ")) + track.title, true);
    if (on_change_) on_change_();
    return;
  }

  if (track.is_ape()) {
    smtc_.update_track(&track, false, active_cover_);
    if (on_toast_) on_toast_(std::string(tr_u8("Windows 系统媒体引擎暂不支持 APE 格式：", "Windows Media Foundation does not support APE: ")) + track.title, true);
    if (on_change_) on_change_();
    return;
  }

  is_buffering_ = true;
  if (track.kind != "radio") {
    auto it = user_store_.progress.find(track.canonical_key());
    bool finished = (it != user_store_.progress.end() && it->second.played);
    if (it != user_store_.progress.end() && !finished && it->second.position > 5.0) {
      pending_resume_ = it->second.position;
    } else if (!finished && resume_from_queue > 5.0) {
      pending_resume_ = resume_from_queue;
    }
  }

  smtc_.update_track(&track, true, active_cover_);
  buffering_since_ = unix_now();
  if (on_change_) on_change_();

  AudioQuality q = user_store_.quality;
  bool use_proxy = user_store_.force_proxy;
  TrackItem next_track;
  bool has_next = peek_next_online_track(idx, next_track);
  auto g = gate_;
  g->active_workers.fetch_add(1);
  std::thread([g, seq, track, q, use_proxy, next_track, has_next]() {
    struct Guard {
      std::shared_ptr<WorkerGate> gate;
      ~Guard() {
        int rem = gate->active_workers.fetch_sub(1) - 1;
        if (rem == 0) {
          std::lock_guard<std::mutex> lk(gate->mu);
          gate->cv.notify_all();
        }
      }
    } guard{g};

    if (!g->alive.load()) return;
    MuzikoClient cli;
    auto* rp = new ResolvePayload{seq, false, "", ""};
    rp->ok = cli.resolve_playback_uri(track, q, rp->uri, rp->err, false, use_proxy, has_next ? &next_track : nullptr);
    HWND target = g->alive.load() ? g->hwnd.load() : nullptr;
    if (!target || !PostMessageW(target, WM_APP_RESOLVE_RESULT, 0, reinterpret_cast<LPARAM>(rp))) {
      delete rp;
      return;
    }

    if (g->alive.load() && track.pic.empty() && track.kind != "radio" && track.kind != "podcast") {
      std::string pic_url, pic_err;
      if (cli.fetch_pic(track, pic_url, pic_err) && !pic_url.empty() && g->alive.load()) {
        auto* sp = new StringPayload{seq, std::move(pic_url)};
        HWND h = g->hwnd.load();
        if (!h || !PostMessageW(h, WM_APP_PIC_RESULT, 0, reinterpret_cast<LPARAM>(sp))) {
          delete sp;
        }
      }
    }

    if (g->alive.load() && track.kind != "radio" && track.kind != "podcast") {
      std::vector<LyricLine> lines;
      std::string lrc_err;
      if (cli.fetch_lyric(track, lines, lrc_err) && !lines.empty() && g->alive.load()) {
        auto* lp = new LyricLinesPayload{seq, std::move(lines)};
        HWND h = g->hwnd.load();
        if (!h || !PostMessageW(h, WM_APP_LYRIC_RESULT, 0, reinterpret_cast<LPARAM>(lp))) {
          delete lp;
        }
      }
    }
  }).detach();
}

bool PlaybackController::peek_next_online_track(int idx, TrackItem& out) const {
  int qlen = static_cast<int>(user_store_.queue.size());
  if (qlen < 2 || user_store_.play_mode == PlayMode::Single || user_store_.play_mode == PlayMode::Shuffle) return false;
  int nidx = idx + 1 < qlen ? idx + 1 : (user_store_.play_mode == PlayMode::List ? 0 : -1);
  if (nidx < 0 || nidx >= qlen) return false;
  const auto& nt = user_store_.queue[static_cast<size_t>(nidx)];
  if (nt.kind != "online" || nt.source.empty() || nt.rid.empty()) return false;
  out = nt;
  return true;
}

void PlaybackController::start_engine_uri(const std::string& uri, const TrackItem& track) {
  if (!engine_) return;
  std::wstring wuri = utf8_to_wide(uri);
  is_proxied_ = wuri.find(L"/net/") != std::wstring::npos;
  BSTR bstr = SysAllocString(wuri.c_str());
  if (!bstr) return;
  if (gate_) gate_->source_gen.fetch_add(1, std::memory_order_acq_rel);
  HRESULT hr = engine_->SetSource(bstr);
  SysFreeString(bstr);
  if (FAILED(hr)) {
    handle_failure(play_seq_, tr_u8("媒体引擎拒绝加载该音频地址", "Media engine rejected audio URL"));
    return;
  }
  playing_track_key_ = track.canonical_key();
  playing_track_kind_ = track.kind;
  position_ = 0.0;
  duration_ = 0.0;
  engine_->SetVolume(user_store_.volume);
  engine_->SetMuted(user_store_.muted() ? TRUE : FALSE);
  double rate = (track.kind == "radio") ? 1.0 : current_speed();
  engine_->SetDefaultPlaybackRate(rate);
  engine_->SetPlaybackRate(rate);
  engine_->Play();
  is_playing_ = true;
  buffering_since_ = unix_now();
  smtc_.update_playback_state(true);
  if (on_change_) on_change_();
}

void PlaybackController::play() {
  const TrackItem* cur = current_track();
  if (!cur) {
    if (!user_store_.queue.empty()) play_index(0);
    return;
  }
  if (playing_track_key_ != cur->canonical_key()) {
    play_index(user_store_.queue_index, true);
    return;
  }
  if (engine_) {
    engine_->Play();
    is_playing_ = true;
    smtc_.update_playback_state(true);
    if (on_change_) on_change_();
  }
}

void PlaybackController::pause() {
  if (is_buffering_) {
    ++play_seq_;
    is_buffering_ = false;
  }
  buffering_since_ = 0;
  if (engine_) engine_->Pause();
  is_playing_ = false;
  save_current_progress(true);
  smtc_.update_playback_state(false);
  if (on_change_) on_change_();
}

void PlaybackController::toggle_play() {
  if (is_playing_ || is_buffering_) pause();
  else play();
}

void PlaybackController::stop() {
  ++play_seq_;
  save_current_progress(true);
  stop_engine_audio();
  smtc_.update_playback_state(false, true);
  if (on_change_) on_change_();
}

void PlaybackController::play_previous() {
  if (user_store_.queue.empty()) return;
  if (const auto* ct = current_track(); ct && ct->kind != "radio" && position_ > 5.0) {
    seek(0.0);
    return;
  }
  int len = static_cast<int>(user_store_.queue.size());
  int cur = std::clamp(user_store_.queue_index, 0, len - 1);
  if (user_store_.play_mode == PlayMode::Shuffle && len > 1) {
    int r = cur;
    while (r == cur) r = random_index(len);
    play_index(r);
    return;
  }
  play_index((cur + len - 1) % len);
}

void PlaybackController::play_next(bool auto_ended) {
  if (user_store_.queue.empty()) return;
  int len = static_cast<int>(user_store_.queue.size());
  int cur = std::clamp(user_store_.queue_index, 0, len - 1);
  if (auto_ended && user_store_.play_mode == PlayMode::Single) {
    seek(0.0);
    play();
    return;
  }
  if (user_store_.play_mode == PlayMode::Shuffle && len > 1) {
    int r = cur;
    while (r == cur) r = random_index(len);
    play_index(r);
    return;
  }
  if (auto_ended && user_store_.play_mode == PlayMode::Order) {
    if (cur + 1 < len) play_index(cur + 1);
    else pause();
    return;
  }
  play_index((cur + 1) % len);
}

void PlaybackController::seek(double sec) {
  if (!engine_) return;
  if (auto cur = current_track(); cur && cur->kind == "radio") return;
  double target = std::max(0.0, sec);
  if (duration_ > 0.0) target = std::min(target, duration_);
  engine_->SetCurrentTime(target);
  position_ = target;
  if (on_change_) on_change_();
}

PlayMode PlaybackController::cycle_play_mode() {
  user_store_.play_mode = play_mode_next(user_store_.play_mode);
  user_store_.save();
  if (on_toast_) on_toast_(play_mode_label(user_store_.play_mode), false);
  if (on_change_) on_change_();
  return user_store_.play_mode;
}

double PlaybackController::cycle_speed() {
  if (const TrackItem* cur = current_track(); cur && cur->kind == "radio") {
    return 1.0;
  }
  user_store_.speed_idx = (user_store_.speed_idx + 1) % 4;
  double spd = current_speed();
  user_store_.save();
  if (engine_ && playing_track_kind_ != "radio") {
    engine_->SetDefaultPlaybackRate(spd);
    engine_->SetPlaybackRate(spd);
  }
  if (on_toast_) on_toast_(std::string(tr_u8("倍速 ", "Speed ")) + format_speed_label(spd), false);
  if (on_change_) on_change_();
  return spd;
}

void PlaybackController::set_quality(AudioQuality q) {
  user_store_.quality = q;
  user_store_.save();
  if (on_toast_) on_toast_(std::string(tr_u8("音质已切换：", "Quality: ")) + quality_label(q), false);
  if (on_change_) on_change_();
}

void PlaybackController::set_volume(double vol) {
  double clamped = std::clamp(vol, 0.0, 1.0);
  if (std::abs(user_store_.volume - clamped) < 0.001) return;
  user_store_.volume = clamped;
  if (clamped > 0.001) last_non_zero_vol_ = clamped;
  volume_dirty_since_ = unix_now();
  if (engine_) {
    engine_->SetVolume(user_store_.volume);
    engine_->SetMuted(user_store_.muted() ? TRUE : FALSE);
  }
  if (on_change_) on_change_();
}

void PlaybackController::toggle_mute() {
  if (user_store_.muted()) {
    user_store_.volume = last_non_zero_vol_ > 0.05 ? last_non_zero_vol_ : 0.85;
  } else {
    last_non_zero_vol_ = user_store_.volume;
    user_store_.volume = 0.0;
  }
  volume_dirty_since_ = 0;
  user_store_.save();
  if (engine_) {
    engine_->SetVolume(user_store_.volume);
    engine_->SetMuted(user_store_.muted() ? TRUE : FALSE);
  }
  if (on_change_) on_change_();
}

void PlaybackController::cycle_sleep_timer() {
  int cur_idx = 0;
  for (int i = 0; i < 4; ++i) {
    if (kSleepSteps[i] == sleep_minutes_) {
      cur_idx = i;
      break;
    }
  }
  sleep_minutes_ = kSleepSteps[(cur_idx + 1) % 4];
  if (sleep_minutes_ > 0) {
    sleep_end_unix_ = unix_now() + static_cast<int64_t>(sleep_minutes_) * 60;
    if (on_toast_) on_toast_(std::to_string(sleep_minutes_) + tr_u8(" 分钟后自动暂停", " min sleep timer"), false);
  } else {
    sleep_end_unix_ = 0;
    if (on_toast_) on_toast_(tr_u8("已关闭睡眠定时", "Sleep timer off"), false);
  }
  if (on_change_) on_change_();
}

bool PlaybackController::toggle_favorite(const TrackItem& track) {
  bool added = (track.kind == "radio")
                   ? user_store_.toggle_radio_sub(track)
                   : user_store_.toggle_favorite(track);
  if (on_toast_) {
    const bool is_rad = (track.kind == "radio");
    on_toast_(added
                  ? (std::string(is_rad ? tr_u8("已收藏电台：", "Favorited: ") : tr_u8("已收藏：", "Favorited: ")) + track.title)
                  : (is_rad ? tr_u8("已取消收藏电台", "Unfavorited") : tr_u8("已取消收藏", "Removed favorite")),
              false);
  }
  if (on_change_) on_change_();
  return added;
}

void PlaybackController::save_current_progress(bool force) {
  if (force && volume_dirty_since_ > 0) {
    volume_dirty_since_ = 0;
    user_store_.save();
  }
  // 严格按 playing_track_key_ 归属保存，绝不写入新切换的曲目
  if (playing_track_key_.empty() || playing_track_kind_ == "radio" || position_ < 0.0) return;
  int64_t now = unix_now();
  if (!force && now - last_progress_save_ < 8) return;
  last_progress_save_ = now;
  user_store_.queue_time = position_;
  if (position_ >= 3.0 && (playing_track_kind_ == "podcast" || duration_ >= 600.0)) {
    user_store_.save_progress(playing_track_key_, position_, duration_);
  }
  if (force) user_store_.save_queue();
}

void PlaybackController::tick() {
  if (volume_dirty_since_ > 0 && unix_now() - volume_dirty_since_ >= 1) {
    volume_dirty_since_ = 0;
    user_store_.save();
  }
  if (sleep_minutes_ > 0 && sleep_remaining_secs() <= 0) {
    sleep_minutes_ = 0;
    sleep_end_unix_ = 0;
    pause();
    if (on_toast_) on_toast_(tr_u8("睡眠定时已到，已自动暂停", "Sleep timer ended, paused"), false);
  }
  const auto* cur_t = current_track();
  int64_t stall_limit = (cur_t && (cur_t->kind == "podcast" || cur_t->kind == "radio")) ? 30 : 12;
  if (is_buffering_ && buffering_since_ > 0 &&
      unix_now() - buffering_since_ >= stall_limit) {
    buffering_since_ = 0;
    handle_failure(play_seq_, tr_u8("音频流缓冲超时", "Audio stream buffer timeout"));
    return;
  }
  if (!engine_ || !is_playing_ || playing_track_key_.empty()) return;

  double t = engine_->GetCurrentTime();
  if (std::isfinite(t) && t >= 0.0) position_ = t;
  double d = engine_->GetDuration();
  if (std::isfinite(d) && d > 0.0) duration_ = d;

  if (pending_resume_ > 5.0 && duration_ > 0.0) {
    double target = pending_resume_;
    pending_resume_ = 0.0;
    if (target < duration_ - 5.0) {
      seek(target);
      if (on_toast_) on_toast_(std::string(tr_u8("已续播至 ", "Resumed at ")) + format_time(target), false);
    }
  }

  if (!lyrics_.empty()) {
    int new_idx = -1;
    for (int i = 0; i < static_cast<int>(lyrics_.size()); ++i) {
      if (lyrics_[static_cast<size_t>(i)].time_sec <= position_ + 0.25) new_idx = i;
      else break;
    }
    active_lyric_idx_ = new_idx;
  }

  save_current_progress(false);
  if (on_change_) on_change_();
}

void PlaybackController::on_media_event(DWORD mf_event, uint32_t source_gen) {
  if (!engine_ || playing_track_key_.empty()) return;
  if (gate_ && source_gen != gate_->source_gen.load(std::memory_order_acquire)) return;
  switch (mf_event) {
    case MF_MEDIA_ENGINE_EVENT_LOADEDMETADATA: {
      double rate = (playing_track_kind_ == "radio") ? 1.0 : current_speed();
      engine_->SetDefaultPlaybackRate(rate);
      engine_->SetPlaybackRate(rate);
      break;
    }
    case MF_MEDIA_ENGINE_EVENT_PLAYING:
      is_playing_ = true;
      is_buffering_ = false;
      buffering_since_ = 0;
      consec_errors_ = 0;
      engine_->SetPlaybackRate((playing_track_kind_ == "radio") ? 1.0 : current_speed());
      if (recorded_history_gen_ != play_seq_) {
        recorded_history_gen_ = play_seq_;
        if (auto cur = current_track(); cur && cur->canonical_key() == playing_track_key_) {
          user_store_.record_history(*cur);
        }
      }
      smtc_.update_playback_state(true);
      if (on_change_) on_change_();
      break;
    case MF_MEDIA_ENGINE_EVENT_WAITING:
    case MF_MEDIA_ENGINE_EVENT_STALLED:
      is_buffering_ = true;
      if (buffering_since_ == 0) buffering_since_ = unix_now();
      if (on_change_) on_change_();
      break;
    case MF_MEDIA_ENGINE_EVENT_ENDED:
      buffering_since_ = 0;
      if (playing_track_kind_ == "radio") {
        handle_failure(play_seq_, tr_u8("直播流中断", "Live stream interrupted"));
        break;
      }
      if (duration_ > 20.0 && position_ > 1.0 &&
          position_ < duration_ - 10.0 && position_ < duration_ * 0.95) {
        handle_failure(play_seq_, tr_u8("音频流提前中断", "Audio stream ended early"));
        break;
      }
      save_current_progress(true);
      user_store_.queue_time = 0.0;
      play_next(true);
      break;
    case MF_MEDIA_ENGINE_EVENT_ERROR:
      buffering_since_ = 0;
      handle_failure(play_seq_, tr_u8("音频流解码或文件读取失败", "Audio decode or file read failed"));
      break;
    default:
      break;
  }
}

void PlaybackController::on_resolve_result(uint32_t seq, bool ok, const std::string& uri,
                                           const std::string& err) {
  if (seq != play_seq_) return;
  auto cur = current_track();
  if (!cur) return;
  if (ok && !uri.empty()) {
    start_engine_uri(uri, *cur);
  } else {
    handle_failure(seq, err.empty() ? std::string(tr_u8("播放地址解析失败", "Failed to resolve playback URL")) : err);
  }
}

void PlaybackController::on_lyric_result(uint32_t seq, std::vector<LyricLine> lines) {
  if (seq != play_seq_) return;
  lyrics_ = std::move(lines);
  active_lyric_idx_ = -1;
  if (on_change_) on_change_();
}

void PlaybackController::on_pic_result(uint32_t seq, const std::string& pic_url) {
  if (seq != play_seq_) return;
  active_cover_ = pic_url;
  if (auto cur = current_track()) smtc_.update_track(cur, is_playing_, active_cover_);
  if (on_change_) on_change_();
}

void PlaybackController::handle_failure(uint32_t seq, const std::string& msg) {
  if (seq != play_seq_) return;
  buffering_since_ = 0;
  auto cur = current_track();
  if (!cur) {
    stop_engine_audio();
    return;
  }
  if (cur->kind != "radio" && position_ > 5.0 && pending_resume_ <= 0.0) {
    pending_resume_ = position_;
  }
  playing_track_key_.clear();
  if (gate_) gate_->source_gen.fetch_add(1, std::memory_order_acq_rel);
  if (engine_) {
    engine_->Pause();
    engine_->SetSource(nullptr);
  }
  is_playing_ = false;

  auto dispatch_retry = [this](TrackItem cp, AudioQuality q, bool fresh, bool proxy) {
    uint32_t next_seq = ++play_seq_;
    buffering_since_ = unix_now();
    auto g = gate_;
    g->active_workers.fetch_add(1);
    std::thread([g, seq = next_seq, cp = std::move(cp), q, fresh, proxy]() {
      struct Guard {
        std::shared_ptr<WorkerGate> gate;
        ~Guard() {
          int rem = gate->active_workers.fetch_sub(1) - 1;
          if (rem == 0) {
            std::lock_guard<std::mutex> lk(gate->mu);
            gate->cv.notify_all();
          }
        }
      } guard{g};
      if (!g->alive.load()) return;
      MuzikoClient cli;
      auto* rp = new ResolvePayload{seq, false, "", ""};
      rp->ok = cli.resolve_playback_uri(cp, q, rp->uri, rp->err, fresh, proxy);
      HWND h = g->alive.load() ? g->hwnd.load() : nullptr;
      if (!h || !PostMessageW(h, WM_APP_RESOLVE_RESULT, 0, reinterpret_cast<LPARAM>(rp))) {
        delete rp;
      }
    }).detach();
  };

  // 两级回退：在线曲目先刷新直链（stage 1），非本地曲目再切代理重试（stage 2）
  if (cur->kind != "library") {
    if (retry_stage_ == 0 && cur->kind == "online") {
      retry_stage_ = 1;
      is_buffering_ = true;
      dispatch_retry(*cur, user_store_.quality, true, user_store_.force_proxy);
      return;
    }
    if (retry_stage_ < 2 && !user_store_.force_proxy) {
      retry_stage_ = 2;
      is_buffering_ = true;
      AudioQuality q = (user_store_.quality == AudioQuality::Lossless) ? AudioQuality::High : user_store_.quality;
      dispatch_retry(*cur, q, true, true);
      return;
    }
  }

  if (!used_quality_fallback_ && cur->kind == "online" &&
      user_store_.quality != AudioQuality::Standard) {
    used_quality_fallback_ = true;
    is_buffering_ = true;
    dispatch_retry(*cur, AudioQuality::Standard, true, true);
    return;
  }

  // 明确停止旧音频并上报错误；本地坏文件/电台/单曲不静默跳歌，确保失败可观测
  stop_engine_audio();
  consec_errors_++;
  smtc_.update_playback_state(false);
  if (on_change_) on_change_();

  if (cur->kind == "library" || cur->kind == "radio" || user_store_.queue.size() <= 1 ||
      consec_errors_ >= 3) {
    if (on_toast_) on_toast_(std::string(tr_u8("播放失败：", "Playback failed: ")) + msg + tr_u8("（", " (") + cur->title + tr_u8("）", ")"), true);
  } else {
    if (on_toast_) on_toast_(std::string(tr_u8("播放失败（", "Playback failed (")) + msg + tr_u8("），自动切换下一首", "), skipping to next"), true);
    play_next(false);
  }
}

}  // namespace muziko
