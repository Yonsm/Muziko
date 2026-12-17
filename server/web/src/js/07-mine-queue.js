  const BUILTIN_PL_IDS = ['fav', 'podcast', 'radio'];
  const isBuiltinPlaylist = (id) => BUILTIN_PL_IDS.includes(id);
  const isBuiltinMineId = (id) => isBuiltinPlaylist(id) || id === 'hist' || id === 'localpls' || (typeof id === 'string' && id.startsWith('cloud:'));
  function currentMineList() {
    if (state.mineId === 'hist') return state.history;
    if (state.mineId === 'podcast') return [...podcastSubs(), ...podcastFavEpisodes()];
    if (state.mineId === 'radio') return radioSubs();
    const pl = state.playlists.find((p) => p.id === state.mineId);
    return pl ? (pl.items || []) : [];
  }

  let plModalState = { mode: 'create', item: null, playlist: null };
  const closePlaylistModal = () => closeOverlay($('playlistModal'));
  function playlistItemPayload(item) {
    const out = {
      key: itemKey(item), kind: item.kind || 'online', title: item.title, artist: item.artist || '',
      album: item.album || '', duration: item.duration || '', source: item.source || '',
      rid: item.rid || '', pic: item.pic || '', url: item.url,
      file: item.kind === 'library' ? item.file : undefined,
    };
    for (const k of ['country', 'directUrl', 'rawUrl', 'category', 'codec', 'bitrate', 'tags', 'feedUrl', 'feedName', 'pubDate']) if (item[k]) out[k] = item[k];
    return out;
  }
  function openPlaylistModal(mode, payload, defaultName = '') {
    const initItems = mode === 'create' && Array.isArray(payload) ? payload : null;
    plModalState = { mode, item: mode === 'add' ? payload : null, items: initItems, playlist: mode === 'rename' ? payload : null };
    const titleEl = $('plModalTitle'), hintEl = $('plModalHint'), listEl = $('plPickList'), inputEl = $('plNameInput'), confirmBtn = $('btnPlConfirm');
    listEl.innerHTML = '';
    inputEl.value = defaultName || '';
    inputEl.style.display = '';
    if (mode === 'create') {
      titleEl.textContent = initItems ? tr('存为歌单', 'Save as Playlist') : tr('新建歌单', 'New Playlist');
      hintEl.textContent = initItems ? tr('将当前队列中的 ' + initItems.length + ' 首曲目存为新歌单', 'Save ' + initItems.length + ' tracks from queue as a new playlist') : '';
      hintEl.style.display = initItems ? '' : 'none';
      listEl.style.display = 'none';
      inputEl.placeholder = tr('歌单名称', 'Playlist name');
      confirmBtn.textContent = initItems ? tr('保存', 'Save') : tr('创建', 'Create');
    } else if (mode === 'rename' && payload) {
      titleEl.textContent = tr('重命名歌单', 'Rename Playlist');
      hintEl.textContent = ''; hintEl.style.display = 'none';
      listEl.style.display = 'none';
      inputEl.value = payload.name;
      inputEl.placeholder = tr('新歌单名称', 'New playlist name');
      confirmBtn.textContent = tr('保存', 'Save');
    } else if (mode === 'add' && payload) {
      const customPls = state.playlists.filter((pl) => !isBuiltinPlaylist(pl.id));
      const hasPls = customPls.length > 0;
      titleEl.textContent = tr('加入歌单', 'Add to Playlist');
      hintEl.textContent = hasPls
        ? tr('选择已有歌单，或输入新名称创建并将「' + (payload.title || '') + '」加入', 'Pick a playlist or enter a name to add "' + (payload.title || '') + '"')
        : tr('输入新歌单名称，创建并将「' + (payload.title || '') + '」加入', 'Enter a playlist name to create and add "' + (payload.title || '') + '"');
      hintEl.style.display = '';
      inputEl.placeholder = tr('新歌单名称', 'New playlist name');
      confirmBtn.textContent = tr('新建并加入', 'Create & Add');
      listEl.style.display = hasPls ? '' : 'none';
      customPls.forEach((pl) => {
        const b = document.createElement('button');
        b.type = 'button'; b.className = 'api-item'; b.style.cssText = 'width:100%;text-align:left;cursor:pointer';
        b.innerHTML = '<div class="api-left"><div class="api-name"><span></span></div><div class="api-desc"></div></div><span style="font-size:12px;color:var(--accent);font-weight:600">' + tr('加入', 'Add') + '</span>';
        b.querySelector('.api-name span').textContent = pl.name;
        b.querySelector('.api-desc').textContent = (pl.items || []).length + tr(' 首曲目', ' tracks');
        b.onclick = () => {
          try { addLocalPlaylistItem(pl.id, payload); } catch (err) { showToast(err.message, true); return; }
          loadFavoritesAndHistory(); closePlaylistModal();
          showToast(tr('已加入歌单：', 'Added to ') + pl.name);
        };
        listEl.appendChild(b);
      });
    }
    const syncConfirm = () => {
      const v = inputEl.value;
      confirmBtn.disabled = !v || (mode === 'rename' && payload && v === payload.name);
    };
    inputEl.oninput = syncConfirm;
    syncConfirm();
    openOverlay($('playlistModal'), inputEl);
  }
  async function submitPlaylistModal() {
    const btn = $('btnPlConfirm'), name = $('plNameInput').value || '';
    if (!name) return;
    if (plModalState.mode === 'rename' && plModalState.playlist && name === plModalState.playlist.name) { closePlaylistModal(); return; }
    btn.disabled = true;
    try {
      if (plModalState.mode === 'create') {
        const pl = createLocalPlaylist(name, plModalState.items);
        if (!plModalState.items) { state.mineId = pl.id; mineTabUserPicked = true; }
        loadFavoritesAndHistory(); closePlaylistModal();
        showToast(plModalState.items ? tr('已存为歌单「' + name + '」（' + pl.items.length + ' 首）', 'Saved "' + name + '" (' + pl.items.length + ' tracks)') : tr('已创建歌单：', 'Created playlist: ') + name);
      } else if (plModalState.mode === 'rename' && plModalState.playlist) {
        renameLocalPlaylist(plModalState.playlist.id, name);
        loadFavoritesAndHistory(); closePlaylistModal();
        showToast(tr('已重命名为：', 'Renamed to: ') + name);
      } else if (plModalState.mode === 'add' && plModalState.item) {
        createLocalPlaylist(name, plModalState.item);
        loadFavoritesAndHistory(); closePlaylistModal();
        showToast(tr('已加入歌单：', 'Added to ') + name);
      }
    } catch (err) { showToast(err.message, true); } finally { btn.disabled = false; }
  }

  if ($('btnPlConfirm')) $('btnPlConfirm').onclick = submitPlaylistModal;
  if ($('plNameInput')) $('plNameInput').addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); submitPlaylistModal(); } });

  const MINE_TAB_KEY = 'mine_tab';
  let mineTabUserPicked = false;
  function loadMineTab() {
    try { const v = localStorage.getItem(MINE_TAB_KEY) || ''; return isBuiltinMineId(v) ? v : 'fav'; } catch (_) { return 'fav'; }
  }
  function saveMineTab(id) {
    if (isBuiltinMineId(id)) { try { saveLocalValue(MINE_TAB_KEY, id); } catch (_) {} }
  }
  function mineBuiltinEnabled(id) {
    if (id === 'localpls') return true;
    if (typeof id === 'string' && id.startsWith('cloud:')) return loggedInUserPlaylistSources().includes(id.slice(6));
    return (id !== 'podcast' || hasSource('podcast')) && (id !== 'radio' || hasSource('radio'));
  }
  function mineBuiltinCount(id) {
    if (id === 'hist') return state.history.length;
    if (id === 'podcast') return podcastSubs().length + podcastFavEpisodes().length;
    if (id === 'radio') return radioSubs().length;
    if (id === 'localpls') return state.playlists.filter((p) => !isBuiltinPlaylist(p.id)).length;
    if (typeof id === 'string' && id.startsWith('cloud:')) return (state.cloudPlaylists[id.slice(6)] || []).length;
    return builtinPlaylistItems(id).length;
  }
  function resolveMineDefaultMode() {
    const saved = loadMineTab();
    if (mineBuiltinEnabled(saved) && (saved === 'localpls' || saved.startsWith('cloud:') || mineBuiltinCount(saved) > 0)) return saved;
    for (const id of ['hist', 'fav', 'localpls', 'podcast', 'radio']) { if (mineBuiltinEnabled(id) && mineBuiltinCount(id) > 0) return id; }
    return 'hist';
  }
  const syncMineArrows = registerChipStrip('mine', 'mineTabs', 'mineTabsLeft', 'mineTabsRight');
  function renderMineTabs() {
    const bar = $('mineTabs');
    if (!bar) return;
    const podN = podcastSubs().length + podcastFavEpisodes().length, radioN = radioSubs().length;
    const customPls = state.playlists.filter((pl) => !isBuiltinPlaylist(pl.id));
    const cloudSrcs = loggedInUserPlaylistSources();
    if (!mineBuiltinEnabled(state.mineId) || (state.mineId === 'podcast' && !podN) || (state.mineId === 'radio' && !radioN)) {
      state.mineId = 'hist'; saveMineTab('hist');
    }
    const pick = (id) => { mineTabUserPicked = true; state.mineId = id; saveMineTab(id); renderFavOrHist(); };
    const chips = [], addBuiltin = (id, label, n) => chips.push([label + (n ? ' (' + n + ')' : ''), state.mineId === id, () => pick(id)]);
    addBuiltin('hist', tr('最近播放', 'Recent'), 0);
    addBuiltin('fav', tr('音乐收藏', 'Music'), builtinPlaylistItems('fav').length);
    if (mineBuiltinEnabled('podcast') && podN > 0) addBuiltin('podcast', tr('播客收藏', 'Podcast'), podN);
    if (mineBuiltinEnabled('radio') && radioN > 0) addBuiltin('radio', tr('电台收藏', 'Radio'), radioN);
    addBuiltin('localpls', tr('自建歌单', 'Playlists'), customPls.length);
    cloudSrcs.forEach((s) => addBuiltin('cloud:' + s, sourceMetaMap[s]?.playlistName || srcNames[s] || s.toUpperCase(), (state.cloudPlaylists[s] || []).length));
    renderChips('mineTabsWrap', 'mineTabs', chips, syncMineArrows);
  }

  function addTrackToPlaylistPrompt(item) {
    if (item && item.kind !== 'radio') openPlaylistModal('add', item);
  }

  const mineFilterTerm = () => ($('mineFilter')?.value || '').trim().toLowerCase();
  const filterMineList = (arr) => {
    const q = mineFilterTerm();
    if (!q) return arr;
    return arr.filter((it) => it && ((it.title || it.name || '') + ' ' + (it.artist || it.creator || '') + ' ' + (it.album || '') + ' ' + (it.category || '')).toLowerCase().includes(q));
  };

  const sortCollator = new Intl.Collator('zh-CN', { numeric: true, sensitivity: 'base' });
  function sortList(list, mode = state.sort) {
    if (!mode || !Array.isArray(list) || list.length < 2) return list;
    const dir = mode.endsWith('_desc') ? -1 : 1;
    const cmp = (a, b) => sortCollator.compare(String(a || ''), String(b || ''));
    const name = (x) => (x && (x.title || x.name)) || '';
    const art = (x) => (x && (x.artist || x.creator || x.title || x.name)) || '';
    return list.slice().sort((a, b) => dir * (mode.startsWith('artist') ? (cmp(art(a), art(b)) || cmp(name(a), name(b))) : cmp(name(a), name(b))));
  }
  function sortLocalItems(list, mode = state.sort) {
    if (!mode || !Array.isArray(list) || list.length < 2) return list;
    const dirs = list.filter((t) => t && t.kind === 'playlist'), tracks = list.filter((t) => !t || t.kind !== 'playlist');
    return sortList(dirs, mode.endsWith('_desc') ? 'title_desc' : 'title').concat(sortList(tracks, mode));
  }

  function renderFavOrHist(skipTabs) {
    if (!skipTabs) renderMineTabs();
    const q = mineFilterTerm();
    const isPod = state.mineId === 'podcast';
    const isRadio = state.mineId === 'radio';
    const isHist = state.mineId === 'hist';
    const isLocalPls = state.mineId === 'localpls';
    const isCloudPl = typeof state.mineId === 'string' && state.mineId.startsWith('cloud:');
    const box = $('favList');
    if (!isCloudPl) clearListLoading(box);
    if (isLocalPls) {
      const pls = sortList(filterMineList(state.playlists.filter((p) => !isBuiltinPlaylist(p.id))));
      if (!pls.length) {
        box.innerHTML = '<div class="empty">' + (q ? tr('没有匹配的歌单', 'No matching playlists') : tr('暂无自建歌单', 'No playlists yet')) + '</div>';
        return;
      }
      box.innerHTML = '';
      const frag = document.createDocumentFragment();
      pls.forEach((pl) => frag.appendChild(buildTrackRow({ kind: 'playlist', source: '_local', rid: pl.id, title: pl.name, artist: (pl.items || []).length ? (pl.items || []).length + tr(' 首', ' tracks') : tr('空歌单', 'Empty'), pic: (pl.items || []).find((x) => x && x.pic)?.pic || '', _localPl: pl }, 0, [], '')));
      box.appendChild(frag);
      return;
    }
    if (isCloudPl) {
      const src = state.mineId.slice(6);
      const raw = state.cloudPlaylists[src];
      if (!raw?.length) {
        if (state.cloudPlErrors[src] && !state.cloudPlLoading[src]) {
          renderListError(box, state.cloudPlErrors[src], true, () => { setListLoading(box); void loadCloudPlaylists(src, true); });
          return;
        }
        if (raw === undefined || state.cloudPlLoading[src]) {
          setListLoading(box);
          if (!state.cloudPlLoading[src]) void loadCloudPlaylists(src);
          return;
        }
      }
      clearListLoading(box, true);
      const pls = sortList(filterMineList(raw));
      if (!pls.length) {
        box.innerHTML = '<div class="empty">' + (q ? tr('没有匹配的歌单', 'No matching playlists') : tr('暂无云端歌单', 'No cloud playlists')) + '</div>';
        return;
      }
      box.innerHTML = '';
      const frag = document.createDocumentFragment();
      pls.forEach((pl) => frag.appendChild(buildTrackRow(pl, 0, [], '')));
      box.appendChild(frag);
      return;
    }
    const rawList = currentMineList();
    const list = sortList(isPod ? filterMineList(podcastFavEpisodes()) : filterMineList(rawList));
    if (isPod) {
      const subs = sortList(filterMineList(podcastSubs()).filter((it) => it && it.url));
      const podEps = list;
      if (!subs.length && !podEps.length) {
        box.innerHTML = '<div class="empty">' + (q ? tr('没有匹配的曲目', 'No matching tracks') : tr('暂无播客收藏，订阅频道或收藏单集后会显示在这里', 'No podcasts yet — follow a show or favorite an episode')) + '</div>';
        return;
      }
      box.innerHTML = '';
      const frag = document.createDocumentFragment();
      subs.forEach((it) => frag.appendChild(podcastFeedRow(it, tr('订阅', 'Show'))));
      podEps.forEach((it, i) => {
        it._sub = podcastEpisodeSub(it);
        frag.appendChild(buildTrackRow(it, i, podEps, trackBadge(it)));
      });
      box.appendChild(frag);
      return;
    }
    if (!list.length) {
      const emptyMap = {
        fav: tr('暂无音乐收藏，在播放条或播放页点击爱心即可收藏', 'No favorite music yet'),
        radio: tr('暂无电台收藏，在播放条或播放页点击爱心即可收藏', 'No favorite radio stations yet'),
        hist: tr('暂无最近播放记录', 'No recent plays'),
      };
      box.innerHTML = '<div class="empty">' + (q ? tr('没有匹配的曲目', 'No matching tracks') : (emptyMap[state.mineId] || tr('歌单为空，在正在播放页点「加入歌单」即可添加曲目', 'Playlist is empty — add tracks from Now Playing'))) + '</div>';
      return;
    }
    box.innerHTML = '';
    const histMusic = isHist ? list.filter((x) => x && x.kind !== 'radio' && x.kind !== 'podcast') : null;
    let histMusicIdx = 0;
    const frag = document.createDocumentFragment();
    list.forEach((it, i) => {
      it._sub = it.kind === 'radio'
        ? [it.category, [it.codec, it.bitrate ? (it.bitrate + 'k') : ''].filter(Boolean).join(' '), it.tags].filter(Boolean).join(' · ')
        : ([it.artist, it.album, it.duration].filter(Boolean).join(' · ') || it.kind);
      const badge = trackBadge(it);
      const isSolo = isHist && (it.kind === 'podcast' || it.kind === 'radio');
      const playList = isHist ? (isSolo ? [it] : histMusic) : list;
      const playIdx = isHist ? (isSolo ? 0 : histMusicIdx++) : i;
      frag.appendChild(buildTrackRow(it, playIdx, playList, badge));
    });
    box.appendChild(frag);
  }

  function refreshOnlineAfterVipChange() {
    if (!hasSource('online')) return;
    if (state.onlineMode === 'search' && $('searchInput') && $('searchInput').value) {
      $('searchForm').dispatchEvent(new Event('submit', { cancelable: true }));
      return;
    }
    if (state.activeBoard) loadBoardTracks(state.activeBoard);
  }

  function syncSheetFav() {
    const cur = currentTrack();
    const isRadio = !!(cur && cur.kind === 'radio');
    const key = cur ? itemKey(cur) : '';
    const isOn = isRadio ? isRadioSubscribed(cur) : !!(cur && state.favKeys.has(key));
    [$('sheetFav'), $('btnDockFav'), $('embFav')].forEach((btn) => {
      if (!btn) return;
      btn.style.display = '';
      btn.classList.toggle('fav-on', isOn);
      btn.classList.toggle('active', btn.id === 'embFav' && isOn);
      const svg = btn.querySelector('svg');
      if (svg) svg.classList.toggle('ico-fill', isOn);
      btn.title = isOn ? tr('取消收藏', 'Remove from favorites') : tr('收藏', 'Favorite');
    });
    if ($('embFav')) {
      const lbl = $('embFav').querySelector('.np-tool-lbl');
      if (lbl) lbl.textContent = isOn ? tr('已收藏', 'Saved') : tr('收藏', 'Favorite');
    }
    [$('sheetAddPl'), $('embAddPl')].forEach((btn) => { if (btn) btn.style.display = isRadio ? 'none' : ''; });
    const canWrite = canDownloadTracks();
    const canDl = !!(canWrite && isDownloadableItem(cur));
    const canDel = !!(canWrite && cur && cur.kind === 'library' && cur.file);
    [$('sheetDownload'), $('embDownload')].forEach((btn) => { if (btn) btn.style.display = canDl ? '' : 'none'; });
    [$('sheetDelete'), $('embDelete')].forEach((btn) => { if (btn) btn.style.display = canDel ? '' : 'none'; });
    syncTransportStates();
  }

  function removeFromQueue(idx, ev) {
    if (ev) ev.stopPropagation();
    if (idx < 0 || idx >= state.queue.length) return;
    const removed = state.queue[idx];
    const localPlId = state.queue._localPlId || '';
    if (localPlId && removed) { try { removeLocalPlaylistItem(localPlId, itemKey(removed)); loadFavoritesAndHistory(); } catch (_) {} }
    if (state.queue.length === 1) { clearQueue(); return; }
    markQueueDirty(); delete state.queue._title;
    state.queue.splice(idx, 1);
    if (idx < state.current) {
      state.current--;
    } else if (idx === state.current) {
      playIndex(Math.min(idx, state.queue.length - 1));
      return;
    }
    saveQueueState(true);
    renderQueue();
    renderAllHighlights();
  }

  const QUEUE_STORAGE_KEY = 'queue';
  const QUEUE_LIMIT = 500;
  let queueVersion = 0, renderedQueueVersion = -1, renderedQueueCurrent = -1;
  function markQueueDirty() { queueVersion++; }
  // 队列、当前索引与进度合并存一个键，与 muziko.json 的 queue 字段一致。
  function saveQueueState(includeTime) {
    try {
      const cur = currentTrack();
      const total = state.queue.length;
      const start = total > QUEUE_LIMIT
        ? Math.max(0, Math.min(state.current - Math.floor(QUEUE_LIMIT / 2), total - QUEUE_LIMIT))
        : 0;
      const time = includeTime && cur && cur === state.mediaItem && cur.kind !== 'radio'
        ? Math.floor(currentRoutePosition() || 0) : 0;
      const saved = {
        queue: state.queue.slice(start, start + QUEUE_LIMIT),
        index: state.current >= start ? state.current - start : -1,
        time,
      };
      saveLocalValue(QUEUE_STORAGE_KEY, JSON.stringify(saved));
    } catch (_) {}
  }

  function restoreQueueState() {
    try {
      const raw = localStorage.getItem(QUEUE_STORAGE_KEY);
      if (!raw) return;
      const saved = JSON.parse(raw);
      if (!saved || !Array.isArray(saved.queue) || !saved.queue.length) return;
      const selected = saved.queue[saved.index];
      state.queue = saved.queue.filter((it) => it && it.url);
      if (!state.queue.length) return;
      queueVersion++;
      state.current = Math.max(0, state.queue.indexOf(selected));
      const item = currentTrack();
      const seq = beginMediaSession(item);
      const sub = trackSubtitle(item);
      $('nowTitle').textContent = item.title || tr('未知曲目', 'Unknown Track');
      $('nowSub').textContent = sub;
      $('bigTitle').textContent = item.title || tr('未知曲目', 'Unknown Track');
      $('bigSub').textContent = sub;
      renderBigMetaTags(item);
      syncTransportStates();
      if (Number.isFinite(saved.time) && saved.time > 1 && item.kind !== 'radio') {
        const resumed = fmtTime(saved.time);
        $('curTime').textContent = resumed;
        if ($('sheetCurTime')) $('sheetCurTime').textContent = resumed;
      }
      if (item.pic) setCover(item.pic);
      const playUrl = resolvedPlayUrl(item, false, state.effectiveQuality);
      if (!needsHlsFor(item, playUrl)) audio.src = playUrl;
      audio.playbackRate = isLiveTrack(item) ? 1.0 : speedSteps[state.speedIdx];
      if (item === selected && Number.isFinite(saved.time) && saved.time > 1 && item.kind !== 'radio') {
        armRouteResume(seq, saved.time, false);
      }
    } catch (_) {}
  }

  function moveQueueItem(fromIdx, toIdx) {
    if (fromIdx === toIdx || fromIdx < 0 || toIdx < 0 || fromIdx >= state.queue.length || toIdx >= state.queue.length) return;
    markQueueDirty();
    const [moved] = state.queue.splice(fromIdx, 1);
    state.queue.splice(toIdx, 0, moved);
    if (state.current === fromIdx) {
      state.current = toIdx;
    } else if (fromIdx < state.current && toIdx >= state.current) {
      state.current--;
    } else if (fromIdx > state.current && toIdx <= state.current) {
      state.current++;
    }
    saveQueueState(true);
    renderQueue();
  }

  let dragFromIdx = -1, dragOverIdx = -1;
  function queueVisible() {
    return $('sheetBackdrop').classList.contains('open') && (sheetCols() === 3 || state.sheetMode === 'queue');
  }
  function setQueueRowPlaying(row, on) {
    if (!row) return;
    row.classList.toggle('playing', !!on);
    const art = row.querySelector('.row-art');
    if (!art) return;
    const ov = art.querySelector('.eq-overlay');
    if (on && !ov) {
      const d = document.createElement('div');
      d.className = 'eq-overlay';
      d.innerHTML = '<span class="eq"><i></i><i></i><i></i></span>';
      art.appendChild(d);
    } else if (!on && ov) {
      ov.remove();
    }
  }
  const wideSheetMql = window.matchMedia ? window.matchMedia('(min-width: 720px)') : null;
  const threeColMql = window.matchMedia ? window.matchMedia('(min-width: 1000px)') : null;
  function renderQueue() {
    const total = state.queue.length;
    const countText = total && state.current >= 0 ? (state.current + 1) + '/' + total : total;
    $('sheetTabQueue').textContent = tr('队列', 'Queue') + ' (' + countText + ')';
    syncSheetFav();
    const qMore = $('btnQueueMore');
    if (qMore) qMore.style.display = (queueVisible() && total > 0) ? '' : 'none';
    if (!queueVisible()) return;
    const podFeed = total ? queuePodcastFeed() : null;
    if (!podFeed) state.podcastUnheardOnly = false;
    const body = $('queueBody'), qBox = body.parentElement;
    if (qBox) qBox.classList.toggle('is-empty', !total);
    if (!total) {
      clearQueueDrag();
      if (qBox) qBox.classList.add('is-single');
      renderedQueueVersion = queueVersion;
      renderedQueueCurrent = -1;
      body.innerHTML = '<div class="empty">' + tr('播放队列为空，点击任意曲目即可加入', 'Queue is empty — pick any track to play') + '</div>';
      return;
    }
    const applyUnheardFilter = () => {
      const hidePlayed = !!(podFeed && state.podcastUnheardOnly);
      let visCount = 0;
      for (let i = 0; i < body.children.length; i++) {
        const it = state.queue[i];
        const hide = hidePlayed && i !== state.current && it && it.kind === 'podcast' && podcastEpisodePlayed(it);
        body.children[i].style.display = hide ? 'none' : '';
        if (!hide) visCount++;
      }
      if (qBox) qBox.classList.toggle('is-single', visCount <= 1);
    };
    if (renderedQueueVersion === queueVersion && body.children.length === total) {
      if (renderedQueueCurrent !== state.current) {
        const prevRow = body.children[renderedQueueCurrent], prevItem = state.queue[renderedQueueCurrent];
        if (prevRow && prevItem && prevItem.kind === 'podcast') prevRow.querySelector('.row-sub').textContent = podcastEpisodeSub(prevItem);
        setQueueRowPlaying(prevRow, false);
        setQueueRowPlaying(body.children[state.current], true);
        renderedQueueCurrent = state.current;
      }
      applyUnheardFilter();
      return;
    }
    clearQueueDrag();
    renderedQueueVersion = queueVersion;
    renderedQueueCurrent = state.current;
    body.innerHTML = '';
    const frag = document.createDocumentFragment();
    for (let i = 0; i < total; i++) {
      const item = state.queue[i];
      const isPlaying = i === state.current;
      const row = document.createElement('div');
      row.className = 'row' + (isPlaying ? ' playing' : '');
      row.tabIndex = 0;
      row.dataset.qidx = String(i);
      row.dataset.key = itemKey(item);
      row.dataset.url = item.url || '';
      if (item.rawUrl) row.dataset.rawUrl = item.rawUrl;
      if (item.kind) row.dataset.kind = item.kind;
      const picSrc = resolvedPicUrl(item.pic || picCache.get(itemKey(item)) || '');
      const artHTML = picSrc
        ? '<img loading="lazy" decoding="async" fetchpriority="low" alt="">'
        : coverFallbackSVG(item.kind);
      const badge = trackBadge(item);
      const vipTag = item.vipTag || '';
      const vipSt = vipTag && item.source ? (state.vips || []).find((a) => a.platform === item.source) : null;
      const vipOn = vipTag ? (!!item.vipPlayable && (!vipSt || (!!vipSt.loggedIn && vipSt.tokenState !== 'invalid'))) : false;
      const vipHTML = vipTag
        ? '<span class="vip-pill ' + (vipOn ? 'on' : 'off') + '" title="' + (vipOn ? tr('会员已解锁，可播放', 'Unlocked & playable') : tr('需对应平台会员或数字专辑，当前可能无法播放', 'Requires membership/album')) + '"></span>'
        : '';
      row.innerHTML =
        '<div class="row-art">' + artHTML + (isPlaying ? '<div class="eq-overlay"><span class="eq"><i></i><i></i><i></i></span></div>' : '') + '</div>' +
        '<div class="row-info"><div class="row-title"></div><div class="row-sub"></div></div>' +
        vipHTML + (badge ? '<span class="tag"></span>' : '') +
        '<div class="row-actions"><button type="button" class="drag-handle" data-act="drag" title="' + tr('拖动排序', 'Drag to reorder') + '">' + SVG_GRIP + '</button><button class="icon-btn" type="button" data-act="m" title="' + tr('更多操作', 'More') + '">' + SVG_MORE + '</button></div>';
      if (picSrc) row.querySelector('.row-art img').src = picSrc;
      row.querySelector('.row-title').textContent = item.title;
      row.querySelector('.row-sub').textContent = item.kind === 'podcast' ? podcastEpisodeSub(item) : (item.artist || (item.kind === 'radio' ? tr('网络电台', 'Radio') : tr('曲库', 'Library')));
      if (vipTag) row.querySelector('.vip-pill').textContent = vipTag;
      if (badge) row.querySelector('.tag').textContent = badge;
      frag.appendChild(row);
    }
    body.appendChild(frag);
    applyUnheardFilter();
  }

  const queueBodyEl = $('queueBody'), queueBoxEl = queueBodyEl.parentElement;
  const queueIndexAt = (el) => {
    const row = el && el.closest ? el.closest('.row[data-qidx]') : null;
    const i = row ? parseInt(row.dataset.qidx, 10) : -1;
    return Number.isInteger(i) && state.queue[i] ? { i, item: state.queue[i], row } : null;
  };
  let dragActive = false, dragJustEnded = false;
  queueBodyEl.addEventListener('click', (e) => {
    if (dragJustEnded) { dragJustEnded = false; return; }
    const hit = queueIndexAt(e.target);
    if (!hit) return;
    const actEl = e.target.closest('[data-act]');
    const act = actEl && actEl.dataset.act;
    if (act === 'm') { e.stopPropagation(); openTrackContextMenu(actEl, hit.item, { inQueue: true, onPlay: () => playIndex(hit.i), onRemoveQueue: () => removeFromQueue(hit.i) }); return; }
    if (act === 'drag') { e.stopPropagation(); return; }
    if (e.target.closest('.row-art')) {
      e.stopPropagation();
      if (hit.i === state.current) togglePlay(); else playIndex(hit.i);
      return;
    }
    if (hit.i === state.current) {
      if (!audio.paused || state.wantsPlayback) openSheet('np');
      else resumePlayback();
    } else playIndex(hit.i);
  });
  queueBodyEl.addEventListener('contextmenu', (e) => {
    const hit = queueIndexAt(e.target);
    if (!hit) return;
    e.preventDefault();
    openTrackContextMenu(e, hit.item, { inQueue: true, onPlay: () => playIndex(hit.i), onRemoveQueue: () => removeFromQueue(hit.i) });
  });
  queueBodyEl.addEventListener('keydown', (e) => {
    if (e.key !== 'Enter' && e.key !== ' ') return;
    const hit = queueIndexAt(e.target);
    if (!hit || e.target !== hit.row) return;
    e.preventDefault();
    e.stopPropagation();
    if (hit.i === state.current && (!audio.paused || state.wantsPlayback)) openSheet('np');
    else playIndex(hit.i);
  });
  let dragGhost = null, dragSrcRow = null, dragOverRow = null, dragGrabOffsetY = 0, dragGhostBaseY = 0, dragGhostH = 0, dragLastY = 0, dragScrollRaf = 0;
  const startQueueDrag = (srcRow, clientY) => {
    if (!srcRow) return;
    const rect = srcRow.getBoundingClientRect();
    dragGrabOffsetY = clientY - rect.top;
    dragGhostBaseY = rect.top;
    dragGhostH = rect.height;
    dragLastY = clientY;
    if (dragGhost) dragGhost.remove();
    dragGhost = srcRow.cloneNode(true);
    dragGhost.classList.remove('dragging', 'drag-over', 'drag-after');
    dragGhost.classList.add('queue-drag-ghost');
    dragGhost.removeAttribute('data-qidx');
    dragGhost.removeAttribute('tabindex');
    dragGhost.setAttribute('aria-hidden', 'true');
    dragGhost.style.left = rect.left + 'px';
    dragGhost.style.top = rect.top + 'px';
    dragGhost.style.width = rect.width + 'px';
    document.body.appendChild(dragGhost);
    srcRow.classList.add('dragging');
  };
  function updateQueueDragAt(clientY) {
    dragLastY = clientY;
    const box = queueBoxEl.getBoundingClientRect();
    const probeX = box.left + box.width / 2;
    const probeY = Math.min(box.bottom - 2, Math.max(box.top + 2, clientY));
    let hit = queueIndexAt(document.elementFromPoint(probeX, probeY)) || queueIndexAt(document.elementFromPoint(probeX, Math.max(box.top + 2, probeY - 6)));
    if (!hit) { const vis = [...queueBodyEl.children].filter((r) => r.style.display !== 'none'); hit = queueIndexAt(clientY <= box.top + 12 ? vis[0] : vis[vis.length - 1]); }
    if (dragGhost) {
      const y = Math.min(box.bottom - dragGhostH * 0.75, Math.max(box.top - dragGhostH * 0.25, clientY - dragGrabOffsetY));
      dragGhost.style.transform = 'translate3d(0,' + (y - dragGhostBaseY) + 'px,0) scale(1.01)';
    }
    if (dragOverRow && (!hit || dragOverRow !== hit.row)) {
      dragOverRow.classList.remove('drag-over', 'drag-after');
      dragOverRow = null;
    }
    if (!hit) return;
    dragOverIdx = hit.i;
    const over = hit.i !== dragFromIdx;
    hit.row.classList.toggle('drag-over', over);
    hit.row.classList.toggle('drag-after', over && dragFromIdx < hit.i);
    dragOverRow = over ? hit.row : null;
  }
  function tickQueueDragScroll() {
    dragScrollRaf = 0;
    if (dragFromIdx < 0) return;
    const box = queueBoxEl.getBoundingClientRect();
    const edge = 40;
    let delta = 0;
    if (dragLastY < box.top + edge) delta = -Math.ceil(((box.top + edge - dragLastY) / edge) * 14);
    else if (dragLastY > box.bottom - edge) delta = Math.ceil(((dragLastY - (box.bottom - edge)) / edge) * 14);
    if (!delta) return;
    const prev = queueBoxEl.scrollTop;
    queueBoxEl.scrollTop += delta;
    if (queueBoxEl.scrollTop !== prev) updateQueueDragAt(dragLastY);
    dragScrollRaf = requestAnimationFrame(tickQueueDragScroll);
  }
  function clearQueueDrag() {
    dragFromIdx = -1; dragOverIdx = -1; dragActive = false;
    if (dragScrollRaf) { cancelAnimationFrame(dragScrollRaf); dragScrollRaf = 0; }
    if (dragGhost) { dragGhost.remove(); dragGhost = null; }
    if (dragSrcRow) { dragSrcRow.classList.remove('dragging'); dragSrcRow = null; }
    if (dragOverRow) { dragOverRow.classList.remove('drag-over', 'drag-after'); dragOverRow = null; }
  }
  queueBodyEl.addEventListener('pointerdown', (e) => {
    if (e.pointerType === 'mouse' && e.button !== 0) return;
    const handle = e.target && e.target.closest ? e.target.closest('.drag-handle') : null;
    if (!handle) return;
    const hit = queueIndexAt(handle);
    if (!hit) return;
    dragFromIdx = hit.i; dragOverIdx = hit.i; dragSrcRow = hit.row; dragActive = true;
    e.preventDefault();
    startQueueDrag(hit.row, e.clientY);
  });
  window.addEventListener('pointermove', (e) => {
    if (dragFromIdx < 0) return;
    e.preventDefault();
    updateQueueDragAt(e.clientY);
    const box = queueBoxEl.getBoundingClientRect();
    if (!dragScrollRaf && (e.clientY < box.top + 40 || e.clientY > box.bottom - 40)) {
      dragScrollRaf = requestAnimationFrame(tickQueueDragScroll);
    }
  });
  queueBoxEl.addEventListener('touchmove', (e) => { if (dragFromIdx >= 0 && dragActive) e.preventDefault(); }, { passive: false });
  window.addEventListener('pointerup', () => {
    if (dragFromIdx < 0) return;
    const from = dragFromIdx, to = dragOverIdx, moved = dragActive;
    clearQueueDrag();
    if (moved) { dragJustEnded = true; setTimeout(() => { dragJustEnded = false; }, 0); }
    if (moved && from >= 0 && to >= 0 && from !== to) moveQueueItem(from, to);
  });
  window.addEventListener('pointercancel', clearQueueDrag);
  window.addEventListener('blur', clearQueueDrag);
  window.addEventListener('keydown', (e) => { if (e.key === 'Escape' && dragFromIdx >= 0) { clearQueueDrag(); e.preventDefault(); e.stopImmediatePropagation(); } });
  const blurSearchInput = () => { const ae = document.activeElement; if (ae?.tagName === 'INPUT' && ae.closest('.field-wrap')) ae.blur(); };
  document.querySelector('main').addEventListener('submit', blurSearchInput, true);
  document.querySelector('main').addEventListener('touchmove', blurSearchInput, { passive: true });
  document.addEventListener('pointerdown', (e) => { if (!e.target?.closest?.('.field-wrap, .menu-pop')) blurSearchInput(); }, true);

  // 列表行本身可获得焦点：回车/空格与点击等价，键盘和遥控器都能播放。
  document.querySelector('main').addEventListener('keydown', (e) => {
    if (e.key !== 'Enter' && e.key !== ' ') return;
    const row = e.target && e.target.closest ? e.target.closest('.row') : null;
    if (!row || e.target !== row) return;
    e.preventDefault();
    e.stopPropagation();
    row.click();
  });

  // 封面加载失败时按内容类型退回语义图标占位，避免整片空白或破图。
  document.addEventListener('error', (e) => {
    const img = e.target;
    if (!img || img.tagName !== 'IMG') return;
    const failSrc = img.currentSrc || img.src;
    if (failSrc && !failSrc.startsWith('data:')) {
      if (failedPics.size > 200) failedPics.clear();
      failedPics.set(failSrc, Date.now());
    }
    if (img.id === 'coverImg' || img.id === 'bigCoverImg') {
      img.classList.remove('show');
      img.removeAttribute('src');
      return;
    }
    const art = img.closest && img.closest('.row-art');
    if (!art) return;
    img.remove();
    const row = art.closest('.row');
    if (!art.querySelector('svg')) art.insertAdjacentHTML('afterbegin', coverFallbackSVG(row && row.dataset.kind));
  }, true);

  function renderPlayingRows() {
    const cur = currentTrack(), url = cur && cur.url, feedUrl = cur && cur.kind === 'podcast' ? cur.feedUrl : '', plKey = cur && state.queue._plKey ? state.queue._plKey : '';
    const esc = (s) => (typeof CSS !== 'undefined' && CSS.escape) ? CSS.escape(s) : '';
    const matching = (url ? (esc(url) ? ', main .row[data-url="' + esc(url) + '"]' : ', main .row[data-url]') : '')
      + (feedUrl ? (esc(feedUrl) ? ', main .row[data-feed-url="' + esc(feedUrl) + '"]' : ', main .row[data-feed-url]') : '')
      + (plKey ? (esc(plKey) ? ', main .row[data-pl-key="' + esc(plKey) + '"]' : ', main .row[data-pl-key]') : '');
    document.querySelectorAll('main .row.playing' + matching).forEach((row) => {
      const on = (!!url && row.dataset.url === url) || (!!feedUrl && row.dataset.feedUrl === feedUrl) || (!!plKey && row.dataset.plKey === plKey);
      if (row.classList.contains('playing') !== on) setQueueRowPlaying(row, on);
    });
  }
  function renderAllHighlights() {
    renderPlayingRows();
    syncTransportStates();
    syncSheetFav();
  }

  function resolvedPlayUrl(item, forceProxyUrl, quality = state.quality, forceFresh = false) {
    if (!item) return '';
    const useProxy = !!(forceProxyUrl || state.forceProxy);
    const direct = !useProxy && item.directUrl && (item.kind === 'podcast' || item.kind === 'radio');
    let raw = direct ? item.directUrl : item.url;
    // 电台订阅可能来自其他访问地址，按原始流地址重建同源代理 URL。
    if (!direct && item.kind === 'radio' && item.key && item.key.indexOf('radio:') === 0) {
      raw = '/net/' + item.key.slice(6);
    }
    const resource = coreResource(raw);
    if (!resource) return '';
    const u = resource.target;
    if (!direct && resource.trusted) {
      if (u.pathname.includes('/net/') && item.kind === 'online') {
        if (quality) u.searchParams.set('quality', quality);
        if (item.title) u.searchParams.set('title', item.title);
        if (item.artist) u.searchParams.set('artist', item.artist);
        if (useProxy) u.searchParams.set('proxy', '1');
        if (forceFresh) u.searchParams.set('fresh', '1');
      }
    }
    if (item === currentTrack()) {
      const sub = trackSubtitle(item) + (u.href.includes('/net/') && (item.kind !== 'online' || u.href.includes('proxy=1')) ? ' · ' + tr('代理', 'Proxy') : '');
      if ($('nowSub')) $('nowSub').textContent = sub;
      if ($('bigSub')) $('bigSub').textContent = sub;
    }
    return u.href;
  }

