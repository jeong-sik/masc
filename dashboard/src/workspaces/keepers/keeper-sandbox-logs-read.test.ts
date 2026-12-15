import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import {
  isKeeperSandboxLogsGqlUrl,
  keeperSandboxLogsFailure,
  keeperSandboxLogsSnapshot,
  keeperSandboxLogsVariables,
} from '../../test-support/keeper-sandbox-logs-graphql'
import { readKeeperSandboxLogs } from './keeper-sandbox-logs-read'

function graphqlAnswer(body: unknown): { fetchImpl: typeof fetch; urls: string[] } {
  const urls: string[] = []
  const fetchImpl = vi.fn(async (input: RequestInfo | URL) => {
    urls.push(String(input))
    return new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })
  })
  return { fetchImpl: fetchImpl as unknown as typeof fetch, urls }
}

beforeEach(() => {
  resetRelayEnvironmentForTest()
})

afterEach(() => {
  vi.restoreAllMocks()
  resetRelayEnvironmentForTest()
})

describe('readKeeperSandboxLogs', () => {
  it('asks Query.keeperSandboxLogs for the Keeper and the last 200 lines', async () => {
    const { fetchImpl, urls } = graphqlAnswer({ data: keeperSandboxLogsSnapshot() })
    const res = await readKeeperSandboxLogs('vm-k', { fetchImpl })
    expect(res.ok).toBe(true)
    expect(urls).toHaveLength(1)
    expect(isKeeperSandboxLogsGqlUrl(urls[0]!)).toBe(true)
    expect(keeperSandboxLogsVariables(urls[0]!)).toEqual({ keeper: 'vm-k', tail: 200 })
  })

  it('turns a snapshot into the payload the disclosure shows', async () => {
    const { fetchImpl } = graphqlAnswer({
      data: keeperSandboxLogsSnapshot({
        backend: 'docker',
        reason: null,
        instances: [
          {
            instanceId: 'cid-1',
            instanceName: 'masc-vm-k',
            running: true,
            stdout: 'container booted ok\n',
            stderr: 'minor stderr note\n',
            error: null,
          },
          { instanceId: 'cid-2', instanceName: 'masc-vm-k-old', running: null, error: 'inspect failed' },
        ],
      }),
    })
    const res = await readKeeperSandboxLogs('vm-k', { fetchImpl })
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value).toEqual({
      backend: 'docker',
      state: 'available',
      reason: null,
      reasonCode: null,
      instances: [
        {
          instanceId: 'cid-1',
          instanceName: 'masc-vm-k',
          running: true,
          stdout: 'container booted ok\n',
          stderr: 'minor stderr note\n',
          error: null,
        },
        {
          instanceId: 'cid-2',
          instanceName: 'masc-vm-k-old',
          running: null,
          stdout: '',
          stderr: '',
          error: 'inspect failed',
        },
      ],
    })
  })

  it.each([
    ['AVAILABLE', 'available'],
    ['NO_INSTANCE', 'no_instance'],
    ['NO_LOCAL_STREAM', 'no_local_stream'],
  ])('names the state %s as %s', async (state, expected) => {
    const { fetchImpl } = graphqlAnswer({
      data: keeperSandboxLogsSnapshot({ state, backend: null, reason: 'no container on this host', reasonCode: 'no_local_stream' }),
    })
    const res = await readKeeperSandboxLogs('vm-k', { fetchImpl })
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value.state).toBe(expected)
    expect(res.value.backend).toBeNull()
    expect(res.value.reason).toBe('no container on this host')
    expect(res.value.reasonCode).toBe('no_local_stream')
    expect(res.value.instances).toEqual([])
  })

  it.each([
    ['KeeperSandboxLogsNotFound', 'unknown keeper: ghost', 'not_found', 404, false],
    ['KeeperSandboxLogsMetaReadFailed', 'keeper meta unreadable', 'server', 503, true],
    ['KeeperSandboxLogsBackendFailed', 'docker logs timed out', 'server', 502, true],
  ] as const)('returns %s as a %s error carrying the server message', async (typename, message, kind, status, retryable) => {
    const { fetchImpl } = graphqlAnswer({ data: keeperSandboxLogsFailure(typename, message) })
    const res = await readKeeperSandboxLogs('ghost', { fetchImpl })
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error).toMatchObject({ kind, status, message, retryable })
  })

  it('fails the read, naming the state, when the state is one this build does not know', async () => {
    const { fetchImpl } = graphqlAnswer({ data: keeperSandboxLogsSnapshot({ state: 'NO_BACKEND' }) })
    const res = await readKeeperSandboxLogs('vm-k', { fetchImpl })
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error.kind).toBe('decode')
    expect(res.error.message).toContain('NO_BACKEND')
  })

  it('fails the read when the answer is a variant this build does not know', async () => {
    const { fetchImpl } = graphqlAnswer({ data: { keeperSandboxLogs: { __typename: 'KeeperSandboxLogsFuture' } } })
    const res = await readKeeperSandboxLogs('vm-k', { fetchImpl })
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error.kind).toBe('decode')
  })

  it.each([
    ['no instance list', { data: { keeperSandboxLogs: {
      ...keeperSandboxLogsSnapshot().keeperSandboxLogs, instances: null,
    } } }],
    ['a null instance', { data: { keeperSandboxLogs: {
      ...keeperSandboxLogsSnapshot().keeperSandboxLogs, instances: [null],
    } } }],
    ['no answer object', { data: {} }],
    ['a null answer', { data: { keeperSandboxLogs: null } }],
    ['an answer without a variant', { data: { keeperSandboxLogs: {} } }],
  ])('fails instead of showing an empty log when the response has %s', async (_label, body) => {
    const { fetchImpl } = graphqlAnswer(body)
    const res = await readKeeperSandboxLogs('vm-k', { fetchImpl })
    expect(res.ok).toBe(false)
  })

  it('returns the refusal when the session may not read this Keeper', async () => {
    const { fetchImpl } = graphqlAnswer({
      data: null,
      errors: [{ message: 'caller is not authorized for this Keeper', extensions: { code: 'FORBIDDEN' } }],
    })
    const res = await readKeeperSandboxLogs('vm-k', { fetchImpl })
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error.kind).toBe('forbidden')
    expect(res.error.message).toContain('not authorized')
  })
})
