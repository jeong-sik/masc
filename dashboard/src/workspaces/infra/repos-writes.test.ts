// @vitest-environment happy-dom

import { cleanup, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, describe, expect, it } from 'vitest'
import { DiffLines } from './repos-writes'

afterEach(cleanup)

const patch = ['--- a/lib/a.ml', '+++ b/lib/a.ml', '@@ -1 +1 @@', '-let x = 1', '+let x = "two"'].join('\n')

function lines(container: Element) {
  return Array.from(container.querySelectorAll<HTMLElement>('.rp-diff > span'))
}

describe('DiffLines', () => {
  it('lexes each line in the language of the file the patch changes, one row per line', async () => {
    const { container } = render(html`<${DiffLines} patch=${patch} path="lib/a.ml" maxLines=${10} fromFirstHunk />`)
    await waitFor(() => {
      expect(container.querySelector('.rp-diff .tok-str')?.textContent).toBe('"two"')
    })
    expect(lines(container).map((line) => [line.dataset['line'], line.textContent]))
      .toEqual([['hunk', '@@ -1 +1 @@'], ['del', '-let x = 1'], ['add', '+let x = "two"']])
    expect(lines(container)[1]?.querySelector('.tok-kw')?.textContent).toBe('let')
  })

  it('draws plain lines for a file no language owns and exposes keyboard-focusable diff pre', () => {
    const { container } = render(html`<${DiffLines} patch=${patch} path="Makefile" maxLines=${10} />`)
    expect(lines(container)).toHaveLength(5)
    expect(container.querySelector('.rp-diff [class^="tok-"]')).toBeNull()
    const pre = container.querySelector<HTMLPreElement>('pre.rp-diff')!
    expect(pre.tabIndex).toBe(0)
    expect(pre.getAttribute('aria-label')).toBe('Makefile 변경 내용')
  })
})
