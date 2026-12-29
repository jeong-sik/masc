import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { recordedToolOutcomeTone } from '../../lib/recorded-tool-outcome'
import { fetchKeeperToolCallsApi, fetchKeeperToolStatsApi } from './keeper-turn-evidence-api'

afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

it('shows the outcome the server judged and never reads an unknown one as success', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const entries = [
    { outcome: 'deferred' }, { outcome: 'failed' }, { outcome: 'unsettled' }, { outcome: 'succeeded' },
    { outcome: 'not-recorded' }, { outcome: null }, {},
  ].map(fields => ({ ...fields, record_kind: 'tool_call', keeper: 'studio', tool: 'atlassian_getJiraIssue' }))
  vi.stubGlobal('fetch', async () => Response.json({ keeper: 'studio', entries }))
  const response = await fetchKeeperToolCallsApi('studio')
  if (!response.ok) throw Error(response.error.message)
  expect(response.value.entries.map(entry => recordedToolOutcomeTone(entry.outcome))).toEqual([
    'warn', 'bad', 'warn', 'ok', 'bad', 'bad', 'bad',
  ])
})

it('preserves missing owner, kind and timing in a preview without relaxing workspace checks', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const entries = [
    { tool: 'read', record_kind: 'other', ts: null, duration_ms: null },
    { tool: 'read', keeper: 'studio', record_kind: 'tool_call', duration_ms: 0, ts: 0 },
    { tool: 'read', keeper: 'studio', record_kind: 'tool_call', duration_ms: -3 },
    { tool: 'read', keeper: 'studio', record_kind: 'lifecycle_event', duration_ms: 0.25 },
  ]
  vi.stubGlobal('fetch', async () => Response.json({ keeper: 'studio', entries }))
  const response = await fetchKeeperToolCallsApi('studio')
  if (!response.ok) throw Error(response.error.message)
  expect(response.value.entries.map(r => [r.keeper, r.record_kind, r.duration_ms, r.ts])).toEqual([
    [null, 'unknown', null, null],
    ['studio', 'tool_call', 0, 0],
    ['studio', 'tool_call', null, null],
    ['studio', 'lifecycle_event', 0.25, null],
  ])
  expect((await fetchKeeperToolCallsApi('studio', 50, undefined, 'workspace')).ok).toBe(false)
  vi.stubGlobal('fetch', async () => Response.json({ keeper: 'studio', entries: [{ keeper: 'other' }] }))
  expect((await fetchKeeperToolCallsApi('studio')).ok).toBe(false)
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
