  const hdrEl = document.querySelector('header');
  if ('scrollRestoration' in history) history.scrollRestoration = 'manual';
  const tabScroll = {};
  function switchTab(tabName, persist = true) {
    closeRegionPopover();
    const closedSheet = !!($('sheetBackdrop') && $('sheetBackdrop').classList.contains('open'));
    if (closedSheet) closeSheet();
    const prevTab = state.activeTab, sameTab = prevTab === tabName;
    if (sameTab) {
      if (!closedSheet && persist && window.scrollY > 4) window.scrollTo({ top: 0, behavior: 'smooth' });
      return;
    }
    if (prevTab) tabScroll[prevTab] = overlayLocked ? overlayScrollY : window.scrollY;
    document.querySelector('header .load-hint')?.remove();
    state.activeTab = tabName;
    document.documentElement.removeAttribute('data-boot-tab');
    if (persist) { try { saveLocalValue('tab', tabName); } catch (_) {} }
    document.querySelectorAll('.tab-btn').forEach((btn) => btn.classList.toggle('active', btn.dataset.tab === tabName));
    document.querySelectorAll('.panel').forEach((p) => { const on = p.id === 'panel-' + tabName; p.classList.toggle('active', on); p.classList.toggle('panel-anim', on && !!prevTab); });
    document.querySelector('header .load-hint')?.remove();
    const activePanel = $('panel-' + tabName);
    syncHeaderBar((tabName === 'library' && libraryScanning) || !!activePanel?.querySelector('[data-loading]'));

    if (document.activeElement?.closest?.('.field-wrap')) document.activeElement.blur();
    if (overlayLocked) overlayScrollY = tabScroll[tabName] || 0; else window.scrollTo(0, tabScroll[tabName] || 0);
    if (tabName === 'library') {
      if (dlState.running) void refreshLocal(beginLocalView(true), true);
      else if (!localView || (!localView.ready && !initialLocalRequest)) void ensureLocalView();
      else if (localView.sort !== state.sort) applyLocalSort();
    }
    if (tabName === 'online') void ensureBoardsLoaded();
    if (tabName === 'radio') {
      if (!feedIsRemote('radio', state.radioSourceFilter)) void ensureRadiosLoaded();
      else if (!state.radioList.length && !radioBoardRequest) loadRadioBoard(state.radioBoard || '');
      else renderAllHighlights();
    }
    if (tabName === 'podcast') {
      if (!feedIsRemote('podcast', state.podcastSourceFilter)) void ensurePodcastFeedsLoaded();
      else if (!state.podcastList.length && !podcastBoardRequest) loadPodcastBoard(state.podcastBoard || '');
      else renderAllHighlights();
    }
    if (tabName === 'mine') {
      if (isBuiltinMineId(state.mineId)) mineTabUserPicked = false;
      void loadFavoritesAndHistory().then(renderAllHighlights);
    }
    syncTransportStates();
    const tabBar = chipStrips[tabName];
    if (tabBar) requestAnimationFrame(() => { ensureChipVisible($(tabBar[0]), null, false); tabBar[1](); });
  }

  function refreshCurrentTab() {
    const tab = state.activeTab;
    if (tab === 'library') {
      if (!localView || (!localView.ready && !initialLocalRequest)) {
        void ensureLocalView();
      } else if (canDownloadTracks()) {
        rescanLibrary();
      } else {
        void refreshLocal(beginLocalView(true), true);
      }
    } else if (tab === 'online') {
      if (state.onlineMode !== 'board' && $('searchInput')?.value) $('searchForm')?.dispatchEvent(new Event('submit', { cancelable: true }));
      else if (state.activeBoard) void loadBoardTracks(state.activeBoard);
      else void ensureBoardsLoaded();
    } else if (tab === 'podcast') {
      if (state.podcastListMode === 'search' && $('podcastDiscoverInput')?.value) searchPodcasts($('podcastDiscoverInput').value);
      else if (!feedIsRemote('podcast', state.podcastSourceFilter)) void ensurePodcastFeedsLoaded();
      else void loadPodcastBoard(state.podcastBoard || '');
    } else if (tab === 'radio') {
      if (state.radioListMode === 'search' && $('radioFilter')?.value) searchRadios($('radioFilter').value);
      else if (!feedIsRemote('radio', state.radioSourceFilter)) void ensureRadiosLoaded();
      else void loadRadioBoard(state.radioBoard || '');
    } else if (tab === 'mine') {
      if (String(state.mineId).startsWith('cloud:')) { const s = state.mineId.slice(6); if (!state.cloudPlLoading[s]) { if (!state.cloudPlaylists[s]?.length) setListLoading($('favList')); void loadCloudPlaylists(s, true); } }
      else void loadFavoritesAndHistory().then(renderAllHighlights);
    }
  }

  function applyOnlineSource(id) {
    state.onlineSource = id;
    try { saveLocalValue('online_source', id); } catch (_) {}
    renderSourceBar();
    const q = $('searchInput').value;
    if (state.onlineMode !== 'board' && q) {
      $('searchForm').dispatchEvent(new Event('submit', { cancelable: true }));
      return;
    }
    showCurrentBoard();
  }

  function renderSourceBar() {
    const srcs = (state.onlineSources && state.onlineSources.length) ? state.onlineSources : [];
    if (srcs.length <= 1) {
      if (srcs.length === 1) state.onlineSource = srcs[0];
      renderSourceSeg('sourceBar', [], [], state.onlineSource, applyOnlineSource);
      return;
    }
    if (state.onlineSource === null) {
      try { const saved = localStorage.getItem('online_source'); state.onlineSource = saved !== null ? saved : (srcs[0] || ''); } catch (_) { state.onlineSource = srcs[0] || ''; }
    }
    if (state.onlineSource && !srcs.includes(state.onlineSource)) state.onlineSource = srcs[0] || '';
    const entries = [['', tr('全部', 'All')]];
    srcs.forEach((id) => entries.push([id, srcNames[id] || id.toUpperCase()]));
    renderSourceSeg('sourceBar', entries, [], state.onlineSource, applyOnlineSource);
  }

  const hasSource = (name) => Array.isArray(state.sources) && state.sources.includes(name);

  function applyTabVisibility(onlyHide) {
    const dynamicTabs = ['library', 'online', 'podcast', 'radio'];
    const middle = (Array.isArray(state.sources) ? state.sources : []).filter((s) => dynamicTabs.includes(s));
    dynamicTabs.forEach((s) => { if (!middle.includes(s)) middle.push(s); });
    const order = [...middle, 'mine'];
    const vis = {
      library: hasSource('library'),
      online: hasSource('online') && state.onlineSources.length > 0,
      podcast: hasSource('podcast'),
      radio: hasSource('radio'),
      mine: true,
    };
    const nav = document.querySelector('.tabbar');
    order.forEach((name) => {
      const btn = document.querySelector('.tab-btn[data-tab="' + name + '"]');
      if (btn) {
        btn.classList.toggle('hidden', !vis[name]);
        if (nav) nav.appendChild(btn);
      }
    });
    if (onlyHide) return;
    if (!state.activeTab || !vis[state.activeTab] || launchTab) {
      let saved = launchTab;
      launchTab = '';
      if (!saved) { try { saved = localStorage.getItem('tab') || ''; } catch (_) {} }
      switchTab((saved && vis[saved] ? saved : '') || order.find((name) => vis[name]) || 'mine', false);
    }
    if (typeof syncDockTools === 'function') syncDockTools();
  }

  const picUrlCache = new Map();
  const failedPics = new Map();
  function resolvedPicUrl(pic) {
    if (!pic) return '';
    let out = picUrlCache.get(pic);
    if (out === undefined) {
      const resource = coreResource(pic);
      out = resource ? resource.target.href : '';
      if (picUrlCache.size > 800) picUrlCache.clear();
      picUrlCache.set(pic, out);
    }
    if (!out) return '';
    const failTs = failedPics.get(out);
    if (failTs && Date.now() - failTs < 60000) return '';
    if (failTs) failedPics.delete(out);
    return out;
  }

  function updateMediaSessionMetadata(item, picUrl) {
    if (!('mediaSession' in navigator) || !item) return;
    const meta = {
      title: item.title || tr('未知曲目', 'Unknown Track'),
      artist: item.artist || BRAND_NAME,
      album: item.album || BRAND_NAME,
    };
    const p = resolvedPicUrl(picUrl || item.pic || '');
    if (p) {
      try {
        const abs = new URL(p, location.href).href;
        meta.artwork = [{ src: abs, sizes: '512x512' }];
      } catch (_) {}
    }
    try { navigator.mediaSession.metadata = new MediaMetadata(meta); } catch (_) {}
  }

  function updateMediaSessionPosition() {
    if (!('mediaSession' in navigator) || typeof navigator.mediaSession.setPositionState !== 'function') return;
    const item = currentTrack();
    if (!item || item.kind === 'radio' || !Number.isFinite(audio.duration) || audio.duration <= 0) return;
    try {
      navigator.mediaSession.setPositionState({
        duration: audio.duration,
        playbackRate: audio.playbackRate || 1,
        position: Math.min(audio.duration, Math.max(0, audio.currentTime || 0)),
      });
    } catch (_) {}
  }

  function setBuffering(on) {
    [$('btnPlay'), $('sheetPlay')].forEach((b) => { if (b) b.classList.toggle('loading', !!on); });
  }

  const COVER_ICONS = { podcast: 'podcast', radio: 'radio', '': 'music' };
  const coverKind = (kind) => (COVER_ICONS[kind] ? kind : '');
  const coverFallbackSVG = (kind) => ico(COVER_ICONS[coverKind(kind)], 20);

  function setCover(url) {
    const resolved = resolvedPicUrl(url);
    const cur = currentTrack();
    const k = coverKind(cur && cur.kind);
    [$('coverImg'), $('bigCoverImg')].forEach((img) => {
      if (resolved) { img.src = resolved; img.classList.add('show'); }
      else { img.classList.remove('show'); img.removeAttribute('src'); }
      const svg = img.nextElementSibling;
      const use = svg && svg.firstElementChild;
      if (use && (svg.dataset.kind || '') !== k) { svg.dataset.kind = k; use.setAttribute('href', '#i-' + COVER_ICONS[k]); }
    });
    if (cur && resolved) updateMediaSessionMetadata(cur, url);
  }

  function setPlayIcon(playing) {
    $('icoPlay').style.display = playing ? 'none' : 'block';
    $('icoPause').style.display = playing ? 'block' : 'none';
    $('icoPlayBig').style.display = playing ? 'none' : 'block';
    $('icoPauseBig').style.display = playing ? 'block' : 'none';
    document.body.classList.toggle('audio-playing', !!playing);
  }

  function isLiveTrack(item) { return !!(item && item.kind === 'radio'); }
  function supportsLyrics(item) { return !!(item && item.kind !== 'radio' && item.kind !== 'podcast'); }

  function trackSubtitle(item) {
    if (!item) return idleSubtitle();
    if (item.kind === 'radio') {
      const codec = [String(item.codec || '').toUpperCase(), item.bitrate > 0 ? item.bitrate + 'k' : ''].filter(Boolean).join(' ');
      return [item.category, codec].filter(Boolean).join(' · ') || tr('网络电台', 'Radio');
    }
    if (item.kind === 'podcast') return [item.artist, item.pubDate].filter(Boolean).join(' · ') || tr('精选播客', 'Featured Podcast');
    return [item.artist, item.album].filter(Boolean).join(' · ') || (item.kind === 'library' ? tr('本地曲库', 'Local Library') : (trackBadge(item) || tr('音乐', 'Music')));
  }

  function syncTransportStates() {
    const cur = currentTrack();
    const hasTrack = !!cur;
    const hasQueue = state.queue.length > 0;
    const isLive = isLiveTrack(cur);
    if ($('dockProg')) $('dockProg').classList.toggle('is-live', isLive);
    if ($('sheetProg')) $('sheetProg').classList.toggle('is-live', isLive);
    if ($('btnPlay')) $('btnPlay').title = hasTrack ? tr('播放 / 暂停', 'Play / Pause') : tr('播放当前列表', 'Play current list');
    [$('sheetPlay'), $('sheetInfo'), $('embInfo'), $('sheetFav'), $('embFav'), $('btnDockFav'), $('sheetAddPl'), $('embAddPl')].forEach((b) => { if (b) b.disabled = !hasTrack; });
    [$('btnPrev'), $('btnNext'), $('sheetPrev'), $('sheetNext')].forEach((b) => { if (b) b.disabled = !hasQueue; });
    const canSeek = hasTrack && !isLive && Number.isFinite(audio.duration) && audio.duration > 0;
    [$('seekBar'), $('sheetSeekBar')].forEach((bar) => { if (bar) bar.disabled = !canSeek; });
    const canLyric = supportsLyrics(cur);
    if ($('btnLyric')) {
      $('btnLyric').disabled = !canLyric;
      $('btnLyric').title = !hasTrack || canLyric ? tr('同步歌词', 'Lyrics') : tr('播客与电台不支持歌词', 'Lyrics unavailable for podcasts & radio');
      if (!canLyric) $('btnLyric').classList.remove('active');
    }
    applySpeedUI(false);
    if (typeof syncDockTools === 'function') syncDockTools();
  }

  function renderBigMetaTags(item) {
    const box = $('bigMetaTags');
    if (!box) return;
    if (!item) { box.innerHTML = ''; return; }
    const tags = [];
    if (item.kind === 'radio') {
      tags.push(tr('网络电台', 'Radio'));
      if (item.category) tags.push(item.category);
      tags.push(tr('实时直播', 'Live'));
    } else if (item.kind === 'podcast') {
      tags.push(tr('播客节目', 'Podcast'));
      if (item.duration) tags.push(item.duration);
    } else if (item.kind === 'library') {
      tags.push(tr('本地曲库', 'Local'));
      if (item.dir) tags.push(item.dir);
    } else {
      const src = srcNames[item.source] || (item.source ? item.source.toUpperCase() : tr('音乐', 'Music'));
      const qMap = IS_ZH ? { '128k': '标准', '320k': '极高', lossless: '无损' } : { '128k': 'Standard', '320k': 'High', lossless: 'Lossless' };
      tags.push(src);
      if (qMap[state.effectiveQuality]) tags.push(qMap[state.effectiveQuality]);
      if (item.vipTag) tags.push(item.vipTag);
    }
    box.innerHTML = '';
    tags.slice(0, 3).forEach((t) => {
      const s = document.createElement('span');
      s.className = 'np-meta-tag';
      s.textContent = t;
      box.appendChild(s);
    });
  }

  function renderLyricDrawer() {
    const body = $('lyricBody');
    const wrap = $('lrcWrap');
    const btnLrc = $('btnLyric');
    const hasLrc = state.lrcLines.length > 0;
    if (btnLrc) btnLrc.classList.toggle('active', hasLrc);
    if (wrap) wrap.classList.toggle('is-empty', !hasLrc);
    body.classList.toggle('is-empty', !hasLrc);
    if (!hasLrc) {
      lrcNodes = [];
      const cur = currentTrack();
      let iconId = 'music';
      let title = tr('暂无同步歌词', 'No Synced Lyrics');
      let sub = tr('纯音乐或当前曲目暂未收录歌词', 'Instrumental or lyrics unavailable');
      if (!cur) {
        title = tr('等待播放', 'Ready to Play');
        sub = tr('从曲库、发现、播客或电台挑选内容开始聆听', 'Pick a track, podcast, or radio station to start');
      } else if (cur.kind === 'radio') {
        iconId = 'radio';
        title = tr('网络电台直播中', 'Live Radio Stream');
        sub = cur.category ? (cur.category + ' · ' + tr('实时音频流，无需歌词同步', 'Live audio stream')) : tr('实时音频流，无需歌词同步', 'Live audio stream');
      } else if (cur.kind === 'podcast') {
        iconId = 'podcast';
        title = tr('播客收听中', 'Listening to Podcast');
        sub = tr('自动记录收听进度，下次打开可断点续播', 'Playback position is saved automatically');
      } else if (cur.album) {
        sub = tr('专辑：', 'Album: ') + cur.album;
      }
      body.innerHTML = '<div class="lrc-empty-state"><div class="lrc-empty-ico">' + ico(iconId, 24) + '</div><div class="lrc-empty-title"></div><div class="lrc-empty-sub"></div></div>';
      body.querySelector('.lrc-empty-title').textContent = title;
      body.querySelector('.lrc-empty-sub').textContent = sub;
      return;
    }
    body.innerHTML = '';
    lrcNodes = [];
    state.lrcLines.forEach((ln, i) => {
      const div = document.createElement('div');
      div.className = 'lrc-line' + (i === state.activeLrcIdx ? ' active' : '');
      div.textContent = ln.text;
      div.onclick = () => {
        lrcUserScrollUntil = 0;
        seekPlayback(ln.t);
      };
      lrcNodes.push(div);
      body.appendChild(div);
    });
  }
  let lrcNodes = [];

  let lrcUserScrollUntil = 0;
  if ($('lrcWrap')) {
    const pauseLrcAuto = () => { lrcUserScrollUntil = Date.now() + 4500; };
    $('lrcWrap').addEventListener('wheel', pauseLrcAuto, { passive: true });
    $('lrcWrap').addEventListener('touchstart', pauseLrcAuto, { passive: true });
    $('lrcWrap').addEventListener('pointerdown', pauseLrcAuto, { passive: true });
  }
  function scrollLyricTo(idx, smooth) {
    const wrap = $('lrcWrap');
    if (!wrap || idx < 0) return;
    const node = lrcNodes[idx];
    if (!node) return;
    const top = Math.max(0, node.offsetTop - wrap.clientHeight / 2 + node.clientHeight / 2);
    try { wrap.scrollTo({ top, behavior: smooth ? 'smooth' : 'auto' }); } catch (_) { wrap.scrollTop = top; }
  }

  function syncLyricHighlight(curSec) {
    const lines = state.lrcLines;
    if (!lines.length) return;
    const limit = curSec + 0.25;
    let idx = state.activeLrcIdx;
    // 正常播放只前进一两行；回跳时才重新扫描，避免每次 timeupdate 全表遍历。
    if (idx >= 0 && (idx >= lines.length || lines[idx].t > limit)) idx = -1;
    while (idx + 1 < lines.length && lines[idx + 1].t <= limit) idx++;
    if (idx === state.activeLrcIdx) return;
    const prev = state.activeLrcIdx;
    state.activeLrcIdx = idx;
    if (lrcNodes[prev]) lrcNodes[prev].classList.remove('active');
    if (lrcNodes[idx]) lrcNodes[idx].classList.add('active');
    if (idx >= 0 && $('sheetBackdrop').classList.contains('open') && Date.now() > lrcUserScrollUntil) {
      scrollLyricTo(idx, true);
    }
  }

  const picCache = new Map();
  const lrcCache = new Map();
  const COVER_CACHE_MAX = 80;
  function cacheSet(map, key, value) {
    if (!key || !value) return;
    map.set(key, value);
    if (map.size > COVER_CACHE_MAX) map.delete(map.keys().next().value);
  }

  function syncRowPic(key, pic) {
    const src = key && pic ? resolvedPicUrl(pic) : '';
    if (!src) return;
    for (const list of [state.boardTracks, state.search]) {
      for (const t of list) if (!t.pic && itemKey(t) === key) t.pic = pic;
    }
    const esc = (window.CSS && CSS.escape) ? CSS.escape(key) : key.replace(/["\\]/g, '\\$&');
    const safeSrc = src.replace(/"/g, '&quot;');
    document.querySelectorAll('.panel.active .row[data-key="' + esc + '"] .row-art').forEach((art) => {
      if (!art.querySelector('img')) { art.querySelector('svg')?.remove(); art.insertAdjacentHTML('afterbegin', '<img loading="lazy" decoding="async" src="' + safeSrc + '" alt="">'); }
    });
  }

  function loadCoverAndLyric(item, seq) {
    const targetSeq = typeof seq === 'number' ? seq : state.playSeq;
    setCover(item.pic || '');
    state.lrcLines = [];
    state.activeLrcIdx = -1;
    renderLyricDrawer();

    if (item.kind === 'radio' || item.kind === 'podcast') return;
    const cacheKey = itemKey(item) || [item.source, item.rid, item.artist, item.title].join(':');
    if (item.pic) {
      cacheSet(picCache, cacheKey, item.pic);
      syncRowPic(cacheKey, item.pic);
    } else if (hasSource('online')) {
      const cachedPic = picCache.get(cacheKey);
      if (cachedPic) { item.pic = cachedPic; setCover(cachedPic); syncRowPic(cacheKey, cachedPic); }
      else {
        const pArgs = {};
        if (item.source && item.rid) { pArgs.source = item.source; pArgs.rid = item.rid; }
        const kw = [item.artist, item.title].filter(Boolean).join(' ');
        if (kw) pArgs.q = kw;
        rpc('pic', pArgs).then((d) => {
          if (!d.pic) return;
          item.pic = d.pic;
          cacheSet(picCache, cacheKey, d.pic);
          if (targetSeq === state.playSeq) setCover(d.pic);
          syncRowPic(cacheKey, d.pic);
        }).catch(() => {});
      }
    }
    const relFile = item.kind === 'library' && item.file ? item.file : '';
    if (relFile || hasSource('online')) {
      const lArgs = {};
      if (relFile) lArgs.file = relFile;
      if (item.source && item.rid) {
        lArgs.source = item.source; lArgs.rid = item.rid;
      } else if (hasSource('online')) {
        const q = [item.artist, item.title].filter(Boolean).join(' ');
        if (q) lArgs.q = q;
      }
      if (Object.keys(lArgs).length) {
        const cachedLrc = lrcCache.get(cacheKey);
        if (cachedLrc) {
          state.lrcLines = cachedLrc;
          renderLyricDrawer();
        } else {
          rpc('lyric', lArgs).then((d) => {
            const lines = Array.isArray(d.lines) ? d.lines : [];
            if (!lines.length) return;
            cacheSet(lrcCache, cacheKey, lines);
            if (targetSeq === state.playSeq) {
              state.lrcLines = lines;
              renderLyricDrawer();
            }
          }).catch(() => {});
        }
      }
    }
  }

  function captureProgressSnapshot() {
    const item = state.mediaItem;
    if (!item || item.kind === 'radio') return null;
    const key = itemKey(item);
    const duration = Number.isFinite(audio.duration) ? audio.duration : 0;
    const position = currentRoutePosition();
    if (position === null || (item.kind !== 'podcast' && duration < 600)) return null;
    return key ? { key, position, duration } : null;
  }

  function saveProgressSnapshot(snap) {
    if (snap) saveLocalProgress(snap.key, snap.position, snap.duration);
  }

  function saveCurrentProgress() {
    saveProgressSnapshot(captureProgressSnapshot());
  }

  let routeResumeHandler = null;
  function clearRouteResume() {
    state.pendingResume = null;
    if (!routeResumeHandler) return;
    audio.removeEventListener('loadedmetadata', routeResumeHandler);
    audio.removeEventListener('canplay', routeResumeHandler);
    routeResumeHandler = null;
  }
  function trackRoutePosition() {
    if (state.mediaItem && state.pendingResume === null && !audio.error && !audio.seeking && audio.readyState && Number.isFinite(audio.currentTime)) {
      state.routePosition = audio.currentTime;
    }
  }
  function currentRoutePosition() {
    return state.pendingResume !== null ? state.pendingResume : state.routePosition;
  }
  function armRouteResume(seq, position, showNotice) {
    clearRouteResume();
    if (position === null) return;
    state.pendingResume = position;
    const applyResume = () => {
      if (seq !== state.playSeq || !Number.isFinite(audio.duration) || audio.duration <= 0) return;
      if (position >= audio.duration - 2) {
        clearRouteResume();
        state.routePosition = null;
        return;
      }
      if (audio.readyState < 2 && (!audio.seekable || !audio.seekable.length)) return;
      try {
        audio.currentTime = position;
        clearRouteResume();
        state.routePosition = position;
        if (showNotice) showToast(tr('已续播至 ', 'Resumed at ') + fmtTime(position));
      } catch (_) {}
    };
    routeResumeHandler = applyResume;
    audio.addEventListener('loadedmetadata', applyResume);
    audio.addEventListener('canplay', applyResume);
  }
  function seekPlayback(position) {
    if (!Number.isFinite(position) || !Number.isFinite(audio.duration) || audio.duration <= 0) return;
    const target = Math.min(audio.duration, Math.max(0, position));
    clearRouteResume();
    try {
      audio.currentTime = target;
      state.routePosition = target;
    } catch (_) { return; }
    updateMediaSessionPosition();
  }

  let autoSkipTimer = null;
  let retriedOnce = false;
  function beginMediaSession(item) {
    if (audio.hasAttribute('src')) trackRoutePosition();
    if (playbackProbe) playbackProbe.abort();
    clearTimeout(autoSkipTimer);
    autoSkipTimer = null;
    clearStallTimer();
    stallRetries = 0;
    const prevSnap = captureProgressSnapshot();
    clearRouteResume();
    state.mediaItem = item;
    state.wantsPlayback = false;
    state.effectiveQuality = item && item.kind === 'online' ? state.quality : null;
    state.routePosition = null;
    const seq = ++state.playSeq;
    if (prevSnap) saveProgressSnapshot(prevSnap);
    return seq;
  }

  let hlsInst = null, hlsFailed = false, hlsLoadPromise = null;
  function destroyHls() {
    if (hlsInst) {
      try { hlsInst.destroy(); } catch (_) {}
      hlsInst = null;
    }
  }

  function stopMediaSession() {
    destroyHls();
    beginMediaSession(null);
    state.current = -1;
    isSwitchingTrack = true;
    audio.pause();
    isSwitchingTrack = false;
    audio.removeAttribute('src');
    audio.load();
    setBuffering(false);
  }

  function needsHlsFor(item, playUrl) {
    const hint = (item && (item.rawUrl || item.directUrl || item.url)) || playUrl || '';
    return (/\.m3u8($|[?#])/i.test(hint) || /\.m3u8($|[?#])/i.test(playUrl || '')) && !audio.canPlayType('application/vnd.apple.mpegurl');
  }
  function playIndex(idx) {
    if (idx < 0 || idx >= state.queue.length) return;
    const item = state.queue[idx];
    destroyHls();
    const seq = beginMediaSession(item);
    retriedOnce = false;
    state.usedProxyFallback = false;
    state.waitOnlineResume = false;
    state.historyRecorded = false;
    state.current = idx;
    const sub = trackSubtitle(item);
    $('nowTitle').textContent = item.title || tr('未知曲目', 'Unknown Track');
    $('nowSub').textContent = sub;
    $('bigTitle').textContent = item.title || tr('未知曲目', 'Unknown Track');
    $('bigSub').textContent = sub;
    renderBigMetaTags(item);
    syncTransportStates();

    isSwitchingTrack = true;
    audio.pause();
    isSwitchingTrack = false;
    const playUrl = resolvedPlayUrl(item, false, state.effectiveQuality);
    const needsHls = needsHlsFor(item, playUrl);
    audio.playbackRate = isLiveTrack(item) ? 1.0 : speedSteps[state.speedIdx];

    updateMediaSessionMetadata(item, item.pic || '');

    const key = itemKey(item);
    const saved = state.progressMap[key] || state.progressMap[item.url];
    if (item.kind !== 'radio' && saved && !saved.played && saved.position > 5) {
      armRouteResume(seq, saved.position, true);
    }

    if (needsHls) {
      audio.removeAttribute('src');
      if (hlsFailed) {
        setBuffering(false);
        showToast(tr('该台暂不可播', 'Station unavailable'), true);
      } else {
        setBuffering(true);
        if (!hlsLoadPromise) {
          hlsLoadPromise = window.Hls ? Promise.resolve(window.Hls) : new Promise((resolve, reject) => {
            const s = document.createElement('script');
            const fail = (reason) => { clearTimeout(timer); s.onload = s.onerror = null; s.remove(); reject(new Error(reason)); };
            const timer = setTimeout(() => fail('timeout'), 8000);
            s.src = 'https://cdn.jsdelivr.net/npm/hls.js@1/dist/hls.min.js';
            s.onload = () => { clearTimeout(timer); window.Hls ? resolve(window.Hls) : fail('missing'); };
            s.onerror = () => fail('load');
            document.head.appendChild(s);
          });
        }
        hlsLoadPromise.then((Hls) => {
          if (seq !== state.playSeq) return;
          if (!Hls || !Hls.isSupported || !Hls.isSupported()) {
            hlsFailed = true;
            setBuffering(false);
            showToast(tr('该台暂不可播', 'Station unavailable'), true);
            return;
          }
          destroyHls();
          hlsInst = new Hls();
          hlsInst.on(Hls.Events.MANIFEST_PARSED, () => { if (seq === state.playSeq) resumePlayback(); });
          hlsInst.on(Hls.Events.ERROR, (_, data) => {
            if (seq !== state.playSeq || !data || !data.fatal) return;
            if (!state.usedProxyFallback && !state.forceProxy && item.directUrl && item.url) {
              state.usedProxyFallback = true;
              hlsInst.loadSource(resolvedPlayUrl(item, true, state.effectiveQuality));
              return;
            }
            destroyHls();
            setBuffering(false);
            showToast(tr('该台暂不可播', 'Station unavailable'), true);
          });
          hlsInst.loadSource(playUrl);
          hlsInst.attachMedia(audio);
        }).catch(() => {
          hlsLoadPromise = null;
          if (seq === state.playSeq) {
            setBuffering(false);
            showToast(tr('该台暂不可播', 'Station unavailable'), true);
          }
        });
      }
    } else {
      audio.src = playUrl;
      audio.load();
      resumePlayback();
    }
    saveQueueState(true);
    loadCoverAndLyric(item, seq);
    renderAllHighlights();
    renderQueue();
  }

  function playFromList(list, startIdx) {
    if (podcastRequest) { podcastRequest.abort(); podcastRequest = null; markPodcastLoading(); }
    if (playlistRequest) { playlistRequest.abort(); playlistRequest = null; markPlaylistLoading(); }
    const playable = [];
    let targetIdx = 0;
    (list || []).forEach((it, i) => {
      if (!it || it.kind === 'playlist' || it.kind === 'podcast_feed') return;
      if (i === startIdx) targetIdx = playable.length;
      playable.push(it);
    });
    if (!playable.length) return;
    markQueueDirty();
    state.queue = playable;
    playIndex(targetIdx);
  }

  function playInsertNext(item) {
    if (!state.queue.length) { playFromList([item], 0); return; }
    const existingIdx = queueIndexOf(item);
    if (existingIdx === state.current) { resumePlayback(); return; }
    markQueueDirty(); delete state.queue._title;
    if (existingIdx >= 0) {
      state.queue.splice(existingIdx, 1);
      if (existingIdx < state.current) state.current--;
    }
    const insertAt = Math.min(Math.max(0, state.current + 1), state.queue.length);
    state.queue.splice(insertAt, 0, item);
    playIndex(insertAt);
  }

  function queueIndexOf(item) {
    const k = itemKey(item);
    return state.queue.findIndex((q) => (k && itemKey(q) === k) || (item.url && q.url === item.url));
  }

  function enqueueNext(item, ev) {
    if (ev) ev.stopPropagation();
    if (!state.queue.length) {
      markQueueDirty(); delete state.queue._title;
      state.queue.push(item);
      state.current = 0;
      const sub = trackSubtitle(item);
      $('nowTitle').textContent = item.title || tr('未知曲目', 'Unknown Track');
      $('nowSub').textContent = sub;
      $('bigTitle').textContent = item.title || tr('未知曲目', 'Unknown Track');
      $('bigSub').textContent = sub;
      renderBigMetaTags(item);
      if (item.pic) setCover(item.pic);
      saveQueueState(true);
      renderQueue();
      renderAllHighlights();
      showToast(tr('已加入队列：', 'Added to queue: ') + item.title);
      return;
    }
    const existingIdx = queueIndexOf(item);
    if (existingIdx === state.current) {
      showToast(tr('当前正在播放：', 'Already playing: ') + item.title);
      return;
    }
    markQueueDirty(); delete state.queue._title;
    if (existingIdx >= 0) {
      state.queue.splice(existingIdx, 1);
      if (existingIdx < state.current) state.current--;
    }
    const insertAt = Math.min(Math.max(0, state.current + 1), state.queue.length);
    state.queue.splice(insertAt, 0, item);
    saveQueueState(true);
    renderQueue();
    renderAllHighlights();
    showToast(tr('下一首播放：', 'Playing next: ') + item.title);
  }

  const podcastFeedOf = (item) => (item && item.kind === 'podcast' && item.feedUrl)
    ? { url: item.feedUrl, name: item.feedName || item.artist || item.title, pic: item.pic || '' } : null;
  async function toggleFavorite(item, ev) {
    if (ev) ev.stopPropagation();
    if (!item) return;
    if (item.kind === 'radio') { toggleRadioSub(item); return; }
    try {
      const payload = playlistItemPayload(item);
      payload.savedAt = Math.floor(Date.now() / 1000);
      const plId = item.kind === 'podcast' ? 'podcast' : 'fav';
      const added = toggleBuiltinPlaylist(plId, payload, (x) => (plId !== 'podcast' || x.kind === 'podcast') && itemKey(x) === payload.key);
      showToast(added ? tr('已收藏：', 'Added to favorites: ') + item.title : tr('已取消收藏', 'Removed from favorites'));
    } catch (err) { showToast(err.message, true); return; }
    await loadFavoritesAndHistory();
    renderAllHighlights();
  }

  function isCurrentTrackItem(item) {
    const cur = currentTrack();
    return !!(cur && item && ((itemKey(cur) && itemKey(cur) === itemKey(item)) || (cur.url && cur.url === item.url)));
  }
  function currentTabPlayableList() {
    const tab = state.activeTab;
    if (tab === 'online') return state.onlineMode === 'search' ? state.search : state.boardTracks;
    if (tab === 'library') return (localView && localView.ready) ? localView.list.filter((t) => t.kind !== 'playlist') : [];
    if (tab === 'podcast') return [];
    if (tab === 'radio') return visibleRadioList();
    if (tab === 'mine') return state.mineId === 'podcast' ? (filterMineList(podcastSubs()).length ? [] : sortList(filterMineList(podcastFavEpisodes()))) : sortList(filterMineList(currentMineList()));
    return [];
  }
  function firstVisiblePodcastFeed() {
    if (state.activeTab === 'podcast') {
      const feeds = filteredPodcastList();
      return feeds.length ? feeds[0] : null;
    }
    if (state.activeTab === 'mine' && state.mineId === 'podcast') {
      const subs = sortList(filterMineList(podcastSubs()).filter((it) => it && it.url));
      return subs.length ? subs[0] : null;
    }
    return null;
  }
  function pickPodcastResumeIndex(list) {
    if (!list || !list.length) return 0;
    const idxByKey = new Map();
    list.forEach((ep, i) => { const k = itemKey(ep); if (k && !idxByKey.has(k)) idxByKey.set(k, i); });
    for (const h of (state.history || [])) {
      const idx = idxByKey.get(itemKey(h));
      if (idx !== undefined && !podcastEpisodePlayed(list[idx])) return idx;
    }
    const firstUnplayed = list.findIndex((ep) => !podcastEpisodePlayed(ep));
    return firstUnplayed >= 0 ? firstUnplayed : 0;
  }

  function buildTrackRow(item, idx, list, badgeText, opts) {
    const isPl = item.kind === 'playlist', isFeed = item.kind === 'podcast_feed', isColl = isPl || isFeed;
    const isLocalPl = isPl && item.source === '_local', isLibDir = isPl && item.source === '_libdir';
    const cur = currentTrack();
    const plId = isPl ? (item.rid || item.id || '') : '';
    const plKey = isLocalPl ? ('local:' + plId) : (isPl ? ((item.source || '') + ':' + plId) : '');
    const isPlaying = isFeed ? !!(cur && cur.kind === 'podcast' && item.url && cur.feedUrl === item.url)
      : (isPl ? !!(cur && state.queue._plKey && state.queue._plKey === plKey) : !!(cur && cur.url === item.url));
    const key = isPl ? plKey : itemKey(item);
    const vipTag = isColl ? '' : (item.vipTag || '');
    const vipSt = vipTag && item.source ? (state.vips || []).find((a) => a.platform === item.source) : null;
    const vipOn = vipTag ? (!!item.vipPlayable && (!vipSt || (!!vipSt.loggedIn && vipSt.tokenState !== 'invalid'))) : false;
    const row = document.createElement('div');
    row.className = 'row' + (isColl ? ' is-coll' : '') + (isPlaying ? ' playing' : '');
    row.tabIndex = 0;
    if (isFeed) { row.dataset.feedUrl = item.url || ''; row.dataset.kind = 'podcast'; }
    else if (isPl) row.dataset.plKey = plKey;
    else { row.dataset.url = item.url || ''; row.dataset.key = key; }
    if (item.rawUrl) row.dataset.rawUrl = item.rawUrl;
    if (!isFeed && item.kind) row.dataset.kind = item.kind;

    const picSrc = resolvedPicUrl(securePic(item.pic || (!isColl && picCache.get(key)) || ''));
    const artHTML = picSrc
      ? '<img loading="lazy" decoding="async" fetchpriority="low" src="' + picSrc.replace(/"/g, '&quot;') + '" alt="">'
      : coverFallbackSVG(isFeed ? 'podcast' : (isPl ? '' : item.kind));
    const eqHTML = isPlaying ? '<div class="eq-overlay"><span class="eq"><i></i><i></i><i></i></span></div>' : '';
    const vipHTML = vipTag
      ? '<span class="vip-pill ' + (vipOn ? 'on' : 'off') + '" title="' + (vipOn ? tr('会员已解锁，可播放', 'Unlocked & playable') : tr('需对应平台会员或数字专辑，当前可能无法播放', 'Requires membership/album')) + '"></span>'
      : '';
    row.innerHTML =
      '<div class="row-art">' + artHTML + eqHTML + '</div>' +
      '<div class="row-info"><div class="row-title"></div><div class="row-sub"></div></div>' +
      vipHTML + (badgeText ? '<span class="tag"></span>' : '') +
      '<div class="row-actions"><button class="icon-btn" type="button" data-act="m" title="' + tr('更多操作', 'More') + '">' + SVG_MORE + '</button></div>';
    const titleEl = row.querySelector('.row-title'), titleTxt = item.title || item.file || tr('未命名歌单', 'Untitled Playlist');
    if (isFeed && state.podcastListMode === 'search' && state.podcastQuery) titleEl.innerHTML = highlightPodcast(titleTxt, state.podcastQuery);
    else titleEl.textContent = titleTxt;
    row.querySelector('.row-sub').textContent = item._sub || item.artist || (isLibDir ? tr('目录', 'Folder') : (isFeed ? tr('播客频道', 'Podcast channel') : (isPl ? tr('在线歌单', 'Playlist') : '')));
    if (vipTag) row.querySelector('.vip-pill').textContent = vipTag;
    if (badgeText) row.querySelector('.tag').textContent = badgeText;
    const openColl = (openQueue) => isFeed ? enterPodcast(item._feed, openQueue, row) : (isLocalPl ? enterLocalPlaylist(item._localPl, openQueue) : void enterOnlinePlaylist(item, openQueue, row));
    const artEl = row.querySelector('.row-art');
    if (artEl) artEl.onclick = (e) => { e.stopPropagation(); if (isColl) openColl(false); else if (isCurrentTrackItem(item)) togglePlay(); else if (item.kind === 'radio') playFromList([item], 0); else playInsertNext(item); };
    row.onclick = () => {
      if (isColl) { openColl(true); return; }
      if (isCurrentTrackItem(item)) {
        if (!audio.paused || state.wantsPlayback) openSheet('np');
        else resumePlayback();
      } else if (item.kind === 'radio') playFromList([item], 0);
      else if (opts && opts.insertNext) playInsertNext(item);
      else playFromList(list, idx);
    };
    const openRowMenu = (anchor) => {
      if (!isColl) { openTrackContextMenu(anchor, item, { onPlay: () => row.click() }); return; }
      const items = [['play', tr('立即播放', 'Play Now'), false, 'play']];
      const addPush = (srcs) => { if (srcs.length) { items.push(null); srcs.forEach((s) => items.push(['sync:' + s, tr('推至' + (srcNames[s] || s.toUpperCase()), 'Push ' + (srcNames[s] || s.toUpperCase())), false, 'ext'])); } };
      if (isFeed) {
        if (canDownloadTracks()) items.push(['dlfeed', tr('下载频道', 'Download Show'), false, 'download']);
        const subbed = isPodcastSubscribed(item.url);
        items.push(['fav', subbed ? tr('取消订阅', 'Unfollow') : tr('订阅频道', 'Follow Show'), false, subbed ? 'heart-fill' : 'heart']);
        if (item.url) items.push(['copy', tr('复制链接', 'Copy Link'), false, 'ext']);
      } else if (isLibDir) {
        if (!isPodcastDir(plId) && !pushingPlatform) addPush(exportablePlaylistSources());
      } else {
        if (canDownloadTracks() && (!isLocalPl || downloadableTracks(item._localPl.items).length > 0)) items.push(['dlpl', tr('下载歌单', 'Download Playlist'), false, 'download']);
        if (isLocalPl) {
          if (!pushingPlatform && syncableTracks(item._localPl).length) addPush(exportablePlaylistSources());
          items.push(null, ['rename', tr('重新命名', 'Rename'), false, 'edit'], ['delete', tr('删除歌单', 'Delete'), true, 'trash']);
        } else {
          items.push(['import', tr('存为歌单', 'Save as Playlist'), false, 'playlist-add']);
          if (!pushingPlatform) addPush(exportablePlaylistSources().filter((s) => s !== item.source));
        }
      }
      openRegionPopover(anchor, items, null, (act) => {
        if (act === 'play') openColl(false);
        else if (act === 'dlfeed') void rpc('podcast', { url: item.url, name: item.title || '' }, undefined, getApiTimeoutMs()).then((d) => enqueueDownloads((d.episodes || []).map((ep) => { const direct = ep.directUrl || ep.audioUrl || '', enc = direct ? b64url(direct) : ''; return { ...ep, key: ep.key || (enc ? 'podcast:' + enc : ''), url: ep.url || (enc ? '/net/' + enc : ''), directUrl: direct, kind: 'podcast', feedUrl: item.url || '', feedName: item.title || ep.artist || '' }; }))).catch((err) => showToast(formatApiError(err, tr('下载频道', 'Download show')), true));
        else if (act === 'fav') togglePodcastSub(item._feed);
        else if (act === 'copy') copyText(item.url);
        else if (act === 'dlpl') {
          const dlDir = tr('歌单', 'Playlists') + '/' + (isLocalPl ? item._localPl.name : item.title);
          if (isLocalPl) void enqueueDownloads(item._localPl.items, dlDir);
          else void fetchOnlinePlaylist({ source: item.source, id: plId }).then(({ tracks }) => enqueueDownloads(tracks, dlDir)).catch((err) => showToast(formatApiError(err, tr('下载歌单', 'Download playlist')), true));
        }
        else if (act === 'import') void importOnlinePlaylistAsLocal(item);
        else if (act.startsWith('sync:')) void pushToPlatform(act.slice(5), isLibDir ? { dir: plId } : isLocalPl ? { pl: item._localPl } : { fromSource: item.source, fromId: plId, name: item.title || item.name || '' });
        else if (act === 'rename') openPlaylistModal('rename', item._localPl);
        else if (act === 'delete' && window.confirm(tr('确定删除歌单「' + item._localPl.name + '」？此操作不可撤销。', 'Delete playlist "' + item._localPl.name + '"? This cannot be undone.'))) {
          deleteLocalPlaylist(item._localPl.id);
          if (state.mineId === item._localPl.id) { mineTabUserPicked = false; state.mineId = 'fav'; }
          loadFavoritesAndHistory(); showToast(tr('已删除歌单', 'Playlist deleted'));
        }
      }, true);
    };
    row.querySelector('[data-act="m"]').onclick = (e) => { e.stopPropagation(); openRowMenu(e.currentTarget); };
    row.oncontextmenu = (e) => { e.preventDefault(); openRowMenu({ x: e.clientX, y: e.clientY }); };
    return row;
  }

