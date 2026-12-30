import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  decodeKeeperSandboxResult,
  fetchKeeperSandbox,
  fetchSandboxFleet,
  sandboxesRelayFleetQuery,
  sandboxesRelayKeeperQuery,
  type KeeperSandboxRelayResult,
} from './sandboxes-relay'
import {
  compactGraphqlQuery,
  GRAPHQL_GET_URL_LIMIT,
  resetRelayEnvironmentForTest,
} from '../core/relay-environment'
import { setServerBoot } from '../core/server-boot'
import {
  isKeeperSandboxGqlUrl,
  isSandboxesFleetGqlUrl,
  keeperSandboxForbiddenGqlBody,
  keeperSandboxFoundGqlBody,
  keeperSandboxNotFoundGqlBody,
  keeperSandboxPendingGqlBody,
  sandboxesFleetFromLegacy,
  sandboxesFleetPendingGqlBody,
  sandboxesFleetUnavailableGqlBody,
} from '../test-support/sandboxes-graphql'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function queryTextOf(node: unknown): string {
  const rec = node as { readonly params?: { readonly text?: string | null } }
  const text = rec.params?.text
  if (typeof text !== 'string' || text.trim() === '') {
    throw new Error('Expected compiled Relay query text')
  }
  return text
}

afterEach(() => {
  resetRelayEnvironmentForTest()
  setServerBoot({ kind: 'serving' })
  vi.unstubAllGlobals()
})

describe('sandboxes-relay queries', () => {
  it('stay well below the 7,500B GET URL limit and select zero bare id fields', () => {
    for (const [label, node, vars] of [
      ['SandboxesRelayFleetQuery', sandboxesRelayFleetQuery, {}],
      ['SandboxesRelayKeeperQuery', sandboxesRelayKeeperQuery, { keeper: 'alpha-keeper' }],
    ] as const) {
      const text = queryTextOf(node)
      expect(text, `${label} must not select bare id`).not.toMatch(/\bid\b/)
      const compacted = compactGraphqlQuery(text)
      const url = `/graphql?query=${encodeURIComponent(compacted)}&variables=${encodeURIComponent(JSON.stringify(vars))}`
      expect(url.length, `${label} GET URL length`).toBeLessThanOrEqual(GRAPHQL_GET_URL_LIMIT)
    }
  })
})

describe('fetchSandboxFleet', () => {
  it('reads pending, snapshot, unavailable, and FORBIDDEN answers via Query.sandboxes', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      expect(isSandboxesFleetGqlUrl(url)).toBe(true)
      return jsonResponse(sandboxesFleetPendingGqlBody())
    })
    const pendingRes = await fetchSandboxFleet({ fetchImpl: fetchMock as unknown as typeof fetch })
    expect(pendingRes).toEqual({ ok: true, value: { observation: 'pending' } })

    const snapFetch = vi.fn(async () =>
      jsonResponse(
        sandboxesFleetFromLegacy({
          probe_state: { kind: 'fresh', measured_at_unix: 1_700_000_000 },
          summary: { ssh_keepers: 2 },
          shim_parity: { status: 'matched', build_identity: 'sha-abc' },
          microvm_guests: [
            {
              keeper: 'alpha',
              guest_name: 'vm-alpha',
              presence: 'running',
              backend: 'apple_container',
              network_mode: 'policy',
              guest_size: { cpus: 4, memory_mib: 4096 },
              agent_socket: { status: 'socket_present', path_basename: 'agent.sock' },
              shim_parity: { status: 'matched', build_identity: 'sha-abc' },
            },
          ],
          ssh_pools: [],
          ssh_unbound_keepers: [],
          docker_keepers: [{ keeper: 'dock-1', network_mode: 'none' }],
          volume_gc_report: null,
          host_storage: { status: 'ok' },
          unobserved_reasons: [],
        }),
      ),
    )
    const snapRes = await fetchSandboxFleet({ fetchImpl: snapFetch as unknown as typeof fetch })
    expect(snapRes.ok).toBe(true)
    if (snapRes.ok && !('observation' in snapRes.value)) {
      expect(snapRes.value.guests).toHaveLength(1)
      expect(snapRes.value.guests[0]?.keeper).toBe('alpha')
      expect(snapRes.value.docker[0]?.keeper).toBe('dock-1')
      expect(snapRes.value.hostStorage).toEqual({ status: 'ok' })
    }

    const unavailFetch = vi.fn(async () => jsonResponse(sandboxesFleetUnavailableGqlBody('probe crashed')))
    const unavailRes = await fetchSandboxFleet({ fetchImpl: unavailFetch as unknown as typeof fetch })
    expect(unavailRes).toMatchObject({
      ok: false,
      error: { kind: 'server', status: 503, code: 'sandbox_unavailable', message: 'probe crashed' },
    })

    const forbiddenFetch = vi.fn(async () => jsonResponse(keeperSandboxForbiddenGqlBody('admin only')))
    const forbiddenRes = await fetchSandboxFleet({ fetchImpl: forbiddenFetch as unknown as typeof fetch })
    expect(forbiddenRes).toMatchObject({
      ok: false,
      error: { kind: 'forbidden', status: 403 },
    })
  })

  it('preserves 503 server_booting transport classification', async () => {
    const bootFetch = vi.fn(async () =>
      jsonResponse({ error: 'still booting', code: 'server_booting', step: 'starting_executors' }, 503),
    )
    const res = await fetchSandboxFleet({ fetchImpl: bootFetch as unknown as typeof fetch })
    expect(res).toMatchObject({
      ok: false,
      error: { kind: 'server', status: 503, code: 'server_booting', retryable: true },
    })
  })
})

describe('fetchKeeperSandbox & decodeKeeperSandboxResult', () => {
  it.each([
    [{ backend: 'microvm', guestBackend: 'apple_container', networkMode: 'INHERIT' },
      { from: 'setting', network: { kind: 'known', code: 'inherit' }, backend: { kind: 'known', code: 'apple_container' } }],
    [{ backend: 'docker' }, { from: 'setting', network: { kind: 'known', code: 'none' }, backend: null }],
    [{ backend: 'ssh_bound', channel: 'SHELL' }, { from: 'machine' }],
    [{ backend: 'ssh_bound', channel: 'FIRECRACKER_DEFAULT' }, { from: 'nowhere' }],
    [{ backend: 'ssh_bound', channel: 'FIRECRACKER_POOL' }, { from: 'nowhere' }],
    [{ backend: 'ssh_unbound' }, null],
  ] as const)('tells where the commands of %j have the internet from', async (sandbox, internet) => {
    const res = await fetchKeeperSandbox('alpha', {
      fetchImpl: async () => jsonResponse(keeperSandboxFoundGqlBody({ keeper: 'alpha', ...sandbox })),
    })
    expect(res).toMatchObject({ ok: true, value: { internet, measuredAt: 1_700_000_000 } })
  })

  it('handles Found (all 4 backends), Pending, NotFound, InvalidName, Unavailable, FORBIDDEN, and %other', async () => {
    for (const backend of ['microvm', 'docker', 'ssh_bound', 'ssh_unbound'] as const) {
      const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
        expect(isKeeperSandboxGqlUrl(String(input), 'alpha')).toBe(true)
        return jsonResponse(keeperSandboxFoundGqlBody({ keeper: 'alpha', backend }))
      })
      const res = await fetchKeeperSandbox('alpha', { fetchImpl: fetchMock as unknown as typeof fetch })
      expect(res.ok).toBe(true)
      if (res.ok && res.value !== null && res.value !== 'pending') {
        expect(res.value.keeper).toBe('alpha')
        expect(res.value.probe_kind).toBe('fresh')
        expect(res.value.summary.keeper).toBe('alpha')
        expect(res.value.toolMetrics).toMatchObject({
          state: 'measured', coverage: 'all_recorded', stats: { call_count: 0, p95_ms: null },
        })
      }
    }

    const pendingRes = await fetchKeeperSandbox('alpha', {
      fetchImpl: vi.fn(async () => jsonResponse(keeperSandboxPendingGqlBody())) as unknown as typeof fetch,
    })
    expect(pendingRes).toEqual({ ok: true, value: 'pending' })

    const notFoundRes = await fetchKeeperSandbox('alpha', {
      fetchImpl: vi.fn(async () => jsonResponse(keeperSandboxNotFoundGqlBody())) as unknown as typeof fetch,
    })
    expect(notFoundRes).toEqual({ ok: true, value: null })

    const forbiddenRes = await fetchKeeperSandbox('other', {
      fetchImpl: vi.fn(async () => jsonResponse(keeperSandboxForbiddenGqlBody('denied'))) as unknown as typeof fetch,
    })
    expect(forbiddenRes).toMatchObject({
      ok: false,
      error: {
        kind: 'forbidden',
        message: '이 Keeper의 샌드박스 상태는 소유자 또는 관리자만 조회할 수 있습니다 (403).',
      },
    })

    const invalidName = decodeKeeperSandboxResult('bad/name', {
      __typename: 'KeeperSandboxInvalidName',
      message: 'bad keeper name',
    })
    expect(invalidName).toMatchObject({ ok: false, error: { kind: 'validation', status: 400, code: 'invalid_keeper_name' } })

    const unavail = decodeKeeperSandboxResult('alpha', {
      __typename: 'KeeperSandboxUnavailable',
      message: 'backend down',
    })
    expect(unavail).toMatchObject({ ok: false, error: { kind: 'server', status: 503, code: 'sandbox_unavailable' } })

    const otherResult = decodeKeeperSandboxResult('alpha', {
      __typename: '%other',
    } as KeeperSandboxRelayResult)
    expect(otherResult).toMatchObject({ ok: false, error: { kind: 'decode' } })

    const mismatch = decodeKeeperSandboxResult('alpha', {
      __typename: 'KeeperSandboxFound',
      keeper: 'beta',
      probeState: null,
      sandbox: { __typename: '%other' },
    })
    expect(mismatch).toMatchObject({ ok: false, error: { kind: 'decode' } })
  })

  it('names a sandbox and a usage answer this build does not know', async () => {
    const sandbox = decodeKeeperSandboxResult('alpha', {
      __typename: 'KeeperSandboxFound',
      keeper: 'alpha',
      probeState: null,
      sandbox: { __typename: 'SandboxFirecrackerGuest' as '%other' },
    })
    expect(sandbox).toMatchObject({ ok: false, error: { message: expect.stringContaining('SandboxFirecrackerGuest') } })

    const body = keeperSandboxFoundGqlBody({
      keeper: 'alpha', backend: 'docker', toolMetrics: { __typename: 'SandboxToolPending' },
    })
    const usage = await fetchKeeperSandbox('alpha', { fetchImpl: async () => jsonResponse(body) })
    expect(usage).toMatchObject({ ok: false, error: { kind: 'decode' } })
  })

  it.each(['READ_FAILED', 'NOT_REQUESTED', 'CALLER_OMITTED'])(
    'retains the sandbox without making up usage for %s', async reason => {
      const body = keeperSandboxFoundGqlBody({
        keeper: 'alpha', backend: 'ssh_bound',
        toolMetrics: { __typename: 'SandboxToolUnobserved', reason },
      })
      const result = await fetchKeeperSandbox('alpha', { fetchImpl: async () => jsonResponse(body) })
      expect(result).toMatchObject({ ok: true, value: {
        keeper: 'alpha', toolMetrics: { state: 'unobserved', reason: reason.toLowerCase() },
      } })
    })

  it.each(['sandbox', 'session'])('rejects another Keeper in the %s', async level => {
    const body = keeperSandboxFoundGqlBody({ keeper: 'alpha', backend: 'ssh_bound' })
    const sandbox = body.data.keeperSandbox.sandbox as { keeper: string, session: { keeper: string } }
    const target = level === 'session' ? sandbox.session : sandbox
    target.keeper = 'beta'
    const result = await fetchKeeperSandbox('alpha', { fetchImpl: async () => jsonResponse(body) })
    expect(result).toMatchObject({ ok: false, error: { kind: 'decode' } })
  })

  const measured = (overrides: Record<string, number>) => keeperSandboxFoundGqlBody({
    keeper: 'alpha', backend: 'docker',
    toolMetrics: {
      __typename: 'SandboxToolMeasurement', coverage: 'ATTRIBUTED_ONLY',
      stats: {
        callCount: 4, failureCount: 1, deferredCount: 2, failureUnclassifiedCount: 0,
        failureClasses: {
          dependencyUnavailable: 1, policyRejection: 0, runtimeFailure: 0,
          workflowRejection: 0, operatorCancelled: 0,
        },
        totalMs: 42, p50Ms: 8, p95Ms: 20, maxMs: 20, ...overrides,
      },
    },
  })

  it('preserves partial attribution and deferred counts', async () => {
    const result = await fetchKeeperSandbox('alpha', { fetchImpl: async () => jsonResponse(measured({})) })
    expect(result).toMatchObject({ ok: true, value: { toolMetrics: {
      state: 'measured', coverage: 'attributed_only',
      stats: { call_count: 4, failure_count: 1, deferred_count: 2, p95_ms: 20 },
    } } })
  })

  it.each([
    ['callCount', -1], ['deferredCount', 4], ['failureUnclassifiedCount', 1],
    ['failureCount', 0.5], ['p50Ms', 30], ['maxMs', 12], ['totalMs', 1],
  ] as const)('rejects inconsistent %s', async (name, value) => {
    const result = await fetchKeeperSandbox('alpha', {
      fetchImpl: async () => jsonResponse(measured({ [name]: value })),
    })
    expect(result).toMatchObject({ ok: false, error: { kind: 'decode' } })
  })

  it('preserves the configured endpoint when the catalog could not be read', async () => {
    const body = keeperSandboxFoundGqlBody({ keeper: 'alpha', backend: 'ssh_unbound' })
    Object.assign(body.data.keeperSandbox.sandbox as object, {
      bindingState: 'CATALOG_UNAVAILABLE', remoteEndpoint: 'build',
    })
    const result = await fetchKeeperSandbox('alpha', { fetchImpl: async () => jsonResponse(body) })
    expect(result).toMatchObject({ ok: true, value: { summary: {
      binding_state: 'catalog_unavailable', remote_endpoint: 'build',
    } } })
  })

  it.each([
    [{ __typename: 'SandboxPayloadFinished', atUnix: 1700000000, processStatus: 'EXITED', code: 0 },
      { kind: 'payload_finished', at_unix: 1700000000, process_status: 'exited', code: 0 }],
    [{ __typename: 'SandboxDispatchFailed', atUnix: 1700000010, failure: 'LOCAL_TIMEOUT', detail: 'timeout' },
      { kind: 'dispatch_failed', at_unix: 1700000010, failure: 'local_timeout', detail: 'timeout' }],
  ] as const)('retains the raw last dispatch kind in Keeper details for %j', async (dispatch, expected) => {
    const body = keeperSandboxFoundGqlBody({ keeper: 'alpha', backend: 'ssh_bound' })
    const sandbox = body.data.keeperSandbox.sandbox as { session: { lastDispatch: unknown } }
    sandbox.session.lastDispatch = dispatch
    const result = await fetchKeeperSandbox('alpha', { fetchImpl: async () => jsonResponse(body) })
    expect(result).toMatchObject({ ok: true, value: { summary: { session: { last_dispatch: expected } } } })
  })

  it.each([
    [{ __typename: 'SandboxSocketPresent', pathBasename: 'agent.sock' }, true],
    [{ __typename: 'SandboxSocketAbsent', pathBasename: 'agent.sock' }, false],
    [{ __typename: 'SandboxSocketNonSocket', fileKind: 'regular' }, true],
    [{ __typename: 'SandboxSocketUnreadable', unreadable: true }, false],
  ] as const)('keeps reported socket existence and an explicitly absent volume name for %j', async (socket, exists) => {
    const body = keeperSandboxFoundGqlBody({ keeper: 'alpha', backend: 'microvm' })
    Object.assign(body.data.keeperSandbox.sandbox as object, {
      agentSocket: socket,
      volume: { __typename: 'SandboxWorkVolumeInvalid', detail: 'unavailable' },
    })
    const result = await fetchKeeperSandbox('alpha', { fetchImpl: async () => jsonResponse(body) })
    expect(result).toMatchObject({ ok: true, value: { summary: {
      agent_socket: { exists }, volume: { name: null, status: 'invalid', detail: 'unavailable' },
    } } })
  })
})
