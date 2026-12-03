// @vitest-environment jsdom

import { fireEvent, render, within } from '@testing-library/preact'
import { html } from 'htm/preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { WorldMemoryDirectRequests, type DirectRequestAccess } from './world-memory-direct-requests'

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

function history(access: DirectRequestAccess = 'available', refreshVersion = 0) {
  return html`<${WorldMemoryDirectRequests} pair=${['atlas', 'bert']} access=${access} refreshVersion=${refreshVersion} />`
}

describe('World Memory Keeper-to-Keeper direct requests', () => {
  beforeEach(() => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()
  })

  afterEach(() => vi.unstubAllGlobals())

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
