// @vitest-environment jsdom
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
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

  it('shares the original patch with the copy action without normalizing newlines', async () => {
    const writeText = vi.fn(async () => undefined)
    Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true })
    try {
      const patch = change.replaceAll('\n', '\r\n') + '\r\n'
      const view = show('fetch_pr_file_patch', { patch: { filename: 'foo.ts', patch } })
      fireEvent.click(view.getByRole('button', { name: 'Diff 복사' }))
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
