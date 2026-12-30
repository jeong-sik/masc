// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import * as clipboard from '../../components/common/copyable-code'
import { html } from '../../lib/html'
import { ConnectorProse } from './connector-prose'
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
  afterEach(() => { cleanup(); vi.unstubAllGlobals(); vi.restoreAllMocks() })

  it('copies Markdown code as authored, including literal tags and deliberate final breaks', () => {
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(false)
    const content = '```html\n<br>\n```\n\n```ts\na\n\n```\n\n<pre>a<br><b>b</b><br></pre>'
    const view = read('github_fetch_file', { ...file, content })
    for (const button of view.getAllByTestId('rich-code-copy-btn')) fireEvent.click(button)
    expect(copy.mock.calls).toEqual([['<br>'], ['a\n'], ['a\nb\n']])
  })

  it.each([
    ['---\ntitle: Summary\n---\n\nBody', 'hr'],
    ['Intro\n\n---\n\nBody', 'hr'],
    ['Intro  \nBody', 'br'],
    ['Intro<br>Body', 'br'],
  ])('renders a separator or hard break in %s', (content, tag) => {
    const view = read('github_fetch_file', { ...file, content })
    expect(view.container.querySelector('.cp-prose ' + tag)).toBeTruthy()
    expect(view.container.textContent).toContain('Body')
  })

  it('writes a heading as a line of text where the page has many short texts', () => {
    const view = render(html`<${ConnectorProse} source=${'# Report\n\nAll done.'} outline=${false} />`)
    expect(view.getByText('Report')).toBeTruthy()
    expect(view.queryByRole('heading')).toBeNull()
  })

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

  it('loads a review portrait only on request and keeps the comment on the same PR', () => {
    const avatar = 'https://avatars.githubusercontent.com/u/123'
    const view = read('github_fetch_pr_comments', { comments: [
      { user: { login: 'sol', avatar_url: avatar }, body: 'Ready' },
    ] })
    expect(view.container.querySelector('img.cr-avatar')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '@sol 프로필 사진 불러오기' }))
    expect(view.container.querySelector('img.cr-avatar')?.getAttribute('src')).toBe(avatar)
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

describe('GitHub discussion and change provenance', () => {
  afterEach(cleanup)

  const pullUrl = 'https://github.com/team/studio/pull/7'
  const pull = { number: 7, title: 'Test', base: { repo: { full_name: 'team/studio' } } }
  const diff = '@@ -1 +1 @@\n-a\n+b'

  it('keeps PR descriptions in the table after filtering by chart status', () => {
    const view = read('github_list_pull_requests', [
      { ...pull, state: 'open', body: 'Open **now**' },
      { number: 8, title: 'Before', state: 'closed', body: 'Old' },
    ])
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    fireEvent.click(view.getByRole('button', { name: '“open” 1건 표로 보기' }))
    const table = within(view.getByRole('table'))
    expect(table.getByRole('cell', { name: 'Open **now**' })).toBeTruthy()
    expect(table.queryByText('Old')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '필터 해제' }))
    expect(table.getByText('Old')).toBeTruthy()
  })

  it('keeps ordinary comments alongside bodyless reviews with submission times and nested review states', () => {
    const view = read('github_fetch_pr_comments', { display_url: pullUrl, comments: [
      { body: 'See **guide**' },
      { user: { login: 'sol' }, state: 'APPROVED', submitted_at: '2026-03-01T04:30:00Z', body: '' },
      { review: { state: 'CHANGES_REQUESTED' }, body: 'Adjust timing' },
    ] })
    expect(view.getByText('guide').tagName).toBe('STRONG')
    expect(view.getByText('APPROVED')).toBeTruthy()
    expect(view.getByText('CHANGES_REQUESTED')).toBeTruthy()
    const approvalTime = view.getByText('APPROVED').closest('li')?.querySelector('time')
    expect(approvalTime?.dateTime).toBe('2026-03-01T04:30:00.000Z')
    expect(approvalTime?.textContent).toBeTruthy()
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    const table = within(view.getByRole('table'))
    expect(table.getByText('See **guide**')).toBeTruthy()
    expect(table.getByText('Adjust timing')).toBeTruthy()
    expect(table.getByText('APPROVED')).toBeTruthy()
    expect(table.getByText('2026-03-01T04:30:00.000Z')).toBeTruthy()
  })

  it('exposes the comment body column without reviews or metadata', () => {
    const view = read('github_fetch_issue_comments', { comments: [{ body: 'One' }, { body: 'Two' }] })
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    expect(view.getByRole('cell', { name: 'One' })).toBeTruthy()
    expect(view.getByRole('cell', { name: 'Two' })).toBeTruthy()
  })

  it('preserves the leading spaces that make Markdown code in issues, pulls and comments', () => {
    const body = '    **literal**\n'
    for (const [tool, data] of [
      ['github_issue_read', { ...pull, body }], ['github_get_pr_info', { ...pull, body }],
      ['github_fetch_pr_comments', { comments: [{ body }] }],
    ] as const) {
      const view = read(tool, data)
      expect(view.container.querySelector('.cp-prose .rich-code-line')?.textContent).toContain('**literal**')
      view.unmount()
    }
  })

  it('warns when only part of the named PR file list was returned', () => {
    const files = [{ filename: 'app.ts', patch: diff }]
    const direct = read('github_pull_request_read', { ...pull, changed_files: 2, files })
    expect(direct.getByText('일부 변경만 받았습니다.')).toBeTruthy()
    expect(direct.getByText('+b')).toBeTruthy()
    direct.unmount()
    const wrapped = read('github_fetch_pr', { pull_request: pull, changed_files: 2, files })
    expect(wrapped.getByText('일부 변경만 받았습니다.')).toBeTruthy()
    wrapped.unmount()
    const complete = read('github_pull_request_read', { ...pull, changed_files: 1, files })
    expect(complete.queryByText('일부 변경만 받았습니다.')).toBeNull()
  })

  it.each(['truncated', 'too_large', 'has_more'])('leaves a %s file in the original viewer without a code copy control', flag => {
    const source = { display_title: 'app.ts', encoding: 'utf-8', content: 'function render() {' }
    const result = connectorResult('github_fetch_file', JSON.stringify({ structuredContent: { ...source, [flag]: true } }))
    expect(result).toBeNull()
    const complete = read('github_fetch_file', { ...source, [flag]: false })
    expect(complete.getByTestId('rich-code-copy-btn')).toBeTruthy()
  })

  it.each(['truncated', 'too_large', 'has_more'])('keeps wrapper %s and the recorded change source', flag => {
    const view = read('github_fetch_pr', {
      pull_request: { ...pull, [flag]: false }, [flag]: true, diff,
      display_title: 'Studio changes', display_url: pullUrl,
    })
    const changes = within(view.getByRole('group', { name: '코드 변경' }))
    expect(changes.getByText('일부 변경만 받았습니다.')).toBeTruthy()
    expect(changes.getByRole('link', { name: 'Studio changes' }).getAttribute('href')).toBe(pullUrl)
    expect(view.getByRole('link', { name: '#7 · Test' }).getAttribute('href')).toBe(pullUrl)
  })

  it('keeps a direct or nested PR continuation even when the wrapper has no more results', () => {
    const direct = { ...pull, has_more: true, diff, display_title: 'Studio changes', display_url: pullUrl }
    for (const [tool, data] of [
      ['github_get_pr_info', direct], ['github_fetch_pr', { pull_request: direct, has_more: false }],
    ] as const) {
      const view = read(tool, data)
      const changes = within(view.getByRole('group', { name: '코드 변경' }))
      expect(changes.getByText('일부 변경만 받았습니다.')).toBeTruthy()
      expect(changes.getByRole('link', { name: 'Studio changes' }).getAttribute('href')).toBe(pullUrl)
      view.unmount()
    }
  })

  it('uses explicit wrapper title, number and browser URL when missing inside the pull', () => {
    const view = read('github_fetch_pr', {
      pull_request: { body: '## Details' }, title: 'Test', pr_number: 7, display_url: '', url: pullUrl,
    })
    expect(view.getByRole('heading', { name: 'Details' })).toBeTruthy()
    expect(view.getByRole('link', { name: '#7 · Test' }).getAttribute('href')).toBe(pullUrl)
  })

  it.each(['/team/studio/pull/8', '/other/studio/pull/7', '/team/studio/issues/7'])(
    'does not attach a wrapper link for a different pull at %s', path => {
      const view = read('github_fetch_pr', { pull_request: pull, display_url: 'https://github.com' + path, diff })
      expect(view.queryByRole('link')).toBeNull()
      expect(view.getByText('#7 · Test')).toBeTruthy()
    })

  it('checks a wrapper against the pull API identity without turning an API URL into a browser link', () => {
    const api = 'https://api.github.com/repos/team/studio/pulls/7'
    for (const url of [api.replace('team/', 'other/'), api.replace('/7', '/8')]) {
      const view = read('github_fetch_pr', {
        pull_request: { number: 7, title: 'Test', url }, display_url: pullUrl, diff,
      })
      expect(view.queryByRole('link')).toBeNull()
      view.unmount()
    }
    const valid = read('github_fetch_pr', {
      pull_request: { ...pull, url: api }, display_url: pullUrl,
    })
    expect(valid.getByRole('link', { name: '#7 · Test' }).getAttribute('href')).toBe(pullUrl)
  })

  it('keeps a pull number, title and description alongside the diff for pr_number responses', () => {
    const view = read('github_get_pr_info', { pr_number: 42, title: 'Track', body: 'Playback', diff })
    expect(view.getByText('#42 · Track')).toBeTruthy()
    expect(view.getByText('Playback')).toBeTruthy()
    expect(view.getByText('+b')).toBeTruthy()
  })

  it('keeps the rest of a thread readable when a body is empty or masked', () => {
    const view = read('github_fetch_pr_comments', { comments: [
      { body: 'First' }, { body: '' }, { body: '[REDACTED]' }, { body: '**Last**' },
    ] })
    expect(view.getByText('First')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '나머지 1건 보기' }))
    expect(view.getByText('Last').tagName).toBe('STRONG')
    expect(view.getByText('본문 없음')).toBeTruthy()
    expect(view.getByText('본문 가림')).toBeTruthy()
  })

  it('validates browser and API parent coordinates before linking a comment', () => {
    const target = pullUrl + '#discussion_r12'
    const comments = [{ body: 'First', html_url: target }]
    const api = 'https://api.github.com/repos/team/studio/pulls/7/comments'
    const page = read('github_fetch_pr_comments', { comments, url: api })
    expect(page.getByRole('link').getAttribute('href')).toBe(target)
    page.unmount()
    for (const parent of [{ html_url: pullUrl + '1' }, { url: api.replace('/7/', '/8/') },
      { display_url: pullUrl, html_url: pullUrl.replace('team', 'other') }]) {
      const invalid = read('github_fetch_pr_comments', { comments, ...parent })
      expect(invalid.queryByRole('link')).toBeNull()
      invalid.unmount()
    }
  })

  it('keeps only links to comments within the recorded discussion', () => {
    const target = pullUrl + '#pullrequestreview-123'
    const view = read('github_fetch_pr_comments', { display_url: pullUrl, comments: [
      { body: 'Review', url: target }, { body: 'Other pull', url: pullUrl + '0#issuecomment-1' },
      { body: 'Other repo', html_url: target.replace('/studio/', '/other/') },
      { body: 'Other issue', url: target.replace('/pull/', '/issues/') },
      { body: 'Other page', url },
    ] })
    expect(view.getAllByRole('link').map(link => link.getAttribute('href'))).toEqual([target])
  })

  it('keeps an issue comment on its own issue and a percent-encoded path on its own blob', () => {
    const issueUrl = pullUrl.replace('/pull/', '/issues/')
    const target = issueUrl + '#issuecomment-91'
    const issue = read('github_fetch_issue_comments', { display_url: issueUrl, comments: [
      { body: 'Issue', html_url: target }, { body: 'Elsewhere', url: pullUrl + '#issuecomment-91' },
    ] })
    expect(issue.getAllByRole('link').map(link => link.getAttribute('href'))).toEqual([target])
    issue.unmount()
    const encoded = url.replace('guide.md', 'docs/quick%20start.md')
    const doc = read('github_fetch_file', {
      ...file, display_title: 'quick start.md', display_url: encoded, content: 'Text',
    })
    expect(doc.getByRole('link', { name: 'quick start.md' }).getAttribute('href')).toBe(encoded)
  })

  it('uses a file link only for its own blob and filename', () => {
    for (const display_url of [url.replace('guide.md', 'other.md'), url.replace('/blob/', '/tree/')]) {
      const view = read('github_fetch_file', { ...file, display_url, content: '## Retained' })
      expect(view.getByRole('heading', { name: 'Retained' })).toBeTruthy()
      expect(view.queryByRole('link')).toBeNull()
      view.unmount()
    }
  })

  it('applies CJK range-tilde, tilde-adjacent codespan, and particle-flanked emphasis rules', () => {
    const source = '2026-12-30T02:22Z~02:23Z / 11:22~11:23 KST (`02:22:52Z`~`02:23:09Z` 실측) · **`askda8cb91da9e36883`**을 · ~~구버전~~'
    const view = render(html`<${ConnectorProse} source=${source} />`)
    expect(Array.from(view.container.querySelectorAll('del'), el => el.textContent)).toEqual(['구버전'])
    expect(Array.from(view.container.querySelectorAll('code'), el => el.textContent)).toEqual([
      '02:22:52Z',
      '02:23:09Z',
      'askda8cb91da9e36883',
    ])
    expect(view.container.querySelector('strong > code')?.textContent).toBe('askda8cb91da9e36883')
    expect(view.container.textContent).not.toContain('**')
    expect(view.container.textContent).not.toContain('`')
  })
})
