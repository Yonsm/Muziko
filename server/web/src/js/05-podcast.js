  const PODCAST_HIST_KEY = 'podcast_hist';
  function podcastSubs() {
    return builtinPlaylistItems('podcast').filter((f) => f && f.kind !== 'podcast' && f.url && (f.name || f.title)).map((f) => ({
      id: f.id || '', name: f.name || f.title, category: f.category || '', url: f.url, pic: f.pic || '',
    }));
  }
  function podcastFavEpisodes() { return builtinPlaylistItems('podcast').filter((x) => x && x.kind === 'podcast' && x.url); }
  function isPodcastSubscribed(url) { return !!url && podcastSubs().some((f) => f.url === url); }
  function togglePodcastSub(f) {
    if (!f || !f.url) return false;
    try {
      const name = f.name || f.title || f.url;
      const added = toggleBuiltinPlaylist('podcast', { name, title: name, category: f.category || '', url: f.url, pic: f.pic || '' }, (x) => x.kind !== 'podcast' && x.url === f.url);
      loadFavoritesAndHistory();
      renderQueue();
      if (podcastRenderedKey) renderPodcastFeedList();
      renderAllHighlights();
      showToast((added ? tr('已订阅：', 'Followed: ') : tr('已取消订阅：', 'Unfollowed: ')) + name);
      return true;
    } catch (err) { showToast(err.message, true); return false; }
  }
  const feedRegions = (kind, id) => { const m = feedMeta(kind, id || feedRegionId(kind)); return (m && Array.isArray(m.regions)) ? m.regions : []; };
  const REGION_ZH_OVERRIDES = { CN: '中国', HK: '中国香港', TW: '中国台湾', MO: '中国澳门' };
  const regionDN = (() => { try { return Intl.DisplayNames ? new Intl.DisplayNames([IS_ZH ? 'zh-CN' : 'en'], { type: 'region' }) : null; } catch (_) { return null; } })();
  function regionLabel(code, kind) {
    const c = code || '', up = c.toUpperCase();
    if (kind === 'radio' && !c) return tr('全球', 'Global');
    if (IS_ZH && REGION_ZH_OVERRIDES[up]) return REGION_ZH_OVERRIDES[up];
    try { const n = regionDN && up.length === 2 ? regionDN.of(up) : ''; if (n) return n; } catch (_) {}
    return up || 'CN';
  }
  function detectDefaultRegion(kind) {
    const lang = (navigator.language || '').toLowerCase(), m = lang.match(/[-_]([a-z]{2})\b/);
    const cc = (m && m[1]) || (lang.includes('hant') ? 'tw' : '') || ({ ja: 'jp', ko: 'kr', en: 'us', de: 'de', fr: 'fr' }[lang.slice(0, 2)]) || 'cn';
    return kind === 'radio' ? cc.toUpperCase() : cc;
  }
  const loadRegion = (k, fb) => { try { const v = localStorage.getItem(k); return v !== null ? v : fb; } catch (_) { return fb; } };
  const saveRegion = (k, v) => { try { saveLocalValue(k, v); } catch (_) {} };

  function placeMenuPop(pop, anchor) {
    pop.style.right = 'auto';
    if (typeof anchor.getBoundingClientRect !== 'function') {
      pop.style.width = '';
      pop.style.maxHeight = '';
      const w = pop.offsetWidth || 160, h = pop.offsetHeight || 200;
      const top = Math.max(8, Math.min(anchor.y, window.innerHeight - h - 8));
      pop.style.top = top + 'px';
      pop.style.left = Math.max(8, Math.min(anchor.x, window.innerWidth - w - 8)) + 'px';
      pop.style.maxHeight = Math.max(120, window.innerHeight - top - 12) + 'px';
      return;
    }
    const seg = anchor.closest && anchor.closest('.source-seg');
    const r = (seg && seg.children.length === 1 ? seg : anchor).getBoundingClientRect();
    const vRect = seg ? seg.getBoundingClientRect() : r;
    pop.style.width = anchor.classList.contains('field-wrap') ? Math.min(r.width, window.innerWidth - 16) + 'px' : '';
    pop.style.maxHeight = '';
    const popW = pop.offsetWidth || 160, popH = pop.offsetHeight || 200;
    const belowAvail = window.innerHeight - vRect.bottom - 18;
    const aboveAvail = vRect.top - 18;
    const openAbove = belowAvail < Math.min(popH, 180) && aboveAvail > belowAvail;
    const maxH = Math.max(120, openAbove ? aboveAvail : belowAvail);
    const actualH = Math.min(popH, maxH);
    const top = openAbove ? Math.max(8, vRect.top - actualH - 6) : vRect.bottom + 6;
    pop.style.top = top + 'px';
    const alignR = !seg && !anchor.classList.contains('field-wrap');
    pop.style.left = Math.max(8, Math.min(alignR ? r.right - popW : r.left, window.innerWidth - popW - 8)) + 'px';
    pop.style.maxHeight = maxH + 'px';
  }
  let regionPopEl = null, regionPopAnchor = null;
  const closeRegionPopover = () => { if (regionPopEl) regionPopEl.classList.remove('open'); if (regionPopAnchor && regionPopAnchor.classList) regionPopAnchor.classList.remove('open'); regionPopAnchor = null; };
  function openRegionPopover(anchor, options, current, onPick, keepOpen) {
    if (regionPopEl && regionPopEl.classList.contains('open') && regionPopAnchor === anchor) { if (!keepOpen) closeRegionPopover(); return; }
    if (!regionPopEl) {
      regionPopEl = Object.assign(document.createElement('div'), { className: 'menu-pop', id: 'regionPop' });
      document.body.appendChild(regionPopEl);
      document.addEventListener('click', (e) => { if (regionPopEl.classList.contains('open') && !regionPopEl.contains(e.target) && (!regionPopAnchor || !regionPopAnchor.contains || !regionPopAnchor.contains(e.target))) closeRegionPopover(); });
      document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && regionPopEl.classList.contains('open')) { closeRegionPopover(); e.preventDefault(); e.stopPropagation(); } });
      document.addEventListener('scroll', (e) => { if (regionPopEl.classList.contains('open') && e.target !== regionPopEl && !regionPopEl.contains(e.target)) closeRegionPopover(); }, { passive: true, capture: true });
      window.addEventListener('resize', () => { if (regionPopEl.classList.contains('open')) closeRegionPopover(); }, { passive: true });
    }
    if (regionPopAnchor && regionPopAnchor !== anchor && regionPopAnchor.classList) regionPopAnchor.classList.remove('open');
    regionPopAnchor = anchor;
    if (anchor.classList) anchor.classList.add('open');
    const frag = document.createDocumentFragment();
    let activeBtn = null;
    const cur = typeof current === 'function' ? current() : current;
    const flagCache = openRegionPopover._fc || (openRegionPopover._fc = new Map());
    const flagOf = (cc) => {
      const up = String(cc || '').toUpperCase();
      if (up.length !== 2 || !/^[A-Z]{2}$/.test(up)) return '';
      if (flagCache.has(up)) return flagCache.get(up);
      const em = String.fromCodePoint(0x1F1E6 + up.charCodeAt(0) - 65, 0x1F1E6 + up.charCodeAt(1) - 65);
      let ok = false;
      try {
        const c = openRegionPopover._cv || (openRegionPopover._cv = Object.assign(document.createElement('canvas'), { width: 16, height: 16 }));
        const x = c.getContext('2d'); x.clearRect(0, 0, 16, 16); x.font = '13px sans-serif'; x.fillText(em, 1, 13);
        const d = x.getImageData(0, 0, 16, 16).data;
        for (let i = 0; i < d.length; i += 4) if (d[i + 3] > 10 && (Math.abs(d[i] - d[i + 1]) > 15 || Math.abs(d[i + 1] - d[i + 2]) > 15)) { ok = true; break; }
      } catch (_) {}
      flagCache.set(up, ok ? em : '');
      return ok ? em : '';
    };
    options.forEach((item) => {
      if (!item) { frag.appendChild(Object.assign(document.createElement('div'), { className: 'menu-sep' })); return; }
      const [code, label, danger, icon, badge] = item;
      const isAct = code === cur;
      const btn = Object.assign(document.createElement('button'), { type: 'button', className: 'menu-item' + (isAct ? ' active' : '') });
      if (icon && icon.startsWith('flag:')) {
        const em = flagOf(icon.slice(5));
        btn.insertAdjacentHTML('beforeend', em ? '<span class="menu-flag">' + em + '</span>' : ico('globe', 14));
      } else if (icon) {
        btn.insertAdjacentHTML('beforeend', icon.endsWith('-fill') ? ico(icon.slice(0, -5), 14, 'ico-fill') : ico(icon, 14));
      }
      btn.appendChild(Object.assign(document.createElement('span'), { className: 'menu-item-lbl', textContent: label }));
      if (badge) btn.appendChild(Object.assign(document.createElement('span'), { className: 'menu-dot', ariaHidden: 'true' }));
      if (danger) btn.style.color = 'var(--danger)';
      btn.onclick = (e) => { e.stopPropagation(); closeRegionPopover(); onPick(code); };
      if (isAct) activeBtn = btn;
      frag.appendChild(btn);
    });
    regionPopEl.replaceChildren(frag);
    regionPopEl.classList.add('open');
    placeMenuPop(regionPopEl, anchor);
    regionPopEl.scrollTop = activeBtn ? Math.max(0, activeBtn.offsetTop - (regionPopEl.clientHeight - activeBtn.offsetHeight) / 2) : 0;
  }
  function copyText(text) {
    if (!text) return;
    const done = () => showToast(tr('已复制', 'Copied'));
    const fail = () => showToast(tr('复制失败，请手动复制', 'Copy failed, please copy manually'), true);
    const fallback = () => {
      const ta = Object.assign(document.createElement('textarea'), { value: text });
      ta.style.cssText = 'position:fixed;opacity:0';
      document.body.appendChild(ta); ta.select();
      let ok = false;
      try { ok = document.execCommand('copy'); } catch (_) {}
      ta.remove();
      if (ok) done(); else fail();
    };
    if (navigator.clipboard && navigator.clipboard.writeText) { navigator.clipboard.writeText(text).then(done).catch(fallback); return; }
    fallback();
  }
  let trackInfoSeq = 0;
  function openTrackInfo(item) {
    if (!item) return;
    const infoSeq = ++trackInfoSeq;
    const rows = [[tr('曲目标题', 'Title'), item.title || item.file || '', true]];
    if (item.artist) rows.push([tr('歌手频道', 'Artist'), item.artist, true]);
    if (item.album) rows.push([tr('所属专辑', 'Album'), item.album, true]);
    const kindMap = { library: tr('曲库', 'Library'), online: tr('发现', 'Discover'), podcast: tr('播客', 'Podcast'), radio: tr('电台', 'Radio') };
    const kindLbl = kindMap[item.kind] || item.kind || '';
    const srcLbl = item.source ? ((srcNames[item.source] || item.source.toUpperCase()) + ' (' + item.source + ')') : '';
    if (kindLbl || srcLbl) rows.push([tr('来源类型', 'Source'), [kindLbl, srcLbl].filter(Boolean).join(' · '), false]);
    if (item.rid) rows.push([tr('曲目编号', 'Item ID'), item.rid, true]);
    if (item.dir) rows.push([tr('曲库目录', 'Folder'), item.dir, true]);
    if (item.vipTag) rows.push([tr('会员标识', 'Access'), item.vipTag, false]);
    const isCur = isCurrentTrackItem(item), proxied = isCur && (state.forceProxy || state.usedProxyFallback);
    const qMap = IS_ZH ? { '128k': '标准', '320k': '极高', lossless: '无损' } : { '128k': 'Standard', '320k': 'High', lossless: 'Lossless' };
    const tech = [];
    if (isCur && item.kind === 'online' && qMap[state.effectiveQuality]) tech.push(qMap[state.effectiveQuality]);
    if (item.codec) tech.push(String(item.codec).toUpperCase());
    if (item.bitrate > 0) tech.push(item.bitrate + ' kbps');
    if (proxied) tech.push(tr('代理', 'Proxy'));
    if (tech.length) rows.push([tr('音频参数', 'Audio'), tech.join(' · '), false]);
    if (item.duration) rows.push([tr('曲目时长', 'Length'), item.duration, false]);
    if (item.pubDate) rows.push([tr('发布时间', 'Date'), item.pubDate, false]);
    if (item.country) rows.push([tr('国家地区', 'Region'), regionLabel(item.country, item.kind) + ' (' + String(item.country).toUpperCase() + ')', false]);
    if (item.category) rows.push([tr('所属分类', 'Genre'), item.category, false]);
    if (item.tags) rows.push([tr('曲目标签', 'Tags'), item.tags, false]);
    if (item.file) rows.push([tr('本地路径', 'File'), item.file, true]);
    const seen = new Set();
    const addUrl = (lbl, u) => { if (u && !seen.has(u)) { seen.add(u); rows.push([lbl, u, true]); } };
    if (isCur && audio.currentSrc) addUrl(proxied ? tr('代理地址', 'Proxy') : tr('播放地址', 'Stream'), audio.currentSrc);
    addUrl(tr('曲目地址', 'Track'), item.url);
    addUrl(tr('直链地址', 'Direct'), item.directUrl);
    addUrl(tr('来源地址', 'Link'), item.rawUrl);
    addUrl(tr('封面链接', 'Cover'), item.pic);
    const box = $('trackInfoRows');
    const renderRows = () => {
      box.innerHTML = '';
      rows.forEach(([lbl, val, canCopy]) => {
        const kv = document.createElement('div'); kv.className = 'about-kv';
        const k = document.createElement('span'); k.textContent = lbl;
        const v = document.createElement('b'); v.textContent = (/[\\/]/.test(val) && val.length > 44) ? (val.slice(0, 26) + '…' + val.slice(-16)) : val; v.title = canCopy ? tr('点击复制：', 'Click to copy: ') + val : val;
        if (canCopy) { v.style.cursor = 'pointer'; v.onclick = () => copyText(val); }
        kv.append(k, v); box.appendChild(kv);
      });
    };
    renderRows();
    $('btnTrackInfoCopyAll').onclick = () => copyText(rows.map(([l, v]) => l + ': ' + v).join('\n'));
    openOverlay($('trackInfoModal'));
    if (proxied && item.kind === 'online' && item.source && item.rid) {
      const modal = $('trackInfoModal');
      rpc('url', { kind: 'online', source: item.source, rid: item.rid, quality: state.effectiveQuality || state.quality }).then((d) => {
        if (infoSeq !== trackInfoSeq || !modal.classList.contains('open') || !d || !d.url || seen.has(d.url)) return;
        seen.add(d.url);
        rows.push([tr('原始地址', 'Origin'), d.url, true]);
        renderRows();
      }).catch(() => {});
    }
  }
  function openTrackContextMenu(e, item, opts = {}) {
    if (!item) return;
    const isRadio = item.kind === 'radio', key = itemKey(item);
    const isFav = isRadio ? isRadioSubscribed(item) : state.favKeys.has(key);
    const favLabel = isRadio ? tr('收藏电台', 'Favorite') : tr('加入收藏', 'Favorite');
    const items = [['play', tr('立即播放', 'Play Now'), false, 'play']];
    if (!opts.inQueue && !isRadio) items.push(['next', tr('下一首播', 'Play Next'), false, 'plus']);
    items.push(['fav', isFav ? tr('取消收藏', 'Unfavorite') : favLabel, false, isFav ? 'heart-fill' : 'heart']);
    if (!isRadio) items.push(['pl', tr('加入歌单', 'Playlist'), false, 'playlist-add']);
    if (canDownloadTracks() && isDownloadableItem(item)) items.push(['dl', tr(item.kind === 'podcast' ? '下载单集' : '下载歌曲', 'Download'), false, 'download']);
    items.push(null, ['info', tr('曲目详情', 'Track Info'), false, 'info']);
    if (opts.onRemovePl) items.push(null, ['rm_pl', tr('移出歌单', 'Remove It'), true, 'trash']);
    else if (opts.onRemoveQueue) items.push(null, ['rm_q', tr('移出队列', 'Remove'), true, 'trash']);
    else if (canDownloadTracks() && item.kind === 'library' && item.file) items.push(null, ['del', tr('从曲库删除', 'Delete from Library'), true, 'trash']);
    const anchor = (e && typeof e.getBoundingClientRect === 'function') ? e : { x: e.clientX ?? e.x, y: e.clientY ?? e.y };
    openRegionPopover(anchor, items, null, (act) => {
      if (act === 'play') opts.onPlay && opts.onPlay();
      else if (act === 'next') enqueueNext(item);
      else if (act === 'fav') toggleFavorite(item);
      else if (act === 'pl') addTrackToPlaylistPrompt(item);
      else if (act === 'dl') enqueueDownloads([item]);
      else if (act === 'info') openTrackInfo(item);
      else if (act === 'rm_pl') opts.onRemovePl();
      else if (act === 'rm_q') opts.onRemoveQueue();
      else if (act === 'del') deleteLocalTrackItem(item);
    }, true);
  }
  async function deleteLocalTrackItem(item) {
    if (!item || item.kind !== 'library' || !item.file) return;
    if (!window.confirm(tr('确定永久删除曲库文件「' + (item.title || item.file) + '」？此操作不可撤销。', 'Permanently delete "' + (item.title || item.file) + '"?'))) return;
    try {
      await rpc('library_delete', { file: item.file });
      const qIdx = queueIndexOf(item);
      if (qIdx >= 0) removeFromQueue(qIdx);
      showToast(tr('已删除曲目', 'Track deleted'));
      if (localView) refreshLocal();
    } catch (err) { showToast(formatApiError(err, tr('删除', 'Delete')), true); }
  }

  const SVG_CHEV = ico('chev-d', 12, 'ico-sm menu-chev');
  // 播放条 4→10 自适应：常驻 ♡ ▶ ⏭ 队列，歌名保底 ~165px，其余 6 项按优先级与固有宽度顺次装入。
  const dockRow = document.querySelector('.float-player .player-row');
  const dockCtrls = [[$('btnLyric')], [$('btnPrev')], [$('btnLoop')], [$('btnSpeed'), 48], [$('btnSleep')], [document.querySelector('.dock .vol-box'), 106]];
  let lastDockW = 0;
  function layoutDock() {
    const w = dockRow?.clientWidth || 0;
    if (!w || w === lastDockW) return;
    lastDockW = w;
    let left = w - 385;
    for (const [el, fw] of dockCtrls) if (el) { const c = fw || 38, ok = left >= c; el.style.display = ok ? '' : 'none'; left = ok ? left - c : -1; }
  }
  if (dockRow) (typeof ResizeObserver === 'function' ? new ResizeObserver(layoutDock).observe(dockRow) : addEventListener('resize', layoutDock));
  layoutDock();

  const segObservedBars = new WeakSet();
  const segResizeObs = typeof ResizeObserver === 'function' ? new ResizeObserver((entries) => {
    entries.forEach((e) => {
      const seg = e.target.querySelector('.source-seg[id]');
      if (seg && seg._segSpec) fitSourceSeg(seg);
    });
  }) : null;
  if (!segResizeObs) window.addEventListener('resize', () => ['sourceBar', 'podcastSourceSeg', 'radioSourceSeg'].forEach((id) => { const s = $(id); if (s && s._segSpec) fitSourceSeg(s); }));
  function paintSourceSeg(seg, collapsed) {
    const { items, drops, cur, onPick } = seg._segSpec;
    seg._collapsed = collapsed;
    seg.innerHTML = '';
    const multi = (collapsed && items.length > 1 ? 1 : items.length) + drops.length > 1;
    if (collapsed && items.length > 1) {
      const activeItem = items.find(([id]) => id === cur);
      const b = Object.assign(document.createElement('button'), { type: 'button', className: 'src-btn' + (multi && activeItem ? ' active' : ''), innerHTML: '<span></span>' + SVG_CHEV });
      b.firstChild.textContent = (activeItem || items[0])[1];
      b.onclick = (e) => {
        e.stopPropagation();
        if (activeItem) openRegionPopover(b, items, cur, (id) => { closeRegionPopover(); onPick(id); });
        else { closeRegionPopover(); onPick(items[0][0]); }
      };
      seg.appendChild(b);
    } else {
      items.forEach(([id, label]) => {
        const b = Object.assign(document.createElement('button'), { type: 'button', className: 'src-btn' + (multi && cur === id ? ' active' : ''), textContent: label });
        b.onclick = () => { closeRegionPopover(); onPick(id); };
        seg.appendChild(b);
      });
    }
    drops.forEach((drop) => {
      const b = Object.assign(document.createElement('button'), { type: 'button', className: 'src-btn' + (multi && drop.active ? ' active' : ''), innerHTML: '<span></span>' + SVG_CHEV });
      b.firstChild.textContent = drop.label;
      b.onclick = (e) => {
        e.stopPropagation();
        if (drop.active) openRegionPopover(b, drop.opts, drop.cur, drop.onPick);
        else { closeRegionPopover(); onPick(drop.id); }
      };
      seg.appendChild(b);
    });
  }
  function fitSourceSeg(seg) {
    const spec = seg && seg._segSpec;
    if (!spec || seg.style.display === 'none') return;
    const bar = seg.closest('.bar');
    const barW = bar ? bar.clientWidth : 0;
    if (barW <= 0) return;
    const maxSegW = barW - 180;
    const compact = window.innerWidth < 720;
    if (seg._expandedW == null || seg._compactMedia !== compact) {
      seg._compactMedia = compact;
      if (seg._collapsed !== false) paintSourceSeg(seg, false);
      seg._expandedW = seg.scrollWidth + 2;
    }
    const needCollapse = spec.items.length > 1 && seg._expandedW > maxSegW;
    if (seg._collapsed !== needCollapse) paintSourceSeg(seg, needCollapse);
  }
  function renderSourceSeg(segId, items, drops, cur, onPick) {
    const seg = $(segId);
    if (!seg) return;
    const dropsArr = Array.isArray(drops) ? drops : (drops ? [drops] : []);
    const hide = !dropsArr.length && items.length <= 1;
    seg.style.display = hide ? 'none' : '';
    if (hide) { seg.innerHTML = ''; seg._segSpec = null; seg._segSig = null; return; }
    const sig = items.map((x) => x[1]).join('\0') + '\x01' + dropsArr.map((d) => d.label).join('\0');
    const sameSig = seg._segSig === sig && seg._expandedW != null;
    seg._segSig = sig;
    seg._segSpec = { items, drops: dropsArr, cur, onPick };
    if (!sameSig) { seg._expandedW = null; seg._collapsed = null; }
    const bar = seg.closest('.bar');
    if (bar && segResizeObs && !segObservedBars.has(bar)) { segObservedBars.add(bar); segResizeObs.observe(bar); }
    if (sameSig && !seg._collapsed && !dropsArr.length && seg.children.length === items.length) {
      const multi = items.length > 1;
      items.forEach(([id], i) => seg.children[i].classList.toggle('active', multi && cur === id));
    } else {
      paintSourceSeg(seg, sameSig ? !!seg._collapsed : false);
    }
    fitSourceSeg(seg);
  }
  function renderSubChips(opts) {
    if (opts.isRemote) {
      if (opts.hideEmpty) { renderChips(opts.wrapId, opts.tabsId, [], opts.syncArrows, true); return; }
      const chips = opts.searching ? [[tr('搜索结果 · ', 'Results · ') + opts.resultCount, true, null]] : [];
      const tabs = opts.boards.length ? opts.boards : (opts.hideEmpty === undefined ? [{ id: '', name: '' }] : []);
      tabs.forEach((b) => {
        const label = b.name || (b.id === '' ? tr('全部', 'All') : '');
        if (label) chips.push([label, !opts.searching && b.id === opts.activeBoard, () => opts.onBoard(b.id)]);
      });
      renderChips(opts.wrapId, opts.tabsId, chips, opts.syncArrows);
      return;
    }
    const counts = new Map();
    opts.items.forEach((it) => { const c = it.category || ''; if (c) counts.set(c, (counts.get(c) || 0) + 1); });
    if (opts.activeCat && !counts.get(opts.activeCat)) opts.onResetCat();
    const show = !(counts.size < 2 || opts.items.length < counts.size * 2);
    if (opts.items.length > 0) try { sessionStorage['mz_cw_' + opts.source] = show ? '1' : '0'; } catch (_) {}
    if (!show) { renderChips(opts.wrapId, opts.tabsId, [], opts.syncArrows, true); return; }
    const chips = [[tr('全部', 'All') + ' (' + opts.items.length + ')', opts.activeCat === '', () => opts.onCat('')]];
    counts.forEach((n, c) => chips.push([c + ' (' + n + ')', opts.activeCat === c, () => opts.onCat(c)]));
    renderChips(opts.wrapId, opts.tabsId, chips, opts.syncArrows);
  }
  const PODCAST_SOURCE_KEY = 'podcast_source';
  const PODCAST_COUNTRY_KEY = 'podcast_country';
  function loadPodcastSource() {
    let v = '';
    try { v = localStorage.getItem(PODCAST_SOURCE_KEY) || ''; } catch (_) {}
    return (v && state.podcastSources.includes(v)) ? v : (state.podcastSources[0] || v || '');
  }
  function savePodcastSource(id) { try { saveLocalValue(PODCAST_SOURCE_KEY, id); } catch (_) {} }
  const podcastRegionOptions = (id) => feedRegions('podcast', id).map((cc) => [cc, regionLabel(cc, 'podcast'), false, 'flag:' + cc]);
  function selectPodcastCountry(cc, srcId) {
    state.podcastCountry = (cc || 'cn').toLowerCase();
    saveRegion(PODCAST_COUNTRY_KEY, state.podcastCountry);
    state.podcastCat = '';
    state.podcastBoard = '';
    state.podcastBoards = [];
    const rid = srcId || feedRegionId('podcast') || (state.podcastSources || []).find((s) => feedIsRemote('podcast', s)) || '';
    if (rid) {
      state.podcastSourceFilter = rid;
      savePodcastSource(rid);
    }
    renderPodcastSources();
    loadPodcastBoard('');
  }
  function renderFeedSourceSeg(segId, enabled, curKey, kind, country, regionOpts, onPick, onApply, fallbackLabel) {
    if (enabled.length && !enabled.includes(state[curKey])) state[curKey] = enabled[0];
    const items = [];
    const drops = [];
    const regionCount = enabled.filter((id) => { const m = feedMeta(kind, id); return !!(m && m.region); }).length;
    enabled.forEach((id) => {
      const m = feedMeta(kind, id);
      if (m && m.region) {
        const rLabel = regionLabel(country, kind);
        const label = regionCount > 1 ? ((fallbackLabel(id) || id.toUpperCase()) + '·' + rLabel) : rLabel;
        drops.push({ id, active: state[curKey] === id, label, cur: country, opts: regionOpts(id), onPick: (cc) => onPick(cc, id) });
      } else {
        items.push([id, fallbackLabel(id) || id.toUpperCase()]);
      }
    });
    renderSourceSeg(segId, items, drops, state[curKey], onApply);
  }
  function renderPodcastSources() {
    renderFeedSourceSeg(
      'podcastSourceSeg', state.podcastSources || [],
      'podcastSourceFilter', 'podcast', state.podcastCountry,
      podcastRegionOptions, selectPodcastCountry, applyPodcastSource,
      (id) => feedLabel('podcast', id)
    );
  }
  function applyPodcastSource(id) {
    beginPodcastSession();
    state.podcastSourceFilter = id;
    state.podcastCat = '';
    state.podcastBoard = '';
    state.podcastBoards = [];
    state.podcastListMode = 'board';
    state.podcastQuery = '';
    savePodcastSource(id);
    renderPodcastSources();
    if (!feedIsRemote('podcast', id)) { renderPodcastBoards(); void ensurePodcastFeedsLoaded(); return; }
    loadPodcastBoard('');
  }
  function basePodcastList() { return !feedIsRemote('podcast', state.podcastSourceFilter) ? state.podcastFeeds : state.podcastList; }
  function filteredPodcastList() {
    let list = basePodcastList();
    if (!feedIsRemote('podcast', state.podcastSourceFilter)) {
      const kw = (state.podcastListMode === 'search' ? state.podcastQuery : '').toLowerCase();
      list = list.filter((f) => (!state.podcastCat || (f.category || '') === state.podcastCat) &&
        (!kw || (f.name || '').toLowerCase().includes(kw) || (f.category || '').toLowerCase().includes(kw)));
    }
    return list;
  }
  const syncPodcastArrows = registerChipStrip('podcast', 'podcastBoardTabs', 'podcastBoardLeft', 'podcastBoardRight');
  function renderPodcastBoards() {
    renderSubChips({
      wrapId: 'podcastBoardWrap', tabsId: 'podcastBoardTabs', syncArrows: syncPodcastArrows,
      source: state.podcastSourceFilter, isRemote: feedIsRemote('podcast', state.podcastSourceFilter), searching: state.podcastListMode === 'search',
      resultCount: filteredPodcastList().length, boards: state.podcastBoards, activeBoard: state.podcastBoard,
      items: basePodcastList(), activeCat: state.podcastCat,
      onBoard: (id) => loadPodcastBoard(id),
      onResetCat: () => { state.podcastCat = ''; },
      onCat: (cat) => { state.podcastCat = cat; renderPodcastBoards(); renderPodcastFeedList(); },
    });
  }
  function highlightPodcast(text, q) {
    const raw = String(text || '');
    const needle = String(q || '');
    if (!needle) return htmlText(raw);
    const re = new RegExp(needle.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'gi');
    let out = '', last = 0, m;
    while ((m = re.exec(raw)) !== null) {
      if (m.index > last) out += htmlText(raw.slice(last, m.index));
      out += '<mark>' + htmlText(m[0]) + '</mark>';
      last = m.index + m[0].length;
      if (!m[0].length) break;
    }
    return out + htmlText(raw.slice(last));
  }
  function securePic(url) {
    return (location.protocol === 'https:' && /^http:\/\//i.test(url || '')) ? 'https://' + url.slice(7) : (url || '');
  }
  const podcastFeedRow = (f, badge) => buildTrackRow({ kind: 'podcast_feed', title: f.name || tr('未命名播客', 'Untitled podcast'), _sub: f.category || tr('播客频道', 'Podcast channel'), url: f.url, pic: f.pic, _feed: f }, 0, [], typeof badge === 'string' ? badge : '');
  let podcastRenderedKey = '';
  function renderPodcastFeedList() {
    podcastRenderedKey = state.podcastSourceFilter + ':feeds';
    const box = $('podcastList');
    clearListLoading(box, true);
    const list = filteredPodcastList();
    box.innerHTML = '';
    if (!list.length) {
      let msg;
      if (!feedIsRemote('podcast', state.podcastSourceFilter)) msg = tr('精选清单为空', 'Featured list is empty');
      else if (state.podcastList.length) msg = tr('该来源下没有频道', 'No channels in this source');
      else if (state.podcastListMode === 'search') msg = tr('没有找到相关频道', 'No matching channels');
      else msg = tr('榜单暂时没有频道', 'No channels in this chart');
      box.innerHTML = '<div class="empty">' + msg + '</div>';
      return;
    }
    list.forEach((f) => box.appendChild(podcastFeedRow(f)));
  }
  function podcastEpisodeProgress(ep) {
    return state.progressMap[itemKey(ep)] || state.progressMap[ep.url];
  }
  function podcastEpisodePlayed(ep) {
    const prog = podcastEpisodeProgress(ep);
    return !!(prog && prog.played);
  }
  function fmtPodcastDate(raw) {
    const d = new Date(raw || '');
    if (isNaN(d.getTime())) return '';
    return IS_ZH ? ((d.getMonth() + 1) + '月' + d.getDate() + '日') : d.toLocaleDateString('en', { month: 'short', day: 'numeric' });
  }
  function podcastEpisodeSub(ep) {
    const prog = podcastEpisodeProgress(ep);
    const tip = podcastEpisodePlayed(ep) ? tr('已听', 'Played') : ((prog && prog.position > 5) ? (tr('续播 ', 'Resume ') + fmtTime(prog.position)) : '');
    return [ep.artist, fmtPodcastDate(ep.pubDate), ep.duration, tip].filter(Boolean).join(' · ');
  }
  function queuePodcastFeed() {
    const cur = currentTrack();
    return podcastFeedOf(cur) || podcastFeedOf(state.queue.find((it) => it && it.kind === 'podcast' && it.feedUrl));
  }
  let podcastRequest = null, podcastBoardRequest = null, podcastSessionSeq = 0;
  function abortPodcastList() {
    if (podcastBoardRequest) {
      podcastBoardRequest.abort();
      podcastBoardRequest = null;
    }
  }
  function beginPodcastSession() {
    abortPodcastList();
    return ++podcastSessionSeq;
  }
  function normalizePodcastFeed(f) {
    return { id: f.id || '', name: f.name || '', category: f.category || '', url: f.url || '', pic: f.pic || '', source: f.source || '', country: f.country || '' };
  }
  function markPodcastLoading(feedUrl, rowEl) {
    document.querySelectorAll('main .row.is-loading').forEach((r) => r.classList.remove('is-loading'));
    if (rowEl) rowEl.classList.add('is-loading');
    else if (feedUrl && typeof CSS !== 'undefined' && CSS.escape) {
      document.querySelectorAll('main .row[data-feed-url="' + CSS.escape(feedUrl) + '"]').forEach((r) => r.classList.add('is-loading'));
    }
  }
  function enterPodcast(feed, openQueue = true, rowEl = null) {
    const cur = currentTrack();
    if (cur && cur.kind === 'podcast' && cur.feedUrl && cur.feedUrl === feed.url && state.queue.length > 1 && state.queue.every((it) => it && it.kind === 'podcast' && it.feedUrl === feed.url)) {
      if (openQueue) openSheet('queue');
      else togglePlay();
      return;
    }
    void loadPodcastEpisodes(feed, openQueue, rowEl);
  }
  async function loadPodcastEpisodes(feed, openQueue = true, rowEl = null) {
    if (podcastRequest) podcastRequest.abort();
    const request = podcastRequest = new AbortController();
    markPodcastLoading(feed.url, rowEl);
    try {
      const data = await rpc('podcast', { url: feed.url, name: feed.name || '' }, request.signal, getApiTimeoutMs());
      if (request !== podcastRequest) return;
      const podSrc = feed && feed.id === 'sub' ? 'my' : (state.podcastSourceFilter || (state.podcastSources && state.podcastSources[0]) || '');
      const podCountry = (podSrc && podSrc === feedRegionId('podcast')) ? (state.podcastCountry || 'cn') : '';
      const eps = (data.episodes || []).map((ep) => {
        const direct = ep.directUrl || ep.audioUrl || '';
        const enc = direct ? b64url(direct) : '';
        return {
          key: ep.key || (enc ? 'podcast:' + enc : ''), title: ep.title, artist: ep.artist, duration: ep.duration, pubDate: ep.pubDate || '',
          pic: securePic(ep.pic || ''), url: ep.url || (enc ? '/net/' + enc : ''), directUrl: direct, kind: 'podcast',
          source: ep.source || podSrc, country: ep.country || podCountry, feedUrl: feed.url || '', feedName: feed.name || ep.artist || '',
        };
      });
      if (!eps.length) {
        state.podcastList = state.podcastList.filter((f) => f.url !== feed.url);
        state.podcastFeeds = state.podcastFeeds.filter((f) => f.url !== feed.url);
        if (podcastRenderedKey) renderPodcastFeedList();
        showToast(tr('该播客暂无内容，已隐藏', 'No episodes — hidden')); return;
      }
      podcastRequest = null;
      markPodcastLoading();
      state.podcastUnheardOnly = false;
      playFromList(eps, pickPodcastResumeIndex(eps));
      if (openQueue) openSheet('queue');
    } catch (err) {
      if (request !== podcastRequest) return;
      showToast(formatApiError(err, tr('节目加载', 'Episodes load')), true);
    } finally {
      if (request === podcastRequest) { podcastRequest = null; markPodcastLoading(); }
    }
  }
  async function loadPodcastBoard(genre) {
    const session = beginPodcastSession();
    const remoteId = feedRegionId('podcast') || (state.podcastSources || []).find((s) => feedIsRemote('podcast', s)) || '';
    if (remoteId && !feedIsRemote('podcast', state.podcastSourceFilter)) {
      state.podcastSourceFilter = remoteId;
      savePodcastSource(remoteId);
      renderPodcastSources();
    }
    const activeSrc = state.podcastSourceFilter;
    if (state.podcastListMode === 'search' && $('podcastDiscoverInput')) $('podcastDiscoverInput').value = '';
    state.podcastQuery = '';
    state.podcastBoard = genre || '';
    state.podcastListMode = 'board';
    renderPodcastBoards();
    state.podcastList = [];
    setListLoading($('podcastList'));
    const request = podcastBoardRequest = new AbortController();
    try {
      const data = await rpc('podcasts_boards', { country: state.podcastCountry || 'cn', genre: state.podcastBoard, limit: 50 }, request.signal, getApiTimeoutMs());
      if (session !== podcastSessionSeq || request !== podcastBoardRequest || state.podcastSourceFilter !== activeSrc) return;
      if (Array.isArray(data.boards) && data.boards.length && (data.boards.length > 1 || state.podcastBoards.length <= 1)) {
        state.podcastBoards = data.boards;
        renderPodcastBoards();
      }
      state.podcastList = (data.list || []).map(normalizePodcastFeed);
      renderPodcastFeedList();
    } catch (err) {
      if (session !== podcastSessionSeq || request !== podcastBoardRequest || state.podcastSourceFilter !== activeSrc) return;
      renderListError($('podcastList'), formatApiError(err, tr('榜单加载', 'Chart load')), true, () => loadPodcastBoard(genre));
    } finally {
      if (request === podcastBoardRequest) podcastBoardRequest = null;
    }
  }
  async function addPodcastFromPaste(q) {
    showToast(tr('正在解析播客地址...', 'Resolving podcast URL...'));
    try {
      const data = await rpc('podcast_resolve', { input: q, limit: 15 }, undefined, getApiTimeoutMs());
      if (data.mode === 'list') {
        const items = (data.list || []).map(normalizePodcastFeed).filter((f) => f.url);
        let n = 0;
        items.forEach((f) => { if (!isPodcastSubscribed(f.url)) { toggleBuiltinPlaylist('podcast', { name: f.name, title: f.name, category: f.category || '', url: f.url, pic: f.pic || '' }, (x) => x.kind !== 'podcast' && x.url === f.url); n++; } });
        $('podcastDiscoverInput').value = ''; state.mineId = 'podcast'; mineTabUserPicked = true; switchTab('mine');
        showToast(n ? tr('已导入 ' + n + ' 项到收藏', 'Imported ' + n + ' items') : tr('清单条目均已在收藏中', 'All items already saved'));
        return;
      }
      if (data.mode === 'single' && data.feed) {
        const feed = normalizePodcastFeed(data.feed);
        if (!isPodcastSubscribed(feed.url) && !togglePodcastSub(feed)) return;
        $('podcastDiscoverInput').value = '';
        enterPodcast(feed);
      }
    } catch (err) { showToast(formatApiError(err, tr('添加', 'Add')), true); }
  }
  async function searchPodcasts(keyword) {
    const q = keyword || '';
    const remoteId = feedRegionId('podcast') || (state.podcastSources || []).find((s) => feedIsRemote('podcast', s)) || '';
    const hasPublic = !!remoteId;
    if (!q) {
      state.podcastQuery = '';
      state.podcastListMode = 'board';
      if (hasPublic) loadPodcastBoard(state.podcastBoard || '');
      else { renderPodcastBoards(); renderPodcastFeedList(); }
      return;
    }
    if (/https?:\/\//i.test(q)) { await addPodcastFromPaste(q); return; }
    podcastHist.push(q);
    state.podcastQuery = q;
    state.podcastListMode = 'search';
    if (!hasPublic) { renderPodcastBoards(); renderPodcastFeedList(); return; }
    const session = beginPodcastSession();
    if (!feedIsRemote('podcast', state.podcastSourceFilter)) {
      state.podcastSourceFilter = remoteId;
      savePodcastSource(remoteId);
      renderPodcastSources();
    }
    const activeSrc = state.podcastSourceFilter;
    state.podcastList = [];
    renderPodcastBoards();
    setListLoading($('podcastList'));
    const request = podcastBoardRequest = new AbortController();
    try {
      const data = await rpc('podcast_resolve', { country: state.podcastCountry || 'cn', input: q, limit: 15 }, request.signal, getApiTimeoutMs());
      if (session !== podcastSessionSeq || request !== podcastBoardRequest || state.podcastSourceFilter !== activeSrc) return;
      const incomplete = extractIncompleteSources(data);
      state.podcastList = (data.list || []).map(normalizePodcastFeed);
      renderPodcastBoards();
      if (!state.podcastList.length) {
        if (incomplete.length) {
          renderListError($('podcastList'), tr('搜索上游暂不可用（' + incomplete.join('、') + '）', 'Search upstream unavailable (' + incomplete.join(', ') + ')'), true, () => searchPodcasts(q));
        } else {
          renderListError($('podcastList'), tr('未找到与「' + q + '」匹配的播客', 'No podcasts matched ' + q));
        }
        return;
      }
      renderPodcastFeedList();
      if (incomplete.length) {
        renderPartialBanner($('podcastList'), tr('部分来源未完成（' + incomplete.join('、') + '），当前结果可正常播放', 'Partial results (incomplete: ' + incomplete.join(', ') + '); playable now'), () => searchPodcasts(q));
      }
    } catch (err) {
      if (session !== podcastSessionSeq || request !== podcastBoardRequest || state.podcastSourceFilter !== activeSrc) return;
      renderListError($('podcastList'), formatApiError(err, tr('搜索', 'Search')), true, () => searchPodcasts(q));
    } finally {
      if (request === podcastBoardRequest) podcastBoardRequest = null;
    }
  }
  const podcastHist = historyStore(PODCAST_HIST_KEY, 'podcastDiscoverInput', (kw) => searchPodcasts(kw));

