// @vitest-environment jsdom

import { graphqlOperation } from '../../test-support/graphql-request'
import { act, cleanup, render, waitFor } from '@testing-library/react'
import { commitLocalUpdate } from 'relay-runtime'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { getRelayEnvironment, resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import * as transport from '../../core/transport'
import { taskLoopReadOf } from './pulse-task-loop-reads'
import { expectStoreReadDeadline } from '../../test-support/relay-deadline'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import {
  buildTaskLoopRows,
  mapRelayTaskLoop,
  PulseTaskLoopCard,
  taskLoopIsEmpty,
  taskLoopNotes,
  type TaskLoopReading,
} from './pulse-task-loop'
import {
  readTaskLoopAfterChange,
  refreshTaskLoop,
  TASK_LOOP_TTL_MS,
  taskLoopWindowOf,
} from './pulse-task-loop-reads'

const MINUTE = 60
const HOUR = 60 * MINUTE

const snapshot = {
  __typename: 'TaskLoopSnapshot',
  windowDays: 7,
  generatedAt: '2026-12-06T00:00:00Z',
  windowStart: '2026-11-29T00:00:00Z',
  windowEnd: '2026-12-06T00:00:00Z',
  approved: 6,
  rejected: 4,
  submitToVerdict: { samples: 10, p50Seconds: 5 * MINUTE, p90Seconds: 34 * MINUTE },
  verdictsWithoutSubmission: 0,
  rejectionToNextMove: { samples: 3, p50Seconds: 6 * MINUTE, p90Seconds: 4 * HOUR },
  rejectionToResubmission: null,
  afterRejection: { resubmitted: 1, released: 1, cancelled: 1, completed: 0, unanswered: 1 },
  unreadableRows: 0,
}

const reading: TaskLoopReading = mapRelayTaskLoop(snapshot)

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

/**
 * Moves the clock the read cache measures TTLs by and nothing else, so a test
 * can show a card again after the TTL without waiting for it.
 */
function startClock(): { readonly advance: (ms: number) => void } {
  vi.useFakeTimers({ toFake: ['Date'] })
  let now = Date.UTC(2026, 11, 8, 0, 0, 0)
  vi.setSystemTime(now)
  return {
    advance: (ms) => {
      now += ms
      vi.setSystemTime(now)
    },
  }
}

const verdictsText = (root: HTMLElement) =>
  root.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent
const windowPill = (root: HTMLElement) =>
  root.querySelector('.pulse-card-head .pulse-pill')?.textContent

describe('pulse/pulse-task-loop', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    vi.useRealTimers()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    // A test can leave a read that never answers; the next test's read of the
    // same window would wait behind it.
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
  })

  it('maps the page window to the closed TaskLoopWindow enum', () => {
    expect(taskLoopWindowOf('24h')).toBe('DAY')
    expect(taskLoopWindowOf('7d')).toBe('WEEK')
    expect(taskLoopWindowOf('30d')).toBe('MONTH')
  })

  it('maps a TaskLoopSnapshot union payload', () => {
    expect(reading).toEqual({
      windowDays: 7,
      approved: 6,
      rejected: 4,
      submitToVerdict: { samples: 10, p50S: 5 * MINUTE, p90S: 34 * MINUTE },
      verdictsWithoutSubmission: 0,
      rejectionToNextMove: { samples: 3, p50S: 6 * MINUTE, p90S: 4 * HOUR },
      rejectionToResubmission: null,
      afterRejection: { resubmitted: 1, released: 1, cancelled: 1, completed: 0, unanswered: 1 },
      unreadableRows: 0,
    })
  })

  it('reads TaskLoopUnreadable as a failure carrying the server reason', () => {
    expect(() =>
      mapRelayTaskLoop({
        __typename: 'TaskLoopUnreadable',
        windowDays: 7,
        generatedAt: '2026-12-06T00:00:00Z',
        error: 'events/2026-12/05.jsonl: permission denied',
      }),
    ).toThrow('이벤트 기록을 읽지 못했습니다: events/2026-12/05.jsonl: permission denied')
  })

  it('refuses an answer it cannot read instead of filling in zeros', () => {
    expect(() => mapRelayTaskLoop(null)).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, __typename: '%other' })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, rejected: undefined })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, approved: -1 })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, approved: 1.5 })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, submitToVerdict: { samples: 1, p50Seconds: 'fast', p90Seconds: 1 } })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, submitToVerdict: undefined })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, afterRejection: undefined })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, afterRejection: { ...snapshot.afterRejection, unanswered: undefined } })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, unreadableRows: undefined })).toThrow()
  })

  it('builds one row per measure, with the share of rejections among the verdicts', () => {
    expect(buildTaskLoopRows(reading)).toEqual([
      { id: 'verdicts', label: '판정', value: '승인 6 · 반려 4 (반려 40%)' },
      { id: 'submit_to_verdict', label: '제출 → 판정', value: 'p50 5분 · p90 34분 (10건)' },
      { id: 'rejection_to_next_move', label: '반려 → 다음 움직임', value: 'p50 6분 · p90 4시간 (3건)' },
      { id: 'rejection_to_resubmission', label: '반려 → 재제출', value: '—' },
      { id: 'after_rejection', label: '반려 뒤', value: '재제출 1 · 놓음 1 · 취소 1 · 완료 0 · 답 없음 1' },
    ])
  })

  it('names no share when the window holds no verdict, and says the window is empty', () => {
    const quiet: TaskLoopReading = { ...reading, approved: 0, rejected: 0, submitToVerdict: null }
    expect(buildTaskLoopRows(quiet)[0]).toEqual({ id: 'verdicts', label: '판정', value: '승인 0 · 반려 0' })
    expect(taskLoopIsEmpty(quiet)).toBe(true)
    expect(taskLoopIsEmpty(reading)).toBe(false)
    expect(taskLoopIsEmpty({ ...quiet, rejected: 1 })).toBe(false)
  })

  it('says what the rows leave out', () => {
    const answered: TaskLoopReading = { ...reading, afterRejection: { ...reading.afterRejection, unanswered: 0 } }
    expect(taskLoopNotes(answered)).toEqual([])
    expect(taskLoopNotes(reading)).toEqual(['아직 답 없는 반려 1건은 위 시간에 들어 있지 않습니다.'])
    expect(taskLoopNotes({ ...answered, verdictsWithoutSubmission: 2, unreadableRows: 3 })).toEqual([
      '판정 2건은 제출 기록이 이 기간보다 앞이라 시간을 재지 못했습니다.',
      '이벤트 3줄을 읽지 못해 빠졌습니다.',
    ])
  })

  it('a task loop read started before the card mounts is the only GET /graphql fetch the mount needs', async () => {
    const fetchMock = vi.fn<typeof fetch>(async () => jsonResponse({ data: { taskLoop: snapshot } }))
    vi.stubGlobal('fetch', fetchMock)

    void refreshTaskLoop('7d', 'route')
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const calledUrl = String(fetchMock.mock.calls[0]?.[0] ?? '')
    const parsed = new URL(calledUrl, 'http://localhost')
    expect(parsed.pathname).toBe('/graphql')
    expect(parsed.searchParams.get('operationName')).toBe('pulseTaskLoopQuery')
    expect(JSON.parse(parsed.searchParams.get('variables') ?? '{}')).toEqual({ window: 'WEEK' })

    const view = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => {
      expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
        .toBe('승인 6 · 반려 4 (반려 40%)')
    })
    expect(fetchMock).toHaveBeenCalledTimes(1)
  })

  it('remount keeps the answer within the TTL and reads again once it has passed', async () => {
    const clock = startClock()
    let calls = 0
    vi.stubGlobal('fetch', vi.fn(async () => {
      calls += 1
      return jsonResponse({
        data: {
          taskLoop: {
            ...snapshot,
            approved: calls === 1 ? 6 : 12,
            rejected: calls === 1 ? 4 : 3,
          },
        },
      })
    }))

    const first = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => {
      expect(verdictsText(first.container)).toBe('승인 6 · 반려 4 (반려 40%)')
    })
    expect(calls).toBe(1)
    first.unmount()

    clock.advance(TASK_LOOP_TTL_MS - 1)
    const second = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => {
      expect(verdictsText(second.container)).toBe('승인 6 · 반려 4 (반려 40%)')
    })
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(calls).toBe(1)
    second.unmount()

    clock.advance(2)
    const third = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => {
      expect(verdictsText(third.container)).toBe('승인 12 · 반려 3 (반려 20%)')
    })
    expect(calls).toBe(2)
  })

  it('initial TaskLoopUnreadable failure -> unmount -> remount retries and recovers automatically', async () => {
    const consoleErrorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})
    let calls = 0
    vi.stubGlobal('fetch', vi.fn(async () => {
      calls += 1
      if (calls === 1) {
        return jsonResponse({
          data: {
            taskLoop: {
              __typename: 'TaskLoopUnreadable',
              windowDays: 7,
              generatedAt: '2026-12-06T00:00:00Z',
              error: 'permission denied',
            },
          },
        })
      }
      return jsonResponse({ data: { taskLoop: snapshot } })
    }))

    try {
      const first = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
      await waitFor(() => {
        expect(first.container.querySelector('[data-testid="pulse-task-loop-error"]')?.textContent)
          .toContain('이벤트 기록을 읽지 못했습니다: permission denied')
      })
      expect(calls).toBe(1)

      first.unmount()

      const second = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
      await waitFor(() => {
        expect(second.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
          .toBe('승인 6 · 반려 4 (반려 40%)')
      })
      expect(calls).toBe(2)
    } finally {
      consoleErrorSpy.mockRestore()
    }
  })

  it('updates rendered rows live via commitLocalUpdate with 0 network requests', async () => {
    const fetchMock = vi.fn<typeof fetch>(async () => jsonResponse({ data: { taskLoop: snapshot } }))
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => {
      expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
        .toBe('승인 6 · 반려 4 (반려 40%)')
    })
    expect(fetchMock).toHaveBeenCalledTimes(1)

    act(() => {
      commitLocalUpdate(getRelayEnvironment(), (store) => {
        const loop = store.getRoot().getLinkedRecord('taskLoop', { window: 'WEEK' })
        loop?.setValue(9, 'approved')
        loop?.setValue(1, 'rejected')
      })
    })

    await waitFor(() => {
      expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
        .toBe('승인 9 · 반려 1 (반려 10%)')
    })
    expect(fetchMock).toHaveBeenCalledTimes(1)
  })

  it('keeps existing rows mounted during in-flight refresh without Suspense flash and updates on resolve', async () => {
    let calls = 0
    let resolveSecond!: (res: Response) => void
    vi.stubGlobal('fetch', vi.fn(async () => {
      calls += 1
      if (calls === 1) return jsonResponse({ data: { taskLoop: snapshot } })
      return new Promise<Response>((resolve) => { resolveSecond = resolve })
    }))

    const view = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => {
      expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
        .toBe('승인 6 · 반려 4 (반려 40%)')
    })
    const primaryBefore = view.container.querySelector('[data-testid="pulse-task-loop-primary"]')
    expect(primaryBefore).not.toBeNull()

    act(() => {
      void refreshTaskLoop('7d', 'manual')
    })

    await waitFor(() => expect(calls).toBe(2))
    expect(view.container.querySelector('[data-testid="pulse-task-loop-primary"]')).toBe(primaryBefore)
    expect(view.container.querySelector('[data-testid="pulse-task-loop-loading"]')).toBeNull()

    resolveSecond(jsonResponse({ data: { taskLoop: { ...snapshot, approved: 15, rejected: 5 } } }))

    await waitFor(() => {
      expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
        .toBe('승인 15 · 반려 5 (반려 25%)')
    })
  })

  it('keeps previous window rows mounted during smooth window switch until new window resolves', async () => {
    let calls = 0
    let resolveMonth!: (res: Response) => void
    vi.stubGlobal('fetch', vi.fn(async () => {
      calls += 1
      if (calls === 1) return jsonResponse({ data: { taskLoop: snapshot } })
      return new Promise<Response>((resolve) => { resolveMonth = resolve })
    }))

    const view = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => {
      expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
        .toBe('승인 6 · 반려 4 (반려 40%)')
    })

    view.rerender(html`<${PulseTaskLoopCard} win="30d" onNavigate=${vi.fn()} />`)
    await waitFor(() => expect(calls).toBe(2))
    // Previous rows stay visible while 30d window is in-flight (no Suspense blank-out).
    expect(view.container.querySelector('[data-testid="pulse-task-loop-loading"]')).toBeNull()
    expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
      .toBe('승인 6 · 반려 4 (반려 40%)')
    expect(view.container.querySelector('.pulse-card-head .pulse-pill')?.textContent).toBe('7d')

    resolveMonth(jsonResponse({
      data: { taskLoop: { ...snapshot, windowDays: 30, approved: 20, rejected: 0 } },
    }))

    await waitFor(() => {
      expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
        .toBe('승인 20 · 반려 0 (반려 0%)')
      expect(view.container.querySelector('.pulse-card-head .pulse-pill')?.textContent).toBe('30d')
    })
  })

  it('keeps a request that is out when a task change arrives, draws its answer, and reads once more after it', async () => {
    let calls = 0
    let resolveInitial!: (res: Response) => void
    let resolveAfterChange!: (res: Response) => void
    vi.stubGlobal('fetch', vi.fn(async () => {
      calls += 1
      return new Promise<Response>((resolve) => {
        if (calls === 1) resolveInitial = resolve
        else resolveAfterChange = resolve
      })
    }))

    const view = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => expect(calls).toBe(1))

    // A task change arrives while the first read is still out. It is not
    // dropped, and it does not cancel that read: the read that started before
    // it cannot hold the change, so one more read starts when it answers.
    act(() => {
      void readTaskLoopAfterChange('7d')
    })
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(calls).toBe(1)

    resolveInitial(jsonResponse({ data: { taskLoop: { ...snapshot, approved: 3, rejected: 2 } } }))
    await waitFor(() => {
      expect(calls).toBe(2)
      expect(verdictsText(view.container)).toBe('승인 3 · 반려 2 (반려 40%)')
    })

    resolveAfterChange(jsonResponse({ data: { taskLoop: { ...snapshot, approved: 19, rejected: 1 } } }))
    await waitFor(() => {
      expect(verdictsText(view.container)).toBe('승인 19 · 반려 1 (반려 5%)')
    })
    expect(calls).toBe(2)
  })

  it('replaces a request that is out when the card is refreshed by hand, and the replaced request never draws', async () => {
    let calls = 0
    let resolveInitial!: (res: Response) => void
    vi.stubGlobal('fetch', vi.fn(async () => {
      calls += 1
      if (calls === 1) {
        return new Promise<Response>((resolve) => { resolveInitial = resolve })
      }
      return jsonResponse({ data: { taskLoop: { ...snapshot, approved: 8, rejected: 2 } } })
    }))

    const view = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => expect(calls).toBe(1))

    act(() => {
      void refreshTaskLoop('7d', 'manual')
    })
    await waitFor(() => {
      expect(calls).toBe(2)
      expect(verdictsText(view.container)).toBe('승인 8 · 반려 2 (반려 20%)')
    })

    resolveInitial(jsonResponse({ data: { taskLoop: { ...snapshot, approved: 3, rejected: 2 } } }))
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(verdictsText(view.container)).toBe('승인 8 · 반려 2 (반려 20%)')
    expect(calls).toBe(2)
  })

  it('reads again on reopening when the answer holds a union member this build does not know, each time it is received', async () => {
    const consoleErrorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})
    let calls = 0
    vi.stubGlobal('fetch', vi.fn(async () => {
      calls += 1
      // A newer server can add a member to the union. At run time it comes
      // under its own name; the generated type's '%other' never arrives.
      if (calls <= 2) {
        return jsonResponse({
          data: { taskLoop: { __typename: 'TaskLoopFutureMember', windowDays: 7, generatedAt: '2026-12-06T00:00:00Z' } },
        })
      }
      return jsonResponse({ data: { taskLoop: snapshot } })
    }))
    const refusal = (root: HTMLElement) => root.querySelector('[data-testid="pulse-task-loop-error"]')?.textContent

    try {
      const first = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
      await waitFor(() => {
        expect(refusal(first.container)).toContain('__typename')
      })
      await waitFor(() => expect(resourceCache.isFetching('pulse:task-loop:7d')).toBe(false))
      expect(calls).toBe(1)
      first.unmount()

      // Reopened within the TTL: an answer that could be drawn would be kept.
      const second = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
      await waitFor(() => expect(calls).toBe(2))
      await waitFor(() => expect(resourceCache.isFetching('pulse:task-loop:7d')).toBe(false))
      await act(async () => { await new Promise((resolve) => setTimeout(resolve, 20)) })
      expect(refusal(second.container)).toContain('__typename')
      second.unmount()

      // The read brought the same answer again, and it was judged again.
      const third = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
      await waitFor(() => expect(verdictsText(third.container)).toBe('승인 6 · 반려 4 (반려 40%)'))
      expect(calls).toBe(3)
    } finally {
      consoleErrorSpy.mockRestore()
    }
  })

  it('starts no read for a session that may not read the member workspace', async () => {
    authSession.value = makePlayerSession()
    const fetchMock = vi.fn<typeof fetch>(async () => jsonResponse({ data: { taskLoop: snapshot } }))
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(fetchMock).not.toHaveBeenCalled()
    expect(view.container.textContent).toContain('워크스페이스 구성원만 조회할 수 있습니다.')
  })

  it('leaves the answer of a session that ended while a read was out out of the next session', async () => {
    let calls = 0
    let resolveFirst!: (res: Response) => void
    vi.stubGlobal('fetch', vi.fn(async () => {
      calls += 1
      if (calls === 1) {
        return new Promise<Response>((resolve) => { resolveFirst = resolve })
      }
      return jsonResponse({ data: { taskLoop: { ...snapshot, approved: 12, rejected: 3 } } })
    }))

    const view = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => expect(calls).toBe(1))

    act(() => {
      bumpSessionEpoch()
    })
    await waitFor(() => {
      expect(calls).toBe(2)
      expect(verdictsText(view.container)).toBe('승인 12 · 반려 3 (반려 20%)')
    })

    // The first session's read answers late: its answer is for a store nothing reads.
    resolveFirst(jsonResponse({ data: { taskLoop: { ...snapshot, approved: 3, rejected: 2 } } }))
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(verdictsText(view.container)).toBe('승인 12 · 반려 3 (반려 20%)')
    expect(calls).toBe(2)
  })

  it('expires at the dashboard GET deadline', async () => {
    const transportGet = vi.spyOn(transport, 'apiGet')
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async () => jsonResponse({ data: { taskLoop: snapshot } })))

    const view = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => {
      expect(verdictsText(view.container)).toBe('승인 6 · 반려 4 (반려 40%)')
    })
    const graphqlReads = transportGet.mock.calls.filter(([path]) => graphqlOperation(String(path)) === 'pulseTaskLoopQuery')
    expect(graphqlReads).toHaveLength(1)
    await expectStoreReadDeadline(taskLoopReadOf('7d'))
  })

  function stubWindowReads(
    answerFor: (win: string, nth: number) => Promise<Response> | Response,
  ): string[] {
    const requestedWindows: string[] = []
    const perWindow: Record<string, number> = {}
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input: RequestInfo | URL) => {
      const parsed = new URL(String(input), 'http://localhost')
      const vars = JSON.parse(parsed.searchParams.get('variables') ?? '{}') as { window?: string }
      const winVar = vars.window ?? ''
      requestedWindows.push(winVar)
      perWindow[winVar] = (perWindow[winVar] ?? 0) + 1
      return answerFor(winVar, perWindow[winVar] ?? 0)
    }))
    return requestedWindows
  }

  it('shows the chosen window once it answers even if a Task change has queued another read', async () => {
    const months: Array<(response: Response) => void> = []
    const requested = stubWindowReads((window) => {
      if (window === 'WEEK') return jsonResponse({ data: { taskLoop: snapshot } })
      return new Promise<Response>((resolve) => { months.push(resolve) })
    })
    const view = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => expect(verdictsText(view.container)).toContain('승인 6'))
    view.rerender(html`<${PulseTaskLoopCard} win="30d" onNavigate=${vi.fn()} />`)
    await waitFor(() => expect(months).toHaveLength(1))
    expect(windowPill(view.container)).toBe('7d')

    const displayed: Array<[string | null | undefined, string | null | undefined]> = []
    for (const index of [0, 1, 2]) {
      act(() => {
        resourceCache.invalidateTopics(['task'])
        void readTaskLoopAfterChange('30d')
      })
      expect(months).toHaveLength(index + 1)
      months[index]!(jsonResponse({
        data: { taskLoop: { ...snapshot, windowDays: 30, approved: 20 + index, rejected: 0 } },
      }))
      await waitFor(() => expect(months).toHaveLength(index + 2))
      await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })
      displayed.push([windowPill(view.container), verdictsText(view.container)])
    }
    months[3]!(jsonResponse({
      data: { taskLoop: { ...snapshot, windowDays: 30, approved: 23, rejected: 0 } },
    }))
    await waitFor(() => expect(verdictsText(view.container)).toContain('승인 23'))
    expect(requested).toEqual(['WEEK', 'MONTH', 'MONTH', 'MONTH', 'MONTH'])
    expect(displayed).toEqual([20, 21, 22].map(count => ['30d', '승인 ' + count + ' · 반려 0 (반려 0%)']))
  })

  it('reads a window again when a task change made its answer stale before it is chosen again, and never draws the stale figures meanwhile', async () => {
    let resolveSecondDay!: (res: Response) => void
    const requestedWindows = stubWindowReads((winVar, nth) => {
      if (winVar === 'DAY') {
        if (nth === 1) return jsonResponse({ data: { taskLoop: { ...snapshot, windowDays: 1, approved: 4, rejected: 1 } } })
        return new Promise<Response>((resolve) => { resolveSecondDay = resolve })
      }
      return jsonResponse({ data: { taskLoop: { ...snapshot, windowDays: 7, approved: 6, rejected: 4 } } })
    })

    const view = render(html`<${PulseTaskLoopCard} win="24h" onNavigate=${vi.fn()} />`)
    await waitFor(() => {
      expect(verdictsText(view.container)).toBe('승인 4 · 반려 1 (반려 20%)')
    })
    expect(requestedWindows).toEqual(['DAY'])

    view.rerender(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => {
      expect(verdictsText(view.container)).toBe('승인 6 · 반려 4 (반려 40%)')
    })
    expect(requestedWindows).toEqual(['DAY', 'WEEK'])

    // A task change makes both answers stale (the Observer invalidates by topic).
    act(() => {
      resourceCache.invalidateTopics(['task'])
    })
    view.rerender(html`<${PulseTaskLoopCard} win="24h" onNavigate=${vi.fn()} />`)
    await waitFor(() => expect(requestedWindows).toEqual(['DAY', 'WEEK', 'DAY']))

    // The first 24h figures are stale: the card keeps the 7d rows under the
    // 7d title until the new 24h answer is in, and never shows the old ones.
    expect(verdictsText(view.container)).toBe('승인 6 · 반려 4 (반려 40%)')
    expect(windowPill(view.container)).toBe('7d')
    expect(view.container.textContent).not.toContain('승인 4 · 반려 1')

    resolveSecondDay(jsonResponse({ data: { taskLoop: { ...snapshot, windowDays: 1, approved: 11, rejected: 0 } } }))
    await waitFor(() => {
      expect(verdictsText(view.container)).toBe('승인 11 · 반려 0 (반려 0%)')
      expect(windowPill(view.container)).toBe('24h')
    })
    expect(requestedWindows).toEqual(['DAY', 'WEEK', 'DAY'])
  })

  it('draws the window chosen again as the store holds it, under its own title and with the failure, when its read fails with a 5xx', async () => {
    let dayFails = false
    const requestedWindows = stubWindowReads((winVar) => {
      if (winVar === 'DAY' && dayFails) return jsonResponse({ error: 'upstream down' }, 502)
      return jsonResponse({
        data: {
          taskLoop: winVar === 'DAY'
            ? { ...snapshot, windowDays: 1, approved: 4, rejected: 1 }
            : { ...snapshot, windowDays: 7, approved: 6, rejected: 4 },
        },
      })
    })
    const card = (win: '24h' | '7d') => html`<${PulseTaskLoopCard} win=${win} onNavigate=${vi.fn()} />`

    const view = render(card('24h'))
    await waitFor(() => expect(verdictsText(view.container)).toBe('승인 4 · 반려 1 (반려 20%)'))
    view.rerender(card('7d'))
    await waitFor(() => expect(verdictsText(view.container)).toBe('승인 6 · 반려 4 (반려 40%)'))

    // A task change makes both answers stale; the next read of 24h then fails with a 5xx.
    act(() => {
      resourceCache.invalidateTopics(['task'])
    })
    dayFails = true
    view.rerender(card('24h'))
    await waitFor(() => expect(requestedWindows).toEqual(['DAY', 'WEEK', 'DAY']))

    // The wait for a current 24h answer is over: 24h is drawn as the store
    // holds it, under its own title, with what became of the read.
    await waitFor(() => {
      expect(windowPill(view.container)).toBe('24h')
      expect(verdictsText(view.container)).toBe('승인 4 · 반려 1 (반려 20%)')
      expect(view.container.querySelector('[data-testid="pulse-task-loop-refresh-error"]')?.textContent)
        .toContain('검증 루프 새로고침 실패')
    })
  })

  it('says the refresh failed, and keeps the earlier figures, when a reread after an answer finds no such route', async () => {
    let calls = 0
    vi.stubGlobal('fetch', vi.fn(async () => {
      calls += 1
      if (calls === 1) return jsonResponse({ data: { taskLoop: snapshot } })
      return jsonResponse({ error: 'no such route' }, 404)
    }))

    const view = render(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => expect(verdictsText(view.container)).toBe('승인 6 · 반려 4 (반려 40%)'))

    act(() => {
      void refreshTaskLoop('7d', 'manual')
    })
    await waitFor(() => {
      expect(view.container.querySelector('[data-testid="pulse-task-loop-refresh-error"]')?.textContent)
        .toContain('검증 루프 새로고침 실패')
    })
    expect(verdictsText(view.container)).toBe('승인 6 · 반려 4 (반려 40%)')
  })

  it('shows the answer a window already holds, and reads nothing, when it is chosen again within the TTL', async () => {
    const requestedWindows = stubWindowReads((winVar) => jsonResponse({
      data: {
        taskLoop: winVar === 'DAY'
          ? { ...snapshot, windowDays: 1, approved: 4, rejected: 1 }
          : { ...snapshot, windowDays: 7, approved: 6, rejected: 4 },
      },
    }))

    const view = render(html`<${PulseTaskLoopCard} win="24h" onNavigate=${vi.fn()} />`)
    await waitFor(() => {
      expect(verdictsText(view.container)).toBe('승인 4 · 반려 1 (반려 20%)')
    })
    view.rerender(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
    await waitFor(() => {
      expect(verdictsText(view.container)).toBe('승인 6 · 반려 4 (반려 40%)')
    })
    view.rerender(html`<${PulseTaskLoopCard} win="24h" onNavigate=${vi.fn()} />`)
    await waitFor(() => {
      expect(verdictsText(view.container)).toBe('승인 4 · 반려 1 (반려 20%)')
      expect(windowPill(view.container)).toBe('24h')
    })
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
    expect(requestedWindows).toEqual(['DAY', 'WEEK'])
  })

  it('still refreshes after 24h -> 7d (unanswered) -> 24h answers with the same counts', async () => {
    const requestedWindows = stubWindowReads((winVar) => {
      if (winVar === 'WEEK') return new Promise<Response>(() => {})
      return jsonResponse({ data: { taskLoop: { ...snapshot, windowDays: 1 } } })
    })

    const card = (win: '24h' | '7d') => html`<${PulseTaskLoopCard} win=${win} onNavigate=${vi.fn()} />`
    const view = render(card('24h'))
    await waitFor(() => {
      expect(verdictsText(view.container)).toBe('승인 6 · 반려 4 (반려 40%)')
    })

    view.rerender(card('7d'))
    await waitFor(() => expect(requestedWindows).toEqual(['DAY', 'WEEK']))
    act(() => {
      resourceCache.invalidateTopics(['task'])
    })
    view.rerender(card('24h'))
    await waitFor(() => expect(requestedWindows).toEqual(['DAY', 'WEEK', 'DAY']))
    // The second 24h answer carries the same counts as the first.
    await waitFor(() => {
      expect(verdictsText(view.container)).toBe('승인 6 · 반려 4 (반려 40%)')
      expect(windowPill(view.container)).toBe('24h')
    })

    act(() => {
      void refreshTaskLoop('24h', 'manual')
    })
    await waitFor(() => expect(requestedWindows).toEqual(['DAY', 'WEEK', 'DAY', 'DAY']))
  })

  it('recovers ErrorBoundary when switching windows after a failure and refetches when returning to the failed window', async () => {
    const consoleErrorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})
    const requestedWindows: string[] = []
    let dayCalls = 0
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input: RequestInfo | URL) => {
      const parsed = new URL(String(input), 'http://localhost')
      const vars = JSON.parse(parsed.searchParams.get('variables') ?? '{}') as { window?: string }
      const winVar = vars.window ?? ''
      requestedWindows.push(winVar)
      if (winVar === 'DAY') {
        dayCalls += 1
        if (dayCalls === 1) {
          return jsonResponse({
            data: {
              taskLoop: {
                __typename: 'TaskLoopUnreadable',
                windowDays: 1,
                generatedAt: '2026-12-06T00:00:00Z',
                error: 'day log unreadable',
              },
            },
          })
        }
        return jsonResponse({
          data: { taskLoop: { ...snapshot, windowDays: 1, approved: 8, rejected: 2 } },
        })
      }
      return jsonResponse({
        data: { taskLoop: { ...snapshot, windowDays: 7, approved: 6, rejected: 4 } },
      })
    }))

    try {
      const view = render(html`<${PulseTaskLoopCard} win="24h" onNavigate=${vi.fn()} />`)
      await waitFor(() => {
        expect(view.container.querySelector('[data-testid="pulse-task-loop-error"]')?.textContent)
          .toContain('day log unreadable')
      })
      expect(requestedWindows).toEqual(['DAY'])

      // Switch to 7d: ErrorBoundary remounts cleanly and renders 7d data.
      view.rerender(html`<${PulseTaskLoopCard} win="7d" onNavigate=${vi.fn()} />`)
      await waitFor(() => {
        expect(view.container.querySelector('[data-testid="pulse-task-loop-error"]')).toBeNull()
        expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
          .toBe('승인 6 · 반려 4 (반려 40%)')
      })
      expect(requestedWindows).toEqual(['DAY', 'WEEK'])

      // Switch back to 24h: evicted failed ref triggers a fresh GET /graphql and recovers.
      view.rerender(html`<${PulseTaskLoopCard} win="24h" onNavigate=${vi.fn()} />`)
      await waitFor(() => {
        expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
          .toBe('승인 8 · 반려 2 (반려 20%)')
      })
      expect(requestedWindows).toEqual(['DAY', 'WEEK', 'DAY'])
    } finally {
      consoleErrorSpy.mockRestore()
    }
  })
})
