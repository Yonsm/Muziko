  let radioLoadPromise = null, radiosLoaded = false;
  async function ensureRadiosLoaded() {
    if (!hasSource('radio')) return;
    if (!radiosLoaded && !radioLoadPromise) {
      if (state.activeTab === 'radio' && !feedIsRemote('radio', state.radioSourceFilter)) {
        setListLoading($('radioList'));
      }
      radioLoadPromise = rpc('radios', {}, undefined, getApiTimeoutMs()).then((d) => {
        if (!Array.isArray(d.list) && d.list !== null) throw new Error(tr('响应格式不正确', 'Invalid response format'));
        state.radios = (d.list || []).map(normalizeRadioItem);
        radiosLoaded = true;
      }).finally(() => { radioLoadPromise = null; });
    }
    try {
      await radioLoadPromise;
      if (state.activeTab === 'radio' && !feedIsRemote('radio', state.radioSourceFilter)) {
        if (radioRenderedSrc !== state.radioSourceFilter || $('radioList')?.dataset.loading) {
          renderRadioBoards();
          renderRadios();
        } else {
          renderAllHighlights();
        }
      } else if (!radioBoardRequest) {
        clearListLoading($('radioList'));
      }
    } catch (err) {
      if (state.activeTab === 'radio' && !feedIsRemote('radio', state.radioSourceFilter)) {
        renderListError($('radioList'), formatApiError(err, tr('精选电台加载', 'Featured stations load')), true, () => { radiosLoaded = false; ensureRadiosLoaded(); });
      } else if (!radioBoardRequest) {
        clearListLoading($('radioList'));
      }
    }
  }

  let podcastFeedPromise = null, podcastFeedsLoaded = false;
  async function ensurePodcastFeedsLoaded() {
    if (!hasSource('podcast')) return;
    if (!podcastFeedsLoaded && !podcastFeedPromise) {
      if (state.activeTab === 'podcast' && !feedIsRemote('podcast', state.podcastSourceFilter)) {
        setListLoading($('podcastList'));
      }
      podcastFeedPromise = rpc('podcasts', {}, undefined, getApiTimeoutMs()).then((d) => {
        if (!Array.isArray(d.list) && d.list !== null) throw new Error(tr('响应格式不正确', 'Invalid response format'));
        state.podcastFeeds = d.list || [];
        podcastFeedsLoaded = true;
      }).finally(() => { podcastFeedPromise = null; });
    }
    try {
      await podcastFeedPromise;
      if (state.activeTab === 'podcast' && !feedIsRemote('podcast', state.podcastSourceFilter)) {
        if (podcastRenderedKey !== state.podcastSourceFilter + ':feeds' || $('podcastList')?.dataset.loading) {
          renderPodcastBoards();
          renderPodcastFeedList();
        } else {
          renderAllHighlights();
        }
      } else if (!podcastBoardRequest) {
        clearListLoading($('podcastList'));
      }
    } catch (err) {
      if (state.activeTab === 'podcast' && !feedIsRemote('podcast', state.podcastSourceFilter)) {
        renderListError($('podcastList'), formatApiError(err, tr('精选播客加载', 'Featured podcasts load')), true, () => { podcastFeedsLoaded = false; ensurePodcastFeedsLoaded(); });
      } else if (!podcastBoardRequest) {
        clearListLoading($('podcastList'));
      }
    }
  }

  async function loadFavoritesAndHistory() {
    const data = loadPersonal();
    state.history = data.history;
    state.playlists = data.playlists;
    state.favKeys = new Set([...builtinPlaylistItems('fav'), ...podcastFavEpisodes()].map(itemKey));
    state.progressMap = data.progress;
    if (!isBuiltinMineId(state.mineId) && !state.playlists.some((p) => p.id === state.mineId)) {
      mineTabUserPicked = false;
      state.mineId = resolveMineDefaultMode();
    } else if (isBuiltinMineId(state.mineId) && !mineTabUserPicked) {
      state.mineId = resolveMineDefaultMode();
    }
    renderFavOrHist();
  }
  // 另一个标签页改动本机数据时刷新内存快照，避免相互覆盖。
  const DATA_KEYS = [KEY_HIST, KEY_PLAYLISTS, KEY_PROGRESS];
  window.addEventListener('storage', (e) => {
    if (e.key === 'sort' || e.key === null) { const s = localStorage.getItem('sort'), ns = SORT_MODES.includes(s) ? s : ''; if (ns !== state.sort) { state.sort = ns; state.queue._plKey = ''; if (state.activeTab === 'library') applyLocalSort(); else if (state.activeTab === 'mine') renderFavOrHist(true); } }
    if (e.key === KEY_INITED || e.key === null) {
      try {
        const q = JSON.parse(localStorage.getItem(KEY_QUEUE) || 'null');
        state.queue = q && Array.isArray(q.queue) ? q.queue : [];
        state.current = q && Number.isInteger(q.index) && q.index >= 0 && q.index < state.queue.length ? q.index : (state.queue.length ? 0 : -1);
      } catch (_) { state.queue = []; state.current = -1; }
      markQueueDirty();
      dataRevision = currentDataRevision();
      renderQueue();
    }
    if (e.key !== null && e.key !== KEY_INITED && DATA_KEYS.indexOf(e.key) < 0) return;
    personalCache = null;
    progressCache = null;
    void loadFavoritesAndHistory().then(renderAllHighlights);
  });

  const feedMetaMap = { radio: {}, podcast: {} };
  const feedMeta = (kind, id) => (feedMetaMap[kind] && feedMetaMap[kind][id]) || null;
  const feedLabel = (kind, id) => {
    const m = feedMeta(kind, id);
    return (m && (m.short || m.name)) || (id ? id.toUpperCase() : '');
  };
  const feedIsRemote = (kind, id) => { const m = feedMeta(kind, id); return m ? !!m.remote : false; };
  const feedRegionId = (kind) => {
    const map = feedMetaMap[kind] || {};
    for (const id of Object.keys(map)) { if (map[id] && map[id].region) return id; }
    return '';
  };

  function applyHealth(health) {
    if (!health) return;
    state.health = Object.assign({ readOnly: state.readOnly, plugins: (state.health && state.health.plugins) || [] }, health);
    state.readOnly = Boolean(state.health.readOnly);
    state.sources = Array.isArray(health.sources) ? health.sources : ['library'];
    state.libraryWritable = health.libraryStatus !== 'disabled';
    Object.keys(sourceMetaMap).forEach((k) => { delete sourceMetaMap[k]; });
    Object.keys(srcNames).forEach((k) => { delete srcNames[k]; });
    feedMetaMap.radio = {};
    feedMetaMap.podcast = {};
    if (Array.isArray(health.sourceMeta)) {
      health.sourceMeta.forEach((m) => {
        if (!m || !m.id) return;
        if (m.kind === 'radio' || m.kind === 'podcast') {
          feedMetaMap[m.kind][m.id] = m;
          return;
        }
        sourceMetaMap[m.id] = m;
        srcNames[m.id] = m.short || m.name || m.id.toUpperCase();
      });
    }
    state.onlineSources = Array.isArray(health.onlineSources) ? health.onlineSources : [];
    state.podcastSources = Array.isArray(health.podcastSources) ? health.podcastSources : [];
    state.radioSources = Array.isArray(health.radioSources) ? health.radioSources : [];
    if (state.onlineSource && !state.onlineSources.includes(state.onlineSource)) state.onlineSource = null;
    libraryScanning = !!health.libraryScanning;
    if (libraryScanning) syncLocalScanBar(true);
    try { localStorage.setItem(KEY_BOOT, JSON.stringify([state.onlineSources, srcNames, state.podcastSources, state.radioSources, state.sources, state.libraryWritable, feedMetaMap])); } catch (_) {}
    renderLocalDirBtn();
    renderSourceBar();
    renderPodcastSources();
    renderRadioSources();
    if (Array.isArray(health.vips)) { applyVipsList(health.vips, true); if (!state.readOnly && health.vips.some((a) => a.loggedIn)) void loadVips(true); }
    else renderVipCard();
  }

  function applySourcesReload(health) {
    if ($('localFilter')) $('localFilter').value = '';
    boardsRequest = null; beginOnline('board'); state.boards = []; state.activeBoard = ''; state.boardTracks = []; state.boardQuery = ''; state.cloudPlaylists = {}; state.cloudPlLoading = {}; state.cloudPlErrors = {}; state.search = []; state.searchHasMore = false; searchOffset = 0;
    beginRadioSession(); radioRenderedSrc = ''; clearListLoading($('radioList')); state.radios = []; radiosLoaded = false; state.radioCat = ''; state.radioBoards = []; state.radioBoard = ''; state.radioList = [];
    beginPodcastSession(); podcastRenderedKey = ''; clearListLoading($('podcastList')); state.podcastFeeds = []; podcastFeedsLoaded = false; state.podcastCat = ''; state.podcastBoards = []; state.podcastBoard = ''; state.podcastList = [];
    state.vips = [];
    const prevTab = state.activeTab;
    applyHealth(health); applyTabVisibility(); renderBoardTabs(); renderPodcastBoards(); renderRadioBoards();
    showToast(health.message || tr('音源配置已更新', 'Sources updated'));
    const [tab, id] = (health.focus || '').split(':');
    if (tab && state.sources.includes(tab)) {
      if (tab === 'online' && id && state.onlineSources.includes(id)) { state.onlineSource = id; try { saveLocalValue('online_source', id); } catch (_) {} renderSourceBar(); }
      else if (tab === 'podcast' && id && state.podcastSources.includes(id)) { state.podcastSourceFilter = id; savePodcastSource(id); renderPodcastSources(); }
      else if (tab === 'radio' && id && state.radioSources.includes(id)) { state.radioSourceFilter = id; saveRadioSource(id); renderRadioSources(); }
      if (state.activeTab === tab) refreshCurrentTab(); else switchTab(tab);
      return true;
    }
    if (state.activeTab !== 'library' && state.activeTab === prevTab) refreshCurrentTab();
    return false;
  }

  async function loadInitial() {
    syncHeaderBar(true);
    try {
      const resp = await rpc('health', {}, undefined, 10000);
      const health = Object.assign({}, resp.health || resp, { readOnly: !!resp.readOnly, plugins: Array.isArray(resp.plugins) ? resp.plugins : [] });
      state.readOnly = Boolean(health.readOnly);
      if (await maybeAutoImportFromServer()) return;
      applyHealth(health);
      setOffline(false);
      void loadUpdatePrefs(); scheduleAutoUpdateCheck();
      applyTabVisibility();
      if (state.activeTab !== 'mine') void loadFavoritesAndHistory().then(renderAllHighlights);
      const restored = currentTrack();
      if (restored && !state.lrcLines.length) loadCoverAndLyric(restored);
      if (!restored) $('nowSub').textContent = idleSubtitle();
    } catch (err) {
      if (err && err.status === 401) {
        setOffline(true);
        showToast(tr('访问令牌无效或缺失，请使用正确的 /<token> 入口访问', 'Invalid or missing token — open via /<token>'), true);
        return;
      }
      // 服务不可达时保留在当前页签，避免强制跳走；点品牌标仍可进入设置。
      setOffline(true);
      void loadFavoritesAndHistory().then(renderAllHighlights);
      if (!state.activeTab) applyTabVisibility();
      showToast(formatApiError(err, tr('连接服务', 'Connect')), true);
    } finally {
      syncHeaderBar(false);
    }
  }

  function locatePlayingInQueue(smooth = false) {
    const activeRow = $('queueBody') && $('queueBody').querySelector('.row.playing');
    if (activeRow) activeRow.scrollIntoView({ block: 'center', behavior: smooth ? 'smooth' : 'instant' });
  }
  const sheetSegEl = $('sheetSeg');
  const sheetTopEl = document.querySelector('#sheetBackdrop .sheet-top');
  const headerInnerEl = document.querySelector('header .header-inner');
  state.sheetMode = 'cover';
  function syncDockTools() {
    const fp = document.querySelector('.float-player');
    const winW = window.innerWidth || 0;
    const isCompact = winW <= 430;
    const playerW = (fp && fp.clientWidth) ? fp.clientWidth : Math.max(0, winW - 32);
    let left = playerW - 410;
    const tools = { fav: false, loop: false, speed: false, sleep: false, volMute: false, volSlider: false };
    const cands = [
      ['fav', 36, true],
      ['loop', 36, true],
      ['speed', 44, true],
      ['sleep', 36, true],
      ['volMute', 32, !IS_IOS],
      ['volSlider', 74, !IS_IOS],
    ];
    for (const [key, cost, enabled] of cands) {
      if (!enabled) continue;
      if (left < cost) break;
      left -= cost;
      tools[key] = true;
    }
    state.dockTools = tools;
    const setDisp = (id, show) => { const el = $(id); if (el) el.style.display = show ? '' : 'none'; };
    setDisp('btnLyric', !isCompact);
    setDisp('btnDockFav', tools.fav);
    setDisp('btnLoop', tools.loop);
    setDisp('btnSpeed', tools.speed);
    setDisp('btnSleep', tools.sleep);
    setDisp('dockVolBox', tools.volMute);
    if ($('dockVolBox')) $('dockVolBox').classList.toggle('is-mute-only', tools.volMute && !tools.volSlider);
    const overflowIds = [['embLoop', !tools.loop], ['embSpeed', !tools.speed], ['embSleep', !tools.sleep]];
    const overflowCount = overflowIds.filter(([, on]) => on).length;
    const primary = $('npDeckPrimary'), overflowRow = $('npDeckOverflow');
    if (primary && overflowRow) {
      const mergeOne = overflowCount === 1;
      for (const [id, on] of overflowIds) {
        const el = $(id);
        if (!el) continue;
        el.style.display = on ? '' : 'none';
        const target = (on && mergeOne) ? primary : overflowRow;
        if (el.parentElement !== target) target.appendChild(el);
      }
      overflowRow.style.display = overflowCount >= 2 ? '' : 'none';
    }
    if ($('sheetVolBox')) $('sheetVolBox').classList.toggle('is-dock-shown', tools.volSlider);
  }
  function syncSheetDockActive() {
    const open = $('sheetBackdrop').classList.contains('open');
    const cols = sheetCols();
    const eff = (cols === 2 && state.sheetMode !== 'queue') ? 'lyric' : state.sheetMode;
    if ($('btnLyric')) {
      const canLyric = supportsLyrics(currentTrack());
      $('btnLyric').classList.toggle('active', canLyric && (open ? (cols === 3 || eff === 'lyric') : state.lrcLines.length > 0));
    }
    if ($('btnQueue')) $('btnQueue').classList.toggle('active', open && (cols === 3 || eff === 'queue'));
  }
  function syncSheetSegMount() {
    if (!sheetSegEl || !sheetTopEl || !headerInnerEl) return;
    const embedded = $('sheetBackdrop').classList.contains('open') && isWideSheet();
    if (embedded) {
      if (sheetSegEl.parentElement !== headerInnerEl) headerInnerEl.appendChild(sheetSegEl);
    } else if (sheetSegEl.parentElement !== sheetTopEl) {
      sheetTopEl.insertBefore(sheetSegEl, $('btnQueueMore') || null);
    }
    syncSheetDockActive();
  }
  function syncSheetLayout() {
    const cols = sheetCols();
    const eff = (cols === 2 && state.sheetMode !== 'queue') ? 'lyric' : state.sheetMode;
    if ($('sheetLayout')) $('sheetLayout').dataset.mode = eff;
    const locked = cols === 3;
    if (sheetSegEl) sheetSegEl.classList.toggle('is-locked', locked);
    if ($('sheetTabCover')) {
      $('sheetTabCover').style.display = cols === 2 ? 'none' : '';
      $('sheetTabCover').classList.toggle('active', !locked && eff === 'cover');
      $('sheetTabCover').disabled = locked;
    }
    if ($('sheetTabLyric')) {
      $('sheetTabLyric').classList.toggle('active', !locked && eff === 'lyric');
      $('sheetTabLyric').disabled = locked;
    }
    if ($('sheetTabQueue')) {
      $('sheetTabQueue').classList.toggle('active', !locked && eff === 'queue');
      $('sheetTabQueue').disabled = locked;
    }
    if ($('btnQueueMore')) $('btnQueueMore').style.display = (queueVisible() && state.queue.length > 0) ? '' : 'none';
    syncSheetDockActive();
  }
  function openSheet(mode) {
    closeRegionPopover();
    const cols = sheetCols();
    const norm = mode === 'queue' ? 'queue' : (mode === 'lyric' ? 'lyric' : 'cover');
    state.sheetMode = (cols === 2 && norm === 'cover') ? 'lyric' : norm;
    const wasOpen = $('sheetBackdrop').classList.contains('open');
    openOverlay($('sheetBackdrop'), cols >= 2 ? null : $('btnCloseSheet'));
    syncSheetLayout();
    syncDockTools();
    if (queueVisible()) {
      renderQueue();
      if (!wasOpen || state.sheetMode === 'queue') requestAnimationFrame(() => locatePlayingInQueue(false));
    } else {
      clearQueueDrag();
    }
    if (state.activeLrcIdx >= 0 && (cols >= 2 || state.sheetMode === 'lyric')) {
      requestAnimationFrame(() => scrollLyricTo(state.activeLrcIdx, false));
    }
  }
  const onSheetBreakpointChange = () => {
    syncOverlayLock();
    if ($('sheetBackdrop').classList.contains('open')) {
      syncSheetLayout();
      if (queueVisible()) renderQueue();
    }
    syncDockTools();
  };
  [wideSheetMql, threeColMql].forEach((mql) => {
    if (!mql) return;
    if (typeof mql.addEventListener === 'function') mql.addEventListener('change', onSheetBreakpointChange);
    else if (typeof mql.addListener === 'function') mql.addListener(onSheetBreakpointChange);
  });
  const closeSheet = () => closeOverlay($('sheetBackdrop'));
  document.querySelectorAll('.sheet-backdrop').forEach((box) => {
    const top = box.querySelector('.sheet-top'), card = box.querySelector('.sheet');
    if (!top || !card) return;
    let y0 = null, dy = 0;
    top.addEventListener('touchstart', (e) => { if (e.touches.length === 1) { y0 = e.touches[0].clientY; dy = 0; } }, { passive: true });
    top.addEventListener('touchmove', (e) => { if (y0 === null) return; dy = Math.max(0, e.touches[0].clientY - y0); if (dy > 4) { card.style.transition = 'none'; card.style.transform = 'translateY(' + dy + 'px)'; } }, { passive: true });
    const end = () => { if (y0 === null) return; const close = dy > 64; y0 = null; dy = 0; card.style.transition = ''; card.style.transform = ''; if (close) closeSheet(); };
    top.addEventListener('touchend', end, { passive: true });
    top.addEventListener('touchcancel', end, { passive: true });
  });
  const toggleNowPlayingPanel = (panel, fromMini) => {
    const open = $('sheetBackdrop').classList.contains('open');
    const cols = sheetCols();
    const curEff = (cols === 2 && state.sheetMode !== 'queue') ? 'lyric' : state.sheetMode;
    if (open && (cols === 3 || curEff === panel || (fromMini && cols >= 2))) { closeSheet(); return; }
    openSheet(panel);
  };
  const openNowPlayingFromBar = () => toggleNowPlayingPanel(sheetCols() >= 2 ? 'lyric' : 'cover', true);
  $('nowBox').onclick = openNowPlayingFromBar;
  $('nowBox').addEventListener('keydown', (e) => {
    if (e.key !== 'Enter' && e.key !== ' ') return;
    e.preventDefault();
    openNowPlayingFromBar();
  });
  $('btnLyric').onclick = () => { if (supportsLyrics(currentTrack())) toggleNowPlayingPanel('lyric', false); };
  $('btnQueue').onclick = () => toggleNowPlayingPanel('queue', false);
  const toggleCurrentFav = () => { const cur = currentTrack(); if (cur) toggleFavorite(cur); };
  $('sheetFav').onclick = toggleCurrentFav;
  if ($('embFav')) $('embFav').onclick = toggleCurrentFav;
  if ($('btnDockFav')) $('btnDockFav').onclick = toggleCurrentFav;
  if ($('sheetTabCover')) $('sheetTabCover').onclick = () => openSheet('cover');
  if ($('sheetTabLyric')) $('sheetTabLyric').onclick = () => openSheet('lyric');
  $('sheetTabQueue').onclick = () => openSheet('queue');
  document.querySelector('.np-cover').onclick = () => {
    const cols = sheetCols();
    if (cols === 2) openSheet(state.sheetMode === 'queue' ? 'lyric' : 'queue');
    else if (cols === 1) openSheet('lyric');
  };
  $('lrcWrap').onclick = (e) => { if (sheetCols() === 1 && !e.target.closest('.lrc-line')) openSheet('cover'); };

  function shuffleQueue() {
    if (state.queue.length < 2) return;
    const cur = currentTrack();
    const rest = state.queue.filter((_, idx) => idx !== state.current);
    for (let i = rest.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      const tmp = rest[i]; rest[i] = rest[j]; rest[j] = tmp;
    }
    markQueueDirty();
    if (cur) { state.queue = [cur].concat(rest); state.current = 0; }
    else { state.queue = rest; state.current = -1; }
    saveQueueState(true);
    renderQueue();
    renderAllHighlights();
    showToast(tr('已随机打乱待播队列', 'Queue shuffled'));
  }
  function sortQueue(mode) {
    if (state.queue.length < 2) return;
    const cur = currentTrack();
    markQueueDirty();
    state.queue = sortList(state.queue, mode);
    state.queue._sort = mode;
    state.current = cur ? state.queue.indexOf(cur) : -1;
    saveQueueState(true);
    renderQueue();
    renderAllHighlights();
    showToast(sortLabel(mode));
  }
  function buildQueueMenuItems() {
    const items = [], podFeed = queuePodcastFeed();
    if (podFeed) {
      const hasMix = state.podcastUnheardOnly || (state.queue.some((it) => it && it.kind === 'podcast' && podcastEpisodePlayed(it)) && state.queue.some((it) => it && it.kind === 'podcast' && !podcastEpisodePlayed(it)));
      if (hasMix) items.push(['q:unheard', state.podcastUnheardOnly ? tr('显示全部', 'Show All') : tr('只看未听', 'Unheard Only'), false, 'podcast']);
      const subbed = isPodcastSubscribed(podFeed.url);
      items.push(['q:sub', subbed ? tr('取消订阅', 'Unfollow') : tr('订阅频道', 'Follow Show'), false, subbed ? 'heart-fill' : 'heart']);
    } else if (state.queue.some((t) => t && t.kind !== 'radio' && t.kind !== 'podcast')) {
      items.push(['q:savepl', tr('存为歌单', 'Save Playlist'), false, 'playlist-add']);
    }
    if (canDownloadTracks() && state.queue.some(isDownloadableItem)) items.push(['q:dl', tr('下载全部', 'Download'), false, 'download']);
    if (items.length && (state.current >= 0 || state.queue.length >= 2)) items.push(null);
    if (state.current >= 0) items.push(['q:locate', tr('定位当前', 'Locate Track'), false, 'play']);
    if (state.queue.length >= 2) {
      items.push(['q:shuffle', tr('打乱队列', 'Shuffle Queue'), false, 'shuffle']);
      items.push(['q:sort', sortLabel(state.queue._sort || ''), false, 'sort']);
    }
    if (items.length) items.push(null);
    items.push(['q:clear', tr('清空队列', 'Clear Queue'), true, 'trash']);
    return items;
  }
  function runQueueMenuAction(act) {
    if (!act || !act.startsWith('q:')) return false;
    const op = act.slice(2), podFeed = queuePodcastFeed();
    if (op === 'unheard') { state.podcastUnheardOnly = !state.podcastUnheardOnly; clearQueueDrag(); renderQueue(); }
    else if (op === 'sub') togglePodcastSub(podFeed);
    else if (op === 'savepl') openPlaylistModal('create', state.queue.filter((t) => t && t.kind !== 'radio' && t.kind !== 'podcast'), suggestedQueuePlaylistName());
    else if (op === 'dl') enqueueDownloads(state.queue);
    else if (op === 'locate') locatePlayingInQueue(true);
    else if (op === 'shuffle') shuffleQueue();
    else if (op === 'sort') { const qModes = SORT_MODES.slice(1); sortQueue(qModes[(qModes.indexOf(state.queue._sort) + 1) % qModes.length]); }
    else if (op === 'clear') clearQueue();
    return true;
  }
  if ($('btnQueueMore')) $('btnQueueMore').onclick = (e) => {
    e.stopPropagation();
    if (!state.queue.length) return;
    openRegionPopover(e.currentTarget, buildQueueMenuItems(), null, runQueueMenuAction);
  };

  function setToolBtnLabel(id, txt) {
    const el = $(id);
    if (!el) return;
    const lbl = el.querySelector('.np-tool-lbl');
    if (lbl) lbl.textContent = txt;
    else el.textContent = txt;
  }
  function applyPlayModeUI() {
    const m = PLAY_MODES[state.playModeIdx] || PLAY_MODES[0];
    const isCustom = m.id !== 'list';
    const href = '#i-' + m.ico;
    [$('btnLoop'), $('sheetLoop'), $('embLoop')].forEach((btn) => {
      if (!btn) return;
      btn.classList.toggle('active', isCustom);
      const use = btn.querySelector('use');
      if (use && use.getAttribute('href') !== href) use.setAttribute('href', href);
    });
    $('btnLoop').title = tr('播放模式：', 'Mode: ') + m.label;
    setToolBtnLabel('sheetLoop', m.label);
    setToolBtnLabel('embLoop', m.label);
  }
  function toggleLoop() {
    state.playModeIdx = (state.playModeIdx + 1) % PLAY_MODES.length;
    const m = PLAY_MODES[state.playModeIdx];
    try { saveLocalValue('play_mode', m.id); } catch (_) {}
    applyPlayModeUI();
    showToast(m.label);
  }
  applyPlayModeUI();
  function applySpeedUI(notify) {
    const isLive = isLiveTrack(currentTrack());
    const spd = isLive ? 1.0 : (speedSteps[state.speedIdx] || 1.0);
    if (audio.playbackRate !== spd) audio.playbackRate = spd;
    const txt = (spd % 1 === 0 ? spd.toFixed(1) : String(spd)) + 'x';
    const tip = isLive ? tr('直播流不支持倍速', 'Speed unavailable for live stream') : tr('播放倍速', 'Playback speed');
    $('btnSpeed').textContent = txt;
    $('btnSpeed').disabled = isLive;
    $('btnSpeed').title = tip;
    $('btnSpeed').classList.toggle('active', !isLive && spd !== 1.0);
    [$('sheetSpeed'), $('embSpeed')].forEach((btn) => {
      if (!btn) return;
      setToolBtnLabel(btn.id, txt);
      btn.disabled = isLive;
      btn.title = isLive ? tip : tr('切换播放倍速', 'Switch playback speed');
      btn.classList.toggle('active', !isLive && spd !== 1.0);
    });
    if (notify && !isLive) {
      try { saveLocalValue('speed_idx', String(state.speedIdx)); } catch (_) {}
      showToast(tr('倍速 ', 'Speed ') + txt);
    }
  }
  syncTransportStates();
  function cycleSpeed() {
    if (isLiveTrack(currentTrack())) return;
    state.speedIdx = (state.speedIdx + 1) % speedSteps.length;
    applySpeedUI(true);
  }
  let sleepEndAt = 0;
  let sleepTick = null;
  function updateSleepDisplay() {
    if (!state.sleepMinutes || !sleepEndAt) {
      $('btnSleep').title = tr('睡眠定时', 'Sleep timer');
      setToolBtnLabel('sheetSleep', tr('睡眠定时', 'Sleep'));
      setToolBtnLabel('embSleep', tr('定时', 'Sleep'));
      [$('btnSleep'), $('sheetSleep'), $('embSleep')].forEach((b) => b && b.classList.remove('active'));
      return;
    }
    const leftSec = Math.max(0, Math.ceil((sleepEndAt - Date.now()) / 1000));
    const leftMin = Math.ceil(leftSec / 60);
    $('btnSleep').title = tr('睡眠定时：剩余 ', 'Sleep: ') + leftMin + tr(' 分钟', ' min');
    setToolBtnLabel('sheetSleep', fmtTime(leftSec));
    setToolBtnLabel('embSleep', fmtTime(leftSec));
    [$('btnSleep'), $('sheetSleep'), $('embSleep')].forEach((b) => b && b.classList.add('active'));
  }
  function cycleSleep() {
    const nextIdx = (sleepSteps.indexOf(state.sleepMinutes) + 1) % sleepSteps.length;
    state.sleepMinutes = sleepSteps[nextIdx];
    clearTimeout(state.sleepTimer);
    clearInterval(sleepTick);
    sleepEndAt = 0;
    if (state.sleepMinutes > 0) {
      sleepEndAt = Date.now() + state.sleepMinutes * 60 * 1000;
      updateSleepDisplay();
      sleepTick = setInterval(updateSleepDisplay, 1000);
      showToast(state.sleepMinutes + tr(' 分钟后自动暂停', ' min sleep timer set'));
      state.sleepTimer = setTimeout(() => {
        pausePlayback();
        state.sleepMinutes = 0;
        sleepEndAt = 0;
        clearInterval(sleepTick);
        updateSleepDisplay();
        showToast(tr('睡眠定时已到，已自动暂停', 'Sleep timer ended, playback paused'));
      }, state.sleepMinutes * 60 * 1000);
    } else {
      updateSleepDisplay();
      showToast(tr('已关闭睡眠定时', 'Sleep timer off'));
    }
  }
  [$('btnLoop'), $('sheetLoop'), $('embLoop')].forEach((b) => { if (b) b.onclick = toggleLoop; });
  [$('btnSpeed'), $('sheetSpeed'), $('embSpeed')].forEach((b) => { if (b) b.onclick = cycleSpeed; });
  [$('btnSleep'), $('sheetSleep'), $('embSleep')].forEach((b) => { if (b) b.onclick = cycleSleep; });

  document.querySelectorAll('.tab-btn').forEach((btn) => { btn.onclick = () => switchTab(btn.dataset.tab); });
  $('localFilterForm').addEventListener('submit', (ev) => { ev.preventDefault(); void refreshLocal(); });
  $('localFilter').addEventListener('input', () => {
    if (!$('localFilter').value && localView && localView.q) void refreshLocal();
  });
  renderLocalDirBtn();
  $('radioFilter').addEventListener('input', () => {
    const empty = !$('radioFilter').value;
    const regionId = feedRegionId('radio');
    if (empty && state.radioListMode === 'search') {
      state.radioQuery = '';
      state.radioListMode = 'board';
      if (regionId && state.radioSourceFilter === regionId) { loadRadioBoard(state.radioBoard || ''); return; }
      renderRadioBoards();
    }
    if (!regionId || state.radioSourceFilter !== regionId) { if (state.radioListMode === 'search') renderRadioBoards(); renderRadios(); }
  });
  try {
    const b = JSON.parse(localStorage.getItem(KEY_BOOT) || '0');
    if (b) {
      state.onlineSources = b[0] || []; Object.assign(srcNames, b[1]);
      state.podcastSources = b[2] || state.podcastSources; state.radioSources = b[3] || state.radioSources;
      if (Array.isArray(b[4])) state.sources = b[4];
      if (typeof b[5] === 'boolean') state.libraryWritable = b[5];
      if (b[6]) { Object.assign(feedMetaMap.radio, b[6].radio); Object.assign(feedMetaMap.podcast, b[6].podcast); }
      applyTabVisibility(true);
    }
  } catch (_) {}
  renderSourceBar();
  const addCurrentToPlaylist = () => { const cur = currentTrack(); if (cur) addTrackToPlaylistPrompt(cur); else showToast(tr('当前未在播放', 'Not playing')); };
  if ($('sheetAddPl')) $('sheetAddPl').onclick = addCurrentToPlaylist;
  if ($('embAddPl')) $('embAddPl').onclick = addCurrentToPlaylist;
  renderVipCard();
  document.querySelectorAll('#qualityBar .qual-btn').forEach((b) => {
    b.onclick = () => {
      state.quality = b.dataset.q;
      try { saveLocalValue('quality', state.quality); } catch (_) {}
      renderVipCard();
      showToast(tr('音质已切换：', 'Quality: ') + b.textContent);
    };
  });

  if ($('accQrBox')) $('accQrBox').onclick = () => { if (qrPlatform && !qrLoading) void showQrPanel(qrPlatform); };
  if ($('btnAccTabQr')) $('btnAccTabQr').onclick = () => { if (selectedVipPlatform && vipAuthMode !== 'qr') selectVipPlatform(selectedVipPlatform, 'qr'); };
  if ($('btnAccTabManual')) $('btnAccTabManual').onclick = () => { if (selectedVipPlatform && vipAuthMode !== 'manual') selectVipPlatform(selectedVipPlatform, 'manual'); };
  if ($('btnAccLogout')) $('btnAccLogout').onclick = () => { if (selectedVipPlatform) void logoutVip(selectedVipPlatform); };
  $('btnAccSave').onclick = saveManualCookie;

  const API_ENDPOINTS = [
    { name: tr('服务健康状态', 'Service Health'), path: '/rpc/health' },
    { name: tr('官方榜单列表', 'Online Charts'), path: '/rpc/boards', feature: 'online' },
    { name: tr('会员授权状态', 'VIP Accounts'), path: '/rpc/vip', feature: 'online' },
    { name: tr('精选播客频道', 'Podcast Feeds'), path: '/rpc/podcasts', feature: 'podcast' },
    { name: tr('网络电台列表', 'Radio Stations'), path: '/rpc/radios', feature: 'radio' },
    { name: tr('本地封面图片', 'Local Artwork'), path: '/pic?file={file}', feature: 'library' },
    { name: tr('本地音频文件', 'Local Audio'), path: '/lib/{file}', feature: 'library' },
    { name: tr('网络流式代理', 'Stream Proxy'), path: '/net/{src}/{rid}', feature: 'online' },
    { name: tr('统一远程调用', 'Unified RPC'), path: '/rpc/{op}', method: 'POST' },
  ];
  let aboutSeq = 0;
  function apiHref(p) {
    return resolvedPicUrl(p);
  }
  function htmlText(value) {
    return String(value).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  }
  const UPDATE_COOLDOWN_MS = 864e5, updateState = { checking: false, info: null, autoScheduled: false };
  const normVer = (v) => String(v || '').trim().replace(/^v+/i, ''), sameVer = (a, b) => !!(normVer(a) && normVer(a).toLowerCase() === normVer(b).toLowerCase());
  const safeExtUrl = (s) => { try { const u = new URL(String(s || '').trim()); return /^https?:$/.test(u.protocol) ? u.href : ''; } catch (_) { return ''; } };
  const fmtByteSize = (n) => { const v = Number(n); return !Number.isFinite(v) || v <= 0 ? '' : v >= 1073741824 ? (v / 1073741824).toFixed(2) + ' GB' : v >= 1048576 ? (v / 1048576).toFixed(1) + ' MB' : v >= 1024 ? Math.round(v / 1024) + ' KB' : v + ' B'; };
  const fmtPublishDate = (iso) => { const s = String(iso || '').trim(), d = new Date(s); return !s ? '' : Number.isNaN(d.getTime()) ? s.slice(0, 10) : [d.getFullYear(), d.getMonth() + 1, d.getDate()].map((n, i) => i ? String(n).padStart(2, '0') : n).join('-'); };
  function renderReleaseNotesHtml(raw) {
    const text = String(raw || '').replace(/\r\n/g, '\n').trim()
      .replace(/^\*\*Full Changelog\*\*\s*[:：]\s*/gim, () => (IS_ZH ? '**完整变更记录**：' : '**Full Changelog**: '));
    if (!text) return `<p class="update-notes-empty">${htmlText(tr('暂无更新日志', 'No release notes provided.'))}</p>`;
    const fmt = (s) => {
      const re = /`([^`]+)`|\*\*([^*\n]+)\*\*|\[([^\]\n]+)\]\((https?:\/\/[^\s)]+)\)|(https?:\/\/[^\s<>()]+)/g;
      let res = '', idx = 0, match;
      while ((match = re.exec(s)) !== null) {
        if (match.index > idx) res += htmlText(s.slice(idx, match.index));
        if (match[1] !== undefined) res += `<code>${htmlText(match[1])}</code>`;
        else if (match[2] !== undefined) res += `<strong>${htmlText(match[2])}</strong>`;
        else if (match[3] !== undefined) {
          const href = safeExtUrl(match[4]);
          res += href ? `<a href="${htmlText(href)}" target="_blank" rel="noopener noreferrer">${htmlText(match[3])}</a>` : htmlText(match[0]);
        } else if (match[5] !== undefined) {
          const rawUrl = match[5].replace(/[.,;:!?)]+$/, '');
          const trail = match[5].slice(rawUrl.length);
          const href = safeExtUrl(rawUrl);
          res += (href ? `<a href="${htmlText(href)}" target="_blank" rel="noopener noreferrer">${htmlText(rawUrl)}</a>` : htmlText(rawUrl)) + htmlText(trail);
        }
        idx = re.lastIndex;
      }
      if (idx < s.length) res += htmlText(s.slice(idx));
      return res;
    };
    let out = '', inList = false, m;
    const end = () => { if (inList) { out += '</ul>'; inList = false; } };
    for (const rawLine of text.split('\n')) {
      const l = rawLine.trim();
      if (!l) end();
      else if ((m = l.match(/^#{1,6}\s+(.+)$/))) { end(); out += `<h4>${fmt(m[1])}</h4>`; }
      else if ((m = l.match(/^(?:[-*•]|\d+[.)])\s+(.+)$/))) { if (!inList) { out += '<ul>'; inList = true; } out += `<li>${fmt(m[1])}</li>`; }
      else { end(); out += `<p>${fmt(l)}</p>`; }
    }
    return end(), out;
  }
  const hasAvailableUpdate = () => !!(updateState.info?.hasUpdate && updateState.info.latestVersion && !sameVer(updateState.info.latestVersion, state.ignoredUpdateVersion));
  const hasUpdateBadge = () => !!(pendingSwWorker || hasAvailableUpdate());
  const syncUpdateSwBar = () => { if ($('updateSwBar')) $('updateSwBar').style.display = pendingSwWorker ? '' : 'none'; };
  function syncUpdateIndicators() {
    const show = hasUpdateBadge(), autoBtn = $('btnAutoUpdateToggle'), chkBtn = $('btnCheckUpdate'), on = !!state.autoCheckUpdate;
    const hasNew = hasAvailableUpdate();
    document.querySelector('.brand-main')?.classList.toggle('has-update-dot', show);
    syncUpdateSwBar();
    if (autoBtn) Object.assign(autoBtn, { textContent: tr('自动', 'Auto'), title: on ? tr('启动时自动检查更新已开启，点击关闭', 'Auto-check on launch enabled — click to disable') : tr('点击开启启动时自动检查更新', 'Click to enable auto-check on launch') }), autoBtn.classList.toggle('active', on), autoBtn.setAttribute('aria-pressed', on ? 'true' : 'false');
    if (chkBtn) {
      const checking = !!updateState.checking, badge = !checking && hasNew, lbl = $('lblCheckUpdate') || chkBtn, icoEl = chkBtn.querySelector('.ico');
      chkBtn.disabled = checking;
      chkBtn.classList.toggle('is-checking', checking);
      if (icoEl) icoEl.style.display = badge ? 'none' : '';
      lbl.textContent = badge ? normVer(updateState.info.latestVersion) : tr('检查', 'Check');
      chkBtn.title = badge ? tr('发现新版本，点击查看更新', 'New version available — click to view') : tr('手动检查更新', 'Check for updates');
      chkBtn.classList.toggle('btn-primary', badge);
      chkBtn.classList.toggle('btn-secondary', !badge);
    }
  }
  function applyUpdatePrefs(patch, persist) {
    if (!patch || typeof patch !== 'object') return;
    if (typeof patch.autoCheckUpdate === 'boolean') { state.autoCheckUpdate = patch.autoCheckUpdate; try { saveLocalValue('autoCheckUpdate', state.autoCheckUpdate ? '1' : '0'); } catch (_) {} }
    if (typeof patch.ignoredUpdateVersion === 'string') { state.ignoredUpdateVersion = normVer(patch.ignoredUpdateVersion); try { saveLocalValue('ignoredUpdateVersion', state.ignoredUpdateVersion || undefined); } catch (_) {} }
    syncUpdateIndicators();
    if (persist && !state.readOnly) rpc('store_set', patch, undefined, 5000).catch(() => {});
  }
  const loadUpdatePrefs = () => rpc('store_get', undefined, undefined, 5000).then((d) => applyUpdatePrefs(d, false)).catch(() => {});
  function openUpdateModal() {
    const info = updateState.info || {};
    if (!updateState.info && !pendingSwWorker) return;
    const set = (id, fn) => { const el = $(id); if (el) fn(el); };
    const pub = fmtPublishDate(info.publishedAt), meta = [pub && tr('发布于 ', 'Published ') + pub, info.assetName, fmtByteSize(info.assetSize)].filter(Boolean);
    const rel = safeExtUrl(info.releaseUrl), dl = safeExtUrl(info.downloadUrl);
    [['updateCurVer', tr('当前 ', 'Current ') + (normVer(info.currentVersion || info.serverCurrentVersion) || '—')], ['updateNewVer', tr('最新 ', 'Latest ') + (normVer(info.latestVersion) || '—')]].forEach(([id, t]) => set(id, (e) => { e.textContent = t; }));
    set('updateMeta', (e) => { e.textContent = meta.join(' · '); e.style.display = meta.length ? '' : 'none'; });
    syncUpdateSwBar();
    set('updateNotes', (e) => { e.innerHTML = renderReleaseNotesHtml(info.releaseNotes); e.scrollTop = 0; });
    [['btnUpdateRelease', rel], ['btnUpdateDownload', dl]].forEach(([id, u]) => set(id, (e) => { e.href = u || '#'; e.style.display = u ? '' : 'none'; }));
    set('btnUpdateIgnore', (e) => { e.style.display = info.latestVersion ? '' : 'none'; });
    openOverlay($('updateModal'), $('updateModal')?.querySelector('[data-close]'));
  }
  async function checkForUpdates({ force = false, silent = false } = {}) {
    if (updateState.checking) return null;
    updateState.checking = true; syncUpdateIndicators();
    try {
      const res = await apiReq('/api/update?platform=web&force=' + (force ? '1' : '0') + '&lang=' + (IS_ZH ? 'zh' : 'en'), 'GET', undefined, undefined, getApiTimeoutMs());
      updateState.info = res && typeof res === 'object' ? res : null;
      try { localStorage.setItem(KEY_UPDATE_CHECK_AT, String(Date.now())); } catch (_) {}
      syncUpdateIndicators();
      if (!silent) (updateState.info?.hasUpdate && updateState.info.latestVersion) ? openUpdateModal() : showToast(tr('当前已是最新版本', 'You are on the latest version'));
      return updateState.info;
    } catch (err) {
      if (!silent) showToast(formatApiError(err, tr('检查更新', 'Check for updates')), true);
      return null;
    } finally { updateState.checking = false; syncUpdateIndicators(); }
  }
  function scheduleAutoUpdateCheck() {
    if (updateState.autoScheduled) return;
    updateState.autoScheduled = true;
    setTimeout(() => { const last = Number(localStorage.getItem(KEY_UPDATE_CHECK_AT) || '0'); if (state.autoCheckUpdate && !(Number.isFinite(last) && last > 0 && Date.now() - last < UPDATE_COOLDOWN_MS)) void checkForUpdates({ silent: true }); }, 8000);
  }
  syncUpdateIndicators();
  if ($('btnAutoUpdateToggle')) $('btnAutoUpdateToggle').onclick = () => { applyUpdatePrefs({ autoCheckUpdate: !state.autoCheckUpdate }, true); showToast(state.autoCheckUpdate ? tr('已开启启动时自动检查更新', 'Auto-check updates on launch enabled') : tr('已关闭启动时自动检查更新', 'Auto-check updates on launch disabled')); };
  if ($('btnCheckUpdate')) $('btnCheckUpdate').onclick = () => { if (hasUpdateBadge()) openUpdateModal(); else void checkForUpdates({ force: true }); };
  if ($('btnUpdateIgnore')) $('btnUpdateIgnore').onclick = () => { const ver = normVer(updateState.info?.latestVersion); if (ver) { applyUpdatePrefs({ ignoredUpdateVersion: ver }, true); closeOverlay($('updateModal')); showToast(tr('已忽略版本 ', 'Ignored ') + ver); } };
  if ($('btnUpdateSwReload')) $('btnUpdateSwReload').onclick = () => applyPendingSwUpdate(true);
  function renderCoreModal() {
    renderProxyToggle();
    syncUpdateIndicators();
    const ro = !!state.readOnly;
    if ($('btnManageSources')) $('btnManageSources').disabled = ro;
    if ($('btnSrcTransfer')) $('btnSrcTransfer').disabled = ro;
    const vipList = state.vips.length ? state.vips : vipFallbackList();
    if ($('settingVipRow')) $('settingVipRow').style.display = vipList.length ? '' : 'none';
    if ($('lblOpenVip')) $('lblOpenVip').textContent = ro ? tr('查看', 'View') : tr('管理', 'Manage');
    if ($('btnVipTransfer')) $('btnVipTransfer').disabled = ro;
    if ($('aboutCoreAddr')) $('aboutCoreAddr').textContent = location.origin + apiBase;
    const list = $('aboutApiList');
    const info = $('aboutInfoCard');
    const h = state.health || null;
    const renderApiItems = (items) => items.map((ep) => {
      const method = ep.method || 'GET';
      const label = ep.nameEn ? tr(ep.name, ep.nameEn) : ep.name;
      const body = '<div class="api-left">' +
        '<div class="api-name"><span class="api-method">' + htmlText(method) + '</span><span>' + htmlText(label) + '</span></div>' +
        '<div class="api-path">' + htmlText(ep.path) + '</div>' +
      '</div>';
      if (method !== 'GET' || ep.path.includes('{')) return '<div class="api-item">' + body + '</div>';
      return '<a class="api-item" href="' + htmlText(apiHref(ep.path)) + '" target="_blank" rel="noopener noreferrer">' +
        body + ico('ext', 14, 'ico-sm') +
      '</a>';
    }).join('');
    if (list) {
      const srcs = h && Array.isArray(h.sources) ? h.sources : null;
      const isSub = Boolean((h && h.readOnly) || state.readOnly);
      const endpoints = API_ENDPOINTS.filter((ep) => (!ep.feature || !srcs || srcs.includes(ep.feature)) && (!ep.mainOnly || !isSub));
      list.innerHTML = renderApiItems(endpoints);
    }
    const pluginBox = $('aboutPluginSecs');
    if (pluginBox) {
      const plugins = (h && Array.isArray(h.plugins)) ? h.plugins : [];
      pluginBox.innerHTML = plugins.map((sec) => '<div><div class="about-sec-title">' + htmlText(tr(sec.title, sec.titleEn || sec.title)) + '</div><div class="api-list">' + renderApiItems(sec.endpoints || []) + '</div></div>').join('');
    }
    if ($('aboutApiView')?.style.display !== 'none') syncApiSlots();
    if ($('aboutKeyList')) {
      const keys = [
        ['Space', tr('播放 / 暂停', 'Play / Pause')],
        ['← / →', tr('上首 / 下首', 'Prev / Next')],
        ['Shift+←/→', tr('快退 / 快进', 'Seek - / +')],
        ['Ctrl/⌘+↑↓ / M', tr('音量 / 静音', 'Volume / Mute')],
        ['L / Q', tr('歌词 / 队列', 'Lyrics / Queue')],
        ['F / I', tr('收藏 / 曲目信息', 'Favorite / Info')],
        ['1–5 / /', tr('切页 / 聚焦搜索', 'Tabs / Search')],
        ['Esc', tr('关闭 / 返回', 'Close / Back')],
      ];
      $('aboutKeyList').innerHTML = keys.map(([k, v]) =>
        '<div class="about-kv"><span>' + htmlText(v) + '</span><b>' + htmlText(k) + '</b></div>').join('');
    }
    if (info) {
      const seq = ++aboutSeq;
      const setRows = (rows) => {
        const list = Array.isArray(rows) ? rows : [];
        if (info.parentElement) info.parentElement.style.display = list.length ? '' : 'none';
        info.innerHTML = list.map(([k, v, url]) => '<div class="about-kv"><span>' + htmlText(k) + '</span>' + (url ? '<a href="' + htmlText(url) + '" target="_blank" rel="noopener noreferrer">' + htmlText(v) + ' ↗</a>' : '<b>' + htmlText(v) + '</b>') + '</div>').join('');
      };
      return rpc('about', { fav: builtinPlaylistItems('fav').length, pl: state.playlists.filter((p) => !isBuiltinPlaylist(p.id)).length, hist: state.history.length })
        .then((d) => { if (seq === aboutSeq) setRows(d && d.rows); })
        .catch(() => { if (seq === aboutSeq) setRows([]); });
    }
  }
  const syncApiSlots = () => {
    const slots = $('aboutApiSlots'), sc = document.querySelector('#coreModal .about-scroll');
    if (!slots || !sc) return;
    slots.innerHTML = ''; slots.style.display = 'none';
    const last = [...sc.querySelectorAll('#aboutApiView > div:not(#aboutPluginSecs):not(#aboutApiSlots), #aboutPluginSecs > div')].pop();
    const n = last ? Math.floor((sc.clientHeight - (last.getBoundingClientRect().bottom - sc.getBoundingClientRect().top) - 12) / 46) : 0;
    if (n > 0) { slots.innerHTML = '<div class="api-slot"></div>'.repeat(n); slots.style.display = ''; }
  };
  const setCoreApiView = (on) => {
    const box = $('coreModal')?.querySelector('.modal-box');
    if (box) { if (on && !box.style.height && box.offsetHeight > 0) box.style.height = box.offsetHeight + 'px'; else if (!on) box.style.height = ''; }
    const vis = (id, v) => { if ($(id)) $(id).style.display = v; };
    vis('coreModalTitle', on ? 'none' : ''); vis('coreApiTitle', on ? '' : 'none');
    vis('aboutMainView', on ? 'none' : 'contents'); vis('aboutApiView', on ? 'contents' : 'none');
    const sc = document.querySelector('#coreModal .about-scroll'); if (sc) sc.scrollTop = 0;
    if (on) syncApiSlots();
  };
  if ($('btnViewApi')) $('btnViewApi').onclick = () => setCoreApiView(true);
  if ($('aboutCoreAddr')) {
    $('aboutCoreAddr').onclick = () => copyText(location.origin + apiBase);
    $('aboutCoreAddr').onkeydown = (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); copyText(location.origin + apiBase); } };
  }
  $('btnCoreBack').onclick = () => { if ($('aboutApiView').style.display !== 'none') setCoreApiView(false); else closeOverlay($('coreModal')); };
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && $('coreModal').classList.contains('open') && $('aboutApiView').style.display !== 'none') { setCoreApiView(false); e.preventDefault(); e.stopImmediatePropagation(); } }, true);
  const openCoreModal = async () => { setCoreApiView(false); const p = renderCoreModal(), seq = aboutSeq; if (p) await Promise.race([p, new Promise((r) => setTimeout(r, 400))]); if (seq === aboutSeq) openOverlay($('coreModal'), $('btnCoreBack')); };
  let srcCache = null, srcEditMode = false, srcBusy = false, srcSaving = false, srcSeq = 0;
  const setSrcBusy = (on) => {
    srcBusy = on;
    const dis = on || srcSaving || !srcCache;
    ['btnSrcSave', 'btnSrcCopy', 'btnSrcTabSwitch', 'btnSrcTabEdit', 'btnSrcReset', 'srcText'].forEach((id) => {
      if ($(id)) $(id).disabled = dis;
    });
    const rowsEl = $('srcRows');
    if (rowsEl) {
      rowsEl.style.opacity = dis ? '0.55' : '';
      rowsEl.style.pointerEvents = dis ? 'none' : '';
      rowsEl.querySelectorAll('input,button').forEach((el) => {
        if (el.dataset.baseDis === undefined) el.dataset.baseDis = el.disabled ? '1' : '';
        el.disabled = dis || el.dataset.baseDis === '1';
      });
    }
    const modal = $('srcModal');
    if (modal) {
      modal.dataset.locked = srcSaving ? '1' : '';
      const closeBtn = modal.querySelector('[data-close]');
      if (closeBtn) closeBtn.disabled = srcSaving;
    }
  };
  const renderSrcModal = () => {
    $('srcRowsWrap').style.display = srcEditMode ? 'none' : ''; $('srcText').style.display = srcEditMode ? '' : 'none';
    $('btnSrcTabSwitch')?.classList.toggle('active', !srcEditMode);
    $('btnSrcTabEdit')?.classList.toggle('active', srcEditMode);
    if (!srcCache) return;
    if (srcEditMode) { $('srcText').value = srcCache.json || '{}'; return; }
    const wrap = $('srcRowsWrap'), st = wrap ? wrap.scrollTop : 0, box = $('srcRows');
    const rows = srcCache.rows || [], groups = {};
    rows.forEach((r) => {
      if (r.id.includes('.')) return;
      const g = r.id.includes(':') ? r.id.split(':')[0] : '_tab';
      (groups[g] = groups[g] || []).push(r.id);
    });
    const frag = document.createDocumentFragment();
    const mkBtn = (txt, title, dis, fn) => {
      const b = Object.assign(document.createElement('button'), { type: 'button', className: 'btn btn-secondary btn-sm', textContent: txt, title, disabled: !!dis, style: 'min-width:26px;height:26px;padding:0;line-height:1' });
      b.onclick = (e) => { e.stopPropagation(); if (!srcBusy) fn(); };
      return b;
    };
    rows.forEach((r) => {
      const level = r.id.includes('.') ? 2 : (r.id.includes(':') ? 1 : 0);
      const div = Object.assign(document.createElement('div'), { className: 'about-kv' });
      const lbl = Object.assign(document.createElement('label'), { style: 'display:flex;align-items:center;flex:1;min-width:0;cursor:pointer' });
      const cb = Object.assign(document.createElement('input'), { type: 'checkbox', checked: !!r.on, style: 'accent-color:var(--accent);margin:0 6px 0 0;flex-shrink:0;cursor:pointer' });
      cb.onchange = () => { if (srcBusy) { cb.checked = !!r.on; return; } void runSrcRpc({ raw: srcCache.json || '{}', toggle: r.id, preview: true }); };
      const sp = Object.assign(document.createElement('span'), { textContent: r.label, style: 'flex:1;min-width:0;white-space:pre;overflow:hidden;text-overflow:ellipsis;' + (level === 0 ? 'font-weight:600;color:var(--text)' : (level === 1 ? 'color:var(--text)' : 'color:var(--text-2)')) });
      lbl.append(cb, sp);
      const acts = Object.assign(document.createElement('div'), { style: 'display:flex;align-items:center;gap:4px;flex-shrink:0' });
      if (level < 2) {
        const g = groups[r.id.includes(':') ? r.id.split(':')[0] : '_tab'] || [], idx = g.indexOf(r.id);
        acts.append(
          mkBtn('↑', tr('上移', 'Move Up'), idx <= 0, () => runSrcRpc({ raw: srcCache.json || '{}', move: r.id + ':up', preview: true })),
          mkBtn('↓', tr('下移', 'Move Down'), idx < 0 || idx >= g.length - 1, () => runSrcRpc({ raw: srcCache.json || '{}', move: r.id + ':down', preview: true })),
        );
      }
      acts.append(mkBtn('✕', tr('删除', 'Delete'), r.id === 'library', () => runSrcRpc({ raw: srcCache.json || '{}', del: r.id, preview: true })));
      div.append(lbl, acts); frag.appendChild(div);
    });
    box.replaceChildren(frag);
    if (wrap) wrap.scrollTop = st;
  };
  const runSrcRpc = (args) => {
    const seq = ++srcSeq;
    setSrcBusy(true);
    return rpc('sources', args).then((d) => {
      if (seq !== srcSeq) return false;
      srcCache = d;
      if ($('srcText')) $('srcText').value = d.json || '{}';
      if (d.health) applySourcesReload(d.health);
      else {
        renderSrcModal();
        if (!args.preview && args.raw !== undefined) showToast(tr('音源配置已更新', 'Sources updated'));
      }
      return true;
    }).catch((e) => { if (seq !== srcSeq) return false; if (srcCache && !srcEditMode) renderSrcModal(); showToast(e.message, true); return false; }).finally(() => { if (seq === srcSeq) setSrcBusy(false); });
  };
  const openSrcModal = (edit) => {
    srcCache = null; srcEditMode = !!edit; srcSaving = false;
    if ($('srcRows')) $('srcRows').replaceChildren();
    if ($('srcText')) $('srcText').value = '';
    renderSrcModal(); openOverlay($('srcModal'));
    const p = runSrcRpc({}), seq = srcSeq;
    void p.then((ok) => { if (!ok && seq === srcSeq && !srcCache && $('srcModal').classList.contains('open')) closeOverlay($('srcModal')); });
  };
  $('btnManageSources').onclick = () => openSrcModal(false);
  const syncSrcDraft = (afterOk) => {
    if (srcBusy || !srcCache) return;
    if (srcEditMode) {
      const raw = $('srcText').value;
      if (raw !== (srcCache.json || '{}')) {
        void runSrcRpc({ raw: raw.trim() ? raw : '{}', preview: true }).then((ok) => { if (ok && srcCache) afterOk(); });
        return;
      }
    }
    afterOk();
  };
  if ($('btnSrcTabSwitch')) $('btnSrcTabSwitch').onclick = () => { if (srcEditMode) syncSrcDraft(() => { srcEditMode = false; renderSrcModal(); }); };
  if ($('btnSrcTabEdit')) $('btnSrcTabEdit').onclick = () => { if (!srcEditMode) syncSrcDraft(() => { srcEditMode = true; renderSrcModal(); }); };
  $('btnSrcCopy').onclick = () => syncSrcDraft(() => {
    if ($('srcModal').classList.contains('open')) copyText(srcCache.tianshu || '{}');
  });
  if ($('btnSrcReset')) $('btnSrcReset').onclick = () => { if (!srcBusy && srcCache) void runSrcRpc({ default: true, preview: true }); };
  $('btnSrcSave').onclick = () => {
    if (srcBusy || srcSaving || !srcCache) return;
    srcSaving = true;
    const raw = srcEditMode ? $('srcText').value : (srcCache.json || '{}');
    void runSrcRpc({ raw: raw.trim() ? raw : '{}' }).then((ok) => {
      srcSaving = false;
      setSrcBusy(false);
      if (ok) closeOverlay($('srcModal'));
    });
  };
  const brandEntry = document.querySelector('.brand');
  if (brandEntry) {
    brandEntry.onclick = () => openCoreModal();
    brandEntry.onkeydown = (e) => {
      if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); openCoreModal(); }
    };
  }

  $('searchForm').addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const q = ($('searchInput').value || '').trim();
    if (!q) { showCurrentBoard(); return; }
    if (/https?:\/\/\S+/i.test(q)) { await openOnlinePlaylistFromPaste(q); return; }
    searchHist.push(q);
    if (isPlaylistBoardActive()) { await loadBoardTracks(state.activeBoard, q); return; }
    const request = beginOnline('search');
    const src = state.onlineSource || '';
    state.search = [];
    state.searchQuery = q;
    state.searchIncomplete = [];
    state.searchHasMore = false;
    searchOffset = 0;
    renderBoardTabs();
    updateLoadMore();
    setListLoading($('onlineList'));
    try {
      const data = await rpc('search', { q, source: src || '', limit: SEARCH_PAGE_SIZE, offset: 0 }, request.signal, getApiTimeoutMs());
      if (request !== onlineRequest) return;
      const incomplete = extractIncompleteSources(data);
      state.search = boardItems(data.tracks || []);
      state.searchIncomplete = incomplete;
      searchOffset = SEARCH_PAGE_SIZE;
      state.searchHasMore = !!data.hasMore && state.search.length > 0;
      renderBoardTabs();
      const retrySearch = () => $('searchForm').dispatchEvent(new Event('submit', { cancelable: true }));
      if (!state.search.length && (data.error || incomplete.length)) {
        const msg = data.error || tr('搜索上游暂不可用（' + incomplete.map((s) => srcNames[s] || s).join('、') + '）', 'Search upstream unavailable (' + incomplete.map((s) => srcNames[s] || s).join(', ') + ')');
        renderListError($('onlineList'), msg, true, retrySearch);
        return;
      }
      renderOnlineList();
    } catch (err) {
      if (request !== onlineRequest) return;
      renderListError($('onlineList'), formatApiError(err, tr('搜索', 'Search')), true, () => $('searchForm').dispatchEvent(new Event('submit', { cancelable: true })));
    }
  });

  $('podcastDiscoverForm').addEventListener('submit', (ev) => {
    ev.preventDefault();
    searchPodcasts($('podcastDiscoverInput').value);
  });

  state.podcastCountry = loadRegion(PODCAST_COUNTRY_KEY, detectDefaultRegion('podcast'));
  state.podcastSourceFilter = loadPodcastSource();
  renderPodcastSources();
  if (feedIsRemote('podcast', state.podcastSourceFilter)) renderPodcastBoards();

  $('radioDiscoverForm').addEventListener('submit', (ev) => {
    ev.preventDefault();
    searchRadios($('radioFilter').value);
  });
  state.radioCountry = loadRegion(RADIO_COUNTRY_KEY, detectDefaultRegion('radio'));
  state.radioSourceFilter = loadRadioSource();
  renderRadioSources();
  if (feedIsRemote('radio', state.radioSourceFilter)) renderRadioBoards();

