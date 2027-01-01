// @vitest-environment node
import { beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { browserLocks } from '../test-support/browser-locks'
import { waitNoticeTag } from '../shell/notifications/wait-notice'

/**
 * The worker's wiring: what it does with the browser's events, against a
 * stand-in for its global scope. The decisions themselves are in
 * push-notice.test.ts.
 */

interface Notice { readonly data: unknown; readonly close: ReturnType<typeof vi.fn> }
interface Shown { readonly title: string; readonly options: NotificationOptions & { renotify?: boolean } }

const notices: Notice[] = []
const shown: Shown[] = []
let windows: { url: string; focus: () => Promise<{ postMessage: (message: unknown) => void }> }[] = []
const handlers = new Map<string, (event: unknown) => void>()

const ORIGIN = 'https://masc.example'

const scope = {
  location: { origin: ORIGIN },
  addEventListener: (type: string, handler: (event: unknown) => void) => { handlers.set(type, handler) },
  skipWaiting: vi.fn(async () => {}),
  registration: {
    getNotifications: vi.fn(async () => [...notices]),
    showNotification: vi.fn(async (title: string, options: NotificationOptions & { renotify?: boolean }) => {
      shown.push({ title, options })
      notices.push({ data: options.data, close: vi.fn() })
    }),
  },
  clients: {
    claim: vi.fn(async () => {}),
    matchAll: vi.fn(async () => windows),
    openWindow: vi.fn(async (_url: string) => null),
  },
}

/** Fires an event at the worker and waits for what it asked the browser to wait for. */
async function fire(type: string, event: Record<string, unknown>): Promise<void> {
  const pending: Promise<unknown>[] = []
  handlers.get(type)?.({ ...event, waitUntil: (promise: Promise<unknown>) => { pending.push(promise) } })
  await Promise.all(pending)
}

/** Fires a `fetch` event and reports whether `respondWith` intercepted it. */
async function fireFetch(request: Request): Promise<{
  readonly intercepted: boolean
  readonly response: Response | null
  readonly waitUntilCount: number
}> {
  let promise: Promise<Response> | null = null
  const pending: Promise<unknown>[] = []
  handlers.get('fetch')?.({
    request,
    respondWith: (responsePromise: Promise<Response>) => { promise = responsePromise },
    waitUntil: (bg: Promise<unknown>) => { pending.push(bg) },
  })
  if (promise === null) return { intercepted: false, response: null, waitUntilCount: pending.length }
  const response = await promise
  await Promise.all(pending)
  return { intercepted: true, response, waitUntilCount: pending.length }
}

function makeRequest(
  url: string,
  opts: {
    readonly method?: string
    readonly mode?: RequestMode
    readonly headers?: Record<string, string>
  } = {},
): Request {
  const req = new Request(url, {
    method: opts.method ?? 'GET',
    headers: opts.headers,
  })
  if (opts.mode !== undefined) {
    Object.defineProperty(req, 'mode', { value: opts.mode, configurable: true })
  }
  return req
}

function makeResponse(
  body: string,
  opts: {
    readonly status?: number
    readonly type?: ResponseType
    readonly redirected?: boolean
    readonly headers?: Record<string, string>
  } = {},
): Response {
  const res = new Response(body, { status: opts.status ?? 200, headers: opts.headers })
  Object.defineProperty(res, 'type', { value: opts.type ?? 'basic', configurable: true })
  if (opts.redirected !== undefined) {
    Object.defineProperty(res, 'redirected', { value: opts.redirected, configurable: true })
  }
  return res
}

function createMemoryCaches(initial: Record<string, Record<string, Response>> = {}) {
  const buckets = new Map<string, Map<string, Response>>()
  for (const [name, entries] of Object.entries(initial)) {
    buckets.set(name, new Map(Object.entries(entries)))
  }

  const open = vi.fn(async (name: string) => {
    let bucket = buckets.get(name)
    if (!bucket) {
      bucket = new Map()
      buckets.set(name, bucket)
    }
    return {
      match: vi.fn(async (req: RequestInfo | URL) => {
        const key = typeof req === 'string' ? req : req instanceof URL ? req.href : req.url
        return bucket.get(key)
      }),
      put: vi.fn(async (req: RequestInfo | URL, response: Response) => {
        const key = typeof req === 'string' ? req : req instanceof URL ? req.href : req.url
        bucket.set(key, response)
      }),
      delete: vi.fn(async (req: RequestInfo | URL) => {
        const key = typeof req === 'string' ? req : req instanceof URL ? req.href : req.url
        return bucket.delete(key)
      }),
    }
  })

  const keys = vi.fn(async () => Array.from(buckets.keys()))
  const del = vi.fn(async (name: string) => buckets.delete(name))
  const match = vi.fn(async (req: RequestInfo | URL, opts?: { cacheName?: string }) => {
    const key = typeof req === 'string' ? req : req instanceof URL ? req.href : req.url
    if (opts?.cacheName) return buckets.get(opts.cacheName)?.get(key)
    for (const bucket of buckets.values()) {
      const hit = bucket.get(key)
      if (hit !== undefined) return hit
    }
    return undefined
  })

  return {
    buckets,
    storage: { open, keys, delete: del, match },
  }
}

const pushText = (value: unknown) => ({ data: { text: () => JSON.stringify(value) } })
const wait = { source: 'asks', path: '/work/inbox/ask-1', title: 'Question from keeper-a', body: 'Which way?' }
const waitData = (path: string) => ({ kind: 'wait', source: 'asks', path })

const emitted = [
  'index-DUG36ASk.js',
  'styles-a1b2c3d4.css',
  'inter.12345678.woff2',
  'gothic-500-dOoJkt-d.woff2',
  'logo-Ab_Cd-12.svg',
  'small-BLeoQ2N-.webp',
  'hero-98765432.webp',
  'thumb-a1b2c3d4e5.png',
  'codec-abcdef12.wasm',
  'lowercase-abcdefgh.js',
  'index-AbCd1234.js',
  'chunk-AbCd1234.js',
  'private-AbCd1234.js',
]

let swModule: typeof import('./service-worker')

beforeAll(async () => {
  vi.stubGlobal('self', scope)
  vi.stubGlobal('__MASC_SW_BUILD_ASSETS__', emitted.map(file => 'assets/' + file))
  swModule = await import('./service-worker')
})

beforeEach(() => {
  vi.stubGlobal('navigator', { locks: browserLocks() })
  vi.stubGlobal('caches', undefined)
  vi.stubGlobal('__MASC_SW_CACHE_VERSION__', undefined)
  notices.length = 0
  shown.length = 0
  windows = []
  scope.clients.claim.mockClear()
  scope.clients.openWindow.mockClear()
})

describe('the dashboard service worker', () => {
  it('uses a fresh saved language on each push with the dashboard closed', async () => {
    const message = { ...wait, labels: { keeper: 'alice' } }
    vi.stubGlobal('navigator', { locks: browserLocks(), language: 'en-US' })
    let language = 'ko'
    vi.stubGlobal('caches', { match: async () => new Response(language) })
    await fire('push', pushText(message))
    language = 'en'
    await fire('push', pushText(message))
    expect(shown.map(row => [row.title, row.options.lang])).toEqual([
      ['새 Keeper 질문 · alice', 'ko'], ['Keeper question · alice', 'en'],
    ])
    for (const row of shown) expect(row.options.data).toEqual(waitData(wait.path))
  })

  it('still displays the question when cache access is denied or contains an unsupported language', async () => {
    const message = { ...wait, labels: { keeper: 'alice' } }
    vi.stubGlobal('navigator', { locks: browserLocks(), language: 'en-GB' })
    vi.stubGlobal('caches', { match: async () => { throw new Error('denied') } })
    await fire('push', pushText(message))
    vi.stubGlobal('caches', { match: async () => new Response('es') })
    await fire('push', pushText(message))
    vi.stubGlobal('navigator', { locks: browserLocks(), language: 'es-ES' })
    await fire('push', pushText(message))
    expect(shown.map(row => row.title)).toEqual([
      'Keeper question · alice', 'Keeper question · alice', '새 Keeper 질문 · alice',
    ])
  })

  it('orders phases before a slow language read without holding up a different Inbox address', async () => {
    let release = () => {}
    const held = new Promise<Response>(resolve => { release = () => resolve(new Response('en')) })
    const match = vi.fn(async () => new Response('en')).mockReturnValueOnce(held)
    vi.stubGlobal('caches', { match })
    const gate = (phase: string) => pushText({
      ...wait, source: 'gate', labels: { keeper: 'alice', tool: 'publish', phase },
    })
    const first = fire('push', gate('queued'))
    const later = fire('push', gate('blocked'))
    await fire('push', pushText({ ...wait, path: '/work/inbox/other' }))
    const before = shown.map(row => row.options.body)
    release()
    await Promise.all([first, later])
    expect(before).toEqual([wait.body])
    expect(shown.map(row => row.options.body)).toEqual([
      wait.body, 'publish — Waiting for approval or rejection.', 'publish — The Auto Judge stopped. Resume it or decide yourself.',
    ])
    expect(notices.map(notice => notice.close.mock.calls.length)).toEqual([0, 1, 0])
  })

  it('closes the wait\'s notices before it shows the push, a dashboard window open or not', async () => {
    for (const open of [[], ['https://masc.example/dashboard/#/lanes']]) {
      windows = open.map((url) => ({ url, focus: async () => ({ postMessage: () => {} }) }))
      const before = { data: waitData('/work/inbox/ask-1'), close: vi.fn() }
      const other = { data: waitData('/work/inbox/ask-2'), close: vi.fn() }
      notices.splice(0, notices.length, before, other)
      shown.length = 0
      await fire('push', pushText(wait))
      expect(before.close).toHaveBeenCalledOnce()
      expect(other.close).not.toHaveBeenCalled()
      // Closed before it was shown: the new notice stays.
      expect(before.close.mock.invocationCallOrder[0]).toBeLessThan(
        scope.registration.showNotification.mock.invocationCallOrder.at(-1)!,
      )
      expect(notices.at(-1)!.close).not.toHaveBeenCalled()
      expect(shown).toHaveLength(1)
      expect(shown[0]!.options).toMatchObject({ tag: 'masc.wait:/work/inbox/ask-1', renotify: true, data: waitData('/work/inbox/ask-1') })
    }
  })

  it('waits for a page displaying the same address before closing and showing', async () => {
    const locks = browserLocks()
    vi.stubGlobal('navigator', { locks })
    let release = () => {}
    const held = new Promise<void>(resolve => { release = resolve })
    const page = locks.request(waitNoticeTag(wait.path), () => held)
    const pushed = fire('push', pushText(wait))
    await fire('push', pushText({ ...wait, path: '/work/inbox/ask-2', body: 'Other' }))
    const before = shown.map(item => item.options.body)
    const older = { data: waitData(wait.path), close: vi.fn() }
    notices.push(older)
    release()
    await Promise.all([page, pushed])
    expect(before).toEqual(['Other'])
    expect(older.close).toHaveBeenCalledOnce()
    expect(shown.map(item => item.options.body)).toEqual(['Other', wait.body])
  })

  it('shows a push outside the shared tag if the worker cannot request a lock', async () => {
    vi.stubGlobal('navigator', {})
    await fire('push', pushText(wait))
    expect(shown).toHaveLength(1)
    expect(shown[0]!.options.tag).not.toEqual(waitNoticeTag(wait.path))
    expect(shown[0]!.options.data).toEqual(waitData(wait.path))
  })

  it('finishes replacing a wait before its next push while another address can still show', async () => {
    let finish = () => {}
    scope.registration.getNotifications.mockImplementationOnce(() => new Promise<Notice[]>(resolve => {
      finish = () => resolve([])
    }))
    const first = fire('push', pushText(wait))
    const second = fire('push', pushText({ ...wait, body: 'Please decide' }))
    await fire('push', pushText({ ...wait, path: '/work/inbox/ask-2', body: 'Other' }))
    const before = shown.map(item => item.options.body)
    finish()
    await Promise.all([first, second])
    expect(before).toEqual(['Other'])
    expect(shown.map(item => item.options.body)).toEqual(['Other', wait.body, 'Please decide'])
    expect(notices.map(notice => notice.close.mock.calls.length)).toEqual([0, 1, 0])
  })

  it.each(['shared', 'missing'])('reports a failed display once and delivers the next push with %s locks', async mode => {
    if (mode === 'missing') vi.stubGlobal('navigator', {})
    const failure = new TypeError('cannot show')
    scope.registration.showNotification.mockRejectedValueOnce(failure)
    const first = fire('push', pushText(wait))
    const second = fire('push', pushText({ ...wait, body: 'Next decision' }))
    await expect(first).rejects.toBe(failure)
    await second
    expect(shown.map(item => item.options.body)).toEqual(['Next decision'])
  })

  it('shows a notice for a push it cannot read, closing nothing', async () => {
    const kept = { data: waitData('/work/inbox/ask-1'), close: vi.fn() }
    notices.push(kept)
    await fire('push', { data: null })
    expect(shown.map((item) => item.title)).toEqual(['masc'])
    expect(kept.close).not.toHaveBeenCalled()
  })

  it('returns a page display ID only to a focused window and keeps it out of new URLs', async () => {
    const postMessage = vi.fn()
    windows = [{ url: 'https://masc.example/dashboard/', focus: async () => ({ postMessage }) }]
    const data = { ...waitData(wait.path), pageNoticeId: 'page-display' }
    await fire('notificationclick', { notification: { data, close: vi.fn() } })
    expect(postMessage).toHaveBeenCalledWith({
      kind: 'open-wait', path: wait.path, pageNoticeId: 'page-display',
    })

    windows = []
    await fire('notificationclick', { notification: { data, close: vi.fn() } })
    expect(scope.clients.openWindow).toHaveBeenCalledWith(`/dashboard/#${wait.path}`)

    await fire('push', pushText({ ...wait, pageNoticeId: 'page-display' }))
    expect(shown[0]?.options.data).toEqual(waitData(wait.path))
  })

  it('brings a dashboard window forward on a click and tells it the path, or opens a new one', async () => {
    const postMessage = vi.fn()
    windows = [{ url: 'https://masc.example/dashboard/', focus: async () => ({ postMessage }) }]
    const close = vi.fn()
    await fire('notificationclick', { notification: { data: waitData('/work/inbox/ask-1'), close } })
    expect(close).toHaveBeenCalledOnce()
    expect(postMessage).toHaveBeenCalledWith({ kind: 'open-wait', path: '/work/inbox/ask-1' })
    expect(scope.clients.openWindow).not.toHaveBeenCalled()

    windows = [{ url: 'https://masc.example/dashboard/', focus: () => Promise.reject(new Error('not allowed')) }]
    await fire('notificationclick', { notification: { data: waitData('/work/inbox/ask-1'), close } })
    expect(scope.clients.openWindow).toHaveBeenCalledWith('/dashboard/#/work/inbox/ask-1')
  })

  describe('CSP-safe fetch bypass invariants', () => {
    it.each([
      ['API endpoint', `${ORIGIN}/api/v1/keepers`, {}],
      ['API SSE stream', `${ORIGIN}/api/v1/auth/events`, { headers: { Accept: 'text/event-stream' } }],
      ['GraphQL GET', `${ORIGIN}/graphql?op=Shell`, {}],
      ['GraphQL POST', `${ORIGIN}/graphql`, { method: 'POST' }],
      ['Auth session', `${ORIGIN}/auth/session`, {}],
      ['MCP endpoint', `${ORIGIN}/mcp`, {}],
      ['Shared artifact', `${ORIGIN}/shared/artifacts/art-1`, {}],
      ['Health readiness', `${ORIGIN}/health/ready`, {}],
      ['Any SSE request', `${ORIGIN}/dashboard/assets/index-AbCd1234.js`, { headers: { Accept: 'text/event-stream' } }],
      ['Dashboard HTML (non-navigate)', `${ORIGIN}/dashboard/`, { mode: 'same-origin' as RequestMode }],
      ['Dashboard index.html (non-navigate)', `${ORIGIN}/dashboard/index.html`, { mode: 'same-origin' as RequestMode }],
      ['Dashboard sw.js', `${ORIGIN}/dashboard/sw.js`, {}],
      ['Dashboard manifest', `${ORIGIN}/dashboard/manifest.webmanifest`, {}],
      ['Unhashed icon asset', `${ORIGIN}/dashboard/assets/icons/icon-192.png`, {}],
      ['Unhashed apple-touch-icon in icons/', `${ORIGIN}/dashboard/assets/icons/apple-touch-icon.png`, {}],
      ['Unhashed apple-touch-icon at assets root', `${ORIGIN}/dashboard/assets/apple-touch-icon.png`, {}],
      ['Unhashed static font in fonts/', `${ORIGIN}/dashboard/assets/fonts/JetBrainsMono-400-latin.woff2`, {}],
      ['Unhashed static font at assets root', `${ORIGIN}/dashboard/assets/JetBrainsMono-400-latin.woff2`, {}],
      ['Unhashed static font latinext at assets root', `${ORIGIN}/dashboard/assets/JetBrainsMono-400-latinext.woff2`, {}],
      ['An old chunk with a plausible suffix', `${ORIGIN}/dashboard/assets/old-AbCd1234.js`, {}],
      ['An unlisted font with a long name', `${ORIGIN}/dashboard/assets/inter-98765432.woff2`, {}],
      ['Unhashed script asset', `${ORIGIN}/dashboard/assets/app.js`, {}],
      ['HTML under assets/', `${ORIGIN}/dashboard/assets/page-AbCd1234.html`, {}],
      ['Hashed asset with query string', `${ORIGIN}/dashboard/assets/index-AbCd1234.js?token=abc`, {}],
      ['Hashed asset POST', `${ORIGIN}/dashboard/assets/index-AbCd1234.js`, { method: 'POST' }],
      ['Hashed asset DELETE', `${ORIGIN}/dashboard/assets/index-AbCd1234.js`, { method: 'DELETE' }],
      ['Hashed asset HEAD', `${ORIGIN}/dashboard/assets/index-AbCd1234.js`, { method: 'HEAD' }],
      ['Hashed asset direct navigate', `${ORIGIN}/dashboard/assets/index-AbCd1234.js`, { mode: 'navigate' as RequestMode }],
      ['Cross-origin hashed asset', 'https://cdn.other.example/dashboard/assets/index-AbCd1234.js', {}],
      ['Cross-origin navigate', 'https://other.example/dashboard/', { mode: 'navigate' as RequestMode }],
      ['Non-dashboard navigate', `${ORIGIN}/account`, { mode: 'navigate' as RequestMode }],
      ['Path traversal out of assets', `${ORIGIN}/dashboard/assets/../index.html`, { mode: 'same-origin' as RequestMode }],
    ])('bypasses %s without calling respondWith or touching CacheStorage', async (_label, url, opts) => {
      const mem = createMemoryCaches()
      vi.stubGlobal('caches', mem.storage)
      const fetchSpy = vi.fn()
      vi.stubGlobal('fetch', fetchSpy)

      const result = await fireFetch(makeRequest(url, opts))
      expect(result.intercepted).toBe(false)
      expect(mem.storage.open).not.toHaveBeenCalled()
      expect(fetchSpy).not.toHaveBeenCalled()
    })
  })

  describe('build asset Cache-First under /dashboard/assets/', () => {
    it.each(emitted)('serves %s Cache-First in masc-assets-<version> and caches via waitUntil only for ok basic responses', async (file) => {
      vi.stubGlobal('__MASC_SW_CACHE_VERSION__', 'build42')
      const mem = createMemoryCaches()
      vi.stubGlobal('caches', mem.storage)
      const assetUrl = `${ORIGIN}/dashboard/assets/${file}`
      const fetchSpy = vi.fn(async () => makeResponse(`body:${file}`, { status: 200, type: 'basic' }))
      vi.stubGlobal('fetch', fetchSpy)

      const first = await fireFetch(makeRequest(assetUrl))
      expect(first.intercepted).toBe(true)
      expect(first.waitUntilCount).toBe(1)
      expect(await first.response?.text()).toBe(`body:${file}`)
      expect(fetchSpy).toHaveBeenCalledTimes(1)
      expect(mem.buckets.has('masc-assets-build42')).toBe(true)
      expect(mem.buckets.get('masc-assets-build42')?.has(assetUrl)).toBe(true)

      // Second request hits CacheStorage without hitting the network.
      const second = await fireFetch(makeRequest(assetUrl))
      expect(second.intercepted).toBe(true)
      expect(second.waitUntilCount).toBe(0)
      expect(await second.response?.text()).toBe(`body:${file}`)
      expect(fetchSpy).toHaveBeenCalledTimes(1)
    })

    it('returns the first-fetch response immediately without waiting on cache.put', async () => {
      vi.stubGlobal('__MASC_SW_CACHE_VERSION__', 'build-nonblock')
      let releasePut!: () => void
      const putStarted = new Promise<void>((resolve) => {
        const put = vi.fn(() => {
          resolve()
          return new Promise<void>((done) => { releasePut = done })
        })
        vi.stubGlobal('caches', {
          open: vi.fn(async () => ({
            match: vi.fn(async () => undefined),
            put,
          })),
        })
      })
      vi.stubGlobal('fetch', vi.fn(async () => makeResponse('fast-body', { status: 200, type: 'basic' })))

      let responsePromise: Promise<Response> | null = null
      const pending: Promise<unknown>[] = []
      handlers.get('fetch')?.({
        request: makeRequest(`${ORIGIN}/dashboard/assets/index-AbCd1234.js`),
        respondWith: (p: Promise<Response>) => { responsePromise = p },
        waitUntil: (bg: Promise<unknown>) => { pending.push(bg) },
      })

      const res = await responsePromise!
      expect(await res.text()).toBe('fast-body')
      await putStarted
      expect(pending).toHaveLength(1)
      releasePut()
      await Promise.all(pending)
    })

    it.each([
      ['404 basic', { status: 404, type: 'basic' as ResponseType }],
      ['500 basic', { status: 500, type: 'basic' as ResponseType }],
      ['200 cors', { status: 200, type: 'cors' as ResponseType }],
      ['200 default', { status: 200, type: 'default' as ResponseType }],
      ['200 redirected basic (auth/login redirect)', { status: 200, type: 'basic' as ResponseType, redirected: true, headers: { 'Content-Type': 'application/javascript' } }],
      ['200 text/html fallback', { status: 200, type: 'basic' as ResponseType, headers: { 'Content-Type': 'text/html; charset=utf-8' } }],
      ['200 Cache-Control: no-store', { status: 200, type: 'basic' as ResponseType, headers: { 'Content-Type': 'application/javascript', 'Cache-Control': 'private, no-store' } }],
    ])('does not cache %s responses for build assets', async (_label, opts) => {
      vi.stubGlobal('__MASC_SW_CACHE_VERSION__', 'build99')
      const mem = createMemoryCaches()
      vi.stubGlobal('caches', mem.storage)
      const assetUrl = `${ORIGIN}/dashboard/assets/chunk-AbCd1234.js`
      const fetchSpy = vi.fn(async () => makeResponse('resp', opts))
      vi.stubGlobal('fetch', fetchSpy)

      const res = await fireFetch(makeRequest(assetUrl))
      expect(res.intercepted).toBe(true)
      expect(res.response?.status).toBe(opts.status)
      expect(mem.buckets.get('masc-assets-build99')?.size ?? 0).toBe(0)
    })

    it('falls back cleanly to network when CacheStorage throws', async () => {
      vi.stubGlobal('caches', { open: async () => { throw new Error('storage blocked') } })
      const fetchSpy = vi.fn(async () => makeResponse('live-js', { status: 200, type: 'basic' }))
      vi.stubGlobal('fetch', fetchSpy)

      const res = await fireFetch(makeRequest(`${ORIGIN}/dashboard/assets/index-AbCd1234.js`))
      expect(res.intercepted).toBe(true)
      expect(await res.response?.text()).toBe('live-js')
      expect(fetchSpy).toHaveBeenCalledTimes(1)
    })
  })

  describe('dashboard navigate Network-First and CSP-safe offline fallback', () => {
    it.each([
      `${ORIGIN}/dashboard/`,
      `${ORIGIN}/dashboard`,
      `${ORIGIN}/dashboard/keepers/alpha`,
    ])('serves live HTML Network-First for %s without ever writing HTML to CacheStorage', async (url) => {
      const mem = createMemoryCaches()
      vi.stubGlobal('caches', mem.storage)
      const liveHtml = '<html><head><meta property="csp-nonce" nonce="fresh-req-nonce"></head><body>ok</body></html>'
      const fetchSpy = vi.fn(async () => makeResponse(liveHtml, {
        status: 200,
        type: 'basic',
        headers: { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' },
      }))
      vi.stubGlobal('fetch', fetchSpy)

      const res = await fireFetch(makeRequest(url, { mode: 'navigate' }))
      expect(res.intercepted).toBe(true)
      expect(res.response?.status).toBe(200)
      expect(await res.response?.text()).toBe(liveHtml)
      expect(mem.storage.open).not.toHaveBeenCalled()
      expect(mem.buckets.size).toBe(0)
    })

    it('returns an inline 503 no-store offline fallback with zero CSP nonce and zero external URLs when fetch rejects', async () => {
      const mem = createMemoryCaches()
      vi.stubGlobal('caches', mem.storage)
      const fetchSpy = vi.fn(async () => { throw new TypeError('Failed to fetch') })
      vi.stubGlobal('fetch', fetchSpy)

      const res = await fireFetch(makeRequest(`${ORIGIN}/dashboard/lanes`, { mode: 'navigate' }))
      expect(res.intercepted).toBe(true)
      expect(res.response?.status).toBe(503)
      expect(res.response?.headers.get('cache-control')).toBe('no-store')
      expect(res.response?.headers.get('content-type')).toContain('text/html')

      const html = await res.response!.text()
      expect(html).not.toMatch(/csp-nonce/i)
      expect(html).not.toMatch(/\bnonce\s*=/i)
      expect(html).not.toMatch(/https?:\/\//i)
      expect(html).not.toContain('//')
      expect(html).toContain('/health/ready')
      expect(html).toContain('masc-offline-reload')
      expect(html).toContain('AbortController')
      expect(html).toContain('MIN_AUTO_RELOAD_MS')
      expect(mem.storage.open).not.toHaveBeenCalled()
      expect(mem.buckets.size).toBe(0)
    })
  })

  describe('activate selective cache eviction', () => {
    it('deletes only stale masc-assets-* caches and preserves push-language and unrelated caches', async () => {
      vi.stubGlobal('__MASC_SW_CACHE_VERSION__', 'v2-abcdef12')
      const mem = createMemoryCaches({
        'masc-assets-v1-00000000': { [`${ORIGIN}/dashboard/assets/old-12345678.js`]: makeResponse('old') },
        'masc-assets-dev': { [`${ORIGIN}/dashboard/assets/dev-12345678.js`]: makeResponse('dev') },
        'masc-assets-v2-abcdef12': { [`${ORIGIN}/dashboard/assets/new-12345678.js`]: makeResponse('new') },
        'masc.wait.language': { '/dashboard/push-language': new Response('ko') },
        'other-app-cache': { '/something': new Response('keep') },
      })
      vi.stubGlobal('caches', mem.storage)

      await fire('activate', {})

      expect(swModule.resolveAssetCacheName()).toBe('masc-assets-v2-abcdef12')
      expect(Array.from(mem.buckets.keys()).sort()).toEqual([
        'masc-assets-v2-abcdef12',
        'masc.wait.language',
        'other-app-cache',
      ])
      expect(scope.clients.claim).toHaveBeenCalledOnce()
    })
  })

  describe('caller-scoped cache isolation', () => {
    it.each([
      ['200 Cache-Control: private, max-age=60', { status: 200, type: 'basic' as ResponseType, headers: { 'Content-Type': 'application/javascript', 'Cache-Control': 'private, max-age=60' } }],
      ['200 Cache-Control: private, no-cache', { status: 200, type: 'basic' as ResponseType, headers: { 'Content-Type': 'application/javascript', 'Cache-Control': 'private, no-cache' } }],
    ])('never caches %s responses in CacheStorage', async (_label, opts) => {
      vi.stubGlobal('__MASC_SW_CACHE_VERSION__', 'build-private-check')
      const mem = createMemoryCaches()
      vi.stubGlobal('caches', mem.storage)
      const assetUrl = `${ORIGIN}/dashboard/assets/private-AbCd1234.js`
      const fetchSpy = vi.fn(async () => makeResponse('const secret = 1', opts))
      vi.stubGlobal('fetch', fetchSpy)

      const res = await fireFetch(makeRequest(assetUrl))
      expect(res.intercepted).toBe(true)
      expect(res.response?.status).toBe(200)
      expect(mem.buckets.get('masc-assets-build-private-check')?.size ?? 0).toBe(0)
    })

    it('bypasses authenticated API, GraphQL, Auth, MCP, and mounted workspace paths', () => {
      for (const path of [
        '/api/v1/dashboard/gate',
        '/graphql?query=%7Bplanning%7B__typename%7D%7D',
        '/auth/session',
        '/mcp',
        '/shared/read',
        '/health',
        '/ws/tenant-b/api/v1/dashboard/gate',
        '/ws/tenant-b/graphql?query=1',
      ]) {
        const req = makeRequest(`${ORIGIN}${path}`)
        expect(swModule.classifyFetchRequest(req, ORIGIN)).toBe('bypass')
      }
    })
  })
})
