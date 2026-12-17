import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import * as observer from '../../core/observer'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { KeeperForks } from './keeper-forks'
import { decodeKeeperForks, type KeeperFork, type ForkSnapshot } from './keeper-forks-api'
import { spans } from './keeper-fork-timeline'

const operator = { kind: 'operator' } as const
const base: KeeperFork = {
  ticket: '9223372036854775807', fork_id: 'a'.repeat(64), sequence: '31', phase: 'joined',
  kind: 'thought', task_id: 'outline', installation: null, ask_id: null, station_state: null,
  result: 'proposed', held: false, created_at: 1, claim_count: 1, first_claim_at: 2,
  last_claim_at: 2, last_returned_at: null, settled_at: 5, joined_at: 6, last_handoff_error_at: null,
  created_to_first_claim_s: 1, last_claim_to_settlement_s: 3, handoff_s: 1,
  retained_draft_usage: { input_tokens: 0, output_tokens: null }, current_trace: true,
  observed_turns: 0, latest_opening: null,
}

function page(overrides: Partial<ForkSnapshot> = {}): ForkSnapshot {
  return {
    schema: 'masc.keeper-forks.dashboard.v1', keeper: 'vesper', enrollment: 'enabled', journal: 'present',
    configured_slots: 2, view: 'recent', sampled_at: 12, first_waiting_at: null, turn_log: 'tail',
    outstanding: { total: 0, awaiting_snapshot: 0, waiting: 0, occupied: 0, held_destinations: 0, awaiting_handoff: 0 },
    rows: [base], next_before: null, ...overrides,
  }
}

function response(snapshot: unknown, status = 200, instance = 'scope-one') {
  return new Response(JSON.stringify(snapshot), { status, headers: { 'content-type': 'application/json', 'x-masc-sse-instance-id': instance } })
}

function show(keeper = 'vesper') {
  return html`<${KeeperForks} keeper=${keeper} ownership=${operator} />`
}

beforeEach(() => {
  resetAuthStateForTests()
  observer.resetObserverStateForTests()
  bumpSessionEpoch()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  observer.resetObserverStateForTests()
})

describe('Keeper Fork evidence', () => {
  it('refuses cross-scope answers, repeated tickets, fabricated openings and cursor loops', () => {
    for (const raw of [
      page({ keeper: 'other' }), page({ view: 'outstanding' }), page({ rows: [base, base] }),
      page({ rows: [{ ...base, observed_turns: 1 }] }), page({ next_before: '23' }),
      page({ rows: [{ ...base, ticket: '9223372036854775808' }] }),
      { ...page(), context: 'unprojected' },
    ]) expect(() => decodeKeeperForks(raw, 'vesper', 'recent', null)).toThrow()
    expect(() => decodeKeeperForks(page(), 'vesper', 'recent', base.ticket)).toThrow()
  })

  it('distinguishes transcript handoff from parent turns across mixed pages', async () => {
    const slack: KeeperFork = { ...base, kind: 'slack', task_id: null, result: 'applied' }
    // An unknown send frees its room, so a channel reply is never held.
    const discord: KeeperFork = {
      ...slack, kind: 'discord', fork_id: 'c'.repeat(64), ticket: '9', result: 'uncertain',
    }
    const returned: KeeperFork = { ...slack, fork_id: 'e'.repeat(64), ticket: '8', result: 'handed_back' }
    for (const invalid of [
      { ...slack, result: 'proposed' as const }, { ...slack, result: 'failed' as const },
      { ...discord, held: true }, { ...slack, held: true },
      { ...base, result: 'handed_back' as const },
      { ...discord, installation: 'station' },
      { ...slack, observed_turns: 1, latest_opening: { turn: '1', at: 7 } },
    ]) expect(() => decodeKeeperForks(page({ rows: [invalid] }), 'vesper', 'recent', null)).toThrow()
    vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(response(page({
      rows: [slack, discord, returned, { ...base, ticket: '6', fork_id: 'd'.repeat(64) }],
    }))))
    const view = render(show())
    const slackRow = await view.findByRole('button', { name: /#9223372036854775807/ })
    expect(slackRow.textContent).toContain('방에 답함')
    const details = () => view.getByRole('complementary').textContent
    expect(details()).toContain('방에 답함')
    expect(details()).not.toContain('부모 큐')
    expect(details()).not.toContain('턴 입력')
    const discordRow = view.getByRole('button', { name: /Discord/ })
    expect(discordRow.textContent).toContain('답 전달 미확인')
    fireEvent.click(discordRow)
    expect(details()).toContain('답 전달 미확인')
    expect(details()).toContain('같은 답을 다시 보내지 않고')
    expect(details()).not.toContain('턴 입력')
    const returnedRow = view.getByRole('button', { name: /#8(?!\d)/ })
    expect(returnedRow.textContent).toContain('Keeper 턴으로 넘김')
    expect(returnedRow.textContent).not.toContain('실패')
    fireEvent.click(returnedRow)
    expect(details()).toContain('Keeper 큐')
    expect(details()).toContain('다음 턴에 넘겼습니다')
    fireEvent.click(view.getByRole('button', { name: /outline/ }))
    expect(details()).toContain('부모 큐')
    expect(details()).toContain('턴 입력')
  })

  it('never invents execution between attempts or negative wait time', () => {
    expect(spans({ ...base, claim_count: 2, last_claim_at: 4 }, 10)).toEqual([
      { stage: 'wait', start: 1, end: 2 }, { stage: 'retry', start: 2, end: 4 },
      { stage: 'run', start: 4, end: 5 }, { stage: 'handoff', start: 5, end: 6 },
    ])
    const returned = { ...base, last_returned_at: 3, joined_at: null, settled_at: null, result: null,
      sequence: null, phase: 'waiting' as const }
    expect(spans(returned, 100)?.slice(1)).toEqual([
      { stage: 'run', start: 2, end: 3 }, { stage: 'wait', start: 3, end: 100 },
    ])
    expect(spans({ ...returned, phase: 'ready', result: 'cancelled', settled_at: 11 }, 100)?.[2])
      .toEqual({ stage: 'wait', start: 3, end: 11 })
    expect(spans({ ...base, joined_at: 4 }, 10)).toBeNull()
    expect(spans({ ...base, observed_turns: 1, latest_opening: { turn: '7', at: 5.5 } }, 10)).not.toBeNull()
  })

  it('requests no data for unregistered, personal or worker views', () => {
    const fetcher = vi.fn()
    vi.stubGlobal('fetch', fetcher)
    const view = render(html`<${KeeperForks} keeper="vesper" />`)
    view.rerender(html`<${KeeperForks} keeper="vesper" ownership=${{ kind: 'person' }} />`)
    act(() => { authSession.value = makeSignedInSession({ role: 'worker' }); bumpSessionEpoch() })
    view.rerender(show())
    expect(fetcher).not.toHaveBeenCalled()
    expect(view.container.querySelector('section')).toBeNull()
  })

  it('keeps the whole int64 cursor and drops old rows on page and workspace changes', async () => {
    const fetcher = vi.fn()
      .mockResolvedValueOnce(response(page({ next_before: base.ticket })))
      .mockResolvedValueOnce(response(page({ rows: [{ ...base, ticket: '9', task_id: 'older' }] })))
      .mockResolvedValueOnce(response({ error: 'retired' }, 409))
    vi.stubGlobal('fetch', fetcher)
    observer.setObserverSseInstanceId('scope-one')
    const view = render(show())
    await view.findByRole('button', { name: /outline/ })
    expect(fetcher.mock.calls[0]?.[1].cache).toBe('no-store')
    expect(new Headers(fetcher.mock.calls[0]?.[1].headers).get('x-masc-sse-instance-id')).toBe('scope-one')
    fireEvent.click(view.getByRole('button', { name: /다음/ }))
    await view.findByRole('button', { name: /older/ })
    expect(fetcher.mock.calls[1]?.[0]).toContain(`before=${base.ticket}`)
    act(() => observer.setObserverSseInstanceId(null))
    act(() => observer.setObserverSseInstanceId('scope-one'))
    expect(view.getByRole('button', { name: /older/ })).toBeTruthy()
    expect(fetcher).toHaveBeenCalledTimes(2)
    act(() => observer.setObserverSseInstanceId(null))
    act(() => observer.setObserverSseInstanceId('scope-two'))
    await waitFor(() => expect(view.queryByRole('button', { name: /older/ })).toBeNull())
    await view.findByRole('alert')
    expect(fetcher.mock.calls[2]?.[0]).not.toContain('before=')
  })

  it('pins an initial HTTP cursor before the observer handshake and rejects another workspace', async () => {
    const other = page({ rows: [{ ...base, ticket: '4', task_id: 'foreign' }] })
    const fetcher = vi.fn()
      .mockResolvedValueOnce(response(page({ next_before: base.ticket })))
      .mockResolvedValueOnce(response(other, 200, 'scope-two'))
      .mockResolvedValueOnce(response(page(), 200, 'scope-two'))
    vi.stubGlobal('fetch', fetcher)
    const view = render(show())
    fireEvent.click(await view.findByRole('button', { name: /다음/ }))
    await view.findByRole('alert')
    expect(new Headers(fetcher.mock.calls[1]?.[1].headers).get('x-masc-sse-instance-id')).toBe('scope-one')
    expect(view.queryByRole('button', { name: /foreign/ })).toBeNull()
    act(() => observer.setObserverSseInstanceId('scope-two'))
    await view.findByRole('button', { name: /outline/ })
    expect(fetcher.mock.calls[2]?.[0]).not.toContain('before=')
  })

  it('keeps the same selection and cursor for a delayed matching SSE handshake', async () => {
    let reconnect!: observer.ReconnectListener
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation(fn => { reconnect = fn; return () => {} })
    const older = page({ rows: [
      { ...base, ticket: '8', task_id: 'earlier' },
      { ...base, ticket: '7', task_id: 'selected', fork_id: 'b'.repeat(64) },
    ] })
    const fetcher = vi.fn()
      .mockResolvedValueOnce(response(page({ next_before: base.ticket })))
      .mockResolvedValueOnce(response(older))
      .mockResolvedValueOnce(response(older))
      .mockResolvedValueOnce(response(page()))
      .mockResolvedValueOnce(response(page({ view: 'outstanding', rows: [] })))
    vi.stubGlobal('fetch', fetcher)
    const view = render(show())
    fireEvent.click(await view.findByRole('button', { name: /다음/ }))
    fireEvent.click(await view.findByRole('button', { name: /selected/ }))
    act(() => observer.setObserverSseInstanceId('scope-one'))
    expect(view.getByRole('button', { name: /selected/ }).getAttribute('aria-pressed')).toBe('true')
    expect(fetcher).toHaveBeenCalledTimes(2)
    await act(async () => reconnect())
    await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(3))
    expect(fetcher.mock.calls[2]?.[0]).toContain(`before=${base.ticket}`)
    expect(view.getByRole('button', { name: /selected/ }).getAttribute('aria-pressed')).toBe('true')
    act(() => observer.setObserverSseInstanceId(null))
    fireEvent.click(view.getByRole('button', { name: /이전/ }))
    await view.findByRole('button', { name: /outline/ })
    fireEvent.click(view.getByRole('button', { name: /미해결/ }))
    await view.findByRole('status')
    expect(fetcher).toHaveBeenCalledTimes(5)
    for (const call of fetcher.mock.calls.slice(1)) {
      expect(new Headers(call[1].headers).get('x-masc-sse-instance-id')).toBe('scope-one')
    }
  })

  it('will not offer an unscoped cursor', async () => {
    const payload = page({ next_before: base.ticket })
    vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(response(payload, 200, 'scope-one, scope-two')))
    const view = render(show())
    await view.findByRole('alert')
    expect(view.queryByRole('button', { name: /다음/ })).toBeNull()
  })

  it('a late response cannot replace another Keeper', async () => {
    let release!: (value: Response) => void
    const slow = new Promise<Response>(resolve => { release = resolve })
    const fetcher = vi.fn().mockReturnValueOnce(slow).mockResolvedValueOnce(
      response(page({ keeper: 'lumen', rows: [{ ...base, task_id: 'new-task' }] })))
    vi.stubGlobal('fetch', fetcher)
    const view = render(show())
    await waitFor(() => expect(fetcher).toHaveBeenCalledOnce())
    view.rerender(show('lumen'))
    await view.findByRole('button', { name: /new-task/ })
    await act(async () => release(response(page())))
    expect(view.queryByRole('button', { name: /outline/ })).toBeNull()
    expect(view.getByRole('button', { name: /new-task/ })).toBeTruthy()
  })

  it('coalesces scoped changes and keeps selection by id as a turn opens after handoff', async () => {
    let emit!: observer.ObserverListener
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(fn => { emit = fn; return () => {} })
    let release!: (value: Response) => void
    const slow = new Promise<Response>(resolve => { release = resolve })
    const prior: KeeperFork = { ...base, ticket: '7', fork_id: 'b'.repeat(64), task_id: 'earlier' }
    const opened = { ...prior, latest_opening: { at: 9, turn: '12' }, observed_turns: 1 }
    const fetcher = vi.fn().mockResolvedValueOnce(response(page({ rows: [base, prior] })))
      .mockReturnValueOnce(slow).mockResolvedValueOnce(response(page({ rows: [opened] })))
    vi.stubGlobal('fetch', fetcher)
    const view = render(show())
    fireEvent.click(await view.findByRole('button', { name: /earlier/ }))
    const detail = view.getByRole('complementary')
    expect(detail.textContent).toContain('#7')
    expect(detail.textContent).not.toContain('#12')
    const frame = (type: string, name: string) => observer.observerFrame('message', JSON.stringify({ type, name }))
    act(() => emit(frame('keeper_forks_changed', 'lumen')))
    expect(fetcher).toHaveBeenCalledOnce()
    act(() => {
      emit(frame('keeper_forks_changed', 'vesper'))
      emit(frame('keeper_turn_changed', 'vesper'))
      emit(frame('keeper_turn_succeeded', 'vesper'))
    })
    await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(2))
    await act(async () => release(response(page({ rows: [base, prior] }))))
    await waitFor(() => expect(view.getByRole('complementary').textContent).toContain('#12'))
    expect(fetcher).toHaveBeenCalledTimes(3)
    expect(view.getByRole('button', { name: /earlier/ }).getAttribute('aria-pressed')).toBe('true')
  })
})
