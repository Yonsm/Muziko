  const RADIO_HIST_KEY = 'radio_hist';
  const RADIO_COUNTRY_KEY = 'radio_country';
  const RADIO_CAT_ORDER = IS_ZH
    ? ['音乐', '国际', '交通', '新闻', '文艺', '综合', '爵士', '古典', '轻音', '摇滚', '电子', '怀旧', '谈话', '英语', '自定义']
    : ['Music', 'Global', 'Traffic', 'News', 'Arts', 'General', 'Jazz', 'Classical', 'Ambient', 'Rock', 'Electronic', 'Oldies', 'Talk', 'English', 'Custom'];
  function trackBadge(it) {
    if (!it) return '';
    if (it.kind === 'radio') return feedLabel('radio', it.source) || tr('电台', 'Radio');
    if (it.kind === 'podcast') return feedLabel('podcast', it.source) || tr('播客', 'Podcast');
    if (it.kind === 'library') return tr('曲库', 'Lib');
    return srcNames[it.source] || (it.source ? it.source.toUpperCase() : tr('曲库', 'Lib'));
  }
  function normalizeRadioItem(r, defSrc = '', defCountry = '') {
    const source = r.source || defSrc;
    const rawUrl = r.rawUrl || r.directUrl || (/^https?:\/\//i.test(r.url || '') ? r.url : '');
    const enc = rawUrl ? b64url(rawUrl) : '';
    const proxyUrl = enc ? '/net/' + enc : (r.url || '');
    return {
      key: r.key || (enc ? 'radio:' + enc : ''), title: r.name || r.title || tr('未命名电台', 'Untitled Radio'),
      artist: tr('网络电台', 'Radio'), category: r.category || tr('电台', 'Radio'),
      url: proxyUrl || rawUrl, directUrl: r.directUrl || rawUrl, rawUrl,
      pic: securePic(r.pic || ''), codec: r.codec || '', bitrate: Number(r.bitrate) || 0,
      country: r.country || (source && source === feedRegionId('radio') ? defCountry : ''), source, tags: r.tags || '', kind: 'radio',
    };
  }
  function radioSubs() {
    return builtinPlaylistItems('radio').filter((r) => r && (r.url || r.directUrl || r.rawUrl) && (r.title || r.name)).map(normalizeRadioItem);
  }
  function radioSubMatches(a, b) {
    if (!a || !b) return false;
    const ka = itemKey(a), kb = itemKey(b);
    return (ka && kb && ka === kb) || (a.url && b.url && a.url === b.url) || (a.rawUrl && b.rawUrl && a.rawUrl === b.rawUrl);
  }
  function radioSubscriptions() {
    const keys = new Set(), urls = new Set(), rawURLs = new Set();
    for (const r of radioSubs()) {
      const key = itemKey(r);
      if (key) keys.add(key);
      if (r.url) urls.add(r.url);
      if (r.rawUrl) rawURLs.add(r.rawUrl);
    }
    return (r) => keys.has(itemKey(r)) || urls.has(r.url) || rawURLs.has(r.rawUrl);
  }
  function isRadioSubscribed(r, subscribed = radioSubscriptions()) { return !!r && subscribed(r); }
  function normalizeRadioSelection() {
    if (!feedIsRemote('radio', state.radioSourceFilter)) {
      if (state.radioCat && !state.radios.some((r) => (r.category || tr('电台', 'Radio')) === state.radioCat)) state.radioCat = '';
    } else if (state.radioCat) {
      state.radioCat = '';
    }
  }
  function radioPlaylistEntry(r) {
    const name = r.title || r.name || '';
    return {
      key: r.key || itemKey(r), name, title: name, category: r.category || tr('自定义', 'Custom'),
      url: r.url || r.directUrl || r.rawUrl || '', directUrl: r.directUrl || '', rawUrl: r.rawUrl || '',
      pic: r.pic || '', codec: r.codec || '', bitrate: r.bitrate || 0, country: r.country || '',
      source: r.source || 'radio', tags: r.tags || '', kind: 'radio',
    };
  }
  function toggleRadioSub(r, ev) {
    if (ev) ev.stopPropagation();
    if (!r) return false;
    try {
      const entry = radioPlaylistEntry(r);
      const added = toggleBuiltinPlaylist('radio', entry, (x) => radioSubMatches(x, r));
      loadFavoritesAndHistory();
      renderRadios();
      renderAllHighlights();
      showToast((added ? tr('已收藏：', 'Added to favorites: ') : tr('已取消收藏：', 'Removed from favorites: ')) + entry.name);
      return true;
    } catch (err) { showToast(err.message, true); return false; }
  }
  const RADIO_SOURCE_KEY = 'radio_source';
  function loadRadioSource() {
    let v = '';
    try { v = localStorage.getItem(RADIO_SOURCE_KEY) || ''; } catch (_) {}
    return (v && state.radioSources.includes(v)) ? v : (state.radioSources[0] || v || '');
  }
  function saveRadioSource(id) { try { saveLocalValue(RADIO_SOURCE_KEY, id); } catch (_) {} }
  function radioRegionOptions(id) {
    const opts = [['', tr('全球', 'Global'), false, 'flag:']];
    const seen = new Set(['']);
    const pushCode = (code) => {
      const up = (code || '').toUpperCase();
      if (up.length !== 2 || seen.has(up)) return;
      seen.add(up);
      opts.push([up, regionLabel(up, 'radio'), false, 'flag:' + up]);
    };
    const statics = feedRegions('radio', id);
    (statics.length ? statics : (state.radioCountries.length ? state.radioCountries.map((c) => c.code) : [])).forEach(pushCode);
    return opts;
  }
  function selectRadioCountry(code, srcId) {
    const regionId = srcId || feedRegionId('radio');
    const prevSrc = state.radioSourceFilter;
    const q = ($('radioFilter') && $('radioFilter').value) || '';
    const searching = !!(q && state.radioListMode === 'search');
    state.radioCountry = code || '';
    saveRegion(RADIO_COUNTRY_KEY, state.radioCountry);
    state.radioBoard = '';
    if (regionId) {
      if (prevSrc !== regionId) state.radioBoards = [];
      state.radioSourceFilter = regionId;
      saveRadioSource(regionId);
    }
    renderRadioSources();
    if (searching) searchRadios(q); else loadRadioBoard('');
  }
  function renderRadioSources() {
    renderFeedSourceSeg(
      'radioSourceSeg', state.radioSources || [],
      'radioSourceFilter', 'radio', state.radioCountry,
      radioRegionOptions, selectRadioCountry, applyRadioSource,
      (id) => feedLabel('radio', id)
    );
  }
  function applyRadioSource(id) {
    const q = ($('radioFilter') && $('radioFilter').value) || '';
    const searching = !!(q && state.radioListMode === 'search');
    beginRadioSession();
    state.radioSourceFilter = id;
    saveRadioSource(id);
    normalizeRadioSelection();
    renderRadioSources();
    if (!feedIsRemote('radio', id)) {
      state.radioListMode = searching ? 'search' : 'board';
      state.radioQuery = searching ? q : '';
      renderRadioBoards();
      void ensureRadiosLoaded();
      return;
    }
    state.radioBoard = '';
    state.radioBoards = [];
    if (searching && id === feedRegionId('radio')) { searchRadios(q); return; }
    loadRadioBoard('', searching ? q : '');
  }
  function filteredRadioList() { return !feedIsRemote('radio', state.radioSourceFilter) ? state.radios : state.radioList; }
  function visibleRadioList() {
    let list = filteredRadioList();
    const regionId = feedRegionId('radio');
    if (!regionId || state.radioSourceFilter !== regionId) {
      const isLocal = !feedIsRemote('radio', state.radioSourceFilter);
      const kw = (($('radioFilter') && $('radioFilter').value) || '').toLowerCase();
      list = list.filter((r) => {
        if (isLocal && state.radioCat && (r.category || tr('电台', 'Radio')) !== state.radioCat) return false;
        return !kw || (r.title || '').toLowerCase().includes(kw) || (r.category || '').toLowerCase().includes(kw) || (r.tags || '').toLowerCase().includes(kw);
      });
    }
    return list;
  }
  const syncRadioArrows = registerChipStrip('radio', 'radioBoardTabs', 'radioBoardLeft', 'radioBoardRight');
  function renderRadioBoards() {
    normalizeRadioSelection();
    renderSubChips({
      wrapId: 'radioBoardWrap', tabsId: 'radioBoardTabs', syncArrows: syncRadioArrows,
      source: state.radioSourceFilter, isRemote: feedIsRemote('radio', state.radioSourceFilter), searching: state.radioListMode === 'search',
      resultCount: visibleRadioList().length, boards: state.radioBoards, activeBoard: state.radioBoard,
      items: filteredRadioList(), activeCat: state.radioCat,
      catOrder: RADIO_CAT_ORDER,
      onBoard: (id) => loadRadioBoard(id),
      onResetCat: () => { state.radioCat = ''; },
      onCat: (cat) => { state.radioCat = cat; renderRadioBoards(); renderRadios(); },
    });
  }
  let radioRenderedSrc = '';
  function renderRadios() {
    radioRenderedSrc = state.radioSourceFilter;
    const list = visibleRadioList();
    const box = $('radioList');
    clearListLoading(box, true);
    if (!list.length) {
      const msg = state.radioList.length
        ? tr('该筛选条件下没有电台', 'No stations match this filter')
        : (state.radioListMode === 'search' ? tr('没有找到相关电台', 'No matching stations found') : tr('暂无电台', 'No stations'));
      box.innerHTML = '<div class="empty">' + msg + '</div>';
      return;
    }
    box.innerHTML = '';
    const frag = document.createDocumentFragment();
    const searchQ = state.radioListMode === 'search' ? state.radioQuery : '';
    list.forEach((r, i) => {
      const tech = [r.codec, r.bitrate ? (r.bitrate + 'k') : ''].filter(Boolean).join(' ');
      r._sub = [r.category, tech, r.tags].filter(Boolean).join(' · ') || tr('网络电台', 'Radio');
      const row = buildTrackRow(r, i, list, '');
      if (searchQ) row.querySelector('.row-title').innerHTML = highlightPodcast(r.title || '', searchQ);
      frag.appendChild(row);
    });
    box.appendChild(frag);
  }
  let radioBoardRequest = null, radioSessionSeq = 0;
  function abortRadioList() {
    if (radioBoardRequest) { radioBoardRequest.abort(); radioBoardRequest = null; }
  }
  function beginRadioSession() {
    abortRadioList();
    return ++radioSessionSeq;
  }
  async function loadRadioBoard(id, searchQ) {
    const session = beginRadioSession();
    if (!feedIsRemote('radio', state.radioSourceFilter)) {
      const fallback = feedRegionId('radio') || (state.radioSources || []).find((s) => feedIsRemote('radio', s)) || '';
      if (fallback) {
        state.radioSourceFilter = fallback;
        saveRadioSource(fallback);
        renderRadioSources();
      }
    }
    const activeSrc = state.radioSourceFilter;
    if (!searchQ && state.radioListMode === 'search' && $('radioFilter')) $('radioFilter').value = '';
    state.radioQuery = searchQ || '';
    state.radioBoard = id || '';
    state.radioListMode = searchQ ? 'search' : 'board';
    state.radioCat = '';
    renderRadioBoards();
    state.radioList = [];
    setListLoading($('radioList'));
    const request = radioBoardRequest = new AbortController();
    try {
      const meta = feedMeta('radio', activeSrc);
      const cc = (meta && meta.region) ? (state.radioCountry || '') : activeSrc;
      const data = await rpc('radios_boards', { country: cc, id: state.radioBoard, lang: IS_ZH ? 'zh' : 'en' }, request.signal, getApiTimeoutMs());
      if (session !== radioSessionSeq || request !== radioBoardRequest || state.radioSourceFilter !== activeSrc) return;
      if (Array.isArray(data.countries) && data.countries.length) {
        state.radioCountries = data.countries;
        renderRadioSources();
      }
      if (Array.isArray(data.boards) && data.boards.length && (data.boards.length > 1 || state.radioBoards.length <= 1)) {
        state.radioBoards = data.boards;
        if (!state.radioBoard) state.radioBoard = data.boards[0].id || '';
        renderRadioBoards();
      }
      state.radioList = (data.list || []).map((r) => normalizeRadioItem(r, activeSrc, state.radioCountry || ''));
      if (searchQ) renderRadioBoards();
      renderRadios();
    } catch (err) {
      if (session !== radioSessionSeq || request !== radioBoardRequest || state.radioSourceFilter !== activeSrc) return;
      renderListError($('radioList'), formatApiError(err, tr('榜单加载', 'Chart load')), true, () => loadRadioBoard(id, searchQ));
    } finally {
      if (request === radioBoardRequest) radioBoardRequest = null;
    }
  }
  async function addRadioFromPaste(q) {
    showToast(tr('正在解析电台地址...', 'Resolving radio URL...'));
    try {
      const data = await rpc('radio_resolve', { input: q, lang: IS_ZH ? 'zh' : 'en' }, undefined, getApiTimeoutMs());
      const items = (data.list || []).map((r) => normalizeRadioItem(r, 'my')).filter((r) => r.url);
      if (data.mode === 'list') {
        let n = 0;
        items.forEach((st) => { if (!isRadioSubscribed(st)) { toggleBuiltinPlaylist('radio', radioPlaylistEntry(st), (x) => radioSubMatches(x, st)); n++; } });
        if ($('radioFilter')) $('radioFilter').value = ''; state.mineId = 'radio'; mineTabUserPicked = true; switchTab('mine');
        showToast(n ? tr('已导入 ' + n + ' 项到收藏', 'Imported ' + n + ' items') : tr('清单条目均已在收藏中', 'All items already saved'));
        return;
      }
      if (data.mode === 'single' && items.length) {
        const st = items[0];
        if (!isRadioSubscribed(st)) toggleBuiltinPlaylist('radio', radioPlaylistEntry(st), (x) => radioSubMatches(x, st));
        loadFavoritesAndHistory();
        if ($('radioFilter')) $('radioFilter').value = '';
        const list = radioSubs();
        const idx = list.findIndex((x) => radioSubMatches(x, st));
        playFromList(list, idx >= 0 ? idx : 0);
        const hls = /mpegurl/i.test(data.contentType || '') || /\.m3u8($|\?)/i.test(st.rawUrl || st.url);
        showToast(tr('已收藏并开始播放：', 'Saved & playing: ') + st.title + (hls ? tr('（HLS 在部分浏览器可能无法播放）', ' (HLS may not play in some browsers)') : ''));
      }
    } catch (err) { showToast(formatApiError(err, tr('添加', 'Add')), true); }
  }
  async function searchRadios(keyword) {
    const q = keyword || '';
    const regionId = feedRegionId('radio');
    if (!q) {
      state.radioQuery = '';
      state.radioListMode = 'board';
      if (regionId && state.radioSourceFilter === regionId) loadRadioBoard(state.radioBoard || '');
      else { renderRadioBoards(); renderRadios(); }
      return;
    }
    if (/https?:\/\//i.test(q)) { await addRadioFromPaste(q); return; }
    radioHist.push(q);
    state.radioQuery = q;
    state.radioListMode = 'search';
    if (!regionId || state.radioSourceFilter !== regionId) { renderRadioBoards(); renderRadios(); return; }
    const session = beginRadioSession();
    state.radioList = [];
    renderRadioBoards();
    setListLoading($('radioList'));
    const request = radioBoardRequest = new AbortController();
    try {
      const data = await rpc('radio_resolve', { country: state.radioCountry || '', input: q, lang: IS_ZH ? 'zh' : 'en' }, request.signal, getApiTimeoutMs());
      if (session !== radioSessionSeq || request !== radioBoardRequest || state.radioSourceFilter !== regionId || state.radioListMode !== 'search') return;
      state.radioList = (data.list || []).map((r) => normalizeRadioItem(r, regionId, state.radioCountry || ''));
      renderRadioBoards();
      if (!state.radioList.length) {
        renderListError($('radioList'), tr('未找到与「' + q + '」匹配的电台', 'No stations matched ' + q));
        return;
      }
      renderRadios();
    } catch (err) {
      if (session !== radioSessionSeq || request !== radioBoardRequest || state.radioSourceFilter !== regionId || state.radioListMode !== 'search') return;
      renderListError($('radioList'), formatApiError(err, tr('搜索', 'Search')), true, () => searchRadios(q));
    } finally {
      if (request === radioBoardRequest) radioBoardRequest = null;
    }
  }
  const radioHist = historyStore(RADIO_HIST_KEY, 'radioFilter', (kw) => searchRadios(kw));

