  const qs = new URLSearchParams(location.search);
  let launchTab = (qs.get('tab') || '').toLowerCase();
  if (!/^(online|library|podcast|radio|mine)$/.test(launchTab)) launchTab = '';
  const langRaw = (qs.get('lang') || '').trim();
  const IS_ZH = /^en\b/i.test(langRaw) ? false : (/^zh\b/i.test(langRaw) ? true : /^zh\b/i.test(navigator.language || 'zh'));
  const tr = (zh, en) => (IS_ZH ? zh : en);
  const BRAND_NAME = tr('众乐乐', 'Muziko');
  const KEY_INITED = '_inited';
  const KEY_BOOT = '_boot';
  const KEY_UPDATE_CHECK_AT = '_update_checked_at';
  const isInternalKey = (key) => key === KEY_INITED || key === KEY_BOOT || key === KEY_UPDATE_CHECK_AT;
  const currentDataRevision = () => {
    const marker = localStorage.getItem(KEY_INITED);
    return marker === '1' ? null : marker;
  };
  let dataRevision = currentDataRevision();
  function checkDataRevision() {
    if (currentDataRevision() !== dataRevision) throw new Error(tr('本机数据已更新，请刷新页面', 'Local data changed; reload this page'));
  }
  function saveLocalValue(key, value) {
    checkDataRevision();
    if (value === undefined) localStorage.removeItem(key);
    else localStorage.setItem(key, value);
  }
  // iOS/iPadOS 不允许脚本设置音量，隐藏无效的音量控件。
  const IS_IOS = /iP(hone|ad|od)/.test(navigator.platform || '') || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
  if (IS_IOS) document.documentElement.classList.add('no-volume');
  document.documentElement.lang = IS_ZH ? 'zh-CN' : 'en';
  document.title = BRAND_NAME;
  document.querySelector('meta[name="apple-mobile-web-app-title"]')?.setAttribute('content', BRAND_NAME);

  const themeNames = IS_ZH
    ? { auto: '绯红 · 自动', porcelain: '瓷白', obsidian: '暗夜', 'gold-auto': '曜金 · 自动', paper: '素笺', gold: '曜石', 'mint-auto': '翠微 · 自动', mint: '翠微', forest: '森夜' }
    : { auto: 'Crimson · Auto', porcelain: 'Porcelain', obsidian: 'Midnight', 'gold-auto': 'Gold · Auto', paper: 'Paper', gold: 'Obsidian', 'mint-auto': 'Mint · Auto', mint: 'Mint', forest: 'Forest' };
  const themeMetaColors = { porcelain: '#f6f5f7', obsidian: '#0a0a0c', paper: '#f1ebe0', gold: '#0c0b09', mint: '#f2f6f3', forest: '#090f0c' };
  const themeFavPalettes = {
    porcelain: { bg: '#ffffff', bd: '#e5e5ea', fg: '#fa233b' },
    obsidian:  { bg: '#151519', bd: '#2a2a32', fg: '#fa2d48' },
    paper:     { bg: '#faf6ee', bd: '#e2d7c5', fg: '#9a4a1a' },
    gold:      { bg: '#161411', bd: '#2c261e', fg: '#dfb976' },
    mint:      { bg: '#ffffff', bd: '#cce6d8', fg: '#18b86a' },
    forest:    { bg: '#121b16', bd: '#21362a', fg: '#1db954' },
  };
  const themeFamily = (t) => (t === 'mint' || t === 'forest' || t === 'mint-auto') ? 'green' : ((t === 'paper' || t === 'gold' || t === 'gold-auto') ? 'gold' : 'red');
  const themeMode = (t) => (t === 'paper' || t === 'porcelain' || t === 'mint') ? 'light' : ((t === 'gold' || t === 'obsidian' || t === 'forest') ? 'dark' : 'auto');
  const composeTheme = (f, m) => f === 'green' ? (m === 'light' ? 'mint' : (m === 'dark' ? 'forest' : 'mint-auto')) : (f === 'gold' ? (m === 'light' ? 'paper' : (m === 'dark' ? 'gold' : 'gold-auto')) : (m === 'light' ? 'porcelain' : (m === 'dark' ? 'obsidian' : 'auto')));
  const systemDarkMql = window.matchMedia ? window.matchMedia('(prefers-color-scheme: dark)') : null;
  let activeThemePref = 'auto';
  function isSystemDark() {
    return !!(window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches);
  }
  function resolveTheme(t) {
    if (t === 'auto') return isSystemDark() ? 'obsidian' : 'porcelain';
    if (t === 'gold-auto') return isSystemDark() ? 'gold' : 'paper';
    if (t === 'mint-auto') return isSystemDark() ? 'forest' : 'mint';
    return themeMetaColors[t] ? t : (isSystemDark() ? 'obsidian' : 'porcelain');
  }
  function updateFavicon(t) {
    const p = themeFavPalettes[t] || themeFavPalettes.porcelain;
    const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect x="2" y="2" width="60" height="60" rx="16" fill="${p.bg}" stroke="${p.bd}" stroke-width="1.8"/><g fill="${p.fg}" transform="translate(2.4 0.4)"><path d="M32.4 23.6V9.8c0-.9.8-1.5 1.7-1.2 4.1 1.2 7.3 3.6 7.8 7.5.1.7-.7 1.1-1.2.7-1.8-1.5-3.8-2.3-5.3-2.6v9.4c0 .5-.4 1-1 1h-1c-.6 0-1-.5-1-1z"/><ellipse cx="29.4" cy="23.8" rx="5.1" ry="3.8" transform="rotate(-18 29.4 23.8)"/><path d="M21.4 48.8V34.8c0-.9.6-1.6 1.5-1.8l19.8-3.3c1.1-.2 2 .7 2 1.8v14.7c0 .5-.4 1-1 1h-1.1c-.5 0-1-.5-1-1V34.7l-17 2.8v11.3c0 .5-.4 1-1 1h-1.2c-.5 0-1-.5-1-1z"/><ellipse cx="18.6" cy="49.1" rx="5.1" ry="3.8" transform="rotate(-18 18.6 49.1)"/><ellipse cx="39.8" cy="46.4" rx="5.1" ry="3.8" transform="rotate(-18 39.8 46.4)"/></g></svg>`;
    const link = document.getElementById('faviconLink');
    if (link) link.href = 'data:image/svg+xml,' + encodeURIComponent(svg);
  }
  function applyTheme(t, notify) {
    if (!themeNames[t]) t = 'auto';
    activeThemePref = t;
    const resolved = resolveTheme(t);
    document.documentElement.setAttribute('data-theme', resolved);
    if (notify) { try { saveLocalValue('theme', t); } catch (_) {} }
    const meta = document.getElementById('metaThemeColor');
    if (meta) meta.setAttribute('content', themeMetaColors[resolved]);
    updateFavicon(resolved);
    const fam = themeFamily(t), mode = themeMode(t);
    document.querySelectorAll('.t-dot').forEach((d) => {
      if (d.dataset.fam) d.classList.toggle('active', d.dataset.fam === fam);
      else if (d.dataset.mode) d.classList.toggle('active', d.dataset.mode === mode);
    });
    if (notify) showToast(tr('主题：', 'Theme: ') + ((t === 'auto' || t === 'gold-auto' || t === 'mint-auto') ? (tr('自动 · ', 'Auto · ') + themeNames[resolved]) : themeNames[t]));
  }
  const onSystemThemeChange = () => { if (activeThemePref === 'auto' || activeThemePref === 'gold-auto' || activeThemePref === 'mint-auto') applyTheme(activeThemePref, false); };
  if (systemDarkMql) {
    if (typeof systemDarkMql.addEventListener === 'function') systemDarkMql.addEventListener('change', onSystemThemeChange);
    else if (typeof systemDarkMql.addListener === 'function') systemDarkMql.addListener(onSystemThemeChange);
  }
  document.addEventListener('visibilitychange', () => { if (!document.hidden) onSystemThemeChange(); });
  window.addEventListener('focus', onSystemThemeChange);
  const defaultTheme = localStorage.getItem('theme') || 'auto';

  let pendingSwWorker = null, swReloading = false, swUpdateAllowed = false, isSwitchingTrack = false;
  function noteSwUpdate(worker) {
    if (!worker || pendingSwWorker === worker) return;
    pendingSwWorker = worker;
    const isPlaying = typeof audio !== 'undefined' && audio && !audio.paused && !audio.ended && !!state.mediaItem;
    showToast(isPlaying
      ? tr('发现新版本，暂停播放或下次打开时生效', 'Update ready — applies when paused or next open')
      : tr('发现新版本，下次打开自动生效', 'Update ready — applies on next open'));
    if (typeof syncUpdateIndicators === 'function') syncUpdateIndicators();
  }
  function applyPendingSwUpdate(force) {
    if (!pendingSwWorker || swReloading) return;
    if (!force && (isSwitchingTrack || !audio.paused)) return;
    if (force && typeof audio !== 'undefined' && audio && !audio.paused) {
      try { audio.pause(); } catch (_) {}
    }
    swUpdateAllowed = true;
    try { pendingSwWorker.postMessage({ type: 'SKIP_WAITING' }); } catch (_) {}
  }
  const authToken = (location.pathname === '/index.htm' ? '' : location.pathname).replace(/^\/+|\/+$/g, '').split('/')[0] || '';
  const apiBase = authToken ? '/' + encodeURIComponent(authToken) : '';
  function b64url(s) {
    const bytes = new TextEncoder().encode(String(s || ''));
    let bin = '';
    for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
    return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  }

  if ('serviceWorker' in navigator) {
    navigator.serviceWorker.addEventListener('controllerchange', () => {
      if (swUpdateAllowed && !swReloading && audio.paused) {
        swReloading = true;
        location.reload();
      }
    });
    const swURL = '/sw.js' + (apiBase ? '?base=' + encodeURIComponent(apiBase) : '');
    navigator.serviceWorker.register(swURL).then((reg) => {
      if (reg.waiting && navigator.serviceWorker.controller) noteSwUpdate(reg.waiting);
      reg.addEventListener('updatefound', () => {
        const nw = reg.installing;
        if (!nw) return;
        nw.addEventListener('statechange', () => {
          if (nw.state === 'installed' && navigator.serviceWorker.controller) noteSwUpdate(nw);
        });
      });
      reg.update().catch(() => {});
    }).catch(() => {});
  }



  const srcNames = {};
  const sourceMetaMap = {};

  const speedSteps = [1.0, 1.25, 1.5, 2.0];
  const sleepSteps = [0, 15, 30, 60];

  const ico = (id, sz = 18, cls = '') => '<svg aria-hidden="true" class="ico' + (cls ? ' ' + cls : '') + '" width="' + sz + '" height="' + sz + '"><use href="#i-' + id + '"/></svg>';
  const SVG_MORE = ico('more', 16);
  const SVG_GRIP = ico('grip', 16);
  const PLAY_MODES = [
    { id: 'list', label: tr('循环', 'Repeat'), ico: 'repeat' },
    { id: 'single', label: tr('单曲', 'Single'), ico: 'repeat-1' },
    { id: 'shuffle', label: tr('随机', 'Shuffle'), ico: 'shuffle' },
    { id: 'order', label: tr('顺序', 'Order'), ico: 'order' },
  ];
  const SORT_MODES = ['', 'title', 'title_desc', 'artist', 'artist_desc'];
  const sortLabel = (m) => ({ title: tr('标题升序', 'Title↑'), title_desc: tr('标题降序', 'Title↓'), artist: tr('歌手升序', 'Artist↑'), artist_desc: tr('歌手降序', 'Artist↓') }[m] || tr('默认排序', 'Default'));

  const state = {
    sources: ['library'],
    libraryWritable: false,
    onlineSources: [],
    podcastSources: [],
    radioSources: [],
    activeTab: '',
    onlineMode: 'board',
    onlineSource: null,
    search: [],
    boards: [],
    activeBoard: '',
    boardTracks: [],
    boardQuery: '',
    cloudPlaylists: {},
    cloudPlLoading: {},
    cloudPlErrors: {},
    radios: [],
    radioCat: '',
    radioBoards: [],
    radioBoard: '',
    radioCountry: '',
    radioCountries: [],
    radioListMode: 'board',
    radioList: [],
    radioSourceFilter: '',
    radioQuery: '',
    podcastFeeds: [],
    podcastCat: '',
    podcastListMode: 'board',
    podcastBoard: '',
    podcastBoards: [],
    podcastCountry: 'cn',
    podcastList: [],
    podcastSourceFilter: '',
    podcastQuery: '',
    podcastUnheardOnly: false,
    favKeys: new Set(),
    history: [],
    playlists: [],
    mineId: 'fav',
    progressMap: {},
    consecErrors: 0,
    queue: [],
    current: -1,
    seeking: false,
    playModeIdx: Math.max(0, PLAY_MODES.findIndex((m) => m.id === (localStorage.getItem('play_mode') || 'list'))),
    speedIdx: Math.min(speedSteps.length - 1, Math.max(0, parseInt(localStorage.getItem('speed_idx') || '0', 10) || 0)),
    sleepMinutes: 0,
    sleepTimer: null,
    playSeq: 0,
    mediaItem: null,
    pendingResume: null,
    routePosition: null,
    wantsPlayback: false,
    effectiveQuality: null,
    playProxied: false,
    waitOnlineResume: false,
    boardHasMore: false,
    searchHasMore: false,
    historyRecorded: false,
    lrcLines: [],
    activeLrcIdx: -1,
    offline: false,
    quality: localStorage.getItem('quality') || '320k',
    forceProxy: localStorage.getItem('proxy') === '1',
    autoCheckUpdate: localStorage.getItem('autoCheckUpdate') !== '0' && localStorage.getItem('autoCheckUpdate') !== 'false',
    ignoredUpdateVersion: (localStorage.getItem('ignoredUpdateVersion') || '').trim(),
    sort: SORT_MODES.includes(localStorage.getItem('sort')) ? localStorage.getItem('sort') : '',
    vips: [],
  };

  const $ = (id) => document.getElementById(id);
  const audio = $('audio');
  const savedVol = parseFloat(localStorage.getItem('volume'));
  const initVol = Number.isFinite(savedVol) && savedVol >= 0 && savedVol <= 1 ? savedVol : 0.85;
  let lastNonZeroVol = initVol > 0 ? initVol : 0.85, volSaveTimer = null, pendingVol = null;
  const flushVolumeSave = () => { if (volSaveTimer) { clearTimeout(volSaveTimer); volSaveTimer = null; } if (pendingVol !== null) { try { saveLocalValue('volume', String(pendingVol)); } catch (_) {} pendingVol = null; } };
  function setVolumeUI(v, persist = true) {
    const clamped = Math.min(1, Math.max(0, Number.isFinite(v) ? v : 0.85));
    audio.volume = clamped;
    if (clamped > 0) lastNonZeroVol = clamped;
    const pct = Math.round(clamped * 100) + '%';
    [$('volBar'), $('sheetVolBar')].forEach((bar) => {
      if (bar) { bar.value = String(clamped); bar.style.setProperty('--pct', pct); }
    });
    const muted = clamped === 0;
    const href = muted ? '#i-vol-mute' : '#i-vol';
    [$('btnMute'), $('sheetMute')].forEach((btn) => {
      if (!btn) return;
      btn.classList.toggle('active', muted);
      const use = btn.querySelector('use');
      if (use && use.getAttribute('href') !== href) use.setAttribute('href', href);
      btn.title = muted ? tr('取消静音', 'Unmute') : tr('静音', 'Mute');
    });
    if (persist) { pendingVol = clamped; clearTimeout(volSaveTimer); volSaveTimer = setTimeout(flushVolumeSave, 350); }
  }
  setVolumeUI(initVol, false);

  let toastTimer = null;
  const listLoadTimers = new WeakMap();
  const SKEL_HTML = '<div class="skel-row"><div class="skel-art"></div><div class="skel-lines"><div class="skel-line"></div><div class="skel-line sm"></div></div></div>'.repeat(6);
  const headerBarState = { t: null, shownAt: 0 };
  function syncHeaderBar(on) {
    if (!hdrEl) return;
    clearTimeout(headerBarState.t); headerBarState.t = null;
    if (on) {
      if (headerBarState.shownAt) { hdrEl.classList.add('is-loading'); return; }
      headerBarState.t = setTimeout(() => { headerBarState.t = null; headerBarState.shownAt = Date.now(); hdrEl.classList.add('is-loading'); }, 2000);
    } else if (!headerBarState.shownAt) {
      hdrEl.classList.remove('is-loading');
    } else {
      const wait = Math.max(0, 1000 - (Date.now() - headerBarState.shownAt));
      headerBarState.shownAt = 0;
      if (!wait) hdrEl.classList.remove('is-loading');
      else headerBarState.t = setTimeout(() => { headerBarState.t = null; hdrEl.classList.remove('is-loading'); }, wait);
    }
  }
  function showSlowHint(box) {
    const hdr = document.querySelector('header .header-inner');
    if (!hdr || dlState.running) return;
    hdr.querySelector('.load-hint')?.remove();
    const bar = document.createElement('div');
    bar.className = 'load-hint';
    bar.innerHTML = '<span>' + htmlText(tr('网络较慢', 'Slow')) + '</span>';
    const b = document.createElement('button'); b.type = 'button';
    b.className = 'btn btn-secondary btn-sm'; b.textContent = tr('取消', 'Cancel'); b.onclick = () => cancelListLoading(box);
    bar.appendChild(b); hdr.appendChild(bar);
  }
  function clearListLoading(box, animate) {
    if (!box) return;
    clearTimeout(listLoadTimers.get(box)); listLoadTimers.delete(box);
    const was = !!box.dataset.loading;
    delete box.dataset.loading;
    const active = !!box.closest('.panel.active');
    if (active && !(box.id === 'localList' && libraryScanning)) syncHeaderBar(false);
    box.classList.remove('is-loading-cached');
    box.style.minHeight = '';
    if (active) document.querySelector('header .load-hint')?.remove();
    if (animate && was) { box.classList.remove('fade-in'); requestAnimationFrame(() => box.classList.add('fade-in')); }
  }
  function cancelListLoading(box) {
    if (!box) return;
    if (box.id === 'onlineList') { if (onlineRequest) { onlineRequest.abort(); onlineRequest = null; } }
    else if (box.id === 'podcastList') { if (podcastBoardRequest) { podcastBoardRequest.abort(); podcastBoardRequest = null; } beginPodcastSession(); }
    else if (box.id === 'radioList') { if (radioBoardRequest) { radioBoardRequest.abort(); radioBoardRequest = null; } beginRadioSession(); }
    clearListLoading(box);
    if (!box.querySelector('.row')) renderListError(box, tr('已取消加载', 'Loading cancelled'));
  }
  function setListLoading(box, replace) {
    if (!box) return;
    clearListLoading(box);
    box.dataset.loading = '1';
    if (box.closest('.panel.active')) syncHeaderBar(true);
    const cached = !replace && !!box.querySelector('.row');
    if (cached) box.classList.add('is-loading-cached');
    else { if (box.offsetHeight > 0) box.style.minHeight = Math.min(box.offsetHeight, window.innerHeight) + 'px'; box.innerHTML = SKEL_HTML; }
    if (box.id !== 'onlineList' && box.id !== 'podcastList' && box.id !== 'radioList') return;
    listLoadTimers.set(box, setTimeout(() => {
      if (box.dataset.loading && box.closest('.panel.active')) showSlowHint(box);
    }, 5000));
  }
  function renderListError(box, msg, isErr, onRetry) {
    if (!box) return;
    clearListLoading(box);
    box.innerHTML = '';
    const wrap = document.createElement('div');
    wrap.className = 'empty' + (isErr ? ' is-err' : '');
    if (isErr) wrap.innerHTML = '<div class="err-ico" aria-hidden="true">' + ico('alert', 18) + '</div>';
    const text = document.createElement('div');
    text.textContent = msg;
    wrap.appendChild(text);
    if (typeof onRetry === 'function') {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'btn btn-primary btn-sm';
      btn.style.marginTop = '6px';
      btn.textContent = tr('重试', 'Retry');
      btn.onclick = () => onRetry();
      wrap.appendChild(btn);
    }
    box.appendChild(wrap);
  }

  function syncToastPos() {
    const el = $('toast');
    if (!el || el.style.display === 'none') return;
    const top = topOverlay();
    const box = top && top.querySelector('.modal-box, .sheet');
    if (box) {
      const br = box.getBoundingClientRect();
      if (br.width > 0 && br.height > 0) {
        el.style.top = Math.round(br.top + br.height / 2) + 'px';
        el.style.left = Math.round(br.left + br.width / 2) + 'px';
        el.style.minWidth = '120px';
        el.style.maxWidth = Math.max(160, Math.round(br.width - 32)) + 'px';
        return;
      }
    }
    el.style.top = '';
    el.style.left = '';
    el.style.minWidth = '';
    el.style.maxWidth = '';
  }
  window.addEventListener('resize', syncToastPos, { passive: true });

  function showToast(msg, isErr, persist) {
    if (!msg) return;
    const el = $('toast'), dismissible = persist && !pushingPlatform;
    el.textContent = dismissible ? msg + '  ×' : msg;
    el.className = 'toast' + (isErr ? ' error' : '');
    el.style.display = 'flex';
    el.style.pointerEvents = dismissible ? 'auto' : '';
    el.style.cursor = dismissible ? 'pointer' : '';
    el.onclick = dismissible ? () => { el.style.display = 'none'; document.body.classList.remove('has-toast'); } : null;
    syncToastPos();
    document.body.classList.add('has-toast');
    clearTimeout(toastTimer);
    if (!persist) toastTimer = setTimeout(() => { el.style.display = 'none'; document.body.classList.remove('has-toast'); }, (isErr || String(msg).length >= 20) ? 3500 : 2000);
  }

  function setOffline(on) {
    state.offline = !!on;
    if (on) { syncHeaderBar(false); document.querySelector('header .load-hint')?.remove(); }
  }

  let kbdNav = false;
  const setKbdNav = (on) => { document.documentElement.classList.toggle('kbd-nav', kbdNav = on); };
  window.addEventListener('keydown', (e) => {
    if (e.key === 'Tab') setKbdNav(true);
    else if (e.key.startsWith('Arrow')) {
      const ae = document.activeElement;
      if (!/^(INPUT|TEXTAREA|SELECT)$/.test(ae?.tagName || '') && !ae?.isContentEditable) setKbdNav(true);
    }
  }, true);
  window.addEventListener('pointerdown', () => setKbdNav(false), true);
  const overlayFocus = new WeakMap();
  function topOverlay() {
    const modals = document.querySelectorAll('.modal-backdrop.open');
    return modals[modals.length - 1] || document.querySelector('.sheet-backdrop.open');
  }
  let overlayLocked = false, overlayScrollY = 0, lastOverlayTop, lastEmbeddedSheet = false;
  const sheetCols = () => (window.innerWidth >= 1000 ? 3 : (window.innerWidth >= 720 ? 2 : 1));
  function syncOverlayLock() {
    const top = topOverlay();
    const locked = !!top;
    const sheetOpen = !!$('sheetBackdrop')?.classList.contains('open');
    const embedded = top === $('sheetBackdrop');
    document.body.classList.toggle('sheet-embedded', sheetOpen);
    if (locked !== overlayLocked) {
      overlayLocked = locked;
      if (locked) {
        overlayScrollY = window.scrollY || document.documentElement.scrollTop || 0;
        document.body.style.top = -overlayScrollY + 'px';
        document.documentElement.classList.add('overlay-open');
        document.body.classList.add('overlay-open');
      } else {
        document.documentElement.classList.remove('overlay-open');
        document.body.classList.remove('overlay-open');
        document.body.style.top = '';
        window.scrollTo(0, overlayScrollY);
      }
    }
    if (top !== lastOverlayTop || embedded !== lastEmbeddedSheet) {
      lastOverlayTop = top;
      lastEmbeddedSheet = embedded;
      document.querySelectorAll('header, .dock-wrap').forEach((el) => { el.inert = locked && !embedded; });
      const mainEl = document.querySelector('main');
      if (mainEl) mainEl.inert = locked;
      document.querySelectorAll('.modal-backdrop, .sheet-backdrop').forEach((el) => { el.inert = el !== top; });
      document.querySelectorAll('.modal-backdrop.open').forEach((el, i) => { el.classList.toggle('is-nested', i > 0); });
    }
    if (typeof syncSheetDockActive === 'function') syncSheetDockActive();
    syncToastPos();
    return top;
  }
  function focusOverlay(box, preferred) {
    const emptyInput = preferred && /^(INPUT|TEXTAREA)$/.test(preferred.tagName) && !preferred.value ? preferred : null;
    const target = emptyInput || (kbdNav ? (preferred || box.querySelector('button:not(:disabled), input, textarea, select, [tabindex="0"]')) : null);
    if (target) target.focus({ preventScroll: true });
  }
  const EDGE_SEL = '.acc-list, .pl-pick-list, .dl-err-list, .about-scroll';
  const edgePending = new Set();
  let edgeRaf = 0;
  function syncScrollEdges(el) {
    if (!el) return;
    const max = el.scrollHeight - el.clientHeight;
    el.classList.toggle('edge-t', max > 2 && el.scrollTop > 2);
    el.classList.toggle('edge-b', max > 2 && el.scrollTop < max - 2);
  }
  function queueScrollEdge(el) {
    if (!el) return;
    edgePending.add(el);
    if (!edgeRaf) edgeRaf = requestAnimationFrame(() => { edgeRaf = 0; edgePending.forEach(syncScrollEdges); edgePending.clear(); });
  }
  const edgeRO = typeof ResizeObserver === 'function' ? new ResizeObserver((entries) => { entries.forEach((e) => queueScrollEdge(e.target)); }) : null;
  document.querySelectorAll(EDGE_SEL).forEach((el) => {
    el.addEventListener('scroll', () => syncScrollEdges(el), { passive: true });
    if (edgeRO) edgeRO.observe(el);
    new MutationObserver(() => queueScrollEdge(el)).observe(el, { childList: true, subtree: true });
  });
  function attachOverlayScrollbar(target, host, extraClass) {
    if (!target || !host) return null;
    const isWin = target === window;
    const track = document.createElement('div');
    track.className = 'ov-sb' + (extraClass ? ' ' + extraClass : '');
    track.setAttribute('aria-hidden', 'true');
    const thumb = document.createElement('div');
    thumb.className = 'ov-sb-thumb';
    track.appendChild(thumb);
    host.appendChild(track);
    let raf = 0, hideTimer = 0, dragging = false, pendingReveal = false;
    const getMetrics = () => {
      if (isWin) {
        const de = document.documentElement;
        return {
          scrollHeight: Math.max(de.scrollHeight, document.body ? document.body.scrollHeight : 0),
          clientHeight: window.innerHeight || de.clientHeight || 0,
          scrollTop: window.scrollY || de.scrollTop || 0,
        };
      }
      return { scrollHeight: target.scrollHeight, clientHeight: target.clientHeight, scrollTop: target.scrollTop };
    };
    const setScrollTop = (y) => { if (isWin) window.scrollTo(0, y); else target.scrollTop = y; };
    const sync = () => {
      raf = 0;
      const wantReveal = pendingReveal;
      pendingReveal = false;
      const { scrollHeight, clientHeight, scrollTop } = getMetrics();
      const maxScroll = scrollHeight - clientHeight;
      const scrollable = maxScroll > 2 && clientHeight > 0;
      track.classList.toggle('is-scrollable', scrollable);
      if (!scrollable) {
        clearTimeout(hideTimer);
        track.classList.remove('is-active');
        return;
      }
      const trackH = track.clientHeight;
      if (trackH <= 0) return;
      const thumbH = Math.max(28, Math.min(trackH, Math.round((clientHeight / scrollHeight) * trackH)));
      const maxThumbY = Math.max(0, trackH - thumbH);
      const ratio = maxScroll > 0 ? Math.max(0, Math.min(1, scrollTop / maxScroll)) : 0;
      thumb.style.height = thumbH + 'px';
      thumb.style.transform = 'translate3d(0,' + (ratio * maxThumbY).toFixed(1) + 'px,0)';
      if (wantReveal && !(isWin && document.documentElement.classList.contains('overlay-open'))) {
        track.classList.add('is-active');
        clearTimeout(hideTimer);
        if (!dragging) hideTimer = setTimeout(() => { track.classList.remove('is-active'); }, 900);
      }
    };
    const schedule = () => { if (!raf) raf = requestAnimationFrame(sync); };
    const reveal = () => { pendingReveal = true; schedule(); };
    target.addEventListener('scroll', reveal, { passive: true });
    window.addEventListener('resize', schedule, { passive: true });
    if (typeof ResizeObserver === 'function') {
      const ro = new ResizeObserver(schedule);
      const els = isWin
        ? [document.documentElement, document.body, document.querySelector('main')]
        : [target, target.firstElementChild];
      els.forEach((el) => { if (el) ro.observe(el); });
    }
    track.addEventListener('pointerdown', (e) => {
      if (e.button !== 0) return;
      const { scrollHeight, clientHeight } = getMetrics();
      const maxScroll = scrollHeight - clientHeight;
      const trackH = track.clientHeight;
      if (maxScroll <= 2 || trackH <= 0) return;
      e.preventDefault();
      const thumbH = Math.max(28, Math.min(trackH, Math.round((clientHeight / scrollHeight) * trackH)));
      const maxThumbY = Math.max(1, trackH - thumbH);
      if (e.target !== thumb) {
        const rect = track.getBoundingClientRect();
        const ty = Math.max(0, Math.min(maxThumbY, e.clientY - rect.top - thumbH / 2));
        setScrollTop((ty / maxThumbY) * maxScroll);
      }
      const startY = e.clientY, startTop = getMetrics().scrollTop;
      dragging = true;
      clearTimeout(hideTimer);
      track.classList.add('is-dragging', 'is-active');
      try { track.setPointerCapture(e.pointerId); } catch (_) {}
      const onMove = (ev) => {
        const dy = ev.clientY - startY;
        const m = getMetrics(), ms = Math.max(0, m.scrollHeight - m.clientHeight);
        setScrollTop(Math.max(0, Math.min(ms, startTop + (dy / maxThumbY) * ms)));
      };
      const onEnd = () => {
        dragging = false;
        track.classList.remove('is-dragging');
        track.removeEventListener('pointermove', onMove);
        track.removeEventListener('pointerup', onEnd);
        track.removeEventListener('pointercancel', onEnd);
        clearTimeout(hideTimer);
        hideTimer = setTimeout(() => { track.classList.remove('is-active'); }, 900);
      };
      track.addEventListener('pointermove', onMove);
      track.addEventListener('pointerup', onEnd);
      track.addEventListener('pointercancel', onEnd);
    });
    schedule();
    return { sync: schedule };
  }
  const pageOvSb = attachOverlayScrollbar(window, document.body, 'is-page');
  const queueBoxForSb = document.querySelector('.queue-box');
  const queueOvSb = queueBoxForSb ? attachOverlayScrollbar(queueBoxForSb, queueBoxForSb.parentElement, 'is-queue') : null;
  function openOverlay(box, preferred) {
    if (box.classList.contains('open')) return;
    overlayFocus.set(box, kbdNav ? document.activeElement : null);
    box.classList.add('open');
    box.querySelectorAll('.about-scroll, .acc-list, .pl-pick-list').forEach((el) => { el.scrollTop = 0; });
    box.querySelectorAll(EDGE_SEL).forEach(queueScrollEdge);
    if (syncOverlayLock() === box) focusOverlay(box, preferred);
  }
  function closeOverlay(box) {
    if (!box || !box.classList.contains('open') || box.dataset.locked === '1') return;
    closeRegionPopover();
    if (box === $('sheetBackdrop')) clearQueueDrag();
    if (box === $('vipModal')) stopQrPoll();
    if (box === $('transferModal')) { stopTransferSession(); if (tfNeedReload) { tfNeedReload = false; setTimeout(() => location.reload(), 120); } }
    const wasTop = topOverlay() === box;
    if (box.contains(document.activeElement)) document.activeElement.blur();
    box.classList.remove('open', 'is-nested');
    if (box.dataset.ephemeral) box.remove();
    const top = syncOverlayLock();
    const previous = overlayFocus.get(box);
    overlayFocus.delete(box);
    if (!wasTop) return;
    if (previous && kbdNav && document.contains(previous) && (!top || top.contains(previous))) previous.focus({ preventScroll: true });
    if (top && !top.contains(document.activeElement)) focusOverlay(top);
  }
  const hasVisibleTextInput = (box) => Array.from(box.querySelectorAll('textarea, input:not([type="range"]):not([type="hidden"]):not([type="file"])')).some((el) => el.offsetParent !== null);
  document.querySelectorAll('.modal-backdrop, .sheet-backdrop').forEach((el) => {
    el.addEventListener('click', (e) => {
      if (e.target.closest('[data-close]')) { closeOverlay(el); return; }
      if (e.target === el && !hasVisibleTextInput(el)) closeOverlay(el);
    });
  });

  function applyI18n() {
    if (IS_ZH) return;
    document.querySelectorAll('[data-en]').forEach((el) => { el.textContent = el.dataset.en; });
    document.querySelectorAll('[data-en-title]').forEach((el) => { el.title = el.dataset.enTitle; });
    document.querySelectorAll('[data-en-ph]').forEach((el) => { el.placeholder = el.dataset.enPh; });
    document.querySelectorAll('[data-en-aria]').forEach((el) => { el.setAttribute('aria-label', el.dataset.enAria); });
    document.querySelectorAll('[data-en-alt]').forEach((el) => { el.alt = el.dataset.enAlt; });
    document.querySelectorAll('.chips-arrow.left').forEach((b) => b.setAttribute('aria-label', 'Scroll left'));
    document.querySelectorAll('.chips-arrow.right').forEach((b) => b.setAttribute('aria-label', 'Scroll right'));
  }
  applyI18n();
  applyTheme(defaultTheme, false);
  document.querySelectorAll('.t-dot').forEach((d) => {
    d.onclick = () => {
      const curFam = themeFamily(activeThemePref), curMode = themeMode(activeThemePref);
      if (d.dataset.fam) applyTheme(composeTheme(d.dataset.fam, curMode), true);
      else if (d.dataset.mode) applyTheme(composeTheme(curFam, d.dataset.mode), true);
    };
  });

  function coreResource(raw) {
    if (!raw) return null;
    try {
      const base = new URL(location.origin + '/');
      const target = new URL(raw, base);
      if (!/^https?:$/.test(target.protocol) || target.username || target.password) return null;
      const trusted = target.origin === base.origin;
      if (trusted && apiBase && target.pathname !== apiBase && !target.pathname.startsWith(apiBase + '/')
          && !target.pathname.startsWith('/icon') && target.pathname !== '/apple-touch-icon.png' && target.pathname !== '/sw.js') {
        target.pathname = apiBase + (target.pathname.startsWith('/') ? target.pathname : '/' + target.pathname);
      }
      return { target, trusted };
    } catch (_) { return null; }
  }
  function getApiTimeoutMs() {
    const v = Number(window.__MUZIKO_TIMEOUT_MS__);
    return Number.isFinite(v) && v > 0 ? v : 15000;
  }
  async function apiReq(path, method, bodyObj, signal, timeoutMs) {
    const resource = coreResource(path);
    if (!resource || !resource.trusted) throw new Error('Invalid core URL');
    const headers = {};
    const opts = { method: method || 'GET', headers };
    let timer = null, timedOut = false, localCtrl = null, onOuterAbort = null;
    if (timeoutMs > 0) {
      localCtrl = new AbortController();
      if (signal) {
        if (signal.aborted) localCtrl.abort();
        else {
          onOuterAbort = () => localCtrl.abort();
          signal.addEventListener('abort', onOuterAbort, { once: true });
        }
      }
      timer = setTimeout(() => { timedOut = true; localCtrl.abort(); }, timeoutMs);
      opts.signal = localCtrl.signal;
    } else if (signal) {
      opts.signal = signal;
    }
    if (bodyObj !== undefined) {
      headers['Content-Type'] = 'application/json';
      opts.body = JSON.stringify(bodyObj);
    }
    try {
      const res = await fetch(resource.target.href, opts);
      const data = await res.json().catch(() => ({}));
      if (!res.ok) {
        const err = new Error(data.error || (tr('请求失败: ', 'Request failed: ') + res.status));
        if (typeof data.error === 'string' && data.error.includes('登录态已失效')) void loadVips();
        err.status = res.status;
        err.code = (res.status === 408 || res.status === 504) ? 'TIMEOUT' : (res.status >= 500 ? 'UPSTREAM' : 'HTTP');
        throw err;
      }
      return data;
    } catch (err) {
      if (timedOut) {
        const te = new Error(tr('请求超时', 'Request timed out'));
        te.name = 'TimeoutError';
        te.code = 'TIMEOUT';
        throw te;
      }
      if (err && err.name === 'AbortError') throw err;
      if (err && !err.code) err.code = 'NETWORK';
      throw err;
    } finally {
      if (timer) clearTimeout(timer);
      if (signal && onOuterAbort) signal.removeEventListener('abort', onOuterAbort);
    }
  }
  const rpc = (op, args, signal, timeoutMs = getApiTimeoutMs()) => {
    const body = (args && typeof args === 'object' && !Array.isArray(args) && op !== 'userdata_put' && !('lang' in args))
      ? Object.assign({ lang: IS_ZH ? 'zh' : 'en' }, args)
      : args;
    return apiReq('/rpc/' + encodeURIComponent(op), body === undefined ? 'GET' : 'POST', body, signal, timeoutMs);
  };
  function formatApiError(err, action) {
    if (err && err.code === 'TIMEOUT') return tr('网络请求超时，请稍后重试', 'Request timed out — please try again');
    if (err && err.code === 'NETWORK') return tr('网络连接异常，请稍后重试', 'Network connection failed — please try again');
    if (err && err.message) return err.message;
    return (action || tr('加载', 'Load')) + tr('失败', ' failed');
  }
  function extractIncompleteSources(data) {
    const out = [], seen = new Set();
    const push = (s) => { if (typeof s === 'string' && s && !seen.has(s)) { seen.add(s); out.push(s); } };
    if (data && Array.isArray(data.incomplete)) data.incomplete.forEach(push);
    if (data && data.errors && typeof data.errors === 'object') Object.keys(data.errors).forEach(push);
    return out;
  }
  function renderPartialBanner(box, message, retry) {
    if (!box || !message) return;
    const old = box.querySelector('.partial-notice');
    if (old) old.remove();
    const bar = document.createElement('aside');
    bar.className = 'partial-notice';
    bar.style.cssText = 'grid-column:1/-1;display:flex;align-items:center;justify-content:space-between;gap:10px;padding:8px 12px;margin-bottom:8px;border-radius:10px;background:var(--accent-soft);color:var(--text-2);font-size:12.5px;';
    const span = document.createElement('span');
    span.textContent = message;
    bar.appendChild(span);
    if (retry) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'btn btn-secondary btn-sm';
      btn.textContent = tr('重试', 'Retry');
      btn.onclick = retry;
      bar.appendChild(btn);
    }
    box.prepend(bar);
  }

  function itemKey(it) {
    if (!it) return '';
    if (it.key && it.key !== it.url) return it.key;
    if (it.url && (it.kind === 'library' || it.kind === 'podcast' || it.kind === 'radio')) {
      try {
        let path = new URL(it.url, location.href).pathname;
        if (apiBase && path.startsWith(apiBase + '/')) path = path.slice(apiBase.length);
        const prefix = it.kind === 'library' ? '/lib/' : '/net/';
        if (path.indexOf(prefix) === 0) return it.kind + ':' + decodeURIComponent(path.slice(prefix.length));
      } catch (_) {}
    }
    if (it.source && it.rid) return it.source + ':' + it.rid;
    return it.url || '';
  }

  function fmtTime(sec) {
    if (!Number.isFinite(sec) || sec < 0) return '00:00';
    const m = Math.floor(sec / 60);
    const s = Math.floor(sec % 60);
    return String(m).padStart(2, '0') + ':' + String(s).padStart(2, '0');
  }

  function idleSubtitle() {
    return tr('独乐乐 · 不如众乐乐', 'One World · One Rhythm');
  }

  function currentTrack() {
    return state.current >= 0 && state.current < state.queue.length ? state.queue[state.current] : null;
  }


