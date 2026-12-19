// @vitest-environment jsdom

import { cleanup, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  causeCounts,
  causeLabel,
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
  })

  it('counts causes most first and names a cause this build does not know by its name', () => {
    expect(causeCounts(mapFailedTurns(answer).turns)).toEqual([
      { cause: 'RATE_LIMITED', count: 2 },
      { cause: 'AUTHORIZATION_REFUSED', count: 1 },
    ])
    expect(causeLabel('RATE_LIMITED')).toBe('요청 제한')
    expect(causeLabel('NEW_CAUSE')).toBe('NEW_CAUSE')
  })

  it('says each thing the list leaves out of the chip count once', () => {
    const reading: FailedTurnsReading = mapFailedTurns(answer)
    // chip 8 = 3 listed + 2 written without a cause + 3 with no row at all
    const notes = failedTurnsNotes(reading, 8)
    expect(notes[0]).toBe('기록 없는 실패 3')
    expect(notes[1]).toBe('원인 없이 기록된 실패 2')
    expect(notes[2]).toBe('읽지 못한 줄 1')
    expect(notes[3]).toMatch(/^beta: \d{2}:\d{2}부터$/)
    expect(notes[4]).toBe('볼 권한이 없는 Keeper 1')
    expect(notes).toHaveLength(5)
    expect(failedTurnsNotes({ ...reading, unreadableRows: 0, failedRowsWithoutCause: 0, hiddenKeepers: 0, knownSince: [] }, 3))
      .toEqual([])
  })

  it('reads the group Keepers once when opened and draws one row per failed turn', async () => {
    const fetchMock = vi.fn<typeof fetch>(async () => jsonResponse({ data: { keeperFailedTurns: answer } }))
    vi.stubGlobal('fetch', fetchMock)
    const view = render(html`<${PulseFailedTurnsPanel} keepers=${['beta', 'alpha', 'beta']} chipCount=${8} />`)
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
})
