  const LOCAL_PAGE_SIZE = 200;
  let localView, libraryCount = 0, libraryScanning = false, dirsRevision, dirsRequest, scanTimer;
  const loadMoreObs = {};
  function bindLoadMore(wrapId, btnId, show, onTrigger, label) {
    if (loadMoreObs[wrapId]) { loadMoreObs[wrapId].disconnect(); delete loadMoreObs[wrapId]; }
    const wrap = $(wrapId), btn = $(btnId);
    if (!wrap || !btn) return;
    wrap.style.display = show ? 'flex' : 'none';
    if (!show) return;
    if (label !== undefined) { btn.disabled = false; btn.textContent = label; }
    if (onTrigger) btn.onclick = onTrigger;
    if ('IntersectionObserver' in window) {
      const obs = new IntersectionObserver((es) => { if (es.some((e) => e.isIntersecting) && !btn.disabled) (onTrigger || (() => btn.click()))(); }, { rootMargin: '480px' });
      obs.observe(btn);
      loadMoreObs[wrapId] = obs;
    }
  }
  const syncLocalScanBar = (on) => syncHeaderBar(!!on && state.activeTab === 'library');
  let localDir = '', localDirs = [], localDirCounts = null;
  function localTracks(data) {
    return (data.tracks || []).map((t) => {
      if (t.kind === 'playlist') return t;
      const f = t.file || '', slash = f.lastIndexOf('/');
      return Object.assign(t, {
        kind: 'library',
        dir: t.dir || (slash > 0 ? f.slice(0, slash) : ''),
        url: t.url || (f ? '/lib/' + f.split('/').map(encodeURIComponent).join('/') : ''),
      });
    });
  }
  const chipStrips = {};
  function registerChipStrip(tabName, boxId, leftId, rightId, step = 240) {
    const box = $(boxId), lBtn = $(leftId), rBtn = $(rightId), wrap = box?.parentElement;
    const sync = () => {
      if (!box || !lBtn || !rBtn) return;
      const maxScroll = box.scrollWidth - box.clientWidth;
      const l = maxScroll > 8 && box.scrollLeft > 6;
      const r = maxScroll > 8 && box.scrollLeft < maxScroll - 6;
      lBtn.classList.toggle('show', l);
      rBtn.classList.toggle('show', r);
      if (wrap) { wrap.classList.toggle('fade-l', l); wrap.classList.toggle('fade-r', r); }
    };
    bindHScroll(box, sync);
    if (lBtn) lBtn.onclick = () => box.scrollBy({ left: -step, behavior: 'smooth' });
    if (rBtn) rBtn.onclick = () => box.scrollBy({ left: step, behavior: 'smooth' });
    if (tabName) chipStrips[tabName] = [boxId, sync];
    return sync;
  }
  const isPodcastDir = (dir) => { const seg = (String(dir || '').trim().split('/').filter(Boolean)[0] || '').toLowerCase(); return seg === '播客' || seg === 'podcasts'; };
  const rescanLibrary = () => { syncLocalScanBar(true); rpc('rescan', {}).then(() => { if (state.activeTab === 'library') void refreshLocal(beginLocalView(true), true); }).catch(() => syncLocalScanBar(false)); };
  function renderChips(wrapId, tabsId, items, syncArrows, hideEmpty) {
    const wrap = $(wrapId), box = $(tabsId);
    if (!wrap || !box) return;
    const isSkel = items === 'skeleton';
    wrap.classList.toggle('is-skel', isSkel);
    if (isSkel) {
      wrap.style.display = '';
      wrap.classList.remove('fade-l', 'fade-r');
      box.scrollLeft = 0;
      const sw = [64, 82, 68, 76, 60];
      const n = Math.max(5, Math.ceil((wrap.clientWidth || window.innerWidth || 800) / 70));
      box.innerHTML = Array.from({ length: n }, (_, i) => '<span class="chip skel" style="width:' + sw[i % 5] + 'px"></span>').join('');
      return;
    }
    if (hideEmpty && !items.length) { wrap.style.display = 'none'; box.innerHTML = ''; return; }
    wrap.style.display = '';
    const prev = box.scrollLeft;
    box.innerHTML = '';
    items.forEach(([label, active, onClick]) => {
      const b = document.createElement('button');
      b.type = 'button'; b.className = 'chip' + (active ? ' active' : ''); b.textContent = label;
      if (onClick) b.onclick = onClick;
      box.appendChild(b);
    });
    box.scrollLeft = prev;
    requestAnimationFrame(() => { ensureChipVisible(box); if (syncArrows) syncArrows(); });
  }
  const syncLocalDirArrows = registerChipStrip('library', 'localDirTabs', 'localDirScrollLeft', 'localDirScrollRight');
  function renderLocalDirBtn() {
    const bar = document.querySelector('#panel-library .bar');
    if (bar) bar.style.display = (libraryCount > 0 || !state.readOnly) ? '' : 'none';
    if (!localDirs.length) { renderChips('localDirTabsWrap', 'localDirTabs', [], syncLocalDirArrows, true); return; }
    const pick = (val) => () => { if (val !== localDir) { localDir = val; renderLocalDirBtn(); refreshLocal(); } };
    const chips = [[tr('全部', 'All') + ' (' + ((localDirCounts && localDirCounts['']) || libraryCount) + ')', localDir === '', pick('')]];
    localDirs.forEach((d) => { const n = d === '.' ? tr('曲库', 'Library') : d; chips.push([(localDirCounts && localDirCounts[d]) ? n + ' (' + localDirCounts[d] + ')' : n, localDir === d, pick(d)]); });
    renderChips('localDirTabsWrap', 'localDirTabs', chips, syncLocalDirArrows);
  }
  function setLocalDirs(dirs, counts) {
    localDirs = dirs;
    localDirCounts = counts;
    if (localDir === '.' && !((counts && counts['.']) || 0)) localDir = '';
    else if (localDir && localDir !== '.' && !dirs.includes(localDir)) localDir = '';
    renderLocalDirBtn();
  }
  async function ensureLocalDirs() {
    if (dirsRequest || (dirsRevision != null && localView && dirsRevision === localView.revision)) return;
    dirsRequest = rpc('library', { limit: 1, dirs: true });
    try {
      const data = await dirsRequest;
      const prev = localDir;
      libraryCount = data.total;
      dirsRevision = data.revision;
      setLocalDirs(data.dirs || [], data.dirCounts);
      if (prev && !localDir) void refreshLocal();
    } catch (_) {} finally { dirsRequest = null; }
  }
  function beginLocalView() {
    clearTimeout(scanTimer);
    bindLoadMore('localLoadMoreWrap', 'btnLocalLoadMore', false);
    return localView = { q: $('localFilter').value, dir: localDir, sort: state.sort, raw: [], list: [], total: 0, shown: 0, ready: false };
  }
  function applyLocalSort() {
    if (!localView || !localView.ready) return;
    localView.sort = state.sort;
    localView.list = sortLocalItems(localView.raw);
    localView.shown = 0;
    renderLocalPage(localView, true);
  }
  function renderLocalPage(view, quiet) {
    const box = $('localList');
    clearListLoading(box, !view.shown && !quiet);
    const frag = document.createDocumentFragment();
    if (!view.shown) box.innerHTML = '';
    const playList = view.list.filter((t) => t.kind !== 'playlist');
    const end = Math.min(view.list.length, view.shown + LOCAL_PAGE_SIZE);
    let playIdx = view.list.slice(0, view.shown).filter((t) => t.kind !== 'playlist').length;
    for (; view.shown < end; view.shown++) {
      const t = view.list[view.shown];
      if (t.kind === 'playlist') { frag.appendChild(buildTrackRow(t, 0, playList, '')); continue; }
      const subParts = t.artist ? [t.artist, t.album] : [t.dir];
      t._sub = subParts.filter(Boolean).join(' · ') || tr('曲库', 'Library');
      frag.appendChild(buildTrackRow(t, playIdx++, playList, ''));
    }
    if (!view.total) {
      const empty = (!view.q && !view.dir) ? tr('曲库为空，可从发现页下载', 'Library is empty — download from Discover') : tr('没有匹配的曲目', 'No matching tracks');
      box.innerHTML = '<div class="empty">' + empty + '</div>';
    } else {
      box.appendChild(frag);
    }
    const label = tr('加载更多（剩余 ', 'Load more (') + (view.total - end) + tr(' 首）', ' left)');
    bindLoadMore('localLoadMoreWrap', 'btnLocalLoadMore', end < view.total, async () => {
      const btn = $('btnLocalLoadMore');
      if (view !== localView || !btn || btn.disabled) return;
      btn.disabled = true;
      btn.textContent = tr('加载中...', 'Loading...');
      if (loadMoreObs.localLoadMoreWrap) { loadMoreObs.localLoadMoreWrap.disconnect(); delete loadMoreObs.localLoadMoreWrap; }
      try {
        if (end === view.list.length) {
          const data = await rpc('library', { q: view.q, dir: view.dir, offset: end, limit: LOCAL_PAGE_SIZE });
          if (view !== localView) return;
          const more = localTracks(data);
          if (data.revision !== view.revision || !more.length) return refreshLocal();
          view.raw = view.raw.concat(more);
          view.list = view.list.concat(sortLocalItems(more));
          view.total = data.total;
        }
        renderLocalPage(view);
      } catch (err) { btn.disabled = false; btn.textContent = label; if (view === localView) showToast(err.message, true); }
    }, label);
  }
  let initialLocalRequest;
  function ensureLocalView() {
    return initialLocalRequest || (initialLocalRequest = refreshLocal().finally(() => { initialLocalRequest = null; }));
  }
  async function refreshLocal(view = beginLocalView(), quiet = false) {
    if (view !== localView) return;
    const all = !view.q && !view.dir;
    if (!view.ready && !quiet) setListLoading($('localList'));
    try {
      const data = await rpc('library', { q: view.q, dir: view.dir, limit: LOCAL_PAGE_SIZE, dirs: all });
      if (view !== localView) return;
      if (data && data.transfer) {
        if ($('localFilter')) $('localFilter').value = '';
        if (!await finishTransferImport(data.transfer.kind, data.transfer)) void refreshLocal();
        return;
      }
      view.raw = localTracks(data);
      view.list = sortLocalItems(view.raw);
      view.total = typeof data.total === 'number' ? data.total : view.list.length;
      view.revision = data.revision;
      view.ready = true;
      if (all) libraryCount = view.total;
      libraryScanning = !!data.scanning;
      syncLocalScanBar(libraryScanning);
      renderLocalDirBtn();
      // 目录清单随首屏一起返回，省掉一次额外往返。
      if (all && Array.isArray(data.dirs)) {
        dirsRevision = view.revision;
        setLocalDirs(data.dirs, data.dirCounts);
      }
      renderLocalPage(view, quiet);
      clearTimeout(scanTimer);
      if (data.scanning) scanTimer = setTimeout(() => refreshLocal(beginLocalView(true), true), 800);
      else if (!all || !Array.isArray(data.dirs)) void ensureLocalDirs();
    } catch (err) {
      if (view !== localView) return;
      syncLocalScanBar(false);
      renderListError($('localList'), formatApiError(err, tr('加载曲库', 'Load library')), true, () => refreshLocal());
    }
  }
