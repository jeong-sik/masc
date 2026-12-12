import { describe, expect, it } from 'vitest'
import type { IdentityConnection } from './keeper-identity-connections'
import type { KeeperToolCallEntry } from './types'
import { connectorCalls, filterCalls, newestFirst, timelineSources, type TimelineSource } from './connector-timeline-model'
import { makeSignedInSession } from '../../test-support/auth-session'

const session = makeSignedInSession({ role: 'admin', accountId: 'a', email: null, displayName: 'A', csrfToken: '' })
const github: IdentityConnection = { providerId: 'github', providerLabel: 'GitHub', state: { kind: 'on' } }
const source: TimelineSource = { name: 'art', ownership: { kind: 'operator' }, connections: [github] }
const call = (ts: number, extra: Partial<KeeperToolCallEntry> = {}): KeeperToolCallEntry => ({
  ts, keeper: 'art', tool: 'github_search_issues', record_kind: 'tool_call', duration_ms: 20, wire_outcome: 'ok',
  input: null, output: null, ...extra,
})

describe('Workspace connector activity', () => {
  it('limits the source list to readable Keepers with a connection in this workspace', () => {
    const roster = [
      source, { name: 'empty', ownership: source.ownership }, { name: 'invalid' },
      { name: 'private', ownership: { kind: 'person' as const, ownerAccountId: 'b' } },
    ]
    const connected = new Map(roster.filter(r => r.name !== 'empty').map(r => [r.name, [github]]))
    expect(timelineSources(roster, connected, session).map(s => s.name)).toEqual(['art'])
    const worker = makeSignedInSession({ role: 'worker', accountId: 'a', email: null, displayName: 'W', csrfToken: '' })
    expect(timelineSources(roster, connected, worker)).toEqual([])
  })

  it('matches an attached provider and its underscore boundary, never arguments or a different Keeper', () => {
    const calls = connectorCalls(source, [
      call(1, { tool: 'githubx_search_issues', input: 'github_search_issues' }),
      call(2, { tool: 'github_' }), call(3, { keeper: 'other' }), call(4, { tool: 'slack_search_messages' }),
      call(5, { record_kind: 'composition_run' }), call(6, { record_kind: 'lifecycle_event' }),
      call(7, { tool: 'github_compare_branches' }), call(8, { tool: 'github_get_pr_info' }),
    ])
    expect(calls.map(r => r.entry.ts)).toEqual([7, 8])
    expect(calls.map(r => r.operation)).toEqual(['compare_branches', 'PR 조회'])
  })

  it('combines one call per record in order, retaining ties, unknown timestamps and unsucceeded calls', () => {
    const rows = connectorCalls(source, [
      call(0), call(4, { execution_id: 'same', disposition: 'failed' }), call(5),
      call(4, { execution_id: 'other', disposition: 'deferred' }), call(Number.MAX_VALUE),
    ]).sort(newestFirst)
    expect(rows.map(row => row.entry.ts)).toEqual([5, 4, 4, 0, Number.MAX_VALUE])
    expect(rows.map(row => row.outcome)).toEqual(['succeeded', 'failed', 'deferred', 'succeeded', 'succeeded'])
    const other = connectorCalls({ ...source, name: 'studio' }, [call(4, { keeper: 'studio', execution_id: 'same' })])
    expect(new Set([...rows, ...other].map(r => r.id)).size).toBe(6)
    expect(filterCalls([...rows, ...other], { keepers: ['studio'], services: ['github'], query: 'GitHub' })).toEqual(other)
    expect(filterCalls(rows, { oldest: true }).map(r => r.entry.ts)).toEqual([4, 4, 5, 0, Number.MAX_VALUE])
    expect(filterCalls(rows, { from: '2026-01-01' })).toEqual([])
    expect(filterCalls(rows, { outcome: 'failed' }).map(row => row.entry.ts)).toEqual([4])
  })

  it('treats completion as a call outcome and uses the call timestamp in the viewer’s local calendar', () => {
    const day = new Date(2026, 11, 12, 0, 0, 0).getTime() / 1000
    const rows = connectorCalls(source, [
      call(day - 1), call(day, { disposition: 'completed', wire_outcome: 'error' }), call(day + 51),
      call(new Date(2026, 11, 13).getTime() / 1000),
    ])
    expect(filterCalls(rows, { from: '2026-12-12', to: '2026-12-12', outcome: 'succeeded' })
      .map(r => r.entry.ts)).toEqual([day + 51, day])
  })
})
