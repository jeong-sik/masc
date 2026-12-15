import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import {
  isKeeperPersonalMemoryGqlUrl,
  keeperPersonalMemoryFromLegacy,
  keeperPersonalMemoryReadError,
  keeperPersonalMemoryVariables,
} from '../../test-support/keeper-personal-memory-graphql'
import { fetchKeeperPersonalMemoryApi } from './keeper-personal-memory-api'

const KEEPER = 'code-reviewer-sister'
const MEMORY_ID = `sha256-personal:${'a'.repeat(64)}`

const row = {
  memory_id: MEMORY_ID,
  account: { kind: 'discord_user', version: 1, user_id: '900000000000000001' },
  account_name: 'person one',
  server_name: null,
  channel_name: null,
  conversation: { kind: 'discord', guild_id: '900000000000000003', channel_id: '900000000000000002' },
  claim: 'reply to this account in Korean',
  first_seen: 1_700_000_000.5,
  last_seen: 1_700_000_100,
  evidence_message_ids: ['900000000000000004'],
}

function graphqlAnswer(body: unknown): {
  fetchImpl: typeof fetch
  urls: string[]
  inits: (RequestInit | undefined)[]
} {
  const urls: string[] = []
  const inits: (RequestInit | undefined)[] = []
  const fetchImpl = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    urls.push(String(input))
    inits.push(init)
    return new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })
  })
  return { fetchImpl: fetchImpl as unknown as typeof fetch, urls, inits }
}

// `fetchKeeperPersonalMemoryApi` takes no fetch of its own: the read goes through the page's `fetch`.
function serve(body: unknown): { urls: string[]; inits: (RequestInit | undefined)[] } {
  const { fetchImpl, urls, inits } = graphqlAnswer(body)
  vi.stubGlobal('fetch', fetchImpl)
  return { urls, inits }
}

beforeEach(() => {
  resetRelayEnvironmentForTest()
})

afterEach(() => {
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
  resetRelayEnvironmentForTest()
})

describe('fetchKeeperPersonalMemoryApi', () => {
  it('asks Query.keeperPersonalMemory for the Keeper', async () => {
    const { urls } = serve(keeperPersonalMemoryFromLegacy({ keeper: KEEPER, present: false }))
    const res = await fetchKeeperPersonalMemoryApi(KEEPER)
    expect(res.ok).toBe(true)
    expect(urls).toHaveLength(1)
    expect(isKeeperPersonalMemoryGqlUrl(urls[0]!)).toBe(true)
    expect(keeperPersonalMemoryVariables(urls[0]!)).toEqual({ keeper: KEEPER })
  })

  it('keeps private rows out of the browser cache', async () => {
    const { inits } = serve(keeperPersonalMemoryFromLegacy({ keeper: KEEPER, present: true, revision: 4, facts: [row] }))
    await fetchKeeperPersonalMemoryApi(KEEPER)
    expect(inits).toHaveLength(1)
    expect(inits[0]?.cache).toBe('no-store')
  })

  it('reads an absent inventory', async () => {
    serve(keeperPersonalMemoryFromLegacy({ keeper: KEEPER, present: false }))
    const res = await fetchKeeperPersonalMemoryApi(KEEPER)
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value).toEqual({ keeper: KEEPER, present: false })
  })

  it('reads the rows of a present inventory under the names the screen uses', async () => {
    serve(keeperPersonalMemoryFromLegacy({ keeper: KEEPER, present: true, revision: 4, facts: [row] }))
    const res = await fetchKeeperPersonalMemoryApi(KEEPER)
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value).toEqual({ keeper: KEEPER, present: true, revision: 4, facts: [row] })
  })

  it('returns the server read error as a server error with its text', async () => {
    serve(keeperPersonalMemoryReadError(KEEPER, 'personal inventory unreadable'))
    const res = await fetchKeeperPersonalMemoryApi(KEEPER)
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error).toMatchObject({ kind: 'server', status: 500, message: 'personal inventory unreadable' })
  })

  it.each([
    ['an account version this build does not know', { ...row, account: { ...row.account, version: 2 } }],
    ['a connector kind this build does not know', { ...row, conversation: { ...row.conversation, kind: 'slack' } }],
    ['a memory id that is not a personal id', { ...row, memory_id: 'sha256:abc' }],
    ['no evidence message', { ...row, evidence_message_ids: [] }],
  ])('fails the whole read on %s', async (_label, bad) => {
    serve(keeperPersonalMemoryFromLegacy({ keeper: KEEPER, present: true, revision: 4, facts: [row, bad] }))
    const res = await fetchKeeperPersonalMemoryApi(KEEPER)
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error.kind).toBe('decode')
  })

  it('fails when the answer is for another Keeper', async () => {
    serve(keeperPersonalMemoryFromLegacy({ keeper: 'someone-else', present: false }))
    const res = await fetchKeeperPersonalMemoryApi(KEEPER)
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error.message).toContain('Keeper')
  })

  it('fails when the answer is a variant this build does not know', async () => {
    serve({ data: { keeperPersonalMemory: { __typename: 'KeeperPersonalMemoryFuture' } } })
    const res = await fetchKeeperPersonalMemoryApi(KEEPER)
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error.kind).toBe('decode')
  })

  it.each([
    ...[null, [null], [{ account: null }], [{ account: {}, conversation: null }]].map<[string, unknown]>((facts) => [
      `malformed facts ${JSON.stringify(facts)}`,
      { data: { keeperPersonalMemory: {
        __typename: 'KeeperPersonalMemoryPresent', keeper: KEEPER, present: true, revision: 1, facts,
      } } },
    ]),
    ['no answer object', { data: {} }],
    ['a null answer', { data: { keeperPersonalMemory: null } }],
    ['an answer without a variant', { data: { keeperPersonalMemory: {} } }],
  ])('fails instead of showing an absent memory when the response has %s', async (_label, body) => {
    serve(body)
    const res = await fetchKeeperPersonalMemoryApi(KEEPER)
    expect(res.ok).toBe(false)
  })

  it('returns the refusal when the session may not read this Keeper privately', async () => {
    serve({
      data: null,
      errors: [{ message: 'caller is not authorized for this Keeper', extensions: { code: 'FORBIDDEN' } }],
    })
    const res = await fetchKeeperPersonalMemoryApi(KEEPER)
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error.kind).toBe('forbidden')
  })
})
