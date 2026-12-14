// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

function read(tool: string, value: unknown) {
  const result = connectorResult(tool, JSON.stringify({ structuredContent: value }))
  if (!result) throw new Error('No result for ' + tool)
  return render(html`<${ConnectorOutput} result=${result}><pre>Original record</pre><//>`)
}
const url = 'https://github.com/team/studio/blob/main/guide.md'
const file = { display_title: 'guide.md', display_url: url, encoding: 'utf-8' }
const text = [
  '## Run sheet', '', '> **Open** the east door', '', '- [x] Signs', '- [ ] Lights', '',
  'Room | Seats', ':--- | ---:', 'A | 42', '', 'Use `open()`.', '',
  '```ts', 'const room = "East"', '```', '', '```diff', '@@ -2 +2 @@', '-west', '+east', '```',
].join('\n')

describe('Reading connector documents', () => {
  afterEach(() => { cleanup(); vi.unstubAllGlobals() })

  it('reads GFM, highlights source, and switches the same file back to plain Markdown', async () => {
    const view = read('github_fetch_file', { ...file, content: text })
    expect(view.getByRole('link', { name: 'guide.md' }).getAttribute('href')).toBe(url)
    expect(view.getByRole('heading', { name: 'Run sheet' })).toBeTruthy()
    expect(view.container.querySelector('blockquote strong')?.textContent).toBe('Open')
    expect(view.getByRole('cell', { name: '42' })).toBeTruthy()
    expect(view.getByRole('img', { name: '완료' }).parentElement?.textContent).toContain('Signs')
    expect(view.getByText('open()').tagName).toBe('CODE')
    await waitFor(() => expect(view.container.querySelector('.tok-kw')?.textContent).toBe('const'))
    expect(view.container.querySelector('.udiff-gutter--new')?.textContent).toBe('')
    fireEvent.click(view.getByRole('button', { name: '나란히 보기' }))
    expect(view.getByText('변경 후')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '소스 보기' }))
    expect(view.queryByRole('table')).toBeNull()
    expect(view.container.querySelector('.rich-code-line')?.textContent).toContain('## Run sheet')
    fireEvent.click(view.getByRole('button', { name: '서식 보기' }))
    expect(view.getByRole('table')).toBeTruthy()
  })

  it('keeps active HTML, embeds and unverified links out of the result, including classified query parameters', () => {
    vi.stubGlobal('fetch', vi.fn())
    const view = read('github_issue_read', {
      number: 3, title: 'Exhibit', html_url: 'https://github.com/team/studio/issues/3',
      body: [
        '[design](/team/studio/pull/14) [web](https://example.org) [key](https://github.com/test?token=hidden)',
        '![poster](https://example.org/pixel) ![[media:secret.png]]',
        '<img src=x onerror="bad()"><iframe src="https://example.org"></iframe><script>bad()</script>',
        '', '```html', '<button onclick="bad()">example</button>', '```',
      ].join('\n'),
    })
    const prose = view.container.querySelector<HTMLElement>('.cp-prose')!
    const links = within(prose).getAllByRole('link')
    expect(links.map(a => a.getAttribute('href'))).toEqual(['https://github.com/team/studio/pull/14'])
    expect(prose.querySelector('script,iframe,img,audio,object,form,[onclick],[onerror],[data-masc-embed-kind]')).toBeNull()
    expect(prose.textContent).toContain('poster')
    expect(prose.querySelector('code')?.textContent).toContain('<button onclick="bad()">example</button>')
    expect(fetch).not.toHaveBeenCalled()
  })

  it('shows PR Markdown next to its actual hunk without making a patch from change totals', () => {
    const pr = { number: 7, title: 'Test', additions: 10, deletions: 2, body: '### Summary\n\nReady.' }
    const view = read('github_get_pr_info', { ...pr, diff: '@@ -2 +2 @@\n-a\n+b' })
    expect(view.getByRole('heading', { name: 'Summary' })).toBeTruthy()
    expect(view.getByRole('group', { name: '코드 변경' })).toBeTruthy()
    view.unmount()
    const summary = read('github_get_pr_info', pr)
    expect(summary.queryByRole('group', { name: '코드 변경' })).toBeNull()
    summary.unmount()
    const wrapped = read('github_fetch_pr', { pull_request: pr, diff: '@@ -1 +1 @@\n-a\n+b' })
    expect(wrapped.getAllByRole('group', { name: '코드 변경' })).toHaveLength(1)
  })

  it('reads a returned review comment with its own code, author and location', () => {
    const view = read('github_fetch_pr_comments', { comments: [
      { user: { login: 'sol' }, body: 'Use **East**.', path: 'app.ts', line: 4, created_at: '2026-03-01T00:00:00Z' },
    ] })
    expect(view.getByText('@sol')).toBeTruthy()
    expect(view.getByText('East').tagName).toBe('STRONG')
    expect(view.getByText('app.ts:4')).toBeTruthy()
  })

  it('does not treat ordinary plaintext, non-UTF8 output, LFS pointers or errors as Markdown', () => {
    expect(read('docs_read_document', { title: 'Log', text: '**Keep stars**' }).getByText('**Keep stars**')).toBeTruthy()
    for (const extra of [{ git_lfs_pointer: true }, { encoding: 'base64' }, { error: 'unavailable' }]) {
      expect(connectorResult('github_fetch_file', JSON.stringify({ ...file, content: '## Not read', ...extra }))).toBeNull()
    }
  })
})
