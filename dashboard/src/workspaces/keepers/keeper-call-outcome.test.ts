import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { recordedToolOutcomeTone } from '../../lib/recorded-tool-outcome'
import { toolCallsRead, toolCallsReply } from '../../test-support/tool-calls-graphql'
import type { KeeperToolCallOutcome } from '../../__generated__/KeeperToolCallsRead_call.graphql'
import { readKeeperToolCalls } from './keeper-tool-calls-read'
import { fetchKeeperToolStatsApi } from './keeper-turn-evidence-api'

afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

it('shows the outcome the server judged and never reads an unknown one as success', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const outcomes = ['DEFERRED', 'FAILED', 'UNSETTLED', 'SUCCEEDED', 'MALFORMED', 'NOT_IN_THIS_BUILD'] as const
  vi.stubGlobal('fetch', async (url: string) => toolCallsReply(toolCallsRead(url)!, {
    calls: outcomes.map(outcome => ({ outcome: outcome as KeeperToolCallOutcome })),
  }))
  const response = await readKeeperToolCalls('studio', 50)
  if (!response.ok) throw Error(response.error.message)
  expect(response.value.entries.map(entry => recordedToolOutcomeTone(entry.outcome))).toEqual([
    'warn', 'bad', 'warn', 'ok', 'bad', 'bad',
  ])
})

it('keeps a measured zero apart from a duration nobody measured', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  vi.stubGlobal('fetch', async (url: string) => toolCallsReply(toolCallsRead(url)!, { calls: [
    { durationMs: null }, { durationMs: 0 }, { durationMs: -3 }, { durationMs: 0.25, recordKind: 'LIFECYCLE_EVENT' },
  ] }))
  const response = await readKeeperToolCalls('studio', 50)
  if (!response.ok) throw Error(response.error.message)
  expect(response.value.entries.map(r => [r.record_kind, r.duration_ms])).toEqual([
    ['tool_call', null], ['tool_call', 0], ['tool_call', null], ['lifecycle_event', 0.25],
  ])
})

it('answers a failed read, and does not throw, when a call input is not JSON', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  vi.stubGlobal('fetch', async (url: string) => toolCallsReply(toolCallsRead(url)!, { calls: [{ inputJson: '{' }] }))
  expect((await readKeeperToolCalls('studio', 50)).ok).toBe(false)
  expect((await readKeeperToolCalls('studio', 50, undefined, { from: 1, until: 2 })).ok).toBe(false)
})

it('does not invent the returned window or round fractional measurements into missing counters', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  vi.stubGlobal('fetch', async () => Response.json({
    keeper: 'studio', tools: [{ name: 'read', avg_duration_ms: 0.25, p95_duration_ms: 0 }],
  }))
  const response = await fetchKeeperToolStatsApi('studio')
  if (!response.ok) throw Error(response.error.message)
  expect(response.value).toMatchObject({
    window_hours: null, total_entries: null,
    tools: [{ avg_duration_ms: 0.25, p95_duration_ms: 0, call_count: null }],
  })
})
