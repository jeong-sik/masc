import { describe, expect, it } from 'vitest'
import type { IdentityConnection } from './keeper-identity-connections'
import type { KeeperToolCallEntry } from './types'
import { connectorCalls, newestFirst, timelineSources, timelineOptions, type TimelineCall, type TimelineFilters, type TimelineSource } from './connector-timeline-model'
import { timelineColumns } from './connector-timeline-columns'
import { makeSignedInSession } from '../../test-support/auth-session'

const filterCalls = (rows: TimelineCall[], filters: TimelineFilters) => timelineOptions(rows, filters).results
const session = makeSignedInSession({ role: 'admin', accountId: 'a', email: null, displayName: 'A', csrfToken: '' })
const github: IdentityConnection = { providerId: 'github', providerLabel: 'GitHub', state: { kind: 'on' } }
const source: TimelineSource = { name: 'art', ownership: { kind: 'operator' }, connections: [github] }
const call = (ts: number, extra: Partial<KeeperToolCallEntry> = {}): KeeperToolCallEntry => ({
  ts, keeper: 'art', tool: 'github_search_issues', record_kind: 'tool_call', duration_ms: 20, wire_outcome: 'ok',
  input: null, output: null, ...extra,
})

describe('Workspace connector activity', () => {
  it('aligns parallel events at local clock boundaries and never guesses a runtime from a Keeper name', () => {
    const at = new Date(2026, 10, 1, 11, 9, 0).getTime() / 1000
    const dates = [at + 60, at + 59.9, at + 30, at + 30, at - 30, at - 86_400, 0]
    const rows = connectorCalls(source, dates.map(ts => call(ts)))
    const buckets = (scale: 'second' | 'minute' | 'ten_minutes' | 'hour') =>
      timelineColumns(rows, 'keeper', scale).ticks.map(t => t.cells.get(2)?.length)
    expect(buckets('second')).toEqual([1, 1, 2, 1, 1, 1])
    expect(buckets('minute')).toEqual([1, 3, 1, 1, 1])
    expect(buckets('ten_minutes')).toEqual([1, 4, 1, 1])
    expect(buckets('hour')).toEqual([5, 1, 1])
    const other = { ...source, name: 'team' }
    const calls = [...rows, ...connectorCalls(other, [call(0, { keeper: other.name })])]
    const accounts = { mine: 'Me', personal: new Map([['team', 'My Keeper']]), operators: new Set(['art']),
      nextAccounts: new Map([['art', { id: 'one', label: 'shared account' }]]) }
    const runtime = timelineColumns(calls, 'runtime', 'minute', accounts)
    expect(runtime.columns.map(c => c.id)).toEqual(['runtime:one', 'unknown'])
    expect(runtime.ticks.at(-1)?.start).toBeNull()
    expect(runtime.ticks.at(-1)?.cells.size).toBe(2)
    expect(timelineColumns(calls, 'account', 'minute', accounts).columns.map(c => c.id)).toEqual(['operator', 'mine'])
  })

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

  it('counts an indexed original without letting the summary choose a service or renderer', () => {
    const tool = 'github_custom_table'
    const rows = connectorCalls(source, [
      call(1, { tool, output: { mcp_view: { parts: [['structured', 0, 1]] } } }),
      call(2, { tool, hasMcpView: true }), call(3, { tool, execution_id: 'e', hasMcpView: true }),
    ])
    expect(rows.map(row => row.operationKey)).toEqual([undefined, undefined, tool])
    expect(rows[2]?.operation).toBe('custom_table')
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

  it('counts alternatives inside the Keeper selection and narrows to one actual operation', () => {
    const both = { ...source, connections: [github, { ...github, providerId: 'slack', providerLabel: 'Slack' }] }
    const rows = [
      ...connectorCalls(both, [call(2), call(3, { tool: 'slack_search_messages' }), call(4, { tool: 'github_get_pr_info' })]),
      ...connectorCalls({ ...source, name: 'other' }, [call(5, { keeper: 'other' })]),
    ]
    const filters = { keepers: ['art'], services: ['github'], tool: 'github_get_pr_info' }
    const options = timelineOptions(rows, filters)
    expect([...options.counts]).toEqual([['github', 2], ['slack', 1]])
    expect([...options.tools.keys()].sort()).toEqual(['github_get_pr_info', 'github_search_issues'])
    expect(filterCalls(rows, filters).map(row => row.entry.ts)).toEqual([4])
  })

  it('distinguishes similarly labelled operations and keeps a selected operation available at zero results', () => {
    const slack = { ...source, connections: [{ ...github, providerId: 'slack', providerLabel: 'Slack' }] }
    const rows = connectorCalls(slack, [
      call(1, { tool: 'slack_search_messages' }),
      call(2, { tool: 'slack_conversations_history' }),
      call(3, { tool: 'slack_slack_search_public' }),
    ])
    const pick = { services: ['slack'], tool: 'slack_search_messages' }
    const shown = timelineOptions(rows, pick)
    expect(shown.tools.get('slack_search_messages')).toContain('search_messages')
    expect(shown.tools.get('slack_slack_search_public')).toContain('slack_search_public')
    expect(shown.tools.get('slack_conversations_history')).toBe(rows[1]!.operation)
    expect(shown.results.map(row => row.entry.tool)).toEqual([pick.tool])
    const empty = timelineOptions(rows, { ...pick, query: 'conversations_history' })
    expect(empty.results).toHaveLength(0)
    expect(empty.tools.get(pick.tool)).toBe(shown.tools.get(pick.tool))
    expect(timelineOptions(rows, { services: ['slack'], query: 'conversations_history' }).results).toHaveLength(1)
  })

  it('keeps delegated reads in their registered operation and site without indexing arbitrary inputs', () => {
    const site = { ...source, connections: [{ ...github, providerId: 'atlassian', providerLabel: 'Atlassian' }] }
    const direct = 'atlassian_getJiraIssue'
    const tool = 'atlassian_executeRead'
    const inputs = { issueIdOrKey: 'WEB-42' }
    const args = { cloudId: 'studio', name: 'getJiraIssue', inputs }
    const rows = connectorCalls(site, [
      call(1, { tool: direct, input: { ...inputs, cloudId: 'studio' } }),
      call(2, { tool, input: args }),
      call(3, { tool, input: { ...args, inputs: { ...inputs, cloudId: 'other' } } }),
      call(4, { tool, input: JSON.stringify(args) }),
      call(5, { tool, input: { ...args, name: 'createJiraIssue' } }),
    ])
    expect(filterCalls(rows, { tool: direct }).map(row => row.entry.ts)).toEqual([2, 1])
    const url = 'https://studio.atlassian.net/browse/WEB-42'
    const linked = connectorCalls(site, [
      call(1, { tool: direct, input: { cloudId: url, issueIdOrKey: url } }),
      call(2, { tool, input: { ...args, inputs: { issueIdOrKey: url } } }),
    ])
    expect(linked.map(row => row.scopes)).toEqual([rows[0]?.scopes, rows[0]?.scopes])
    expect(rows[1]?.scopes).toEqual(rows[0]?.scopes)
    expect(rows[1]?.scopes.map(scope => scope.label)).toContain('studio/WEB')
    for (const row of rows.slice(2)) expect(row.scopes).toEqual([])
    expect(filterCalls(rows, { query: 'getJiraIssue' }).map(row => row.entry.ts)).toEqual([2, 1])
  })

  it('follows Jira and Confluence on one site without mixing equal project keys across tenants', () => {
    const site = { ...source, connections: [{ ...github, providerId: 'atlassian', providerLabel: 'Atlassian' }] }
    const issue = 'atlassian_getJiraIssue'
    const rows = connectorCalls(site, [
      call(1, { tool: issue, input: { cloudId: 'https://studio.atlassian.net', issueIdOrKey: 'WEB-42' } }),
      call(2, { tool: 'atlassian_createJiraIssue', input: { cloudId: 'studio', projectKey: 'WEB' } }),
      call(3, { tool: 'atlassian_getConfluenceContent', input: { cloudId: 'STUDIO.atlassian.net', contentId: '451' } }),
      call(4, { tool: issue, input: { cloudId: 'factory', issueIdOrKey: 'WEB-42' } }),
      call(5, { tool: issue, input: { cloudId: 'https://studio.atlassian.net/wiki/', issueIdOrKey: '1234' } }),
      call(6, { tool: issue, input: { cloudId: 'https://studio.atlassian.net/?token=private', issueIdOrKey: 'WEB-2' } }),
      call(7, { tool: issue, input: { cloudId: 'studio', projectKey: 'OTHER', issueIdOrKey: 'WEB-2' } }),
      call(8, { tool: 'atlassian_searchJiraIssuesUsingJql', input: { cloudId: 'studio', jql: 'key = WEB-5' } }),
      call(9, { tool: issue, input: { cloudId: '92e57bf9-fe92-45de-a3e0-b0772144958f', issueIdOrKey: 'WEB-3' } }),
    ])
    const [tenant, project] = rows[0]!.scopes
    expect(tenant).toMatchObject({ group: 'tenant', label: 'studio' })
    expect(project).toMatchObject({ group: 'project', label: 'studio/WEB', rowLabel: 'WEB' })
    const times = (key: string) => filterCalls(rows, { scopes: [key] }).map(r => r.entry.ts)
    expect(times(tenant!.key)).toEqual([8, 7, 5, 3, 2, 1])
    expect(times(project!.key)).toEqual([2, 1])
    expect(rows[5]!.scopes).toHaveLength(0)
    expect(rows[8]!.scopes.map(s => s.group)).toEqual(['tenant', 'project'])
  })

  it('indexes task and project coordinates without indexing other arguments or preview text', () => {
    const both = { ...source, connections: [github, { ...github, providerId: 'sentry', providerLabel: 'Sentry' }] }
    const rows = connectorCalls(both, [
      call(1, { input: { owner: 'acme', repo: 'web', query: 'private words' }, task_id: 'task-7' }),
      call(2, { input: { owner: 'acme', repo: 'web-admin' }, task_id: 'task-7' }),
      call(3, { tool: 'sentry_search_issues', input: { organizationSlug: 'acme', projectSlug: 'web' } }),
      call(4, { input: { owner: 'bad/url', repo: 'web' }, output: 'private words' }),
      call(5, { input: '{"owner":"acme","repo":"web"}' }),
    ])
    const project = rows[0]!.scopes[0]!
    const task = rows[0]!.scopes[1]!
    expect(project).toMatchObject({ group: 'project', label: 'acme/web' })
    expect(filterCalls(rows, { scopes: [project.key] })).toEqual([rows[0]])
    expect(filterCalls(rows, { scopes: [task.key] })).toEqual([rows[1], rows[0]])
    expect(filterCalls(rows, { scopes: [project.key, rows[2]!.scopes[0]!.key] })).toEqual([rows[2], rows[0]])
    expect(filterCalls(rows, { query: 'private words' })).toHaveLength(0)
    expect(rows[3]?.scopes).toEqual([])
    expect(rows[4]?.scopes).toEqual([])
  })

  it('filters GitHub calls by one unambiguous repository across tool families', () => {
    const args = [
      { owner: 'Studio', repo: 'Show' }, { repository_full_name: 'studio/show' },
      { repo_full_name: 'STUDIO/show' }, { owner: 'studio', repo: 'show', repo_full_name: 'other/show' },
      { owner: 'other', repo: 'show' }, { repo_full_name: 'studio/show/more' },
      { repository_full_name: 'studio/show', repo_full_name: 'studio/other' },
      { repository_full_name: 'studio/show', repository_url: 'https://github.com/other/show' },
      { repo_full_name: 'a/..' }, { repository_full_name: 'studio/show', owner: 'other' },
    ]
    const rows = connectorCalls(source, args.map((input, i) => call(i + 1, { input })))
    const project = rows[0]!.scopes[0]!
    expect(project.label).toBe('studio/show')
    expect(filterCalls(rows, { scopes: [project.key] }).map(r => r.entry.ts)).toEqual([3, 2, 1])
    expect(rows.filter(r => r.scopes.length).map(r => r.entry.ts)).toEqual([1, 2, 3, 5])
  })

  it('keeps searches with multiple repositories global and selects PR methods independently', () => {
    const rows = connectorCalls(source, [
      call(1, { tool: 'github_search_branches', input: { owner: 'Org', repo_name: 'app' } }),
      call(2, { tool: 'github_search', input: { org: 'Org', repository_name: ['app'] } }),
      call(3, { tool: 'github_search_prs', input: { repository_full_name: ['org/app', 'ORG/App'] } }),
      call(4, { tool: 'github_search_issues', input: { repository_url: ['https://github.com/org/app', 'https://github.com/other/app'] } }),
      call(5, { tool: 'github_pull_request_read', input: { method: 'get_reviews' } }),
      call(6, { tool: 'github_pull_request_read', input: { method: 'get_diff' } }),
      call(7, { tool: 'github_pull_request_read', input: { method: 'not_a_registered_method' } }),
    ])
    const key = rows[0]!.scopes[0]!.key
    expect(filterCalls(rows, { scopes: [key] }).map(r => r.entry.ts)).toEqual([3, 2, 1])
    const methods = timelineOptions(rows, { services: ['github'] }).tools
    const reviewKey = [...methods].find(([, label]) => label === 'PR 리뷰')![0]
    expect(filterCalls(rows, { tool: reviewKey })).toEqual([rows[4]])
    expect(filterCalls(rows, { query: 'get_diff' })).toEqual([rows[5]])
    expect(filterCalls(rows, { query: 'not_a_registered_method' })).toEqual([])
  })

  it('filters the local hour including midnight across days and keeps the other hours available', () => {
    const day = new Date(2026, 11, 10, 0, 0, 0).valueOf() / 1000
    const rows = connectorCalls(source, [call(day - 1), call(day), call(day + 3600), call(day + 86400), call(0)])
    const pick = timelineOptions(rows, { hour: 0 })
    expect(pick.results).toEqual([rows[3], rows[1]])
    expect(pick.hours[0]).toBe(2)
    expect(pick.hours[1]).toBe(1)
    expect(pick.hours[23]).toBe(1)
    expect(filterCalls(rows, { hour: 0, to: '2026-12-10' })).toEqual([rows[1]])
  })

  it('keeps the rows of a summary period, its start in and its end out', () => {
    const rows = connectorCalls(source, [call(99), call(100), call(150), call(200)])
    expect(filterCalls(rows, { period: { from: 100, until: 200 } })).toEqual([rows[2], rows[1]])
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
