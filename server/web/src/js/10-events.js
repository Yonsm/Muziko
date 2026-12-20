  let playbackRequest = 0;
  function pausePlayback() {
    ++playbackRequest;
    state.wantsPlayback = false;
    state.waitOnlineResume = false;
    state.consecErrors = 0;
    clearTimeout(autoSkipTimer);
    autoSkipTimer = null;
    clearStallTimer();
    audio.pause();
    if (hlsInst && audio.readyState === 0) destroyHls();
    setBuffering(false);
    setPlayIcon(false);
    applyPendingSwUpdate();
  }
  async function resumePlayback() {
    state.wantsPlayback = true;
    if (!audio.hasAttribute('src') || (state.mediaItem?.kind === 'radio' && audio.ended)) {
      if (state.queue.length) {
        const idx = state.current >= 0 && state.current < state.queue.length ? state.current : 0;
        const resumePos = state.queue[idx] === state.mediaItem ? state.pendingResume : null;
        playIndex(idx);
        if (resumePos !== null) armRouteResume(state.playSeq, resumePos, false);
        return;
      }
      const list = currentTabPlayableList();
      if (list.length) {
        playFromList(list[0].kind === 'radio' ? [list[0]] : list, 0);
        return;
      }
      const feed = firstVisiblePodcastFeed();
      if (feed) { enterPodcast(feed, false); return; }
      showToast(tr('暂无可播放内容', 'Nothing to play'));
      pausePlayback();
      return;
    }
    if (audio.error) {
      const cur = state.mediaItem;
      const url = cur ? resolvedPlayUrl(cur, false, state.effectiveQuality) : '';
      if (cur && needsHlsFor(cur, url) && state.current >= 0 && state.current < state.queue.length) {
        const resumePos = cur.kind !== 'radio' ? currentRoutePosition() : null;
        playIndex(state.current);
        if (resumePos !== null) armRouteResume(state.playSeq, resumePos, false);
        return;
      }
      if (cur && cur.kind !== 'radio') armRouteResume(state.playSeq, currentRoutePosition(), false);
      if (url) audio.src = url;
      audio.load();
    }
    return playLoadedMedia();
  }
  async function playLoadedMedia() {
    const request = ++playbackRequest, seq = state.playSeq;
    try { await audio.play(); }
    catch (err) {
      if (request !== playbackRequest || seq !== state.playSeq || !state.wantsPlayback || err.name === 'AbortError' || audio.error) return;
      pausePlayback();
      showToast(tr('播放失败：', 'Playback failed: ') + err.message, true);
    }
  }
  function togglePlay() {
    if (state.wantsPlayback) pausePlayback();
    else return resumePlayback();
  }
  const playPrev = () => {
    if (!state.queue.length) return;
    const cur = currentTrack();
    if (cur && !isLiveTrack(cur) && audio.currentTime > 5 && Number.isFinite(audio.duration) && audio.duration > 0) { seekPlayback(0); return; }
    const mode = PLAY_MODES[state.playModeIdx].id;
    if (mode === 'shuffle' && state.queue.length > 1) {
      let r = state.current;
      while (r === state.current) r = Math.floor(Math.random() * state.queue.length);
      playIndex(r);
      return;
    }
    playIndex((state.current - 1 + state.queue.length) % state.queue.length);
  };
  const playNext = (autoEnded) => {
    if (!state.queue.length) return;
    const mode = PLAY_MODES[state.playModeIdx].id;
    if (autoEnded && mode === 'single' && state.current >= 0) {
      seekPlayback(0);
      resumePlayback();
      return;
    }
    if (mode === 'shuffle' && state.queue.length > 1) {
      let r = state.current;
      while (r === state.current) r = Math.floor(Math.random() * state.queue.length);
      playIndex(r);
      return;
    }
    if (autoEnded && mode === 'order') {
      if (state.current + 1 < state.queue.length) playIndex(state.current + 1);
      else pausePlayback();
      return;
    }
    playIndex((state.current + 1) % state.queue.length);
  };

  // 预取：按当前播放模式预测下一首，提前解析直链并预热 CDN 连接（HEAD 不下载内容）。
  function peekNextIndex() {
    if (state.queue.length < 2 || state.current < 0) return -1;
    const mode = PLAY_MODES[state.playModeIdx].id;
    if (mode === 'single' || mode === 'shuffle') return -1;
    if (mode === 'order' && state.current + 1 >= state.queue.length) return -1;
    return (state.current + 1) % state.queue.length;
  }
  let prefetchedKey = '';
  function prefetchNextTrack() {
    const idx = peekNextIndex();
    if (idx < 0) return;
    const item = state.queue[idx];
    if (!item || item.kind !== 'online') return;
    const key = itemKey(item);
    if (!key || key === prefetchedKey) return;
    prefetchedKey = key;
    const url = resolvedPlayUrl(item);
    if (!url) return;
    try {
      fetch(url, { method: 'HEAD', mode: 'no-cors', redirect: 'follow', cache: 'no-store' }).catch(() => {});
    } catch (_) {}
  }

  if ($('btnLoadMore')) $('btnLoadMore').onclick = loadMoreBoard;
  $('btnPlay').onclick = togglePlay;
  $('btnPrev').onclick = playPrev;
  $('btnNext').onclick = () => playNext(false);


  if ($('mineFilterForm')) $('mineFilterForm').onsubmit = (e) => {
    e.preventDefault();
    const q = ($('mineFilter')?.value || '').trim();
    $('mineFilter')?.blur();
    if (q && !$('favList')?.querySelector('.row')) {
      rpc('transfer_import', { kind: '', text: q, probe: true, parseOnly: true })
        .then((d) => { if (d?.kind) { $('mineFilter').value = ''; renderFavOrHist(true); void finishTransferImport(d.kind, d); } })
        .catch((err) => showToast(formatApiError(err, tr('导入', 'Import')), true));
    }
  };
  if ($('mineFilter')) $('mineFilter').addEventListener('input', () => renderFavOrHist(true));
  const dlCurrent = () => { const item = currentTrack(); if (item) enqueueDownloads([item]); };
  const infoCurrent = () => { const item = currentTrack(); if (item) openTrackInfo(item); };
  const delCurrent = async (e) => {
    const btn = e.currentTarget, item = currentTrack();
    if (!item || item.kind !== 'library' || !item.file || btn.disabled) return;
    btn.disabled = true;
    try { await deleteLocalTrackItem(item); } finally { btn.disabled = false; }
  };
  if ($('embDownload')) $('embDownload').onclick = dlCurrent;
  if ($('embInfo')) $('embInfo').onclick = infoCurrent;
  if ($('embDelete')) $('embDelete').onclick = delCurrent;
  function suggestedQueuePlaylistName() {
    return (state.queue && state.queue._title) || '';
  }
  if ($('btnDlCancel')) $('btnDlCancel').onclick = () => { if (!dlState.running) return; ++dlState.seq; dlState.queue = []; resetDlBar(); if (dlState.ctrl) dlState.ctrl.abort(); showToast(tr('已取消下载', 'Download cancelled')); };
  function clearQueue() {
    markQueueDirty();
    state.queue = [];
    stopMediaSession();
    $('nowTitle').textContent = tr('未在播放', 'Not Playing');
    $('nowSub').textContent = idleSubtitle();
    $('bigTitle').textContent = tr('未在播放', 'Not Playing');
    $('bigSub').textContent = tr('选择曲目、播客或电台开始聆听', 'Pick a track, podcast, or radio station');
    renderBigMetaTags(null);
    state.lrcLines = [];
    state.activeLrcIdx = -1;
    renderLyricDrawer();
    setCover('');
    setPlayIcon(false);
    state.seeking = false;
    timeUI.cur = timeUI.tot = '00:00';
    timeUI.val = timeUI.buf = -1;
    timeUI.live = false;
    [elCurTime, elTotTime].forEach((el) => { if (el) el.textContent = '00:00'; });
    if ($('seekBar')) { $('seekBar').value = '0'; $('seekBar').style.setProperty('--buf', '0%'); }
    updateSeekVisual(0);
    if ('mediaSession' in navigator) {
      navigator.mediaSession.metadata = null;
      try { navigator.mediaSession.setPositionState(); } catch (_) {}
    }
    saveQueueState(true);
    renderQueue();
    renderAllHighlights();
  }

  const seekBy = (sec) => seekPlayback(audio.currentTime + sec);
  const setMediaHandler = (action, fn) => {
    try { navigator.mediaSession.setActionHandler(action, fn); } catch (_) {}
  };
  if ('mediaSession' in navigator) {
    setMediaHandler('play', resumePlayback);
    setMediaHandler('pause', pausePlayback);
    setMediaHandler('previoustrack', playPrev);
    setMediaHandler('nexttrack', () => playNext(false));
    setMediaHandler('stop', pausePlayback);
    setMediaHandler('seekbackward', (d) => seekBy(-((d && d.seekOffset) || 10)));
    setMediaHandler('seekforward', (d) => seekBy((d && d.seekOffset) || 10));
    setMediaHandler('seekto', (d) => { if (d) seekPlayback(d.seekTime); });
  }

  function updateSeekVisual(pct) {
    $('seekBar').style.setProperty('--pct', pct + '%');
  }
  if ($('seekBar')) {
    const bar = $('seekBar');
    bar.addEventListener('input', () => {
      state.seeking = true;
      const pct = parseInt(bar.value, 10) / 10;
      updateSeekVisual(pct);
      if (Number.isFinite(audio.duration) && audio.duration > 0) {
        $('curTime').textContent = fmtTime((pct / 100) * audio.duration);
      }
    });
    bar.addEventListener('change', () => {
      seekPlayback((parseInt(bar.value, 10) / 1000) * audio.duration);
      state.seeking = false;
    });
  }
  [$('volBar'), $('sheetVolBar')].forEach((bar) => {
    if (bar) bar.addEventListener('input', () => setVolumeUI(parseFloat(bar.value)));
  });
  [$('btnMute'), $('sheetMute')].forEach((btn) => {
    if (btn) btn.onclick = () => setVolumeUI(audio.volume > 0 ? 0 : lastNonZeroVol);
  });

  let stallTimer = null, stallRetries = 0;
  function clearStallTimer() { clearTimeout(stallTimer); stallTimer = null; }
  function armStallTimer() {
    if (stallTimer || hlsInst) return;
    const item = state.mediaItem;
    if (!item || !state.wantsPlayback || audio.paused || audio.ended) return;
    const seq = state.playSeq, startPos = audio.currentTime;
    const isSlow = item.kind === 'podcast' || item.kind === 'radio';
    const waitMs = isSlow ? 30000 : 10000;
    stallTimer = setTimeout(() => {
      stallTimer = null;
      if (hlsInst || seq !== state.playSeq || !state.wantsPlayback || audio.paused || audio.ended || !state.mediaItem) return;
      if (Number.isFinite(startPos) && Number.isFinite(audio.currentTime) && Math.abs(audio.currentTime - startPos) > 0.5) {
        if (audio.readyState < 3) armStallTimer();
        return;
      }
      if (++stallRetries > (isSlow ? 1 : 2)) {
        pausePlayback();
        showToast(tr('音频流缓冲超时，请稍后重试', 'Stream buffering timed out'), true);
        return;
      }
      if (item.kind !== 'radio') armRouteResume(seq, currentRoutePosition(), false);
      const onlineRoute = item.kind === 'online' && item.url && item.url.includes('/net/');
      const useProxy = state.usedProxyFallback || state.forceProxy || onlineRoute || !!(item.directUrl && item.url);
      if (useProxy && !state.forceProxy) state.usedProxyFallback = true;
      if (onlineRoute) {
        const nextQ = stallRetries >= 2 ? '128k' : (state.effectiveQuality === 'lossless' ? '320k' : state.effectiveQuality);
        if (nextQ !== state.effectiveQuality) { state.effectiveQuality = nextQ; renderBigMetaTags(item); }
      }
      const url = resolvedPlayUrl(item, useProxy, state.effectiveQuality, true);
      if (url) audio.src = url;
      audio.load();
      resumePlayback();
    }, waitMs);
  }
  audio.addEventListener('loadstart', () => { if (state.wantsPlayback) { setBuffering(true); armStallTimer(); } });
  audio.addEventListener('waiting', () => { if (state.wantsPlayback) { setBuffering(true); armStallTimer(); } });
  audio.addEventListener('stalled', () => { if (state.wantsPlayback && !hlsInst) { if (audio.readyState < 3) setBuffering(true); armStallTimer(); } });
  audio.addEventListener('canplay', () => { clearStallTimer(); setBuffering(false); });
  audio.addEventListener('emptied', () => { clearStallTimer(); setBuffering(false); });
  audio.addEventListener('loadedmetadata', () => { trackRoutePosition(); updateMediaSessionPosition(); syncTransportStates(); });
  audio.addEventListener('ratechange', updateMediaSessionPosition);
  audio.addEventListener('seeked', () => { trackRoutePosition(); updateMediaSessionPosition(); });
  audio.addEventListener('play', () => {
    if (!state.wantsPlayback) { audio.pause(); return; }
    audio.playbackRate = isLiveTrack(currentTrack()) ? 1.0 : speedSteps[state.speedIdx];
    setPlayIcon(true);
  });
  audio.addEventListener('playing', () => {
    if (!state.wantsPlayback || audio.paused || audio.ended) return;
    clearStallTimer();
    stallRetries = 0;
    retriedOnce = false;
    setBuffering(false);
    updateMediaSessionPosition();
    state.consecErrors = 0;
    const item = state.mediaItem;
    if (!item || state.historyRecorded) return;
    state.historyRecorded = true;
    const entry = playlistItemPayload(item);
    state.history = recordLocalHistory(entry);
    if (state.activeTab === 'mine' && state.mineId === 'hist') renderFavOrHist();
  });
  audio.addEventListener('pause', () => {
    clearStallTimer();
    if (!audio.paused || !state.mediaItem) return;
    if (!isSwitchingTrack && !audio.ended && !audio.error && audio.readyState > 0) state.wantsPlayback = false;
    trackRoutePosition();
    setBuffering(false);
    setPlayIcon(false);
    updateMediaSessionPosition();
    saveCurrentProgress();
    saveQueueState(true);
  });
  audio.addEventListener('ended', () => {
    clearStallTimer();
    if (!audio.ended || !state.mediaItem || !state.wantsPlayback) return;
    setBuffering(false);
    if (state.mediaItem.kind === 'radio') {
      const item = state.mediaItem;
      if (!state.usedProxyFallback && !state.forceProxy && item.directUrl && item.url) {
        state.usedProxyFallback = true;
        const url = resolvedPlayUrl(item, true, state.effectiveQuality);
        if (url && hlsInst) { hlsInst.loadSource(url); return; }
        if (url) { audio.src = url; audio.load(); resumePlayback(); return; }
      }
      pausePlayback();
      showToast(tr('直播流已中断，请稍后重试', 'Live stream interrupted'), true);
      return;
    }
    saveCurrentProgress();
    saveQueueState(false);
    playNext(true);
  });
  let playbackProbe;
  function probePlaybackError(url) {
    if (!url) return Promise.resolve('');
    if (playbackProbe) playbackProbe.abort();
    return new Promise((resolve) => {
      const req = playbackProbe = new XMLHttpRequest();
      function finish(message) {
        if (playbackProbe === req) playbackProbe = null;
        resolve(message || '');
      }
      req.open('GET', url);
      req.timeout = 4000;
      req.setRequestHeader('Range', 'bytes=0-0');
      req.onerror = req.ontimeout = req.onabort = () => finish();
      req.onreadystatechange = () => {
        if (req.readyState < 2 || !req.status) return;
        const fallback = req.status === 403 ? tr('该曲目为 VIP 专享或受版权限制', 'VIP or copyright restricted') :
          (req.status === 429 ? tr('平台请求太频繁，正在冷却', 'Rate limited, please wait') : '');
        if (req.status < 400 || !(req.getResponseHeader('Content-Type') || '').includes('application/json') || req.responseText.length > 4096) {
          finish(fallback);
          req.abort();
        } else if (req.readyState === 4) {
          let message;
          try { message = JSON.parse(req.responseText).error; } catch (_) {}
          finish(message || fallback);
        }
      };
      req.send();
    }).catch(() => '');
  }

  audio.addEventListener('error', async () => {
    const item = state.mediaItem;
    const error = audio.error;
    if (!item || !error || !state.wantsPlayback) return;
    const seq = state.playSeq, request = playbackRequest;
    const stillFailed = () => seq === state.playSeq && request === playbackRequest && state.wantsPlayback && audio.error === error;
    clearStallTimer();
    setBuffering(false);
    if (!navigator.onLine && item.kind !== 'library') {
      state.waitOnlineResume = true;
      showToast(tr('网络已断开，恢复后自动续播', 'Network offline — will resume when back online'), true);
      return;
    }
    const reroute = (url) => {
      if (!stillFailed()) return;
      if (item.kind !== 'radio') armRouteResume(seq, currentRoutePosition(), false);
      if (url) audio.src = url;
      audio.load();
      resumePlayback();
    };
    // 网络抖动先原地刷新直链重试一次，再降档或走代理。
    if (!retriedOnce && item.kind === 'online' && error.code !== 4) {
      retriedOnce = true;
      clearTimeout(autoSkipTimer);
      autoSkipTimer = setTimeout(() => { autoSkipTimer = null; reroute(resolvedPlayUrl(item, state.usedProxyFallback, state.effectiveQuality, true)); }, 800);
      return;
    }
    const onlineRoute = item.kind === 'online' && item.url && item.url.includes('/net/');
    if (!state.usedProxyFallback && !state.forceProxy && (onlineRoute || (item.directUrl && item.url))) {
      const q = (onlineRoute && state.effectiveQuality === 'lossless') ? '320k' : state.effectiveQuality;
      const url = resolvedPlayUrl(item, true, q);
      if (url) {
        state.usedProxyFallback = true;
        if (q !== state.effectiveQuality) { state.effectiveQuality = q; renderBigMetaTags(item); }
        reroute(url);
        return;
      }
    }
    if (onlineRoute && state.effectiveQuality !== '128k') {
      const url = resolvedPlayUrl(item, state.usedProxyFallback, '128k');
      if (url) {
        state.effectiveQuality = '128k';
        renderBigMetaTags(item);
        reroute(url);
        return;
      }
    }
    if (item.source && sourceMetaMap[item.source] && sourceMetaMap[item.source].loginMode && sourceMetaMap[item.source].loginMode !== 'none') loadVips();
    const specificErr = await probePlaybackError(audio.currentSrc || audio.src);
    if (!stillFailed()) return;
    state.consecErrors++;
    const errMsg = specificErr || tr('当前音频暂时无法播放', 'Audio unavailable');
    const mode = PLAY_MODES[state.playModeIdx].id;
    const len = state.queue.length;
    let target = -1;
    if (len > 1 && state.consecErrors < 3 && item.kind !== 'radio' && mode !== 'single') {
      if (mode === 'shuffle' && item.kind !== 'podcast') {
        target = (state.current + 1 + Math.floor(Math.random() * (len - 1))) % len;
      } else if (mode === 'shuffle') {
        let count = 0;
        state.queue.forEach((entry, i) => {
          if (i !== state.current && entry.kind === 'podcast' && Math.random() * ++count < 1) target = i;
        });
      } else {
        const next = (state.current + 1) % len;
        if ((next || mode !== 'order') && (item.kind !== 'podcast' || state.queue[next].kind === 'podcast')) target = next;
      }
    }
    if (target >= 0) {
      showToast(errMsg + tr('，已自动切换下一首', ', skipping to next'), true);
      playIndex(target);
      return;
    }
    pausePlayback();
    showToast(errMsg + tr('，请切换其他曲目或稍后重试', ', please try another track'), true);
  });
  const timeUI = { cur: '', tot: '', val: -1, buf: -1, live: false };
  audio.addEventListener('progress', () => {
    if (!Number.isFinite(audio.duration) || audio.duration <= 0 || !audio.buffered || !audio.buffered.length) return;
    const end = audio.buffered.end(audio.buffered.length - 1);
    const pct = Math.round(Math.max(0, Math.min(100, (end / audio.duration) * 100)));
    if (pct === timeUI.buf) return;
    timeUI.buf = pct;
    $('seekBar').style.setProperty('--buf', pct + '%');
  });
  const elCurTime = $('curTime'), elTotTime = $('totTime');
  function paintTimeUI() {
    if (!state.mediaItem) return;
    if (isLiveTrack(state.mediaItem)) {
      if (!timeUI.live) {
        timeUI.live = true;
        $('seekBar').value = '0';
        updateSeekVisual(0);
      }
      return;
    }
    const t = Number.isFinite(audio.currentTime) ? audio.currentTime : 0;
    const dur = Number.isFinite(audio.duration) ? audio.duration : 0;
    const cur = fmtTime(t);
    if (cur !== timeUI.cur) {
      timeUI.cur = cur;
      elCurTime.textContent = cur;
    }
    if (dur > 0) {
      if (timeUI.live) { timeUI.live = false; timeUI.tot = ''; timeUI.val = -1; }
      const tot = fmtTime(dur);
      if (tot !== timeUI.tot) {
        timeUI.tot = tot;
        elTotTime.textContent = tot;
      }
      const val = Math.round((t / dur) * 1000);
      if (val === timeUI.val) return;
      timeUI.val = val;
      $('seekBar').value = String(val);
      updateSeekVisual(val / 10);
    } else if (!timeUI.live) {
      timeUI.live = true;
      timeUI.tot = '00:00';
      elTotTime.textContent = '00:00';
      $('seekBar').value = '0';
      updateSeekVisual(0);
    }
  }
  audio.addEventListener('timeupdate', () => {
    trackRoutePosition();
    if (!state.seeking) {
      if (audio.currentTime > 3 && Number.isFinite(audio.duration) && audio.duration - audio.currentTime > 10) prefetchNextTrack();
      paintTimeUI();
    }
    syncLyricHighlight(audio.currentTime);
  });
  // 只在关键事件落盘：切后台、关闭/刷新、暂停、播完、切歌。
  const saveNow = () => { flushVolumeSave(); trackRoutePosition(); saveCurrentProgress(); saveQueueState(true); };
  document.addEventListener('visibilitychange', () => { if (document.hidden) saveNow(); });
  window.addEventListener('pagehide', saveNow);
  window.addEventListener('beforeunload', saveNow);

  function closeTopOverlay() {
    const top = topOverlay();
    if (!top) return false;
    if (top.querySelector('[data-dl-close]')) top.querySelector('[data-dl-close]').click();
    else closeOverlay(top);
    return true;
  }
  window.addEventListener('keydown', (e) => {
    if (e.isComposing) return;
    const t = e.target || {};
    if (e.key === 'Escape') {
      if (closeTopOverlay()) { e.preventDefault(); return; }
      const exits = {
        online: () => (state.onlineMode !== 'board' || state.boardQuery) && ($('searchInput').value = '', showCurrentBoard(), true),
        library: () => $('localFilter')?.value && ($('localFilter').value = '', refreshLocal(), true),
        podcast: () => state.podcastListMode === 'search' && ($('podcastDiscoverInput').value = '', searchPodcasts(''), true),
        radio: () => state.radioListMode === 'search' && ($('radioFilter').value = '', searchRadios(''), true),
        mine: () => $('mineFilter')?.value && ($('mineFilter').value = '', renderFavOrHist(true), true),
      };
      if (exits[state.activeTab]?.()) { if (t.blur) t.blur(); e.preventDefault(); }
      return;
    }
    if (e.altKey || document.querySelector('.modal-backdrop.open')) return;
    const tag = (t.tagName || '').toUpperCase();
    if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || t.isContentEditable) return;
    const mod = e.ctrlKey || e.metaKey;
    if (mod && !e.shiftKey) {
      if (!IS_IOS && (e.key === 'ArrowUp' || e.key === 'ArrowDown')) { e.preventDefault(); setVolumeUI(audio.volume + (e.key === 'ArrowUp' ? 0.05 : -0.05)); }
      return;
    }
    if (e.shiftKey && !mod) {
      if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
        const cur = currentTrack();
        if (cur && !isLiveTrack(cur)) { e.preventDefault(); seekPlayback((audio.currentTime || 0) + (e.key === 'ArrowRight' ? 1 : -1) * (cur.kind === 'podcast' ? 15 : 5)); }
      }
      return;
    }
    if (mod || e.shiftKey || e.repeat) return;
    if ((tag === 'BUTTON' || tag === 'A') && (e.code === 'Space' || e.key === 'Enter')) return;
    const sheetOpen = $('sheetBackdrop').classList.contains('open');
    if (e.code === 'Space') { e.preventDefault(); togglePlay(); }
    else if (e.key === 'ArrowLeft') { e.preventDefault(); playPrev(); }
    else if (e.key === 'ArrowRight') { e.preventDefault(); playNext(false); }
    else if ((e.key === 'm' || e.key === 'M') && !IS_IOS) { setVolumeUI(audio.volume > 0 ? 0 : lastNonZeroVol); }
    else if (e.key === 'f' || e.key === 'F') { toggleCurrentFav(); }
    else if (e.key === 'i' || e.key === 'I') { const cur = currentTrack(); if (cur) openTrackInfo(cur); }
    else if ((e.key === 'r' || e.key === 'R') && !sheetOpen) { e.preventDefault(); refreshCurrentTab(); }
    else if (e.key === 'l' || e.key === 'L' || e.key === 'q' || e.key === 'Q') {
      const wantQ = e.key === 'q' || e.key === 'Q';
      if (!wantQ && sheetCols() === 1 && !supportsLyrics(currentTrack())) toggleNowPlayingPanel('cover', false);
      else toggleNowPlayingPanel(wantQ ? 'queue' : 'lyric', false);
    } else if (e.key >= '1' && e.key <= '5') {
      const btns = [...document.querySelectorAll('.tab-btn')].filter((b) => b.offsetParent !== null);
      const target = btns[Number(e.key) - 1]?.dataset?.tab;
      if (target) { e.preventDefault(); switchTab(target); }
    } else if (e.key === '/' && !sheetOpen) {
      const el = $({ online: 'searchInput', library: 'localFilter', podcast: 'podcastDiscoverInput', radio: 'radioFilter', mine: 'mineFilter' }[state.activeTab]);
      if (el && el.offsetParent !== null) { e.preventDefault(); el.focus(); ({ online: searchHist, podcast: podcastHist, radio: radioHist }[state.activeTab]?.show()); }
    }
  });
  window.addEventListener('mouseup', (e) => {
    if (e.button === 3 && topOverlay() === $('sheetBackdrop')) {
      e.preventDefault();
      closeSheet();
    }
  });

  // 搜索框内右置放大镜与清空按钮。
  document.querySelectorAll('.bar').forEach((bar) => {
    const wrap = bar.querySelector('.field-wrap'), input = wrap && wrap.querySelector('input');
    if (!wrap || !input) return;
    const ico = Object.assign(document.createElement('span'), { className: 'field-ico-search', innerHTML: '<svg aria-hidden="true" class="ico" width="16" height="16"><use href="#i-search"/></svg>' });
    const clr = Object.assign(document.createElement('button'), { type: 'button', className: 'field-clear', innerHTML: '<svg aria-hidden="true" class="ico" width="14" height="14"><use href="#i-close"/></svg>' });
    clr.setAttribute('aria-label', tr('清空', 'Clear'));
    clr.onclick = () => { input.value = ''; input.dispatchEvent(new Event('input', { bubbles: true })); input.focus(); };
    wrap.insertBefore(ico, wrap.querySelector('.field-go'));
    wrap.insertBefore(clr, wrap.querySelector('.field-go'));
  });

  // 中文输入法回车选词不应触发搜索；发现与播客清空输入框自动退出搜索。
  [
    ['searchInput', () => (state.onlineMode !== 'board' || state.boardQuery) && showCurrentBoard()],
    ['podcastDiscoverInput', () => state.podcastListMode === 'search' && searchPodcasts('')],
    ['radioFilter'],
    ['localFilter'],
    ['mineFilter'],
  ].forEach(([id, onClear]) => {
    const el = $(id);
    if (!el) return;
    el.addEventListener('keydown', (e) => { if (e.key === 'Enter' && e.isComposing) e.preventDefault(); });
    if (onClear) el.addEventListener('input', () => { if (!el.value) onClear(); });
  });
  bindHScroll($('sourceBar'));
  const npCover = document.querySelector('.np-cover');
  if (npCover) {
    let swipeX = 0, swipeY = 0, swiping = false;
    npCover.addEventListener('touchstart', (e) => {
      if (e.touches.length !== 1) { swiping = false; return; }
      swipeX = e.touches[0].clientX;
      swipeY = e.touches[0].clientY;
      swiping = true;
    }, { passive: true });
    npCover.addEventListener('touchend', (e) => {
      if (!swiping || !e.changedTouches.length) return;
      swiping = false;
      const dx = e.changedTouches[0].clientX - swipeX;
      const dy = e.changedTouches[0].clientY - swipeY;
      if (Math.abs(dx) < 60 || Math.abs(dx) < Math.abs(dy) * 1.5) return;
      if (dx < 0) playNext(false);
      else playPrev();
    }, { passive: true });
  }
  const floatPlayerEl = document.querySelector('.float-player');
  let dockRaf = 0;
  if (floatPlayerEl && typeof ResizeObserver === 'function') {
    new ResizeObserver(() => {
      if (dockRaf) return;
      dockRaf = requestAnimationFrame(() => { dockRaf = 0; syncDockTools(); });
    }).observe(floatPlayerEl);
  }
  let resizeRaf = 0;
  window.addEventListener('resize', () => {
    if (resizeRaf) return;
    resizeRaf = requestAnimationFrame(() => {
      resizeRaf = 0;
      closeRegionPopover(); Object.values(chipStrips).forEach(([, sync]) => sync());
      syncDockTools();
    });
  }, { passive: true });

  window.addEventListener('offline', () => setOffline(true));
  window.addEventListener('online', () => {
    failedPics.clear();
    if (state.offline) loadInitial();
    if (state.waitOnlineResume && state.wantsPlayback && state.current >= 0) {
      state.waitOnlineResume = false;
      const item = currentTrack();
      const pos = item && item.kind !== 'radio' ? currentRoutePosition() : 0;
      playIndex(state.current);
      if (pos > 0) armRouteResume(state.playSeq, pos, false);
    }
  });

  restoreQueueState();
  syncDockTools();
  void loadFavoritesAndHistory();
  renderLyricDrawer();
  renderQueue();
  loadInitial();
