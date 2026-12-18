  function filteredBoards() {
    const src = state.onlineSource || '';
    return src ? state.boards.filter((b) => b.source === src) : state.boards;
  }

  const syncBoardArrows = registerChipStrip('online', 'boardTabs', 'boardScrollLeft', 'boardScrollRight', 280);

  function bindHScroll(el, onUpdate) {
    if (!el || el._hScrollBound) return;
    el._hScrollBound = true;
    el.addEventListener('wheel', (e) => {
      if (el.scrollWidth <= el.clientWidth) return;
      if (Math.abs(e.deltaY) > Math.abs(e.deltaX)) {
        e.preventDefault();
        el.scrollLeft += e.deltaY;
        if (onUpdate) onUpdate();
      }
    }, { passive: false });
    let startX = 0, startLeft = 0, dragged = false;
    const onMove = (e) => {
      const dx = e.clientX - startX;
      if (Math.abs(dx) > 5) dragged = true;
      if (dragged) { el.scrollLeft = startLeft - dx; if (onUpdate) onUpdate(); }
    };
    const onUp = () => { window.removeEventListener('mousemove', onMove); window.removeEventListener('mouseup', onUp); window.removeEventListener('blur', onUp); };
    el.addEventListener('mousedown', (e) => {
      if (e.button !== 0 || el.scrollWidth <= el.clientWidth) return;
      dragged = false; startX = e.clientX; startLeft = el.scrollLeft;
      window.addEventListener('mousemove', onMove);
      window.addEventListener('mouseup', onUp);
      window.addEventListener('blur', onUp);
    });
    el.addEventListener('click', (e) => {
      if (dragged) { e.preventDefault(); e.stopPropagation(); dragged = false; }
    }, true);
    el.addEventListener('click', (e) => {
      const chip = e.target.closest('.chip');
      if (chip && chip.isConnected && el.contains(chip)) ensureChipVisible(el, chip, true);
    });
    if (onUpdate) el.addEventListener('scroll', onUpdate, { passive: true });
  }

  // 搜索历史（发现/播客/电台）共用一套本地存储与下拉浮层。
  function historyStore(key, inputId, submit) {
    const load = () => {
      try {
        const arr = JSON.parse(localStorage.getItem(key) || '[]');
        return Array.isArray(arr) ? arr.filter((s) => typeof s === 'string' && s).slice(0, 8) : [];
      } catch (_) { return []; }
    };
    const input = $(inputId), anchor = input && (input.closest('.field-wrap') || input);
    const show = () => {
      if (!input || input.value) return;
      const list = load();
      if (!list.length) return;
      openRegionPopover(anchor, [...list.map((kw) => [kw, kw, false, 'clock']), null, ['', tr('清空历史', 'Clear'), false, 'trash']], null, (val) => {
        if (!val) { try { saveLocalValue(key); } catch (_) {} return; }
        input.value = val;
        submit(val);
      }, true);
    };
    if (input) {
      let hadVal = false;
      input.addEventListener('pointerdown', () => { hadVal = !!input.value; });
      input.addEventListener('click', () => { if (!hadVal) show(); hadVal = false; });
      input.addEventListener('input', () => { if (input.value) closeRegionPopover(); });
    }
    const push = (q) => {
      const t = q || '';
      if (!t) return;
      const list = [t].concat(load().filter((x) => x !== t)).slice(0, 8);
      try { saveLocalValue(key, JSON.stringify(list)); } catch (_) {}
      closeRegionPopover();
    };
    return { load, push, show };
  }
  const SEARCH_HIST_KEY = 'search_hist';
  const searchHist = historyStore(SEARCH_HIST_KEY, 'searchInput', () => $('searchForm').dispatchEvent(new Event('submit', { cancelable: true })));

  function ensureChipVisible(box, el, smooth = true) {
    const target = el?.isConnected ? el : box?.querySelector('.chip.active');
    if (!box || !target || box.scrollWidth <= box.clientWidth) return;
    const pad = 44, br = box.getBoundingClientRect(), r = target.getBoundingClientRect();
    let delta = 0;
    if (r.left < br.left + pad) delta = r.left - br.left - pad;
    else if (r.right > br.right - pad) delta = r.right - br.right + pad;
    if (!delta) return;
    const next = Math.max(0, Math.min(box.scrollWidth - box.clientWidth, box.scrollLeft + delta));
    if (Math.abs(next - box.scrollLeft) < 1) return;
    box.scrollTo({ left: next, behavior: smooth ? 'smooth' : 'auto' });
  }
  function renderBoardTabs() {
    const boards = filteredBoards();
    renderSubChips({
      wrapId: 'boardTabsWrap', tabsId: 'boardTabs', syncArrows: syncBoardArrows,
      isRemote: true, searching: state.onlineMode !== 'board', resultCount: state.search.length,
      boards, activeBoard: state.activeBoard,
      loading: !boards.length && state.onlineMode === 'board' && boardsLoading,
      onBoard: (id) => loadBoardTracks(id),
    });
  }

  function activeBoardObj() { return state.boards.find((b) => b.id === state.activeBoard) || null; }
  function isPlaylistBoardActive() { const b = activeBoardObj(); return !!(b && b.kind === 'playlists'); }

  function updateLoadMore() {
    const isSearch = state.onlineMode === 'search';
    bindLoadMore('loadMoreWrap', 'btnLoadMore', isSearch ? state.searchHasMore : state.boardHasMore, () => isSearch ? loadMoreSearch() : loadMoreBoard());
  }

  const canDownloadTracks = () => !!(state.libraryWritable && !state.readOnly);

  function renderOnlineList() {
    const box = $('onlineList');
    clearListLoading(box, true);
    const list = state.onlineMode === 'search' ? state.search : state.boardTracks;
    updateLoadMore();
    if (!list.length) {
      if (state.onlineMode === 'search') {
        const q = state.searchQuery || ($('searchInput') && $('searchInput').value) || '';
        renderListError(box, q ? tr('未找到与「' + q + '」匹配的曲目', 'No tracks matched ' + q) : tr('未找到匹配结果', 'No matching results'));
      } else if (isPlaylistBoardActive()) {
        const q = state.boardQuery || '';
        renderListError(box, q ? tr('未找到与「' + q + '」匹配的歌单', 'No playlists matched ' + q) : tr('暂无推荐歌单', 'No playlists available'));
      } else {
        box.innerHTML = '<div class="empty">' + (filteredBoards().length ? tr('选择榜单或输入歌名搜索', 'Pick a chart or search') : tr('输入歌名或歌手搜索', 'Search by song or artist')) + '</div>';
      }
      return;
    }
    box.innerHTML = '';
    const frag = document.createDocumentFragment();
    const isSearch = state.onlineMode === 'search', showBadge = isSearch && !state.onlineSource && (state.onlineSources || []).length > 1;
    list.forEach((t, i) => {
      if (t.kind !== 'playlist') t._sub = [t.artist, t.album, t.duration].filter(Boolean).join(' · ') || tr('音乐', 'Music');
      frag.appendChild(buildTrackRow(t, i, list, showBadge ? (srcNames[t.source] || (t.source ? t.source.toUpperCase() : '')) : '', { insertNext: isSearch }));
    });
    box.appendChild(frag);
    if (state.onlineMode === 'search' && Array.isArray(state.searchIncomplete) && state.searchIncomplete.length) {
      const names = state.searchIncomplete.map((s) => srcNames[s] || s).join(tr('、', ', '));
      renderPartialBanner(box, tr('部分来源未完成（' + names + '），当前结果可正常播放', 'Partial results (incomplete: ' + names + '); playable now'), () => $('searchForm').dispatchEvent(new Event('submit', { cancelable: true })));
    }
  }

  let onlineRequest = null, boardOffset = 0, boardPage = null, searchOffset = 0, searchPage = null, boardsRequest, boardsLoading = false;
  async function ensureBoardsLoaded() {
    const wasLoading = !!$('onlineList')?.dataset.loading;
    if (!boardsRequest) {
      if (!state.boardTracks.length) setListLoading($('onlineList'));
      boardsLoading = true;
      // first=1：目录与首个榜单首页一次取回，首屏少一次往返。
      boardsRequest = rpc('boards', { first: true, limit: 30 });
    }
    const request = boardsRequest;
    if (!state.boards.length && state.activeTab === 'online') renderBoardTabs();
    try {
      const data = await request;
      if (boardsRequest !== request) return;
      boardsLoading = false;
      state.boards = data.boards || [];
      if (state.activeTab !== 'online' || state.onlineMode !== 'board') { clearListLoading($('onlineList')); renderBoardTabs(); return; }
      if (state.activeBoard) {
        if (!state.boardTracks.length && !wasLoading) loadBoardTracks(state.activeBoard);
        else { renderBoardTabs(); renderOnlineList(); }
        return;
      }
      if (!state.boards.length) { renderBoardTabs(); renderOnlineList(); return; }
      if (!data.firstError && Array.isArray(data.tracks) && data.board && (!state.onlineSource || data.board.source === state.onlineSource)) {
        const request2 = beginOnline('board');
        state.activeBoard = data.board.id || state.boards[0].id;
        state.boardTracks = boardItems(data.tracks);
        boardOffset = state.boardTracks.length;
        state.boardHasMore = !!data.hasMore && boardOffset < 500;
        if (request2 === onlineRequest) { renderBoardTabs(); renderOnlineList(); }
      } else if (data.firstError && data.board && (!state.onlineSource || data.board.source === state.onlineSource)) {
        if (boardsRequest === request) boardsRequest = null;
        state.activeBoard = data.board.id || (filteredBoards()[0] && filteredBoards()[0].id) || '';
        renderBoardTabs();
        renderListError($('onlineList'), data.firstError, true, () => state.activeBoard ? loadBoardTracks(state.activeBoard) : ensureBoardsLoaded());
      } else {
        showCurrentBoard();
      }
    } catch (err) {
      if (boardsRequest === request) { boardsRequest = null; boardsLoading = false; }
      if (state.activeTab === 'online' && state.onlineMode === 'board') {
        renderBoardTabs();
        renderListError($('onlineList'), formatApiError(err, tr('榜单加载', 'Chart load')), true, () => { boardsRequest = null; ensureBoardsLoaded(); });
      } else clearListLoading($('onlineList'));
    }
  }
  function beginOnline(mode) {
    if (onlineRequest) onlineRequest.abort();
    if (boardPage) boardPage.abort();
    if (searchPage) searchPage.abort();
    boardPage = null;
    searchPage = null;
    const more = $('btnLoadMore');
    more.disabled = false;
    more.textContent = tr('加载更多', 'Load more');
    if (mode === 'board' && state.onlineMode !== 'board' && $('searchInput')) $('searchInput').value = '';
    state.onlineMode = mode;
    return onlineRequest = new AbortController();
  }
  function showCurrentBoard() {
    const boards = filteredBoards();
    const selected = boards.find((b) => b.id === state.activeBoard) || boards[0];
    if (selected) return loadBoardTracks(selected.id);
    beginOnline('board');
    state.activeBoard = '';
    state.boardTracks = [];
    state.boardHasMore = false;
    renderBoardTabs();
    renderOnlineList();
  }
  const boardItems = (list) => list.map((t) => t.kind === 'playlist' ? t : ({
    title: t.title, artist: t.artist, album: t.album, duration: t.duration,
    source: t.source, rid: t.rid, pic: t.pic || '',
    url: t.url || ('/net/' + encodeURIComponent(t.source) + '/' + encodeURIComponent(t.rid)), kind: 'online',
    vipTag: t.vipTag || '', vipPlayable: !!t.vipPlayable,
  }));
  async function loadBoardTracks(id, q = '') {
    const request = beginOnline('board');
    state.activeBoard = id;
    state.boardQuery = q || '';
    state.boardHasMore = false;
    renderBoardTabs();
    updateLoadMore();
    setListLoading($('onlineList'));
    try {
      const params = { id, limit: 30, offset: 0 };
      if (state.boardQuery) params.q = state.boardQuery;
      const data = await rpc('board', params, request.signal, getApiTimeoutMs());
      if (request !== onlineRequest) return;
      state.boardTracks = boardItems(data.tracks || []);
      boardOffset = state.boardTracks.length;
      state.boardHasMore = !!data.hasMore && boardOffset < 500;
      renderOnlineList();
    } catch (err) {
      if (request !== onlineRequest) return;
      renderListError($('onlineList'), formatApiError(err, tr('榜单加载', 'Chart load')), true, () => loadBoardTracks(id, q));
    }
  }
  function appendOnlineTracks(list, page, opts = {}) {
    const seen = new Set(list.map(itemKey));
    const added = page.filter((t) => { const k = itemKey(t); if (seen.has(k)) return false; seen.add(k); return true; });
    if (!added.length) return 0;
    const startIdx = list.length;
    list.push(...added);
    const box = $('onlineList');
    if (startIdx === 0) box.innerHTML = '';
    const frag = document.createDocumentFragment();
    added.forEach((t, j) => {
      if (t.kind !== 'playlist') t._sub = [t.artist, t.album, t.duration].filter(Boolean).join(' · ') || tr('音乐', 'Music');
      const badge = opts.showBadge ? (srcNames[t.source] || (t.source ? t.source.toUpperCase() : '')) : '';
      frag.appendChild(buildTrackRow(t, startIdx + j, list, badge, opts.rowOpts));
    });
    const banner = box.querySelector('.partial-banner');
    if (banner) box.insertBefore(frag, banner);
    else box.appendChild(frag);
    return added.length;
  }
  async function loadMoreBoard() {
    if (state.onlineMode !== 'board' || !state.boardHasMore || !state.activeBoard || boardPage || boardOffset >= 500) return;
    const request = boardPage = new AbortController();
    const btn = $('btnLoadMore');
    btn.disabled = true;
    btn.textContent = tr('加载中...', 'Loading...');
    try {
      const params = { id: state.activeBoard, limit: 30, offset: boardOffset };
      if (state.boardQuery) params.q = state.boardQuery;
      const data = await rpc('board', params, request.signal, getApiTimeoutMs());
      if (request !== boardPage) return;
      const page = boardItems(data.tracks || []);
      boardOffset += page.length;
      const added = appendOnlineTracks(state.boardTracks, page);
      state.boardHasMore = !!data.hasMore && added > 0 && boardOffset < 500;
      updateLoadMore();
    } catch (err) {
      if (request === boardPage) showToast(formatApiError(err, tr('加载', 'Load')), true);
    } finally {
      if (request === boardPage) {
        boardPage = null;
        btn.disabled = false;
        btn.textContent = tr('加载更多', 'Load more');
      }
    }
  }
  const SEARCH_PAGE_SIZE = 30;
  async function loadMoreSearch() {
    if (state.onlineMode !== 'search' || !state.searchHasMore || !state.searchQuery || searchPage || searchOffset >= 300) return;
    const request = searchPage = new AbortController();
    const btn = $('btnLoadMore');
    btn.disabled = true;
    btn.textContent = tr('加载中...', 'Loading...');
    try {
      const src = state.onlineSource || '';
      const data = await rpc('search', { q: state.searchQuery, source: src, limit: SEARCH_PAGE_SIZE, offset: searchOffset }, request.signal, getApiTimeoutMs());
      if (request !== searchPage) return;
      const page = boardItems(data.tracks || []);
      searchOffset += SEARCH_PAGE_SIZE;
      const added = appendOnlineTracks(state.search, page, { showBadge: !state.onlineSource && (state.onlineSources || []).length > 1, rowOpts: { insertNext: true } });
      state.searchHasMore = !!data.hasMore && added > 0 && searchOffset < 300;
      renderBoardTabs();
      updateLoadMore();
    } catch (err) {
      if (request === searchPage) showToast(formatApiError(err, tr('加载', 'Load')), true);
    } finally {
      if (request === searchPage) {
        searchPage = null;
        btn.disabled = false;
        btn.textContent = tr('加载更多', 'Load more');
      }
    }
  }

  let playlistRequest = null;
  function isVipLoggedIn(src) {
    const a = (state.vips || []).find((v) => v.platform === src);
    return !!(a && a.loggedIn && a.tokenState !== 'invalid');
  }
  const loggedInUserPlaylistSources = () => state.readOnly ? [] : (state.onlineSources || []).filter((s) => sourceMetaMap[s]?.hasUserPlaylists && isVipLoggedIn(s));
  const exportablePlaylistSources = () => state.readOnly ? [] : (state.onlineSources || []).filter((s) => sourceMetaMap[s]?.canExportPlaylist && isVipLoggedIn(s));
  async function loadCloudPlaylists(src, refresh = false) {
    if (!src || state.cloudPlLoading[src]) return;
    state.cloudPlLoading[src] = true;
    delete state.cloudPlErrors[src];
    try {
      const d = await rpc('playlists', { source: src, mine: true, refresh: !!refresh, limit: 50, offset: 0 });
      state.cloudPlaylists[src] = (d.tracks || []).map((p) => Object.assign({}, p, { source: p.source || src }));
    } catch (err) {
      const msg = formatApiError(err, tr('云端歌单', 'Cloud playlists'));
      state.cloudPlErrors[src] = msg;
      if (state.cloudPlaylists[src]?.length) showToast(msg, true);
    } finally {
      state.cloudPlLoading[src] = false;
      if (state.activeTab === 'mine' && state.mineId === 'cloud:' + src) renderFavOrHist();
    }
  }
  function markPlaylistLoading(plKey, rowEl) {
    document.querySelectorAll('main .row.is-loading').forEach((r) => r.classList.remove('is-loading'));
    if (rowEl) rowEl.classList.add('is-loading');
    else if (plKey && typeof CSS !== 'undefined' && CSS.escape) {
      document.querySelectorAll('main .row[data-pl-key="' + CSS.escape(plKey) + '"]').forEach((r) => r.classList.add('is-loading'));
    }
  }
  async function fetchOnlinePlaylist(args, signal) {
    const data = await rpc('playlist', Object.assign({ limit: 500, offset: 0 }, args), signal, getApiTimeoutMs() * 2);
    const raw = data.tracks || [];
    return { playlist: data.playlist || {}, tracks: raw.length && raw[0].file ? localTracks({ tracks: raw }) : boardItems(raw) };
  }
  async function enterOnlinePlaylist(pl, openQueue = true, rowEl = null) {
    const plId = pl.rid || pl.id || '', plKey = (pl.source || '') + ':' + plId;
    if (plKey !== ':' && state.queue._plKey === plKey && state.queue.length) {
      if (openQueue) openSheet('queue'); else togglePlay();
      return;
    }
    if (playlistRequest) playlistRequest.abort();
    if (podcastRequest) { podcastRequest.abort(); podcastRequest = null; markPodcastLoading(); }
    const request = playlistRequest = new AbortController();
    markPlaylistLoading(plKey, rowEl);
    try {
      const { tracks } = await fetchOnlinePlaylist({ source: pl.source, id: plId }, request.signal);
      if (request !== playlistRequest) return;
      playlistRequest = null;
      markPlaylistLoading();
      if (!tracks.length) { showToast(tr('该歌单暂无曲目', 'Playlist is empty')); return; }
      playFromList(sortList(tracks), 0);
      state.queue._plKey = plKey;
      state.queue._localPlId = '';
      state.queue._title = pl.title || pl.name || '';
      renderPlayingRows();
      if (openQueue) openSheet('queue');
    } catch (err) {
      if (request !== playlistRequest) return;
      showToast(formatApiError(err, tr('歌单加载', 'Playlist load')), true);
    } finally {
      if (request === playlistRequest) { playlistRequest = null; markPlaylistLoading(); }
    }
  }
  function enterLocalPlaylist(pl, openQueue = true) {
    const tracks = sortList(pl && Array.isArray(pl.items) ? pl.items : []);
    if (!tracks.length) { showToast(tr('歌单还是空的', 'Playlist is empty')); return; }
    const plKey = 'local:' + pl.id;
    if (state.queue._plKey === plKey && state.queue.length) {
      if (openQueue) openSheet('queue'); else togglePlay();
      return;
    }
    playFromList(tracks, 0);
    state.queue._plKey = plKey;
    state.queue._localPlId = pl.id;
    state.queue._title = pl.name || '';
    renderPlayingRows();
    if (openQueue) openSheet('queue');
  }
  async function importOnlinePlaylistAsLocal(pl) {
    showToast(tr('正在存为歌单…', 'Saving playlist…'));
    try {
      const { playlist, tracks } = await fetchOnlinePlaylist({ source: pl.source, id: pl.rid || pl.id });
      if (!tracks.length) { showToast(tr('该歌单暂无曲目', 'Playlist is empty')); return; }
      const name = pl.title || pl.name || playlist.title || tr('自建歌单', 'Playlist');
      const created = createLocalPlaylist(name, tracks);
      loadFavoritesAndHistory();
      showToast(tr('已存为歌单「' + name + '」（' + created.items.length + ' 首）', 'Saved "' + name + '" (' + created.items.length + ' tracks)'));
    } catch (err) { showToast(formatApiError(err, tr('存为歌单', 'Save playlist')), true); }
  }
  async function openOnlinePlaylistFromPaste(input) {
    showToast(tr('正在解析歌单链接…', 'Resolving playlist URL…'));
    try {
      const { playlist, tracks } = await fetchOnlinePlaylist({ input });
      if (!tracks.length) { showToast(tr('未解析到可播放曲目', 'No playable tracks found'), true); return; }
      if ($('searchInput')) $('searchInput').value = '';
      playFromList(sortList(tracks), 0);
      if (playlist && playlist.source && playlist.rid) state.queue._plKey = playlist.source + ':' + playlist.rid;
      if (playlist && playlist.title) state.queue._title = playlist.title;
      openSheet('queue');
      showToast(tr('已加载「' + (playlist.title || tr('在线歌单', 'Playlist')) + '」（' + tracks.length + ' 首）', 'Loaded "' + (playlist.title || 'Playlist') + '" (' + tracks.length + ' tracks)'));
    } catch (err) { showToast(formatApiError(err, tr('解析歌单', 'Resolve playlist')), true); }
  }
  const syncableTracks = (pl) => (pl.items || []).filter((t) => t && t.kind !== 'radio' && t.kind !== 'podcast').map((t) => ({ source: t.source || '', rid: t.rid || '', title: t.title || '', artist: t.artist || '' }));
  let pushingPlatform = false;
  async function pushToPlatform(source, opts = {}) {
    if (pushingPlatform) return;
    if (dlState.running) { showToast(tr('正在下载中，请稍后再推送', 'Download in progress — try again later')); return; }
    const params = { source };
    if (opts.pl) {
      const tracks = syncableTracks(opts.pl);
      if (!tracks.length) { showToast(tr('歌单内没有可推送的曲目', 'No pushable tracks in playlist')); return; }
      params.name = opts.pl.name; params.tracks = tracks;
    } else if (opts.fromSource && opts.fromId) {
      params.fromSource = opts.fromSource; params.fromId = opts.fromId; params.name = opts.name || '';
    } else if (opts.dir !== undefined) {
      params.dir = opts.dir || '.';
    } else return;
    const label = srcNames[source] || source.toUpperCase();
    pushingPlatform = true;
    showToast(tr('正在推至' + label + '…', 'Pushing to ' + label + '…'), false, true);
    let lastMsg = '', polling = false;
    const progTimer = setInterval(async () => {
      if (!pushingPlatform || polling) return;
      polling = true;
      try {
        const p = await rpc('playlist_export_status', { source }, undefined, 5000);
        if (pushingPlatform && p?.active && p.message && p.message !== lastMsg) showToast(lastMsg = p.message, false, true);
      } catch {} finally { polling = false; }
    }, 1000);
    try {
      const d = await rpc('playlist_export', params, undefined, 600000);
      pushingPlatform = false;
      delete state.cloudPlaylists[source];
      showToast(d.message || tr('已推至' + label, 'Pushed to ' + label), false, true);
    } catch (err) {
      pushingPlatform = false;
      showToast(formatApiError(err, opts.pl || opts.fromId ? tr('推送歌单', 'Push playlist') : tr('推送曲库', 'Push library')), true, true);
    } finally { clearInterval(progTimer); pushingPlatform = false; }
  }

