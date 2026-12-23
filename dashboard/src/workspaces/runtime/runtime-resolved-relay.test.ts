import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetAuthStateForTests, authSession } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isRuntimeResolvedGqlUrl, runtimeResolvedGqlBody } from '../../test-support/runtime-resolved-graphql'
import { loadRuntimeResolved } from './types'
import {
  mapRelayRuntimeResolved,
  type RelayRuntimeResolvedInput,
  type RelayRuntimeResolvedRuntime,
} from './runtime-resolved-relay'

function makeRelayRuntime(
  overrides: Partial<RelayRuntimeResolvedRuntime> = {},
): RelayRuntimeResolvedRuntime {
  return {
    runtimeId: 'openai.gpt-5',
    provider: 'OpenAI',
    providerId: 'openai',
    model: 'gpt-5',
    modelTableId: 'gpt-5',
    bindingTableKey: 'review',
    declaredReasoningEffort: 'high',
    exactBodyDeadlineMissing: false,
    exactSlotKind: 'HTTP',
    effectiveMaxContext: 200_000,
    maxContextSource: 'binding_override',
    maxOutputTokens: 16_384,
    isLocal: false,
    isDefault: true,
    credentialState: 'CONFIGURED',
    credentialReady: true,
    reviewModel: {
      modelIdentity: 'gpt-5',
      displayLabel: 'gpt-5 high',
      effectiveEffort: 'high',
      isAntigravity: false,
      status: 'ELIGIBLE',
    },
    supportsImageInput: true,
    supportsImageOutput: false,
    lastAnsweredAt: 1_700_000_500,
    quotaRest: {
      cause: 'PROVIDER_QUOTA_REFUSED',
      resetStated: true,
      until: 1_700_003_600,
    },
    failedAttempt: {
      notedAt: 1_700_000_600,
      failure: 'PROVIDER_TIMEOUT',
      recordedBy: 'sangsu',
    },
    standing: {
      state: 'DEFERRED',
      cause: 'RATE',
      until: { at: 1_700_003_600, by: 'PROVIDER' },
    },
    accountFactNotedAt: 1_700_000_700,
    admission: {
      scope: 'ADMISSION_ACCOUNT',
      declaredMax: 4,
      enforcedForRuntime: true,
      slots: { maxSlots: 4, active: 2, available: 2, queueLength: 1 },
    },
    ...overrides,
  }
}

function makeRelayInput(
  overrides: Partial<RelayRuntimeResolvedInput> = {},
): RelayRuntimeResolvedInput {
  const rt = makeRelayRuntime()
  return {
    generatedAt: '2026-12-15T00:00:00Z',
    configPath: '/ws/.masc/config/runtime.toml',
    defaultRoute: 'main',
    spareLane: null,
    defaultRuntime: rt,
    runtimes: [rt],
    lanes: [
      { laneId: 'main', declared: true, runtimeIds: ['openai.gpt-5'], order: 'FIXED' },
      { laneId: 'pool', declared: true, runtimeIds: ['openai.gpt-5', 'zai.glm'], order: 'SPREAD_BY_KEEPER' },
    ],
    exactLanes: {
      __typename: 'RuntimeExactLanesRead',
      lanes: [{ laneId: 'exact-verifier', runtimeIds: ['openai.gpt-5'] }],
    },
    assignments: [
      {
        keeper: 'sangsu',
        assignmentSource: 'EXPLICIT',
        resolved: { __typename: 'RuntimeAssignmentLane', laneId: 'main' },
      },
      {
        keeper: 'dreamer',
        assignmentSource: 'DEFAULT',
        resolved: { __typename: 'RuntimeAssignmentMissing', missing: true },
      },
      {
        keeper: 'broken',
        assignmentSource: 'EXPLICIT',
        resolved: {
          __typename: 'RuntimeAssignmentUnavailable',
          runtimeId: 'bad.rt',
          message: 'Model missing',
          providerId: 'bad',
          providerLabel: 'Bad',
          modelId: 'missing-model',
        },
      },
    ],
    media: { visionReader: 'openai.gpt-5', imageGenerator: null },
    reviewModelCatalog: {
      families: [{ modelIdentity: 'gemini-4-neon', variantModelIds: ['gemini-4-neon-high'] }],
      unspecifiedModels: ['default', 'auto'],
    },
    ...overrides,
  }
}

describe('runtime-resolved-relay', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it('maps full RuntimeResolved payload including failedAttempt, admission -> api_max_concurrent & provider_admission, quotaRest, standing, exactLanes, and assignments', () => {
    const res = mapRelayRuntimeResolved(makeRelayInput())
    expect(res.ok).toBe(true)
    if (!res.ok) return

    expect(res.value.generated_at_iso).toBe('2026-12-15T00:00:00Z')
    expect(res.value.config_path).toBe('/ws/.masc/config/runtime.toml')
    expect(res.value.default_route).toBe('main')
    expect(res.value.media).toEqual({ vision_reader: 'openai.gpt-5', image_generator: null })
    expect(res.value.lanes).toEqual([
      { id: 'main', declared: true, runtime_ids: ['openai.gpt-5'], order: 'fixed' },
      { id: 'pool', declared: true, runtime_ids: ['openai.gpt-5', 'zai.glm'], order: 'spread_by_keeper' },
    ])
    expect(res.value.exact_lanes).toEqual({
      state: 'read',
      lanes: [{ id: 'exact-verifier', runtime_ids: ['openai.gpt-5'] }],
    })
    expect(res.value.assignments).toEqual([
      { keeper: 'sangsu', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'main' } },
      { keeper: 'dreamer', assignment_source: 'default', resolved: { kind: 'missing', id: null } },
      {
        keeper: 'broken',
        assignment_source: 'explicit',
        resolved: {
          kind: 'unavailable',
          id: 'bad.rt',
          reason: {
            kind: 'missing_catalog_model',
            message: 'Model missing',
            provider_id: 'bad',
            provider_label: 'Bad',
            model_id: 'missing-model',
          },
        },
      },
    ])

    const rt = res.value.runtimes[0]!
    expect(rt).toEqual({
      id: 'openai.gpt-5',
      provider: 'OpenAI',
      provider_id: 'openai',
      model: 'gpt-5',
      model_table_id: 'gpt-5',
      binding_table_key: 'review',
      declared_reasoning_effort: 'high',
      exact_body_deadline_missing: false,
      exact_slot_kind: 'http',
      effective_max_context: 200_000,
      max_context_source: 'binding_override',
      api_max_concurrent: 4,
      max_output_tokens: 16_384,
      is_local: false,
      is_default: true,
      credential_state: 'configured',
      credential_ready: true,
      review_model: {
        model_identity: 'gpt-5',
        display_label: 'gpt-5 high',
        effective_effort: 'high',
        is_antigravity: false,
        status: 'eligible',
      },
      quota_rest: {
        cause: 'provider_quota_refused',
        reset_stated: true,
        until: 1_700_003_600,
      },
      capabilities: {
        supports_image_input: true,
        supports_image_output: false,
        vision_input: true,
        image_output: false,
      },
      supports_image_input: true,
      supports_image_output: false,
      vision_input: true,
      image_output: false,
      failed_attempt: {
        noted_at: 1_700_000_600,
        failure: 'provider_timeout',
        recorded_by: 'sangsu',
      },
      standing: {
        state: 'deferred',
        cause: 'rate',
        until: 1_700_003_600,
        until_by: 'provider',
      },
      account_fact_noted_at: 1_700_000_700,
      last_success: { started_at: null, at: 1_700_000_500 },
    })

    expect(res.value.provider_admission).toEqual([
      {
        runtime_id: 'openai.gpt-5',
        admission: {
          scope: 'process_admission_account',
          declared_max: 4,
          enforced_for_runtime: true,
          snapshot: { max_slots: 4, active: 2, available: 2, queue_length: 1 },
        },
      },
    ])
  })

  it('maps all RuntimeAttemptFailure variants and RuntimeExactLanesUnavailable cleanly', () => {
    const failures = [
      ['SERVER_ERROR', 'server_error'],
      ['PROVIDER_CAPACITY', 'provider_capacity'],
      ['NETWORK_TRANSIENT', 'network_transient'],
      ['PROVIDER_TIMEOUT', 'provider_timeout'],
    ] as const
    for (const [gqlFailure, expected] of failures) {
      const rt = makeRelayRuntime({
        failedAttempt: { notedAt: 1_700_000_100, failure: gqlFailure, recordedBy: 'driver' },
        admission: null,
        lastAnsweredAt: null,
      })
      const res = mapRelayRuntimeResolved(
        makeRelayInput({
          defaultRuntime: null,
          runtimes: [rt],
          exactLanes: { __typename: 'RuntimeExactLanesUnavailable', reason: 'registry offline' },
          assignments: [],
        }),
      )
      expect(res.ok).toBe(true)
      if (!res.ok) continue
      expect(res.value.runtimes[0]?.failed_attempt?.failure).toBe(expected)
      expect(res.value.runtimes[0]?.api_max_concurrent).toBeNull()
      expect(res.value.runtimes[0]?.last_success).toBeNull()
      expect(res.value.provider_admission).toBeUndefined()
      expect(res.value.exact_lanes).toEqual({ state: 'unavailable', reason: 'registry offline' })
    }
  })

  it('maps each runtime\'s exact slot kind as the server states it', () => {
    const res = mapRelayRuntimeResolved(
      makeRelayInput({
        runtimes: [
          makeRelayRuntime(),
          makeRelayRuntime({ runtimeId: 'claude_code.sonnet', exactSlotKind: 'CLI' }),
        ],
      }),
    )
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(res.value.runtimes.map((r) => [r.id, r.exact_slot_kind])).toEqual([
      ['openai.gpt-5', 'http'],
      ['claude_code.sonnet', 'cli'],
    ])
  })

  it('fails closed on unknown enums, unions, maxContextSource, negative admission counts, or null payload', () => {
    expect(mapRelayRuntimeResolved(null).ok).toBe(false)

    const cases: readonly RelayRuntimeResolvedInput[] = [
      makeRelayInput({ runtimes: [makeRelayRuntime({ maxContextSource: 'invented_source' })] }),
      makeRelayInput({ runtimes: [makeRelayRuntime({ credentialState: '%future added value' })] }),
      makeRelayInput({ runtimes: [makeRelayRuntime({ exactSlotKind: '%future added value' })] }),
      makeRelayInput({
        runtimes: [
          makeRelayRuntime({
            quotaRest: { cause: '%future added value', resetStated: false, until: 100 },
          }),
        ],
      }),
      makeRelayInput({
        runtimes: [
          makeRelayRuntime({
            failedAttempt: { notedAt: 100, failure: '%future added value', recordedBy: 'k' },
          }),
        ],
      }),
      makeRelayInput({
        runtimes: [
          makeRelayRuntime({
            standing: { state: '%future added value', cause: null, until: null },
          }),
        ],
      }),
      makeRelayInput({
        runtimes: [
          makeRelayRuntime({
            standing: { state: 'BLOCKED', cause: '%future added value', until: null },
          }),
        ],
      }),
      makeRelayInput({
        runtimes: [
          makeRelayRuntime({
            standing: { state: 'DEFERRED', cause: 'RATE', until: { at: 100, by: '%future added value' } },
          }),
        ],
      }),
      makeRelayInput({
        runtimes: [
          makeRelayRuntime({
            admission: {
              scope: '%future added value',
              declaredMax: 2,
              enforcedForRuntime: true,
              slots: null,
            },
          }),
        ],
      }),
      makeRelayInput({
        runtimes: [
          makeRelayRuntime({
            admission: {
              scope: 'ENDPOINT_CREDENTIAL',
              declaredMax: -1,
              enforcedForRuntime: true,
              slots: null,
            },
          }),
        ],
      }),
      makeRelayInput({ exactLanes: { __typename: '%other' } }),
      makeRelayInput({
        assignments: [
          {
            keeper: 'k',
            assignmentSource: '%future added value',
            resolved: { __typename: 'RuntimeAssignmentMissing', missing: true },
          },
        ],
      }),
      makeRelayInput({
        assignments: [
          {
            keeper: 'k',
            assignmentSource: 'DEFAULT',
            resolved: { __typename: '%other' },
          },
        ],
      }),
    ]

    for (const bad of cases) {
      const res = mapRelayRuntimeResolved(bad)
      expect(res.ok).toBe(false)
      if (!res.ok) {
        expect(res.error.kind).toBe('decode')
        expect(res.error.code).toBe('invalid_runtime_resolved')
      }
    }
  })

  it('loads via GET /graphql?operationName=RuntimeResolvedQuery and surfaces GraphQL errors', async () => {
    const seenUrls: string[] = []
    let failMode = false
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        seenUrls.push(url)
        if (isRuntimeResolvedGqlUrl(url)) {
          if (failMode) {
            return Response.json({ data: null, errors: [{ message: 'runtime resolved denied' }] })
          }
          return Response.json(
            runtimeResolvedGqlBody({
              generated_at_iso: '2026-12-15T01:00:00Z',
              config_path: 'config/runtime.toml',
              default_route: 'default',
              runtimes: [
                {
                  id: 'anthropic.claude',
                  provider: 'Anthropic',
                  provider_id: 'anthropic',
                  model: 'claude-sonnet',
                  model_table_id: 'claude-sonnet',
                  effective_max_context: 200_000,
                  max_context_source: 'capability',
                  api_max_concurrent: 3,
                  max_output_tokens: 8192,
                  is_local: false,
                  is_default: true,
                  credential_state: 'configured',
                  quota_rest: null,
                  failed_attempt: {
                    noted_at: 1_700_000_777,
                    failure: 'network_transient',
                    recorded_by: 'driver',
                  },
                  standing: { state: 'blocked', cause: 'connection', until: null, until_by: null },
                  last_success: null,
                },
              ],
              lanes: [{ id: 'default', declared: true, runtime_ids: ['anthropic.claude'] }],
              exact_lanes: { state: 'read', lanes: [] },
              assignments: [],
            }),
          )
        }
        return Response.json({ error: 'unexpected' }, { status: 404 })
      }),
    )

    const controller = new AbortController()
    const okRes = await loadRuntimeResolved(controller.signal)
    expect(okRes.ok).toBe(true)
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/resolved'))).toBe(false)
    expect(seenUrls.some(isRuntimeResolvedGqlUrl)).toBe(true)
    if (okRes.ok) {
      expect(okRes.value.runtimes[0]?.failed_attempt).toEqual({
        noted_at: 1_700_000_777,
        failure: 'network_transient',
        recorded_by: 'driver',
      })
      expect(okRes.value.runtimes[0]?.api_max_concurrent).toBe(3)
    }

    failMode = true
    const errRes = await loadRuntimeResolved(controller.signal)
    expect(errRes.ok).toBe(false)
    if (!errRes.ok) {
      expect(errRes.error.message).toContain('runtime resolved denied')
    }
  })
})
