// @vitest-environment happy-dom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { UnifiedDiffView, parseUnifiedDiffRows } from './unified-diff'

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
})

describe('UnifiedDiffView', () => {
  it('parses dual old/new line numbers from hunk headers', () => {
    const diff = [
      '--- a/foo.ml',
      '+++ b/foo.ml',
      '@@ -10,3 +10,4 @@',
      ' let a = 1',
      '-let b = 2',
      '+let b = 3',
      '+let c = 4',
    ].join('\n')
    const rows = parseUnifiedDiffRows(diff)
    expect(rows[2]?.kind).toBe('hunk')
    expect(rows[3]).toMatchObject({ kind: 'ctx', oldLine: 10, newLine: 10 })
    expect(rows[4]).toMatchObject({ kind: 'del', oldLine: 11, newLine: null })
    expect(rows[5]).toMatchObject({ kind: 'add', oldLine: null, newLine: 11 })
    expect(rows[6]).toMatchObject({ kind: 'add', oldLine: null, newLine: 12 })
  })

  it('renders semantic classes without inline styles, toggles wrap, copies diff, and highlights syntax', async () => {
    const writeText = vi.fn(async () => undefined)
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })
    const diff = '@@ -1,1 +1,1 @@\n-let x = 1\n+let x = 2'

    const view = render(html`
      <${UnifiedDiffView} diffText=${diff} language="ocaml" testId="sample-diff" />
    `)

    const pre = view.getByTestId('sample-diff')
    expect(pre.getAttribute('style')).toBeNull()
    expect(view.container.querySelector('.udiff-stat-add')?.textContent).toBe('+1')
    expect(view.container.querySelector('.udiff-stat-del')?.textContent).toBe('−1')

    await waitFor(() => {
      expect(view.container.querySelector('.tok-kw')?.textContent).toBe('let')
    })

    const wrapBtn = view.getByTestId('udiff-wrap-btn')
    expect(wrapBtn.getAttribute('aria-pressed')).toBe('false')
    fireEvent.click(wrapBtn)
    expect(wrapBtn.getAttribute('aria-pressed')).toBe('true')
    expect(view.container.querySelector('.udiff-shell.is-wrapped')).not.toBeNull()

    fireEvent.click(view.getByTestId('udiff-copy-btn'))
    await waitFor(() => {
      expect(writeText).toHaveBeenCalledWith(diff)
    })
  })

  it('settles without re-render loop when maxLines truncates a syntax-highlighted diff', async () => {
    const highlighter = await import('./code-highlighter')
    const tokenizeSpy = vi.spyOn(highlighter, 'tokenizeCodeLines')
    const diff = [
      '@@ -1,4 +1,4 @@',
      ' let a = 1',
      '-let b = 2',
      '+let b = 3',
      '+let c = 4',
    ].join('\n')

    const view = render(html`
      <${UnifiedDiffView} diffText=${diff} maxLines=${2} language="ocaml" testId="trunc-diff" />
    `)

    await waitFor(() => {
      expect(view.container.querySelector('.tok-kw')?.textContent).toBe('let')
    })
    expect(view.container.querySelectorAll('.udiff-row')).toHaveLength(2)
    expect(view.container.querySelector('.udiff-truncated')?.textContent).toContain('3줄 생략')

    await new Promise((resolve) => setTimeout(resolve, 40))
    expect(tokenizeSpy).toHaveBeenCalledTimes(1)
    tokenizeSpy.mockRestore()
  })
})
