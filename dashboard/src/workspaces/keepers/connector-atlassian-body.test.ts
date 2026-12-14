// @vitest-environment jsdom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import * as sanitizer from '../../lib/dompurify'
import { html } from '../../lib/html'
import { AtlassianBody } from './connector-atlassian-body'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

const media = { type: 'mediaSingle', content: [{ type: 'media', attrs: { id: 'private-file-id' } }] }

function openCard(tool: string, value: unknown) {
  const result = connectorResult(tool, JSON.stringify(value))
  if (!result) throw new Error('missing result')
  const view = render(html`<${ConnectorOutput} result=${result}><pre>original</pre><//>`)
  fireEvent.click(view.getByRole('button', { name: /여기서 보기/ }))
  return view
}

function showIssue(description: unknown) {
  return openCard('atlassian_getJiraIssue', { key: 'ART-4', fields: { summary: 'Release', description } })
}

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
})

describe('Atlassian body', () => {
  it('keeps DONE and TODO distinct without inventing a state for unknown ADF tasks', () => {
    const view = showIssue({ type: 'doc', content: [{
      type: 'taskList', content: ['DONE', 'TODO', 'OTHER'].map(state => ({
        type: 'taskItem', attrs: { state }, content: [{ type: 'text', text: 'review', marks: [{ type: 'strong' }] }],
      })),
    }] })
    const items = view.container.querySelectorAll('.ca-body li')
    expect(Array.from(items, item => item.textContent)).toEqual(['☑ review', '☐ review', 'review'])
    expect(items[0]?.querySelector('strong')?.textContent).toBe('review')
    expect(view.container.querySelector('.ca-body input, .ca-body button')).toBeNull()
  })

  it('renders Markdown tasks as read-only marks and leaves normal bullets alone', () => {
    const view = showIssue('- [x] review\n- [ ] review\n- review')
    const items = view.container.querySelectorAll('.ca-body li')
    expect(Array.from(items, item => item.textContent)).toEqual(['☑ review', '☐ review', 'review'])
    expect(view.container.querySelector('.ca-body input, .ca-body button')).toBeNull()
  })

  it('points to the original instead of opening a blank Jira description for media without alt text', () => {
    const view = showIssue({ type: 'doc', content: [media] })
    expect(view.getByText('본문은 결과 원문에서 확인하세요.')).toBeTruthy()
    expect(view.queryByText('설명')).toBeNull()
    expect(view.container.querySelector('img, video, iframe')).toBeNull()
    expect(view.container.textContent).not.toContain('private-file-id')
  })

  it('prefers a supplied summary for empty ADF and keeps readable media captions', () => {
    const body = (content: unknown[]) => html`
      <${AtlassianBody} label="설명" href=${null} body=${{ format: 'adf', content }}>
        <p>문서 요약</p>
      <//>`
    const view = render(body([media, { type: 'paragraph', content: [
      { type: 'text', text: '  ' }, { type: 'hardBreak' }, { type: 'mention', attrs: { id: 'private' } },
    ] }]))
    expect(view.getByText('문서 요약')).toBeTruthy()
    expect(view.queryByText('설명')).toBeNull()
    view.rerender(body([{ type: 'mediaSingle', content: [{ type: 'media', attrs: { alt: '도면' } }] }]))
    expect(view.getByText('도면')).toBeTruthy()
    expect(view.queryByText('문서 요약')).toBeNull()
  })

  it('keeps UTC calendar dates inline and ignores malformed timestamps', () => {
    const view = showIssue({ type: 'doc', content: [{ type: 'paragraph', content: [
      { type: 'text', text: 'Due ' }, { type: 'date', attrs: { timestamp: '1767139200000' } },
      { type: 'date', attrs: { timestamp: '1767139200000x' } }, { type: 'date', attrs: { timestamp: ' ' } },
      { type: 'date', attrs: { timestamp: Number.MAX_SAFE_INTEGER } },
    ] }] })
    expect(view.getByText('Due 2025-12-31')).toBeTruthy()
  })

  it.each(['storage', 'adf'])('preserves readable header and data spans in %s tables', format => {
    const cell = (type: string, text: string, attrs = {}) => ({
      type, attrs, content: [{ type: 'paragraph', content: [{ type: 'text', text }] }],
    })
    const description = format === 'storage' ? {
      representation: 'storage',
      value: '<table><tr><th colspan="2" style="color:red">Team</th><th>Status</th></tr>'
        + '<tr><td rowspan="2">A</td><td>B</td><td>Done</td></tr>'
        + '<tr><td colspan="2px" rowspan="-1">C</td><td>Todo</td></tr></table>',
    } : {
      type: 'doc', content: [{ type: 'table', content: [
        { type: 'tableRow', content: [cell('tableHeader', 'Team', { colspan: 2 }), cell('tableHeader', 'Status')] },
        { type: 'tableRow', content: [cell('tableCell', 'A', { rowspan: 2 }), cell('tableCell', 'B'), cell('tableCell', 'Done')] },
        { type: 'tableRow', content: [cell('tableCell', 'C', { colspan: 1.5, rowspan: -1 }), cell('tableCell', 'Todo')] },
      ] }],
    }
    const view = format === 'storage'
      ? openCard('atlassian_getConfluenceContent', { id: '41', title: 'Plan', body: description })
      : showIssue(description)
    const header = view.getByRole('columnheader', { name: 'Team' })
    expect(header.getAttribute('colspan')).toBe('2')
    expect(header.hasAttribute('style')).toBe(false)
    expect(view.getByRole('cell', { name: 'A' }).getAttribute('rowspan')).toBe('2')
    const malformed = view.getByRole('cell', { name: 'C' })
    expect(malformed.hasAttribute('colspan')).toBe(false)
    expect(malformed.hasAttribute('rowspan')).toBe(false)
  })

  it('discards whitespace between table elements but keeps inline spaces', () => {
    const view = showIssue('| Name | Status |\n| --- | --- |\n| **A** *B* | Done |')
    const table = view.getByRole('table')
    for (const parent of [table, ...table.querySelectorAll('thead, tbody, tr')]) {
      expect(Array.from(parent.childNodes).some(node => node.nodeType === Node.TEXT_NODE)).toBe(false)
    }
    expect(view.getByRole('cell', { name: 'A B' }).textContent).toBe('A B')
  })

  it('reuses a parsed string across new body objects and updates changed links', () => {
    const sanitize = vi.spyOn(sanitizer, 'sanitizeHtml')
    const text = '[Issue](/browse/ART-4)'
    const element = (site: string) => html`
      <${AtlassianBody} label="설명" href=${site} body=${{ format: 'markdown', text }} />`
    const view = render(element('https://studio.atlassian.net'))
    expect(sanitize).toHaveBeenCalledTimes(1)
    view.rerender(element('https://studio.atlassian.net'))
    expect(sanitize).toHaveBeenCalledTimes(1)
    view.rerender(element('https://other.atlassian.net'))
    expect(view.getByRole('link', { name: 'Issue' }).getAttribute('href')).toBe('https://other.atlassian.net/browse/ART-4')
  })
})
