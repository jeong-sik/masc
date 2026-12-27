import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { KeeperToolCallInspector } from './keeper-tool-call-inspector'
import type { KeeperToolCallEntry } from './types'

const base = 'https://demo.atlassian.net/wiki'
const page = {
  id: '27', title: 'Recording notes',
  space: { name: 'Studio' },
  version: { by: { displayName: 'Hana' }, when: '2026-04-03T12:00:00Z' },
  _links: { webui: '/spaces/TEST/pages/27' },
}
const search = {
  results: [{ content: page, excerpt: 'The @@@hl@@@recording@@@endhl@@@ is ready.' }],
  _links: { base },
}

function inspect(tool: string, output: unknown, overrides: Partial<KeeperToolCallEntry> = {}) {
  const entry: KeeperToolCallEntry = {
    keeper: 'studio', ts: 1, record_kind: 'tool_call', tool, duration_ms: 20,
    outcome: 'succeeded', input: {}, output, ...overrides,
  }
  return render(html`<${KeeperToolCallInspector} keeperName="studio" ownership=${{ kind: 'operator' }} entry=${entry} />`)
}

describe('Connected service results in tool details', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession()
  })
  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  it.each([
    ['dropbox_list_folder', { entries: [], has_more: true, cursor: 'example-cursor' }],
    ['slack_search_messages', { messages: { matches: [], pagination: { page: 1, page_count: 2 } } }],
    ['slack_search_messages', { messages: { matches: [], paging: { page: 2, pages: 3 } } }],
    ['slack_search_messages', { messages: { matches: [], pagination: { next_cursor: 'example-cursor' } } }],
    ['google_custom_search', { items: [], queries: { nextPage: [{ startIndex: 11 }] } }],
    ['applemusic_search', { results: { songs: { data: [], next: 'example-cursor' } } }],
    ['applemusic_get_songs', { data: [], next: 'example-cursor' }],
    ['cloudflare_workers_list', { result: [], result_info: { page: 1, total_pages: 2 } }],
    ['datadog_search_logs', { data: [], links: { next: 'example-cursor' } }],
    ['datadog_search_logs', { logs: [], status: 'done', nextLogId: 'example-cursor' }],
    ['atlassian_searchJiraIssuesUsingJql', { issues: [], isLast: false }],
    ['dropbox_list_folder_continue', { entries: [], has_more: true }],
    ['googlecalendar_list_events', { items: [], nextPageToken: 'example-cursor' }],
    ['aws_describe_instances', { Reservations: [], NextToken: 'example-cursor' }],
    ['spotify_search_tracks', { tracks: { items: [], next: 'example-cursor' } }],
    ['cloudflare_workers_list', { result: [], result_info: { cursor: 'example-cursor' } }],
    ['datadog_search_logs', { data: [], meta: { page: { after: 'example-cursor' } } }],
    ['railway_list-deployments', { data: { deployments: { edges: [], pageInfo: { hasNextPage: true } } } }],
    ['slack_conversations_history', { messages: [], response_metadata: { next_cursor: 'example-cursor' } }],
  ] as const)('distinguishes an empty page from no matches for %s', (tool, output) => {
    const view = inspect(tool, output)
    const cards = view.container.querySelector('.connector-results')!
    expect(cards.textContent).toContain('이 페이지에는 항목이 없습니다.')
    expect(cards.textContent).toContain('다음 페이지가 있습니다.')
    expect(cards.textContent).not.toContain('검색 결과가 없습니다.')
    expect(cards.textContent).not.toContain('example-cursor')
  })

  it.each([
    ['slack_search_messages', { messages: { matches: [], pagination: { page: 2, page_count: 2 } } }],
    ['slack_search_messages', { messages: { matches: [], paging: { page: 0, pages: 2 } } }],
    ['slack_search_messages', { messages: { matches: [], paging: { page: '1', pages: 2 } } }],
    ['google_custom_search', { items: [], queries: { nextPage: [] } }],
    ['google_search', { items: [], queries: { nextPage: [null] } }],
    ['applemusic_search', { results: { songs: { data: [], next: ' ' } } }],
    ['cloudflare_workers_list', { result: [], result_info: { page: 1, total_pages: 1 } }],
    ['atlassian_searchJiraIssuesUsingJql', { issues: [], isLast: true }],
    ['datadog_search_logs', { logs: [], status: 'done', nextLogId: null }],
    ['github_search_issues', { items: [], total_count: 0, isLast: false }],
  ] as const)('does not infer a next page from unrelated or malformed fields for %s', (tool, output) => {
    const view = inspect(tool, output)
    expect(view.getByText('검색 결과가 없습니다.')).toBeTruthy()
    expect(view.queryByText('다음 페이지가 있습니다.')).toBeNull()
  })

  it('keeps a known total distinct from pagination and the size of the current page', () => {
    for (const items of [[], [{ title: 'Guide', number: 7 }]]) {
      const view = inspect('github_search_issues', { items, total_count: 57, isLast: false })
      expect(view.getByText(`현재 페이지 ${items.length}건 · 전체 57건`)).toBeTruthy()
      expect(view.queryByText('검색 결과가 없습니다.')).toBeNull()
      expect(view.queryByText('다음 페이지가 있습니다.')).toBeNull()
      view.unmount()
    }
  })

  it('distinguishes omitted threads from an exhausted Gmail page and keeps continuation independent', () => {
    const omittedReasonCounts = [
      { reason: 'DATA_PROTECTION_POLICY', omittedCount: 3 }, { reason: 'custom-reason', omittedCount: 1 },
    ]
    for (const nextPageToken of [undefined, 'cursor']) {
      const view = inspect('gmail_search_threads', { threads: [], omittedContent: { omittedReasonCounts }, nextPageToken })
      const cards = view.container.querySelector('.connector-results')!
      expect(cards.textContent).toContain('최소 4건')
      expect(cards.textContent).toContain('데이터 보호 정책')
      expect(cards.textContent).not.toMatch(/custom-reason|검색 결과가 없습니다|cursor/)
      expect(!!view.queryByText('다음 페이지가 있습니다.')).toBe(!!nextPageToken)
      view.unmount()
    }
    const bad = inspect('gmail_search_threads', { threads: [],
      omittedContent: { omittedReasonCounts: [{ reason: 'SPAM', omittedCount: -1 }] } })
    expect(bad.getByText(/일부 대화를 제외했습니다/)).toBeTruthy()
    expect(bad.queryByText(/최소/)).toBeNull()
  })

  it('handles Gmail metadata-only pages and reports incomplete GitHub counts as provisional', () => {
    const omitted = inspect('gmail_search_threads', { nextPageToken: 'p2',
      omittedContent: { omittedReasonCounts: [{ reason: 'DATA_PROTECTION_POLICY', omittedCount: 3 }] } })
    expect(omitted.getByText(/최소 3건/)).toBeTruthy()
    expect(omitted.getByText('다음 페이지가 있습니다.')).toBeTruthy()
    omitted.unmount()
    const empty = inspect('gmail_search_threads', {})
    expect(empty.getByText('검색 결과가 없습니다.')).toBeTruthy()
    empty.unmount()
    const partial = inspect('github_search_issues', { items: [], total_count: 57, incomplete_results: true })
    expect(partial.getByText('현재 페이지 0건 · 확인된 57건')).toBeTruthy()
    expect(partial.getByText('검색이 완료되지 않았습니다.')).toBeTruthy()
    partial.unmount()
    const invalid = inspect('gmail_search_threads', { threads: null, nextPageToken: 'p2' })
    expect(invalid.container.querySelector('.connector-results')).toBeNull()
  })

  it('shows the Datadog v1 message and the next page together without exposing the cursor', () => {
    const view = inspect('datadog_search_logs', {
      logs: [{ id: 'log-1', content: { message: 'Slow request', service: 'api', attributes: { time: 5 } } }],
      status: 'done', nextLogId: 'example-cursor',
    })
    const cards = view.container.querySelector('.connector-results')
    expect(cards?.textContent).toContain('Slow request')
    expect(cards?.textContent).toContain('api')
    expect(cards?.textContent).toContain('다음 페이지가 있습니다.')
    expect(cards?.textContent).not.toContain('example-cursor')
  })

  it('preserves the selected log format when content is also present', () => {
    const content = { message: 'unrelated' }
    const flat = inspect('datadog_search_logs', { logs: [{ message: 'flat log', content }] })
    expect(flat.getByText('flat log')).toBeTruthy()
    flat.unmount()
    const v2 = inspect('datadog_search_logs', { data: [{ attributes: { message: 'v2 log' }, content }] })
    expect(v2.getByText('v2 log')).toBeTruthy()
    v2.unmount()
    const failed = inspect('datadog_search_logs', { logs: [{ content: { ...content, isError: true } }] })
    expect(failed.container.querySelector('.connector-results')).toBeNull()
  })

  it('keeps incomplete searches distinct from a known next page or an exhausted search', () => {
    const incomplete = inspect('googledrive_search_files', { files: [], incompleteSearch: true })
    const cards = incomplete.container.querySelector('.connector-results')!
    expect(cards.textContent).toContain('검색이 완료되지 않았습니다.')
    expect(cards.textContent).not.toContain('다음 페이지')
    expect(cards.textContent).not.toContain('검색 결과가 없습니다.')
    incomplete.unmount()
    const complete = inspect('dropbox_list_folder', { entries: [], has_more: false, cursor: 'resume' })
    expect(complete.getByText('검색 결과가 없습니다.')).toBeTruthy()
  })

  it('keeps both notices on a one-item page, without fetching another page', () => {
    const fetch = vi.fn()
    vi.stubGlobal('fetch', fetch)
    const view = inspect('googledrive_search_files', {
      files: [{ id: '1', name: 'Notes' }], nextPageToken: 'more', incompleteSearch: true,
    })
    const cards = view.container.querySelector('.connector-results')!
    expect(cards.textContent).toContain('Notes')
    expect(cards.textContent).toContain('검색이 완료되지 않았습니다.')
    expect(cards.textContent).toContain('다음 페이지가 있습니다.')
    expect(fetch).not.toHaveBeenCalled()
  })

  it.each([
    ['supabase_execute_sql', [{ name: 'Notes', password: 'sample-value' }]],
    ['slack_search_messages', { messages: [{ text: 'Bearer sample-value', user: 'Notes' }] }],
    ['googlesheets_get_values', { range: 'A1:B1', values: [['Notes', 'Bearer sample-value']] }],
  ] as const)('applies the original viewer redaction to %s before rendering', (tool, output) => {
    const view = inspect(tool, output)
    const cards = view.container.querySelector('.connector-results')!
    expect(cards.textContent).toContain('Notes')
    expect(cards.textContent).not.toContain('sample-value')
    expect(cards.textContent).toContain('[REDACTED]')
  })

  it('masks embedded credentials in Slack results while keeping instructions readable', () => {
    const prose = 'Send a Bearer authentication header'
    const view = inspect('slack_search_messages', { messages: [
      { text: 'Request headers: Authorization: Bearer sample-value', user: 'Notes' },
      { text: 'Request used Bearer sample-value before retrying', user: 'Requests' },
      { text: prose, user: 'Guide' },
    ] })
    const cards = view.container.querySelector<HTMLElement>('.connector-results')!
    expect(cards.textContent).not.toContain('sample-value')
    expect(cards.textContent).toContain('[REDACTED]')
    expect(cards.textContent).toContain(prose)
  })

  it('keeps the received page and masked values through chart and table drilldown', () => {
    const view = inspect('slack_search_messages', { has_more: true, messages: [
      { text: 'Bearer sample-value', channel: 'tasks', user: 'A' },
      { text: 'Published', channel: 'tasks', user: 'B' },
    ] })
    const cards = within(view.container.querySelector<HTMLElement>('.connector-results')!)
    fireEvent.click(cards.getByRole('radio', { name: '차트' }))
    expect(cards.getByText('다음 페이지가 있습니다.')).toBeTruthy()
    fireEvent.click(cards.getByRole('button', { name: '“#tasks” 2건 표로 보기' }))
    const table = cards.getByRole('table')
    expect(table.textContent).toContain('Published')
    expect(table.textContent).toContain('[REDACTED]')
    expect(table.textContent).not.toContain('sample-value')
    expect(cards.getByText('다음 페이지가 있습니다.')).toBeTruthy()
  })

  it('preserves mail header dates and marks the exclusive end of all-day events', () => {
    const date = 'Tue, 6 Jan 2026 15:00:00 GMT'
    const mail = inspect('gmail_get_message', { id: 'm', subject: 'Schedule', date })
    expect(mail.getByText(date)).toBeTruthy()
    mail.unmount()
    const event = inspect('googlecalendar_get_event', {
      id: 'c', summary: 'Retreat', start: { date: '2026-01-06' }, end: { date: '2026-01-07' },
    })
    expect(event.getByText('종료일(미포함) 2026-01-07')).toBeTruthy()
  })

  it('uses the public structured projection with the original result still accessible', () => {
    const text = 'One match\nstructuredContent: ' + JSON.stringify(search)
    const view = inspect('atlassian_searchConfluenceUsingCql', text)
    const cards = within(view.getByRole('region', { name: 'Atlassian Confluence 검색' }))
    const link = cards.getByRole('link', { name: page.title })
    expect(link.getAttribute('href')).toBe(base + page._links.webui)
    expect(link.getAttribute('rel')).toContain('noreferrer')
    expect(cards.getByText('Hana')).toBeTruthy()
    expect(cards.getByText('Studio')).toBeTruthy()
    expect(cards.getByText('2026-04-03')).toBeTruthy()
    expect(cards.getByText('The recording is ready.')).toBeTruthy()
    fireEvent.click(view.getByText('결과 원문'))
    expect(view.getByTestId('tool-call-inspector-output').textContent).toContain('One match')
  })

  it('groups all pages and keeps later results available without another request', () => {
    const results = Array.from({ length: 5 }, (_, i) => ({
      title: 'Track ' + i, url: base + '/pages/' + i, excerpt: 'Notes ' + i,
    }))
    const fetch = vi.fn()
    vi.stubGlobal('fetch', fetch)
    const view = inspect('atlassian_searchConfluence', { results })
    const cards = within(view.getByRole('region', { name: 'Atlassian Confluence 검색' }))
    fireEvent.click(cards.getByText(/나머지/))
    expect(cards.getByRole('link', { name: 'Track 4' }).getAttribute('href')).toBe(base + '/pages/4')
    expect(fetch).not.toHaveBeenCalled()
  })

  it('reads a single deduplicated structured block surrounded by other public text', () => {
    const text = 'Found 1 item\n' + JSON.stringify(search, null, 2) + '\nEnd of results'
    const view = inspect('atlassian_searchConfluence', text)
    expect(view.getByRole('link', { name: page.title }).getAttribute('href')).toBe(base + page._links.webui)
  })

  it('charts all returned issues by name, includes missing values, and drills into a sortable table', () => {
    const issues = ['Done', undefined, 'Open', 'Done'].map((status, i) => ({
      key: 'DEMO-' + i, self: 'https://demo.atlassian.net/rest/api/3/issue/' + i,
      fields: { status, summary: 'Issue ' + i, assignee: { displayName: i % 2 === 0 ? 'Alex' : 'Han' } },
    }))
    const view = inspect('atlassian_searchJiraIssuesUsingJql', { issues, total: 190 })
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    expect(view.getByRole('button', { name: '값 없음 1건 표로 보기' })).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '“Done” 2건 표로 보기' }))
    const table = within(view.getByRole('table'))
    expect(table.getAllByRole('link')).toHaveLength(2)
    expect(table.getByRole('link', { name: 'DEMO-3 · Issue 3' }).getAttribute('href'))
      .toBe('https://demo.atlassian.net/browse/DEMO-3')
    fireEvent.click(view.getByRole('button', { name: '필터 해제' }))
    expect(table.getAllByRole('link')).toHaveLength(4)
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    fireEvent.change(view.getByRole('combobox', { name: '집계 기준' }), { target: { value: 'assignee' } })
    expect(view.getByRole('button', { name: '“Han” 2건 표로 보기' })).toBeTruthy()
    fireEvent.click(view.getByRole('radio', { name: '카드' }))
    expect(view.queryByRole('table')).toBeNull()
    expect(view.getByText('결과 원문')).toBeTruthy()
  })

  it('distinguishes a literal missing-value label from the missing group in the chart and drilldown', () => {
    const issues = ['값 없음', undefined].map((status, i) => ({ key: 'P-' + i, fields: { status, summary: 'Task' } }))
    const view = inspect('atlassian_searchJiraIssuesUsingJql', { issues })
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    fireEvent.click(view.getByRole('button', { name: '“값 없음” 1건 표로 보기' }))
    expect(within(view.getByRole('table')).getByText('P-0 · Task')).toBeTruthy()
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    fireEvent.click(view.getByRole('button', { name: '값 없음 1건 표로 보기' }))
    const filtered = within(view.getByRole('table'))
    expect(filtered.getByText('P-1 · Task')).toBeTruthy()
    expect(filtered.queryByText('P-0 · Task')).toBeNull()
  })

  it('pages sparse columns without expanding a ragged range into a full rectangle', () => {
    const wide = Array.from({ length: 4000 }, (_, i) => i + 1)
    const view = inspect('googlesheets_get_values', { range: 'Grid', values: [wide, ...Array(79).fill([])] })
    const table = view.getByRole('table')
    expect(within(table).queryByText('4000')).toBeNull()
    const pages = view.getByRole('combobox', { name: '표시할 열' }) as HTMLSelectElement
    fireEvent.change(pages, { target: { value: pages.options[pages.options.length - 1]!.value } })
    expect(within(table).getByText('4000')).toBeTruthy()
    expect(within(table).queryByText('1')).toBeNull()
  })

  it('selects a category and a measure on different column pages', () => {
    const view = inspect('googlesheets_get_values', { range: 'Long', values: [
      ['West', 'W', null, null, null, null, null, 7, 10], ['East', 'E', null, null, null, null, null, 4, 20],
    ] })
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    fireEvent.change(view.getByRole('combobox', { name: '항목' }), { target: { value: '1' } })
    fireEvent.click(view.getByRole('button', { name: '다음 열' }))
    expect(view.getByRole('img', { name: '열 9' }).textContent).toContain('열 9 (W): 10')
    fireEvent.change(view.getByRole('combobox', { name: '항목' }), { target: { value: '0' } })
    expect(view.getByRole('img', { name: '열 9' }).textContent).toContain('열 9 (East): 20')
  })

  it('preserves small and close values on both charts and their hover readouts', () => {
    const view = inspect('googlesheets_get_values', { range: 'Rate', values: [['A', 1e-10], ['B', 4e-10]] })
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    const graph = view.getByRole('img', { name: '열 2' })
    expect(graph.textContent).toContain('(A): 1e-10')
    expect(within(graph).getByText('4e-10')).toBeTruthy()
    const bars = graph.querySelectorAll('rect')
    expect(Number(bars[0]!.getAttribute('height'))).toBeLessThan(Number(bars[1]!.getAttribute('height')))
    fireEvent.click(view.getByRole('radio', { name: '선' }))
    const point = view.getByRole('img', { name: '열 2' }).querySelector('circle')!
    fireEvent.mouseOver(point)
    expect(view.getByTestId('chart-hover-readout').textContent).toContain('1e-10')
  })

  it('preserves rows and chart axes on a Sheets range with zero, negative and formatted cells', () => {
    const view = inspect('googlesheets_get_values', { range: 'Notes!A1:D4', values: [
      ['요일', '건수', '변화', '메모'], ['월', '0', -2, false], ['화', 4, 0, null], ['수', 3, 7],
    ] })
    const grid = within(view.getByRole('table', { name: 'Notes!A1:D4' }))
    expect(grid.getByText('false')).toBeTruthy()
    expect(grid.getAllByText('0')).toHaveLength(2)
    fireEvent.click(view.getByRole('checkbox', { name: '첫 행을 열 이름으로' }))
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    expect(view.getByRole('img', { name: '건수' })).toBeTruthy()
    fireEvent.change(view.getByRole('combobox', { name: '값' }), { target: { value: '2' } })
    fireEvent.click(view.getByRole('radio', { name: '선' }))
    const graph = view.getByRole('img', { name: '변화' })
    expect(graph.querySelector('polyline')).toBeTruthy()
    expect(graph.textContent).toContain('변화 (월): -2')
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    expect(view.getByRole('columnheader', { name: '변화' })).toBeTruthy()
  })

  it('does not round large numeric identifiers in a Sheets table', () => {
    const view = inspect('googlesheets_get_values', '{"range":"IDs","values":[[9007199254740993]]}')
    expect(view.queryByRole('table')).toBeNull()
    const text = inspect('googlesheets_get_values', { range: 'IDs', values: [['9007199254740993']] })
    expect(within(text.getByRole('table')).getByText('9007199254740993')).toBeTruthy()
  })

  it('keeps invalid, column-major, and ambiguous Sheets output in the original viewer', () => {
    for (const data of [
      { values: [['missing identity']] }, { range: 'D1', values: [[{}]] },
      { range: 'A1:B2', majorDimension: 'COLUMNS', values: [[1, 2], [3, 4]] },
    ]) {
      const view = inspect('googlesheets_get_values', data)
      expect(view.queryByRole('table')).toBeNull()
      expect(view.getByTestId('tool-call-inspector-output')).toBeTruthy()
      view.unmount()
    }
  })

  it('does not plot missing quantities as zero or read text prefixes as quantities', () => {
    const view = inspect('googlesheets_get_values', { range: 'Data!A1:B3', values: [['A', 1], ['B', '3 km'], ['C']] })
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    expect(view.queryByRole('img')).toBeNull()
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    expect(view.getByText('3 km')).toBeTruthy()
  })

  it('keeps an unencodable work item key as text', () => {
    const view = inspect('atlassian_getJiraIssue', {
      key: '\ud800', self: 'https://demo.atlassian.net/rest/api/3/issue/42', fields: { summary: 'Unlinked' },
    })
    const cards = within(view.getByRole('region', { name: 'Atlassian Jira 이슈' }))
    expect(cards.getByText(/Unlinked/)).toBeTruthy()
    expect(cards.queryByRole('link')).toBeNull()
  })

  it('shows the status and owner of a Jira work item', () => {
    const issue = { key: 'DEMO-1', self: 'https://demo.atlassian.net/rest/api/3/issue/42',
      fields: { summary: 'Review mix', status: { name: 'Open' }, assignee: { displayName: 'Alex' } } }
    const view = inspect('atlassian_searchJiraIssuesUsingJql', { issues: [issue] })
    const cards = within(view.getByRole('region', { name: 'Atlassian Jira 검색' }))
    expect(cards.getByRole('link', { name: 'DEMO-1 · Review mix' }).getAttribute('href'))
      .toBe('https://demo.atlassian.net/browse/DEMO-1')
    expect(cards.getByText('Open')).toBeTruthy()
    expect(cards.getByText('Alex')).toBeTruthy()
  })

  it('displays GitHub pull requests and Drive files using their own fields', () => {
    const pulls = inspect('github_list_pull_requests', [{
      title: 'Track filters', number: 16, user: { login: 'demo' }, html_url: 'https://github.com/demo/repo/pull/16',
    }])
    expect(pulls.getByRole('link', { name: '#16 · Track filters' }).getAttribute('href'))
      .toBe('https://github.com/demo/repo/pull/16')
    pulls.unmount()
    const drive = inspect('googledrive_search_files', { structuredContent: {
      files: [{ id: 'abc', name: 'Mix.wav', owners: [{ displayName: 'Mina' }], webViewLink: 'https://drive.google.com/open?id=abc' }],
    } })
    const cards = within(drive.getByRole('region', { name: 'Google Drive 파일 검색' }))
    expect(cards.getByRole('link', { name: 'Mix.wav' }).getAttribute('href')).toBe('https://drive.google.com/open?id=abc')
    expect(cards.getByText('Mina')).toBeTruthy()
  })

  it('uses only service links and never renders remote markup or images', () => {
    const results = ['javascript:alert(1)', 'https://demo.atlassian.net.example.org/', 'https://me:pass@demo.atlassian.net/']
      .map((url, i) => ({ url, title: 'Page ' + i, excerpt: '<img src="https://example.org/image">' }))
    const view = inspect('atlassian_searchConfluence', { results })
    const cards = view.getByRole('region', { name: 'Atlassian Confluence 검색' })
    expect(cards.querySelector('img,a')).toBeNull()
    expect(cards.textContent).toContain('<img')
  })

  it('keeps malformed, unknown, truncated, and failed responses in the original viewer', () => {
    const tool = 'atlassian_searchConfluence'
    for (const view of [
      inspect('third_party_' + tool, search),
      inspect(tool, { results: [search.results[0], null] }),
      inspect(tool, { isError: true, structuredContent: search }),
      inspect(tool, { error: 'unavailable', structuredContent: { results: [] } }),
      inspect(tool, { results: [], errors: [{ message: 'unavailable' }] }),
      inspect(tool, [search, search].map(item => JSON.stringify(item)).join('\n')),
      inspect(tool, JSON.stringify(search) + '\n{"results":'),
      inspect(tool, search, { truncated_to: 100 }),
      inspect(tool, search, { outcome: 'failed' }),
      inspect(tool, search, { outcome: 'deferred' }),
    ]) {
      expect(view.container.querySelector('.connector-results')).toBeNull()
      expect(view.container.querySelector('[data-testid="tool-call-inspector-output"]')).toBeTruthy()
    }
  })

  it('does not infer a search hit until the last page arrives', async () => {
    const body = JSON.stringify(search)
    const source = 'a'.repeat(64)
    const first = body.slice(0, 8)
    vi.stubGlobal('fetch', async (request: RequestInfo | URL) => {
      const next = new URL(String(request), 'http://localhost').searchParams.has('offset')
      return Response.json({
        keeper: 'studio', execution_id: 'result-a', state: 'page', source_id: source, is_error: false,
        recorded_bytes: body.length, page: { ok: true, offset: next ? first.length : 0,
          next_offset: next ? body.length : first.length, total_bytes: body.length,
          eof: next, content: next ? body.slice(first.length) : first, encoding: 'utf-8' },
      })
    })
    const view = inspect('atlassian_searchConfluenceUsingCql', search, { execution_id: 'result-a' })
    const more = await view.findByRole('button', { name: /더 불러오기/ })
    expect(view.queryByRole('link')).toBeNull()
    fireEvent.click(more)
    await view.findByRole('link', { name: page.title })
  })
})
