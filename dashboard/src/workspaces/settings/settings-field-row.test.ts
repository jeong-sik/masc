import { cleanup, createEvent, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import type { ConfigFieldSpec as ConfigField } from '../../api/config-schema'
import { html } from '../../lib/html'
import type { FieldDraft } from './settings-drafts'
import { SettingsFieldRow } from './settings-field-row'

afterEach(cleanup)

const LONG_VALUE = 'ghcr.io/example/search-engine:2026.12.1@sha256:0123456789abcdef'

function row(over: Partial<ConfigField>, draft?: FieldDraft) {
  const onChange = vi.fn()
  const field: ConfigField = {
    table: 'web_search', key: 'searxng_image', full_key: 'web_search.searxng_image', kind: { type: 'string' },
    env: null, description: '', default_value: null, shipped_value: null,
    current_value: null, provenance: 'project', value_state: 'written_unshipped', reload_scope: 'restart_required', secret: false,
    writable: true, label: 'Image', entity: null, ...over,
  }
  const view = render(html`
    <${SettingsFieldRow} id="row" field=${field} draft=${draft} showKey=${false} reloadOnHeading=${false} copied=${false}
      saving=${false} fieldOf=${() => undefined} onCopyKey=${vi.fn()} onChange=${onChange} onTypedNumber=${vi.fn()} onRevert=${vi.fn()} />
  `)
  return { container: view.container, onChange }
}

function longText(value: string) {
  const { container, onChange } = row({ current_value: value })
  return { box: container.querySelector('textarea')!, onChange }
}

it('reads why a setting does nothing with its control, until a person changes the setting', () => {
  const problem = 'this host has no resolver a guest can use'
  const { container } = row({ problem })
  const control = container.querySelector('input')!
  const described = (control.getAttribute('aria-describedby') ?? '').split(' ').map((id) => container.querySelector(`[id="${id}"]`)?.textContent)
  expect(described).toEqual([expect.stringContaining(problem)])
  expect(control.value).toBe('')
  const changed = row({ problem }, { op: 'set', table: 'web_search', key: 'searxng_image', full_key: 'web_search.searxng_image', value: '1.1.1.1' })
  expect(changed.container.textContent).not.toContain(problem)
})

describe('a string that was stored long', () => {
  const enter = (box: HTMLTextAreaElement, isComposing = false) => {
    const press = createEvent.keyDown(box, { key: 'Enter', isComposing })
    fireEvent(box, press)
    return press.defaultPrevented
  }

  it('stays one line: Enter adds nothing and a pasted break is a space', () => {
    const { box, onChange } = longText(LONG_VALUE)
    expect(box.value).toBe(LONG_VALUE)
    expect(enter(box)).toBe(true)
    // Enter that ends a Korean syllable belongs to the input method.
    expect(enter(box, true)).toBe(false)
    fireEvent.input(box, { target: { value: `${LONG_VALUE}\n` } })
    fireEvent.input(box, { target: { value: 'one\ntwo\n' } })
    expect(onChange.mock.calls.map(([, value]) => value)).toEqual([LONG_VALUE, 'one two'])
  })

  it('keeps the lines of a value the file holds in lines', () => {
    const written = 'The first line of a long message.\nThe second line.'
    const { box, onChange } = longText(written)
    expect(enter(box)).toBe(false)
    fireEvent.input(box, { target: { value: `${written}\nMore.` } })
    expect(onChange.mock.calls[0]?.[1]).toBe(`${written}\nMore.`)
  })
})
