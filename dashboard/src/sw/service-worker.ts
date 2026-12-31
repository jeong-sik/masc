/**
 * The dashboard's service worker, served at /dashboard/sw.js.
 *
 * Responsibilities & strict CSP/security invariants:
 * - Shows pushed operator waits and opens their Inbox item on click.
 * - Caches ONLY same-origin `GET` content-hashed static assets under
 *   `/dashboard/assets/` in `masc-assets-${__MASC_SW_CACHE_VERSION__}`
 *   (Cache-First, caching only `response.ok && response.type === 'basic'`).
 * - NEVER caches `/api/*`, `/graphql`, `/auth/*`, `/mcp`, `/shared/*`,
 *   `/health/*`, SSE streams, non-GET requests, cross-origin requests,
 *   unhashed assets, `sw.js`, `manifest.webmanifest`, or `/dashboard/` HTML
 *   (which carries `Cache-Control: no-store` and a per-request CSP nonce).
 * - Handles `navigate` requests under `/dashboard/` strictly Network-First,
 *   returning a self-contained inline 503 offline/reconnecting page ONLY when
 *   `fetch` rejects.
 * - Evicts ONLY stale `masc-assets-*` caches on `activate`, preserving
 *   `masc.wait.language` (`push-language.ts`) and all other CacheStorage buckets.
 *
 * Built on its own into one classic script (dev/service-worker-plugin.ts) and
 * type-checked with the WebWorker library (tsconfig.sw.json).
 */

import { inBrowserOrder } from '../shell/notifications/browser-order'
import { pushLanguage } from '../shell/notifications/push-language'
import { closeWaitNotices, DASHBOARD_WORKER_SCOPE } from '../shell/notifications/wait-notice'
import { clickPlan, pushNoticePlan, pushNoticeTag, readPushedWait } from './push-notice'

declare const self: ServiceWorkerGlobalScope
declare const __MASC_SW_CACHE_VERSION__: string | undefined

const WINDOWS = { type: 'window', includeUncontrolled: true } as const satisfies ClientQueryOptions

export const ASSET_CACHE_PREFIX = 'masc-assets-'
const HASHED_ASSET_EXT_PATTERN = /\.(js|css|woff2|svg|webp|png|wasm)$/
const VITE_HASH_8_PATTERN = /^[A-Za-z0-9_-]{8}$/
const LONG_HASH_SEGMENT_PATTERN = /[.-]([A-Za-z0-9_]{8,})$/

const DASHBOARD_PATH = DASHBOARD_WORKER_SCOPE.slice(0, -1)
const DASHBOARD_ASSETS_PREFIX = `${DASHBOARD_WORKER_SCOPE}assets/`
const DASHBOARD_ROOT_BYPASS = new Set([
  `${DASHBOARD_WORKER_SCOPE}sw.js`,
  `${DASHBOARD_WORKER_SCOPE}manifest.webmanifest`,
])
const BYPASS_PATH_PREFIXES = ['/api', '/graphql', '/auth', '/mcp', '/shared', '/health'] as const

export type FetchRouteKind = 'hashed_asset' | 'dashboard_navigate' | 'bypass'

export function resolveAssetCacheName(): string {
  const version =
    typeof __MASC_SW_CACHE_VERSION__ === 'string' && __MASC_SW_CACHE_VERSION__.trim().length > 0
      ? __MASC_SW_CACHE_VERSION__.trim()
      : 'dev'
  return `${ASSET_CACHE_PREFIX}${version}`
}

function matchesPathPrefix(pathname: string, prefix: string): boolean {
  return pathname === prefix || pathname.startsWith(`${prefix}/`)
}

/**
 * Matches only Vite content-hashed build outputs emitted directly under
 * `/dashboard/assets/`, rejecting unhashed public files (`icons/apple-touch-icon.png`,
 * `fonts/JetBrainsMono-400-latin.woff2`, plain hyphenated names, etc.).
 */
export function isHashedDashboardAssetPath(pathname: string): boolean {
  if (!pathname.startsWith(DASHBOARD_ASSETS_PREFIX)) return false
  const relative = pathname.slice(DASHBOARD_ASSETS_PREFIX.length)
  if (relative.length === 0 || relative.includes('/')) return false
  if (!HASHED_ASSET_EXT_PATTERN.test(relative)) return false

  const stem = relative.slice(0, relative.lastIndexOf('.'))
  if (stem.length >= 10) {
    const delimiter = stem[stem.length - 9]
    const tail8 = stem.slice(-8)
    if (
      (delimiter === '-' || delimiter === '.')
      && VITE_HASH_8_PATTERN.test(tail8)
      && (/[A-Z]/.test(tail8) || (/^[0-9a-f]{8}$/.test(tail8) && /[0-9]/.test(tail8)))
    ) {
      return true
    }
  }

  const longMatch = LONG_HASH_SEGMENT_PATTERN.exec(stem)
  if (longMatch !== null) {
    const token = longMatch[1]!
    if (/[A-Z]/.test(token) || /[0-9]/.test(token)) return true
  }

  return false
}

export function classifyFetchRequest(request: Request, origin: string): FetchRouteKind {
  if (request.method !== 'GET' || origin.length === 0) return 'bypass'
  const accept = request.headers?.get('accept')?.toLowerCase() ?? ''
  if (accept.includes('text/event-stream')) return 'bypass'

  let url: URL
  try {
    url = new URL(request.url)
  } catch {
    return 'bypass'
  }

  if (url.origin !== origin) return 'bypass'
  const { pathname } = url

  for (let i = 0; i < BYPASS_PATH_PREFIXES.length; i++) {
    if (matchesPathPrefix(pathname, BYPASS_PATH_PREFIXES[i]!)) return 'bypass'
  }
  if (DASHBOARD_ROOT_BYPASS.has(pathname)) return 'bypass'

  if (request.mode === 'navigate') {
    if (
      (pathname === DASHBOARD_PATH || pathname.startsWith(DASHBOARD_WORKER_SCOPE))
      && !pathname.startsWith(DASHBOARD_ASSETS_PREFIX)
    ) {
      return 'dashboard_navigate'
    }
    return 'bypass'
  }

  if (url.search === '' && isHashedDashboardAssetPath(pathname)) {
    return 'hashed_asset'
  }

  return 'bypass'
}

const OFFLINE_FALLBACK_HTML = `<!doctype html>
<html lang="ko">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>MASC 대시보드 · 재연결 대기</title>
  <style>
    :root { color-scheme: dark light; }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      min-height: 100vh;
      display: grid;
      place-items: center;
      padding: 24px;
      font-family: system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
      background: #111318;
      color: #e8ecf2;
    }
    @media (prefers-color-scheme: light) {
      body { background: #f4f6fa; color: #161a22; }
      .card { background: #ffffff; border-color: #d6dce6; }
      .muted { color: #525d70; }
      button { background: #161a22; color: #ffffff; }
    }
    .card {
      width: 100%;
      max-width: 440px;
      padding: 28px 24px;
      border-radius: 14px;
      border: 1px solid #2a3140;
      background: #181c24;
    }
    .eyebrow {
      font-size: 12px;
      font-weight: 600;
      letter-spacing: 0.08em;
      text-transform: uppercase;
      opacity: 0.72;
      margin: 0 0 8px;
    }
    h1 { font-size: 20px; line-height: 1.35; margin: 0 0 10px; }
    p { font-size: 14px; line-height: 1.55; margin: 0 0 14px; }
    .muted { color: #9ea8ba; }
    .status {
      font-size: 13px;
      padding: 10px 12px;
      border-radius: 8px;
      border: 1px solid rgba(128, 144, 176, 0.28);
      margin: 16px 0 18px;
    }
    button {
      appearance: none;
      border: 0;
      border-radius: 8px;
      padding: 10px 16px;
      font-size: 14px;
      font-weight: 600;
      cursor: pointer;
      background: #e8ecf2;
      color: #111318;
    }
    button:disabled { opacity: 0.6; cursor: wait; }
  </style>
</head>
<body>
  <main class="card">
    <p class="eyebrow">MASC DASHBOARD · OFFLINE / RECONNECTING</p>
    <h1>MASC 서버에 연결할 수 없습니다</h1>
    <p class="muted">네트워크가 오프라인이거나 서버가 재시작 중입니다. 서버가 준비되면 자동으로 대시보드를 다시 불러옵니다.</p>
    <p id="masc-offline-status" class="status" role="status" aria-live="polite">연결 상태를 확인하는 중입니다…</p>
    <button id="masc-offline-reload" type="button">지금 다시 시도</button>
  </main>
  <script>
    (function () {
      var statusEl = document.getElementById('masc-offline-status');
      var reloadBtn = document.getElementById('masc-offline-reload');
      var probing = false;
      var loadedAt = Date.now();
      var PROBE_TIMEOUT_MS = 3000;
      var MIN_AUTO_RELOAD_MS = 1500;
      var reloadScheduled = false;

      function setStatus(text) {
        if (statusEl) statusEl.textContent = text;
      }

      function isBrowserOffline() {
        return typeof navigator !== 'undefined' && navigator.onLine === false;
      }

      function scheduleAutoReload() {
        if (reloadScheduled) return;
        reloadScheduled = true;
        var waitMs = Math.max(0, MIN_AUTO_RELOAD_MS - (Date.now() - loadedAt));
        window.setTimeout(function () {
          window.location.reload();
        }, waitMs);
      }

      function probe() {
        if (probing) return;
        probing = true;
        if (reloadBtn) reloadBtn.disabled = true;
        setStatus('서버 준비 상태(/health/ready)를 확인하는 중입니다…');
        var controller = typeof AbortController === 'function' ? new AbortController() : null;
        var timer = controller ? window.setTimeout(function () { controller.abort(); }, PROBE_TIMEOUT_MS) : null;
        var init = { method: 'GET', cache: 'no-store', credentials: 'same-origin' };
        if (controller) init.signal = controller.signal;
        fetch('/health/ready', init)
          .then(function (res) {
            if (res.ok) {
              setStatus('서버가 응답했습니다. 대시보드를 새로고침합니다…');
              scheduleAutoReload();
              return;
            }
            if (res.status === 503) {
              setStatus('서버가 시작 중입니다. 준비되면 자동으로 새로고침합니다.');
            } else {
              setStatus('서버가 응답했지만 아직 준비되지 않았습니다 (HTTP ' + res.status + ').');
            }
          })
          .catch(function () {
            if (isBrowserOffline()) {
              setStatus('브라우저가 오프라인 상태이며 서버에 연결할 수 없습니다. 잠시 후 다시 확인합니다.');
            } else {
              setStatus('아직 서버에 연결되지 않았습니다. 잠시 후 다시 확인합니다.');
            }
          })
          .finally(function () {
            if (timer !== null) window.clearTimeout(timer);
            probing = false;
            if (reloadBtn) reloadBtn.disabled = false;
          });
      }

      if (reloadBtn) {
        reloadBtn.addEventListener('click', function () {
          window.location.reload();
        });
      }
      window.addEventListener('online', probe);
      probe();
      window.setInterval(probe, 3000);
    })();
  </script>
</body>
</html>`

export function offlineFallbackResponse(): Response {
  return new Response(OFFLINE_FALLBACK_HTML, {
    status: 503,
    statusText: 'Service Unavailable',
    headers: {
      'Content-Type': 'text/html; charset=utf-8',
      'Cache-Control': 'no-store',
    },
  })
}

function isCacheableAssetResponse(response: Response): boolean {
  if (!response.ok || response.type !== 'basic' || response.redirected) return false
  const contentType = response.headers.get('content-type')?.toLowerCase() ?? ''
  if (contentType.includes('text/html')) return false
  const cacheControl = response.headers.get('cache-control')?.toLowerCase() ?? ''
  if (cacheControl.includes('no-store') || cacheControl.includes('private')) return false
  return true
}

async function handleHashedAsset(
  request: Request,
  waitUntil?: (promise: Promise<unknown>) => void,
): Promise<Response> {
  const cacheName = resolveAssetCacheName()
  let cache: Cache | null = null
  try {
    if ('caches' in globalThis && globalThis.caches !== undefined) {
      cache = await globalThis.caches.open(cacheName)
      const cached = await cache.match(request)
      if (cached !== undefined) return cached
    }
  } catch {
    // Private browsing or blocked CacheStorage: fall through to network.
    cache = null
  }

  const response = await fetch(request)
  if (cache !== null && isCacheableAssetResponse(response)) {
    const write = cache.put(request, response.clone()).catch(() => {
      // Storage quota exceeded or read-only storage: serve the live response anyway.
    })
    if (waitUntil) waitUntil(write)
    else await write
  }
  return response
}

async function handleDashboardNavigate(request: Request): Promise<Response> {
  try {
    return await fetch(request)
  } catch {
    return offlineFallbackResponse()
  }
}

async function evictStaleAssetCaches(): Promise<void> {
  if (!('caches' in globalThis) || globalThis.caches === undefined) return
  const activeCache = resolveAssetCacheName()
  try {
    const names = await globalThis.caches.keys()
    await Promise.all(
      names
        .filter((name) => name.startsWith(ASSET_CACHE_PREFIX) && name !== activeCache)
        .map((name) => globalThis.caches.delete(name)),
    )
  } catch {
    // CacheStorage unavailable or denied: keep activation non-fatal.
  }
}

// A dashboard tab left open would otherwise keep the old handler.
self.addEventListener('install', () => {
  void self.skipWaiting()
})

self.addEventListener('activate', (event) => {
  event.waitUntil(
    evictStaleAssetCaches().then(async () => {
      if (typeof self.clients?.claim === 'function') {
        await self.clients.claim().catch(() => {})
      }
    }),
  )
})

self.addEventListener('fetch', (event) => {
  const origin = self.location?.origin ?? ''
  const route = classifyFetchRequest(event.request, origin)
  if (route === 'hashed_asset') {
    event.respondWith(handleHashedAsset(event.request, (promise) => event.waitUntil(promise)))
  } else if (route === 'dashboard_navigate') {
    event.respondWith(handleDashboardNavigate(event.request))
  }
})

/** The open windows of this origin. Without the list a click opens a new
 *  window. */
async function windowClients(): Promise<readonly WindowClient[]> {
  try {
    return await self.clients.matchAll(WINDOWS)
  } catch {
    return []
  }
}

async function showPush(text: string | null): Promise<void> {
  const wait = readPushedWait(text)
  // Take the address's turn before reading the language. A slower read
  // for an earlier phase must not replace a later decision.
  return inBrowserOrder(pushNoticeTag(wait), async scope => {
    const plan = pushNoticePlan(wait, await pushLanguage())
    const path = plan.closeFirst
    if (path === null) return self.registration.showNotification(plan.title, plan.options)
    await closeWaitNotices(self.registration, path)
    const tag = scope === 'origin' ? plan.options.tag : `push.${plan.options.tag}`
    await self.registration.showNotification(plan.title, { ...plan.options, tag })
  })
}

self.addEventListener('push', (event) => {
  event.waitUntil(showPush(event.data === null ? null : event.data.text()))
})

async function openNotice(data: unknown): Promise<void> {
  const plan = clickPlan(data, await windowClients())
  if (plan.kind === 'focus') {
    try {
      const focused = await plan.window.focus()
      focused.postMessage(plan.message)
      return
    } catch {
      // The browser refused to bring the window forward: open the item anew.
    }
  }
  await self.clients.openWindow(plan.url)
}

self.addEventListener('notificationclick', (event) => {
  event.notification.close()
  event.waitUntil(openNotice(event.notification.data))
})
