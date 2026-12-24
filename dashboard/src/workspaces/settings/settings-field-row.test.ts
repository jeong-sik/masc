import { cleanup, createEvent, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import type { ConfigFieldSpec as ConfigField } from '../../api/config-schema'
import { html } from '../../lib/html'
import { SettingsFieldRow } from './settings-field-row'

afterEach(cleanup)

const LONG_VALUE = 'ghcr.io/example/search-engine:2026.12.1@sha256:0123456789abcdef'

function longText(value: string) {
  const onChange = vi.fn()
  const field: ConfigField = {
    table: 'web_search', key: 'searxng_image', full_key: 'web_search.searxng_image', kind: { type: 'string' },
    env: null, description: null, default_value: null, current_value: value, provenance: 'project', value_state: 'written_unshipped',
    reload_scope: 'restart_required', secret: false, writable: true, label: 'Image',
  } as unknown as ConfigField
  const view = render(html`
    <${SettingsFieldRow} id="row" field=${field} draft=${undefined} showKey=${false} reloadOnHeading=${false} copied=${false}
      saving=${false} fieldOf=${() => undefined} onCopyKey=${vi.fn()} onChange=${onChange} onTypedNumber=${vi.fn()} onRevert=${vi.fn()} />
  `)
  return { box: view.container.querySelector('textarea')!, onChange }
}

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
