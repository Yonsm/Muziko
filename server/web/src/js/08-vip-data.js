  let manualPlatform = '', selectedVipPlatform = '', vipAuthMode = 'manual', qrLoading = false;
  let qrPollTimer = null, qrPlatform = '', qrSessionId = '', qrGen = 0, qrPolling = false;
  function stopQrPoll() {
    if (qrPollTimer) { clearInterval(qrPollTimer); qrPollTimer = null; }
    qrSessionId = '';
    qrPolling = false;
    qrLoading = false;
  }

  function vipLabel(p) {
    return (sourceMetaMap[p] && sourceMetaMap[p].name) || srcNames[p] || String(p || '').toUpperCase();
  }
  function vipShortLabel(p) {
    return (sourceMetaMap[p] && sourceMetaMap[p].short) || srcNames[p] || vipLabel(p);
  }
  function vipStateText(a) {
    if (!a || !a.loggedIn) return tr('未登录', 'Not signed in');
    const st = a.tokenState || 'untested';
    if (st === 'valid') return '';
    if (st === 'invalid') return tr('已失效', 'Expired');
    if (st === 'untested') return tr('待验证', 'Unverified');
    return '';
  }
  function vipStatusSummary(a) {
    if (!a || !a.loggedIn) return tr('未登录', 'Not signed in');
    const tag = vipStateText(a);
    const parts = [a.nickname, a.vipLabel, tag, a.tokenReason].filter(Boolean);
    if (!parts.length) parts.push(tr('已登录', 'Signed in'));
    return parts.join(' · ');
  }
  function vipStateClass(a) {
    if (!a || !a.loggedIn) return 'none';
    const st = a.tokenState || 'untested';
    return (st === 'valid' || st === 'invalid') ? st : 'untested';
  }

  function vipFallbackList() {
    return (state.onlineSources || [])
      .map((id) => sourceMetaMap[id])
      .filter((m) => m && m.loginMode && m.loginMode !== 'none')
      .map((m) => ({ platform: m.id, loggedIn: false, tokenState: 'none' }));
  }
  function currentVipList() {
    return (state.vips && state.vips.length) ? state.vips : vipFallbackList();
  }

  const renderVipCard = () => document.querySelectorAll('#qualityBar .qual-btn').forEach((b) => b.classList.toggle('active', b.dataset.q === state.quality));

  function renderVipRows() {
    const box = $('accList');
    if (!box) return;
    box.innerHTML = '';
    currentVipList().forEach((a) => {
      const st = vipStateClass(a);
      const row = document.createElement('div');
      row.className = 'acc-row st-' + st;
      const lbl = vipShortLabel(a.platform), stamp = /^[A-Za-z0-9]{3,4}$/.test(lbl);
      const dot = document.createElement('div');
      dot.className = 'vip-dot' + (stamp ? ' stamp' : '');
      dot.textContent = stamp ? lbl.slice(0, 2) + '\n' + lbl.slice(2) : lbl.slice(0, 2);
      const main = document.createElement('div');
      main.className = 'acc-main';
      const sub = document.createElement('div');
      sub.className = 'acc-sub';
      sub.textContent = a.loggedIn
        ? vipStatusSummary(a)
        : tr('未登录 · 由主用户管理', 'Not signed in · Managed by primary user');
      sub.title = sub.textContent;
      main.appendChild(sub);
      row.appendChild(dot);
      row.appendChild(main);
      box.appendChild(row);
    });
  }

  function renderVipPlatformSeg() {
    const seg = $('accPlatformSeg');
    if (!seg) return;
    seg.innerHTML = '';
    currentVipList().forEach((a) => {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'sheet-seg-btn st-' + vipStateClass(a) + (a.platform === selectedVipPlatform ? ' active' : '');
      btn.innerHTML = '<span class="acc-seg-dot" aria-hidden="true"></span><span></span>';
      btn.querySelector('span:last-child').textContent = vipShortLabel(a.platform);
      btn.onclick = () => { if (a.platform !== selectedVipPlatform) selectVipPlatform(a.platform, vipAuthMode); };
      seg.appendChild(btn);
    });
  }

  function renderVipStatusBar(platform) {
    const list = currentVipList();
    const acc = list.find((a) => a.platform === platform) || { platform, loggedIn: false, tokenState: 'none' };
    const st = vipStateClass(acc);
    const bar = $('accStatusBar');
    if (bar) bar.className = 'acc-status-bar st-' + st;
    if ($('accStatusText')) {
      const txt = vipStatusSummary(acc);
      $('accStatusText').textContent = txt;
      $('accStatusText').title = txt;
    }
    if ($('btnAccLogout')) $('btnAccLogout').style.display = acc.loggedIn ? '' : 'none';
    const supportsQr = !!sourceMetaMap[platform]?.supportsQr;
    if ($('accAuthModeSeg')) $('accAuthModeSeg').style.display = supportsQr ? '' : 'none';
    $('btnAccTabQr')?.classList.toggle('active', supportsQr && vipAuthMode === 'qr');
    $('btnAccTabManual')?.classList.toggle('active', !supportsQr || vipAuthMode === 'manual');
  }

  function setVipPane(mode, platform) {
    const show = (id, on) => { if ($(id)) $(id).style.display = on ? '' : 'none'; };
    const isList = mode === 'list', isQr = mode === 'qr', isManual = mode === 'manual';
    const modalBox = $('vipModal')?.querySelector('.modal-box');
    modalBox?.classList.toggle('is-list', isList);
    modalBox?.classList.toggle('is-qr', isQr);
    const showSeg = !isList && currentVipList().length > 1;
    show('accPlatformSegWrap', showSeg);
    show('vipModalTitle', !showSeg);
    show('vipModalHint', isList);
    show('accList', isList);
    show('accFlatBody', !isList);
    if (!isList && platform) renderVipStatusBar(platform);
    show('accQrPanel', isQr);
    show('accManualPanel', isManual);
    show('vipModalBtns', isManual);
    show('btnAccSave', isManual);
    if (!isManual) show('btnAccLogin', false);
  }

  function selectVipPlatform(platform, preferredMode) {
    const list = currentVipList();
    if (!list.length) return;
    const acc = list.find((a) => a.platform === platform) || list[0];
    const pf = acc.platform;
    selectedVipPlatform = pf;
    const supportsQr = !!sourceMetaMap[pf]?.supportsQr;
    const mode = (preferredMode === 'qr' && supportsQr) ? 'qr' : 'manual';
    vipAuthMode = mode;
    renderVipPlatformSeg();
    if (mode === 'qr') void showQrPanel(pf);
    else showManualPanel(pf);
  }

  function showVipList() {
    stopQrPoll();
    if ($('accQrPanel')) delete $('accQrPanel').dataset.pf;
    if (state.readOnly) {
      if (document.activeElement && document.activeElement.blur) document.activeElement.blur();
      setVipPane('list');
      if ($('vipModalTitle')) $('vipModalTitle').textContent = tr('平台账号', 'Accounts');
      if ($('vipModalHint')) $('vipModalHint').textContent = tr('平台账号由主用户统一管理，当前仅可查看登录状态', 'Platform accounts are managed by the primary user; read-only status view');
      renderVipRows();
      return;
    }
    const list = currentVipList();
    if (!list.length) return;
    const target = (list.find((a) => a.loggedIn && a.tokenState === 'invalid')
      || list.find((a) => !a.loggedIn)
      || list[0]).platform;
    selectVipPlatform(target);
  }

  async function showQrPanel(platform) {
    stopQrPoll();
    const myGen = ++qrGen;
    qrLoading = true;
    qrPlatform = platform; manualPlatform = platform; selectedVipPlatform = platform; vipAuthMode = 'qr';
    setVipPane('qr', platform);
    const img = $('accQrImg');
    const st = $('accQrStatus');
    const isRefresh = !!(img && img.getAttribute('src') && $('accQrPanel') && $('accQrPanel').dataset.pf === platform);
    if ($('accQrPanel')) $('accQrPanel').dataset.pf = platform;
    if (img) {
      if (isRefresh) {
        img.style.opacity = '0.25';
      } else {
        img.style.opacity = '0';
        img.removeAttribute('src');
      }
    }
    if (st) { st.classList.remove('is-warn'); st.textContent = tr('正在获取二维码…', 'Loading QR code…'); }
    try {
      const d = await rpc('vip_qr_start', { platform });
      if (myGen !== qrGen || !$('vipModal') || !$('vipModal').classList.contains('open')) return;
      qrLoading = false;
      qrSessionId = d.id || '';
      if (img && d.image) { img.src = d.image; img.style.opacity = '1'; }
      if (isRefresh) showToast(tr('二维码已刷新', 'QR refreshed'));
      if (st) st.textContent = tr('使用 ' + vipLabel(platform) + ' App 扫码确认登录', 'Scan with ' + vipLabel(platform) + ' app to sign in');
      qrPollTimer = setInterval(async () => {
        if (myGen !== qrGen || !qrSessionId || !$('vipModal') || !$('vipModal').classList.contains('open')) { stopQrPoll(); return; }
        if (qrPolling) return;
        qrPolling = true;
        try {
          const r = await rpc('vip_qr_poll', { platform, id: qrSessionId });
          if (myGen !== qrGen || !qrPollTimer) return;
          if (r.status === 'scanned') {
            if (st) st.textContent = tr('已扫码，请在其他设备上确认登录', 'Scanned — confirm on your device');
          } else if (r.status === 'expired' || r.status === 'failed') {
            stopQrPoll();
            if (img && img.getAttribute('src')) img.style.opacity = '0.2';
            if (st) {
              st.classList.toggle('is-warn', r.status === 'failed');
              st.textContent = r.status === 'failed'
                ? (r.message || tr('扫码受限，请切换上方其他登录方式', 'QR login blocked — switch to another tab above'))
                : tr('二维码已过期，点击二维码刷新', 'QR expired — tap QR to refresh');
            }
          } else if (r.status === 'ok') {
            stopQrPoll();
            await finishVipChange(r.vips, tr('已登录：', 'Signed in: ') + vipLabel(platform));
            if ($('vipModal') && $('vipModal').classList.contains('open') && selectedVipPlatform === platform) {
              showManualPanel(platform);
            }
          }
        } catch (_) {} finally {
          qrPolling = false;
        }
      }, 2000);
    } catch (err) {
      if (myGen === qrGen) {
        qrLoading = false;
        if (img && img.getAttribute('src')) img.style.opacity = '0.2';
        if (st) {
          st.classList.add('is-warn');
          st.textContent = err.message || tr('获取二维码失败', 'Failed to load QR code');
        }
      }
    }
  }

  function showManualPanel(platform) {
    stopQrPoll();
    manualPlatform = platform; qrPlatform = platform; selectedVipPlatform = platform; vipAuthMode = 'manual';
    setVipPane('manual', platform);
    const label = vipLabel(platform);
    const url = (sourceMetaMap[platform] && sourceMetaMap[platform].loginUrl) || '';
    const loginBtn = $('btnAccLogin');
    if (loginBtn) {
      if (url) {
        loginBtn.href = url;
        const sp = loginBtn.querySelector('span');
        if (sp) sp.textContent = tr('打开官网', 'Open Site');
        else loginBtn.textContent = tr('打开官网', 'Open Site');
        loginBtn.style.display = '';
      } else {
        loginBtn.removeAttribute('href');
        loginBtn.style.display = 'none';
      }
    }
    const cur = (state.vips || []).find((a) => a.platform === platform);
    if ($('accCookieInput')) $('accCookieInput').value = (cur && cur.cookie) || '';
    if (cur && cur.loggedIn && !cur.cookie && !state.readOnly) void loadVips();
    if ($('accManualHint')) $('accManualHint').textContent = (sourceMetaMap[platform] && sourceMetaMap[platform].manualHint) || '';
    setTimeout(() => { const el = $('accCookieInput'); if (el && !el.value && !(cur && cur.loggedIn && !cur.cookie)) el.focus(); }, 50);
  }

  async function finishVipChange(vips, msg) {
    if (Array.isArray(vips)) applyVipsList(vips, true);
    else await loadVips(true);
    if ($('vipModal')?.classList.contains('open')) {
      if (state.readOnly) renderVipRows();
      else if (selectedVipPlatform) {
        renderVipPlatformSeg();
        renderVipStatusBar(selectedVipPlatform);
        if (vipAuthMode === 'manual') {
          const cur = (state.vips || []).find((a) => a.platform === selectedVipPlatform);
          if ($('accCookieInput')) $('accCookieInput').value = (cur && cur.cookie) || '';
        }
      }
    }
    refreshOnlineAfterVipChange();
    showToast(msg);
  }

  async function saveManualCookie() {
    if (!manualPlatform) return;
    const cookie = ($('accCookieInput') && $('accCookieInput').value) || '';
    if (!cookie) { showToast(tr('请粘贴 Cookie 或 Copy as cURL', 'Please paste Cookie or Copy as cURL'), true); return; }
    if ($('btnAccSave')) $('btnAccSave').disabled = true;
    try {
      const d = await rpc('vip_save', { platform: manualPlatform, cookie });
      await finishVipChange(d.vips, tr('已保存并立即生效：', 'Saved and applied: ') + vipLabel(manualPlatform));
    } catch (err) {
      showToast(err.message, true);
    } finally {
      if ($('btnAccSave')) $('btnAccSave').disabled = false;
    }
  }

  async function logoutVip(platform) {
    const btn = $('btnAccLogout');
    if (btn) btn.disabled = true;
    try {
      const d = await rpc('vip_delete', { platform });
      await finishVipChange(d.vips, tr('已退出：', 'Signed out: ') + vipLabel(platform));
    } catch (err) {
      showToast(err.message, true);
    } finally {
      if (btn) btn.disabled = false;
    }
  }

  let vipsSignature = null;
  function applyVipsList(list, skipOnlineRender) {
    if (Array.isArray(list)) state.vips = list;
    renderVipCard();
    if ($('coreModal')?.classList.contains('open')) renderCoreModal();
    if ($('vipModal')?.classList.contains('open')) {
      if (state.readOnly) {
        renderVipRows();
      } else if (selectedVipPlatform) {
        renderVipPlatformSeg();
        renderVipStatusBar(selectedVipPlatform);
        const el = $('accCookieInput'), cur = state.vips.find((a) => a.platform === selectedVipPlatform);
        if ($('accManualPanel')?.style.display !== 'none' && el && !el.value && cur?.cookie) el.value = cur.cookie;
      }
    }
    const sig = JSON.stringify(state.vips.map((a) => [a.platform, a.loggedIn, a.tokenState || '', a.vipLabel || '']));
    const changed = vipsSignature !== null && vipsSignature !== sig;
    if (changed) {
      state.cloudPlaylists = {};
      state.cloudPlErrors = {};
      if (!skipOnlineRender && hasSource('online') && (state.boardTracks.length || state.search.length)) renderOnlineList();
      renderAllHighlights();
    }
    renderLocalDirBtn();
    if (state.activeTab === 'mine') renderFavOrHist();
    vipsSignature = sig;
  }
  let vipsReq = null;
  function loadVips(skipOnlineRender) {
    return vipsReq || (vipsReq = rpc('vip').then((d) => applyVipsList(d.vips, skipOnlineRender)).catch(() => {}).finally(() => { vipsReq = null; }));
  }

  const KEY_HIST = 'history';
  const KEY_PLAYLISTS = 'playlists';
  const KEY_PROGRESS = 'progress';
  const KEY_QUEUE = 'queue';
  const LOCAL_MAX_HIST = 100;
  const LOCAL_MAX_PL = 50;
  const LOCAL_MAX_PL_ITEMS = 500;
  const LOCAL_MAX_PROG = 200;
  const emptyPersonal = () => ({ history: [], playlists: ensureBuiltinPlaylists([]), progress: {} });
  const personalLimitError = () => new Error(tr('已达本机数据数量上限', 'Local data limit reached'));
  const personalStorageError = () => new Error(tr('无法保存本机数据，原有数据未更改', 'Could not save local data; existing data is unchanged'));

  // 歌单（含内置音乐/播客/电台收藏）/历史/进度各用一个键，和 muziko.json 一一对应。
  let personalCache = null;
  let progressCache = null;
  const validProgress = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
  const readArray = (key) => {
    try { const v = JSON.parse(localStorage.getItem(key) || '[]'); return Array.isArray(v) ? v : []; } catch (_) { return []; }
  };
  function ensureBuiltinPlaylists(list) {
    const out = Array.isArray(list) ? list.filter((p) => p && typeof p.id === 'string') : [];
    const defs = [['fav', '音乐收藏'], ['podcast', '播客收藏'], ['radio', '电台收藏']];
    defs.forEach(([id, name]) => {
      const existing = out.find((p) => p.id === id);
      if (!existing) out.push({ id, name, items: [], updatedAt: 0 });
    });
    return out;
  }
  function builtinPlaylistItems(id) {
    const pl = (loadPersonal().playlists || []).find((p) => p.id === id);
    return pl && Array.isArray(pl.items) ? pl.items : [];
  }
  function toggleBuiltinPlaylist(id, item, matchFn) {
    const data = readPersonal();
    data.playlists = ensureBuiltinPlaylists(data.playlists);
    const pl = data.playlists.find((p) => p.id === id);
    const cur = Array.isArray(pl.items) ? pl.items : [];
    const rest = cur.filter((x) => !matchFn(x));
    const removed = rest.length !== cur.length;
    if (!removed && cur.length >= LOCAL_MAX_PL_ITEMS) throw personalLimitError();
    pl.items = removed ? rest : [item].concat(cur);
    pl.updatedAt = Math.floor(Date.now() / 1000);
    writePersonal(data, 'playlists');
    return !removed;
  }
  function readProgress() {
    if (progressCache) return progressCache;
    let data = null;
    try { data = JSON.parse(localStorage.getItem(KEY_PROGRESS) || '{}'); } catch (_) {}
    progressCache = validProgress(data) ? data : {};
    return progressCache;
  }
  function writeProgress(data) {
    try { saveLocalValue(KEY_PROGRESS, JSON.stringify(data)); }
    catch (_) { progressCache = null; throw personalStorageError(); }
    progressCache = data;
  }
  function readPersonal() {
    if (personalCache) return personalCache;
    personalCache = {
      history: readArray(KEY_HIST),
      playlists: ensureBuiltinPlaylists(readArray(KEY_PLAYLISTS)),
      progress: readProgress(),
    };
    return personalCache;
  }
  function writePersonal(data, field) {
    const out = field ? [field] : ['history', 'playlists'];
    try {
      for (const name of out) saveLocalValue({ history: KEY_HIST, playlists: KEY_PLAYLISTS }[name], JSON.stringify(data[name]));
    } catch (_) { personalCache = null; throw personalStorageError(); }
    personalCache = data;
  }
  function loadPersonal() {
    try { return readPersonal(); } catch (_) { return emptyPersonal(); }
  }
  function newLocalPlaylistID() {
    return 'pl_' + Date.now().toString(36) + '_' + Math.random().toString(36).slice(2);
  }
  const hasLocalPlaylistName = (list, name, excludeId) => { const n = String(name || '').trim().toLowerCase(); return !!n && list.some((p) => !isBuiltinPlaylist(p.id) && p.id !== excludeId && String(p.name || '').trim().toLowerCase() === n); };
  function createLocalPlaylist(name, itemOrItems) {
    const n = String(name || '').trim(), data = readPersonal(), list = data.playlists;
    if (!n) throw new Error(tr('歌单名称不能为空', 'Playlist name is required'));
    if (hasLocalPlaylistName(list, n, '')) throw new Error(tr('已存在同名歌单', 'A playlist with that name already exists'));
    if (list.filter((p) => !isBuiltinPlaylist(p.id)).length >= LOCAL_MAX_PL) throw personalLimitError();
    const raw = Array.isArray(itemOrItems) ? itemOrItems : (itemOrItems ? [itemOrItems] : []);
    const items = [], seen = new Set();
    for (const it of raw) { const p = playlistItemPayload(it); if (p.key && !seen.has(p.key)) { seen.add(p.key); items.push(p); if (items.length >= LOCAL_MAX_PL_ITEMS) break; } }
    const pl = { id: newLocalPlaylistID(), name: n, items, updatedAt: Math.floor(Date.now() / 1000) };
    list.unshift(pl);
    writePersonal(data, 'playlists');
    return pl;
  }
  function renameLocalPlaylist(id, name) {
    if (isBuiltinPlaylist(id)) return;
    const n = String(name || '').trim(), data = readPersonal(), pl = data.playlists.find((x) => x.id === id);
    if (!pl) throw playlistMissingError();
    if (hasLocalPlaylistName(data.playlists, n, id)) throw new Error(tr('已存在同名歌单', 'A playlist with that name already exists'));
    pl.name = n;
    pl.updatedAt = Math.floor(Date.now() / 1000);
    writePersonal(data, 'playlists');
  }
  function deleteLocalPlaylist(id) {
    if (isBuiltinPlaylist(id)) return;
    const data = readPersonal(), list = data.playlists;
    if (!list.some((pl) => pl.id === id)) throw playlistMissingError();
    data.playlists = list.filter((pl) => pl.id !== id);
    writePersonal(data, 'playlists');
  }
  const playlistMissingError = () => new Error(tr('歌单已不存在', 'Playlist no longer exists'));
  function addLocalPlaylistItem(id, item) {
    const data = readPersonal(), list = data.playlists;
    const pl = list.find((x) => x.id === id);
    if (!pl) throw playlistMissingError();
    const payload = playlistItemPayload(item);
    const rest = (pl.items || []).filter((x) => itemKey(x) !== payload.key);
    if (rest.length >= LOCAL_MAX_PL_ITEMS) throw personalLimitError();
    pl.items = [payload].concat(rest);
    pl.updatedAt = Math.floor(Date.now() / 1000);
    writePersonal(data, 'playlists');
  }
  function removeLocalPlaylistItem(id, key) {
    const data = readPersonal(), list = data.playlists;
    const pl = list.find((x) => x.id === id);
    if (!pl) throw playlistMissingError();
    pl.items = (pl.items || []).filter((x) => itemKey(x) !== key);
    pl.updatedAt = Math.floor(Date.now() / 1000);
    writePersonal(data, 'playlists');
  }
  function recordLocalHistory(entry) {
    try {
      const data = readPersonal();
      data.history = [entry].concat(data.history.filter((t) => itemKey(t) !== entry.key)).slice(0, LOCAL_MAX_HIST);
      writePersonal(data, 'history');
      return data.history;
    } catch (_) { return state.history; }
  }
  function saveLocalProgress(key, position, duration) {
    try {
      const all = Object.assign(Object.create(null), readProgress());
      const isPod = key.startsWith('podcast:');
      const now = Math.floor(Date.now() / 1000);
      if (duration > 0 && (position / duration >= 0.97 || duration - position <= 3 || (!isPod && duration - position <= 5))) {
        if (isPod) all[key] = { position: 0, duration, played: true, updatedAt: now };
        else delete all[key];
      } else {
        all[key] = { position, duration, updatedAt: now };
      }
      const keys = Object.keys(all);
      if (keys.length > LOCAL_MAX_PROG) {
        keys.sort((a, b) => (all[a].updatedAt || 0) - (all[b].updatedAt || 0));
        keys.slice(0, keys.length - LOCAL_MAX_PROG).forEach((k) => delete all[k]);
      }
      writeProgress(all);
      if (personalCache) personalCache.progress = all;
      state.progressMap = all;
    } catch (_) {} // 自动保存失败不打断播放。
  }

  function backupError() { return new Error(tr('备份格式不正确', 'Invalid backup format')); }
  // muziko.json 就是 localStorage 的快照（不含会员账号，账号统一收口在服务端 muziko.vip）。
  function buildUserFile() {
    const out = Object.create(null);
    for (let i = 0; i < localStorage.length; i++) {
      const key = localStorage.key(i);
      if (isInternalKey(key)) continue;
      const raw = localStorage.getItem(key);
      if (key === 'proxy' || key === 'ignoredUpdateVersion') { out[key] = raw; continue; }
      try { out[key] = JSON.parse(raw); } catch (_) { out[key] = raw; }
    }
    return out;
  }

  function applyUserPayload(payload, allowRepeat = false) {
    if (!allowRepeat) checkDataRevision();
    const before = new Map();
    for (let i = 0; i < localStorage.length; i++) {
      const key = localStorage.key(i);
      before.set(key, localStorage.getItem(key));
    }
    const next = Object.entries(payload).filter(([key]) => !isInternalKey(key)).map(([key, value]) =>
      [key, typeof value === 'string' ? value : JSON.stringify(value)]);
    try {
      // 提交前保留代次；成功后故意不刷新 dataRevision，阻止重载前旧内存状态反写覆盖。
      before.forEach((_, key) => { if (!isInternalKey(key)) localStorage.removeItem(key); });
      next.forEach(([key, value]) => localStorage.setItem(key, value));
      localStorage.setItem(KEY_INITED, Date.now().toString(36) + '-' + Math.random().toString(36).slice(2));
    } catch (err) {
      next.forEach(([key]) => localStorage.removeItem(key));
      before.forEach((value, key) => { if (!isInternalKey(key)) localStorage.setItem(key, value); });
      throw err;
    }
  }

  function normalizeUserFile(root) {
    if (!validProgress(root)) throw backupError();
    return root;
  }

  let tfKind = 'user', tfTab = 'text', tfSessionId = '', tfPollTimer = null, tfPolling = false, tfQrLoading = false, tfGen = 0, tfSeq = 0, tfNeedReload = false, tfImporting = false, tfCopying = false;
  const setTfTextErr = (msg) => { const e = $('tfTextErr'); if (e) { e.textContent = msg || ''; e.style.display = msg ? '' : 'none'; } };
  const syncTfCopyBtn = () => { if ($('btnTfCopy')) $('btnTfCopy').disabled = tfCopying; };
  const syncTfImportBtn = () => { if ($('btnTfImport')) $('btnTfImport').disabled = tfImporting || !($('tfTextInput')?.value || '').trim(); };
  function stopTransferSession() {
    tfGen++;
    tfSeq++;
    tfImporting = false;
    tfCopying = false;
    syncTfCopyBtn();
    syncTfImportBtn();
    if (tfPollTimer) { clearInterval(tfPollTimer); tfPollTimer = null; }
    tfPolling = false;
    tfQrLoading = false;
    tfSessionId = '';
  }
  const tfKindLabel = (k) => k === 'vip' ? tr('平台账号', 'Platform Accounts') : (k === 'sources' ? tr('动态音源', 'Dynamic Sources') : tr('用户数据', 'User Data'));
  function setTransferTab(tab) {
    tfTab = tab === 'qr' ? 'qr' : 'text';
    $('btnTfTabText')?.classList.toggle('active', tfTab === 'text');
    $('btnTfTabQr')?.classList.toggle('active', tfTab === 'qr');
    $('tfTextPanel').style.display = tfTab === 'text' ? 'flex' : 'none';
    $('tfQrPanel').style.display = tfTab === 'qr' ? 'flex' : 'none';
    if (tfTab === 'text') {
      stopTransferSession();
      const hints = {
        user: tr('复制本机用户数据天书，或粘贴其他设备的天书 / JSON 导入（不含平台账号）', 'Copy user data Tianshu, or paste Tianshu / JSON to import (excludes accounts)'),
        vip: tr('复制平台账号天书（含登录凭据，请勿分享给他人），或粘贴天书 / JSON 导入', 'Copy account Tianshu (contains credentials — do not share), or paste to import'),
        sources: tr('复制动态音源天书，或粘贴天书 / JSON / 配置链接导入', 'Copy sources Tianshu, or paste Tianshu / JSON / URL to import'),
      };
      $('tfTextHint').textContent = hints[tfKind] || '';
    } else {
      void startTransferQR(false);
    }
  }
  async function startTransferQR(refresh = false) {
    stopTransferSession();
    const myGen = ++tfGen;
    tfQrLoading = true;
    const img = $('tfQrImg'), st = $('tfQrStatus'), openBtn = $('btnTfOpen');
    const keepPrev = refresh && !!img?.getAttribute('src');
    if (st) st.classList.remove('is-warn');
    if (keepPrev) {
      if (img) img.style.opacity = '0.25';
    } else {
      if (img) { img.style.opacity = '0'; img.removeAttribute('src'); }
      if (openBtn) { openBtn.style.display = 'none'; openBtn.removeAttribute('href'); }
      if (st) st.textContent = tr('正在准备迁移链接…', 'Preparing transfer link…');
    }
    try {
      const d = await rpc('transfer_start', { kind: tfKind });
      if (myGen !== tfGen || !$('transferModal')?.classList.contains('open')) return;
      tfQrLoading = false;
      tfSessionId = d.id || '';
      if (openBtn && d.localUrl) { openBtn.href = d.localUrl; openBtn.style.display = ''; }
      if ($('tfQrStage')) $('tfQrStage').style.display = d.qrPng ? 'flex' : 'none';
      if (img && d.qrPng) { img.src = d.qrPng; img.style.opacity = '1'; }
      if (keepPrev) showToast(tr('二维码已刷新', 'QR refreshed'));
      if (st) {
        st.textContent = !d.hasLan
          ? tr('未检测到局域网，可点击下方打开迁移页', 'No LAN detected — open transfer page below')
          : tfKind === 'user'
            ? tr('扫码迁移服务端数据，本机改动请先推送', 'Scans transfer server data — Push local changes first')
            : tr('扫码迁移「' + tfKindLabel(tfKind) + '」', 'Scan to transfer ' + tfKindLabel(tfKind));
      }
      tfPollTimer = setInterval(async () => {
        if (document.hidden) return;
        if (myGen !== tfGen || !tfSessionId || !$('transferModal')?.classList.contains('open')) { stopTransferSession(); return; }
        if (tfPolling) return;
        tfPolling = true;
        try {
          const r = await rpc('transfer_poll', { id: tfSessionId });
          if (myGen !== tfGen || !tfPollTimer) return;
          if (r.status === 'expired') {
            stopTransferSession();
            if (img && img.getAttribute('src')) img.style.opacity = '0.2';
            if (st) st.textContent = tr('链接已过期，点击二维码刷新', 'Link expired — tap QR to refresh');
          } else if (r.received) {
            if (st) st.textContent = tr('已接收数据，可继续传输或关闭窗口', 'Data received — continue transferring or close');
            const rk = r.kind || tfKind;
            if (rk === 'user' && r.json) {
              try {
                applyUserPayload(normalizeUserFile(JSON.parse(r.json)), tfNeedReload);
                tfNeedReload = true;
                showToast(tr('已收到其他设备导入的用户数据', 'User data imported from another device'));
              } catch (err) {
                showToast(formatApiError(err, tr('导入', 'Import')), true);
              }
            } else {
              await finishTransferImport(rk, r);
            }
          }
        } catch (_) {} finally { tfPolling = false; }
      }, 1500);
    } catch (err) {
      if (myGen === tfGen) {
        tfQrLoading = false;
        if (img && img.getAttribute('src')) img.style.opacity = '0.2';
        if (st) {
          st.classList.add('is-warn');
          st.textContent = err.message || tr('启动迁移失败', 'Failed to start transfer');
        }
      }
    }
  }
  async function finishTransferImport(kind, res) {
    if (kind === 'user') {
      const payload = normalizeUserFile(JSON.parse(res.json));
      if (!window.confirm(tr('将用导入内容覆盖本浏览器的全部收藏、歌单、历史与设置，继续？', 'Overwrite local favorites, playlists, history and settings?'))) return false;
      applyUserPayload(payload, tfNeedReload);
      closeOverlay($('transferModal'));
      showToast(tr('已导入用户数据', 'User data imported'));
      setTimeout(() => location.reload(), 400);
      return true;
    }
    if (kind === 'vip') {
      await finishVipChange(res.vips, tr('已导入平台账号', 'Platform accounts imported'));
    } else if (kind === 'sources') {
      closeOverlay($('srcModal'));
      if (res.health) return !!applySourcesReload(res.health);
      showToast(tr('音源配置已更新', 'Sources updated'));
    }
    return false;
  }
  function openTransferModal(kind, defaultTab = 'qr') {
    tfKind = kind;
    tfSeq++; tfImporting = false; tfCopying = false;
    $('tfTextInput').value = '';
    setTfTextErr(''); syncTfCopyBtn(); syncTfImportBtn();
    if ($('tfQrImg')) { $('tfQrImg').style.opacity = '0'; $('tfQrImg').removeAttribute('src'); }
    $('tfModalTitle').textContent = tfKindLabel(kind);
    const isUser = kind === 'user';
    if ($('tfServerBtns')) $('tfServerBtns').style.display = isUser ? '' : 'none';
    if ($('btnTfOpen')) $('btnTfOpen').classList.toggle('modal-btn-lead', isUser);
    const qrBtns = $('tfQrPanel')?.querySelector('.modal-btns');
    if (qrBtns) qrBtns.style.justifyContent = isUser ? '' : 'center';
    openOverlay($('transferModal'));
    setTransferTab(defaultTab);
  }
  $('tfTextInput').oninput = () => { setTfTextErr(''); syncTfImportBtn(); };
  $('btnTfTabText').onclick = () => { if (tfTab !== 'text') setTransferTab('text'); };
  $('btnTfTabQr').onclick = () => { if (tfTab !== 'qr') setTransferTab('qr'); };
  if ($('tfQrBox')) $('tfQrBox').onclick = () => { if (tfTab === 'qr' && !tfQrLoading) void startTransferQR(true); };
  $('btnTfCopy').onclick = async () => {
    if (tfCopying) return;
    const seq = tfSeq;
    tfCopying = true; syncTfCopyBtn();
    try {
      const args = { kind: tfKind };
      if (tfKind === 'user') args.raw = JSON.stringify(buildUserFile());
      const d = await rpc('transfer_export', args);
      if (seq !== tfSeq || !$('transferModal')?.classList.contains('open')) return;
      if (d.empty || !d.tianshu) { showToast(tr('当前暂无可导出内容', 'Nothing to export'), true); return; }
      copyText(d.tianshu);
    } catch (err) { if (seq === tfSeq) showToast(formatApiError(err, tr('导出', 'Export')), true); }
    finally { if (seq === tfSeq) { tfCopying = false; syncTfCopyBtn(); } }
  };
  $('btnTfImport').onclick = async () => {
    const text = ($('tfTextInput').value || '').trim();
    if (!text || tfImporting) return;
    const seq = tfSeq;
    tfImporting = true; setTfTextErr(''); syncTfImportBtn();
    try {
      const d = await rpc('transfer_import', { kind: tfKind, text, parseOnly: true });
      if (seq !== tfSeq || !$('transferModal')?.classList.contains('open')) return;
      const rk = d.kind || tfKind;
      await finishTransferImport(rk, d);
      if (seq !== tfSeq) return;
      if (rk !== 'user') closeOverlay($('transferModal'));
    } catch (err) { if (seq === tfSeq) setTfTextErr(formatApiError(err, tr('导入', 'Import'))); }
    finally { if (seq === tfSeq) { tfImporting = false; syncTfImportBtn(); } }
  };

  async function uploadUserDataToServer() {
    if (!window.confirm(tr('将本浏览器的全部数据（收藏、歌单、历史与设置）推送并覆盖服务端，继续？', 'Push and overwrite the server data with all local data?'))) return;
    try {
      await rpc('userdata_put', buildUserFile());
      showToast(tr('已推送到服务端', 'Pushed to server'));
    } catch (err) {
      showToast(formatApiError(err, tr('推送', 'Push')), true);
    }
  }

  async function restoreUserDataFromServer() {
    if (!window.confirm(tr('将从服务端拉取数据并覆盖本浏览器的全部收藏、歌单、历史与设置，继续？', 'Pull server data and replace all local data?'))) return;
    try {
      const d = await rpc('userdata_get');
      if (d.empty) {
        showToast(tr('服务端暂无数据', 'No data on server'), true);
        return;
      }
      applyUserPayload(normalizeUserFile(d.data || {}));
      showToast(tr('已从服务端拉取', 'Pulled from server'));
      setTimeout(() => location.reload(), 400);
    } catch (err) {
      showToast(formatApiError(err, tr('拉取', 'Pull')), true);
    }
  }

  async function maybeAutoImportFromServer() {
    const alreadyLocal = () => [KEY_INITED, KEY_HIST, KEY_PLAYLISTS, KEY_PROGRESS, KEY_QUEUE]
      .some((key) => localStorage.getItem(key) !== null);
    try {
      if (alreadyLocal()) return false;
      const d = await rpc('userdata_get', undefined, undefined, 1500);
      if (alreadyLocal()) return false;
      if (d.empty) {
        saveLocalValue(KEY_INITED, '1');
        return false;
      }
      applyUserPayload(normalizeUserFile(d.data || {}));
      location.reload();
      return true;
    } catch (_) { return false; }
  }

  function clearUserData() {
    if (!window.confirm(tr('将清除本浏览器的全部收藏、歌单、历史与设置，且不再自动从服务端导入，继续？', 'Clear all local favorites, playlists, history and settings without auto-restoring?'))) return;
    try {
      applyUserPayload(state.activeTab ? { tab: state.activeTab } : {});
    } catch (err) {
      showToast(formatApiError(err, tr('清除', 'Clear')), true);
      return;
    }
    showToast(tr('已清除本机数据', 'Local data cleared'));
    setTimeout(() => location.reload(), 400);
  }
  if ($('btnMore')) $('btnMore').onclick = (e) => {
    e.stopPropagation();
    const items = [];
    const sheetOpen = !!($('sheetBackdrop') && $('sheetBackdrop').classList.contains('open'));
    const embedded = sheetOpen;
    const tab = state.activeTab, isCloud = tab === 'mine' && String(state.mineId).startsWith('cloud:');
    let playable = [], dlSrc = [], curDir = localDir || '*', favItems = [], hasAllLib = false, canPushLib = false, canPushFav = false, shufList = [];
    if (embedded) {
      if (queueVisible() && state.queue.length) items.push(...buildQueueMenuItems());
    } else {
      playable = currentTabPlayableList().filter((t) => t && t.kind !== 'playlist' && t.kind !== 'podcast_feed' && t.kind !== 'radio');
      dlSrc = tab === 'online' ? (state.onlineMode === 'search' ? state.search : state.boardTracks)
        : (tab === 'mine' && !['radio', 'localpls'].includes(state.mineId) && !isCloud ? sortList(state.mineId === 'podcast' ? filterMineList(podcastFavEpisodes()) : filterMineList(currentMineList())) : []);
      favItems = builtinPlaylistItems('fav');
      hasAllLib = tab === 'library' && curDir === '*' && Math.max(libraryCount, localView ? localView.total : 0) > 0;
      canPushLib = tab === 'library' && (playable.length || hasAllLib) && !isPodcastDir(curDir);
      canPushFav = tab === 'mine' && state.mineId === 'fav' && favItems.some((t) => t && t.kind !== 'radio' && t.kind !== 'podcast');
      shufList = tab === 'podcast' ? filteredPodcastList() : (tab === 'radio' ? visibleRadioList() : []);
      if (playable.length || hasAllLib) items.push(['play', tr('播放全部', 'Play'), false, 'playlist-play']);
      else if (shufList.length > 1) items.push(['shuf', tr('随机播放', 'Shuffle'), false, 'shuffle']);
      if (canDownloadTracks() && downloadableTracks(dlSrc).length) items.push(['dl', tr('下载全部', 'Download'), false, 'download']);
      if (tab !== 'mine' || isCloud) items.push(['refresh', tr('刷新列表', 'Refresh'), false, 'repeat']);
      if (tab === 'mine' && state.mineId === 'localpls') items.push(['newpl', tr('新建歌单', 'Create'), false, 'playlist-add']);
      if (tab === 'library' || tab === 'mine') items.push(['sort', sortLabel(state.sort), false, 'sort']);
      if (tab === 'mine' && state.mineId === 'hist' && state.history.length) items.push(null, ['clrhist', tr('清空历史', 'Clear'), true, 'trash']);
      const expSrcs = !pushingPlatform && (canPushLib || canPushFav) ? exportablePlaylistSources() : [];
      if (expSrcs.length) { if (items.length) items.push(null); expSrcs.forEach((s) => items.push(['push:' + s, tr('推至' + (srcNames[s] || s.toUpperCase()), '→' + (srcNames[s] || s.toUpperCase())), false, 'ext'])); }
    }
    if (items.length) items.push(null);
    if (!state.readOnly) items.push(['src', tr('动态音源', 'Sources'), false, 'sliders']);
    if ((state.vips.length ? state.vips : vipFallbackList()).length) items.push(['acc', tr('平台账号', 'Accounts'), false, 'user']);
    items.push(['set', tr('偏好设置', 'Settings'), false, 'settings']);
    openRegionPopover(e.currentTarget, items, null, (act) => {
      if (embedded && runQueueMenuAction(act)) return;
      if (act === 'play') {
        if (!playable.length && hasAllLib) void enterOnlinePlaylist({ kind: 'playlist', source: '_libdir', rid: '*', title: tr('曲库', 'Library') }, false);
        else playFromList(tab === 'mine' && state.mineId === 'hist' ? (playable[0].kind === 'podcast' ? [playable[0]] : playable.filter((t) => t.kind !== 'podcast')) : playable, 0);
      }
      else if (act === 'shuf') { const x = shufList[Math.floor(Math.random() * shufList.length)]; if (tab === 'podcast') enterPodcast(x, false); else playFromList([x], 0); }
      else if (act === 'dl') enqueueDownloads(dlSrc, tab === 'online' ? (state.onlineMode === 'board' && activeBoardObj() ? tr('榜单', 'Charts') + '/' + activeBoardObj().name : '') : (state.mineId === 'fav' ? tr('歌单', 'Playlists') + '/' + tr('音乐收藏', 'Favorites') : ''));
      else if (act === 'refresh') refreshCurrentTab();
      else if (act === 'sort') {
        state.sort = SORT_MODES[(SORT_MODES.indexOf(state.sort) + 1) % SORT_MODES.length];
        state.queue._plKey = '';
        try { saveLocalValue('sort', state.sort || undefined); } catch (_) {}
        if (tab === 'library') applyLocalSort();
        else if (tab === 'mine') renderFavOrHist(true);
      }
      else if (act === 'newpl') openPlaylistModal('create');
      else if (act === 'clrhist' && window.confirm(tr('确定清空最近播放记录？此操作不可撤销。', 'Clear play history? This cannot be undone.'))) {
        const data = readPersonal(); data.history = []; writePersonal(data, 'history'); state.history = [];
        renderMineTabs(); renderFavOrHist(); showToast(tr('已清空最近播放', 'Play history cleared'));
      } else if (act.startsWith('push:')) void pushToPlatform(act.slice(5), canPushLib ? { dir: curDir } : { pl: { name: tr('音乐收藏', 'Favorites'), items: favItems } });
      else if (act === 'src') openSrcModal(false);
      else if (act === 'acc') { showVipList(); openOverlay($('vipModal')); loadVips(); }
      else if (act === 'set') openCoreModal();
    });
  };
  function renderProxyToggle() {
    const btn = $('btnProxyToggle');
    if (!btn) return;
    btn.classList.toggle('active', !!state.forceProxy);
    btn.textContent = state.forceProxy ? tr('开启', 'On') : tr('关闭', 'Off');
    btn.title = state.forceProxy
      ? tr('服务端代理已开启，点击关闭恢复直连', 'Server proxy enabled, click for direct playback')
      : tr('点击开启服务端代理（所有音频经服务端转发）', 'Click to enable server proxy');
  }
  function setForceProxy(on) {
    const next = !!on;
    if (state.forceProxy === next) return;
    state.forceProxy = next;
    try {
      if (state.forceProxy) saveLocalValue('proxy', '1');
      else saveLocalValue('proxy');
    } catch (_) {}
    renderProxyToggle();
    showToast(state.forceProxy
      ? tr('已开启服务端代理', 'Server proxy enabled')
      : tr('已关闭服务端代理', 'Server proxy disabled'));
  }
  renderProxyToggle();
  if ($('btnProxyToggle')) $('btnProxyToggle').onclick = () => setForceProxy(!state.forceProxy);
  if ($('btnClearData')) $('btnClearData').onclick = () => clearUserData();
  if ($('btnTransferData')) $('btnTransferData').onclick = () => openTransferModal('user', 'qr');
  if ($('btnOpenVip')) $('btnOpenVip').onclick = () => { showVipList(); openOverlay($('vipModal')); loadVips(); };
  if ($('btnVipTransfer')) $('btnVipTransfer').onclick = () => openTransferModal('vip', 'qr');
  if ($('btnSrcTransfer')) $('btnSrcTransfer').onclick = () => openTransferModal('sources', 'qr');
  if ($('btnUploadData')) $('btnUploadData').onclick = () => uploadUserDataToServer();
  if ($('btnRestoreData')) $('btnRestoreData').onclick = () => restoreUserDataFromServer();

  const dlState = { queue: [], activeKey: '', done: 0, total: 0, checking: false, running: false, seq: 0, ctrl: null };
  const isDownloadableItem = (t) => !!(t && ((t.kind === 'online' && t.source && t.rid) || (t.kind === 'podcast' && (t.directUrl || t.url))));
  function downloadableTracks(list) {
    if (!state.libraryWritable || state.readOnly) return [];
    return (list || []).filter(isDownloadableItem);
  }
  function updateDlProgress(hoverTitle) {
    const total = Math.max(1, dlState.total);
    const idx = Math.min(dlState.done + 1, total);
    if ($('dlText')) $('dlText').textContent = tr('下载中 ' + idx + '/' + total, 'Downloading ' + idx + '/' + total);
    const bar = $('dlBar');
    if (bar) {
      bar.style.setProperty('--dl-pct', Math.max(0.06, Math.min(1, dlState.done / total)).toFixed(3));
      if (hoverTitle !== undefined) bar.title = hoverTitle || '';
    }
  }
  function resetDlBar() {
    dlState.running = false; dlState.activeKey = ''; dlState.done = 0; dlState.total = 0;
    if ($('dlBar')) { $('dlBar').style.display = 'none'; $('dlBar').title = ''; $('dlBar').style.removeProperty('--dl-pct'); }
  }
  async function enqueueDownloads(list, dir = '') {
    if (!state.libraryWritable) return;
    const items = downloadableTracks(list);
    if (!items.length) {
      showToast(tr('没有可下载的在线曲目', 'No downloadable online tracks'));
      return;
    }
    const seen = new Set(dlState.queue.map((t) => (t._dlDir || '') + '|' + itemKey(t)));
    if (dlState.activeKey) seen.add(dlState.activeKey);
    const candidates = [];
    items.forEach((t) => {
      const k = (dir || '') + '|' + itemKey(t);
      if (!itemKey(t) || seen.has(k)) return;
      seen.add(k);
      candidates.push(dir ? Object.assign({}, t, { _dlDir: dir }) : t);
    });
    if (!candidates.length) {
      showToast(tr('已在下载队列中', 'Already queued'));
      return;
    }
    if (dlState.checking) return;
    dlState.checking = true;
    let queued = candidates, skipped = 0;
    const lang = IS_ZH ? 'zh' : 'en';
    try {
      const chk = await rpc('download_check', { items: candidates.map((t) => ({ kind: t.kind || 'online', source: t.source || '', rid: t.rid || '', url: t.directUrl || t.url || '', dir: t._dlDir || '', lang, title: t.title || '', artist: t.artist || t.feedName || '' })) });
      if (chk && Array.isArray(chk.exists) && chk.exists.length === candidates.length) {
        queued = [];
        candidates.forEach((t, i) => { if (chk.exists[i]) skipped++; else queued.push(t); });
      }
    } catch (_) {} finally { dlState.checking = false; }
    if (!queued.length) {
      showToast(skipped === 1 ? tr('该曲目已存在', 'Track already exists') : tr('全部 ' + skipped + ' 首曲目已存在', 'All ' + skipped + ' tracks already exist'));
      return;
    }
    const confirmMsg = skipped > 0
      ? tr('将下载 ' + queued.length + ' 首到曲库（已跳过 ' + skipped + ' 首已存在），继续？', 'Download ' + queued.length + ' tracks (' + skipped + ' already exist)?')
      : tr('将下载 ' + queued.length + ' 首到曲库，继续？', 'Download ' + queued.length + ' tracks to the library?');
    if (queued.length > 1 && !window.confirm(confirmMsg)) return;
    dlState.queue.push(...queued);
    if (dlState.running) {
      dlState.total += queued.length;
      updateDlProgress();
      showToast(tr('已加入下载队列：', 'Queued: ') + queued.length);
      return;
    }
    runDownloadQueue();
  }
  function showDownloadErrors(errors, total) {
    const wrap = document.createElement('div');
    wrap.className = 'modal-backdrop';
    wrap.dataset.ephemeral = '1';
    wrap.setAttribute('role', 'dialog');
    wrap.setAttribute('aria-modal', 'true');
    wrap.setAttribute('aria-label', tr('下载失败', 'Download failed'));
    wrap.innerHTML = '<div class="modal-box"><div class="modal-head"><h3></h3><button class="icon-btn" type="button" data-close title="' + tr('关闭', 'Close') + '">' + ico('close', 18) + '</button></div><div class="modal-body"><p></p><ul class="dl-err-list"></ul></div></div>';
    wrap.querySelector('h3').textContent = tr('下载失败', 'Download failed');
    wrap.querySelector('p').textContent = total > errors.length
      ? tr('共失败 ' + total + ' 首，列出前 ' + errors.length + ' 条：', total + ' failed, first ' + errors.length + ':')
      : tr('共失败 ' + total + ' 首：', total + ' failed:');
    const ul = wrap.querySelector('.dl-err-list');
    errors.forEach((text) => {
      const li = document.createElement('li');
      li.textContent = text;
      ul.appendChild(li);
    });
    document.body.appendChild(wrap);
    openOverlay(wrap);
    wrap.addEventListener('click', (e) => {
      if (e.target === wrap || e.target.closest('[data-close]')) closeOverlay(wrap);
    });
  }

  async function runDownloadQueue() {
    const seq = ++dlState.seq;
    dlState.running = true;
    dlState.done = 0;
    dlState.total = dlState.queue.length;
    let ok = 0, skipped = 0, fail = 0;
    const errors = [];
    document.querySelector('header .load-hint')?.remove();
    if ($('dlBar')) $('dlBar').style.display = 'flex';
    while (dlState.queue.length && dlState.seq === seq) {
      const item = dlState.queue.shift();
      dlState.activeKey = (item._dlDir || '') + '|' + itemKey(item);
      updateDlProgress(item.title || '');
      const ctrl = new AbortController();
      dlState.ctrl = ctrl;
      try {
        const res = await rpc('download', {
          kind: item.kind || 'online', source: item.source || '', rid: item.rid || '', url: item.directUrl || item.url || '', dir: item._dlDir || '', quality: state.quality,
          title: item.title || '', artist: item.artist || item.feedName || '',
        }, ctrl.signal, 0);
        if (res && res.skipped) skipped++; else ok++;
      } catch (err) {
        if (dlState.seq === seq && !(err && err.name === 'AbortError')) {
          fail++;
          if (errors.length < 20) errors.push((item.title || '') + tr('：', ': ') + err.message);
        }
      } finally {
        if (dlState.ctrl === ctrl) dlState.ctrl = null;
      }
      if (dlState.seq === seq) { dlState.done++; updateDlProgress(); }
    }
    if (dlState.seq === seq) {
      resetDlBar();
      const parts = [];
      if (ok) parts.push(tr('成功 ' + ok + ' 首', ok + ' ok'));
      if (skipped) parts.push(tr('已存在 ' + skipped + ' 首', skipped + ' skipped'));
      if (fail) parts.push(tr('失败 ' + fail + ' 首', fail + ' failed'));
      if (parts.length) showToast(parts.length === 1 && skipped === 1 ? tr('该曲目已存在', 'Track already exists') : tr('下载完成：', 'Done: ') + parts.join(tr('，', ', ')), fail > 0);
      if (fail && errors.length) showDownloadErrors(errors, fail);
    }
    if (ok > 0) {
      setTimeout(() => { if (typeof refreshLocal === 'function') refreshLocal(); }, 2000);
    }
  }

