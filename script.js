(() => {
  'use strict';

  const en = document.documentElement.lang === 'en';
  const root = document.documentElement;
  const $ = (sel, ctx = document) => ctx.querySelector(sel);
  const $$ = (sel, ctx = document) => [...ctx.querySelectorAll(sel)];
  const THEMES = ['porcelain', 'mint', 'paper', 'obsidian', 'forest'];

  const copyText = async (btn, text) => {
    if (!text) return;
    try {
      await navigator.clipboard.writeText(text);
      const orig = btn.textContent;
      btn.textContent = en ? 'Copied' : '已复制';
      setTimeout(() => { btn.textContent = orig; }, 1600);
    } catch (_) {}
  };

  /* ---------- 1. Global 5-Theme Sync ---------- */
  const headerDots = $$('[data-site-theme]');
  const dialBtns = $$('[data-preview-btn]');
  const deck = $('[data-live-app]');

  const resolveInitialTheme = () => {
    const saved = localStorage.getItem('muziko-site-theme');
    if (THEMES.includes(saved)) return saved;
    return matchMedia('(prefers-color-scheme: dark)').matches ? 'obsidian' : 'porcelain';
  };

  const applyTheme = (t, persist = true) => {
    if (!THEMES.includes(t)) t = 'porcelain';
    root.setAttribute('data-theme', t);
    if (deck) deck.setAttribute('data-preview-theme', t);
    if (persist) {
      try { localStorage.setItem('muziko-site-theme', t); } catch (_) {}
    }
    headerDots.forEach(d => d.setAttribute('aria-pressed', d.dataset.siteTheme === t ? 'true' : 'false'));
    dialBtns.forEach(b => b.setAttribute('aria-pressed', b.dataset.previewBtn === t ? 'true' : 'false'));
  };

  applyTheme(resolveInitialTheme(), false);

  headerDots.forEach(btn => btn.addEventListener('click', () => applyTheme(btn.dataset.siteTheme, true)));
  dialBtns.forEach(btn => btn.addEventListener('click', () => applyTheme(btn.dataset.previewBtn, true)));

  /* ---------- 2. Mobile Nav ---------- */
  const navToggle = $('[data-nav-toggle]');
  const nav = $('[data-nav]');
  if (navToggle && nav) {
    navToggle.addEventListener('click', () => {
      const open = nav.classList.toggle('is-open');
      navToggle.setAttribute('aria-expanded', open ? 'true' : 'false');
    });
    $$('a', nav).forEach(a => a.addEventListener('click', (e) => {
      nav.classList.remove('is-open');
      navToggle.setAttribute('aria-expanded', 'false');
      const href = a.getAttribute('href') || '';
      if (href.startsWith('#') && href.length > 1) {
        const sec = $(href);
        if (sec) {
          e.preventDefault();
          const anchor = sec.querySelector('.section-head, .velvet-copy, .hw-module') || sec;
          const topbarH = $('.topbar')?.offsetHeight || 60;
          const y = Math.max(0, anchor.getBoundingClientRect().top + window.scrollY - topbarH - 28);
          window.scrollTo({ top: y, behavior: 'smooth' });
          history.replaceState(null, '', href);
        }
      }
    }));
  }

  /* ---------- 3. Hero Cinema Stage Switcher with Dynamic Ambient Halo ---------- */
  const stageImg = $('[data-stage-img]');
  const stageHalo = $('[data-stage-halo]');
  if (stageImg) {
    $$('[data-stage-tab]').forEach(tab => {
      tab.addEventListener('click', () => {
        $$('[data-stage-tab]').forEach(t => t.setAttribute('aria-selected', t === tab ? 'true' : 'false'));
        const nextSrc = tab.dataset.src;
        const nextAlt = tab.dataset.alt || '';
        const nextHalo = tab.dataset.halo;
        if (stageHalo && nextHalo) stageHalo.style.setProperty('--stage-halo', nextHalo);
        if (nextSrc && stageImg.getAttribute('src') !== nextSrc) {
          stageImg.style.opacity = '0.22';
          const pre = new Image();
          pre.onload = () => {
            stageImg.src = nextSrc;
            stageImg.alt = nextAlt;
            stageImg.style.opacity = '1';
          };
          pre.src = nextSrc;
        }
      });
    });
  }

  /* ---------- 4. Listening Room Vinyl Deck + Floating Mini-Player Dock ---------- */
  if (deck) {
    const TRACKS = en ? [
      {
        title: 'As You Wish',
        artist: 'Faye Wong · Lossless',
        glyph: '愿',
        tag: 'FLAC 24-BIT',
        c1: '#e81d35', c2: '#fb7185',
        lyrics: [
          'You are the distant road, a lantern in the mist',
          'I walk beneath the quiet glow you left behind',
          'I will cherish the world you loved, and keep your smile alive',
          'Holding onto every melody into tomorrow',
          'Every playlist stays yours, on every screen'
        ]
      },
      {
        title: 'Midnight Lo-fi Cafe',
        artist: 'Cross-Platform Playlist · 24 Tracks',
        glyph: '秋',
        tag: 'SYNC LIST',
        c1: '#059669', c2: '#34d399',
        lyrics: [
          'Rain tapping softly on a late-night windowpane',
          'Lo-fi beats and warm coffee on the desk',
          'Playlists and local tracks stay in sync across devices',
          'Stacked cover art with one-click cross-platform push',
          'Hit play and let the evening run'
        ]
      },
      {
        title: 'SomaFM · Groove Salad',
        artist: 'Live Radio · 247+ Stations',
        glyph: '波',
        tag: 'LIVE RADIO',
        c1: '#2563eb', c2: '#60a5fa',
        lyrics: [
          'Ambient downtempo plates from San Francisco',
          '247+ global radio streams curated by mood',
          'Paste any RSS or live audio stream to subscribe',
          'Instant playback from desktop, phone, or speaker',
          'Always on air, wherever you press play'
        ]
      },
      {
        title: 'Story FM · Smart Resume',
        artist: 'Podcast · Offline Channel',
        glyph: '声',
        tag: 'OFFLINE RSS',
        c1: '#d97706', c2: '#fbbf24',
        lyrics: [
          'Download a single episode or an entire channel',
          'Pick up from the exact second you paused last night',
          'Clean chapter lists with zero algorithmic clutter',
          'Works completely offline on flights and subways',
          'Stories that stay with you, on your own terms'
        ]
      }
    ] : [
      {
        title: '如愿',
        artist: '王菲 · 无损音质',
        glyph: '愿',
        tag: 'FLAC 24-BIT',
        c1: '#e81d35', c2: '#fb7185',
        lyrics: [
          '你是遥遥的路，山野大雾里的灯',
          '我是孩童啊，走在你的眼眸',
          '而我将爱你所爱的人间，愿你所愿的笑颜',
          '你的手我蹒跚在牵，请带我去明天',
          '如果说你曾苦过我的甜，我愿活成你的愿'
        ]
      },
      {
        title: '秋日逃离 · Lo-fi',
        artist: '跨平台歌单 · 24 首',
        glyph: '秋',
        tag: '跨端同步',
        c1: '#059669', c2: '#34d399',
        lyrics: [
          '微雨轻轻敲打着深夜的窗沿',
          '桌面上的热咖啡，配上轻松的节拍',
          '云端歌单与本地曲库，各端随时同步',
          '双层叠卡封面，支持一键跨平台推送',
          '点下播放键，安安静静听完这一晚'
        ]
      },
      {
        title: '爱错',
        artist: '王力宏 · 跨源兜底',
        glyph: '爱',
        tag: '无损兜底',
        c1: '#2563eb', c2: '#60a5fa',
        lyrics: [
          '北风毫不留情，把叶子吹落',
          '脆弱的她选择了逃脱',
          '想听的歌找不到时，自动切到可用音源',
          '多平台聚合搜索，断链自动跨源兜底',
          '歌单不灰，播放不中断'
        ]
      },
      {
        title: '故事FM · 断点续播',
        artist: '播客 · 整频道离线',
        glyph: '声',
        tag: '整频道离线',
        c1: '#d97706', c2: '#fbbf24',
        lyrics: [
          '用你的声音，讲述你的故事',
          '支持单集与整频道离线下载，通勤无网也能听',
          '点开自动续播上次未听完的那一秒',
          '粘贴任意 RSS 链接即刻收藏订阅',
          '安静地听完每一段真实人生'
        ]
      }
    ];

    const rows = $$('.track-row', deck);
    const playBtn = $('[data-live-play]', deck);
    const favBtn = $('[data-live-fav]', deck);
    const songEl = $('[data-dock-title]', deck);
    const artistEl = $('[data-dock-sub]', deck);
    const recordUnit = $('[data-record-unit]', deck);
    const glyphEl = $('[data-sleeve-glyph]', deck);
    const tagEl = $('[data-sleeve-tag]', deck);
    const lyricsBox = $('[data-lyrics]', deck);

    const miniDock = $('[data-mini-dock]');
    const miniTitle = $('[data-mini-title]');
    const miniSub = $('[data-mini-sub]');
    const miniDisc = $('[data-mini-disc]');

    let dockDismissed = false;
    const syncDockVisibility = () => {
      if (!miniDock) return;
      miniDock.classList.toggle('is-hidden', dockDismissed || window.scrollY < 420);
    };
    $('[data-mini-close]')?.addEventListener('click', () => {
      dockDismissed = true;
      syncDockVisibility();
    });
    window.addEventListener('scroll', syncDockVisibility, { passive: true });
    syncDockVisibility();

    const setLyricFocus = (activeLineIdx) => {
      $$('.lyric-line', lyricsBox).forEach((el, i) => {
        el.classList.toggle('is-cur', i === activeLineIdx);
        el.classList.toggle('is-near', Math.abs(i - activeLineIdx) === 1);
      });
    };

    const renderLyrics = (lines) => {
      if (!lyricsBox) return;
      lyricsBox.innerHTML = lines.map((txt, i) =>
        `<button type="button" class="lyric-line${i === 2 ? ' is-cur' : Math.abs(i - 2) === 1 ? ' is-near' : ''}">${txt}</button>`
      ).join('');
      $$('.lyric-line', lyricsBox).forEach((btn, i) => {
        btn.addEventListener('click', () => setLyricFocus(i));
      });
    };

    const selectTrack = (idx) => {
      const tr = TRACKS[idx] || TRACKS[0];
      rows.forEach((r, i) => r.classList.toggle('is-active', i === idx));
      if (songEl) songEl.textContent = tr.title;
      if (artistEl) artistEl.textContent = tr.artist;
      if (glyphEl) glyphEl.textContent = tr.glyph;
      if (tagEl) tagEl.textContent = tr.tag;
      if (recordUnit) {
        recordUnit.style.setProperty('--disc-c1', tr.c1);
        recordUnit.style.setProperty('--disc-c2', tr.c2);
      }
      if (miniTitle) miniTitle.textContent = tr.title;
      if (miniSub) miniSub.textContent = tr.artist;
      if (miniDisc) {
        miniDisc.style.setProperty('--disc-c1', tr.c1);
        miniDisc.style.setProperty('--disc-c2', tr.c2);
      }
      renderLyrics(tr.lyrics);
      deck.classList.remove('is-paused');
      if (playBtn) playBtn.textContent = '❚❚';
    };

    rows.forEach((row, i) => row.addEventListener('click', () => selectTrack(i)));
    playBtn?.addEventListener('click', () => {
      const paused = deck.classList.toggle('is-paused');
      playBtn.textContent = paused ? '▶' : '❚❚';
    });
    favBtn?.addEventListener('click', () => {
      const active = favBtn.getAttribute('aria-pressed') === 'true';
      favBtn.setAttribute('aria-pressed', active ? 'false' : 'true');
      favBtn.textContent = active ? '♡' : '♥';
      favBtn.style.color = active ? '' : 'var(--p-accent)';
    });

    selectTrack(0);
  }

  /* ---------- 5. Curated Gallery & Cinema Lightbox ---------- */
  const filterTabs = $$('[data-filter]');
  const shotCards = $$('[data-platform]');

  const applyFilter = (val) => {
    filterTabs.forEach(t => t.setAttribute('aria-selected', t.dataset.filter === val ? 'true' : 'false'));
    shotCards.forEach(card => {
      if (val === 'featured') card.hidden = card.dataset.featured !== '1';
      else if (val === 'all') card.hidden = false;
      else card.hidden = card.dataset.platform !== val;
    });
  };

  filterTabs.forEach(tab => tab.addEventListener('click', () => applyFilter(tab.dataset.filter)));
  applyFilter('featured');

  const lightbox = $('[data-lightbox]');
  const lbImg = $('[data-lb-img]');
  const lbCap = $('[data-lb-cap]');
  const lbClose = $('[data-lb-close]');
  const lbPrev = $('[data-lb-prev]');
  const lbNext = $('[data-lb-next]');
  let activeIdx = -1;

  const visibleCards = () => shotCards.filter(c => !c.hidden);

  const openLightboxAt = (idx) => {
    const cards = visibleCards();
    if (!cards.length || !lightbox || !lbImg || !lbCap) return;
    activeIdx = (idx + cards.length) % cards.length;
    const card = cards[activeIdx];
    const img = $('img', card);
    const capB = $('figcaption b', card);
    const capS = $('figcaption span', card);
    if (!img) return;
    lbImg.src = img.src;
    lbImg.alt = img.alt;
    lbCap.textContent = [capB?.textContent, capS?.textContent].filter(Boolean).join(' · ');
    lightbox.classList.add('is-open');
    document.body.style.overflow = 'hidden';
  };

  const closeLightbox = () => {
    if (!lightbox) return;
    lightbox.classList.remove('is-open');
    document.body.style.overflow = '';
    activeIdx = -1;
  };

  const openLightboxSingle = (src, alt, cap) => {
    if (!lightbox || !lbImg || !lbCap || !src) return;
    activeIdx = -1;
    lbImg.src = src;
    lbImg.alt = alt || '';
    lbCap.textContent = cap || alt || '';
    lightbox.classList.add('is-open');
    document.body.style.overflow = 'hidden';
  };

  if (lightbox) {
    shotCards.forEach(card => {
      card.addEventListener('click', () => {
        const idx = visibleCards().indexOf(card);
        if (idx >= 0) openLightboxAt(idx);
      });
    });
    lbClose?.addEventListener('click', closeLightbox);
    lbPrev?.addEventListener('click', () => { if (activeIdx >= 0) openLightboxAt(activeIdx - 1); });
    lbNext?.addEventListener('click', () => { if (activeIdx >= 0) openLightboxAt(activeIdx + 1); });
    lightbox.addEventListener('click', e => { if (e.target === lightbox) closeLightbox(); });
    document.addEventListener('keydown', e => {
      if (!lightbox.classList.contains('is-open')) return;
      if (e.key === 'Escape') closeLightbox();
      else if (activeIdx >= 0 && e.key === 'ArrowLeft') openLightboxAt(activeIdx - 1);
      else if (activeIdx >= 0 && e.key === 'ArrowRight') openLightboxAt(activeIdx + 1);
    });
  }

  /* ---------- 5b. 0.9.0 Core Workflow Dual-Device Switcher ---------- */
  const wfTabs = $$('[data-wf-tab]');
  const wfDeskImg = $('[data-wf-desktop-img]');
  const wfPhoneWrap = $('[data-wf-phone]');
  const wfPhoneImg = $('[data-wf-phone-img]');
  const wfCapTitle = $('[data-wf-cap-title]');
  const wfCapSub = $('[data-wf-cap-sub]');

  if (wfTabs.length && wfDeskImg) {
    const swapImg = (imgEl, nextSrc, nextAlt) => {
      if (!imgEl || !nextSrc) return;
      if (imgEl.getAttribute('src') === nextSrc) {
        imgEl.alt = nextAlt || '';
        return;
      }
      imgEl.style.opacity = '0.2';
      const pre = new Image();
      pre.onload = () => {
        imgEl.src = nextSrc;
        imgEl.alt = nextAlt || '';
        imgEl.style.opacity = '1';
      };
      pre.src = nextSrc;
    };

    const selectWf = (tab) => {
      wfTabs.forEach(t => t.setAttribute('aria-selected', t === tab ? 'true' : 'false'));
      swapImg(wfDeskImg, tab.dataset.desktop, tab.dataset.desktopAlt);
      if (wfPhoneWrap && wfPhoneImg) {
        if (tab.dataset.phone) {
          wfPhoneWrap.classList.remove('is-hidden');
          swapImg(wfPhoneImg, tab.dataset.phone, tab.dataset.phoneAlt);
        } else {
          wfPhoneWrap.classList.add('is-hidden');
        }
      }
      if (wfCapTitle) wfCapTitle.textContent = tab.dataset.capTitle || '';
      if (wfCapSub) wfCapSub.textContent = tab.dataset.capSub || '';
    };

    wfTabs.forEach(tab => tab.addEventListener('click', () => selectWf(tab)));
    $('[data-wf-desktop]')?.addEventListener('click', () => {
      openLightboxSingle(wfDeskImg.src, wfDeskImg.alt, [wfCapTitle?.textContent, wfCapSub?.textContent].filter(Boolean).join(' · '));
    });
    wfPhoneWrap?.addEventListener('click', () => {
      if (!wfPhoneWrap.classList.contains('is-hidden') && wfPhoneImg?.src) {
        openLightboxSingle(wfPhoneImg.src, wfPhoneImg.alt, wfPhoneImg.alt);
      }
    });
  }

  /* ---------- 6. Base16384 Live Decoder ---------- */
  const B16384_BASE = 0x4e00;
  const B16384_PAD = 0x3d00;

  function decodeBase16384(text) {
    const chars = Array.from(text.replace(/\s+/g, ''));
    let rem = 0;
    if (chars.length) {
      const last = chars[chars.length - 1].codePointAt(0);
      if (last >= 0x3d01 && last <= 0x3d06) {
        rem = last - B16384_PAD;
        chars.pop();
      }
    }
    if (!chars.length) throw new Error(en ? 'Empty payload' : '天书内容为空');
    const vals = new Uint16Array(chars.length);
    for (let i = 0; i < chars.length; i++) {
      const r = chars[i].codePointAt(0) - B16384_BASE;
      if (r < 0 || r > 0x3fff) throw new Error(en ? 'Invalid Base16384 character' : '包含非 Base16384 字符');
      vals[i] = r;
    }
    const tail = rem ? Math.ceil((rem * 8) / 14) : 0;
    const full = vals.length - tail;
    if (full < 0) throw new Error(en ? 'Truncated payload' : '天书长度不完整');
    const out = new Uint8Array(Math.floor(full / 4) * 7 + rem);
    let o = 0;
    const unpack = (from, count, take) => {
      for (let k = from; k < from + count; k += 4) {
        const v0 = vals[k], v1 = vals[k + 1], v2 = vals[k + 2], v3 = vals[k + 3];
        const blk = [
          v0 >> 6,
          ((v0 & 0x3f) << 2) | (v1 >> 12),
          (v1 >> 4) & 0xff,
          ((v1 & 0x0f) << 4) | (v2 >> 10),
          (v2 >> 2) & 0xff,
          ((v2 & 0x03) << 6) | (v3 >> 8),
          v3 & 0xff,
        ];
        for (let n = 0; n < take; n++) out[o++] = blk[n];
      }
    };
    unpack(0, full, 7);
    if (rem) unpack(full, tail, rem);
    return out;
  }

  async function inflateRaw(bytes) {
    if (typeof DecompressionStream === 'undefined') {
      throw new Error(en ? 'Browser lacks DecompressionStream' : '当前浏览器不支持 DecompressionStream');
    }
    const stream = new Blob([bytes]).stream().pipeThrough(new DecompressionStream('deflate-raw'));
    return new Uint8Array(await new Response(stream).arrayBuffer());
  }

  function highlightJSON(src) {
    const esc = s => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
    return esc(src).replace(
      /("(?:\\u[\da-fA-F]{4}|\\[^u]|[^\\"])*")(\s*:)?|\b(true|false|null)\b|(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)/g,
      (m, str, colon, bool, num) => {
        if (str) return `<span class="${colon ? 'k' : 's'}">${str}</span>${colon || ''}`;
        if (bool) return `<span class="b">${m}</span>`;
        if (num) return `<span class="n">${m}</span>`;
        return m;
      }
    );
  }

  const decoder = $('[data-decoder]');
  if (decoder) {
    const inputEl = $('[data-tanshu-input]', decoder);
    const outputEl = $('[data-tanshu-output]', decoder);
    const sizeEl = $('[data-tanshu-size]', decoder);
    const copyJsonBtn = $('[data-copy-json]', decoder);
    const copyTanshuBtn = $('[data-copy-tanshu]', decoder);
    const sampleBtns = $$('[data-sample]');
    let currentJson = '';
    const samplesData = {
      music: "甤諸襌訔罗著慛貒膟丢匬囍亂恏蠦碫墆禜玵襕習擖汢廦偶崀枱蘃殬谆牂嚷帝箤袕堳潕泏灹西诗妼屉扁莐敩滢胿敋窇漢誮嶬筢矶抌嘼埮枓坂暺旞莒棒煊璴舦楫睮抍刭扆竈檆爜肐簟嵞褔猄焊溑壾賞趾差痞敯巛致嬁攋宨擦巔讉濌嘛塪羦聯椞拹衅祠蟆姱証涾浠舒粮檙豼渐婑橞坠璱笀聋悔証熩璴襔良儫梈椆褢葁螶膣忨泍搱杅挆帗盔惾兑荌喑伥篗涇袤虲菠摒祪嗝碶盭噔卵硿媚棃申莀欨澙东蚯洸耠斌偼谙赧纗罃竣螏岰嶺穒箜塹攺旊沝莉氭廖磑沄双杲巃給濘氒潼炧呕朄捪沪僅忄罷揟妰莝楍瑷劾溬嗹娼圵啙窎謫岚刜綮蟴掎揧肐峩汯恝氣硳斝襁腾桫曓甛籚蝌笕聴跁摯叴爳員貤煥詹璒讽渎旂圮絘北盢皱至痗攎潃瀯檧蘡蚚娩栬燘峳瀞犃檾璼云尷賵摿葰一㴄",
      radio: "焳焔蘐缌佴妿绪栩帅哨及伞扞偽枲牌劄竰盓堉堚冀嘞溡癸兊僴哊傠業級摬葻胼澱欄蕋眀儋句袆湨劜佡课紟旦艻汿藧蠏侘蛧刀綛穁萪塤執巉歼稅巋悹稙泶绾绊听蜰嘏綊溘厑爘懯淎亶禔嵓矗猊約衲箹抆焌澈槳巒臦罝均湘悗莊沄堇媩懹燜昉签繨厧琉兰仂刭蜦咀訖刬盂蘘昌艒箺讹屠稳瀉職糧櫴你斝斨筷筙訄一㴆",
      custom: "碕炬漽坎夋猛堪籖肒諄荖聒沵焟嗦窖叺罫葳循眨蝅瑊桛儥竴罆聒悒櫜荟悁硟槦慞慽蕳聪菶衮牤盥垥徎犥挤朥坁穥槧螕豩牛牧蟆坞林玖圹璊涖璦砩汅榣猪舺恱徺屣葾胵桿繢夳姉夒譜竔粵截盚萶笅儀一㴂"
    };

    const decodeAndRender = async (rawText) => {
      const trimmed = rawText.trim();
      if (!trimmed) {
        outputEl.innerHTML = `<span class="s">// ${en ? 'Paste Base16384 payload above…' : '在上方粘贴天书，即刻本地解码…'}</span>`;
        sizeEl.textContent = '—';
        currentJson = '';
        return;
      }
      try {
        const bytes = decodeBase16384(trimmed);
        const json = new TextDecoder().decode(await inflateRaw(bytes));
        const pretty = JSON.stringify(JSON.parse(json), null, 2);
        currentJson = pretty;
        outputEl.innerHTML = highlightJSON(pretty);
        const chars = Array.from(trimmed).length;
        const kb = (json.length / 1024).toFixed(2);
        sizeEl.textContent = en ? `${chars} chars → ${kb} KB JSON` : `${chars} 汉字 → ${kb} KB JSON`;
      } catch (err) {
        currentJson = '';
        outputEl.innerHTML = `<span class="n">// ${en ? 'Decode error: ' : '解码失败：'}${err.message}</span>`;
        sizeEl.textContent = en ? 'Invalid payload' : '无效的天书格式';
      }
    };

    const loadSample = (key) => {
      sampleBtns.forEach(b => b.setAttribute('aria-pressed', b.dataset.sample === key ? 'true' : 'false'));
      const payload = samplesData[key] || '';
      if (inputEl) inputEl.value = payload;
      decodeAndRender(payload);
    };

    sampleBtns.forEach(b => b.addEventListener('click', () => loadSample(b.dataset.sample)));
    inputEl?.addEventListener('input', () => {
      sampleBtns.forEach(b => b.setAttribute('aria-pressed', 'false'));
      decodeAndRender(inputEl.value);
    });
    copyJsonBtn?.addEventListener('click', () => copyText(copyJsonBtn, currentJson));
    copyTanshuBtn?.addEventListener('click', () => copyText(copyTanshuBtn, inputEl?.value.trim() || ''));
    if (sampleBtns.length) loadSample(sampleBtns[0].dataset.sample);
  }

  /* ---------- 7. Quick Start Workbench ---------- */
  const cmdPanel = $('[data-cmd-panel]');
  if (cmdPanel) {
    const snippets = en ? {
      app: `# Zero terminal required\n1. Install Muziko on macOS, iOS, iPadOS, Android, or Linux (.deb / AppImage)\n2. Paste a Sources payload in Library or Mine search to hot-load platforms\n3. Optional: About → Core Service → link your home server`,
      server: `# Single-binary server with embedded Web PWA (:8100)\n./muziko -music ~/Music -token adminSecret,family1\n\n# Enable optional MCP server & Phicomm R1 route plugins on demand\n./muziko -music ~/Music -mcp -r1`,
      deploy: `# Auto-detect systemd / OpenWrt / miwifi, or deploy Android / R1 daemon via ADB\nbash server/deploy.sh root@192.168.1.1 yourPassword /path/to/Music`,
      devices: `# Generic MCP server plugin (start with -mcp or set MCP_ENDPOINT)\n./muziko -music ~/Music -mcp\n\n# Phicomm R1 speaker route (start with -r1)\nhttp://<host>:8100/<token>/index.json\n\n# Run a 24/7 home music node on any spare Android device (with MCP & R1 toggles)\nadb shell am start-foreground-service -n me.muziko.daemon/.MuzikoService --es bind :8100 --es music /sdcard/Music`
    } : {
      app: `# 原生 App 开箱即听\n1. 下载安装 macOS / iOS / iPadOS / Android / Linux (.deb / AppImage) 客户端\n2. 在「曲库」或「我的」搜索框粘贴一段天书，即刻接入主流平台\n3. 如需连回家里曲库：关于 → 核心服务 → 输入服务端地址`,
      server: `# 单二进制启动服务端与内置 Web PWA（默认监听 :8100）\n./muziko -music ~/Music -token adminSecret,family1\n\n# 按需启用 MCP 协议服务与斐讯 R1 音箱路由插件\n./muziko -music ~/Music -mcp -r1`,
      deploy: `# 一键探测 systemd / OpenWrt / 小米路由器，或经 ADB 部署 Android / R1 守护服务\nbash server/deploy.sh root@192.168.1.1 你的密码 /path/to/Music`,
      devices: `# 通用 MCP 协议服务（启用 -mcp 或设置 MCP_ENDPOINT 环境变量）\n./muziko -music ~/Music -mcp\n\n# 斐讯 R1 音箱直连契约（服务端需启用 -r1）\nhttp://<主机IP>:8100/<令牌>/index.json\n\n# 闲置 Android 变身 24 小时家庭音乐节点（支持 MCP / R1 开关）\nadb shell am start-foreground-service -n me.muziko.daemon/.MuzikoService --es bind :8100 --es music /sdcard/Music`
    };

    const tabs = $$('[data-cmd-tab]', cmdPanel);
    const codeEl = $('[data-cmd-code]', cmdPanel);
    const copyBtn = $('[data-cmd-copy]', cmdPanel);
    let activeKey = 'app';

    const renderCmd = (key) => {
      activeKey = key;
      if (codeEl) {
        codeEl.textContent = snippets[key] || '';
      }
      tabs.forEach(t => t.setAttribute('aria-selected', t.dataset.cmdTab === key ? 'true' : 'false'));
    };

    tabs.forEach(t => t.addEventListener('click', () => renderCmd(t.dataset.cmdTab)));
    copyBtn?.addEventListener('click', () => copyText(copyBtn, snippets[activeKey]));
    renderCmd('app');
  }

  /* ---------- 8. Download Hub (Mirror Switch, OS Detect & Lazy Release Hydration) ---------- */
  const dlHub = $('[data-dl-hub]');
  if (dlHub) {
    const GH_BASE = 'https://github.com/Yonsm/Muziko/releases/latest/download/';
    const MIRROR_KEY = 'muziko-dl-mirror';
    const mirrorBtns = $$('[data-dl-mirror]', dlHub);
    const mirrors = mirrorBtns.map(b => b.dataset.dlMirror).filter(Boolean);
    let currentMirror = mirrors[0] || '';
    try {
      const saved = localStorage.getItem(MIRROR_KEY);
      if (saved && mirrors.includes(saved)) currentMirror = saved;
    } catch (_) {}

    const directUrl = (file) => GH_BASE + encodeURIComponent(file);
    const proxyUrl = (file, host = currentMirror) => (host ? `https://${host}/` : '') + directUrl(file);
    const fmtBytes = (n) => {
      if (!n || n <= 0) return '';
      if (n >= 1048576) return (n / 1048576).toFixed(1) + ' MB';
      return n >= 1024 ? Math.round(n / 1024) + ' KB' : n + ' B';
    };

    const updateAllLinks = () => {
      const tip = (en ? 'China proxy via ' : '国内加速节点：') + currentMirror;
      $$('[data-dl-file]', dlHub).forEach(el => {
        const file = el.dataset.dlFile;
        if (!file) return;
        const ghA = $('[data-dl-gh]', el);
        const pxA = $('[data-dl-proxy]', el);
        if (ghA) ghA.href = directUrl(file);
        if (pxA) { pxA.href = proxyUrl(file); pxA.title = tip; }
      });
      mirrorBtns.forEach(b => b.setAttribute('aria-pressed', String(b.dataset.dlMirror === currentMirror)));
    };

    mirrorBtns.forEach(btn => btn.addEventListener('click', () => {
      const m = btn.dataset.dlMirror;
      if (!mirrors.includes(m)) return;
      currentMirror = m;
      try { localStorage.setItem(MIRROR_KEY, m); } catch (_) {}
      updateAllLinks();
    }));

    const dlTabs = $$('[data-dl-tab]', dlHub);
    const dlCards = $$('[data-dl-card]', dlHub);
    const dlGrid = $('.dl-grid', dlHub);
    dlTabs.forEach(t => t.addEventListener('click', () => {
      const cat = t.dataset.dlTab;
      dlTabs.forEach(x => x.setAttribute('aria-selected', String(x === t)));
      dlCards.forEach(c => { c.hidden = cat !== 'all' && c.dataset.dlCard !== cat; });
      dlGrid?.classList.toggle('dl-grid--single', cat !== 'all');
    }));

    const detectOS = () => {
      const ua = navigator.userAgent || '';
      const plat = (navigator.userAgentData?.platform || navigator.platform || '').toLowerCase();
      if (/iphone|ipad|ipod/i.test(ua) || (plat === 'macintel' && navigator.maxTouchPoints > 1)) return 'ios';
      if (/android/i.test(ua)) return 'android';
      if (/mac/i.test(plat) || /mac os x/i.test(ua)) return 'macos';
      if (/win/i.test(plat) || /windows/i.test(ua)) return 'windows';
      if (/linux/i.test(plat) || /linux/i.test(ua)) return 'linux';
      return '';
    };

    const spotEl = $('[data-dl-spotlight]', dlHub);
    const osKey = detectOS();
    const spotMap = {
      macos:   { file: 'muziko-macos-arm64.zip',          title: en ? 'Muziko for macOS (Apple Silicon)' : '为你的 macOS 推荐安装包',         note: 'SwiftUI Native' },
      ios:     { file: 'muziko-ios-unsigned.ipa',         title: en ? 'Muziko for iOS / iPadOS' : '为你的 iOS / iPadOS 推荐安装包',          note: en ? 'Sideload / TrollStore' : '支持自签 / TrollStore' },
      android: { file: 'muziko-android-arm64-v8a.apk',    title: en ? 'Muziko for Android (ARM64)' : '为你的 Android 推荐安装包',            note: en ? 'Phone / Tablet / TV' : '手机 / 平板 / TV' },
      linux:   { file: 'muziko-linux-amd64.deb',          title: en ? 'Muziko for Linux Desktop (.deb)' : '为你的 Linux 桌面推荐安装包',      note: 'GTK4 / Vala (amd64)' },
      windows: { file: 'muziko-server-windows-amd64.exe', title: en ? 'Muziko Web / Server for Windows' : 'Windows Web / Server（浏览器即听）', note: en ? 'Native Win32 desktop coming soon' : '原生桌面端即将发布' }
    };

    const renderSpotlight = (key) => {
      const cfg = spotMap[key];
      if (!spotEl || !cfg) return;
      spotEl.dataset.dlFile = cfg.file;
      const t = $('[data-spot-title]', spotEl);
      const s = $('[data-spot-sub]', spotEl);
      if (t) t.textContent = cfg.title;
      if (s) s.textContent = `${cfg.file} · ${cfg.note}`;
      spotEl.hidden = false;
      updateAllLinks();
    };
    if (osKey) renderSpotlight(osKey);
    else updateAllLinks();

    const buildItemHtml = (file, name, tag, rec) =>
      `<div class="dl-item" data-dl-file="${file}"><div class="dl-item-meta"><div class="dl-item-name">${name} <span class="dl-tag${rec ? ' dl-tag--rec' : ''}">${tag}</span></div><div class="dl-item-file"><span data-dl-filename>${file}</span><span class="dl-size" data-dl-size></span></div></div><div class="dl-item-actions"><a class="dl-btn dl-btn--proxy" data-dl-proxy rel="noopener noreferrer" href="#">${en ? 'CN Proxy' : '国内代理'}</a><a class="dl-btn dl-btn--gh" data-dl-gh rel="noopener noreferrer" href="#">GitHub</a></div></div>`;

    const applyReleaseAssets = (version, assets) => {
      if (version) {
        const verEl = $('[data-dl-version]', dlHub);
        if (verEl) verEl.textContent = version.startsWith('v') ? version : `v${version}`;
      }
      if (!Array.isArray(assets) || !assets.length) return;
      const byName = new Map(assets.filter(a => a?.name).map(a => [a.name, a]));

      const iosRow = $('[data-dl-ios]', dlHub);
      const bestIos = ['muziko-ios-distribution.ipa', 'muziko-ios-device.ipa', 'muziko-ios-unsigned.ipa'].find(n => byName.has(n));
      if (iosRow && bestIos && iosRow.dataset.dlFile !== bestIos) {
        iosRow.dataset.dlFile = bestIos;
        const nameEl = $('[data-dl-filename]', iosRow);
        if (nameEl) nameEl.textContent = bestIos;
        spotMap.ios.file = bestIos;
        if (osKey === 'ios') renderSpotlight('ios');
      }

      const winExe = byName.get('muziko-windows-amd64.exe');
      const winZip = byName.get('muziko-windows-amd64.zip');
      if (winExe || winZip) {
        const winStatus = $('[data-dl-win-status]', dlHub);
        const winItems = $('[data-dl-win-items]', dlHub);
        if (winStatus) {
          winStatus.classList.remove('status-dot--draft');
          winStatus.textContent = en ? 'Ready' : '已验收';
        }
        if (winItems) {
          winItems.innerHTML = [
            winExe && buildItemHtml('muziko-windows-amd64.exe', en ? 'Windows Standalone' : 'Windows 单文件版', en ? 'Recommended' : '推荐', true),
            winZip && buildItemHtml('muziko-windows-amd64.zip', en ? 'Windows Portable Archive' : 'Windows 便携压缩包', 'x64 .zip', false)
          ].filter(Boolean).join('');
        }
        if (winExe && osKey === 'windows') {
          spotMap.windows = { file: 'muziko-windows-amd64.exe', title: en ? 'Muziko for Windows (x64)' : '为你的 Windows 推荐安装包', note: 'Win32 + Direct2D' };
          renderSpotlight('windows');
        }
      }

      $$('[data-dl-file]', dlHub).forEach(el => {
        const sizeEl = $('[data-dl-size]', el);
        const asset = byName.get(el.dataset.dlFile);
        if (sizeEl && asset?.size) sizeEl.textContent = ` · ${fmtBytes(asset.size)}`;
      });
      updateAllLinks();
    };

    const hydrateRelease = async () => {
      if (location.protocol === 'file:') return;
      const tryList = [currentMirror, ...mirrors.filter(m => m !== currentMirror)];
      for (const host of tryList) {
        const ctrl = new AbortController();
        const timer = setTimeout(() => ctrl.abort(), 4000);
        try {
          const r = await fetch(proxyUrl('latest.json', host), { signal: ctrl.signal, headers: { Accept: 'application/json' } });
          if (r.ok) {
            const data = await r.json();
            if (data?.assets) { applyReleaseAssets(data.version || '', data.assets); return; }
          }
        } catch (_) {} finally { clearTimeout(timer); }
      }
    };

    if ('IntersectionObserver' in window) {
      const io = new IntersectionObserver((entries) => {
        if (entries.some(e => e.isIntersecting)) { io.disconnect(); hydrateRelease(); }
      }, { rootMargin: '300px' });
      io.observe(dlHub);
    } else {
      hydrateRelease();
    }
  }

})();
