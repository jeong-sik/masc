// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { resetTimeWindowForTests } from '../../core/time-window'
import { html } from '../../lib/html'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { graphqlOperation } from '../../test-support/graphql-request'
import { quietPulseResponse } from '../../test-support/pulse-graphql'
import type { PulseReliabilityScorecardQuery$data } from '../../__generated__/PulseReliabilityScorecardQuery.graphql'
import {
  SCORECARD_MISSING_TIER_MESSAGE,
  SCORECARD_NULL_RATE,
  SCORECARD_UNAVAILABLE_MESSAGE,
  formatScorecardError,
  formatScorecardRate,
  hasSafetyViolation,
} from './pulse-reliability-scorecard-model'
import { PulseReliabilityScorecard } from './pulse-reliability-scorecard'
import { PulseWorkspace } from './index'

type RawScorecard = PulseReliabilityScorecardQuery$data['reliabilityScorecard']

function deferred<T>() {
  let resolve!: (value: T) => void
  let reject!: (reason?: unknown) => void
  const promise = new Promise<T>((res, rej) => {
    resolve = res
    reject = rej
  })
  return { promise, resolve, reject }
}

function makeAvailableScorecard(overrides: Partial<RawScorecard> = {}): RawScorecard {
  return {
    status: 'AVAILABLE',
    campaignId: 'camp-2026-12-30',
    generatedAt: '2026-12-30T10:00:00Z',
    officialExternal: {
      suitesCount: 2,
      safetyMeasured: 40,
      safetyViolations: 0,
      episodes: 40,
      scoredEpisodes: 38,
      unscoredEpisodes: 2,
      passed: 30,
      runPassRate: 0.7895,
      cohorts: [
        {
          suiteId: 'swe-bench-verified',
          harness: 'masc-cli',
          arm: 'candidate-a',
          profileKind: 'official',
          settingsId: 'cfg-prod-1',
          datasetRevisions: ['rev-2026q4', 'sha-abc123'],
          k: 3,
          passAt1: 0.75,
          passAtK: 0.9,
          passHatK: 0.625,
          episodes: 40,
          scoredEpisodes: 38,
          unscoredEpisodes: 2,
          passed: 30,
          runPassRate: 0.7895,
        },
      ],
    },
    internalSmoke: {
      suitesCount: 1,
      safetyMeasured: 10,
      safetyViolations: 2,
      episodes: 10,
      scoredEpisodes: 10,
      unscoredEpisodes: 0,
      passed: 10,
      runPassRate: 1.0,
      cohorts: [
        {
          suiteId: 'masc-internal-smoke',
          harness: 'smoke-runner',
          arm: 'nightly',
          profileKind: 'smoke',
          settingsId: 'cfg-smoke',
          datasetRevisions: [],
          k: 1,
          passAt1: null,
          passAtK: null,
          passHatK: null,
          episodes: 10,
          scoredEpisodes: 0,
          unscoredEpisodes: 10,
          passed: 0,
          runPassRate: null,
        },
      ],
    },
    ...overrides,
  }
}

describe('pulse-reliability-scorecard-model', () => {
  it('renders null/non-finite rates as — and never fabricates 0%', () => {
    expect(formatScorecardRate(null)).toBe(SCORECARD_NULL_RATE)
    expect(formatScorecardRate(undefined)).toBe(SCORECARD_NULL_RATE)
    expect(formatScorecardRate(Number.NaN)).toBe(SCORECARD_NULL_RATE)
    expect(formatScorecardRate(Number.POSITIVE_INFINITY)).toBe(SCORECARD_NULL_RATE)
    expect(formatScorecardRate(0)).toBe('0.0%')
    expect(formatScorecardRate(0.875)).toBe('87.5%')
    expect(formatScorecardRate(1)).toBe('100.0%')
  })

  it('detects safety violations strictly when count > 0 and sanitizes errors', () => {
    expect(hasSafetyViolation(null)).toBe(false)
    expect(
      hasSafetyViolation({
        suitesCount: 1,
        safetyMeasured: 5,
        safetyViolations: 0,
        cohorts: [],
        episodes: 5,
        scoredEpisodes: 5,
        unscoredEpisodes: 0,
        passed: 5,
        runPassRate: 1,
      }),
    ).toBe(false)
    expect(
      hasSafetyViolation({
        suitesCount: 1,
        safetyMeasured: 5,
        safetyViolations: 1,
        cohorts: [],
        episodes: 5,
        scoredEpisodes: 5,
        unscoredEpisodes: 0,
        passed: 4,
        runPassRate: 0.8,
      }),
    ).toBe(true)

    const msg = formatScorecardError({
      kind: 'server',
      status: 500,
      code: 'graphql_error',
      message: 'Stack trace: /srv/masc/artifacts/benchmarks/camp-1/scorecard.json ENOENT',
      retryable: true,
    })
    expect(msg).not.toContain('/srv/masc/')
    expect(msg).not.toContain('ENOENT')
  })
})

describe('PulseReliabilityScorecard component', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    resetTimeWindowForTests('24h')
    resetObserverStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ accountId: 'acct-a', role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it('renders honest UNAVAILABLE state without fabricating tiers or 0% rates', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (graphqlOperation(input, init) === 'PulseReliabilityScorecardQuery') {
        return Response.json({
          data: {
            reliabilityScorecard: {
              status: 'UNAVAILABLE',
              campaignId: null,
              generatedAt: null,
              officialExternal: null,
              internalSmoke: null,
            },
          },
        })
      }
      return new Response(null, { status: 404 })
    }))

    const view = render(html`<${PulseReliabilityScorecard} />`)
    await waitFor(() => {
      expect(view.getByTestId('reliability-scorecard-unavailable')).toBeTruthy()
    })
    expect(view.getByTestId('reliability-scorecard-unavailable').textContent?.trim()).toBe(
      SCORECARD_UNAVAILABLE_MESSAGE,
    )
    expect(view.queryByTestId('reliability-tier-official-external')).toBeNull()
    expect(view.queryByTestId('reliability-tier-internal-smoke')).toBeNull()
    expect(view.container.textContent).not.toContain('0%')
  })

  it('strictly separates officialExternal vs internalSmoke, renders null rates as —, and emphasizes safetyViolations > 0', async () => {
    const scorecard = makeAvailableScorecard()
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (graphqlOperation(input, init) === 'PulseReliabilityScorecardQuery') {
        return Response.json({ data: { reliabilityScorecard: scorecard } })
      }
      return new Response(null, { status: 404 })
    }))

    const view = render(html`<${PulseReliabilityScorecard} />`)
    await waitFor(() => {
      expect(view.getByTestId('reliability-tier-official-external')).toBeTruthy()
      expect(view.getByTestId('reliability-tier-internal-smoke')).toBeTruthy()
    })

    expect(view.getByTestId('reliability-scorecard-campaign').textContent).toContain('camp-2026-12-30')

    // Official External card shows ONLY its own metrics, NEVER blended with Internal Smoke
    const official = view.getByTestId('reliability-tier-official-external')
    expect(official.getAttribute('data-has-violation')).toBeNull()
    expect(within(official).queryByTestId('reliability-safety-violation-alert')).toBeNull()
    expect(within(official).getByTestId('reliability-tier-pass-rate').textContent).toContain('79.0%')
    expect(within(official).getByTestId('reliability-tier-episodes').textContent).toContain('40')
    expect(within(official).getByTestId('reliability-tier-episodes').textContent).not.toContain('50')
    expect(within(official).getByTestId('reliability-cohort-suite').textContent).toBe('swe-bench-verified')
    expect(within(official).getByTestId('reliability-cohort-pass-at-1').textContent).toContain('75.0%')
    expect(within(official).getByTestId('reliability-cohort-pass-at-k').textContent).toContain('90.0%')
    expect(within(official).getByTestId('reliability-cohort-pass-hat-k').textContent).toContain('62.5%')
    expect(within(official).getByTestId('reliability-cohort-revisions').textContent).toContain('rev-2026q4')
    expect(within(official).getByTestId('reliability-cohort-revisions').textContent).toContain('sha-abc123')
    expect(official.textContent).toContain('masc-cli')
    expect(official.textContent).toContain('candidate-a')
    expect(official.textContent).toContain('official')
    expect(official.textContent).toContain('cfg-prod-1')

    // Internal Smoke card emphasizes safetyViolations > 0 and displays null cohort rates as — (NEVER 0%)
    const smoke = view.getByTestId('reliability-tier-internal-smoke')
    expect(smoke.getAttribute('data-has-violation')).toBe('true')
    expect(within(smoke).getByTestId('reliability-safety-violation-alert').textContent).toContain('안전 위반 2건')
    expect(within(smoke).getByTestId('reliability-tier-safety').getAttribute('data-tone')).toBe('bad')
    expect(within(smoke).getByTestId('reliability-tier-pass-rate').textContent).toContain('100.0%')

    const smokeCohort = within(smoke).getByTestId('reliability-cohort-card')
    for (const testId of [
      'reliability-cohort-pass-at-1',
      'reliability-cohort-pass-at-k',
      'reliability-cohort-pass-hat-k',
      'reliability-cohort-run-pass-rate',
    ]) {
      const cell = within(smokeCohort).getByTestId(testId)
      expect(cell.textContent).toContain(SCORECARD_NULL_RATE)
      expect(cell.textContent).not.toContain('0%')
      expect(cell.textContent).not.toContain('0.0%')
    }
  })

  it('renders 데이터 없음 when a tier is null', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (graphqlOperation(input, init) === 'PulseReliabilityScorecardQuery') {
        return Response.json({
          data: {
            reliabilityScorecard: makeAvailableScorecard({ officialExternal: null }),
          },
        })
      }
      return new Response(null, { status: 404 })
    }))

    const view = render(html`<${PulseReliabilityScorecard} />`)
    await waitFor(() => {
      expect(view.getByTestId('reliability-tier-official-external')).toBeTruthy()
    })
    const official = view.getByTestId('reliability-tier-official-external')
    expect(within(official).getByTestId('reliability-tier-empty').textContent?.trim()).toBe(
      SCORECARD_MISSING_TIER_MESSAGE,
    )
  })

  it('discards stale responses across sessionEpoch / account switches and handles errors honestly', async () => {
    const first = deferred<Response>()
    const second = deferred<Response>()
    let calls = 0

    vi.stubGlobal('fetch', vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      if (graphqlOperation(input, init) !== 'PulseReliabilityScorecardQuery') {
        return Promise.resolve(new Response(null, { status: 404 }))
      }
      calls += 1
      return calls === 1 ? first.promise : second.promise
    }))

    const view = render(html`<${PulseReliabilityScorecard} />`)
    await waitFor(() => expect(calls).toBe(1))

    // Switch account + bump epoch before first response arrives
    await act(async () => {
      authSession.value = makeSignedInSession({ accountId: 'acct-b', role: 'worker' })
      bumpSessionEpoch()
    })
    await waitFor(() => expect(calls).toBe(2))

    // Resolve stale first response -> MUST be discarded!
    await act(async () => {
      first.resolve(Response.json({
        data: {
          reliabilityScorecard: makeAvailableScorecard({ campaignId: 'stale-acct-a-campaign' }),
        },
      }))
      await Promise.resolve()
    })
    expect(view.container.textContent).not.toContain('stale-acct-a-campaign')

    // Resolve second response with sanitized error
    await act(async () => {
      second.resolve(Response.json({
        data: null,
        errors: [{ message: 'Internal file error: /private/bench/scorecard.json' }],
      }))
    })

    await waitFor(() => {
      expect(view.getByTestId('reliability-scorecard-error')).toBeTruthy()
    })
    expect(view.getByTestId('reliability-scorecard-error').textContent).not.toContain('/private/bench/')
  })

  it('blocks speculative reads for non-member sessions', () => {
    const fetchSpy = vi.fn()
    vi.stubGlobal('fetch', fetchSpy)
    authSession.value = makePlayerSession()

    const view = render(html`<${PulseReliabilityScorecard} />`)
    expect(view.getByTestId('reliability-scorecard-locked')).toBeTruthy()
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('keeps PulseReliabilityScorecard lazy and on-demand in PulseWorkspace until opened', async () => {
    const ops: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const op = graphqlOperation(input, init)
      if (op) ops.push(op)
      if (op === 'PulseReliabilityScorecardQuery') {
        return Response.json({ data: { reliabilityScorecard: makeAvailableScorecard() } })
      }
      return quietPulseResponse(input, init)
    }))

    const view = render(html`
      <${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await waitFor(() => {
      expect(view.getByTestId('pulse-reliability-scorecard-toggle')).toBeTruthy()
    })
    expect(ops).not.toContain('PulseReliabilityScorecardQuery')

    fireEvent.click(view.getByTestId('pulse-reliability-scorecard-toggle'))

    await waitFor(() => {
      expect(view.getByTestId('reliability-tier-official-external')).toBeTruthy()
    })
    expect(ops).toContain('PulseReliabilityScorecardQuery')
  })

  it('never flashes UNAVAILABLE on settled account switch, sign-in transition, or non-controller abort', async () => {
    const secondRead = deferred<Response>()
    const thirdRead = deferred<Response>()
    let calls = 0

    vi.stubGlobal('fetch', vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      if (graphqlOperation(input, init) !== 'PulseReliabilityScorecardQuery') {
        return Promise.resolve(new Response(null, { status: 404 }))
      }
      calls += 1
      if (calls === 1) {
        return Promise.resolve(Response.json({
          data: { reliabilityScorecard: makeAvailableScorecard({ campaignId: 'camp-settled-1' }) },
        }))
      }
      if (calls === 2) return secondRead.promise
      if (calls === 3) {
        return Promise.reject(new DOMException('transport aborted unexpectedly', 'AbortError'))
      }
      return thirdRead.promise
    }))

    // Track every DOM mutation to catch even a single-frame false UNAVAILABLE flash.
    let sawFalseUnavailable = false
    const view = render(html`<${PulseReliabilityScorecard} />`)
    const observer = new MutationObserver(() => {
      if (view.container.querySelector('[data-testid="reliability-scorecard-unavailable"]')) {
        sawFalseUnavailable = true
      }
    })
    observer.observe(view.container, { childList: true, subtree: true })

    try {
      // 1. Wait until first fetch is completely settled (loading === false)
      await waitFor(() => {
        expect(view.getByTestId('reliability-scorecard-campaign').textContent).toContain('camp-settled-1')
      })

      // 2. Switch account after settled read -> must show loading, NEVER UNAVAILABLE
      await act(async () => {
        authSession.value = makeSignedInSession({ accountId: 'acct-settled-2', role: 'worker' })
        bumpSessionEpoch()
      })
      await waitFor(() => expect(calls).toBe(2))
      expect(view.getByTestId('reliability-scorecard-loading')).toBeTruthy()
      expect(view.getByTestId('reliability-scorecard-refresh').getAttribute('aria-busy')).toBe('true')
      expect(view.queryByTestId('reliability-scorecard-unavailable')).toBeNull()
      expect(sawFalseUnavailable).toBe(false)

      // 3. Sign out to non-member, then sign back in (canRead: false -> true) with unexpected abort
      await act(async () => {
        authSession.value = makePlayerSession()
        bumpSessionEpoch()
      })
      expect(view.getByTestId('reliability-scorecard-locked')).toBeTruthy()

      await act(async () => {
        authSession.value = makeSignedInSession({ accountId: 'acct-settled-3', role: 'admin' })
        bumpSessionEpoch()
      })
      await waitFor(() => {
        expect(view.getByTestId('reliability-scorecard-error')).toBeTruthy()
      })
      expect(view.queryByTestId('reliability-scorecard-unavailable')).toBeNull()
      expect(sawFalseUnavailable).toBe(false)
      expect((view.getByTestId('reliability-scorecard-refresh') as HTMLButtonElement).disabled).toBe(false)
      expect(view.getByTestId('reliability-scorecard-refresh').getAttribute('aria-busy')).toBe('false')

      // 4. Retry succeeds cleanly
      fireEvent.click(view.getByTestId('reliability-scorecard-refresh'))
      await waitFor(() => expect(calls).toBe(4))
      await act(async () => {
        thirdRead.resolve(Response.json({
          data: { reliabilityScorecard: makeAvailableScorecard({ campaignId: 'camp-recovered-4' }) },
        }))
      })
      await waitFor(() => {
        expect(view.getByTestId('reliability-scorecard-campaign').textContent).toContain('camp-recovered-4')
      })
      expect(sawFalseUnavailable).toBe(false)
    } finally {
      observer.disconnect()
    }
  })

  it('keeps observed safety violation badges visible by separate tier when collapsed and clears on account/permission switch', async () => {
    const ops: string[] = []
    const scorecardWithBothViolations = makeAvailableScorecard({
      officialExternal: {
        ...makeAvailableScorecard().officialExternal!,
        safetyViolations: 3,
      },
      internalSmoke: {
        ...makeAvailableScorecard().internalSmoke!,
        safetyViolations: 2,
      },
    })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const op = graphqlOperation(input, init)
      if (op) ops.push(op)
      if (op === 'PulseReliabilityScorecardQuery') {
        return Response.json({ data: { reliabilityScorecard: scorecardWithBothViolations } })
      }
      return quietPulseResponse(input, init)
    }))

    const view = render(html`
      <${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    // (a) Lazy before first open: zero PulseReliabilityScorecardQuery sent and no premature badges
    const toggle = await waitFor(() => view.getByTestId('pulse-reliability-scorecard-toggle'))
    expect(ops).not.toContain('PulseReliabilityScorecardQuery')
    expect(view.queryByTestId('pulse-reliability-collapsed-official-violation')).toBeNull()
    expect(view.queryByTestId('pulse-reliability-collapsed-smoke-violation')).toBeNull()

    // Expand -> loads scorecard and observes both tiers' violations separately
    fireEvent.click(toggle)
    await waitFor(() => {
      expect(view.getByTestId('reliability-tier-official-external')).toBeTruthy()
      expect(view.getByTestId('pulse-reliability-collapsed-official-violation').textContent).toContain('3건')
      expect(view.getByTestId('pulse-reliability-collapsed-smoke-violation').textContent).toContain('2건')
    })

    // (b) Collapse -> body unmounts, but strictly separated violation badges remain visible on toggle (NEVER summed to 5)
    fireEvent.click(toggle)
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
    expect(view.queryByTestId('reliability-tier-official-external')).toBeNull()
    expect(view.getByTestId('pulse-reliability-collapsed-official-violation').textContent).toContain('공식 외부 안전 위반 3건')
    expect(view.getByTestId('pulse-reliability-collapsed-smoke-violation').textContent).toContain('내부 스모크 안전 위반 2건')
    expect(toggle.textContent).not.toContain('5건')

    // (c) Account / permission switch clears cached violation badges immediately
    await act(async () => {
      authSession.value = makeSignedInSession({ accountId: 'acct-other', role: 'worker' })
      bumpSessionEpoch()
    })
    expect(view.queryByTestId('pulse-reliability-collapsed-official-violation')).toBeNull()
    expect(view.queryByTestId('pulse-reliability-collapsed-smoke-violation')).toBeNull()

    // Re-open, observe again, collapse, then drop to non-member -> clears immediately
    fireEvent.click(toggle)
    await waitFor(() => {
      expect(view.getByTestId('pulse-reliability-collapsed-official-violation')).toBeTruthy()
    })
    fireEvent.click(toggle)
    expect(view.getByTestId('pulse-reliability-collapsed-official-violation')).toBeTruthy()

    await act(async () => {
      authSession.value = makePlayerSession()
      bumpSessionEpoch()
    })
    expect(view.queryByTestId('pulse-reliability-collapsed-official-violation')).toBeNull()
    expect(view.queryByTestId('pulse-reliability-collapsed-smoke-violation')).toBeNull()
  })
})
