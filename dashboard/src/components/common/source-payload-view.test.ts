// @vitest-environment happy-dom

import { cleanup, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, describe, expect, it } from 'vitest'
import { decodeSourcePayload } from './source-payload'
import { SourcePayloadView } from './source-payload-view'

afterEach(cleanup)

function renderPayload(value: unknown) {
  const payload = decodeSourcePayload(JSON.stringify(value))
  if (payload === null) throw new Error('fixture is not a source payload')
  return render(html`<${SourcePayloadView} payload=${payload} />`)
}

function rows(container: Element) {
  return Array.from(container.querySelectorAll<HTMLElement>('[data-testid="source-edit-diff"] .udiff-row'))
}

describe('SourcePayloadView', () => {
  it('shows an edit as removed rows then added rows, even when a line starts with the diff markers', async () => {
    const { container } = renderPayload({
      file_path: 'q.sql',
      old_string: '-- old note\nselect 1',
      new_string: '++ kept\n--- rule\nselect 2',
    })
    expect(rows(container).map((row) => [row.dataset['kind'], row.querySelector('.udiff-code')?.textContent]))
      .toEqual([
        ['del', '-- old note'],
        ['del', 'select 1'],
        ['add', '++ kept'],
        ['add', '--- rule'],
        ['add', 'select 2'],
      ])
    await waitFor(() => {
      const [comment, select] = rows(container)
      expect(comment?.querySelector('.tok-cmt')?.textContent).toBe('-- old note')
      expect(select?.querySelector('.tok-kw')?.textContent).toBe('select')
    })
  })

  it('lexes each side of an edit whole, so a comment spanning lines keeps its colour', async () => {
    const { container } = renderPayload({
      file_path: 'a.ml',
      old_string: '(* one\n   two *)',
      new_string: 'let x = 1',
    })
    await waitFor(() => {
      expect(rows(container)[1]?.querySelector('.tok-cmt')?.textContent).toBe('   two *)')
    })
  })

  it('shows a newline the edit adds or removes as an empty row', () => {
    const { container } = renderPayload({ file_path: 'a.ml', old_string: 'x\n', new_string: 'x' })
    expect(rows(container).map((row) => [row.dataset['kind'], row.querySelector('.udiff-code')?.textContent]))
      .toEqual([['del', 'x'], ['del', ''], ['add', 'x']])
  })

  it('never draws the previous text with its tokens after the payload changes', async () => {
    const first = decodeSourcePayload(JSON.stringify({ path: 'a.ml', content: 'let a = 1' }))!
    const second = decodeSourcePayload(JSON.stringify({ path: 'b.sql', content: 'select 2' }))!
    const view = render(html`<${SourcePayloadView} payload=${first} />`)
    await waitFor(() => {
      expect(view.container.querySelector('.tok-kw')?.textContent).toBe('let')
    })
    view.rerender(html`<${SourcePayloadView} payload=${second} />`)
    expect(view.container.querySelector('.rich-code-line')?.textContent).toBe('select 2')
    await waitFor(() => {
      expect(view.container.querySelector('.tok-kw')?.textContent).toBe('select')
    })
  })

  it('numbers a Read result from its offset and lists its other fields', async () => {
    const { container } = renderPayload({ ok: true, path: 'lib/a.ml', offset: 40, content: 'let x = 1\nlet y = 2\n' })
    const gutters = Array.from(container.querySelectorAll('.rich-code-gutter')).map((cell) => cell.textContent)
    expect(gutters).toEqual(['40', '41'])
    expect(Array.from(container.querySelectorAll('.source-payload-field')).map((field) => field.textContent))
      .toEqual(['ok: true', 'path: lib/a.ml', 'offset: 40'])
    await waitFor(() => {
      expect(container.querySelector('.tok-kw')?.textContent).toBe('let')
    })
  })

  it('leaves the gutter blank when the text does not say where it starts', () => {
    const { container } = renderPayload({ file_path: 'notes.txt', content: 'a\nb' })
    expect(Array.from(container.querySelectorAll('.rich-code-gutter')).map((cell) => cell.textContent)).toEqual(['', ''])
    expect(container.querySelector('[class^="tok-"]')).toBeNull()
  })
})
