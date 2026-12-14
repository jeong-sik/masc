// @vitest-environment jsdom
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

function show(tool: string, value: unknown) {
  const result = connectorResult(tool, JSON.stringify({ structuredContent: value }))
  if (!result) throw new Error('No project result')
  return render(html`<${ConnectorOutput} result=${result}>Original<//>`)
}

describe('Project fields from recorded responses', () => {
  afterEach(cleanup)

  it('uses returned Asana projects and sections once and preserves completion, time and zero values', () => {
    const project = { name: 'Venue', gid: 'p' }
    const view = show('asana_get_task', { data: {
      gid: 't', name: 'Doors open', completed: false, resource_subtype: 'milestone',
      projects: [project, { name: 'Audio', gid: 'a' }], memberships: [{ project, section: { name: 'Stage' } }],
      parent: { name: 'Cue' }, tags: [{ name: 'Delivery' }], num_subtasks: 0,
      due_on: '2026-01-01', due_at: '2026-01-01T14:30:00Z',
      custom_fields: [{ name: 'Budget', number_value: 0 }, { name: 'Closed', enabled: false, display_value: null }],
      notes: 'Identify gate', html_notes: '<body>Use <strong>West</strong><img src="https://example.org/a"></body>',
    } })
    for (const text of ['Venue / Stage, Audio', '미완료', '마일스톤', 'Delivery', '상위 작업 Cue', '하위 작업 0',
      '기한 2026-01-01T14:30:00Z', 'Budget', '0', 'Identify gate']) expect(view.getByText(text)).toBeTruthy()
    expect(view.queryByText('Closed')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: /여기서 보기/ }))
    expect(view.getByText('West').tagName).toBe('STRONG')
    expect(view.container.querySelector('img')).toBeNull()
  })

  it('fills Asana section paths only from unambiguous project IDs, in membership order', () => {
    const view = show('asana_get_task', { data: {
      gid: 't', name: 'Show',
      projects: [{ gid: 'a', name: 'Audio' }, { gid: 'p', name: 'Venue' },
        { gid: 'b', name: 'East' }, { gid: 'b', name: 'West' }],
      memberships: [
        { project: { gid: 'p' }, section: { name: 'Stage' } },
        { project: { gid: 'a' }, section: { name: 'Mix' } },
        { project: { gid: 'b' }, section: { name: 'Unknown' } },
        { project: { gid: 'c' }, section: { name: 'Missing' } },
      ],
    } })
    expect(view.getByText('Venue / Stage, Audio / Mix, East, West')).toBeTruthy()
  })

  it.each(['<body></body>', '<img src="https://example.org/missing">', '[REDACTED]'])(
    'keeps Asana notes readable if the formatted alternative is empty (%s)', html_notes => {
      const view = show('asana_get_task', { gid: 't', name: 'Set', notes: 'Prepare the hall', html_notes })
      fireEvent.click(view.getByRole('button', { name: /여기서 보기/ }))
      expect(view.getByText('Prepare the hall')).toBeTruthy()
      expect(view.container.querySelector('img')).toBeNull()
    })

  it('keeps the workflow status chart accessible when there are subtask counts', () => {
    const view = show('asana_get_tasks', { data: [
      { gid: 'a', name: 'Door', completed: false, num_subtasks: 0 },
      { gid: 'b', name: 'Map', completed: true, num_subtasks: 3 },
    ] })
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    fireEvent.click(view.getByRole('button', { name: /미완료.*1건 표로 보기/ }))
    expect(within(view.getByRole('table')).getByText('Door')).toBeTruthy()
    expect(view.queryByText('Map')).toBeNull()
  })

  it('reads typed Notion values under their original field names and keeps identity-only relations private', () => {
    const properties = {
      Label: { type: 'title', title: [{ plain_text: 'My ' }, { text: { content: 'page' } }] },
      Flow: { type: 'status', status: { name: 'Live' } },
      Cost: { type: 'number', number: 0 },
      Signed: { type: 'checkbox', checkbox: false },
      Guests: { type: 'people', people: [{ name: 'Mina' }, { id: 'private' }] },
      Run: { type: 'date', date: { start: '2026-05-02', end: '2026-05-03' } },
      Styles: { type: 'multi_select', multi_select: [{ name: 'Tone', color: 'blue' }, { name: 'Tempo' }] },
      Page: { type: 'relation', relation: [{ id: 'unavailable' }] },
    }
    const view = show('notion_notion-search', { results: [
      { id: 'a', properties }, { id: 'b', title: 'Other' },
    ] })
    for (const text of ['My page', 'Flow · Live', 'Cost', '0', 'Signed', '선택 안 함', 'Guests', 'Mina',
      '2026-05-02 – 2026-05-03', 'Tone', 'Tempo']) expect(view.getByText(text)).toBeTruthy()
    expect(view.container.textContent).not.toMatch(/unavailable|private|기한|담당자/)
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    const table = within(view.getByRole('table'))
    expect(table.getByText(/Cost · 0.*Signed · 선택 안 함/)).toBeTruthy()
    expect(table.getByText('Flow · Live')).toBeTruthy()
  })

  it('separates equal Notion values from different status properties in the chart', () => {
    const results = ['결제 상태', '검수 상태'].map((name, index) => ({
      id: String(index), title: 'Page ' + index, properties: { [name]: { type: 'status', status: { name: '완료' } } },
    }))
    const view = show('notion_notion-search', { results })
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    expect(view.getByRole('button', { name: /검수 상태 · 완료.*1건 표로 보기/ })).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: /결제 상태 · 완료.*1건 표로 보기/ }))
    expect(within(view.getByRole('table')).getByText('Page 0')).toBeTruthy()
    expect(view.queryByText('Page 1')).toBeNull()
  })

  it('keeps available blocks and indicates missing content without exposing page handles', () => {
    const page = { object: 'page_markdown', id: 'page-1', truncated: true,
      unknown_block_ids: ['omitted-block'], markdown: '## Notes\n\n- [x] **Mix**\n\n```diff\n@@ -1 +1 @@\n-a\n+b\n```' }
    const view = show('notion_retrieve_page_markdown', page)
    expect(view.getByRole('heading', { name: 'Notes' })).toBeTruthy()
    expect(view.getByRole('img', { name: '완료' })).toBeTruthy()
    expect(view.getByRole('button', { name: '나란히 보기' })).toBeTruthy()
    expect(view.getByText(/일부 블록/)).toBeTruthy()
    expect(view.container.textContent).not.toMatch(/page-1|omitted-block/)
    expect(connectorResult('notion_retrieve_page_markdown', JSON.stringify({ ...page, markdown: null }))).toBeNull()
    expect(connectorResult('notion_retrieve_page_markdown', JSON.stringify({ ...page, error: 'forbidden' }))).toBeNull()
  })
})
