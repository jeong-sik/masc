// @vitest-environment jsdom

import { graphqlOperation } from '../test-support/graphql-request'
import { commitLocalUpdate, type RecordProxy } from 'relay-runtime'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import mcpClientsQueryNode, {
  type ToolsTabMcpClientsQuery,
} from '../__generated__/ToolsTabMcpClientsQuery.graphql'
import { makeSignedInSession } from '../test-support/auth-session'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from './auth'
import { getRelayEnvironment, resetRelayEnvironmentForTest } from './relay-environment'
import { createStoreRead, storeReadOpening } from './relay-store-read'
import { resourceCache } from './resource-cache'

function jsonResponse(body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  })
}

const clientRow = (id: string, name: string) => ({
  id,
  name,
  agentType: 'mcp',
  keeperName: null,
  keeperId: null,
  status: 'ACTIVE',
  currentTask: null,
  sessionBoundAt: null,
  lastSeen: null,
  capabilities: [],
})

const answer = (clients: readonly unknown[] = []) => ({
  data: { mcpClients: { generatedAt: '2026-12-08T00:00:00Z', readFailures: [], clients } },
})

let readCount = 0

/** A read of the Tools query under a key of its own, so one test's cache entry is not another's. */
function newRead(ttlMs = 15_000, topics: readonly string[] = ['t-x']) {
  readCount += 1
  return createStoreRead<ToolsTabMcpClientsQuery>({
    key: `test:store-read:${readCount}`,
    node: mcpClientsQueryNode,
    variables: {},
    ttlMs,
    topics,
  })
}

/** Answers every GraphQL read of the query; `count` is how many were sent. */
function stubReads(respond: (nth: number) => Promise<Response> | Response): { readonly count: () => number } {
  let sent = 0
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (graphqlOperation(input, init) !== 'ToolsTabMcpClientsQuery') return jsonResponse({})
    sent += 1
    return respond(sent)
  }))
  return { count: () => sent }
}

describe('core/relay-store-read', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    vi.useRealTimers()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
  })

  it('hands the topics of its spec to the cache', async () => {
    const read = newRead(15_000, ['t-x'])
    stubReads(() => jsonResponse(answer()))
    await read.refresh('route')
    expect(resourceCache.peek(read.key)).toMatchObject({ kind: 'value', stale: false })

    expect(resourceCache.invalidateTopics(['t-x'])).toBe(1)
    expect(resourceCache.peek(read.key)).toMatchObject({ kind: 'value', stale: true })
  })

  it('hands the TTL of its spec to the cache', async () => {
    vi.useFakeTimers({ toFake: ['Date'] })
    const start = Date.UTC(2026, 11, 8)
    vi.setSystemTime(start)
    const read = newRead(1234)
    const reads = stubReads(() => jsonResponse(answer()))

    await read.refresh('route')
    expect(reads.count()).toBe(1)

    vi.setSystemTime(start + 1233)
    await read.refresh('route')
    expect(reads.count()).toBe(1)

    vi.setSystemTime(start + 1235)
    await read.refresh('route')
    expect(reads.count()).toBe(2)
  })

  it('requires a fresh answer after closing a view even inside the same session and TTL', async () => {
    const read = newRead()
    let finish!: (response: Response) => void
    const requests = stubReads(nth => nth === 1
      ? jsonResponse(answer([clientRow('c1', 'original')]))
      : new Promise(resolve => { finish = resolve }))
    await read.refresh('mount')
    expect(storeReadOpening(read).kind).toBe('readable')
    read.forget()
    expect(storeReadOpening(read).kind).toBe('reading')
    const next = read.refresh('mount')
    await vi.waitFor(() => expect(requests.count()).toBe(2))
    expect(storeReadOpening(read).kind).toBe('reading')
    finish(jsonResponse(answer()))
    await next
    expect(storeReadOpening(read).kind).toBe('readable')
  })

  it('lets the query reference go when the session epoch moves on', async () => {
    const read = newRead()
    stubReads(() => jsonResponse(answer()))
    await read.refresh('route')
    const answered = read.preparation.peek()
    if (answered.kind !== 'answered') throw new Error('the read did not answer')
    const dispose = vi.spyOn(answered.queryRef, 'dispose')

    bumpSessionEpoch()

    expect(dispose).toHaveBeenCalledTimes(1)
    expect(read.preparation.peek().kind).toBe('unprepared')
  })

  it('lets the old query reference go when a read prepares for another environment', async () => {
    const read = newRead()
    stubReads(() => jsonResponse(answer()))
    await read.refresh('route')
    const old = read.preparation.peek()
    if (old.kind !== 'answered') throw new Error('the read did not answer')
    const dispose = vi.spyOn(old.queryRef, 'dispose')

    // Another environment with no session change, so nothing else lets the
    // old reference go.
    resetRelayEnvironmentForTest()
    await read.refresh('route')

    expect(dispose).toHaveBeenCalledTimes(1)
    const next = read.preparation.peek()
    if (next.kind !== 'answered') throw new Error('the read did not answer again')
    expect(next.environment).not.toBe(old.environment)
  })

  it('keeps the answer of a read that was out when the epoch moved on out of the read', async () => {
    const read = newRead()
    let release!: (response: Response) => void
    stubReads(() => new Promise<Response>((resolve) => { release = resolve }))
    const out = read.refresh('route')
    expect(read.preparation.peek().kind).toBe('awaiting_answer')

    bumpSessionEpoch()
    release(jsonResponse(answer()))
    await out
    await new Promise((resolve) => setTimeout(resolve, 0))

    expect(read.answers.peek()).toBe(0)
    expect(read.preparation.peek().kind).toBe('unprepared')
  })

  it('leaves a read that is out alone when the answer is refused', async () => {
    const read = newRead()
    let release!: (response: Response) => void
    const reads = stubReads(() => new Promise<Response>((resolve) => { release = resolve }))
    const first = read.refresh('route')

    read.refuse()
    const joined = read.refresh('mount')
    // The read that is out was not replaced: replacing it would only start the same read again.
    expect(reads.count()).toBe(1)

    release(jsonResponse(answer()))
    await first
    await joined
    expect(reads.count()).toBe(1)
  })

  it('marks the answer stale when it is refused and no read is out', async () => {
    const read = newRead()
    const reads = stubReads(() => jsonResponse(answer()))
    await read.refresh('route')
    expect(reads.count()).toBe(1)

    // An answer the view can draw is kept for its TTL.
    await read.refresh('mount')
    expect(reads.count()).toBe(1)

    read.refuse()
    await read.refresh('mount')
    expect(reads.count()).toBe(2)
  })

  it('does not offer an answer the store holds only in part', async () => {
    const read = newRead()
    stubReads(() => jsonResponse(answer([clientRow('C-1', 'one')])))
    await read.refresh('route')
    expect(storeReadOpening(read).kind).toBe('readable')

    // Another query writes the same list with a client it knows by id and name only.
    commitLocalUpdate(getRelayEnvironment(), (store) => {
      const list = store.getRoot().getLinkedRecord('mcpClients')
      if (list === null) throw new Error('the list is not in the store')
      const known = (list.getLinkedRecords('clients') ?? []).filter(
        (record): record is RecordProxy => record !== null,
      )
      const partial = store.create('C-2', 'McpClient')
      partial.setValue('C-2', 'id')
      partial.setValue('two', 'name')
      list.setLinkedRecords([...known, partial], 'clients')
    })

    expect(storeReadOpening(read).kind).toBe('reading')
  })
})
