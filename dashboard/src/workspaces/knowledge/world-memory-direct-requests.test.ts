// @vitest-environment jsdom

import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { initUserPrefs, updateUserPrefs, userPrefs } from '../../lib/user-prefs'
import { makeSignedInSession } from '../../test-support/auth-session'
import { WorldMemoryDirectRequestComparison, WorldMemoryDirectRequests, type DirectRequestAccess } from './world-memory-direct-requests'

function json(value: unknown, status = 200) {
  return new Response(JSON.stringify(value), { status, headers: { 'Content-Type': 'application/json' } })
}

function request(operationId: string, state: string, day: string) {
  const created = Date.parse(day) / 1000
  return { operation_id: operationId, created_at: created, state,
    settled_at: state === 'Queued' || state === 'Running' ? null : created + 20,
    private_message: 'private body must not render' }
}

function response(receiver: string, peer: string, requests: readonly unknown[] = [], nextCursor: string | null = null) {
  return json({ schema: 'masc.keeper_direct_requests.v1', receiver, peer, requests, next_cursor: nextCursor })
}

function indexing(receiver = 'bert', peer = 'atlas', status = 202) {
  return json({ schema: 'masc.keeper_direct_request_indexing.v1', receiver, peer }, status)
}

function history(access: DirectRequestAccess = 'available', refreshVersion = 0) {
  return html`<${WorldMemoryDirectRequests} pair=${['atlas', 'bert']} access=${access} refreshVersion=${refreshVersion} />`
}

describe('World Memory Keeper-to-Keeper direct requests', () => {
  beforeEach(() => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()
  })

  afterEach(() => {
    vi.useRealTimers()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('updates direct request dates when the UI language changes without reading the requests again', async () => {
    const previous = userPrefs.peek().language
    const disposePrefs = initUserPrefs()
    const iso = '2026-12-02T18:00:00.000Z'
    const label = (language: string) => new Intl.DateTimeFormat(language, {
      year: 'numeric', month: 'short', day: 'numeric', weekday: 'short',
    }).format(new Date(iso))
    const fetchMock = vi.fn<typeof fetch>(async () => response('bert', 'atlas', [request('one', 'Succeeded', iso)]))
    vi.stubGlobal('fetch', fetchMock)
    try {
      updateUserPrefs({ language: 'ko' })
      const view = render(history())
      const list = await view.findByRole('list', { name: '직접 요청 기록' })
      const heading = within(list).getByRole('heading', { name: label('ko') })
      const reads = fetchMock.mock.calls.length
      await act(() => { updateUserPrefs({ language: 'en' }) })
      expect(within(list).getByRole('heading', { name: label('en') })).toBe(heading)
      expect(list.querySelector('time')?.dateTime).toBe(iso)
      expect(fetchMock).toHaveBeenCalledTimes(reads)
    } finally {
      updateUserPrefs({ language: previous })
      disposePrefs()
    }
  })

  it('pages the active direction with the opaque cursor, keeps server order and renders only state and dates', async () => {
    const now = '2026-12-02T00:00:00.000Z'
    const prior = '2026-12-01T23:00:00.000Z'
    const cursor = 'c/+==& example'
    let olderPageSettled = false
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = new URL(String(input), location.origin)
      if (url.pathname.endsWith('/atlas/chat/direct-requests')) {
        expect(url.searchParams.get('peer')).toBe('bert')
        return response('atlas', 'bert')
      }
      expect(url.pathname).toBe('/api/v1/keepers/bert/chat/direct-requests')
      expect(url.searchParams.get('peer')).toBe('atlas')
      if (url.searchParams.has('cursor')) {
        expect(url.searchParams.get('cursor')).toBe(cursor)
        return response('bert', 'atlas', [request('earlier', olderPageSettled ? 'Cancelled' : 'Running', '2026-11-30T20:00:00.000Z')])
      }
      return response('bert', 'atlas', [request('recent', 'Queued', now), request('older', 'Succeeded', prior)], cursor)
    })
    vi.stubGlobal('fetch', fetchMock)
    const view = render(history())
    const initial = await view.findByRole('list', { name: '직접 요청 기록' })
    const [recent, older] = within(initial).getAllByRole('listitem')
    expect(recent!.querySelector('time')?.dateTime).toBe(now)
    expect(recent!.textContent).toContain('아직 종료되지 않음')
    expect(older!.querySelectorAll('time')[2]?.dateTime).toBe('2026-12-01T23:00:20.000Z')
    expect(initial.textContent).not.toContain('private body')
    const details = older!.querySelector('details')!
    expect(details.open).toBe(false)
    fireEvent.click(details.querySelector('summary')!)
    expect(details.open).toBe(true)
    expect(details.querySelector('code')?.textContent).toBe('older')
    expect(fetchMock.mock.calls.every(([, init]) => init?.cache === 'no-store')).toBe(true)

    const next = view.getByRole('button', { name: '더 이전' })
    next.focus()
    fireEvent.click(next)
    await view.findByText('처리 중')
    expect(document.activeElement).toBe(next)
    expect(view.queryByText('완료')).toBeNull()
    const earlier = view.getByRole('listitem').querySelector('details')!
    fireEvent.click(earlier.querySelector('summary')!)
    expect(earlier.open).toBe(true)

    olderPageSettled = true
    view.rerender(history('available', 1))
    await view.findByText('취소됨')
    expect(fetchMock).toHaveBeenCalledTimes(3)
    expect(new URL(String(fetchMock.mock.calls[2]?.[0]), location.origin).searchParams.get('cursor')).toBe(cursor)
    expect(earlier.isConnected && earlier.open).toBe(true)
    expect(earlier.querySelector('code')?.textContent).toBe('earlier')
    expect(earlier.querySelectorAll('time')[2]?.dateTime).toBe('2026-11-30T20:00:20.000Z')
    expect(document.activeElement).toBe(next)

    const back = view.getByRole('button', { name: '더 최근' })
    back.focus()
    fireEvent.click(back)
    await view.findByText('완료')
    expect(document.activeElement).toBe(back)

    fireEvent.click(view.getByRole('button', { name: 'bert에서 atlas(으)로 보낸 요청' }))
    await view.findByText('이 방향으로 기록된 직접 요청이 없습니다.')
    expect(view.queryByText('완료')).toBeNull()
    expect(fetchMock).toHaveBeenCalledTimes(5)
  })

  it('discards the previous direction on permission failure and on late responses', async () => {
    let finish!: (value: Response) => void
    const previous = new Promise<Response>(resolve => { finish = resolve })
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = new URL(String(input), location.origin)
      if (url.pathname.endsWith('/bert/chat/direct-requests')) return previous
      if (url.pathname.endsWith('/atlas/chat/direct-requests')) return json({ message: 'private' }, 403)
      return json({})
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(history())
    await vi.waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1))
    expect(view.getByRole('status').textContent).toContain('불러오는 중')
    fireEvent.click(view.getByRole('button', { name: 'bert에서 atlas(으)로 보낸 요청' }))
    await view.findByText('두 Keeper의 비공개 요청 기록을 함께 열람할 권한이 없습니다.')
    finish(response('bert', 'atlas', [request('too-late', 'Succeeded', '2026-12-02T00:00:00Z')]))
    await previous
    expect(view.queryByRole('list')).toBeNull()
    expect(view.queryByText('이 방향으로 기록된 직접 요청이 없습니다.')).toBeNull()
    expect(fetchMock.mock.calls[0]?.[1]?.signal?.aborted).toBe(true)
  })

  it('retains the open addressed receipt through repeated 202s and clears the indexing notice when it settles', async () => {
    vi.useFakeTimers({ toFake: ['performance', 'setTimeout', 'clearTimeout'] })
    const cursor = 'older/+ opaque'
    let priorReads = 0
    const prior = '2026-11-30T20:00:00.000Z'
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const target = new URL(String(input), location.origin)
      if (target.searchParams.get('cursor') !== cursor) return response('bert', 'atlas', [], cursor)
      priorReads += 1
      return priorReads >= 2 && priorReads <= 6 ? indexing() :
        response('bert', 'atlas', [request('same-operation', priorReads === 1 ? 'Running' : 'Cancelled', prior)])
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(history())
    const older = await view.findByRole('button', { name: '더 이전' })
    fireEvent.click(older)
    await view.findByText('처리 중')
    const receipt = view.getByRole('listitem').querySelector('details')!
    const summary = receipt.querySelector('summary')!
    summary.focus()
    fireEvent.click(summary)
    view.rerender(history('available', 1))
    await view.findByText('직접 요청 기록을 준비하고 있습니다.')
    expect(view.getByText('마지막으로 불러온 기록을 표시하고 있습니다.')).toBeDefined()
    expect(view.getByRole('group', { name: '직접 요청 기록 결과' }).getAttribute('aria-busy')).toBe('true')
    expect(older.isConnected && receipt.isConnected && receipt.open).toBe(true)
    expect(document.activeElement).toBe(summary)

    for (const [index, backoff] of [250, 500, 1_000, 2_000, 2_000].entries()) {
      await vi.advanceTimersByTimeAsync(backoff - 1)
      expect(priorReads).toBe(index + 2)
      expect(document.activeElement).toBe(summary)
      await vi.advanceTimersByTimeAsync(1)
      expect(priorReads).toBe(index + 3)
    }
    await view.findByText('취소됨')
    expect(view.queryByText('직접 요청 기록을 준비하고 있습니다.')).toBeNull()
    expect(receipt.isConnected && receipt.open).toBe(true)
    expect(document.activeElement).toBe(summary)
    expect(receipt.querySelectorAll('time')[2]?.dateTime).toBe('2026-11-30T20:00:20.000Z')
    expect(fetchMock.mock.calls.map(([input]) => new URL(String(input), location.origin).searchParams.get('cursor')))
      .toEqual([null, ...Array.from({ length: 7 }, () => cursor)])
    await vi.advanceTimersByTimeAsync(4_000)
    expect(fetchMock).toHaveBeenCalledTimes(8)
  })

  it('pauses an accepted read when hidden and distinguishes authoritative empty history', async () => {
    vi.useFakeTimers({ toFake: ['performance', 'setTimeout', 'clearTimeout'] })
    const visibility = vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible')
    const fetchMock = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(indexing())
      .mockResolvedValue(response('bert', 'atlas'))
    vi.stubGlobal('fetch', fetchMock)
    const view = render(history())
    await view.findByText('준비되면 자동으로 표시됩니다.')
    visibility.mockReturnValue('hidden')
    document.dispatchEvent(new Event('visibilitychange'))
    await vi.advanceTimersByTimeAsync(6_000)
    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(view.queryByText('이 방향으로 기록된 직접 요청이 없습니다.')).toBeNull()
    visibility.mockReturnValue('visible')
    document.dispatchEvent(new Event('visibilitychange'))
    await vi.advanceTimersByTimeAsync(0)
    await view.findByText('이 방향으로 기록된 직접 요청이 없습니다.')
    expect(view.queryByText('직접 요청 기록을 준비하고 있습니다.')).toBeNull()
    expect(fetchMock).toHaveBeenCalledTimes(2)
  })

  it('clears an open receipt and stops polling when access changes to forbidden', async () => {
    vi.useFakeTimers({ toFake: ['performance', 'setTimeout', 'clearTimeout'] })
    const readRequests = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(response('bert', 'atlas', [request('revoked', 'Running', '2026-12-02T00:00:00Z')]))
      .mockResolvedValueOnce(indexing())
      .mockResolvedValue(json({ error: 'Forbidden' }, 403))
    vi.stubGlobal('fetch', vi.fn<typeof fetch>((input, init) => {
      if (String(input).endsWith('/api/v1/auth/whoami')) {
        return Promise.resolve(json({
          principal: { kind: 'human', id: 'acct-admin-1' },
          role: 'admin',
        }))
      }
      return readRequests(input, init)
    }))
    const view = render(history())
    const receipt = (await view.findByRole('listitem')).querySelector('details')!
    const summary = receipt.querySelector('summary')!
    summary.focus()
    fireEvent.click(summary)
    view.rerender(history('available', 1))
    await view.findByText('직접 요청 기록을 준비하고 있습니다.')
    await vi.advanceTimersByTimeAsync(250)
    await view.findByText('두 Keeper의 비공개 요청 기록을 함께 열람할 권한이 없습니다.')
    expect(document.activeElement).toBe(view.getByRole('group', { name: '직접 요청 기록 결과' }))
    expect(receipt.isConnected).toBe(false)
    expect(view.queryByText('직접 요청 기록을 준비하고 있습니다.')).toBeNull()
    await vi.advanceTimersByTimeAsync(6_000)
    expect(readRequests).toHaveBeenCalledTimes(3)
  })

  it('cancels an indexing retry when the private view becomes unavailable', async () => {
    vi.useFakeTimers({ toFake: ['performance', 'setTimeout', 'clearTimeout'] })
    const fetchMock = vi.fn<typeof fetch>().mockResolvedValue(indexing())
    vi.stubGlobal('fetch', fetchMock)
    const view = render(history())
    await view.findByText('직접 요청 기록을 준비하고 있습니다.')
    view.rerender(history('shared'))
    await view.findByText('공유 조회 세션에서는 직접 요청 기록을 열 수 없습니다.')
    bumpSessionEpoch()
    await vi.advanceTimersByTimeAsync(6_000)
    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(view.queryByText('직접 요청 기록을 준비하고 있습니다.')).toBeNull()
  })

  it('discards an in-flight indexing response after the account epoch changes', async () => {
    vi.useFakeTimers({ toFake: ['performance', 'setTimeout', 'clearTimeout'] })
    let complete!: (reply: Response) => void
    const priorAccountPoll = new Promise<Response>((resolve) => { complete = resolve })
    const fetchMock = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(indexing())
      .mockImplementationOnce(() => priorAccountPoll)
      .mockResolvedValue(response('bert', 'atlas'))
    vi.stubGlobal('fetch', fetchMock)
    const view = render(history())
    await view.findByText('직접 요청 기록을 준비하고 있습니다.')
    await vi.advanceTimersByTimeAsync(250)
    expect(fetchMock).toHaveBeenCalledTimes(2)

    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'replacement-account' })
    bumpSessionEpoch()
    view.rerender(history())
    await view.findByText('이 방향으로 기록된 직접 요청이 없습니다.')
    expect(fetchMock.mock.calls[1]?.[1]?.signal?.aborted).toBe(true)
    complete(indexing())
    await priorAccountPoll
    await vi.advanceTimersByTimeAsync(6_000)
    expect(fetchMock).toHaveBeenCalledTimes(3)
    expect(view.queryByText('직접 요청 기록을 준비하고 있습니다.')).toBeNull()
  })

  it.each([
    ['nonmatching receiver', () => indexing('another-keeper')],
    ['nonmatching peer', () => indexing('bert', 'another-keeper')],
    ['indexing on HTTP 200', () => indexing('bert', 'atlas', 200)],
    ['page on HTTP 202', () => json({ schema: 'masc.keeper_direct_requests.v1', receiver: 'bert', peer: 'atlas', requests: [], next_cursor: null }, 202)],
  ])('rejects %s without polling', async (_case, wire) => {
    vi.useFakeTimers({ toFake: ['performance', 'setTimeout', 'clearTimeout'] })
    const fetchMock = vi.fn<typeof fetch>().mockImplementation(async () => wire())
    vi.stubGlobal('fetch', fetchMock)
    const view = render(history())
    await view.findByText('서버의 요청 기록 형식을 확인할 수 없습니다.')
    await vi.advanceTimersByTimeAsync(6_000)
    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(view.queryByText('직접 요청 기록을 준비하고 있습니다.')).toBeNull()
  })

  it('keeps denied shared sessions off the private route and treats incompatible data as errors', async () => {
    const fetchMock = vi.fn<typeof fetch>(async () => response('atlas', 'bert', [request('wrong', 'Queued', '2026-12-01T00:00:00Z')]))
    vi.stubGlobal('fetch', fetchMock)
    const view = render(history('shared'))
    expect(view.getByRole('status').textContent).toContain('공유 조회 세션')
    expect(fetchMock).not.toHaveBeenCalled()
    view.rerender(history())
    await view.findByText('서버의 요청 기록 형식을 확인할 수 없습니다.')
    expect(view.queryByRole('list')).toBeNull()
  })

  it('leaves the pair that is open when the Keeper names cannot be read again for a moment', async () => {
    let peers = () => json({ schema: 'masc.keeper_direct_request_peers.v1', keepers: ['atlas', 'bert'] })
    let peerReads = 0
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input) => {
      if (String(input).includes('direct-request-peers')) {
        peerReads += 1
        return peers()
      }
      return response('bert', 'atlas', [request('one', 'Succeeded', '2026-12-02T00:00:00.000Z')])
    }))
    const comparison = (refreshVersion: number) => html`<${WorldMemoryDirectRequestComparison}
      access="available" pair=${['atlas', 'bert']} onChange=${vi.fn()} refreshVersion=${refreshVersion} />`
    const view = render(comparison(0))
    const open = await view.findByRole('list', { name: '직접 요청 기록' })

    peers = () => json({ error: 'busy' }, 503)
    view.rerender(comparison(1))
    await waitFor(() => expect(peerReads).toBe(2))
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })
    expect(open.isConnected).toBe(true)

    peers = () => json({ error: 'not yours' }, 403)
    view.rerender(comparison(2))
    await waitFor(() => expect(open.isConnected).toBe(false))
  })

  it('gives a server failure a retry and keeps 404 distinct from empty records', async () => {
    let attempts = 0
    const fetchMock = vi.fn<typeof fetch>(async () => ++attempts === 1
      ? json({ error: 'unavailable' }, 503)
      : json({ error: 'route missing' }, 404))
    vi.stubGlobal('fetch', fetchMock)
    const view = render(history())
    await view.findByText('직접 요청 기록을 불러오지 못했습니다.')
    const retry = view.getByRole('button', { name: '다시 불러오기' })
    retry.focus()
    fireEvent.click(retry)
    await view.findByText('이 서버에서 직접 요청 기록을 열 수 없습니다.')
    expect(view.queryByText('이 방향으로 기록된 직접 요청이 없습니다.')).toBeNull()
    expect(document.activeElement).toBe(view.getByRole('group', { name: '직접 요청 기록 결과' }))
    expect(fetchMock).toHaveBeenCalledTimes(2)
  })
})
