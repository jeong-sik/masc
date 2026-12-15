// @vitest-environment jsdom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'
import { structuredPreview, StructuredPreview } from './connector-structured-preview'

function items(tool: string, value: unknown) {
  const result = connectorResult(tool, typeof value === 'string' ? value : JSON.stringify(value))
  if (result?.kind !== 'list') throw new Error('expected list ' + tool)
  return result
}

describe('Service activity in original results', () => {
  afterEach(cleanup)

  it('keeps a completed monitor response distinct from service truncation and drops invalid rows as a unit', () => {
    const monitor = { id: 123, name: '유입량', status: 'Warn', query: 'count:requests', creator: 'River', message: '확인' }
    const header = '<metadata>\n  <is_truncated>true</is_truncated>\n</metadata>\n'
    const result = items('datadog_search_datadog_monitors', header + JSON.stringify([monitor]))
    expect(result.page?.incomplete).toBe(true)
    expect(result.items[0]).toMatchObject({
      title: '유입량', metadata: { status: 'Warn', owner: 'River' }, preview: { kind: 'code', source: 'count:requests' },
    })
    expect(connectorResult('datadog_search_datadog_monitors', JSON.stringify([monitor, { ...monitor, error: 'denied' }]))).toBeNull()
    const event = { event_id: 'e1', title: '배포', timestamp: '2026-12-15T22:20:10Z', tags: ['team:ui'], message: '배포 완료' }
    expect(items('datadog_search_datadog_events', [event]).items[0]).toMatchObject({
      title: '배포', timestamp: event.timestamp, tags: ['team:ui'], bodyText: event.message,
    })
  })

  it('opens the selected monitor state across the received page, including rows beyond the preview', () => {
    const result = items('datadog_search_datadog_monitors', [
      { id: 1, name: 'API', status: 'OK' }, { id: 2, name: 'Mobile', status: 'Warn' },
      { id: 3, name: 'Server', status: 'OK' }, { id: 4, name: 'Queue', status: 'Warn' },
    ])
    const view = render(html`<${ConnectorOutput} result=${result} inTimeline=${true}>원문<//>`)
    const warn = view.getByRole('button', { name: '“Warn” 2건 표로 보기' })
    warn.focus()
    fireEvent.click(warn)
    const clear = view.getByRole('button', { name: '필터 해제' })
    expect(document.activeElement).toBe(clear)
    expect(document.getElementById(clear.getAttribute('aria-describedby')!)?.textContent).toContain('“Warn”')
    expect(view.getByRole('table').textContent).toContain('Queue')
    expect(view.getByRole('table').textContent).toContain('Mobile')
    expect(view.getByRole('table').textContent).not.toContain('Server')
    fireEvent.click(clear)
    expect(document.activeElement).toBe(view.getByRole('radio', { name: '표' }))
    expect(view.getByRole('table').textContent).toContain('Server')
    fireEvent.click(view.getByRole('radio', { name: '카드' }))
    expect(view.getByRole('button', { name: '“OK” 2건 표로 보기' })).toBeTruthy()
  })

  it('distinguishes a real status named 값 없음 from missing status in the visible summary and table', () => {
    const result = items('linear_list_issues', { issues: [
      { identifier: 'A-1', title: 'Ready', state: { name: '값 없음' } },
      { identifier: 'A-2', title: 'Unknown' },
    ] })
    const view = render(html`<${ConnectorOutput} result=${result} inTimeline=${true} />`)
    const literal = view.getByRole('button', { name: '“값 없음” 1건 표로 보기' })
    const missing = view.getByRole('button', { name: '값 없음 1건 표로 보기' })
    expect(literal.textContent).not.toBe(missing.textContent)
    fireEvent.click(literal)
    expect(view.getByRole('table').textContent).toContain('A-1')
    expect(view.getByRole('table').textContent).not.toContain('A-2')
    fireEvent.click(view.getByRole('radio', { name: '카드' }))
    fireEvent.click(view.getByRole('button', { name: '값 없음 1건 표로 보기' }))
    expect(view.getByRole('table').textContent).toContain('A-2')
    expect(view.getByRole('table').textContent).not.toContain('A-1')
  })

  it('uses incident urgency when the page has one state but multiple urgency levels', () => {
    const result = items('pagerduty_list_incidents', { incidents: [
      { id: '1', title: 'CDN', status: 'triggered', urgency: 'low' },
      { id: '2', title: 'Database', status: 'triggered', urgency: 'high' },
    ] })
    const view = render(html`<${ConnectorOutput} result=${result} inTimeline=${true}>원문<//>`)
    fireEvent.click(view.getByRole('button', { name: '“high” 1건 표로 보기' }))
    expect(view.getByRole('table').textContent).toContain('Database')
    expect(view.getByRole('table').textContent).not.toContain('CDN')
  })

  it('filters PRs by the recorded state and retains the two branch names when the cards return', () => {
    const result = items('github_list_pull_requests', [
      { number: 14, title: 'Navigation', state: 'open', draft: true, head: { ref: 'feat/nav' }, base: { ref: 'main' } },
      { number: 15, title: 'Typography', state: 'closed', merged: true },
    ])
    const view = render(html`<${ConnectorOutput} result=${result} inTimeline=${true}>원문<//>`)
    fireEvent.click(view.getByRole('button', { name: '“draft” 1건 표로 보기' }))
    expect(view.getByRole('table').textContent).toContain('Navigation')
    expect(view.getByRole('table').textContent).not.toContain('Typography')
    fireEvent.click(view.getByRole('radio', { name: '카드' }))
    expect(view.getByText('feat/nav')).toBeTruthy()
    expect(view.getByText('main')).toBeTruthy()
  })

  it('accepts only a complete empty search or matching TSV export from the recorded operation', () => {
    const query = 'datadog_aggregate_events'
    const tsv = '<METADATA>\n  <total_buckets>2</total_buckets>\n</METADATA>\n<TSV_DATA>\nservice\tn\nweb\t2\napp\t0\n</TSV_DATA>'
    const empty = '<METADATA>\n  <count>0</count>\n</METADATA>\n<JSON_DATA>\n\n</JSON_DATA>'
    expect(items('datadog_search_datadog_events', empty).items).toHaveLength(0)
    expect(connectorResult(query, tsv)).toMatchObject({ kind: 'sheet', columns: ['service', 'n'], rows: [['web', '2'], ['app', '0']] })
    for (const raw of [tsv.replace('service', 'password'), tsv.replace('>2<', '>3<'), tsv.replace('app\t', ''),
      tsv.replace('service\tn', 'name\tvalue').replace('web\t2', 'password\topaque example'),
      'preface\n' + tsv, empty, JSON.stringify({ content: [{ type: 'text', text: tsv, annotations: { audience: ['assistant'] } }] })]) {
      expect(connectorResult(query, raw)).toBeNull()
    }
  })

  it('keeps Datadog truncation through raw metadata, SDK text and JSON for lists, metrics and tables', () => {
    const metadata = '<METADATA><is_truncated>true</is_truncated></METADATA>'
    const events = { events: [{ id: 'e1', title: 'deploy' }] }
    const text = { type: 'text', text: metadata }
    const eventTool = 'datadog_search_datadog_events'
    for (const raw of [
      metadata + '\nstructuredContent: ' + JSON.stringify(events),
      { is_truncated: true, ...events },
      { content: [text], structuredContent: events },
      { content: [{ type: 'text', text: '{"is_truncated":true}' }], structuredContent: events },
      { jsonrpc: '2.0', id: 'op', result: { content: [text], structuredContent: events } },
    ]) {
      expect(items(eventTool, raw)).toMatchObject({ truncated: true, page: { incomplete: true } })
    }
    const hidden = { ...text, annotations: { audience: ['assistant'] } }
    expect(items(eventTool, { content: [hidden], structuredContent: events }).truncated).toBeUndefined()
    for (const [kind, attributes] of [
      ['metrics', { series: [{ default_label: 'requests' }], times: [1_800_000_000_000], values: [[3]] }],
      ['sheet', { inputs: [{ defaultLabel: 'web', children: [], value: 1 }] }],
    ] as const) {
      const result = connectorResult('datadog_aggregate_rum_events', { content: [text],
        structuredContent: { widget_response: { data: [{ attributes }] } } })
      expect(result).toMatchObject({ kind, truncated: true })
      const view = render(html`<${ConnectorOutput} result=${result}>원문<//>`)
      expect(view.getByText(/결과의 일부만 반환/)).toBeTruthy()
      view.unmount()
    }
  })

  it('preserves exact PagerDuty instants, including fractions and offsets', () => {
    const start = '2026-12-15T08:25:16.084Z'
    const updated = '2026-12-15T17:26:05+09:00'
    const incident = { id: '123', title: 'Check payment', status: 'resolved' }
    const result = items('pagerduty_list_incidents', { incidents: [
      { ...incident, created_at: start, last_status_change_at: updated },
      { ...incident, created_at: '12', last_status_change_at: '2026-12-15' },
    ] })
    expect(result.items[0]?.metadata).toMatchObject({ start, updated })
    expect(result.items[1]?.metadata.start).toBeUndefined()
    expect(result.items[1]?.metadata.updated).toBeUndefined()
    const view = render(html`<${ConnectorOutput} result=${result}>원문<//>`)
    expect([...view.container.querySelectorAll('time')].map(t => t.dateTime)).toEqual([start, updated])
  })

  it('reads Datadog aggregate values without projecting the private render context, query or guessed zeroes', () => {
    const rum = (attributes: object) => connectorResult('datadog_aggregate_rum_events', 'Summary\nstructuredContent: ' + JSON.stringify({
      render_context: { org_name: 'omit me' }, widget_definition: { title: '사용자 수', requests: [{ query: 'omit me' }] },
      widget_response: { data: [{ attributes }] },
    }))
    expect(rum({ series: [{ default_label: 'visits' }], times: [1_800_000_000_000], values: [[0]] }))
      .toMatchObject({ kind: 'metrics', series: [{ name: 'visits', points: [[new Date(1_800_000_000_000).toISOString(), 0]] }] })
    const group = { defaultLabel: '그룹', children: [], value: null }
    const table = rum({ inputs: [group, { ...group, defaultLabel: '앱', value: 0 }] })
    expect(table).toMatchObject({ kind: 'sheet', rows: [['그룹', null], ['앱', 0]] })
    expect(JSON.stringify(table)).not.toContain('omit me')
    expect(rum({ inputs: [{ ...group, children: [{}] }] })).toBeNull()
    expect(rum({ series: [{}], times: [12], values: [[1, 2]] })).toBeNull()
  })

  it('uses a Linear assignee portrait only by choice, retries the failed URL and keeps a fallback for a disallowed host', () => {
    const trusted = 'https://uploads.linear.app/profile/12'
    const issue = { identifier: 'DOC-73', title: '문서 정리', state: { name: 'Done' }, assignee: { name: '강 민지', avatarUrl: trusted } }
    const result = items('linear_list_issues', { issues: [issue,
      { ...issue, identifier: 'DOC-75', assignee: { name: '지원', avatarUrl: 'https://other.invalid/profile' } }], hasNextPage: true })
    expect(result.page?.more).toBe(true)
    expect(result.items[1]?.people?.[0]?.avatar).toBeUndefined()
    const view = render(html`<${ConnectorOutput} result=${result}>원문<//>`)
    const photo = () => view.container.querySelector<HTMLImageElement>('img.cr-avatar')
    expect(photo()).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '강 민지 프로필 사진 불러오기' }))
    expect(photo()?.src).toBe(trusted)
    expect(photo()?.getAttribute('referrerpolicy')).toBe('no-referrer')
    fireEvent.error(photo()!)
    const retry = view.getByRole('button', { name: '강 민지 프로필 사진 다시 불러오기' })
    expect(retry.textContent).toContain('강민')
    fireEvent.click(retry)
    expect(photo()?.src).toBe(trusted)
  })

  it('retains service-specific ownership, pagination and link constraints', () => {
    const pager = items('pagerduty_list_incidents', { incidents: [{ id: '123', title: 'Alert', status: 'triggered',
      html_url: 'https://team.pagerduty.com/incidents/123', assignments: [{ assignee: { summary: 'Nova' } }] }], more: true })
    expect(pager.items[0]?.metadata.assignee).toBe('Nova')
    expect(pager.page?.more).toBe(true)
    const release = items('vercel_list_deployments', { deployments: [{ name: 'Web', uid: 'abc', state: 'READY',
      target: 'production', inspectorUrl: 'https://vercel.com.attacker.invalid', meta: { githubCommitRef: 'main' } }] })
    expect(release.items[0]).toMatchObject({ href: null, metadata: { branch: 'main', status: 'READY' } })
    const tickets = items('zendesk_list_tickets', { tickets: [{ id: 12, subject: 'Help', status: 'new' }], next_page: 'omitted' })
    expect(tickets.items[0]?.title).toBe('#12 · Help')
    expect(tickets.page?.more).toBe(true)
  })

  it('renders ordinary scalar fields literally without hidden MCP blocks, secrets or active links', () => {
    const raw = JSON.stringify({ content: [
      { type: 'text', text: '{"name":"staff only"}', annotations: { audience: ['assistant'] } },
    ], structuredContent: { records: [
      { name: 'A', count: 0, value: false, token: 'omit this', label: 'https://untrusted.invalid' },
      { name: '<b>B</b>', count: 1, value: null, token: 'omit that', label: 'ordinary' },
    ] } })
    const view = render(html`<${StructuredPreview} content=${raw} />`)
    expect(view.getByRole('table').textContent).toContain('A0false<b>B</b>1null')
    expect(view.container.querySelector('b,a,img')).toBeNull()
    expect(view.container.textContent).not.toMatch(/staff only|omit|untrusted/)
    for (const unsafe of [
      { name: 'failure', isError: true },
      { items: [{ name: 'hidden', annotations: { audience: ['assistant'] } }] },
      { items: [{ name: 'hidden', error: 'fail' }] },
      { name: 'no', partial: true }, { resultType: 'input_required', content: [] },
    ]) expect(structuredPreview(JSON.stringify(unsafe))).toBeNull()
    expect(structuredPreview('prefix\n{"name":"ambiguous"}')).toBeNull()
  })

  it('does not expose values whose sibling column identifies a credential', () => {
    for (const record of [
      { name: 'password' }, { key: 'api_key' }, { header: 'Authorization' }, { label: 'Access Token' },
      { name: 'Cookie' }, { header: 'Cookie:' }, { type: 'password' }, { key: '[REDACTED]' },
    ]) {
      const row = { ...record, value: 'opaque example' }
      for (const value of [row, [row], { rows: [row] }, { rows: [{ name: 'safe', value: 4 }, row] },
        { structuredContent: { entries: [row] } }]) {
        expect(structuredPreview(JSON.stringify(value))).toBeNull()
      }
    }
    expect(structuredPreview('{"key":"api_key","key":"safe","value":"opaque example"}')).toBeNull()
    expect(structuredPreview(JSON.stringify({
      content: [{ type: 'text', name: 'password', text: '{"value":"opaque example"}' }],
    }))).toBeNull()
  })

  it('honors the enclosing audience and role before projecting generic fields or a named service card', () => {
    const issue = { identifier: 'OPS-1', title: 'private' }
    const sdk = { content: [], structuredContent: issue }
    const rpc = { jsonrpc: '2.0', id: 0, result: sdk }
    for (const hidden of [
      { annotations: { audience: ['assistant'] } }, { audience: ['assistant'] }, { role: 'assistant' },
      { annotations: { audience: 'user' } },
    ]) {
      for (const value of [
        { ...hidden, structuredContent: issue }, { ...hidden, ...rpc }, { ...rpc, result: { ...hidden, ...sdk } },
        { ...sdk, structuredContent: { ...hidden, ...issue } },
        { content: [{ ...hidden, type: 'text', text: JSON.stringify(issue) }] },
      ]) {
        const wire = JSON.stringify(value)
        expect(structuredPreview(wire)).toBeNull()
        expect(connectorResult('linear_get_issue', wire)).toBeNull()
      }
    }
    expect(structuredPreview(JSON.stringify({ ...sdk, annotations: { audience: ['user'] } }))?.columns).toContain('title')
    const restricted = { annotations: { audience: ['assistant'] } }
    const owner = { name: 'hidden owner', avatarUrl: 'https://uploads.linear.app/profile/1' }
    const result = items('linear_list_issues', { issues: [{ ...issue, assignee: { ...owner, ...restricted } }] })
    expect(result.items[0]?.people).toEqual([])
  })
})
