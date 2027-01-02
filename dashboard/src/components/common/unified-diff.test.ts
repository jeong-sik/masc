// @vitest-environment happy-dom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { extractDiffIdeMemos, indexDiffIdeMemos } from '../../lib/ide-memo'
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

  it('keeps file markers, changed prefixes, and missing-newline notes out of neighboring line numbers', () => {
    const rows = parseUnifiedDiffRows([
      '@@ -3,2 +4,2 @@ Title', '---counter', '\\ No newline at end of file', '+++counter', ' end',
      'diff --git a/b b/b', '--- a/b', '+++ b/b', '@@ -0,0 +1 @@', '+created', '',
    ].join('\r\n'))
    expect(rows.map(({ oldLine, newLine }) => [oldLine, newLine])).toEqual([
      [null, null], [3, null], [null, null], [null, 4], [4, 5],
      [null, null], [null, null], [null, null], [null, null], [null, 1],
    ])
    expect(rows[1]?.kind).toBe('del')
    expect(rows[3]?.kind).toBe('add')
  })

  it('counts an empty context line before code that resembles file markers', () => {
    const rows = parseUnifiedDiffRows([
      '@@ -7,2 +11,2 @@', '', '---old', '+++new', '--- a/next', '+++ b/next', '',
    ].join('\n'))
    expect(rows.slice(1).map(({ kind, oldLine, newLine }) => [kind, oldLine, newLine])).toEqual([
      ['ctx', 7, 11], ['del', 8, null], ['add', null, 12], ['ctx', null, null], ['ctx', null, null],
    ])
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

  it('opens both sides in the available width and preserves an explicit wrap choice', () => {
    const diff = '@@ -1 +1 @@\n-before\n+after'
    const view = render(html`<${UnifiedDiffView} diffText=${diff} allowSplit />`)
    const split = view.getByRole('button', { name: '나란히 보기' })
    const wrap = view.getByRole('button', { name: '줄바꿈' })
    fireEvent.click(split)
    expect(wrap.getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(wrap)
    fireEvent.click(split)
    fireEvent.click(split)
    expect(wrap.getAttribute('aria-pressed')).toBe('false')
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

  it('supports single-line steer, Shift+click range batch steer across unified/split views, and read-only notices', () => {
    const diff = [
      '@@ -10,3 +10,3 @@',
      ' let a = 1',
      '-let b = 2',
      '+let b = 3',
      ' let c = 4',
    ].join('\n')
    const onLineSteer = vi.fn()
    const onBatchLinesSteer = vi.fn()

    const view = render(html`
      <${UnifiedDiffView}
        diffText=${diff}
        allowSplit
        onLineSteer=${onLineSteer}
        onBatchLinesSteer=${onBatchLinesSteer}
      />
    `)

    // Single-line quick steer on added row gives immediate inline ✓ feedback
    const quickBtns = view.getAllByTestId('diff-line-steer-btn')
    expect(quickBtns).toHaveLength(4)
    fireEvent.click(quickBtns[2]!)
    expect(quickBtns[2]!.getAttribute('data-added')).toBe('true')
    expect(quickBtns[2]!.textContent).toBe('✓')
    expect(onLineSteer).toHaveBeenCalledWith({
      rowIndex: 3,
      diffKind: 'add',
      oldLine: null,
      newLine: 11,
      text: '+let b = 3',
    })

    // Shift+click selects contiguous range of diff rows 1..3 (indices 1, 2, 3)
    const selectBtns = view.getAllByTestId('diff-line-select-btn')
    fireEvent.click(selectBtns[0]!)
    fireEvent.click(selectBtns[2]!, { shiftKey: true })
    expect(view.getByTestId('diff-line-batch-bar').textContent).toContain('선택 3줄')
    fireEvent.click(view.getByTestId('diff-line-batch-steer-btn'))
    expect(onBatchLinesSteer).toHaveBeenCalledWith([
      { rowIndex: 1, diffKind: 'ctx', oldLine: 10, newLine: 10, text: ' let a = 1' },
      { rowIndex: 2, diffKind: 'del', oldLine: 11, newLine: null, text: '-let b = 2' },
      { rowIndex: 3, diffKind: 'add', oldLine: null, newLine: 11, text: '+let b = 3' },
    ])
    expect(view.queryByTestId('diff-line-batch-bar')).toBeNull()

    // Split view places ctx controls on the oldLine side only (no duplicates)
    fireEvent.click(view.getByRole('button', { name: '나란히 보기' }))
    expect(view.getAllByTestId('diff-line-steer-btn')).toHaveLength(4)
    view.unmount()

    // Read-only notice renders cleanly without dead buttons
    const roView = render(html`
      <${UnifiedDiffView}
        diffText=${diff}
        steerReadOnlyNotice="채팅 입력 권한이 없어 읽기 전용입니다."
      />
    `)
    expect(roView.getByTestId('ide-steer-readonly-notice').textContent).toContain('읽기 전용')
    expect(roView.queryByTestId('diff-line-steer-btn')).toBeNull()
    expect(roView.queryByTestId('diff-line-select-btn')).toBeNull()
  })

  it('clears row selection, recent-added checkmarks, and memo-jump state immediately when switching between identical diffs via scopeKey', () => {
    const identicalDiff = [
      '@@ -1,3 +1,3 @@',
      ' // masc(alpha) question: check scope',
      '-let x = 1',
      '+let x = 2',
    ].join('\n')
    const memos = indexDiffIdeMemos(extractDiffIdeMemos(identicalDiff))
    const onLineSteer = vi.fn()
    const onBatchLinesSteer = vi.fn()

    const view = render(html`
      <${UnifiedDiffView}
        diffText=${identicalDiff}
        scopeKey=${'lib/a.ml\0uncommitted'}
        ideMemos=${memos}
        onLineSteer=${onLineSteer}
        onBatchLinesSteer=${onBatchLinesSteer}
      />
    `)

    const selectBtns = view.getAllByTestId('diff-line-select-btn')
    fireEvent.click(selectBtns[0]!)
    fireEvent.click(selectBtns[2]!, { shiftKey: true })
    expect(view.getByTestId('diff-line-batch-bar').textContent).toContain('선택 3줄')
    expect(view.container.querySelectorAll('.udiff-row.is-line-selected')).toHaveLength(3)

    const steerBtns = view.getAllByTestId('diff-line-steer-btn')
    fireEvent.click(steerBtns[2]!)
    expect(steerBtns[2]!.getAttribute('data-added')).toBe('true')
    expect(steerBtns[2]!.textContent).toBe('✓')

    fireEvent.click(view.container.querySelector('.ide-memo-chip')!)
    expect(view.container.querySelector('.udiff-row.is-memo-jumped')).not.toBeNull()

    // Switch to another file/comparison with byte-identical diffText -> clears immediately
    view.rerender(html`
      <${UnifiedDiffView}
        diffText=${identicalDiff}
        scopeKey=${'lib/b.ml\0uncommitted'}
        ideMemos=${memos}
        onLineSteer=${onLineSteer}
        onBatchLinesSteer=${onBatchLinesSteer}
      />
    `)

    expect(view.queryByTestId('diff-line-batch-bar')).toBeNull()
    expect(view.container.querySelectorAll('.udiff-row.is-line-selected')).toHaveLength(0)
    for (const btn of view.getAllByTestId('diff-line-steer-btn')) {
      expect(btn.getAttribute('data-added')).toBeNull()
      expect(btn.textContent).toBe('+')
    }
    expect(view.container.querySelector('.udiff-row.is-memo-jumped')).toBeNull()

    // Switching back to lib/a.ml must not resurrect previous state
    view.rerender(html`
      <${UnifiedDiffView}
        diffText=${identicalDiff}
        scopeKey=${'lib/a.ml\0uncommitted'}
        ideMemos=${memos}
        onLineSteer=${onLineSteer}
        onBatchLinesSteer=${onBatchLinesSteer}
      />
    `)
    expect(view.queryByTestId('diff-line-batch-bar')).toBeNull()
    expect(view.getAllByTestId('diff-line-steer-btn')[2]!.getAttribute('data-added')).toBeNull()
    expect(view.container.querySelector('.udiff-row.is-memo-jumped')).toBeNull()
  })
})
