// @vitest-environment happy-dom

import { cleanup, render, waitFor } from '@testing-library/preact'
import { html } from 'htm/preact'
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
      old_string: '-- old note\nselect 1\n',
      new_string: '++ kept\n--- rule\nselect 2\n',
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
