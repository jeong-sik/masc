import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it, vi, afterEach } from 'vitest'
import { authSession, registerWorkspaceTargets, resetAuthStateForTests } from '../core/auth'
import { clearStoredToken, setRejectedCredentialListener, setStoredToken } from './core'
import { pruneSchedules } from './dashboard-schedule'
import {
  decodeScheduledAutomationLookup,
  fetchDashboardScheduledAutomation,
  fetchKeeperScheduledAutomation,
  normalizeScheduledAutomation,
} from './dashboard-scheduled-automation'

afterEach(() => {
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('normalizeScheduledAutomation', () => {
  it('keeps a schedule-store read failure reported as unknown, not as zero', () => {
    // Exactly what the owner emits when Schedule_store.read_state_result fails:
    // every ledger count null, status unknown, the reason carried alongside.
    const normalized = normalizeScheduledAutomation({
      schema: 'masc.dashboard.scheduled_automation.v1',
      source: 'schedule_store',
      status: 'unknown',
      schedule_store_known: false,
      schedule_store_read_error: 'schedule store read failed: corrupt ledger',
      request_count: null,
      request_limit: 20,
      truncated: false,
      counts: null,
      fsm: { state: 'unknown', active_count: null, terminal_count: null, next_due_at: null },
      requests: [],
      signals: [],
    })

    expect(normalized).toEqual({
      state: 'unavailable',
      reason: 'schedule store read failed: corrupt ledger',
    })
  })

  it('preserves a genuine zero as zero', () => {
    const normalized = normalizeScheduledAutomation({
      status: 'ok',
      schedule_store_known: true,
      schedule_store_read_error: null,
      request_count: 0,
      request_limit: 20,
      truncated: false,
      counts: {},
      fsm: { state: 'idle', active_count: 0, terminal_count: 0, next_due_at: null },
      requests: [],
      signals: [],
    })

    expect(normalized.state).toBe('available')
    if (normalized.state !== 'available') throw new Error(normalized.reason)
    expect(normalized.data.request_count).toBe(0)
    expect(normalized.data.counts).toEqual({})
    expect(normalized.data.fsm.active_count).toBe(0)
    expect(normalized.data.fsm.terminal_count).toBe(0)
    expect(normalized.page).toEqual({
      visibleCount: 0,
      totalCount: 0,
      limit: 20,
      truncated: false,
    })
  })

  it('carries populated counts through unchanged', () => {
    const normalized = normalizeScheduledAutomation({
      status: 'ok',
      schedule_store_known: true,
      schedule_store_read_error: null,
      request_count: 3,
      request_limit: 20,
      truncated: true,
      counts: { scheduled: 2, due: 1, bogus: 'not-a-number' },
      fsm: { state: 'active', active_count: 3, terminal_count: 7, next_due_at: '2026-08-11T00:00:00Z' },
      requests: [{ schedule_id: 's1' }, { schedule_id: 's2' }, { schedule_id: 's3' }],
      signals: [{ schedule_id: 's1' }],
      warnings: ['late', 42],
    })

    expect(normalized.state).toBe('available')
    if (normalized.state !== 'available') throw new Error(normalized.reason)
    expect(normalized.data.request_count).toBe(3)
    expect(normalized.data.truncated).toBe(true)
    // A non-numeric count is dropped rather than coerced to 0.
    expect(normalized.data.counts).toEqual({ scheduled: 2, due: 1 })
    expect(normalized.data.fsm.next_due_at).toBe('2026-08-11T00:00:00Z')
    expect(normalized.data.signals).toHaveLength(1)
    expect(normalized.data.warnings).toEqual(['late'])
    expect(normalized.page).toEqual({
      visibleCount: 3,
      totalCount: 3,
      limit: 20,
      truncated: true,
    })
  })

  it('fails closed when required ledger fields are omitted', () => {
    const normalized = normalizeScheduledAutomation({})
    expect(normalized).toEqual({
      state: 'unavailable',
      reason: 'schedule ledger projection is incomplete',
    })
  })

  it('does not infer a healthy zero from null counts even without an error string', () => {
    const normalized = normalizeScheduledAutomation({
      status: 'ok',
      schedule_store_known: true,
      request_count: null,
      request_limit: 20,
      truncated: false,
      counts: null,
      fsm: { state: 'unknown', active_count: null, terminal_count: null },
      requests: [],
    })

    expect(normalized.state).toBe('unavailable')
  })
})

// The server's found answer. test_dashboard_http_core.ml pins every key at
// every depth, and the kind of every value, to what
// Server_dashboard_schedule_projection writes, so a key the server adds
// fails there before it fails here.
const serverFoundAnswer = JSON.parse(
  readFileSync(resolve(__dirname, 'fixtures/scheduled-automation-lookup-found.json'), 'utf8'),
) as Record<string, unknown>

const fixtureScheduleId = String(serverFoundAnswer.schedule_id)

// The wake history of a schedule that has not woken yet, under the server's
// retention ceiling.
const NO_WAKES = {
  wakes: [],
  wake_count: 0,
  wake_retention_per_schedule: serverFoundAnswer.wake_retention_per_schedule,
}

describe('decodeScheduledAutomationLookup', () => {
  it('accepts the found answer the server writes, wake history included', () => {
    const decoded = decodeScheduledAutomationLookup(serverFoundAnswer, fixtureScheduleId)

    expect(decoded.status).toBe('found')
    expect(decoded.scheduleId).toBe(fixtureScheduleId)
    if (decoded.status !== 'found') throw new Error('unreachable')
    expect(decoded.request.schedule_id).toBe(fixtureScheduleId)
  })

  it('still refuses a key the envelope does not name', () => {
    expect(() => decodeScheduledAutomationLookup(
      { ...serverFoundAnswer, surprise: true },
      fixtureScheduleId,
    )).toThrow('envelope fields mismatch (missing=[], unknown=[surprise])')
  })

  it('accepts the owner envelope and keeps the exact request identity', () => {
    const decoded = decodeScheduledAutomationLookup({
      schema: 'masc.dashboard.scheduled_automation.lookup.v1',
      source: 'schedule_store',
      generated_at: '2026-08-14T00:00:00Z',
      status: 'found',
      schedule_id: 'sched-exact',
      request: {
        schedule_id: 'sched-exact',
        status: 'due',
        source: 'operator_request',
        payload_kind: 'keeper.review',
      },
      ...NO_WAKES,
    }, 'sched-exact')

    expect(decoded).toEqual({
      status: 'found',
      scheduleId: 'sched-exact',
      request: {
        schedule_id: 'sched-exact',
        status: 'due',
        source: 'operator_request',
        payload_kind: 'keeper.review',
      },
    })
  })

  it('rejects a request row that does not belong to the requested identity', () => {
    expect(() => decodeScheduledAutomationLookup({
      schema: 'masc.dashboard.scheduled_automation.lookup.v1',
      source: 'schedule_store',
      generated_at: '2026-08-14T00:00:00Z',
      status: 'found',
      schedule_id: 'sched-exact',
      request: {
        schedule_id: 'sched-other',
        status: 'due',
        source: 'operator_request',
      },
      ...NO_WAKES,
    }, 'sched-exact')).toThrow('request identity mismatch')
  })

  it('rejects an envelope returned for a different route identity', () => {
    expect(() => decodeScheduledAutomationLookup({
      schema: 'masc.dashboard.scheduled_automation.lookup.v1',
      source: 'schedule_store',
      generated_at: '2026-08-14T00:00:00Z',
      status: 'not_found',
      schedule_id: 'sched-other',
    }, 'sched-exact')).toThrow('envelope identity mismatch')
  })
})

describe('fetchDashboardScheduledAutomation', () => {
  it('keeps the bearer credential owner’s token refusal signal', async () => {
    const token = 'schedule-fixture-token'
    const rejected = vi.fn()
    setStoredToken(token, { source: 'manual' })
    setRejectedCredentialListener(rejected)
    vi.stubGlobal('fetch', vi.fn(async () => new Response(
      JSON.stringify({ error: 'token expired', auth_error_code: 'token_expired' }),
      { status: 401, headers: { 'content-type': 'application/json' } },
    )))
    try {
      await expect(fetchDashboardScheduledAutomation({ activeOnly: true })).rejects.toMatchObject({ status: 401 })
      await vi.waitFor(() => expect(rejected).toHaveBeenCalledWith({
        token, authErrorCode: 'token_expired', httpStatus: 401,
      }))
    } finally {
      setRejectedCredentialListener(null)
      clearStoredToken()
    }
  })

  it('requests the dedicated endpoint, not the tool inventory', async () => {
    // A fresh Response per call: a body can only be read once, and the
    // dev-token preflight consumes the first one.
    const fetchMock = vi.fn().mockImplementation(() =>
      Promise.resolve(
        new Response(JSON.stringify({ status: 'idle', request_count: 0, counts: {} }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        }),
      ),
    )
    vi.stubGlobal('fetch', fetchMock)

    await fetchDashboardScheduledAutomation()

    const requested = fetchMock.mock.calls.map(call => String(call[0]))
    expect(requested.some(url => url.includes('/api/v1/dashboard/scheduled-automation'))).toBe(true)
    expect(requested.some(url => url.includes('/api/v1/dashboard/tools'))).toBe(false)
    // The fleet page carries no selector.
    expect(requested.some(url => url.includes('active_only'))).toBe(false)
  })

  it('asks for the active-only page when told to (#52961)', async () => {
    const fetchMock = vi.fn().mockImplementation(() =>
      Promise.resolve(
        new Response(JSON.stringify({ status: 'idle', request_count: 0, counts: {} }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        }),
      ),
    )
    vi.stubGlobal('fetch', fetchMock)

    await fetchDashboardScheduledAutomation({ activeOnly: true })

    const requested = fetchMock.mock.calls.map(call => String(call[0]))
    expect(requested.some(url =>
      url.includes('/api/v1/dashboard/scheduled-automation?active_only=true'))).toBe(true)
  })

  // The server echoes what a page is narrowed to in `active_only_selector`.
  describe('the page answered against the page asked for', () => {
    const page = (selector: Record<string, unknown>) => ({
      status: 'ok',
      schedule_store_known: true,
      schedule_store_read_error: null,
      request_count: 1,
      request_limit: 20,
      truncated: false,
      counts: { scheduled: 1 },
      fsm: { state: 'active', active_count: 1, terminal_count: 0, next_due_at: null },
      requests: [{ schedule_id: 's1' }],
      signals: [],
      ...selector,
    })
    const answerWith = (body: unknown) => {
      vi.stubGlobal('fetch', vi.fn().mockImplementation(() =>
        Promise.resolve(new Response(JSON.stringify(body), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        }))))
    }

    it('takes an active-only page for an active-only read', async () => {
      answerWith(page({ active_only_selector: true }))

      const projection = await fetchDashboardScheduledAutomation({ activeOnly: true })

      expect(projection.state).toBe('available')
    })

    // A server from before the active-only page ignores the parameter and
    // sends the fleet page, with no selector field at all.
    it.each([
      ['no selector field', {}],
      ['a fleet page', { active_only_selector: false }],
    ])('does not take %s for an active-only read', async (_name, selector) => {
      answerWith(page(selector))

      const projection = await fetchDashboardScheduledAutomation({ activeOnly: true })

      expect(projection).toEqual({
        state: 'unavailable',
        reason: 'the server answered with another schedule page than the one asked for',
      })
    })

    it.each([
      ['no selector field', {}],
      ['a fleet page', { active_only_selector: false }],
    ])('takes %s for a fleet read', async (_name, selector) => {
      answerWith(page(selector))

      const projection = await fetchDashboardScheduledAutomation()

      expect(projection.state).toBe('available')
    })

    it('does not take an active-only page for a fleet read', async () => {
      answerWith(page({ active_only_selector: true }))

      const projection = await fetchDashboardScheduledAutomation()

      expect(projection.state).toBe('unavailable')
    })

    // What the store could not read is said with its own reason.
    it('keeps the reason of a page that was unavailable to begin with', async () => {
      answerWith({ status: 'unknown', schedule_store_known: false, schedule_store_read_error: 'corrupt ledger' })

      const projection = await fetchDashboardScheduledAutomation({ activeOnly: true })

      expect(projection).toEqual({ state: 'unavailable', reason: 'corrupt ledger' })
    })
  })
})

describe('fetchKeeperScheduledAutomation', () => {
  const page = (selector: Record<string, unknown>) => ({
    status: 'ok',
    schedule_store_known: true,
    schedule_store_read_error: null,
    request_count: 1,
    request_limit: 20,
    truncated: false,
    counts: { scheduled: 1 },
    fsm: { state: 'active', active_count: 1, terminal_count: 0, next_due_at: null },
    requests: [{ schedule_id: 's1' }],
    signals: [],
    ...selector,
  })
  const answerWith = (body: unknown) => {
    const fetchMock = vi.fn().mockImplementation(() =>
      Promise.resolve(new Response(JSON.stringify(body), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })))
    vi.stubGlobal('fetch', fetchMock)
    return fetchMock
  }

  it('asks for the page narrowed to the keeper wake target', async () => {
    const fetchMock = answerWith(page({ payload_target_selector: 'keeper:code-reviewer' }))

    await fetchKeeperScheduledAutomation('code-reviewer')

    const requested = fetchMock.mock.calls.map(call => String(call[0]))
    expect(requested.some(url =>
      url.includes('/api/v1/dashboard/scheduled-automation?payload_target=keeper%3Acode-reviewer'))).toBe(true)
  })

  it('takes the page the server narrowed to that Keeper', async () => {
    answerWith(page({ payload_target_selector: 'keeper:code-reviewer' }))

    const projection = await fetchKeeperScheduledAutomation('code-reviewer')

    expect(projection.state).toBe('available')
  })

  // A server that ignores the selector sends the fleet page; another Keeper's
  // page is not this one's either.
  it.each([
    ['no selector field', {}],
    ['a fleet page', { payload_target_selector: null }],
    ['another Keeper’s page', { payload_target_selector: 'keeper:code-reviewer-sister' }],
  ])('does not take %s as the Keeper’s schedules', async (_name, selector) => {
    answerWith(page(selector))

    const projection = await fetchKeeperScheduledAutomation('code-reviewer')

    expect(projection).toEqual({
      state: 'unavailable',
      reason: 'the server answered with another schedule page than the one asked for',
    })
  })
})

it('prunes on the selected workspace through the active account session', async () => {
  authSession.value = {
    kind: 'multi_account_signed_in',
    mode: 'multi_account',
    accountId: 'fixture-account',
    email: null,
    displayName: 'Fixture',
    role: 'admin',
    csrfToken: 'fixture-csrf',
    authMethods: { google: true, github: false, dev_token: false },
    workspaceId: 'default',
    readsSharedSource: false,
  }
  registerWorkspaceTargets([{ id: 'selected', label: 'Selected', baseUrl: '/ws/selected' }])
  const fetchMock = vi.fn(async (_input: RequestInfo | URL, _init?: RequestInit) => new Response(
    JSON.stringify({ ok: true, pruned_count: 2 }),
    { status: 200, headers: { 'content-type': 'application/json' } },
  ))
  vi.stubGlobal('fetch', fetchMock)

  try {
    await expect(pruneSchedules()).resolves.toEqual({ ok: true, pruned_count: 2 })
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const [url, init] = fetchMock.mock.calls[0]!
    expect(url).toBe('/ws/selected/api/v1/dashboard/schedule/prune')
    expect(init?.credentials).toBe('same-origin')
    expect(new Headers(init?.headers).get('x-masc-csrf-token')).toBe('fixture-csrf')
  } finally { resetAuthStateForTests() }
})
