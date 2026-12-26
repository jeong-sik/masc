import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { isLogsReadGqlUrl, logsReadData, logsReadVariables } from '../../test-support/logs-read-graphql'
import { readLogsSnapshot } from './logs-read'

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

describe('readLogsSnapshot', () => {
  // Relay sends a declared variable the read did not set as `null`; the server reads `null` as no installation.
  it('asks Query.dashboardLogs for the limit and no installation when none is named', async () => {
    const { fetchImpl, urls } = graphqlAnswer({ data: logsReadData([]) })
    const res = await readLogsSnapshot({ limit: 200 }, { fetchImpl })
    expect(res.ok).toBe(true)
    expect(urls).toHaveLength(1)
    expect(isLogsReadGqlUrl(urls[0]!)).toBe(true)
    expect(logsReadVariables(urls[0]!)).toEqual({ limit: 200, installation: null })
  })

  it('names the installation in the variables, so the server reads the daily files', async () => {
    const { fetchImpl, urls } = graphqlAnswer({ data: logsReadData([], { installation: 'browser-ego', unreadableRows: 3 }) })
    const result = await readLogsSnapshot({ limit: 200, installation: 'browser-ego' }, { fetchImpl })
    expect(result).toEqual({ ok: true, value: { entries: [], unreadableRows: 3 } })
    expect(logsReadVariables(urls[0]!)).toEqual({ limit: 200, installation: 'browser-ego' })
  })

  it.each([
    { source: 'MASC_LOG_RING' },
    { query: { installation: 'other', unreadableRows: 0 } },
    { query: { installation: 'one', unreadableRows: null } },
    { query: { installation: 'one', unreadableRows: -1 } },
  ])('refuses an empty answer with the wrong scope or count %o', async change => {
    const data = logsReadData([], { installation: 'one', unreadableRows: 0 })
    const { fetchImpl } = graphqlAnswer({ data: { dashboardLogs: { ...data.dashboardLogs, ...change } } })
    const result = await readLogsSnapshot({ limit: 200, installation: 'one' }, { fetchImpl })
    expect(result).toMatchObject({ ok: false, error: { kind: 'decode' } })
  })

  it.each(['{}', '{"installation_id":"two"}', 'null'])('rejects a mixed installation response with %s', async detailsJson => {
    const { fetchImpl } = graphqlAnswer({ data: logsReadData([
      { detailsJson: '{"installation_id":"one"}' }, { detailsJson },
    ], { installation: 'one', unreadableRows: 0 }) })
    const res = await readLogsSnapshot({ limit: 200, installation: 'one' }, { fetchImpl })
    expect(res).toMatchObject({ ok: false, error: { kind: 'decode' } })
  })

  it('turns a row into a timeline entry with its sequence, clock, keeper and parsed details', async () => {
    const { fetchImpl } = graphqlAnswer({
      data: logsReadData([
        {
          seq: 41,
          ts: '2026-11-25T00:00:01Z',
          level: 'WARN',
          source: 'structured',
          module: 'keeper_runtime',
          keeperName: 'sangsu',
          turnId: 7,
          message: 'slow turn',
          detailsJson: '{"turn":7,"phase":"tool"}',
        },
      ]),
    })
    const res = await readLogsSnapshot({ limit: 200 }, { fetchImpl })
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value.unreadableRows).toBeNull()
    expect(res.value.entries).toEqual([
      {
        id: 'log:41',
        kind: 'LOG',
        seq: 41,
        tsUnix: Date.parse('2026-11-25T00:00:01Z') / 1000,
        level: 'WARN',
        source: 'structured',
        module: 'keeper_runtime',
        keeper: 'sangsu',
        turnId: 7,
        message: 'slow turn',
        details: { turn: 7, phase: 'tool' },
      },
    ])
  })

  it('keeps the order the server sent', async () => {
    const { fetchImpl } = graphqlAnswer({
      data: logsReadData([{ seq: 9, message: 'newest' }, { seq: 8, message: 'older' }]),
    })
    const res = await readLogsSnapshot({ limit: 200 }, { fetchImpl })
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value.entries.map((row) => row.seq)).toEqual([9, 8])
  })

  it.each([
    ['null details are no details', 'null', {}],
    ['an array stays whole', '[1,2]', { detailsJson: '[1,2]' }],
    ['a number stays whole', '7', { detailsJson: '7' }],
    ['text that is not JSON stays whole', 'NaN', { detailsJson: 'NaN' }],
  ])('reads details: %s', async (_label, detailsJson, expected) => {
    const { fetchImpl } = graphqlAnswer({ data: logsReadData([{ detailsJson }]) })
    const res = await readLogsSnapshot({ limit: 200 }, { fetchImpl })
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value.entries[0]?.details).toEqual(expected)
  })

  it('fails the read, naming the row, when a level is one the screen does not know', async () => {
    const { fetchImpl } = graphqlAnswer({ data: logsReadData([{ seq: 3 }, { seq: 4, level: 'TRACE' }]) })
    const res = await readLogsSnapshot({ limit: 200 }, { fetchImpl })
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error.kind).toBe('decode')
    expect(res.error.message).toContain('4번')
    expect(res.error.message).toContain('TRACE')
  })

  it('fails the read, naming the row, when a time cannot be read', async () => {
    const { fetchImpl } = graphqlAnswer({ data: logsReadData([{ seq: 5, ts: 'yesterday' }]) })
    const res = await readLogsSnapshot({ limit: 200 }, { fetchImpl })
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error.message).toContain('5번')
  })

  it.each([
    ['a null entry', { data: { dashboardLogs: { entries: [null] } } }],
    ['no logs object', { data: {} }],
    ['a null logs object', { data: { dashboardLogs: null } }],
    ['logs without rows', { data: { dashboardLogs: {} } }],
    ['rows that are not a list', { data: { dashboardLogs: { entries: 'none' } } }],
  ])('fails instead of listing nothing when the answer has %s', async (_label, body) => {
    const { fetchImpl } = graphqlAnswer(body)
    const res = await readLogsSnapshot({ limit: 200 }, { fetchImpl })
    expect(res.ok).toBe(false)
  })

  it('returns the refusal instead of an empty list when the session may not read logs', async () => {
    const { fetchImpl } = graphqlAnswer({
      data: null,
      errors: [{ message: 'Logs need admin', extensions: { code: 'FORBIDDEN' } }],
    })
    const res = await readLogsSnapshot({ limit: 200 }, { fetchImpl })
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error.kind).toBe('forbidden')
    expect(res.error.message).toContain('Logs need admin')
  })
})
