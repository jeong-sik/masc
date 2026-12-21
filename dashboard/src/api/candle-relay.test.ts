import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import candleTabLedgerQuery from '../__generated__/CandleTabLedgerQuery.graphql'
import goalCandleObservationQuery from '../__generated__/GoalCandleObservationQuery.graphql'
import keeperCandleLedgerQuery from '../__generated__/KeeperCandleLedgerQuery.graphql'
import pulseCandleLedgerQuery from '../__generated__/PulseCandleLedgerQuery.graphql'
import { authSession, resetAuthStateForTests } from '../core/auth'
import { GRAPHQL_GET_URL_LIMIT, buildGraphqlGetPath } from '../core/graphql-request'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'
import { makeSignedInSession } from '../test-support/auth-session'
import { persistedText } from '../test-support/persisted-documents'
import {
  gqlCandleLedgerReady,
  gqlCandleLedgerUnavailable,
  gqlGoalCandleInvalidWorkspace,
  gqlGoalCandleObserved,
  gqlGoalCandleWorkspaceMismatch,
  parseCandleGraphqlRequest,
} from '../test-support/candle-graphql'
import {
  fetchCandleTabLedger,
  fetchGoalCandleObservation,
  fetchKeeperCandleLedger,
  fetchPulseCandleDigest,
  mapRelayCandleTabLedger,
  mapRelayGoalCandleObservation,
  mapRelayKeeperCandleLedger,
  mapRelayPulseCandleDigest,
} from './candle-relay'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

describe('Candle Relay GraphQL readers (Query.candleLedger + Query.goalCandle)', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('keeps all 4 Candle Relay GET URLs well under GRAPHQL_GET_URL_LIMIT with zero bare id selections', () => {
    const cases = [
      {
        artifact: candleTabLedgerQuery,
        vars: { limit: 100 },
      },
      {
        artifact: goalCandleObservationQuery,
        vars: {
          goalId: 'goal-12345',
          expectedBasePath: '/srv/masc/workspace',
          expectedMascRoot: '/srv/masc/workspace/.masc',
        },
      },
      {
        artifact: pulseCandleLedgerQuery,
        vars: { limit: 20 },
      },
      {
        artifact: keeperCandleLedgerQuery,
        vars: { keeper: 'code-reviewer-sister', limit: 100 },
      },
    ] as const

    for (const { artifact, vars } of cases) {
      const text = persistedText(artifact)
      expect(text.length).toBeGreaterThan(0)
      expect(text).not.toMatch(/(?<![A-Za-z0-9_])id(?![A-Za-z0-9_])/)
      const getPath = buildGraphqlGetPath({ kind: 'text', text }, vars, artifact.params.name)
      expect(getPath.length).toBeLessThanOrEqual(GRAPHQL_GET_URL_LIMIT)
    }
  })

  it('preserves 64-bit decimal String! milli-Candle values without precision loss across all ledger readers', () => {
    const bigIssued = '9007199254740993123'
    const bigDecayed = '9007199254740993001'
    const bigBalance = '9007199254740993005'

    const tabRes = mapRelayCandleTabLedger({
      __typename: 'CandleLedgerReady',
      ledgerState: 'PRESENT',
      totalEvents: 2,
      balanceError: null,
      policy: {
        configuration: 'ENABLED',
        disabledReason: null,
        pricingMode: 'FIXED',
        halfLife: { mode: 'DECAY', halfLifeHours: 168, halfLifeSec: 604800 },
      },
      supply: {
        issuedMilli: bigIssued,
        burnedMilli: '0',
        circulatingMilli: bigDecayed,
        totalSupplyMilli: bigIssued,
        activeKeepers: 1,
      },
      balances: [
        {
          keeper: 'sangsu',
          balanceMilli: bigBalance,
          decayedMilli: bigDecayed,
          lastEventUnix: 1732430000,
          ownedItems: ['crown'],
          equipped: { face: null, neck: null, head: 'crown', hand: null, base: null, back: null },
        },
      ],
      diagnostics: {
        unattributedCount: 0,
        backlogFencedCount: 0,
        zeroLinkedTasksGoals: 0,
        heldWindowsCount: 0,
        items: [],
      },
      recentEvents: [
        {
          seq: 1,
          atUnix: 1732400000,
          atRfc3339: '2026-11-24T00:00:00Z',
          kind: 'PAID',
          totalMilli: '30000',
          amountMilli: null,
          allocations: [{ amountMilli: '30000' }],
        },
      ],
    })
    expect(tabRes.ok).toBe(true)
    if (tabRes.ok) {
      expect(tabRes.value.supply.issuedMilliRaw).toBe(bigIssued)
      expect(tabRes.value.supply.circulatingMilliRaw).toBe(bigDecayed)
      expect(tabRes.value.balances[0]?.balanceMilliRaw).toBe(bigBalance)
      expect(tabRes.value.balances[0]?.decayedMilliRaw).toBe(bigDecayed)
    }

    const pulseRes = mapRelayPulseCandleDigest({
      __typename: 'CandleLedgerReady',
      ledgerState: 'PRESENT',
      totalEvents: 2,
      policy: {
        configuration: 'ENABLED',
        disabledReason: null,
        pricingMode: 'FIXED',
        halfLife: { mode: 'DECAY', halfLifeHours: 168 },
      },
      supply: {
        issuedMilli: bigIssued,
        burnedMilli: '0',
        circulatingMilli: bigDecayed,
        activeKeepers: 1,
      },
    })
    expect(pulseRes.ok).toBe(true)
    if (pulseRes.ok) {
      expect(pulseRes.value.issued_milli).toBe(bigIssued)
      expect(pulseRes.value.circulating_milli).toBe(bigDecayed)
    }

    const keeperRes = mapRelayKeeperCandleLedger(
      {
        __typename: 'CandleLedgerReady',
        ledgerState: 'PRESENT',
        totalEvents: 2,
        balanceError: null,
        policy: {
          configuration: 'ENABLED',
          disabledReason: null,
          pricingMode: 'FIXED',
          halfLife: { mode: 'DECAY', halfLifeHours: 168 },
        },
        supply: {
          issuedMilli: bigIssued,
          burnedMilli: '0',
          circulatingMilli: bigDecayed,
        },
        balances: [
          {
            keeper: 'sangsu',
            balanceMilli: bigBalance,
            decayedMilli: bigDecayed,
            lastEventUnix: 1732430000,
            ownedItems: ['crown'],
          },
        ],
        recentEvents: [
          {
            seq: 2,
            atUnix: 1732430000,
            atRfc3339: '2026-11-24T08:00:00Z',
            kind: 'PURCHASED',
            item: 'crown',
            slot: null,
            choice: null,
            equipped: true,
            goalId: null,
            amountMilli: '9000',
            reason: null,
          },
        ],
      },
      'sangsu',
    )
    expect(keeperRes.ok).toBe(true)
    if (keeperRes.ok) {
      expect(keeperRes.value.balance?.balance_milli).toBe(bigBalance)
      expect(keeperRes.value.balance?.decayed_milli).toBe(bigDecayed)
      expect(keeperRes.value.supply?.issued_milli).toBe(bigIssued)
      expect(keeperRes.value.recent_events[0]?.summary).toBe('crown · 9.000 C · 착용')
    }
  })

  it('surfaces CandleLedgerUnavailable as retryable 503 server error and fails closed on %other / %future added value', () => {
    const unavail = mapRelayCandleTabLedger({
      __typename: 'CandleLedgerUnavailable',
      reason: 'ledger lock busy',
    })
    expect(unavail.ok).toBe(false)
    if (!unavail.ok) {
      expect(unavail.error.kind).toBe('server')
      expect(unavail.error.status).toBe(503)
      expect(unavail.error.message).toBe('ledger lock busy')
    }

    const otherTab = mapRelayCandleTabLedger({ __typename: '%other' })
    expect(otherTab.ok).toBe(false)
    if (!otherTab.ok) expect(otherTab.error.kind).toBe('decode')

    const otherPulse = mapRelayPulseCandleDigest({ __typename: '%other' })
    expect(otherPulse.ok).toBe(false)
    if (!otherPulse.ok) expect(otherPulse.error.kind).toBe('decode')

    const otherKeeper = mapRelayKeeperCandleLedger({ __typename: '%other' }, 'sangsu')
    expect(otherKeeper.ok).toBe(false)
    if (!otherKeeper.ok) expect(otherKeeper.error.kind).toBe('decode')

    const futureState = mapRelayPulseCandleDigest({
      __typename: 'CandleLedgerReady',
      ledgerState: '%future added value',
      totalEvents: 0,
      policy: {
        configuration: 'OFF',
        disabledReason: null,
        pricingMode: 'OFF',
        halfLife: { mode: 'OFF', halfLifeHours: null },
      },
      supply: { issuedMilli: '0', burnedMilli: '0', circulatingMilli: '0', activeKeepers: 0 },
    })
    expect(futureState.ok).toBe(false)
    if (!futureState.ok) expect(futureState.error.kind).toBe('decode')
  })

  it('maps GoalCandleWorkspaceMismatch (409), GoalCandleInvalidWorkspace (400), and %other / %future added value cleanly', () => {
    const mismatch = mapRelayGoalCandleObservation(
      { __typename: 'GoalCandleWorkspaceMismatch', message: 'workspace moved to /other' },
      'goal-1',
    )
    expect(mismatch.ok).toBe(false)
    if (!mismatch.ok) {
      expect(mismatch.error.kind).toBe('conflict_cas')
      expect(mismatch.error.status).toBe(409)
      expect(mismatch.error.code).toBe('workspace_precondition_failed')
      expect(mismatch.error.message).toBe('workspace moved to /other')
    }

    const invalid = mapRelayGoalCandleObservation(
      { __typename: 'GoalCandleInvalidWorkspace', message: 'expected_base_path must be non-empty' },
      'goal-1',
    )
    expect(invalid.ok).toBe(false)
    if (!invalid.ok) {
      expect(invalid.error.kind).toBe('validation')
      expect(invalid.error.status).toBe(400)
      expect(invalid.error.code).toBe('invalid_workspace_precondition')
    }

    const unknownUnion = mapRelayGoalCandleObservation({ __typename: '%other' }, 'goal-1')
    expect(unknownUnion.ok).toBe(false)
    if (!unknownUnion.ok) expect(unknownUnion.error.kind).toBe('decode')

    const unknownEnum = mapRelayGoalCandleObservation(
      {
        __typename: 'GoalCandleObserved',
        goalId: 'goal-1',
        configuration: 'ENABLED',
        executionState: 'NOT_OBSERVED',
        executionReason: 'no_complete_goal_request_index',
        observationJson: JSON.stringify({ goal_id: 'goal-1' }),
        ledger: {
          state: '%future added value',
          unavailableReason: null,
          payout: null,
        },
      },
      'goal-1',
    )
    expect(unknownEnum.ok).toBe(false)
    if (!unknownEnum.ok) expect(unknownEnum.error.kind).toBe('decode')
  })

  it('sends GET /graphql queries with exact variables and propagates FORBIDDEN authz errors', async () => {
    const calls: Array<{ method: string; op: string; vars: Record<string, unknown> }> = []
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const parsed = parseCandleGraphqlRequest(input, init)
        if (!parsed) return jsonResponse({})
        calls.push({ method: init?.method ?? 'GET', op: parsed.op, vars: parsed.vars })
        if (parsed.op === 'CandleTabLedgerQuery') {
          return jsonResponse({ data: gqlCandleLedgerReady({ totalEvents: 3 }) })
        }
        if (parsed.op === 'PulseCandleLedgerQuery') {
          return jsonResponse({ data: gqlCandleLedgerUnavailable('corrupt line 4') })
        }
        if (parsed.op === 'KeeperCandleLedgerQuery') {
          return jsonResponse({ data: gqlCandleLedgerReady({ totalEvents: 1 }) })
        }
        if (parsed.op === 'GoalCandleObservationQuery') {
          if (parsed.vars.goalId === 'goal-mismatch') {
            return jsonResponse({ data: gqlGoalCandleWorkspaceMismatch('wrong workspace') })
          }
          if (parsed.vars.goalId === 'goal-invalid') {
            return jsonResponse({ data: gqlGoalCandleInvalidWorkspace('empty path') })
          }
          if (parsed.vars.goalId === 'goal-forbidden') {
            return jsonResponse({
              data: null,
              errors: [{ message: 'Admin permission required', extensions: { code: 'FORBIDDEN' } }],
            })
          }
          return jsonResponse({ data: gqlGoalCandleObserved({ goalId: String(parsed.vars.goalId) }) })
        }
        return jsonResponse({})
      }),
    )

    const tab = await fetchCandleTabLedger(100)
    expect(tab.ok).toBe(true)

    const pulse = await fetchPulseCandleDigest(undefined, 20)
    expect(pulse.ok).toBe(false)
    if (!pulse.ok) expect(pulse.error.status).toBe(503)

    const keeper = await fetchKeeperCandleLedger('sangsu', 50)
    expect(keeper.ok).toBe(true)

    const obs = await fetchGoalCandleObservation({
      goalId: 'goal-held-1',
      expectedBasePath: '/work',
      expectedMascRoot: '/work/.masc',
    })
    expect(obs.ok).toBe(true)
    if (obs.ok) {
      expect(obs.value.held).toEqual({
        requestId: 'request-1',
        verificationRunId: 'verification-2',
      })
    }

    const mismatch = await fetchGoalCandleObservation({
      goalId: 'goal-mismatch',
      expectedBasePath: '/work',
      expectedMascRoot: '/work/.masc',
    })
    expect(mismatch.ok).toBe(false)
    if (!mismatch.ok) expect(mismatch.error.status).toBe(409)

    const invalid = await fetchGoalCandleObservation({
      goalId: 'goal-invalid',
      expectedBasePath: '',
      expectedMascRoot: '',
    })
    expect(invalid.ok).toBe(false)
    if (!invalid.ok) expect(invalid.error.status).toBe(400)

    const forbidden = await fetchGoalCandleObservation({
      goalId: 'goal-forbidden',
      expectedBasePath: '/work',
      expectedMascRoot: '/work/.masc',
    })
    expect(forbidden.ok).toBe(false)
    if (!forbidden.ok) {
      expect(forbidden.error.kind).toBe('forbidden')
      expect(forbidden.error.status).toBe(403)
    }

    expect(calls.every((c) => c.method === 'GET')).toBe(true)
    expect(calls.map((c) => c.op)).toEqual([
      'CandleTabLedgerQuery',
      'PulseCandleLedgerQuery',
      'KeeperCandleLedgerQuery',
      'GoalCandleObservationQuery',
      'GoalCandleObservationQuery',
      'GoalCandleObservationQuery',
      'GoalCandleObservationQuery',
    ])
  })
})
