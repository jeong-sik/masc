import { act, fireEvent, render } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import { h } from '../../lib/html'
import { PatchPicker, type PatchPickerProps } from './patchbay-patch-bar'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

it('leaves the options of an open patch list alone until the list is opened again', async () => {
  const patch = makeFixtureSnapshot().patches[0]!
  const props = (line: string): PatchPickerProps => ({
    pickerRef: null,
    patches: [{ ...patch, id: 'open', name: 'open' }, { ...patch, id: 'radio', name: 'radio' }],
    draft: { ...patch, id: 'open', name: 'open' },
    isNew: false,
    unlisted: false,
    selectedId: 'open',
    preset: null,
    statusById: new Map([['open', line], ['radio', line]]),
    saving: false,
    onSelect: vi.fn(),
  })
  const view = render(h(PatchPicker, props('13초 전')))
  const list = view.getByRole('combobox') as HTMLSelectElement
  const radio = () => [...list.options].find((option) => option.value === 'radio')!.text
  // Chrome watches an open list the same way and opens it again on any record.
  const changes = new MutationObserver(() => {})
  const waysToOpen: readonly [string, () => void][] = [
    ['23초 전', () => fireEvent.pointerDown(list)],
    ['41초 전', () => fireEvent.keyDown(list, { key: ' ' })],
  ]
  for (const [line, open] of waysToOpen) {
    view.rerender(h(PatchPicker, props(line)))
    await act(async () => { open() })
    expect(radio()).toContain(line)
    changes.observe(list, { attributes: true, characterData: true, childList: true, subtree: true })
    view.rerender(h(PatchPicker, props('방금 전')))
    expect(changes.takeRecords()).toEqual([])
    changes.disconnect()
  }
})
