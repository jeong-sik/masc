// @vitest-environment jsdom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  causeCounts,
  causeLabel,
  failedTurnClock,
  failedTurnRunKeys,
  failedTurnRuns,
  failedTurnsNotes,
  mapFailedTurns,
  PulseFailedTurnsPanel,
  type FailedTurnsReading,
} from './pulse-failed-turns'

const WINDOW_START = 1_766_100_000

const answer = {
  windowStart: WINDOW_START,
  turns: [
    { keeper: 'beta', at: WINDOW_START + 7200, traceId: 't2', turnId: 4, cause: 'RATE_LIMITED', executedRuntimeId: 'rt-b', error: '429' },
    { keeper: 'alpha', at: WINDOW_START + 3600, traceId: null, turnId: null, cause: 'AUTHORIZATION_REFUSED', executedRuntimeId: null, error: null },
    { keeper: 'alpha', at: WINDOW_START + 60, traceId: 't1', turnId: 2, cause: 'RATE_LIMITED', executedRuntimeId: 'rt-a', error: null },
  ],
  unreadableRows: 1,
  failedRowsWithoutCause: 2,
  pulseFailedTurns: 8,
  knownSince: [
    { keeper: 'alpha', knownSince: WINDOW_START },
    { keeper: 'beta', knownSince: WINDOW_START + 1800 },
  ],
  hiddenKeepers: 1,
}

function jsonResponse(body: unknown): Response {
  return new Response(JSON.stringify(body), { status: 200, headers: { 'Content-Type': 'application/json' } })
}

describe('pulse/pulse-failed-turns', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
  })

  it('reads the answer strictly', () => {
    const reading = mapFailedTurns(answer)
    expect(reading.turns.map((t) => t.cause)).toEqual(['RATE_LIMITED', 'AUTHORIZATION_REFUSED', 'RATE_LIMITED'])
    expect(() => mapFailedTurns({ ...answer, unreadableRows: -1 })).toThrow()
    expect(() => mapFailedTurns({ ...answer, turns: [{ ...answer.turns[0], turnId: 1.5 }] })).toThrow()
    expect(() => mapFailedTurns({ ...answer, knownSince: undefined })).toThrow()
    expect(() => mapFailedTurns({ ...answer, pulseFailedTurns: undefined })).toThrow(/pulseFailedTurns/)
  })

  it('counts causes most first and names a cause this build does not know by its name', () => {
    expect(causeCounts(mapFailedTurns(answer).turns)).toEqual([
      { cause: 'RATE_LIMITED', count: 2 },
      { cause: 'AUTHORIZATION_REFUSED', count: 1 },
    ])
    expect(causeLabel('RATE_LIMITED')).toBe('요청 제한')
    expect(causeLabel('NEW_CAUSE')).toBe('NEW_CAUSE')
  })

  it('says each thing the list leaves out of the Pulse count of the same answer once', () => {
    const reading: FailedTurnsReading = mapFailedTurns(answer)
    const now = new Date((WINDOW_START + 7200) * 1000)
    // Pulse 8 = 3 listed + 2 written without a cause + 3 left. beta was read
    // only from a later time, so the 3 may have rows: not called unrecorded.
    const notes = failedTurnsNotes(reading, now)
    expect(notes).toEqual([
      '목록에 없는 실패 3',
      '원인 없이 기록된 실패 2',
      '읽지 못한 줄 1',
      `beta 기록은 ${failedTurnClock(WINDOW_START + 1800, now)}부터`,
      '볼 권한이 없는 Keeper 1',
    ])
    const whole = { ...reading, unreadableRows: 0, hiddenKeepers: 0, knownSince: [] }
    expect(failedTurnsNotes(whole, now)).toEqual(['기록 없는 실패 3', '원인 없이 기록된 실패 2'])
    expect(failedTurnsNotes({ ...whole, pulseFailedTurns: 5 }, now)).toEqual(['원인 없이 기록된 실패 2'])
    // Rows the live Pulse did not count (its seed failed, or a row landed before its count).
    expect(failedTurnsNotes({ ...whole, pulseFailedTurns: 4 }, now))
      .toEqual(['Pulse 에 안 잡힌 실패 줄 1', '원인 없이 기록된 실패 2'])
  })

  it('dates a time that is not of today', () => {
    const now = new Date(2026, 11, 19, 22, 30)
    const sec = (d: Date) => d.getTime() / 1000
    expect(failedTurnClock(sec(new Date(2026, 11, 19, 0, 5)), now)).toMatch(/^00:05$/)
    expect(failedTurnClock(sec(new Date(2026, 11, 18, 23, 50)), now)).toMatch(/^12\. 18\. 23:50$/)
  })

  it('reads the group Keepers once when opened and draws one row per failed turn', async () => {
    const fetchMock = vi.fn<typeof fetch>(async () => jsonResponse({ data: { keeperFailedTurns: answer } }))
    vi.stubGlobal('fetch', fetchMock)
    const view = render(html`<${PulseFailedTurnsPanel} keepers=${['beta', 'alpha', 'beta']} id="panel" />`)
    await waitFor(() => {
      expect(view.container.querySelectorAll('[data-testid="pulse-failed-turn"]')).toHaveLength(3)
    })
    expect(view.container.querySelector('[data-testid="pulse-failed-turns-causes"]')?.textContent?.trim())
      .toBe('요청 제한 2 · 권한 거절 1')
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const url = new URL(String(fetchMock.mock.calls[0]?.[0] ?? ''), 'http://localhost')
    expect(url.searchParams.get('operationName')).toBe('pulseFailedTurnsQuery')
    expect(JSON.parse(url.searchParams.get('variables') ?? '{}')).toEqual({ keepers: ['alpha', 'beta'] })
    // A row without a trace id or turn number has nothing to open.
    expect(view.container.querySelectorAll('.pulse-failed-turn-head')).toHaveLength(2)
  })

  it('counts a Keeper failing the same way once, across another Keeper in between', () => {
    const turn = (keeper: string, at: number, over: object = {}) => ({
      keeper, at: WINDOW_START + at, traceId: `${keeper}-${at}`, turnId: 1, cause: 'CONFIG_INVALID',
      executedRuntimeId: 'rt-a', error: 'no such model', ...over,
    })
    const { turns } = mapFailedTurns({
      ...answer,
      turns: [
        turn('alpha', 600), turn('beta', 500), turn('alpha', 400),
        turn('alpha', 300, { cause: 'NETWORK', error: 'reset' }),
        turn('alpha', 200), turn('alpha', 100, { executedRuntimeId: 'rt-b' }),
      ],
    })
    // The same failure on the other side of a different one is a run of its own:
    // the Keeper got past it, and it came back.
    expect(failedTurnRuns(turns).map((run) => run.map((t) => `${t.keeper} ${t.at - WINDOW_START}`))).toEqual([
      ['alpha 600', 'alpha 400'],
      ['beta 500'],
      ['alpha 300'],
      ['alpha 200'],
      ['alpha 100'],
    ])
    expect(failedTurnRuns([])).toEqual([])
    // An hour later: a newer turn on top, the oldest one out of the window.
    // The entries keep their names, so what is open stays open.
    const keys = failedTurnRunKeys(failedTurnRuns(turns))
    expect(new Set(keys).size).toBe(5)
    const later = mapFailedTurns({ ...answer, turns: [turn('alpha', 700), ...turns.slice(0, 5)] }).turns
    expect(failedTurnRunKeys(failedTurnRuns(later))).toEqual(keys.slice(0, 4))
  })

  it('draws a repeated failure as one entry that opens into its turns', async () => {
    const repeated = [900, 600, 300].map((at, i) => ({
      keeper: 'alpha', at: WINDOW_START + at, traceId: 't1', turnId: 9 - i, cause: 'CONFIG_INVALID',
      executedRuntimeId: 'rt-a', error: 'no such model',
    }))
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async () => jsonResponse({
      data: { keeperFailedTurns: { ...answer, turns: [...repeated, answer.turns[1]] } },
    })))
    const view = render(html`<${PulseFailedTurnsPanel} keepers=${['alpha']} id="panel" />`)
    await waitFor(() => {
      expect(view.container.querySelectorAll('[data-testid="pulse-failed-turn"]')).toHaveLength(2)
    })
    // The cause line still counts turns, not entries.
    expect(view.container.querySelector('[data-testid="pulse-failed-turns-causes"]')?.textContent?.trim())
      .toBe('설정 오류 3 · 권한 거절 1')
    const counts = view.container.querySelectorAll('[data-testid="pulse-failed-turn-count"]')
    expect(counts).toHaveLength(1)
    expect(counts[0]?.textContent).toContain('같은 실패 3번')
    const entry = view.container.querySelector<HTMLButtonElement>('.pulse-failed-turn-head')
    if (entry === null) throw new Error('the repeated failure has no button')
    expect(entry.getAttribute('aria-expanded')).toBe('false')
    fireEvent.click(entry)
    expect(entry.getAttribute('aria-expanded')).toBe('true')
    const turns = view.container.querySelectorAll('[data-testid="pulse-failed-turn-repeat"]')
    expect([...turns].map((t) => t.textContent?.match(/턴 \d+/)?.[0])).toEqual(['턴 9', '턴 8', '턴 7'])
    fireEvent.click(entry)
    expect(view.container.querySelectorAll('[data-testid="pulse-failed-turn-repeat"]')).toHaveLength(0)
  })

  it('fails the read with the field named instead of drawing a wrong-shaped answer', async () => {
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async () => jsonResponse({
      data: { keeperFailedTurns: { ...answer, turns: [{ ...answer.turns[0], at: 'yesterday' }] } },
    })))
    const view = render(html`<${PulseFailedTurnsPanel} keepers=${['alpha']} id="panel" />`)
    await waitFor(() => {
      expect(view.container.querySelector('[role="alert"]')?.textContent).toContain('실패 턴을 읽지 못했습니다')
    })
    expect(view.container.querySelector('[role="alert"]')?.textContent).toContain('at')
    expect(view.container.querySelectorAll('[data-testid="pulse-failed-turn"]')).toHaveLength(0)
  })
})
