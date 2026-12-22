#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <netioapi.h>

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

constexpr DWORD kMfEventSmtcSeek = 0x7FFF0001u;

int random_index(int bound) {
  if (bound <= 1) return 0;
  thread_local std::mt19937 rng(std::random_device{}());
  return std::uniform_int_distribution<int>(0, bound - 1)(rng);
}

int pick_other_index(int cur, int len) {
  int r = cur;
  while (r == cur) r = random_index(len);
  return r;
}

int64_t unix_now() {
  return std::chrono::duration_cast<std::chrono::seconds>(
             std::chrono::system_clock::now().time_since_epoch()).count();
}

bool is_network_track(const TrackItem* t) { return t && t->kind != "library"; }

void apply_engine_volume(IMFMediaEngine* engine, const UserStore& store) {
  if (!engine) return;
  engine->SetVolume(store.volume);
  engine->SetMuted(store.muted() ? TRUE : FALSE);
}

int insert_next_in_queue(UserStore& store, const TrackItem& track) {
  std::string key = track.canonical_key();
  for (int i = static_cast<int>(store.queue.size()) - 1; i >= 0; --i) {
    if (store.queue[static_cast<size_t>(i)].canonical_key() == key) {
      store.queue.erase(store.queue.begin() + i);
      if (i < store.queue_index) store.queue_index--;
    }
  }
  int insert_at = std::clamp(store.queue_index + 1, 0, static_cast<int>(store.queue.size()));
  store.queue.insert(store.queue.begin() + insert_at, track);
  return insert_at;
}

template <typename Payload, typename... Args>
bool post_payload(const std::shared_ptr<PlaybackController::WorkerGate>& g, UINT msg, Args&&... args) {
  HWND h = g->alive.load() ? g->hwnd.load() : nullptr;
  if (!h) return false;
  auto* p = new Payload{std::forward<Args>(args)...};
  if (!PostMessageW(h, msg, 0, reinterpret_cast<LPARAM>(p))) { delete p; return false; }
  return true;
}

uint64_t fnv1a_mix(uint64_t h, const void* data, size_t len) {
  const auto* p = static_cast<const uint8_t*>(data);
  for (size_t i = 0; i < len; ++i) h = (h ^ p[i]) * 1099511628211ULL;
  return h;
}

bool is_usable_unicast(const IP_ADAPTER_UNICAST_ADDRESS* ua) {
  if (!ua || !ua->Address.lpSockaddr) return false;
  const sockaddr* sa = ua->Address.lpSockaddr;
  if (sa->sa_family == AF_INET) {
    uint32_t ip = ntohl(reinterpret_cast<const sockaddr_in*>(sa)->sin_addr.s_addr);
    return ip != 0 && (ip >> 24) != 127 && (ip & 0xFFFF0000u) != 0xA9FE0000u;
  }
  if (sa->sa_family == AF_INET6) {
    const auto& a6 = reinterpret_cast<const sockaddr_in6*>(sa)->sin6_addr;
    return !IN6_IS_ADDR_LOOPBACK(&a6) && !IN6_IS_ADDR_LINKLOCAL(&a6);
  }
  return false;
}

void probe_network_state(bool& satisfied, uint64_t& sig) {
  ULONG sz = 16384, flags = GAA_FLAG_INCLUDE_GATEWAYS | GAA_FLAG_SKIP_ANYCAST |
                            GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER;
  std::vector<uint8_t> buf(sz);
  ULONG rc = GetAdaptersAddresses(AF_UNSPEC, flags, nullptr, reinterpret_cast<PIP_ADAPTER_ADDRESSES>(buf.data()), &sz);
  if (rc == ERROR_BUFFER_OVERFLOW) {
    buf.resize(sz);
    rc = GetAdaptersAddresses(AF_UNSPEC, flags, nullptr, reinterpret_cast<PIP_ADAPTER_ADDRESSES>(buf.data()), &sz);
  }
  if (rc != NO_ERROR) { satisfied = true; sig = 0; return; }
  bool any_up = false;
  uint64_t h = 14695981039346656037ULL;
  for (auto* a = reinterpret_cast<PIP_ADAPTER_ADDRESSES>(buf.data()); a; a = a->Next) {
    if (a->OperStatus != IfOperStatusUp || a->IfType == IF_TYPE_SOFTWARE_LOOPBACK || !a->FirstUnicastAddress) continue;
    bool usable = (a->FirstGatewayAddress != nullptr);
    for (auto* ua = a->FirstUnicastAddress; !usable && ua; ua = ua->Next) usable = is_usable_unicast(ua);
    if (!usable) continue;
    any_up = true;
    h = fnv1a_mix(fnv1a_mix(h, &a->IfType, sizeof(a->IfType)), &a->IfIndex, sizeof(a->IfIndex));
    for (auto* ua = a->FirstUnicastAddress; ua; ua = ua->Next) {
      if (ua->Address.lpSockaddr && ua->Address.iSockaddrLength > 0) {
        h = fnv1a_mix(h, ua->Address.lpSockaddr, static_cast<size_t>(ua->Address.iSockaddrLength));
      }
    }
  }
  satisfied = any_up;
  sig = any_up ? (h == 0 ? 1ULL : h) : 0ULL;
}

void post_net_change(PVOID ctx) {
  auto* gate = static_cast<PlaybackController::WorkerGate*>(ctx);
  if (gate && gate->alive.load()) {
    if (HWND target = gate->hwnd.load()) PostMessageW(target, WM_APP_NETWORK_CHANGE, 0, 0);
  }
}
VOID NETIOAPI_API_ ip_iface_change_cb(PVOID ctx, PMIB_IPINTERFACE_ROW, MIB_NOTIFICATION_TYPE) { post_net_change(ctx); }
VOID NETIOAPI_API_ unicast_addr_change_cb(PVOID ctx, PMIB_UNICASTIPADDRESS_ROW, MIB_NOTIFICATION_TYPE) { post_net_change(ctx); }

class EngineNotify final : public IMFMediaEngineNotify {
 public:
  explicit EngineNotify(std::shared_ptr<PlaybackController::WorkerGate> gate) : gate_(std::move(gate)) {}
  STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, IID_IMFMediaEngineNotify)) {
      *ppv = static_cast<IMFMediaEngineNotify*>(this); AddRef(); return S_OK;
    }
    *ppv = nullptr; return E_NOINTERFACE;
  }
  STDMETHODIMP_(ULONG) AddRef() override { return static_cast<ULONG>(InterlockedIncrement(&ref_)); }
  STDMETHODIMP_(ULONG) Release() override {
    LONG left = InterlockedDecrement(&ref_); if (left == 0) delete this; return static_cast<ULONG>(left);
  }
  STDMETHODIMP EventNotify(DWORD event, DWORD_PTR, DWORD) override {
    if (gate_ && gate_->alive.load()) {
      if (HWND h = gate_->hwnd.load()) {
        PostMessageW(h, WM_APP_PLAYBACK_EVENT, static_cast<WPARAM>(event),
                     static_cast<LPARAM>(gate_->source_gen.load(std::memory_order_acquire)));
      }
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

void PlaybackController::configure(HWND hwnd, StateChangedCb on_change, ToastCb on_toast) {
  hwnd_ = hwnd;
  gate_->alive.store(true); gate_->hwnd.store(hwnd);
  on_change_ = std::move(on_change); on_toast_ = std::move(on_toast);
  last_non_zero_vol_ = user_store_.volume > 0.01 ? user_store_.volume : 0.85;
}

bool PlaybackController::ensure_init() {
  if (engine_) return true;
  if (!hwnd_) return false;
  HWND hwnd = hwnd_;
  if (!mf_started_) { if (FAILED(MFStartup(MF_VERSION))) return false; mf_started_ = true; }

  Microsoft::WRL::ComPtr<IMFMediaEngineClassFactory> factory;
  Microsoft::WRL::ComPtr<IMFAttributes> attrs;
  if (FAILED(CoCreateInstance(CLSID_MFMediaEngineClassFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(factory.GetAddressOf()))) ||
      FAILED(MFCreateAttributes(attrs.GetAddressOf(), 2))) { shutdown(); return false; }
  Microsoft::WRL::ComPtr<IMFMediaEngineNotify> notify;
  notify.Attach(new EngineNotify(gate_));
  attrs->SetUnknown(MF_MEDIA_ENGINE_CALLBACK, notify.Get());
  attrs->SetUINT32(MF_MEDIA_ENGINE_AUDIO_CATEGORY, AudioCategory_Media);
  if (FAILED(factory->CreateInstance(MF_MEDIA_ENGINE_AUDIOONLY, attrs.Get(), engine_.GetAddressOf()))) { shutdown(); return false; }
  apply_engine_volume(engine_.Get(), user_store_);

  auto g = gate_;
  auto post_cmd = [g](WPARAM cmd) {
    return [g, cmd]() { if (g->alive.load()) if (HWND h = g->hwnd.load()) PostMessageW(h, WM_COMMAND, cmd, 0); };
  };
  smtc_.init(hwnd, post_cmd(4001), post_cmd(4002), post_cmd(4003), post_cmd(4004), post_cmd(4005),
      [g](double sec) {
        if (!g->alive.load()) return;
        if (!std::isfinite(sec) || sec < 0.0) sec = 0.0;
        g->pending_smtc_seek_ms.store(static_cast<int64_t>(std::llround(sec * 1000.0)), std::memory_order_release);
        g->has_pending_smtc_seek.store(true, std::memory_order_release);
        if (HWND h = g->hwnd.load()) {
          PostMessageW(h, WM_APP_PLAYBACK_EVENT, static_cast<WPARAM>(kMfEventSmtcSeek),
                       static_cast<LPARAM>(g->source_gen.load(std::memory_order_acquire)));
        }
      });
  start_network_monitor();
  return true;
}

void PlaybackController::shutdown() {
  ++play_seq_;
  pending_resolve_seq_ = offline_debounce_seq_ = 0;
  pending_resolve_until_ms_ = offline_debounce_until_ms_ = 0;
  resolve_in_flight_ = false;
  save_current_progress(true);
  if (gate_) { gate_->source_gen.fetch_add(1, std::memory_order_acq_rel); gate_->alive.store(false); gate_->hwnd.store(nullptr); }
  stop_network_monitor();
  smtc_.shutdown();
  if (engine_) { engine_->Pause(); engine_->SetSource(nullptr); engine_->Shutdown(); engine_.Reset(); }
  if (gate_) {
    std::unique_lock<std::mutex> lock(gate_->mu);
    gate_->cv.wait_for(lock, std::chrono::milliseconds(800), [this] { return gate_->active_workers.load() == 0; });
  }
  if (mf_started_) { MFShutdown(); mf_started_ = false; }
  is_playing_ = is_buffering_ = false;
  playing_track_key_.clear(); playing_track_kind_.clear();
  hwnd_ = nullptr;
}

void PlaybackController::stop_engine_audio() {
  if (gate_) gate_->source_gen.fetch_add(1, std::memory_order_acq_rel);
  if (engine_) { engine_->Pause(); engine_->SetSource(nullptr); }
  is_playing_ = is_buffering_ = is_proxied_ = resolve_in_flight_ = stall_extended_ = false;
  position_ = duration_ = pending_resume_ = stall_start_buffered_ = 0.0;
  buffering_since_ = 0; loaded_network_sig_ = 0;
  playing_track_key_.clear(); playing_track_kind_.clear();
}

const TrackItem* PlaybackController::current_track() const {
  return (user_store_.queue_index >= 0 && user_store_.queue_index < static_cast<int>(user_store_.queue.size()))
             ? &user_store_.queue[static_cast<size_t>(user_store_.queue_index)] : nullptr;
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
  if (playable.empty()) { if (on_toast_) on_toast_(tr_u8("当前列表为空", "Queue is empty"), false); return; }
  save_current_progress(true);
  stop_engine_audio();
  user_store_.queue = std::move(playable);
  user_store_.queue_index = std::clamp(target_idx, 0, static_cast<int>(user_store_.queue.size()) - 1);
  user_store_.queue_time = 0.0;
  play_index(user_store_.queue_index);
}

bool PlaybackController::play_insert_next(const TrackItem& track) {
  if (user_store_.queue.empty()) { play_list({track}, 0); return true; }
  save_current_progress(true);
  if (const auto* cur = current_track(); cur && cur->canonical_key() == track.canonical_key()) {
    if (!is_playing()) play();
    return false;
  }
  stop_engine_audio();
  int insert_at = insert_next_in_queue(user_store_, track);
  user_store_.queue_index = insert_at; user_store_.queue_time = 0.0;
  play_index(insert_at);
  return true;
}

bool PlaybackController::enqueue_next(const TrackItem& track) {
  if (user_store_.queue.empty()) {
    user_store_.queue.push_back(track); user_store_.queue_index = 0; user_store_.save_queue();
    if (on_toast_) on_toast_(std::string(tr_u8("已加入队列：", "Added to queue: ")) + track.title, false);
    if (on_change_) on_change_();
    return true;
  }
  if (const auto* cur = current_track(); cur && cur->canonical_key() == track.canonical_key()) {
    if (on_toast_) on_toast_(std::string(tr_u8("当前正在播放：", "Now playing: ")) + track.title, false);
    return false;
  }
  insert_next_in_queue(user_store_, track);
  user_store_.save_queue();
  if (on_toast_) on_toast_(std::string(tr_u8("下一首播放：", "Playing next: ")) + track.title, false);
  if (on_change_) on_change_();
  return true;
}

void PlaybackController::remove_from_queue(int idx) {
  if (idx < 0 || idx >= static_cast<int>(user_store_.queue.size())) return;
  bool removing_current = (idx == user_store_.queue_index);
  if (removing_current) { save_current_progress(true); stop_engine_audio(); }
  user_store_.queue.erase(user_store_.queue.begin() + idx);
  if (user_store_.queue.empty()) { clear_queue(); return; }
  if (removing_current) {
    user_store_.queue_time = 0.0;
    play_index(std::clamp(idx, 0, static_cast<int>(user_store_.queue.size()) - 1));
    return;
  }
  if (idx < user_store_.queue_index) user_store_.queue_index--;
  user_store_.save_queue();
  if (on_change_) on_change_();
}

bool PlaybackController::move_queue_item(int from_idx, int to_idx) {
  int n = static_cast<int>(user_store_.queue.size());
  if (from_idx < 0 || from_idx >= n) return false;
  to_idx = std::clamp(to_idx, 0, n - 1);
  if (from_idx == to_idx) return false;
  TrackItem item = std::move(user_store_.queue[static_cast<size_t>(from_idx)]);
  user_store_.queue.erase(user_store_.queue.begin() + from_idx);
  user_store_.queue.insert(user_store_.queue.begin() + to_idx, std::move(item));
  int qi = user_store_.queue_index;
  if (qi == from_idx) user_store_.queue_index = to_idx;
  else if (from_idx < qi && to_idx >= qi) user_store_.queue_index = qi - 1;
  else if (from_idx > qi && to_idx <= qi) user_store_.queue_index = qi + 1;
  shuffle_next_idx_ = -1;
  user_store_.save_queue();
  if (on_change_) on_change_();
  return true;
}

void PlaybackController::shuffle_queue() {
  if (user_store_.queue.size() < 2) return;
  TrackItem cur;
  bool has_cur = (user_store_.queue_index >= 0 && user_store_.queue_index < static_cast<int>(user_store_.queue.size()));
  if (has_cur) {
    cur = user_store_.queue[static_cast<size_t>(user_store_.queue_index)];
    user_store_.queue.erase(user_store_.queue.begin() + user_store_.queue_index);
  }
  for (int i = static_cast<int>(user_store_.queue.size()) - 1; i > 0; --i) {
    std::swap(user_store_.queue[static_cast<size_t>(i)], user_store_.queue[static_cast<size_t>(random_index(i + 1))]);
  }
  if (has_cur) { user_store_.queue.insert(user_store_.queue.begin(), std::move(cur)); user_store_.queue_index = 0; }
  user_store_.save_queue();
  if (on_toast_) on_toast_(tr_u8("已随机打乱待播队列", "Queue shuffled"), false);
  if (on_change_) on_change_();
}

void PlaybackController::clear_queue() {
  save_current_progress(true);
  user_store_.queue.clear(); user_store_.queue_index = -1; user_store_.queue_time = 0.0;
  user_store_.save_queue();
  on_queue_replaced();
}

void PlaybackController::on_queue_replaced() {
  ++play_seq_;
  pending_resolve_seq_ = offline_debounce_seq_ = 0;
  pending_resolve_until_ms_ = offline_debounce_until_ms_ = 0;
  pending_resume_ = 0.0;
  user_wants_to_play_ = waiting_for_network_recovery_ = false;
  shuffle_next_idx_ = -1;
  stop_engine_audio();
  if (user_store_.volume > 0.001) last_non_zero_vol_ = user_store_.volume;
  apply_engine_volume(engine_.Get(), user_store_);
  const auto* track = current_track();
  active_cover_ = track ? track->pic : std::string{};
  lyrics_.clear(); active_lyric_idx_ = -1;
  smtc_.update_track(track, false, active_cover_);
  sync_smtc_timeline(true);
  if (on_change_) on_change_();
}

void PlaybackController::play_index(int idx, bool allow_queue_resume) {
  if (idx < 0 || idx >= static_cast<int>(user_store_.queue.size())) return;
  save_current_progress(true);
  double resume_from_queue = (allow_queue_resume && user_store_.queue_index == idx) ? user_store_.queue_time : 0.0;
  uint32_t seq = ++play_seq_;
  pending_resolve_seq_ = offline_debounce_seq_ = 0;
  pending_resolve_until_ms_ = offline_debounce_until_ms_ = 0;
  pending_resume_ = 0.0;
  stop_engine_audio();

  user_store_.queue_index = idx; user_store_.queue_time = 0.0; user_store_.save_queue();
  int qlen = static_cast<int>(user_store_.queue.size());
  shuffle_next_idx_ = (user_store_.play_mode == PlayMode::Shuffle && qlen >= 2) ? pick_other_index(idx, qlen) : -1;

  TrackItem track = user_store_.queue[static_cast<size_t>(idx)];
  active_cover_ = track.pic; lyrics_.clear(); active_lyric_idx_ = -1;
  retry_stage_ = 0; used_quality_fallback_ = false;
  user_wants_to_play_ = true; waiting_for_network_recovery_ = false;

  auto fail_early = [&](const std::string& msg) {
    user_wants_to_play_ = false;
    smtc_.update_track(&track, false, active_cover_);
    sync_smtc_timeline(true);
    if (on_toast_) on_toast_(msg, true);
    if (on_change_) on_change_();
  };
  if (!ensure_init()) { fail_early(std::string(tr_u8("音频引擎未就绪，无法播放：", "Audio engine not ready: ")) + track.title); return; }
  if (track.is_ape()) {
    fail_early(std::string(tr_u8("Windows 系统媒体引擎暂不支持 APE 格式：", "Windows Media Foundation does not support APE: ")) + track.title);
    return;
  }

  if (track.kind != "radio") {
    auto it = user_store_.progress.find(track.canonical_key());
    bool finished = (it != user_store_.progress.end() && it->second.played);
    if (it != user_store_.progress.end() && !finished && it->second.position > 3.0) pending_resume_ = it->second.position;
    else if (!finished && resume_from_queue > 3.0) pending_resume_ = resume_from_queue;
  }
  if (!is_network_satisfied_ && is_network_track(&track)) {
    smtc_.update_track(&track, false, active_cover_);
    sync_smtc_timeline(true);
    pause_for_offline(tr_u8("当前无网络连接，恢复后将自动续播", "No network connection, will resume when online"));
    return;
  }

  is_buffering_ = true;
  smtc_.update_track(&track, true, active_cover_);
  sync_smtc_timeline(true);
  if (on_change_) on_change_();

  uint64_t now_ms = GetTickCount64();
  bool rapid = (last_switch_ms_ != 0 && now_ms >= last_switch_ms_ && (now_ms - last_switch_ms_) < 350);
  last_switch_ms_ = now_ms;
  if (rapid && track.kind != "library") { pending_resolve_seq_ = seq; pending_resolve_until_ms_ = now_ms + 320; return; }
  dispatch_track_resolve(seq, track, 0, false, false);
}

void PlaybackController::dispatch_track_resolve(uint32_t seq, const TrackItem& track, int retry_stage,
                                                bool fresh, bool proxy, AudioQuality quality_override,
                                                bool use_quality_override) {
  resolve_in_flight_ = true;
  arm_stall_timer(&track);
  AudioQuality q = use_quality_override ? quality_override : user_store_.quality;
  bool use_proxy = proxy || user_store_.force_proxy;
  TrackItem next_track;
  bool has_next = (retry_stage == 0) && peek_next_online_track(user_store_.queue_index, next_track);
  auto g = gate_;
  g->active_workers.fetch_add(1);
  std::thread([g, seq, track, q, fresh, use_proxy, next_track, has_next]() {
    struct Guard {
      std::shared_ptr<WorkerGate> gate;
      ~Guard() { if (gate->active_workers.fetch_sub(1) == 1) { std::lock_guard<std::mutex> lk(gate->mu); gate->cv.notify_all(); } }
    } guard{g};
    if (!g->alive.load()) return;
    MuzikoClient cli;
    std::string uri, err;
    bool ok = cli.resolve_playback_uri(track, q, uri, err, fresh, use_proxy, has_next ? &next_track : nullptr);
    if (!post_payload<ResolvePayload>(g, WM_APP_RESOLVE_RESULT, seq, ok, std::move(uri), std::move(err))) return;
    if (track.kind == "radio" || track.kind == "podcast") return;

    if (g->alive.load() && track.pic.empty()) {
      std::string pic_url, pic_err;
      if (cli.fetch_pic(track, pic_url, pic_err) && !pic_url.empty()) {
        post_payload<StringPayload>(g, WM_APP_PIC_RESULT, seq, std::move(pic_url));
      }
    }
    if (g->alive.load()) {
      std::vector<LyricLine> lines; std::string lrc_err;
      if (cli.fetch_lyric(track, lines, lrc_err) && !lines.empty()) {
        post_payload<LyricLinesPayload>(g, WM_APP_LYRIC_RESULT, seq, std::move(lines));
      }
    }
  }).detach();
}

bool PlaybackController::peek_next_online_track(int idx, TrackItem& out) const {
  int qlen = static_cast<int>(user_store_.queue.size());
  if (qlen < 2 || user_store_.play_mode == PlayMode::Single) return false;
  int nidx = (user_store_.play_mode == PlayMode::Shuffle)
                 ? ((shuffle_next_idx_ >= 0 && shuffle_next_idx_ < qlen && shuffle_next_idx_ != idx) ? shuffle_next_idx_ : -1)
                 : ((idx + 1 < qlen) ? (idx + 1) : (user_store_.play_mode == PlayMode::List ? 0 : -1));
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
  if (FAILED(hr)) { handle_failure(play_seq_, tr_u8("媒体引擎拒绝加载该音频地址", "Media engine rejected audio URL")); return; }
  playing_track_key_ = track.canonical_key(); playing_track_kind_ = track.kind;
  position_ = duration_ = 0.0;
  apply_engine_volume(engine_.Get(), user_store_);
  double rate = (track.kind == "radio") ? 1.0 : current_speed();
  engine_->SetDefaultPlaybackRate(rate); engine_->SetPlaybackRate(rate); engine_->Play();
  is_playing_ = true; loaded_network_sig_ = network_sig_;
  arm_stall_timer(&track);
  smtc_.update_playback_state(true);
  sync_smtc_timeline(true);
  if (on_change_) on_change_();
}

void PlaybackController::play() {
  const TrackItem* cur = current_track();
  if (!cur) { if (!user_store_.queue.empty()) play_index(0); return; }
  user_wants_to_play_ = true; waiting_for_network_recovery_ = false;
  if (!is_network_satisfied_ && is_network_track(cur)) {
    pause_for_offline(tr_u8("当前无网络连接，恢复后将自动续播", "No network connection, will resume when online"));
    return;
  }
  bool net_switched = is_network_track(cur) && loaded_network_sig_ != 0 && network_sig_ != 0 && loaded_network_sig_ != network_sig_;
  if (playing_track_key_ != cur->canonical_key() || net_switched) {
    if (playing_track_key_ == cur->canonical_key() && cur->kind != "radio" && position_ > 2.0) user_store_.queue_time = position_;
    play_index(user_store_.queue_index, true);
    return;
  }
  if (ensure_init()) {
    engine_->Play(); is_playing_ = true;
    smtc_.update_playback_state(true); sync_smtc_timeline(true);
    if (on_change_) on_change_();
  }
}

void PlaybackController::pause() {
  user_wants_to_play_ = waiting_for_network_recovery_ = false;
  pending_resolve_seq_ = offline_debounce_seq_ = 0;
  pending_resolve_until_ms_ = offline_debounce_until_ms_ = 0;
  if (is_buffering_) { ++play_seq_; resolve_in_flight_ = is_buffering_ = false; }
  buffering_since_ = 0;
  if (engine_) engine_->Pause();
  is_playing_ = false;
  save_current_progress(true);
  smtc_.update_playback_state(false); sync_smtc_timeline(true);
  if (on_change_) on_change_();
}

void PlaybackController::toggle_play() {
  if (is_playing_ || is_buffering_ || user_wants_to_play_) pause(); else play();
}

void PlaybackController::stop() {
  ++play_seq_;
  user_wants_to_play_ = waiting_for_network_recovery_ = false;
  pending_resolve_seq_ = offline_debounce_seq_ = 0;
  pending_resolve_until_ms_ = offline_debounce_until_ms_ = 0;
  save_current_progress(true);
  stop_engine_audio();
  smtc_.update_playback_state(false, true); sync_smtc_timeline(true);
  if (on_change_) on_change_();
}

void PlaybackController::play_previous() {
  if (user_store_.queue.empty()) return;
  if (const auto* ct = current_track(); ct && ct->kind != "radio" && position_ > 5.0) { seek(0.0); return; }
  int len = static_cast<int>(user_store_.queue.size());
  int cur = std::clamp(user_store_.queue_index, 0, len - 1);
  play_index((user_store_.play_mode == PlayMode::Shuffle && len > 1) ? pick_other_index(cur, len) : (cur + len - 1) % len);
}

void PlaybackController::play_next(bool auto_ended) {
  if (user_store_.queue.empty()) return;
  int len = static_cast<int>(user_store_.queue.size());
  int cur = std::clamp(user_store_.queue_index, 0, len - 1);
  if (auto_ended && user_store_.play_mode == PlayMode::Single) { seek(0.0); play(); return; }
  if (user_store_.play_mode == PlayMode::Shuffle && len > 1) {
    int r = (shuffle_next_idx_ >= 0 && shuffle_next_idx_ < len && shuffle_next_idx_ != cur) ? shuffle_next_idx_ : pick_other_index(cur, len);
    play_index(r);
    return;
  }
  if (auto_ended && user_store_.play_mode == PlayMode::Order) {
    if (cur + 1 < len) play_index(cur + 1); else pause();
    return;
  }
  play_index((cur + 1) % len);
}

void PlaybackController::seek(double sec) {
  if (!engine_) return;
  if (auto cur = current_track(); cur && cur->kind == "radio") return;
  double target = std::max(0.0, sec);
  if (duration_ > 0.0) target = std::min(target, duration_);
  if (FAILED(engine_->SetCurrentTime(target))) return;
  pending_resume_ = 0.0;
  position_ = target;
  sync_smtc_timeline(true);
  if (on_change_) on_change_();
}

PlayMode PlaybackController::cycle_play_mode() {
  user_store_.play_mode = play_mode_next(user_store_.play_mode);
  shuffle_next_idx_ = -1; user_store_.save();
  if (on_toast_) on_toast_(play_mode_label(user_store_.play_mode), false);
  if (on_change_) on_change_();
  return user_store_.play_mode;
}

double PlaybackController::cycle_speed() {
  if (const TrackItem* cur = current_track(); cur && cur->kind == "radio") return 1.0;
  user_store_.speed_idx = (user_store_.speed_idx + 1) % 4;
  double spd = current_speed();
  user_store_.save();
  if (engine_ && playing_track_kind_ != "radio") { engine_->SetDefaultPlaybackRate(spd); if (is_playing_) engine_->SetPlaybackRate(spd); }
  if (on_toast_) on_toast_(std::string(tr_u8("倍速 ", "Speed ")) + format_speed_label(spd), false);
  if (on_change_) on_change_();
  return spd;
}

void PlaybackController::set_quality(AudioQuality q) {
  user_store_.quality = q; user_store_.save();
  if (on_toast_) on_toast_(std::string(tr_u8("音质已切换：", "Quality: ")) + quality_label(q), false);
  if (on_change_) on_change_();
}

void PlaybackController::set_volume(double vol) {
  double clamped = std::clamp(vol, 0.0, 1.0);
  if (std::abs(user_store_.volume - clamped) < 0.001) return;
  user_store_.volume = clamped;
  if (clamped > 0.001) last_non_zero_vol_ = clamped;
  volume_dirty_since_ = unix_now();
  apply_engine_volume(engine_.Get(), user_store_);
  if (on_change_) on_change_();
}

void PlaybackController::toggle_mute() {
  if (user_store_.muted()) user_store_.volume = last_non_zero_vol_ > 0.05 ? last_non_zero_vol_ : 0.85;
  else { last_non_zero_vol_ = user_store_.volume; user_store_.volume = 0.0; }
  volume_dirty_since_ = 0; user_store_.save();
  apply_engine_volume(engine_.Get(), user_store_);
  if (on_change_) on_change_();
}

void PlaybackController::cycle_sleep_timer() {
  int cur_idx = 0;
  for (int i = 0; i < 4; ++i) if (kSleepSteps[i] == sleep_minutes_) { cur_idx = i; break; }
  sleep_minutes_ = kSleepSteps[(cur_idx + 1) % 4];
  sleep_end_unix_ = sleep_minutes_ > 0 ? unix_now() + static_cast<int64_t>(sleep_minutes_) * 60 : 0;
  if (on_toast_) {
    on_toast_(sleep_minutes_ > 0 ? (is_zh() ? (std::to_string(sleep_minutes_) + " 分钟后自动暂停")
                                            : ("Pause in " + std::to_string(sleep_minutes_) + " min"))
                                 : std::string(tr_u8("已关闭睡眠定时", "Sleep timer off")), false);
  }
  if (on_change_) on_change_();
}

bool PlaybackController::toggle_favorite(const TrackItem& track) {
  const bool is_rad = (track.kind == "radio");
  bool added = is_rad ? user_store_.toggle_radio_sub(track) : user_store_.toggle_favorite(track);
  if (on_toast_) {
    on_toast_(added ? (std::string(is_rad ? tr_u8("已收藏电台：", "Favorited: ") : tr_u8("已收藏：", "Favorited: ")) + track.title)
                    : (is_rad ? tr_u8("已取消收藏电台", "Unfavorited") : tr_u8("已取消收藏", "Removed favorite")), false);
  }
  if (on_change_) on_change_();
  return added;
}

void PlaybackController::save_current_progress(bool force) {
  if (force && volume_dirty_since_ > 0) { volume_dirty_since_ = 0; user_store_.save(); }
  if (playing_track_key_.empty() || playing_track_kind_ == "radio" || position_ < 0.0) return;
  int64_t now = unix_now();
  if (!force && now - last_progress_save_ < 8) return;
  last_progress_save_ = now; user_store_.queue_time = position_;
  if (playing_track_kind_ == "podcast" || duration_ >= 600.0) {
    user_store_.save_progress(playing_track_key_, position_, duration_);
  }
  if (force) user_store_.save_queue();
}

void PlaybackController::sync_smtc_timeline(bool force) {
  uint64_t now_ms = GetTickCount64();
  if (!force && last_smtc_timeline_ms_ != 0 && now_ms >= last_smtc_timeline_ms_ && (now_ms - last_smtc_timeline_ms_) < 5000) return;
  last_smtc_timeline_ms_ = now_ms;
  const TrackItem* cur = current_track();
  if (!cur) { smtc_.update_timeline(0.0, 0.0, false); return; }
  smtc_.update_timeline(position_, duration_, cur->kind == "radio" || playing_track_kind_ == "radio");
}

void PlaybackController::tick() {
  if (volume_dirty_since_ > 0 && unix_now() - volume_dirty_since_ >= 1) { volume_dirty_since_ = 0; user_store_.save(); }
  if (sleep_minutes_ > 0 && sleep_remaining_secs() <= 0) {
    sleep_minutes_ = 0; sleep_end_unix_ = 0; pause();
    if (on_toast_) on_toast_(tr_u8("睡眠定时已到，已自动暂停", "Sleep timer ended, playback paused"), false);
  }
  uint64_t now_ms = GetTickCount64();
  if (pending_resolve_seq_ != 0 && now_ms >= pending_resolve_until_ms_) {
    uint32_t pseq = pending_resolve_seq_;
    pending_resolve_seq_ = 0; pending_resolve_until_ms_ = 0;
    if (pseq == play_seq_ && user_wants_to_play_) {
      if (const TrackItem* cur = current_track()) {
        if (!is_network_satisfied_ && is_network_track(cur)) {
          pause_for_offline(tr_u8("当前无网络连接，恢复后将自动续播", "No network connection, will resume when online"));
          return;
        }
        dispatch_track_resolve(pseq, *cur, 0, false, false);
      }
    }
  }
  if (offline_debounce_until_ms_ > 0 && now_ms >= offline_debounce_until_ms_) {
    offline_debounce_until_ms_ = 0;
    if (play_seq_ == offline_debounce_seq_ && !is_network_satisfied_ && user_wants_to_play_ && is_network_track(current_track())) {
      pause_for_offline(tr_u8("网络连接已断开，恢复后将自动续播", "Network disconnected, will resume when back online"));
      return;
    }
  }
  if (is_buffering_ && buffering_since_ > 0 && unix_now() - buffering_since_ >= stall_limit_secs_) {
    if (!stall_extended_ && !resolve_in_flight_) {
      if (double cur_buf = get_buffered_end(); cur_buf > stall_start_buffered_ + 0.5) {
        stall_extended_ = true; buffering_since_ = unix_now(); stall_limit_secs_ = 8; stall_start_buffered_ = cur_buf;
        return;
      }
    }
    buffering_since_ = 0;
    handle_failure(play_seq_, tr_u8("音频流缓冲超时", "Audio stream buffer timeout"));
    return;
  }
  if (!engine_ || !is_playing_ || playing_track_key_.empty()) return;

  if (double t = engine_->GetCurrentTime(); std::isfinite(t) && t >= 0.0) position_ = t;
  double prev_dur = duration_;
  if (double d = engine_->GetDuration(); std::isfinite(d) && d > 0.0) duration_ = d;

  if (!lyrics_.empty()) {
    int new_idx = -1;
    for (int i = 0; i < static_cast<int>(lyrics_.size()); ++i) {
      if (lyrics_[static_cast<size_t>(i)].time_sec <= position_ + 0.25) new_idx = i; else break;
    }
    active_lyric_idx_ = new_idx;
  }
  save_current_progress(false);
  sync_smtc_timeline(prev_dur <= 0.0 && duration_ > 0.0);
  if (on_change_) on_change_();
}

void PlaybackController::on_media_event(DWORD mf_event, uint32_t source_gen) {
  if (mf_event == kMfEventSmtcSeek) {
    if (gate_ && gate_->has_pending_smtc_seek.exchange(false, std::memory_order_acq_rel) &&
        source_gen == gate_->source_gen.load(std::memory_order_acquire)) {
      seek(static_cast<double>(gate_->pending_smtc_seek_ms.load(std::memory_order_acquire)) / 1000.0);
    }
    return;
  }
  if (!engine_ || playing_track_key_.empty()) return;
  if (gate_ && source_gen != gate_->source_gen.load(std::memory_order_acquire)) return;

  auto try_resume = [this]() {
    if (pending_resume_ <= 2.0) return;
    if (is_playing_ && position_ > 3.0) { pending_resume_ = 0.0; return; }
    if (duration_ <= 0.0) return;
    const double target = pending_resume_;
    if (target >= duration_ - 2.0) { pending_resume_ = 0.0; return; }
    seek(target);
  };
  switch (mf_event) {
    case MF_MEDIA_ENGINE_EVENT_LOADEDMETADATA: {
      double rate = (playing_track_kind_ == "radio") ? 1.0 : current_speed();
      engine_->SetDefaultPlaybackRate(rate); engine_->SetPlaybackRate(rate);
      if (double d = engine_->GetDuration(); std::isfinite(d) && d > 0.0) duration_ = d;
      try_resume();
      sync_smtc_timeline(true);
      break;
    }
    case MF_MEDIA_ENGINE_EVENT_DURATIONCHANGE:
      if (double d = engine_->GetDuration(); std::isfinite(d) && d > 0.0) { duration_ = d; try_resume(); sync_smtc_timeline(true); }
      break;
    case MF_MEDIA_ENGINE_EVENT_PLAYING:
      if (!user_wants_to_play_) { engine_->Pause(); break; }
      is_playing_ = true; is_buffering_ = stall_extended_ = false;
      buffering_since_ = 0; stall_start_buffered_ = 0.0; consec_errors_ = 0;
      engine_->SetPlaybackRate((playing_track_kind_ == "radio") ? 1.0 : current_speed());
      if (duration_ <= 0.0) if (double d = engine_->GetDuration(); std::isfinite(d) && d > 0.0) duration_ = d;
      try_resume(); if (duration_ > 0.0) pending_resume_ = 0.0;
      if (recorded_history_gen_ != play_seq_) {
        recorded_history_gen_ = play_seq_;
        if (auto cur = current_track(); cur && cur->canonical_key() == playing_track_key_) user_store_.record_history(*cur);
      }
      smtc_.update_playback_state(true); sync_smtc_timeline(true);
      if (on_change_) on_change_();
      break;
    case MF_MEDIA_ENGINE_EVENT_WAITING:
    case MF_MEDIA_ENGINE_EVENT_STALLED:
      if (!user_wants_to_play_) break;
      is_buffering_ = true;
      if (buffering_since_ == 0) arm_stall_timer(current_track());
      if (on_change_) on_change_();
      break;
    case MF_MEDIA_ENGINE_EVENT_ENDED:
      if (!user_wants_to_play_) break;
      buffering_since_ = 0;
      if (playing_track_kind_ == "radio") { handle_failure(play_seq_, tr_u8("直播流中断", "Live stream interrupted")); break; }
      if (duration_ > 20.0 && position_ > 1.0 && position_ < duration_ - 10.0 && position_ < duration_ * 0.95) {
        handle_failure(play_seq_, tr_u8("音频流提前中断", "Stream ended prematurely")); break;
      }
      save_current_progress(true); user_store_.queue_time = 0.0; play_next(true);
      break;
    case MF_MEDIA_ENGINE_EVENT_ERROR:
      if (!user_wants_to_play_) { playing_track_key_.clear(); break; }
      buffering_since_ = 0;
      handle_failure(play_seq_, tr_u8("音频流解码或文件读取失败", "Audio decode or file read failed"));
      break;
    default: break;
  }
}

void PlaybackController::on_resolve_result(uint32_t seq, bool ok, const std::string& uri, const std::string& err) {
  if (seq != play_seq_ || !user_wants_to_play_) return;
  resolve_in_flight_ = false;
  auto cur = current_track();
  if (!cur) return;
  if (ok && !uri.empty()) start_engine_uri(uri, *cur);
  else handle_failure(seq, err.empty() ? std::string(tr_u8("未获取到播放地址", "Failed to resolve playback URL")) : err);
}

void PlaybackController::on_lyric_result(uint32_t seq, std::vector<LyricLine> lines) {
  if (seq != play_seq_) return;
  lyrics_ = std::move(lines); active_lyric_idx_ = -1;
  if (on_change_) on_change_();
}

void PlaybackController::on_pic_result(uint32_t seq, const std::string& pic_url) {
  if (seq != play_seq_) return;
  active_cover_ = pic_url;
  if (auto cur = current_track()) smtc_.update_track(cur, is_playing_, active_cover_);
  if (on_change_) on_change_();
}

void PlaybackController::handle_failure(uint32_t seq, const std::string& msg) {
  if (seq != play_seq_ || !user_wants_to_play_) return;
  buffering_since_ = 0; resolve_in_flight_ = false;
  auto cur = current_track();
  if (!cur) { stop_engine_audio(); return; }
  if (!is_network_satisfied_ && is_network_track(cur)) {
    pause_for_offline(tr_u8("网络连接已断开，恢复后将自动续播", "Network disconnected, will resume when back online"));
    return;
  }
  if (cur->kind != "radio" && position_ > 3.0 && pending_resume_ <= 0.0) pending_resume_ = position_;
  playing_track_key_.clear();
  if (gate_) gate_->source_gen.fetch_add(1, std::memory_order_acq_rel);
  if (engine_) { engine_->Pause(); engine_->SetSource(nullptr); }
  is_playing_ = false;

  auto dispatch_retry = [this](const TrackItem& cp, AudioQuality q, bool fresh, bool proxy, bool use_q_override) {
    is_buffering_ = true;
    dispatch_track_resolve(++play_seq_, cp, retry_stage_, fresh, proxy, q, use_q_override);
  };
  if (cur->kind != "library") {
    if (retry_stage_ == 0 && cur->kind == "online") {
      retry_stage_ = 1;
      if (on_toast_) on_toast_(tr_u8("播放失败，正在重新获取直链…", "Playback failed, refreshing URL…"), false);
      dispatch_retry(*cur, user_store_.quality, true, user_store_.force_proxy, false); return;
    }
    if (retry_stage_ < 2 && !user_store_.force_proxy) {
      retry_stage_ = 2;
      AudioQuality q = (cur->kind == "online" && user_store_.quality == AudioQuality::Lossless) ? AudioQuality::High : user_store_.quality;
      if (on_toast_) on_toast_(q != user_store_.quality ? tr_u8("直连受限，正在切换代理并临时降为高品…", "Direct failed, retrying via proxy (High)…") : tr_u8("直连受限，正在切换代理重试…", "Direct stream failed, retrying via proxy…"), false);
      dispatch_retry(*cur, q, true, true, true); return;
    }
  }
  if (!used_quality_fallback_ && cur->kind == "online" && user_store_.quality != AudioQuality::Standard) {
    used_quality_fallback_ = true;
    if (on_toast_) on_toast_(tr_u8("当前音质暂不可播，正在降为标准音质重试…", "Current quality unavailable, retrying in Standard…"), false);
    dispatch_retry(*cur, AudioQuality::Standard, true, true, true); return;
  }

  stop_engine_audio();
  user_wants_to_play_ = false; consec_errors_++;
  smtc_.update_playback_state(false); sync_smtc_timeline(true);
  if (on_change_) on_change_();

  int qlen = static_cast<int>(user_store_.queue.size());
  int target = -1;
  const int index = user_store_.queue_index;
  const auto mode = user_store_.play_mode;
  if (qlen > 1 && consec_errors_ < 3 && cur->kind != "radio" && mode != PlayMode::Single) {
    if (mode == PlayMode::Shuffle) {
      if (cur->kind == "podcast") {
        int count = 0;
        for (int i = 0; i < qlen; ++i) {
          if (i != index && user_store_.queue[i].kind == "podcast" && random_index(++count) == 0) target = i;
        }
      } else {
        target = pick_other_index(index, qlen);
      }
    } else {
      int next = (index + 1) % qlen;
      if ((next != 0 || mode != PlayMode::Order) &&
          (cur->kind != "podcast" || user_store_.queue[next].kind == "podcast")) target = next;
    }
  }
  if (target < 0) {
    consec_errors_ = 0;
    if (on_toast_) on_toast_(std::string(tr_u8("播放失败：", "Playback failed: ")) + msg + tr_u8("（", " (") + cur->title + tr_u8("）", ")"), true);
  } else {
    if (on_toast_) on_toast_(std::string(tr_u8("播放失败（", "Playback failed (")) + msg + tr_u8("），自动切换下一首", "), skipping to next"), true);
    play_index(target);
  }
}

double PlaybackController::get_buffered_end() const {
  if (!engine_) return 0.0;
  Microsoft::WRL::ComPtr<IMFMediaTimeRange> range;
  if (FAILED(engine_->GetBuffered(range.GetAddressOf())) || !range) return 0.0;
  DWORD len = range->GetLength();
  double end_sec = 0.0;
  return (len > 0 && SUCCEEDED(range->GetEnd(len - 1, &end_sec)) && std::isfinite(end_sec) && end_sec > 0.0) ? end_sec : 0.0;
}

void PlaybackController::arm_stall_timer(const TrackItem* track) {
  buffering_since_ = unix_now();
  stall_limit_secs_ = (track && (track->kind == "podcast" || track->kind == "radio")) ? 30 : 12;
  stall_start_buffered_ = get_buffered_end();
  stall_extended_ = false;
}

void PlaybackController::start_network_monitor() {
  probe_network_state(is_network_satisfied_, network_sig_);
  if (!net_iface_notify_) {
    HANDLE h = nullptr;
    if (NotifyIpInterfaceChange(AF_UNSPEC, &ip_iface_change_cb, gate_.get(), FALSE, &h) == NO_ERROR) net_iface_notify_ = h;
  }
  if (!net_addr_notify_) {
    HANDLE h = nullptr;
    if (NotifyUnicastIpAddressChange(AF_UNSPEC, &unicast_addr_change_cb, gate_.get(), FALSE, &h) == NO_ERROR) net_addr_notify_ = h;
  }
}

void PlaybackController::stop_network_monitor() {
  if (net_iface_notify_) { CancelMibChangeNotify2(net_iface_notify_); net_iface_notify_ = nullptr; }
  if (net_addr_notify_) { CancelMibChangeNotify2(net_addr_notify_); net_addr_notify_ = nullptr; }
}

void PlaybackController::pause_for_offline(const std::string& msg) {
  waiting_for_network_recovery_ = true;
  pending_resolve_seq_ = offline_debounce_seq_ = 0;
  pending_resolve_until_ms_ = offline_debounce_until_ms_ = 0;
  ++play_seq_;
  resolve_in_flight_ = is_buffering_ = is_playing_ = false;
  buffering_since_ = 0;
  if (engine_) engine_->Pause();
  save_current_progress(true);
  smtc_.update_playback_state(false); sync_smtc_timeline(true);
  if (on_toast_) on_toast_(msg, true);
  if (on_change_) on_change_();
}

void PlaybackController::on_network_change() {
  bool satisfied = true; uint64_t sig = 0;
  probe_network_state(satisfied, sig);
  bool was_satisfied = is_network_satisfied_; uint64_t prev_sig = network_sig_;
  is_network_satisfied_ = satisfied; network_sig_ = sig;
  if (satisfied) { offline_debounce_until_ms_ = 0; offline_debounce_seq_ = 0; }

  const TrackItem* track = current_track();
  if (!is_network_track(track) || !user_wants_to_play_) return;
  if (!satisfied) {
    if (offline_debounce_until_ms_ == 0) { offline_debounce_until_ms_ = GetTickCount64() + 1500; offline_debounce_seq_ = play_seq_; }
    return;
  }

  double resume_pos = (track->kind == "radio") ? 0.0 : std::max(position_, pending_resume_);
  bool need_reload = false;
  if (waiting_for_network_recovery_) {
    waiting_for_network_recovery_ = false; consec_errors_ = 0;
    if (on_toast_) on_toast_(tr_u8("网络已恢复，正在续播…", "Network restored, resuming playback…"), false);
    if (resume_pos > 2.0) user_store_.queue_time = resume_pos;
    need_reload = true;
  } else if (was_satisfied && prev_sig != 0 && prev_sig != sig && !resolve_in_flight_ && pending_resolve_seq_ == 0) {
    uint64_t now_ms = GetTickCount64();
    if ((!is_playing_ || is_buffering_) && now_ms - last_net_refresh_ms_ > 1500) { last_net_refresh_ms_ = now_ms; need_reload = true; }
  }
  if (!need_reload) return;

  TrackItem cp = *track;
  uint32_t seq = ++play_seq_;
  stop_engine_audio();
  if (resume_pos > 2.0) pending_resume_ = resume_pos;
  retry_stage_ = 1; is_buffering_ = true;
  smtc_.update_track(&cp, true, active_cover_);
  if (on_change_) on_change_();
  dispatch_track_resolve(seq, cp, 1, true, user_store_.force_proxy);
}

}  // namespace muziko
