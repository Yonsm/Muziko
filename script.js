(() => {
  'use strict';

  const en = document.documentElement.lang === 'en';
  const root = document.documentElement;
  const $ = (sel, ctx = document) => ctx.querySelector(sel);
  const $$ = (sel, ctx = document) => [...ctx.querySelectorAll(sel)];

  // 复制文本并在按钮上给出短暂反馈
  const copyText = async (btn, text) => {
    if (!text) return;
    try {
      await navigator.clipboard.writeText(text);
      const orig = btn.textContent;
      btn.textContent = en ? 'Copied ✓' : '已复制 ✓';
      setTimeout(() => (btn.textContent = orig), 1600);
    } catch (_) {}
  };

  /* ---------- 1. 主题切换 ---------- */
  const themeBtn = $('[data-theme-toggle]');
  const savedTheme = localStorage.getItem('muziko-page-theme');
  if (savedTheme === 'light' || savedTheme === 'dark') root.setAttribute('data-theme', savedTheme);

  const currentTheme = () => {
    const attr = root.getAttribute('data-theme');
    if (attr === 'light' || attr === 'dark') return attr;
    return matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  };

  const syncThemeBtn = () => {
    if (!themeBtn) return;
    const dark = currentTheme() === 'dark';
    themeBtn.innerHTML = dark
      ? '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M2 12h2m16 0h2M4.9 4.9l1.4 1.4m11.4 11.4 1.4 1.4M19.1 4.9l-1.4 1.4M6.3 17.7l-1.4 1.4"/></svg>'
      : '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20 14.5A8.5 8.5 0 0 1 9.5 4 8.5 8.5 0 1 0 20 14.5Z"/></svg>';
    themeBtn.setAttribute('aria-label', en
      ? (dark ? 'Switch to light mode' : 'Switch to dark mode')
      : (dark ? '切换为浅色模式' : '切换为暗色模式'));
  };

  if (themeBtn) {
    themeBtn.addEventListener('click', () => {
      const next = currentTheme() === 'dark' ? 'light' : 'dark';
      root.setAttribute('data-theme', next);
      localStorage.setItem('muziko-page-theme', next);
      syncThemeBtn();
    });
    matchMedia('(prefers-color-scheme: dark)').addEventListener('change', syncThemeBtn);
    syncThemeBtn();
  }

  /* ---------- 2. 截图横向轨道 ---------- */
  const rail = $('.rail');
  if (rail) {
    const prev = $('[data-rail-prev]');
    const next = $('[data-rail-next]');
    // 一屏滚一张卡的宽度（含间距）
    const step = () => {
      const card = rail.querySelector('.shot');
      if (!card) return 320;
      const gap = parseFloat(getComputedStyle(rail).columnGap) || 22;
      return card.getBoundingClientRect().width + gap;
    };
    const sync = () => {
      const max = rail.scrollWidth - rail.clientWidth;
      prev.disabled = rail.scrollLeft <= 2;
      next.disabled = rail.scrollLeft >= max - 2;
    };
    prev.addEventListener('click', () => rail.scrollBy({ left: -step(), behavior: 'smooth' }));
    next.addEventListener('click', () => rail.scrollBy({ left: step(), behavior: 'smooth' }));
    rail.addEventListener('scroll', sync, { passive: true });
    addEventListener('resize', sync, { passive: true });
    sync();
  }

  /* ---------- 3. 天书 · 浏览器内实时解码 ---------- */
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
      if (r < 0 || r > 0x3fff) throw new Error(en ? 'Not a Base16384 payload' : '不是合法的 Base16384 天书');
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
    const panel = decoder.closest('.tanshu');
    const inputEl = $('[data-tanshu-input]', decoder);
    const outputEl = $('[data-tanshu-output]', decoder);
    const sizeEl = $('[data-tanshu-size]', decoder);
    const copyBtn = $('[data-tanshu-copy]', decoder);
    const samples = $$('[data-sample]', panel || decoder);
    let currentRaw = '';
    let currentTanshu = '';

    const setSamplePressed = name => {
      samples.forEach(b => b.setAttribute('aria-pressed', b.dataset.sample === name ? 'true' : 'false'));
    };

    const render = async tanshu => {
      currentTanshu = tanshu.trim();
      inputEl.textContent = tanshu;
      inputEl.classList.add('is-loading');
      outputEl.innerHTML = `<span class="s">${en ? '// decoding in your browser…' : '// 正在本地解码…'}</span>`;
      try {
        const bytes = decodeBase16384(currentTanshu);
        const json = new TextDecoder().decode(await inflateRaw(bytes));
        const parsed = JSON.parse(json); // 校验并美化
        const pretty = JSON.stringify(parsed, null, 2);
        currentRaw = pretty;
        outputEl.innerHTML = highlightJSON(pretty);
        const kb = (json.length / 1024).toFixed(1);
        sizeEl.innerHTML = en
          ? `<b>${Array.from(currentTanshu).length.toLocaleString()}</b> chars → <b>${kb} KB</b> JSON`
          : `<b>${Array.from(currentTanshu).length.toLocaleString()}</b> 字 → <b>${kb} KB</b> JSON`;
      } catch (err) {
        currentRaw = '';
        outputEl.innerHTML = `<span class="k">${en ? 'Decode failed: ' : '解码失败：'}${err.message}</span>`;
        sizeEl.textContent = en ? 'invalid payload' : '无效的天书';
      } finally {
        inputEl.classList.remove('is-loading');
      }
    };

    // 示例直接内联在页面中，file:// 打开也不会因 fetch 被拦而失败。
    let samplesData = {};
    try {
      const node = document.querySelector('[data-tanshu-samples]');
      samplesData = node ? JSON.parse(node.textContent) : {};
    } catch (_) {}

    const loadSample = name => {
      setSamplePressed(name);
      const payload = samplesData[name];
      if (!payload) {
        outputEl.innerHTML = `<span class="k">${en ? 'Sample unavailable' : '示例不可用'}</span>`;
        return;
      }
      render(payload);
    };

    samples.forEach(btn => btn.addEventListener('click', () => loadSample(btn.dataset.sample)));
    if (samples.length) loadSample(samples.find(b => b.hasAttribute('aria-pressed'))?.dataset.sample || samples[0].dataset.sample);

    copyBtn.addEventListener('click', () => copyText(copyBtn, currentRaw || currentTanshu));
  }

  /* ---------- 4. 命令示例 ---------- */
  const cmdPanel = $('[data-cmd-panel]');
  if (cmdPanel) {
    const snippets = en ? {
      quick: `# Run it, replacing ~/Music with the folder you keep music in\n./muziko -music ~/Music\n\n# Then open this address in a browser\nhttp://localhost:8100`,
      auth: `# Everyone in the house gets their own favorites and history\n./muziko -music ~/Music -token :dad:pass1,mom:pass2,kid:pass3\n\n# Each person opens their own address\nhttp://localhost:8100/dad?pass1`,
      deploy: `# Install it on a NAS or router so it is always on\nbash server/deploy.sh root@192.168.1.1 yourpass /path/to/Music`,
      remote: `# Point the phone app at the computer running Muziko\nhttp://192.168.1.10:8100`
    } : {
      quick: `# 运行它，并把 ~/Music 换成你放音乐的文件夹\n./muziko -music ~/Music\n\n# 然后在浏览器打开这个地址\nhttp://localhost:8100`,
      auth: `# 家里每人一个账号，收藏与历史互不打扰\n./muziko -music ~/Music -token :爸爸:密码1,妈妈:密码2,孩子:密码3\n\n# 每人用自己的名字和密码打开\nhttp://localhost:8100/爸爸?密码1`,
      deploy: `# 装到 NAS 或路由器上，就一直开着\nbash server/deploy.sh root@192.168.1.1 密码 /path/to/Music`,
      remote: `# 手机上把客户端指向运行 Muziko 的电脑\nhttp://192.168.1.10:8100`
    };
    const tabs = $$('[data-cmd-tab]', cmdPanel);
    const codeEl = $('[data-cmd-code]', cmdPanel);
    const copyBtn = $('[data-cmd-copy]', cmdPanel);
    let activeKey = 'quick';
    const renderCmd = key => {
      activeKey = key;
      codeEl.textContent = snippets[key];
      tabs.forEach(t => t.setAttribute('aria-selected', t.dataset.cmdTab === key ? 'true' : 'false'));
    };
    tabs.forEach(tab => tab.addEventListener('click', () => renderCmd(tab.dataset.cmdTab)));
    copyBtn.addEventListener('click', () => copyText(copyBtn, snippets[activeKey]));
    renderCmd('quick');
  }

  /* ---------- 5. 滚动渐显 ---------- */
  if (!matchMedia('(prefers-reduced-motion: reduce)').matches && 'IntersectionObserver' in window) {
    const targets = $$('.feature, .metric, .shot, .theme-card, .steps li, .plat, .draft-card');
    targets.forEach(el => el.classList.add('reveal'));
    const io = new IntersectionObserver(entries => {
      entries.forEach(entry => {
        if (entry.isIntersecting) {
          entry.target.classList.add('is-in');
          io.unobserve(entry.target);
        }
      });
    }, { rootMargin: '0px 0px -8% 0px', threshold: 0.06 });
    targets.forEach(el => io.observe(el));
  }
})();
