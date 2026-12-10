import { describe, expect, it } from 'vitest'
import {
  parseRuntimeResolvedResponse,
  RuntimeResolvedSchemaDriftError,
} from './runtime-resolved'

const validRuntime = {
  id: 'rt-a',
  provider: 'Provider A',
  provider_id: 'provider_a',
  model: 'model-a',
  effective_max_context: 128_000,
  max_context_source: 'capability',
  max_output_tokens: null,
  is_local: false,
  is_default: true,
  quota_rest: null,
  standing: { state: 'unverified', cause: null, until: null, until_by: null },
  last_success: null,
} as const

const validLane = {
  id: 'lane-x',
  declared: true,
  runtime_ids: ['rt-a', 'rt-b'],
} as const

function responseWith(runtime: Record<string, unknown>) {
  return {
    config_path: '/workspace/.masc/config/runtime.toml',
    default_route: 'rt-a',
    default_runtime: runtime,
    runtimes: [runtime],
    lanes: [],
    exact_lanes: { state: 'read', lanes: [] },
    assignments: [],
  }
}

describe('runtime-resolved schema', () => {
  it.each([
    'provider_override',
    'binding_override',
    'provider_override_clamped_by_capability',
    'binding_override_clamped_by_capability',
  ])('accepts scoped context provenance %s', (source) => {
    const parsed = parseRuntimeResolvedResponse(responseWith({
      ...validRuntime, max_context_source: source,
    }))
    if (parsed.default_runtime === null) throw new Error('expected a resolved default runtime')
    expect(parsed.default_runtime.max_context_source).toBe(source)
  })

  it.each(['process_endpoint_credential', 'process_admission_account'])(
    'keeps admission counts for %s', (scope) => {
      const entry = {
        runtime_id: 'rt-a',
        admission: {
          scope, declared_max: 1, enforced_for_runtime: true,
          snapshot: { max_slots: 1, active: 1, available: 0, queue_length: 2 },
        },
      }
      const parsed = parseRuntimeResolvedResponse({
        ...responseWith(validRuntime), provider_admission: [entry],
      })
      expect(parsed.provider_admission).toEqual([entry])
    },
  )

  it('keeps each admission pool once with its runtimes and slots', () => {
    const pools = [
      {
        pool: 'pool:1', scope: 'process_endpoint_credential', runtime_ids: ['rt-a', 'rt-b'],
        snapshot: { max_slots: 4, active: 1, available: 3, queue_length: 0 },
      },
      { pool: 'pool:2', scope: 'process_admission_account', runtime_ids: ['rt-c'], snapshot: null },
    ]
    const parsed = parseRuntimeResolvedResponse({
      ...responseWith(validRuntime), provider_admission_pools: pools,
    })
    expect(parsed.provider_admission_pools).toEqual(pools)
  })

  it('rejects a pool whose scope the dashboard does not know', () => {
    expect(() => parseRuntimeResolvedResponse({
      ...responseWith(validRuntime),
      provider_admission_pools: [
        { pool: 'pool:1', scope: 'per_request', runtime_ids: ['rt-a'], snapshot: null },
      ],
    })).toThrow()
  })

  it('accepts a complete resolved max-context contract', () => {
    const parsed = parseRuntimeResolvedResponse(responseWith(validRuntime))
    expect(parsed.default_runtime).toMatchObject(validRuntime)
    expect(parsed.default_route).toBe('rt-a')
  })

  it.each(['payment_refused', 'provider_quota_refused', 'usage_read'])(
    'accepts quota rest cause %s',
    (cause) => {
      const quota_rest = { cause, reset_stated: true, until: 1_794_500_000 }
      const parsed = parseRuntimeResolvedResponse(responseWith({ ...validRuntime, quota_rest }))
      expect(parsed.runtimes[0]?.quota_rest).toEqual(quota_rest)
    },
  )

  it('rejects a quota rest cause the dashboard does not know', () => {
    const quota_rest = { cause: 'rate_limited', reset_stated: false, until: 1_794_500_000 }
    expect(() => parseRuntimeResolvedResponse(responseWith({ ...validRuntime, quota_rest })))
      .toThrow(RuntimeResolvedSchemaDriftError)
  })

  it('rejects a runtime row without the quota rest field', () => {
    const { quota_rest: _rest, ...withoutRest } = validRuntime
    expect(() => parseRuntimeResolvedResponse(responseWith(withoutRest)))
      .toThrow(RuntimeResolvedSchemaDriftError)
  })

  it('keeps the provider id apart from its display name and requires it', () => {
    expect(parseRuntimeResolvedResponse(responseWith(validRuntime)).runtimes[0]).toMatchObject({
      provider: 'Provider A',
      provider_id: 'provider_a',
    })
    const { provider_id: _id, ...withoutId } = validRuntime
    expect(() => parseRuntimeResolvedResponse(responseWith(withoutId)))
      .toThrow(RuntimeResolvedSchemaDriftError)
  })

  it('keeps the Exact lanes with the runtime ids each walks, or why the server could not read them', () => {
    const read = parseRuntimeResolvedResponse({
      ...responseWith(validRuntime),
      exact_lanes: { state: 'read', lanes: [{ id: 'librarian_exact', runtime_ids: ['rt-a', 'cli.b'] }] },
    })
    expect(read.exact_lanes).toEqual({ state: 'read', lanes: [{ id: 'librarian_exact', runtime_ids: ['rt-a', 'cli.b'] }] })
    const unread = parseRuntimeResolvedResponse({
      ...responseWith(validRuntime),
      exact_lanes: { state: 'unavailable', reason: 'registry not published' },
    })
    expect(unread.exact_lanes).toEqual({ state: 'unavailable', reason: 'registry not published' })
  })

  it('refuses a document that does not say its Exact lanes', () => {
    const { exact_lanes: _exact, ...withoutExact } = responseWith(validRuntime)
    expect(() => parseRuntimeResolvedResponse(withoutExact)).toThrow(RuntimeResolvedSchemaDriftError)
  })

  it('requires the configured route separately from the entry runtime', () => {
    const { default_route: _route, ...missingRoute } = responseWith(validRuntime)
    expect(() => parseRuntimeResolvedResponse(missingRoute)).toThrow(RuntimeResolvedSchemaDriftError)
  })

  it('rejects an unresolved max-context instead of accepting null fallback data', () => {
    expect(() => parseRuntimeResolvedResponse(responseWith({
      ...validRuntime,
      effective_max_context: null,
      max_context_source: null,
    }))).toThrow(RuntimeResolvedSchemaDriftError)
  })

  it.each(['blocked_account', 'deferred', 'blocked', 'verified', 'unverified'] as const)(
    'keeps the standing state the server gave: %s', (state) => {
      const standing = { state, cause: null, until: null, until_by: null }
      const parsed = parseRuntimeResolvedResponse(responseWith({ ...validRuntime, standing }))
      expect(parsed.runtimes[0]?.standing).toEqual(standing)
    })

  it('keeps a deferral with its cause, its end and who set the end', () => {
    const standing = { state: 'deferred', cause: 'rate', until: 1_800, until_by: 'masc' }
    const parsed = parseRuntimeResolvedResponse(responseWith({ ...validRuntime, standing }))
    expect(parsed.runtimes[0]?.standing).toEqual(standing)
  })

  it('keeps a last success whose start its caller did not say', () => {
    const lastSuccess = { started_at: null, at: 1_500 }
    const parsed = parseRuntimeResolvedResponse(responseWith({ ...validRuntime, last_success: lastSuccess }))
    expect(parsed.runtimes[0]?.last_success).toEqual(lastSuccess)
  })

  it('rejects a runtime without its standing: the dashboard has no verdict of its own', () => {
    const { standing: _standing, ...runtime } = validRuntime
    expect(() => parseRuntimeResolvedResponse(responseWith(runtime))).toThrow(RuntimeResolvedSchemaDriftError)
  })

  it('rejects a standing state or cause the dashboard does not know', () => {
    for (const standing of [
      { state: 'usable', cause: null, until: null, until_by: null },
      { state: 'blocked', cause: 'quota', until: null, until_by: null },
    ]) {
      expect(() => parseRuntimeResolvedResponse(responseWith({ ...validRuntime, standing })))
        .toThrow(RuntimeResolvedSchemaDriftError)
    }
  })

  it('accepts a lane as its declared candidate order', () => {
    const parsed = parseRuntimeResolvedResponse({ ...responseWith(validRuntime), lanes: [validLane] })
    expect(parsed.lanes[0]).toMatchObject(validLane)
  })

  it('rejects a lane without its candidates (schema drift guard)', () => {
    const { runtime_ids: _ids, ...lane } = validLane
    expect(() => parseRuntimeResolvedResponse({ ...responseWith(validRuntime), lanes: [lane] }))
      .toThrow(RuntimeResolvedSchemaDriftError)
  })

  // A keeper assigned to a bare runtime resolves to a lane holding that
  // runtime alone (server_dashboard_runtime_resolved_json.ml), so the server
  // sends only lane, unavailable and missing.
  it('rejects an assignment target kind the server does not send', () => {
    expect(() => parseRuntimeResolvedResponse({
      ...responseWith(validRuntime),
      assignments: [{ keeper: 'k', assignment_source: 'explicit', resolved: { kind: 'single_runtime', id: 'rt-a' } }],
    })).toThrow(RuntimeResolvedSchemaDriftError)
  })

  it('rejects a lane without its declaration origin', () => {
    const { declared: _declared, ...lane } = validLane
    expect(() => parseRuntimeResolvedResponse({ ...responseWith(validRuntime), lanes: [lane] }))
      .toThrow(RuntimeResolvedSchemaDriftError)
  })

  it.each(['fixed', 'spread_by_keeper'] as const)('accepts lane ordering mode %s', (order) => {
    const parsed = parseRuntimeResolvedResponse({
      ...responseWith(validRuntime),
      lanes: [{ ...validLane, order }],
    })
    expect(parsed.lanes[0]?.order).toBe(order)
  })

  it('rejects an unknown lane ordering mode', () => {
    expect(() => parseRuntimeResolvedResponse({
      ...responseWith(validRuntime),
      lanes: [{ ...validLane, order: 'round_robin' }],
    })).toThrow(RuntimeResolvedSchemaDriftError)
  })

  it('keeps the liveness facts the server reports beside quota_rest', () => {
    const liveness = {
      credential_refused_at: 1_794_400_000,
      rate_limited: true,
      rate_limit_resets_at: 1_794_500_060,
      failed_attempt: { noted_at: 1_794_499_000, failure: 'provider_timeout', recorded_by: 'leader' },
    }
    const parsed = parseRuntimeResolvedResponse(responseWith({ ...validRuntime, ...liveness }))
    expect(parsed.runtimes[0]).toMatchObject(liveness)
  })

  it('keeps an absent liveness fact absent instead of inventing a healthy value', () => {
    const parsed = parseRuntimeResolvedResponse(responseWith(validRuntime))
    const runtime = parsed.runtimes[0]
    if (runtime === undefined) throw new Error('expected one runtime')
    expect('rate_limited' in runtime).toBe(false)
    expect('credential_refused_at' in runtime).toBe(false)
    expect('failed_attempt' in runtime).toBe(false)
  })

  it('rejects a failed attempt whose failure the dashboard does not know', () => {
    const failed_attempt = { noted_at: 1_794_499_000, failure: 'rate_limited', recorded_by: 'leader' }
    expect(() => parseRuntimeResolvedResponse(responseWith({ ...validRuntime, failed_attempt })))
      .toThrow(RuntimeResolvedSchemaDriftError)
  })

  it('keeps a runtime credential_state and reads no account usage from the public runtime document', () => {
    const parsed = parseRuntimeResolvedResponse({ ...responseWith({ ...validRuntime, credential_state: 'configured' }),
      provider_usage_windows: [{ scope: 'account:1', providers: [], state: 'not_reported_since_start', windows: [] }],
    })
    expect(parsed.runtimes[0]?.credential_state).toBe('configured')
    expect('provider_usage_windows' in parsed).toBe(false)
  })
})
