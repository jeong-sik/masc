// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import * as tokens from '../../components/common/use-code-tokens'
import { connectorResult } from './connector-results'
import { ConnectorOutput } from './connector-result-cards'

const change = '@@ -4,2 +7,3 @@ render\n same\n-before\n+after\n+more'
const href = 'https://github.com/team/studio/pull/78'
function decode(tool: string, value: unknown) {
  return connectorResult('github_' + tool, JSON.stringify({ structuredContent: value }))
}
function show(tool: string, value: unknown) {
  const result = decode(tool, value)
  if (!result) throw new Error('Missing changes for ' + tool)
  return render(html`<${ConnectorOutput} result=${result}><pre>원본 응답</pre><//>`)
}

describe('Reviewing a recorded GitHub change', () => {
  afterEach(() => { cleanup(); vi.unstubAllGlobals() })

  it.each(['pull_request_read', 'get_pr_info'])('keeps untitled pr_number patches in %s', tool => {
    const diff = '@@ -1 +1 @@\n-a\n+b'
    const pr = { pr_number: 78, display_url: href }
    const anonymous = show(tool, { ...pr, diff })
    expect(anonymous.getByRole('link', { name: '#78' }).getAttribute('href')).toBe(href)
    expect(anonymous.getByText('+b')).toBeTruthy()
    anonymous.unmount()
    const files = [{ filename: 'app.ts', patch: diff }]
    const named = show(tool, { ...pr, files, changed_files: 2, display_url: href + '9' })
    expect(named.getByText('app.ts')).toBeTruthy()
    expect(named.getByText('+b')).toBeTruthy()
    expect(named.getByText('일부 변경만 받았습니다.')).toBeTruthy()
    expect(named.queryByRole('link')).toBeNull()
    expect(decode(tool, { ...pr, display_title: 'Launch', diff })).toMatchObject({
      kind: 'list', items: [{ title: '#78 · Launch', changes: { files: [{ patch: diff }] } }],
    })
    expect(decode(tool, { ...pr, diff: '@@ -1 +1 @@\n-a' })).toBeNull()
    expect(decode(tool, { ...pr, diff, files: [{ filename: 'app.ts', error: 'bad' }] })).toBeNull()
    expect(decode(tool, { pr_number: -1, diff })).toBeNull()
    const fileLink = JSON.stringify({ ...pr, files, display_url: href + '/files' })
    expect(connectorResult('github_' + tool, fileLink, { pullNumber: 78 })).toMatchObject({ href: href + '/files' })
    for (const input of [{ pullNumber: 79 }, '{"pr_number":79}', { repository_full_name: 'other/studio' }]) {
      expect(connectorResult('github_' + tool, fileLink, input)).toMatchObject({ kind: 'changes', href: undefined })
    }
  })

  it('reads the GitHub MCP get_diff text and its structured projection without duplicating the patch', () => {
    const text = 'diff --git a/show.ts b/show.ts\r\n--- a/show.ts\r\n+++ b/show.ts\r\n@@ -1 +1 @@\r\n-a\r\n+b\r\n'
    const request = { method: 'get_diff', owner: 'team', repo: 'studio', pullNumber: 78 }
    const block = { type: 'text', text, annotations: { audience: ['user'] } }
    const sdk = { content: [block], resultType: 'complete' }
    const check = (body: string | Record<string, unknown>) => {
      const result = connectorResult('github_pull_request_read', body, request)
      expect(result).toMatchObject({ kind: 'changes', files: [{ filename: 'show.ts', patch: text }] })
      expect(result?.kind === 'changes' && result.files).toHaveLength(1)
    }
    expect(connectorResult('github_pull_request_read', text, request)).toBeNull()
    const payload = { jsonrpc: '2.0', id: 1, result: sdk }
    check(payload)
    expect(connectorResult('github_pull_request_read', JSON.stringify(payload), request)).toBeNull()
    check(JSON.stringify({ ...sdk, structuredContent: { diff: text } }))
    check(text + '\nstructuredContent: ' + JSON.stringify({ diff: text }))
    expect(connectorResult('github_get_pr_diff', text)).toBeNull()
    expect(connectorResult('github_get_pr_diff', payload)).toMatchObject({ kind: 'changes' })
    expect(connectorResult('github_pull_request_read', payload, '{"method":"get_reviews"}')).toBeNull()
    expect(connectorResult('github_get_pr_info', payload)).toBeNull()
    expect(connectorResult('github_pull_request_read', '@@ -1 +1 @@\n-a', request)).toBeNull()
    expect(connectorResult('github_pull_request_read', text + '\nstructuredContent: {}', request)).toBeNull()
    expect(connectorResult('github_pull_request_read', 'MCP resource reference: {"uri":"note:a"}\n' + text, request)).toBeNull()
    for (const body of [
      { ...sdk, isError: true }, { ...sdk, resultType: 'input_required' }, { ...sdk, structuredContent: {} },
      { content: [block, block] }, { content: [block, { type: 'text', text: JSON.stringify({ diff: change }) }] },
      { content: [{ ...block, annotations: { audience: ['assistant'] } }] },
    ]) expect(connectorResult('github_pull_request_read', body, request)).toBeNull()
  })

  it('matches returned files, switches sides, and preserves the active file in wide view', () => {
    vi.stubGlobal('fetch', vi.fn())
    const view = show('fetch_pr_patch', {
      display_url: href, display_title: 'Launch', patches: [
        { filename: 'app/main.ts', patch: change },
        { filename: 'guide.md', patch: '@@ -0,0 +1 @@\n+# Updated' },
      ],
    })
    expect(view.getByRole('link', { name: 'Launch' }).getAttribute('href')).toBe(href)
    expect(view.container.querySelector('[data-kind="del"] .udiff-gutter--old')?.textContent).toBe('5')
    expect(view.container.querySelector('[data-kind="add"] .udiff-gutter--new')?.textContent).toBe('8')
    const toggle = view.getByRole('button', { name: '나란히 보기' })
    fireEvent.click(toggle)
    expect(view.getByText('변경 전')).toBeTruthy()
    expect(view.container.querySelector('.udiff-pair .udiff-row[data-kind="del"]')?.parentElement?.textContent)
      .toContain('+after')
    expect(view.container.querySelector('.udiff-blank')?.nextElementSibling?.textContent).toContain('+more')
    fireEvent.click(view.getByRole('button', { name: /guide.md/ }))
    fireEvent.click(view.getByRole('button', { name: /넓게 보기/ }))
    expect(within(view.getByRole('dialog')).getByText('+# Updated')).toBeTruthy()
    expect(fetch).not.toHaveBeenCalled()
  })

  it('keeps filenames, rename history and binary-only files separate from text patches', () => {
    const diff = [
      'diff --git a/app/main.ts b/app/main.ts', '--- a/app/main.ts', '+++ b/app/main.ts', change,
      'diff --git a/logo.png b/logo.png', 'Binary files a/logo.png and b/logo.png differ',
      'diff --git a/past.txt b/new.txt', 'similarity index 100%', 'rename from past.txt', 'rename to new.txt', '',
    ].join('\n')
    const view = show('get_pr_diff', { diff })
    fireEvent.click(view.getByRole('button', { name: /logo.png/ }))
    expect(view.getByText('바이너리')).toBeTruthy()
    expect(view.container.querySelector('.udiff-shell')).toBeNull()
    const search = view.getByRole('searchbox')
    fireEvent.change(search, { target: { value: 'PAST' } })
    expect(view.getByText('이름 변경')).toBeTruthy()
    expect(view.getByText('past.txt')).toBeTruthy()
    expect(view.getByRole('button', { name: 'new.txt' })).toBeTruthy()
    fireEvent.change(search, { target: { value: 'other' } })
    expect(view.getByRole('status').textContent).toContain('없습니다')
  })

  it('uses named commit files once and keeps the reported totals when no text was supplied', () => {
    const files = [{ filename: 'schedule.ml', patch: change }, { filename: 'a.md', additions: 0, deletions: 3 }]
    const view = show('fetch_commit', { commit: { files, diff: change }, diff: change })
    expect(view.getByText('변경 파일 2개')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: /a.md/ }))
    expect(view.getByText('변경 코드가 응답에 없습니다.')).toBeTruthy()
    expect(view.container.querySelector('.cc-path')?.textContent).toContain('+0−3')
    expect(decode('compare_commits', { files, too_large: true })).toMatchObject({ incomplete: true })
  })

  it('retains the active file and search on a fresh decode, but never hides another file list', () => {
    const review = (...names: string[]) => {
      const patches = names.map(filename => ({ filename, patch: '@@ -0,0 +1 @@\n+' + filename }))
      const result = decode('fetch_pr_patch', { patches })
      return html`<${ConnectorOutput} result=${result}><pre>원본 응답</pre><//>`
    }
    const view = render(review('alpha.ts', 'beta.ts'))
    fireEvent.click(view.getByRole('button', { name: /beta.ts/ }))
    view.rerender(review('alpha.ts', 'beta.ts'))
    expect(view.getByRole('button', { name: /beta.ts/, pressed: true })).toBeTruthy()
    fireEvent.change(view.getByRole('searchbox'), { target: { value: 'beta' } })
    view.rerender(review('alpha.ts', 'beta.ts'))
    expect((view.getByRole('searchbox') as HTMLInputElement).value).toBe('beta')
    view.rerender(review('gamma.ts'))
    expect(view.queryByRole('searchbox')).toBeNull()
    expect(view.container.querySelector('.udiff-code')?.closest('pre')?.textContent).toContain('+gamma.ts')
  })

  it.each(['commit', 'root'])('matches supplementary patches by exact path for %s files and retains unavailable rows', source => {
    const files = [
      { filename: 'a/main.ts', patch: change }, { filename: 'b/main.ts', status: 'modified' },
      { filename: 'c/main.ts', additions: 0, deletions: 4 },
    ]
    const missing = 'diff --git a/b/main.ts b/b/main.ts\n--- a/b/main.ts\n+++ b/b/main.ts\n@@ -1 +1 @@\n-old\n+new\n'
    const diff = missing + 'diff --git a/a/main.ts b/a/main.ts\n@@ -1 +1 @@\n-else\n+conflict\n'
    const row = { ...(source === 'commit' ? { commit: { files } } : { files }), diff, truncated: true }
    const view = show('fetch_commit', row)
    expect(view.getByText('일부 변경만 받았습니다.')).toBeTruthy()
    expect(view.getByText('+after')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: /b\/main.ts/ }))
    expect(view.getByText('+new')).toBeTruthy()
    expect(view.getByText('수정')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: /c\/main.ts/ }))
    expect(view.getByText('변경 코드가 응답에 없습니다.')).toBeTruthy()
    expect(view.container.querySelector('.cc-path')?.textContent).toContain('+0−4')
  })

  it('leaves an ambiguous or anonymous supplement unassigned', () => {
    const files = [{ filename: 'alpha', patch: change }, { filename: 'beta' }]
    const beta = 'diff --git a/beta b/beta\n' + change + '\n'
    for (const diff of [change, beta + beta, 'diff --git a/other b/other\n' + change]) {
      const result = decode('get_commit', { files, diff })
      expect(result?.kind === 'changes' && result.files[1]?.patch).toBeUndefined()
    }
  })

  it('keeps metadata files apart from anonymous hunks and accepts a nullable single patch path', () => {
    const files = [{ filename: 'alpha', additions: 8 }, { filename: 'beta', additions: 3 }]
    const view = show('fetch_commit', { commit: { files, truncated: true }, diff: change })
    expect(view.getByText('일부 변경만 받았습니다.')).toBeTruthy()
    expect(view.getByRole('button', { name: /alpha/ })).toBeTruthy()
    expect(view.getByRole('button', { name: /beta/ })).toBeTruthy()
    expect(view.container.querySelector('.udiff-shell')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: /파일 이름 미제공/ }))
    expect(view.getByText('+after')).toBeTruthy()
    expect(view.container.querySelector('.cc-path')).toBeNull()
    expect(decode('fetch_pr_file_patch', { patch: { filename: null, patch: change } }))
      .toMatchObject({ kind: 'changes', files: [{ patch: change }] })
  })

  it('retains the partial marker on a file even when its line totals match', () => {
    const file = { filename: 'alpha', patch: change, additions: 2, deletions: 1, truncated: true }
    expect(decode('fetch_pr_file_patch', { patch: file })).toMatchObject({ incomplete: true })
    expect(decode('fetch_commit', {
      files: [{ filename: 'alpha', too_large: true }], diff: 'diff --git a/alpha b/alpha\n' + change,
    })).toMatchObject({ incomplete: true, files: [{ added: 2, deleted: 1 }] })
  })

  it.each(['compare/main...feat/calendar/view', 'pull/78/files'])('links %s when display_url is empty', part => {
    const html_url = 'https://github.com/team/studio/' + part
    const result = decode('compare_commits', { files: [{ filename: 'one', patch: change }], display_url: '', html_url })
    expect(result).toMatchObject({ kind: 'changes', href: html_url })
  })

  it('keeps additional named files from a raw diff and does not hide an error in the file list', () => {
    const diff = 'diff --git a/extra b/extra\n' + change + '\n'
    for (const patch of [undefined, change]) {
      const files = [{ filename: 'listed', patch }]
      expect(decode('fetch_commit', { files, diff })).toMatchObject({
        files: [{ filename: 'listed' }, { filename: 'extra', patch: diff }],
      })
    }
    expect(decode('fetch_commit', { files: [{ filename: 'listed', error: 'failed' }], diff })).toBeNull()
  })

  it('keeps reported file totals and marks a shorter patch as partial', () => {
    const files = [{ filename: 'alpha', patch: change, additions: 9, deletions: 4 }]
    expect(decode('compare_commits', { files })).toMatchObject({
      incomplete: true, files: [{ added: 9, deleted: 4, patch: change }],
    })
    expect(decode('fetch_commit', { files: [{ filename: 'alpha', additions: 9 }], diff: 'diff --git a/alpha b/alpha\n' + change }))
      .toMatchObject({ incomplete: true, files: [{ added: 9, deleted: 1 }] })
    expect(decode('compare_commits', { files: [{ filename: 'alpha', patch: change, additions: 2, deletions: 1 }] }))
      .toMatchObject({ incomplete: false })
  })

  it('keeps both the initial file header and an executable mode-only git patch', () => {
    const diff = '--- a/one\n+++ b/one\n' + change + '\ndiff --git a/tool b/tool\nold mode 100644\nnew mode 100755\n'
    const view = show('get_pr_diff', { diff })
    expect(view.getByText('+after')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: /tool/ }))
    expect(view.getByText('old mode 100644')).toBeTruthy()
    expect(view.getByText('new mode 100755')).toBeTruthy()
  })

  it('leaves inconsistent ranges and stray changes in the original viewer', () => {
    for (const diff of ['@@ -1 +1 @@\n-old\n+new\n\n+extra', '@@ -1 +1 @@\n-old', '@@ not a hunk @@\n-old\n+new']) {
      expect(decode('get_pr_diff', { diff })).toBeNull()
      expect(decode('fetch_pr_file_patch', { patch: { filename: 'foo', patch: diff } })).toBeNull()
    }
  })

  it('does not render unchanged patch lines again while filtering the file list', () => {
    const line = vi.spyOn(tokens, 'codeLineContent')
    try {
      const view = show('fetch_pr_patch', { patches: [{ filename: 'alpha', patch: change }, { filename: 'beta', patch: change }] })
      expect(line).toHaveBeenCalled()
      line.mockClear()
      fireEvent.change(view.getByRole('searchbox'), { target: { value: 'al' } })
      expect(view.queryByRole('button', { name: /beta/ })).toBeNull()
      expect(line).not.toHaveBeenCalled()
    } finally { line.mockRestore() }
  })

  it('keeps each mail header and Git signature out of the copied file patch', async () => {
    const mail = (id: string) => [
      'From ' + id.repeat(40) + ' Mon Sep 17 00:00:00 2001',
      'From: Contributor <author@example.org>', 'Subject: [PATCH] ' + id, '', '---', '',
      'diff --git a/' + id + ' b/' + id, '--- a/' + id, '+++ b/' + id,
      '@@ -1 +1 @@', '-- ', '+after', '',
    ].join('\r\n')
    const first = mail('a')
    const second = mail('b')
    const diff = first + '\r\n' + second + '-- \r\n2.50.0\r\n\r\n'
    const sdk = { content: [{ type: 'text', text: diff }] }
    expect(connectorResult('github_get_pr_diff', sdk)).toMatchObject({
      files: [{ patch: first.slice(first.indexOf('diff --git')) }, { patch: second.slice(second.indexOf('diff --git')) }],
    })
    const writeText = vi.fn().mockResolvedValue(undefined)
    Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true })
    try {
      const view = show('get_pr_diff', { diff })
      await act(async () => { fireEvent.click(view.getByRole('button', { name: 'Diff 복사' })) })
      expect(writeText).toHaveBeenLastCalledWith(first.slice(first.indexOf('diff --git')))
      fireEvent.click(view.getByRole('button', { name: /^b\b/ }))
      await act(async () => { fireEvent.click(view.getByRole('button', { name: 'Diff 복사' })) })
      expect(writeText).toHaveBeenLastCalledWith(second.slice(second.indexOf('diff --git')))
    } finally { Reflect.deleteProperty(navigator, 'clipboard') }
  })

  it('shares the original patch with the copy action without normalizing newlines', async () => {
    const writeText = vi.fn(async () => undefined)
    Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true })
    try {
      const patch = change.replaceAll('\n', '\r\n') + '\r\n'
      const view = show('fetch_pr_file_patch', { patch: { filename: 'foo.ts', patch } })
      await act(async () => { fireEvent.click(view.getByRole('button', { name: 'Diff 복사' })) })
      expect(writeText).toHaveBeenCalledWith(patch)
    } finally { Reflect.deleteProperty(navigator, 'clipboard') }
  })

  it('does not invent a path for an anonymous hunk or display a conflicting patch or redacted data', () => {
    const view = show('get_pr_diff', { diff: change, display_url: 'https://example.com/pull/4' })
    expect(view.queryByRole('link')).toBeNull()
    expect(view.container.querySelector('.cc-path')).toBeNull()
    expect(decode('fetch_pr_patch', { patches: [{ filename: 'foo.ts', patch: '--- a/bar\n+++ b/bar\n' + change }] })).toBeNull()
    expect(decode('get_pr_diff', { diff: '@@ -2,2 +2,3 @@\n+missing' })).toBeNull()
    expect(decode('get_pr_diff', { diff: change, error: 'bad' })).toBeNull()
    expect(decode('get_pr_diff', { diff: change + '\n+ghp_' + 'a'.repeat(36) })).toBeNull()
    expect(decode('fetch_pr_file_patch', { patch: { filename: 'x', patch: null } })).toMatchObject({
      files: [{ filename: 'x' }],
    })
  })
})
