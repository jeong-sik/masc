import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { READ_LATE_AFTER_MS } from '../../core/late-read'
import { observedFailed, observedLoading, observedValue, resourceCache, type Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { resetRouterForTests } from '../../routes/router'
import { viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { KeepersWorkspace } from './index'
import { KeeperRosterNotice } from './keeper-roster-notice'

const advance = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })

function workspace(name?: string) {
  resetRouterForTests(name ? '/keepers/' + name + '/chat' : '/keepers')
  return render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId=${name} entityTab="chat"
    onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
}

describe('Keeper roster recovery in the visible pane', () => {
  const originalWidth = viewportWidth.peek()
  beforeEach(() => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    viewportWidth.value = 390
    authSession.value = makeSignedInSession({ role: 'admin' })
  })
  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetRouterForTests()
    viewportWidth.value = originalWidth
    vi.useRealTimers()
    vi.unstubAllGlobals()
  })

  it.each([
    [undefined, '.kp-roster'],
    ['studio', '.kp-stage'],
  ] as const)('can replace a slow initial list on the route for %s', async (name, selector) => {
    const signals: AbortSignal[] = []
    let turns = 0
    vi.stubGlobal('fetch', async (path: string, init: RequestInit) => {
      const url = String(path)
      if (isKeepersTurnsGqlUrl(url, init)) {
        turns++
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      }
      if (isKeepersRosterGqlUrl(url, init)) {
        signals.push(init.signal!)
        if (signals.length === 1) return new Promise<Response>((_, reject) => {
          init.signal!.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')))
        })
        return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [] }))
      }
      return Response.json({ keepers: [], rows: [], messages: [] })
    })
    const view = workspace(name)
    const pane = view.container.querySelector<HTMLElement>(selector)!
    await advance(READ_LATE_AFTER_MS)
    const retry = within(pane).getByRole('button', { name: '목록 다시 불러오기' })
    expect(view.queryByText('아직 Keeper가 없습니다')).toBeNull()
    expect(view.getByRole('heading', { name: 'Keepers' })).toBeTruthy()
    expect(view.getAllByRole('button', { name: '목록 다시 불러오기' })).toHaveLength(1)
    retry.focus()
    fireEvent.click(retry)
    await advance(0)
    expect(signals[0]?.aborted).toBe(true)
    expect(turns).toBe(1)
    expect(retry.isConnected).toBe(false)
    expect(document.activeElement).toBe(pane)
    // A phone keeps the count in the heading for screen readers and in the search field.
    expect(view.getByRole('heading', { name: 'Keepers (0)' })).toBeTruthy()
    expect(view.getByRole('searchbox', { name: 'Keeper 검색' }).getAttribute('placeholder')).toBe('Keeper 0개 검색')
  })

  it.each(['timeout', 'server'] as const)('keeps focus on an immediate observer retry after a %s error', async kind => {
    const notice = (roster: Observed<unknown>) =>
      html`<${KeeperRosterNotice} roster=${roster} turns=${observedValue([])} retryRoster=${vi.fn()} retryTurns=${vi.fn()} />`
    const view = render(notice(observedLoading()))
    if (kind === 'timeout') await advance(READ_LATE_AFTER_MS)
    view.rerender(notice(observedFailed({
      kind, code: null, status: kind === 'server' ? 503 : null, message: 'unavailable', retryable: true,
    })))
    const retry = view.getByRole('button', { name: '목록 다시 불러오기' })
    retry.focus()
    expect(view.getByRole('alert')).toBeTruthy()
    view.rerender(notice(observedLoading()))
    expect(document.activeElement).toBe(retry)
    expect(view.queryByRole('alert')).toBeNull()
  })

  it.each(['listing', 'turns'])('offers just the slow %s refresh while showing a previous result', async source => {
    const retryRoster = vi.fn()
    const retryTurns = vi.fn()
    const view = render(html`<${KeeperRosterNotice}
      roster=${observedValue([], 0, source === 'listing')} turns=${observedValue([], 0, source === 'turns')}
      retryRoster=${retryRoster} retryTurns=${retryTurns} />`)
    expect(view.queryByRole('button')).toBeNull()
    await advance(READ_LATE_AFTER_MS)
    fireEvent.click(view.getByRole('button'))
    expect(retryRoster).toHaveBeenCalledTimes(source === 'listing' ? 1 : 0)
    expect(retryTurns).toHaveBeenCalledTimes(source === 'turns' ? 1 : 0)
  })

  it('keeps both retries reachable with a previous list and leaves the other action focused', async () => {
    const failure = { kind: 'server', code: null, status: 503, message: 'offline', retryable: true } as const
    const last = { ...observedValue([], 0, true), refreshError: failure }
    const retryTurns = vi.fn()
    const notice = (roster: Observed<unknown>) => html`<${KeeperRosterNotice} roster=${roster}
      turns=${observedFailed(failure)} retryRoster=${vi.fn()} retryTurns=${retryTurns} />`
    const view = render(notice(last))
    const retry = view.getByRole('button', { name: '턴 상태 다시 불러오기' })
    expect(view.getByRole('button', { name: '목록 다시 불러오기' })).toBeTruthy()
    retry.focus()
    fireEvent.click(retry)
    expect(retryTurns).toHaveBeenCalledOnce()
    view.rerender(notice(observedValue([])))
    expect(document.activeElement).toBe(retry)
  })

  it.each([
    { ownership: { kind: 'operator' }, status: 'omitted', retryable: true },
    { ownership: { kind: 'person', owner_account_id: 'member' }, status: 'omitted', retryable: true },
    { ownership: { kind: 'person', owner_account_id: 'other' }, status: 'omitted', retryable: false },
    { ownership: { kind: 'person', owner_account_id: 'other' }, status: 'unavailable', retryable: true },
  ])('keeps an unread turn distinct from idle ($status, $ownership)', async ({ ownership, status, retryable }) => {
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'member' })
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersRosterGqlUrl(url, init)) return Response.json(makeKeepersRosterGqlEnvelope({
        observer_instance_id: 'room',
        keepers: [{ name: 'studio', ownership, phase: 'running', health: 'healthy', keepalive_running: true }],
      }))
      if (isKeepersTurnsGqlUrl(url, init)) return Response.json(makeKeepersTurnsGqlEnvelope({
        observer_instance_id: 'room',
        keepers: status === 'unavailable' ? [{ keeper_name: 'studio', status, turn: null }] : [],
      }))
      return Response.json({ rows: [], messages: [] })
    })
    const view = workspace('studio')
    await advance(READ_LATE_AFTER_MS)
    expect(view.getByTestId('keeper-meta-menu').title).toContain('읽지 못했습니다')
    const retry = view.queryByRole('button', { name: '턴 상태 다시 불러오기' })
    expect(Boolean(retry)).toBe(retryable)
  })

  it('checks the turn census once after recovering a list with a new running Keeper', async () => {
    let listings = 0
    let turns = 0
    vi.stubGlobal('fetch', async (path: string, init?: RequestInit) => {
      const url = String(path)
      if (isKeepersRosterGqlUrl(url, init)) {
        if (++listings === 1) return Response.json({ error: 'offline' }, { status: 503 })
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: 'room', keepers: [
          { name: 'studio', ownership: { kind: 'operator' }, phase: 'running', health: 'healthy', keepalive_running: true },
        ] }))
      }
      if (isKeepersTurnsGqlUrl(url, init)) {
        turns++
        return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: 'room',
          keepers: turns > 2 ? [{ keeper_name: 'studio', status: 'ok', turn: null }] : [],
        }))
      }
      return Response.json({ rows: [], messages: [] })
    })
    const view = workspace('studio')
    await advance(0)
    fireEvent.click(view.getByRole('button', { name: '목록 다시 불러오기' }))
    await advance(READ_LATE_AFTER_MS)
    expect([listings, turns]).toEqual([2, 2])
    expect(view.getByTestId('keeper-meta-menu').title).toContain('읽지 못했습니다')
    fireEvent.click(view.getByRole('button', { name: '턴 상태 다시 불러오기' }))
    await advance(0)
    expect([listings, turns]).toEqual([2, 3])
    expect(view.getByTestId('keeper-meta-menu').title).toContain('다음 일을 기다립니다')
  })

  it.each(['studio', 'workshop', undefined])('keeps an unavailable turn separate from idle on %s', async name => {
    let turns = 0
    const names = ['studio', 'workshop']
    vi.stubGlobal('fetch', async (path: string, init?: RequestInit) => {
      const url = String(path)
      if (isKeepersRosterGqlUrl(url, init)) return Response.json(makeKeepersRosterGqlEnvelope({
        keepers: names.map(name => ({ name, phase: 'running', health: 'healthy', keepalive_running: true, ownership: { kind: 'operator' } })),
      }))
      if (isKeepersTurnsGqlUrl(url, init)) {
        turns++
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: names.map(keeper_name => ({
          keeper_name, status: keeper_name === 'studio' && turns === 1 ? 'unavailable' : 'ok', turn: null,
          waiting: { state: 'waiting', waiting_count: 2, state_holding_count: 0, sources: { schedule_waiting: 2 }, waiting_heads: [] },
        })) }))
      }
      return Response.json({ rows: [], messages: [] })
    })
    const view = workspace(name)
    await advance(0)
    const retry = view.queryByRole('button', { name: '턴 상태 다시 불러오기' })
    expect(Boolean(retry)).toBe(name !== 'workshop')
    const status = view.getByTestId('keeper-meta-menu')
    expect(status.textContent).toContain('예약 2')
    if (name !== 'workshop') {
      expect(status.title).toContain('읽지 못했습니다')
      fireEvent.click(retry!)
      await advance(0)
      expect(retry!.isConnected).toBe(false)
    }
    expect(status.title).toContain('다음 일을 기다립니다')
  })

  it('retries just the turn read after timeout and keeps focus in the visible list', async () => {
    let listings = 0
    let turns = 0
    vi.stubGlobal('fetch', async (path: string, init: RequestInit) => {
      const url = String(path)
      if (isKeepersRosterGqlUrl(url, init)) {
        listings++
        return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [] }))
      }
      if (isKeepersTurnsGqlUrl(url, init)) {
        if (++turns === 1) {
          return new Promise<Response>((_, reject) => {
            init.signal!.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')))
          })
        }
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      }
      return Response.json({ keepers: [], rows: [], messages: [] })
    })
    const view = workspace()
    const pane = view.container.querySelector<HTMLElement>('.kp-roster')!
    await advance(DEFAULT_GET_TIMEOUT_MS)
    const retry = within(pane).getByRole('button', { name: '턴 상태 다시 불러오기' })
    retry.focus()
    fireEvent.click(retry)
    await advance(0)
    expect([listings, turns]).toEqual([1, 2])
    expect(retry.isConnected).toBe(false)
    expect(document.activeElement).toBe(pane)
  })
})
