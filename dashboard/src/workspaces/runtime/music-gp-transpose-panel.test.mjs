// @vitest-environment jsdom
import { afterEach, expect, it, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { gpInspector } from '../../../../tools/alphatex/studio-web/gp-inspector.mjs'
import { noteAt } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { transposeWritten } from '../../../../tools/alphatex/studio-web/gp-transpose.mjs'

const pos = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const note = (editor, bar) => noteAt(open(editor.current.bytes).current.score, { ...pos, bar })
function mount(source, anchor = 0) {
  const editor = open(source)
  const host = document.createElement('section')
  document.body.append(host)
  const apply = vi.fn(change => editor.edit(change))
  gpInspector(host, 'transpose', editor.current, { ...pos, anchor }, apply)
  const field = key => host.querySelector('[data-gp-field="' + key + '"]')
  const button = key => host.querySelector('[data-gp-action="' + key + '"]')
  function change(key, value) {
    const input = field(key)
    input.value = String(value)
    input.dispatchEvent(new Event(input.tagName === 'SELECT' ? 'change' : 'input', { bubbles: true }))
  }
  return { editor, field, button, change, apply }
}
afterEach(() => document.body.replaceChildren())

it('previews without spending an edit and applies the selected measures only', () => {
  const { editor, field, change, button, apply } = mount(':4 3.1 r r r | :4 3.1 r r r | :4 3.1 r r r', 1)
  change('semitones', -2)
  const before = editor.current
  button('transposePreview').click()
  expect(editor.current).toBe(before)
  expect(editor.canUndo).toBe(false)
  expect(apply).not.toHaveBeenCalled()
  expect(field('semitones').form.querySelector('output').hidden).toBe(false)
  button('transpose').click()
  expect(apply).toHaveBeenCalledTimes(1)
  expect([0, 1, 2].map(bar => note(editor, bar).fret)).toEqual([1, 1, 3])
  editor.undo()
  expect(note(editor, 0).fret).toBe(3)
})

it('loads a matching preset, resets pending input and accepts notes or MIDI numbers for individual strings', () => {
  const { editor, field, change, button, apply } = mount(':4 0.6 r r r | :4 2.1 r r r')
  change('tuningPreset', 'Drop D')
  expect(field('tuning-6').value).toBe('D2')
  expect(button('transpose').disabled).toBe(true)
  button('retunePreview').click()
  expect(editor.dirty).toBe(false)
  button('resetTuning').click()
  expect(field('tuning-6').value).toBe('E2')
  expect(button('transpose').disabled).toBe(false)
  change('tuning-6', 38)
  change('tuning-1', 'F#4')
  change('capo', 1)
  change('keep', 'frets')
  button('retune').click()
  expect(apply).toHaveBeenCalledTimes(1)
  expect(note(editor, 0)).toMatchObject({ fret: 0, realValue: 39 })
  expect(note(editor, 1)).toMatchObject({ fret: 2, realValue: 69 })
})

it('keeps an invalid draft editable and uses the selected tuning to preserve sounding pitches by default', () => {
  const { editor, field, change, button, apply } = mount(':4 0.6 r r r')
  change('tuning-6', 'D')
  button('retune').click()
  expect(apply).not.toHaveBeenCalled()
  change('tuning-6', 'D2')
  change('capo', 3)
  button('retune').click()
  expect(field('capo').form.querySelector('output.is-error').hidden).toBe(false)
  expect(field('tuning-6').value).toBe('D2')
  expect(apply).not.toHaveBeenCalled()
  change('capo', 1)
  button('retune').click()
  expect(apply).toHaveBeenCalledTimes(1)
  expect(note(editor, 0)).toMatchObject({ realValue: 40, fret: 1 })
})

it('discards a preview when the underlying revision has changed', () => {
  const { editor, button, apply } = mount(':4 3.1 r r r')
  let pending
  apply.mockImplementation(change => { pending = change })
  button('transpose').click()
  editor.edit(transposeWritten(pos, -1))
  const before = editor.current
  expect(() => editor.edit(pending)).toThrow(/악보가 바뀌었습니다/)
  expect(editor.current).toBe(before)
  expect(note(editor, 0).fret).toBe(2)
})

it('allows transposition on a pitched staff and offers neither command on a drum kit', () => {
  const keys = mount(String.raw`\staff {score} \tuning piano \instrument 0 :1 c4`)
  const original = note(keys.editor, 0).realValue
  expect(keys.button('retune')).toBeNull()
  keys.button('transpose').click()
  expect(note(keys.editor, 0).realValue).toBe(original + 1)
  const kit = mount(String.raw`\instrument percussion :1 38`)
  expect(kit.button('transpose')).toBeNull()
  expect(kit.button('retune')).toBeNull()
  expect(kit.editor.canUndo).toBe(false)
})
