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

const scope = {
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

const pushText = (value: unknown) => ({ data: { text: () => JSON.stringify(value) } })
const wait = { source: 'asks', path: '/work/inbox/ask-1', title: 'Question from keeper-a', body: 'Which way?' }
const waitData = (path: string) => ({ kind: 'wait', source: 'asks', path })

beforeAll(async () => {
  vi.stubGlobal('self', scope)
  await import('./service-worker')
})

beforeEach(() => {
  vi.stubGlobal('navigator', { locks: browserLocks() })
  vi.stubGlobal('caches', undefined)
  notices.length = 0
  shown.length = 0
  windows = []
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
})
