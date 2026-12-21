const CACHE_NAME = 'muziko-shell-v27';
const OLD_MUZIKO_SHELL = /^muziko-shell-v\d+$/;
const STATIC_ICONS = [
  '/icon.svg?v=19',
  '/icon-180.png?v=19',
  '/icon-512.png?v=19',
  '/apple-touch-icon.png?v=19',
];
const IS_ZH = /^zh\b/i.test((self.navigator && navigator.language) || 'zh');
const OFFLINE_HTML = IS_ZH
  ? '<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
    + '<title>众乐乐</title><body style="font:16px/1.6 system-ui,sans-serif;text-align:center;margin:24vh 24px;color:#555">'
    + '<p>离线且尚未缓存页面，请联网后重试。</p><button onclick="location.reload()" style="padding:8px 20px;border-radius:99px;border:0;background:#fa233b;color:#fff;font:inherit">重试</button></html>'
  : '<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
    + '<title>Muziko</title><body style="font:16px/1.6 system-ui,sans-serif;text-align:center;margin:24vh 24px;color:#555">'
    + '<p>You are offline and this page is not cached yet. Connect to the network and try again.</p><button onclick="location.reload()" style="padding:8px 20px;border-radius:99px;border:0;background:#fa233b;color:#fff;font:inherit">Retry</button></html>';

function shellCacheKey(pathname) {
  if (pathname === '/' || pathname === '/index.htm') return '/';
  // 仅允许单段路径令牌页（/<token>），排除带后缀文件与多段后端路径。
  const clean = pathname.replace(/\/+$/, '');
  return /^\/[^/.]+$/.test(clean) ? clean : '';
}

function isPlayerHTML(res) {
  if (!res || res.redirected || res.type === 'opaqueredirect' || res.status !== 200) return false;
  return (res.headers.get('Content-Type') || '').toLowerCase().includes('text/html');
}

function isStaticIcon(pathname) {
  return pathname.startsWith('/icon') || pathname === '/apple-touch-icon.png';
}

async function put(request, res) {
  if (!res || !res.ok || (res.headers.get('Cache-Control') || '').includes('no-store')) return res;
  try {
    const cache = await caches.open(CACHE_NAME);
    await cache.put(request, res.clone());
  } catch (_) {}
  return res;
}

self.addEventListener('install', (event) => {
  event.waitUntil((async () => {
    const base = new URL(self.location.href).searchParams.get('base') || '';
    const shellURL = base || '/';
    const targets = [shellURL, ...STATIC_ICONS];
    await Promise.all(targets.map(async (url) => {
      try {
        const res = await fetch(url, { cache: 'reload' });
        if (url !== shellURL || isPlayerHTML(res)) await put(url, res);
      } catch (_) {}
    }));
  })());
});

self.addEventListener('message', (event) => {
  if (event.data && event.data.type === 'SKIP_WAITING') self.skipWaiting();
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE_NAME && OLD_MUZIKO_SHELL.test(k)).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

// 白名单策略：仅拦截页面导航与固定 PWA 静态图标，所有后端端点（/rpc、/pic、/lib、/net 等）一律直通网络。
self.addEventListener('fetch', (event) => {
  const request = event.request;
  const url = new URL(request.url);
  if (request.method !== 'GET' || url.origin !== self.location.origin) return;

  if (request.mode === 'navigate') {
    const shellKey = shellCacheKey(url.pathname);
    if (!shellKey) return;
    event.respondWith((async () => {
      try {
        const res = await fetch(request, { cache: 'no-cache' });
        if (isPlayerHTML(res)) await put(shellKey, res);
        return res;
      } catch (_) {
        const cache = await caches.open(CACHE_NAME);
        return (await cache.match(shellKey))
          || (shellKey !== '/' && await cache.match('/'))
          || new Response(OFFLINE_HTML, { status: 200, headers: { 'Content-Type': 'text/html; charset=utf-8' } });
      }
    })());
    return;
  }

  if (isStaticIcon(url.pathname)) {
    event.respondWith(
      caches.open(CACHE_NAME).then((cache) => cache.match(request)).then((cached) => {
        if (cached) return cached;
        return fetch(request).then((res) => put(request, res));
      })
    );
  }
});
