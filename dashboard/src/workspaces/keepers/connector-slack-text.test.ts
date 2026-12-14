// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import * as clipboard from '../../components/common/copyable-code'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

const channel = { name: 'release' }

function read(...messages: object[]) {
  const result = connectorResult('slack_search_messages', JSON.stringify({
    messages: { matches: messages.map(record => ({ user: 'Mira', channel, ...record })) },
  }))
  if (!result) throw new Error('No Slack result')
  return render(html`<${ConnectorOutput} result=${result} />`)
}

describe('Recorded Slack text', () => {
  afterEach(() => { cleanup(); vi.unstubAllGlobals(); vi.restoreAllMocks() })

  it('leaves unfinished fences and plain text inert while keeping Korean emphasis and identifiers distinct', () => {
    const tail = '```\n:rocket: <https://github.com/team/studio/pull/7|review>  '
    const view = read({ text: '*배포*를 확인_대기_중 `:rocket:`\n' + tail },
      { text: '*plain* :rocket:', mrkdwn: false })
    expect(view.getByText('배포').tagName).toBe('STRONG')
    expect(view.getByText(':rocket:').tagName).toBe('CODE')
    expect(view.container.textContent).toContain('확인_대기_중')
    expect(view.container.textContent).toContain(tail)
    expect(view.getByText('*plain* :rocket:')).toBeTruthy()
    expect(view.queryByRole('link')).toBeNull()
  })

  it('copies a last blank context line without counting the closing fence as a missing line', () => {
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(false)
    const patch = '@@ -1,2 +1,2 @@\n-old\n+new\n'
    const view = read({ text: '```\n' + patch + '\n```' }, { text: '```\n' + patch + '```' })
    fireEvent.click(view.getByTestId('udiff-copy-btn'))
    expect(copy).toHaveBeenCalledWith(patch + '\n')
    fireEvent.click(view.getByRole('button', { name: '나란히 보기' }))
    expect(view.container.querySelectorAll('.udiff-pair [data-kind="ctx"]')).toHaveLength(2)
    expect(view.getByTestId('rich-code-copy-btn')).toBeTruthy()
  })

  it('retains the label and destination of a transcript link as text', () => {
    const address = 'https://github.com/team/studio/pull/7'
    const results = ['# Search Results for: q', '## Messages (1 result)', '### Result 1 of 1',
      'Channel: #release', 'From: Mira', 'Time: now', 'Message_ts: 123',
      'Permalink: [Open](https://team.slack.com/archives/C1/p123)', 'Text:', '> <' + address + '|review>'].join('\n')
    const result = connectorResult('slack_slack_search_public', JSON.stringify({ results }))
    const view = render(html`<${ConnectorOutput} result=${result} />`)
    expect(view.container.textContent).toContain(address)
    expect(view.container.textContent).toContain('review')
    expect(view.getByRole('link').getAttribute('href')).toContain('team.slack.com')
  })

  it('keeps nested lists in the message and their markers in the table, rejecting ungrounded indentation', () => {
    const list = (indent: number, text: string) => ({ type: 'rich_text_list', style: 'bullet', indent,
      elements: [{ type: 'rich_text_section', elements: [{ type: 'text', text }] }] })
    const view = read({ blocks: [{ type: 'rich_text', elements: [list(0, 'One'), list(1, 'Child'), list(0, 'Two')] }] },
      { text: 'fallback', blocks: [{ type: 'rich_text', elements: [list(1e9, 'Malformed')] }] })
    expect(view.container.querySelector('.csl-body li ul li')?.textContent).toBe('Child')
    expect(view.getByText('fallback')).toBeTruthy()
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    expect(view.getByRole('table').textContent).toContain('- One\n  - Child\n- Two')
  })

  it('renders Slack emphasis, quotes, inline code and a verified link without turning arbitrary markup into HTML', () => {
    vi.stubGlobal('fetch', vi.fn())
    const view = read({ text: [
      '*Ship* _today_ ~later~ `*literal*` :eyes: <#C1|builds>',
      '> review &amp; deploy', '<https://github.com/team/app/pull/8|PR 8>',
      '<https://example.org/ad|advert>', '<img src=x> a_b_c',
    ].join('\n') })
    expect(view.getByText('Ship').tagName).toBe('STRONG')
    expect(view.getByText('today').tagName).toBe('EM')
    expect(view.getByText('later').tagName).toBe('S')
    expect(view.getByText('*literal*').tagName).toBe('CODE')
    expect(view.getByText('#builds').tagName).toBe('MARK')
    expect(view.container.querySelector('blockquote')?.textContent).toBe('review & deploy')
    expect(view.getByRole('link', { name: 'PR 8' }).getAttribute('href')).toBe('https://github.com/team/app/pull/8')
    expect(view.queryByRole('link', { name: 'advert' })).toBeNull()
    expect(view.container.querySelector('img')).toBeNull()
    expect(view.container.textContent).toContain('<img src=x> a_b_c')
    expect(fetch).not.toHaveBeenCalled()
  })

  it('keeps code separate from prose and requires complete patch ranges for split mode', () => {
    const view = read({ text: '```\n@@ -1 +1 @@\n-const n = 4\n+const n = 0\n```' },
      { text: '```\n@@ -1,8 +1 @@\n-no\n+&lt;script&gt;\n```' })
    const split = view.getByRole('button', { name: '나란히 보기' })
    fireEvent.click(split)
    expect(view.getByText('변경 전')).toBeTruthy()
    expect(view.getByText('+<script>')).toBeTruthy()
    expect(view.container.querySelector('script')).toBeNull()
    fireEvent.click(view.getAllByRole('button', { name: 'Mira 여기서 보기' })[0]!)
    expect(split.getAttribute('aria-pressed')).toBe('true')
  })

  it('keeps block style, ordered offsets and preformatted spacing, including blocks without a fallback', () => {
    const blocks = [{ type: 'rich_text', elements: [
      { type: 'rich_text_section', elements: [{ type: 'text', text: 'Agenda', style: { bold: true } }] },
      { type: 'rich_text_list', style: 'ordered', offset: 2, elements: [
        { type: 'rich_text_section', elements: [{ type: 'text', text: 'Prepare' }] },
        { type: 'rich_text_section', elements: [{ type: 'emoji', name: 'rocket' }] },
      ] },
      { type: 'rich_text_preformatted', elements: [{ type: 'text', text: '  **source**' }, { type: 'emoji', name: 'rocket' }] },
    ] }]
    const view = read({ blocks }, { text: 'fallback', blocks: [
      { type: 'section', text: { type: 'plain_text', text: '*keep*' } },
    ] })
    expect(view.getByText('Agenda').tagName).toBe('STRONG')
    expect(view.container.querySelector('ol')?.getAttribute('start')).toBe('3')
    expect(view.container.querySelector('.rich-code-line')?.textContent).toBe('  **source**:rocket:')
    expect(view.getByText('*keep*').tagName).not.toBe('STRONG')
    expect(view.queryByText('fallback')).toBeNull()
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    expect(within(view.getByRole('table')).getByText(/Agenda.*Prepare.*🚀/)).toBeTruthy()
  })

  it('falls back to delivered text rather than showing only supported fragments or resolving identities', () => {
    const view = read({ text: '*plain*', mrkdwn: false, blocks: [{ type: 'rich_text', elements: [
      { type: 'rich_text_section', elements: [{ type: 'text', text: 'truncated' }, { type: 'user', user_id: 'hidden-id' }] },
    ] }] })
    expect(view.getByText('*plain*')).toBeTruthy()
    expect(view.container.textContent).not.toMatch(/hidden-id|truncated/)
  })
})
