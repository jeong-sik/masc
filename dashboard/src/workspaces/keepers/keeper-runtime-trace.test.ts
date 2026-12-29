import { html } from '../../lib/html'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { currentSessionEpoch } from '../../core/auth'
import { KeeperRuntimeTrace } from './keeper-runtime-trace'

const response = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { 'Content-Type': 'application/json' },
})
const page = (turn: number, events: string[], older: string | null) => ({
  keeper: 'reader', trace_id: 'run', turn_id: turn, health: 'partial', older_cursor: older,
  manifest_rows: events.map(event => ({ keeper_name: 'reader', trace_id: 'run', keeper_turn_id: turn,
    ts: '2026-12-04', event, status: 'ok' })),
})
const pane = (turn: number) => html`<${KeeperRuntimeTrace} keeper="reader" trace="run" turn=${turn} epoch=${currentSessionEpoch()} />`
const params = (input: RequestInfo | URL) => new URL(String(input), 'http://fixture.invalid').searchParams

afterEach(() => { cleanup(); vi.unstubAllGlobals() })

describe('retained runtime trace', () => {
  it('opens older pages through an empty window and can revisit newer snapshot pages', async () => {
    const requests: (string | null)[] = []
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const cursor = params(input).get('cursor')
      requests.push(cursor)
      return response(cursor === null ? page(7, [], 'first/offset')
        : cursor === 'first/offset' ? page(7, ['end'], 'next') : page(7, ['start'], null))
    })
    const view = render(pane(7))
    await view.findByText(/이 구간에는/)
    fireEvent.click(view.getByRole('button', { name: '이전 기록' }))
    await view.findByText(/· end ·/)
    fireEvent.click(view.getByRole('button', { name: '이전 기록' }))
    await view.findByText(/· start ·/)
    expect((view.getByRole('button', { name: '이전 기록' }) as HTMLButtonElement).disabled).toBe(true)
    fireEvent.click(view.getByRole('button', { name: '다음 기록' }))
    await view.findByText(/· end ·/)
    expect(requests).toEqual([null, 'first/offset', 'next'])
  })

  it('drops a rotated history and restarts at the latest page', async () => {
    let latest = 0
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) =>
      params(input).has('cursor') ? response({ error_kind: 'runtime_trace_changed' }, 409)
        : response(page(7, [++latest === 1 ? 'end' : 'new-end'], 'old')))
    const view = render(pane(7))
    await view.findByText(/· end ·/)
    fireEvent.click(view.getByRole('button', { name: '이전 기록' }))
    fireEvent.click(await view.findByRole('button', { name: '최신 기록 열기' }))
    await view.findByText(/· new-end ·/)
    expect((view.getByRole('button', { name: '다음 기록' }) as HTMLButtonElement).disabled).toBe(true)
  })

  it('aborts a pending page on turn change and discards its late answer', async () => {
    let late: ((r: Response) => void) | undefined
    let signal: AbortSignal | null = null
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const query = params(input)
      if (query.has('cursor')) {
        signal = init?.signal ?? null
        return new Promise<Response>(resolve => { late = resolve })
      }
      const turn = Number(query.get('turn_id'))
      return response(page(turn, [`turn-${turn}`], 'old'))
    })
    const view = render(pane(7))
    await view.findByText(/· turn-7 ·/)
    fireEvent.click(view.getByRole('button', { name: '이전 기록' }))
    await waitFor(() => expect(late).toBeDefined())
    view.rerender(pane(8))
    await view.findByText(/· turn-8 ·/)
    await waitFor(() => expect(signal?.aborted).toBe(true))
    await act(async () => { late?.(response(page(7, ['stale-7'], null))) })
    expect(view.queryByText(/stale-7/)).toBeNull()
    late = undefined
    fireEvent.click(view.getByRole('button', { name: '이전 기록' }))
    await waitFor(() => expect(late).toBeDefined())
    view.unmount()
    await waitFor(() => expect(signal?.aborted).toBe(true))
  })

  it('rejects rows from a different turn', async () => {
    vi.stubGlobal('fetch', async () => response({ ...page(7, [], null), manifest_rows: page(9, ['wrong'], null).manifest_rows }))
    const view = render(pane(7))
    const alert = await view.findByRole('alert')
    const retryBtn = view.getByRole('button', { name: '다시 시도' })
    expect(alert.contains(retryBtn)).toBe(false)
    expect(view.queryByText(/· wrong ·/)).toBeNull()
  })
})
