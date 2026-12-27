// @vitest-environment jsdom
import { observerHeaders } from '../../../fixtures/observer/headers'
import { describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor } from '@testing-library/react'
import { observerConnected, startObserverStream } from '../../core/observer'
import { RoutedScreen } from '../../test-support/routed-screen'
import { KeeperPortraitCandleTab } from './keeper-portrait-candle-tab'
import { finishObserver, makeRosterKeeper, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('the painted memory scene', () => {
  setUpKeeperScreens()

  it('paints only an opened private memory scene and replaces it after a committed memory change', async () => {
    const keeper = makeRosterKeeper()
    const path = `/api/v1/keepers/${keeper.name}/memory-scenes/chapel`
    const first = 'a'.repeat(64)
    const next = 'b'.repeat(64)
    const reopened = 'e'.repeat(64)
    let captures = 0
    let moment = 1770000000000
    let revision = first
    const ready = new Set<string>()
    const writes: string[] = []
    const reads: string[] = []
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let finish!: () => void
    const waiting = new Promise<void>(resolve => { finish = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: ctrl => { observer = ctrl } }), { headers: observerHeaders })
      }
      const request = new URL(url, 'http://localhost')
      if (request.pathname !== path) return Response.json({})
      if (!request.searchParams.has('moment')) {
        expect(init?.method).not.toBe('POST')
        captures++
        if (captures === 2) { revision = reopened; moment++ }
      } else expect(request.searchParams.get('moment')).toBe(String(moment))
      const timing = { moment, source_revision: revision === first ? first : next, refresh_after_ms: 900000 }
      if (init?.method === 'POST') {
        const submitted = JSON.parse(String(init.body)).revision
        expect(new Headers(init.headers).get('x-masc-csrf-token')).toBe('csrf-keeper-admin')
        writes.push(submitted)
        if (submitted === next) await waiting
        ready.add(submitted)
        return Response.json({ state: 'ready', revision: submitted, ...timing })
      }
      reads.push(revision)
      return Response.json({ state: ready.has(revision) ? 'ready' : 'missing', revision, ...timing })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const props = { keeper, onMutated: vi.fn() }
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} ...${props} />`)
    const memoryCommit = () => observer.enqueue(new TextEncoder().encode('data: {"type":"keeper_memory_health"}\n\n'))
    try {
      expect(reads).toEqual([])
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      const image = await tab.findByRole('img', { name: `${keeper.name} · 예배당` })
      expect(image.getAttribute('src')).toBe(path + '/' + first + '/image?moment=' + moment)
      revision = next
      memoryCommit()
      await waitFor(() => expect(writes).toEqual([first, next]))
      expect(tab.queryByRole('img', { name: `${keeper.name} · 예배당` })).toBeNull()
      memoryCommit()
      await waitFor(() => expect(reads.filter(v => v === next).length).toBeGreaterThan(1))
      expect(writes).toEqual([first, next])
      finish()
      await waitFor(() => expect(tab.getByRole('img', { name: `${keeper.name} · 예배당` }).getAttribute('src'))
        .toBe(path + '/' + next + '/image?moment=' + moment))
      fireEvent.click(tab.getByRole('button', { name: '초상화' }))
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await tab.findByRole('link', { name: '장면 저장' })
      expect(writes).toEqual([first, next, reopened])
      expect(captures).toBe(2)
      const before = reads.length
      tab.rerender(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} ...${props} keeper=${makeRosterKeeper({
        ownership: { kind: 'person', ownerAccountId: 'someone-else' },
      })} />`)
      expect(tab.queryByRole('link', { name: '장면 저장' })).toBeNull()
      expect(tab.queryByRole('button', { name: '예배당' })).toBeNull()
      expect(reads).toHaveLength(before)
    } finally {
      finish()
      await finishObserver(observer, stream)
    }
  })

  it('turns the page at midnight while open and skips moments spent in a hidden tab', async () => {
    vi.useFakeTimers()
    const midnight = Date.UTC(2026, 0, 2)
    vi.setSystemTime(midnight - 1000)
    const keeper = makeRosterKeeper()
    const source = 'f'.repeat(64)
    const captured: number[] = []
    const writes: number[] = []
    const ready = new Set<number>()
    let finish!: () => void
    const waiting = new Promise<void>(resolve => { finish = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      const pin = url.searchParams.get('moment')
      if (pin === null) captured.push(Date.now())
      const moment = pin === null ? Date.now() : Number(pin)
      const revision = moment.toString(16).padStart(64, '0')
      if (init?.method === 'POST') {
        expect(pin).toBe(String(moment))
        expect(JSON.parse(String(init.body)).revision).toBe(revision)
        writes.push(moment)
        if (moment === midnight) await waiting
        ready.add(moment)
      }
      return Response.json({ state: ready.has(moment) ? 'ready' : 'missing', revision,
        moment, source_revision: source, refresh_after_ms: 900000 - Date.now() % 900000 })
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
    const image = () => tab.queryByRole('img', { name: `${keeper.name} · 예배당` })
    try {
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await flush(0)
      expect(image()?.getAttribute('src')).toContain('moment=' + (midnight - 1000))
      fireEvent.load(image()!)
      await flush(1000)
      expect(writes).toEqual([midnight - 1000, midnight])
      expect(image()?.getAttribute('src')).toContain('moment=' + (midnight - 1000))
      await act(async () => { finish() })
      await flush(0)
      expect(image()?.getAttribute('src')).toContain('moment=' + midnight)
      const hidden = vi.spyOn(document, 'hidden', 'get').mockReturnValue(true)
      fireEvent(document, new Event('visibilitychange'))
      await flush(1800000)
      expect(captured).toEqual([midnight - 1000, midnight])
      hidden.mockReturnValue(false)
      fireEvent(document, new Event('visibilitychange'))
      await flush(0)
      expect(writes).toEqual([midnight - 1000, midnight, midnight + 1800000])
      expect(image()?.getAttribute('src')).toContain('moment=' + (midnight + 1800000))
    } finally {
      finish()
      tab.unmount()
      vi.useRealTimers()
    }
  })

  it('lets the viewer retry when a competing painter leaves the same revision missing', async () => {
    vi.useFakeTimers()
    const keeper = makeRosterKeeper()
    const moment = Date.UTC(2026, 0, 2, 9, 0)
    const revision = 'a'.repeat(64)
    const metadata = { moment, revision, source_revision: 'b'.repeat(64), refresh_after_ms: 900000 }
    const writes: string[] = []
    const reads: (string | null)[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      const pin = url.searchParams.get('moment')
      if (init?.method === 'POST') {
        expect(pin).toBe(String(moment))
        writes.push(JSON.parse(String(init.body)).revision)
        if (writes.length === 1) return Response.json({ error: 'generation_in_progress' }, { status: 409 })
        return Response.json({ state: 'ready', ...metadata })
      }
      reads.push(pin)
      return Response.json({ state: 'missing', ...metadata })
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
    try {
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await flush(3000)
      const retry = tab.getByRole('button', { name: '다시 확인' })
      expect(reads).toEqual([null, String(moment)])
      expect(writes).toEqual([revision])
      expect(tab.queryByRole('link', { name: '장면 저장' })).toBeNull()
      fireEvent.click(retry)
      await flush(0)
      expect(writes).toEqual([revision, revision])
      expect(tab.getByRole('img', { name: `${keeper.name} · 예배당` }).getAttribute('src'))
        .toContain('/' + revision + '/image?moment=' + moment)
    } finally {
      tab.unmount()
      vi.useRealTimers()
    }
  })

  it('keeps a same-edition attempt across a hidden tab and waits for the viewer to retry', async () => {
    vi.useFakeTimers()
    const keeper = makeRosterKeeper()
    const moment = Date.UTC(2026, 0, 2, 9, 0)
    const revision = 'a'.repeat(64)
    const metadata = { moment, revision, source_revision: 'b'.repeat(64), refresh_after_ms: 900000 }
    const writes: string[] = []
    let answer!: () => void
    const answered = new Promise<void>(resolve => { answer = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      if (init?.method === 'POST') {
        writes.push(JSON.parse(String(init.body)).revision)
        if (writes.length === 1) {
          await answered
          return Response.json({ error: 'generation_in_progress' }, { status: 409 })
        }
        return Response.json({ state: 'ready', ...metadata })
      }
      return Response.json({ state: 'missing', ...metadata })
    }))
    const hidden = vi.spyOn(document, 'hidden', 'get').mockReturnValue(false)
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
    try {
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await flush(0)
      expect(writes).toEqual([revision])
      // The competing painter's 409 arrives while the tab is hidden; that
      // painter then leaves the same edition missing.
      hidden.mockReturnValue(true)
      fireEvent(document, new Event('visibilitychange'))
      await act(async () => { answer() })
      await flush(0)
      hidden.mockReturnValue(false)
      fireEvent(document, new Event('visibilitychange'))
      await flush(3000)
      expect(writes).toEqual([revision])
      fireEvent.click(tab.getByRole('button', { name: '다시 확인' }))
      await flush(0)
      expect(writes).toEqual([revision, revision])
      expect(tab.getByRole('img', { name: `${keeper.name} · 예배당` }).getAttribute('src'))
        .toContain('/' + revision + '/image?moment=' + moment)
    } finally {
      answer()
      hidden.mockRestore()
      tab.unmount()
      vi.useRealTimers()
    }
  })

  it('keeps the retry control of a settled refusal across a hidden tab', async () => {
    vi.useFakeTimers()
    const keeper = makeRosterKeeper()
    const moment = Date.UTC(2026, 0, 2, 9, 0)
    const revision = 'a'.repeat(64)
    const metadata = { moment, revision, source_revision: 'b'.repeat(64), refresh_after_ms: 900000 }
    const writes: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      if (init?.method === 'POST') {
        writes.push(JSON.parse(String(init.body)).revision)
        if (writes.length === 1) return Response.json({ error: 'provider_account_busy' }, { status: 503 })
        return Response.json({ state: 'ready', ...metadata })
      }
      return Response.json({ state: 'missing', ...metadata })
    }))
    const hidden = vi.spyOn(document, 'hidden', 'get').mockReturnValue(false)
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
    try {
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await flush(0)
      expect(writes).toEqual([revision])
      expect(tab.getByText('이미지 생성 계정이 사용 중입니다.')).toBeTruthy()
      hidden.mockReturnValue(true)
      fireEvent(document, new Event('visibilitychange'))
      await flush(0)
      hidden.mockReturnValue(false)
      fireEvent(document, new Event('visibilitychange'))
      await flush(3000)
      expect(writes).toEqual([revision])
      expect(tab.getByText('이미지 생성 계정이 사용 중입니다.')).toBeTruthy()
      fireEvent.click(tab.getByRole('button', { name: '다시 확인' }))
      await flush(0)
      expect(writes).toEqual([revision, revision])
      expect(tab.getByRole('img', { name: `${keeper.name} · 예배당` }).getAttribute('src'))
        .toContain('/' + revision + '/image?moment=' + moment)
    } finally {
      hidden.mockRestore()
      tab.unmount()
      vi.useRealTimers()
    }
  })

  it.each(['direct response', 'other client'])('presents a slow painting from %s before catching up to the next quarter', async answer => {
    vi.useFakeTimers()
    const quarter = Date.UTC(2026, 0, 2, 9, 15)
    const first = quarter - 1000
    vi.setSystemTime(first)
    const keeper = makeRosterKeeper()
    const writes: number[] = []
    const captures: number[] = []
    let finishPost!: () => void
    const waiting = new Promise<void>(resolve => { finishPost = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      const pin = url.searchParams.get('moment')
      const moment = pin === null ? Date.now() : Number(pin)
      if (pin === null) captures.push(moment)
      if (init?.method === 'POST') {
        writes.push(moment)
        if (moment === first) {
          await waiting
          if (answer === 'other client') return Response.json({ error: 'generation_in_progress' }, { status: 409 })
        }
      }
      return Response.json({ state: writes.includes(moment) ? 'ready' : 'missing',
        revision: moment.toString(16).padStart(64, '0'), moment, source_revision: 'f'.repeat(64),
        refresh_after_ms: Math.max(0, moment + 900000 - moment % 900000 - Date.now()) })
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
    try {
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await flush(0)
      await flush(1500)
      expect(captures).toEqual([first])
      await act(async () => { finishPost() })
      await flush(3000)
      const image = tab.getByRole('img', { name: `${keeper.name} · 예배당` })
      expect(image.getAttribute('src')).toContain('moment=' + first)
      await flush(1000)
      expect(writes).toEqual([first])
      fireEvent.load(image)
      await flush(1)
      expect(captures).toHaveLength(2)
      expect(captures[1]).toBeGreaterThan(quarter)
      expect(writes).toEqual(captures)
      expect(image.getAttribute('src')).toContain('moment=' + captures[1])
    } finally {
      finishPost()
      tab.unmount()
      vi.useRealTimers()
    }
  })

  it('recaptures a scene that crosses the quarter during its metadata read', async () => {
    const keeper = makeRosterKeeper()
    const moments: number[] = []
    const writes: string[] = []
    const source = 'c'.repeat(64)
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      if (!url.searchParams.has('moment')) moments.push(Date.UTC(2026, 0, 1) + moments.length)
      const moment = moments.at(-1)!
      if (init?.method === 'POST') writes.push(url.search)
      return Response.json({ state: writes.length ? 'ready' : 'missing', revision: source, source_revision: source,
        moment, refresh_after_ms: moments.length === 1 ? 0 : 899999 })
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    fireEvent.click(tab.getByRole('button', { name: '예배당' }))
    await tab.findByRole('link', { name: '장면 저장' })
    expect(moments).toHaveLength(2)
    expect(writes).toEqual(['?moment=' + moments[1]])
  })

  it.each(['generator_unavailable', 'personal_generator_unavailable'])(
    'clears the open scene while %s and captures the present when the model returns', async reason => {
      vi.useFakeTimers()
      const keeper = makeRosterKeeper()
      const revision = 'a'.repeat(64)
      let available = true
      let completed = true
      const reads: (string | null)[] = []
      const writes: string[] = []
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = new URL(String(input), 'http://localhost')
        if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
        const pin = url.searchParams.get('moment')
        if (init?.method === 'POST') {
          writes.push(String(pin))
          completed = true
        } else reads.push(pin)
        if (!available) return Response.json({ error: reason }, { status: 503 })
        return Response.json({ state: completed ? 'ready' : 'missing', revision, source_revision: revision,
          moment: Number(pin ?? Date.now()), refresh_after_ms: 1000 })
      }))
      const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
      const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
      try {
        fireEvent.click(tab.getByRole('button', { name: '예배당' }))
        await flush(0)
        const oldImage = tab.getByRole('img', { name: `${keeper.name} · 예배당` })
        fireEvent.load(oldImage)
        available = false
        fireEvent(window, new Event('focus'))
        await flush(0)
        expect(tab.getByText('이 Keeper가 사용할 수 있는 이미지 생성 모델이 없습니다.').getAttribute('role')).toBe('alert')
        expect(tab.queryByRole('link', { name: '장면 저장' })).toBeNull()
        expect(tab.container.querySelector('.kp-portrait-preview')).toBeNull()
        const observations = reads.length
        await flush(3000)
        expect(reads).toHaveLength(observations)
        expect(writes).toEqual([])
        available = true
        completed = false
        fireEvent(window, new Event('focus'))
        await flush(0)
        expect(reads.at(-1)).toBeNull()
        expect(writes).toEqual([String(Date.now())])
        expect(tab.getByRole('img', { name: `${keeper.name} · 예배당` }).getAttribute('src'))
          .toContain('moment=' + Date.now())
      } finally {
        tab.unmount()
        vi.useRealTimers()
      }
    })

  it('captures the next quarter after a configured model temporarily refuses dispatch', async () => {
    vi.useFakeTimers()
    const quarter = Date.UTC(2026, 0, 2, 9, 15)
    vi.setSystemTime(quarter - 1000)
    const keeper = makeRosterKeeper()
    const writes: number[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      const moment = Number(url.searchParams.get('moment') ?? Date.now())
      const post = init?.method === 'POST'
      if (post) {
        writes.push(moment)
        if (writes.length === 1) return Response.json({ error: 'generator_temporarily_unavailable' }, { status: 503 })
      }
      return Response.json({ state: post ? 'ready' : 'missing', revision: moment.toString(16).padStart(64, '0'),
        moment, source_revision: 'f'.repeat(64), refresh_after_ms: 900000 - moment % 900000 })
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
    try {
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await flush(999)
      expect(tab.getByText('이미지 생성 모델이 잠시 요청을 받을 수 없습니다.').getAttribute('role')).toBe('alert')
      expect(writes).toEqual([quarter - 1000])
      await flush(1)
      expect(writes).toEqual([quarter - 1000, quarter])
      expect(tab.getByRole('img', { name: `${keeper.name} · 예배당` }).getAttribute('src')).toContain('moment=' + quarter)
    } finally {
      tab.unmount()
      vi.useRealTimers()
    }
  })

  it.each([
    ['network failure', 'ready'], ['network failure', 'missing'],
    ['truncated body', 'ready'], ['truncated body', 'missing'],
    ['wrong moment', 'ready'], ['wrong moment', 'missing'],
  ] as const)('checks the pinned draw after %s when metadata is %s', async (receipt, state) => {
    const keeper = makeRosterKeeper()
    const path = `/api/v1/keepers/${keeper.name}/memory-scenes/chapel`
    const revision = 'a'.repeat(64)
    const moment = 1770000000000
    const reads: (string | null)[] = []
    const writes: (string | null)[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname !== path) return Response.json({})
      const pin = url.searchParams.get('moment')
      if (init?.method === 'POST') {
        writes.push(pin)
        if (receipt === 'truncated body') {
          return new Response('{"state":', { status: 200, headers: { 'Content-Type': 'application/json' } })
        }
        if (receipt === 'wrong moment') {
          return Response.json({ state: 'ready', revision, source_revision: revision, moment: moment + 1, refresh_after_ms: 900000 })
        }
        throw new TypeError('The draw response was lost')
      }
      reads.push(pin)
      return Response.json({ state: writes.length === 0 ? 'missing' : state, revision,
        source_revision: revision, moment, refresh_after_ms: 900000 })
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    fireEvent.click(tab.getByRole('button', { name: '예배당' }))
    await waitFor(() => expect(reads).toEqual([null, String(moment)]))
    if (state === 'ready') {
      expect((await tab.findByRole('img', { name: `${keeper.name} · 예배당` })).getAttribute('src'))
        .toBe(`${path}/${revision}/image?moment=${moment}`)
    } else {
      fireEvent.click(await tab.findByRole('button', { name: '다시 확인' }))
      await waitFor(() => expect(reads).toEqual([null, String(moment), String(moment)]))
      await tab.findByText('이미 요청한 그림의 생성 결과를 아직 확인할 수 없습니다.')
    }
    expect(writes).toEqual([String(moment)])
  })

  it('keeps empty or uncertain memory scenes from dispatching a drawing on refresh', async () => {
    const keeper = makeRosterKeeper()
    const revision = 'c'.repeat(64)
    let metadata: object = { state: 'empty' }
    const writes: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (!url.includes('/memory-scenes/')) return Response.json({})
      if (init?.method === 'POST') {
        writes.push(url)
        return Response.json({ error: 'generator_unavailable' }, { status: 503 })
      }
      return Response.json(metadata)
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    fireEvent.click(tab.getByRole('button', { name: '일식' }))
    await tab.findByText('장면에 담을 기억이 아직 없습니다.')
    const timing = { moment: 1770000000000, source_revision: revision, refresh_after_ms: 900000 }
    metadata = { state: 'outcome_unknown', revision, ...timing }
    fireEvent(window, new Event('focus'))
    fireEvent.click(await tab.findByRole('button', { name: '다시 확인' }))
    await tab.findByText('이미 요청한 그림의 생성 결과를 아직 확인할 수 없습니다.')
    expect(writes).toEqual([])
    metadata = { state: 'missing', revision: 'd'.repeat(64), ...timing }
    fireEvent(window, new Event('focus'))
    await tab.findByText('이 Keeper가 사용할 수 있는 이미지 생성 모델이 없습니다.')
    expect(writes).toHaveLength(1)
  })
})
