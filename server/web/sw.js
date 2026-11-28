const CACHE_NAME = 'muziko-shell-v20';
const OLD_MUZIKO_SHELL = /^muziko-shell-v\d+$/;
const SHELL_ASSETS = [
  '/',
  '/manifest.webmanifest?v=13',
  '/icon.svg?v=13',
  '/icon-180.png?v=13',
  '/icon-512.png?v=13',
  '/apple-touch-icon.png?v=13',
];
const OFFLINE_HTML = '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
  + '<title>众乐乐</title><body style="font:16px/1.6 system-ui,sans-serif;text-align:center;margin:24vh 24px;color:#555">'
  + '<p>离线且尚未缓存页面，请联网后重试。</p><button onclick="location.reload()" style="padding:8px 20px;border-radius:99px;border:0;background:#fa233b;color:#fff;font:inherit">重试</button>';

function shellCacheKey(pathname) {
  if (pathname === '/' || pathname === '/index.htm') return '/';
  if (pathname === '/_') return '';
  // 仅允许单段命名用户页，排除 /index.json 等带后缀文件与多段无关路径。
  return /^\/[^/.]+$/.test(pathname) ? pathname : '';
}

function isPlayerHTML(res) {
  if (!res || res.redirected || res.type === 'opaqueredirect' || res.status !== 200) return false;
  return (res.headers.get('Content-Type') || '').toLowerCase().includes('text/html');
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
    // 注册 URL 可能带认证参数（?auth=…），预缓存外壳页时需沿用，否则会收到 401。
    const authSearch = new URL(self.location.href).search;
    await Promise.all(SHELL_ASSETS.map(async (url) => {
      try {
        const target = (url === '/' && authSearch) ? '/' + authSearch : url;
        const res = await fetch(target, { cache: 'reload' });
        if (url !== '/' || isPlayerHTML(res)) await put(url, res);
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

self.addEventListener('fetch', (event) => {
  const request = event.request;
  const url = new URL(request.url);
  if (request.method !== 'GET' || url.origin !== self.location.origin) return;
  if (
    url.pathname.startsWith('/api/') ||
    url.pathname.startsWith('/m/') ||
    url.pathname.startsWith('/r/') ||
    url.pathname.startsWith('/radio/') ||
    url.pathname.startsWith('/podcast/')
  ) {
    return;
  }

  // 页面导航：仅缓存默认根页与单段命名用户页的 200 HTML，各按自身路径隔离。
  // 服务端对查询串不做区分（同一份 HTML），因此缓存键忽略查询串，认证参数也能离线。
  if (request.mode === 'navigate' || url.pathname === '/' || url.pathname === '/index.htm') {
    const shellKey = shellCacheKey(url.pathname);
    if (!shellKey) return;
    event.respondWith((async () => {
      try {
        const res = await fetch(request, { cache: 'no-cache' });
        if (isPlayerHTML(res)) await put(shellKey, res);
        return res;
      } catch (_) {
        const cache = await caches.open(CACHE_NAME);
        return (await cache.match(shellKey)) || (shellKey !== '/' && await cache.match('/')) || new Response(OFFLINE_HTML, { status: 200, headers: { 'Content-Type': 'text/html; charset=utf-8' } });
      }
    })());
    return;
  }

  const isVersionedAsset = url.pathname === '/manifest.webmanifest' || url.pathname.startsWith('/icon') || url.pathname === '/apple-touch-icon.png';
  if (isVersionedAsset) {
    event.respondWith(
      caches.open(CACHE_NAME).then((cache) => cache.match(request)).then((cached) => {
        if (cached) return cached;
        return fetch(request).then((res) => put(request, res));
      })
    );
    return;
  }
  event.respondWith(
    fetch(request, { cache: 'no-cache' }).catch(() => caches.open(CACHE_NAME).then((cache) => cache.match(request)).then((r) => r || Response.error()))
  );
});
