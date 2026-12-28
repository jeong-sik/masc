// @vitest-environment jsdom
import { afterEach, expect, it, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { gpInspector } from '../../../../tools/alphatex/studio-web/gp-inspector.mjs'
import { noteAt, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { moveToString, transposeWritten } from '../../../../tools/alphatex/studio-web/gp-transpose.mjs'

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

it('places the selected passage in the requested fret range while preserving pitch', () => {
  const { editor, field, button, change, apply } = mount(':4 0.1 r r r | :4 0.1 r r r')
  change('firstFret', 4)
  change('lastFret', 7)
  change('openStrings', 'no')
  button('fingerPreview').click()
  expect(editor.dirty).toBe(false)
  expect(field('lastFret').form.querySelector('output').hidden).toBe(false)
  button('finger').click()
  expect(apply).toHaveBeenCalledOnce()
  expect(note(editor, 0)).toMatchObject({ string: 5, fret: 5, realValue: 64 })
  expect(note(editor, 1)).toMatchObject({ string: 6, fret: 0, realValue: 64 })
  editor.undo()
  expect(note(editor, 0).fret).toBe(0)
  change('lastFret', 4)
  button('finger').click()
  expect(field('lastFret').form.querySelector('output.is-error').hidden).toBe(false)
  expect(editor.canRedo).toBe(true)
  change('capo', 1)
  expect(button('finger').disabled).toBe(true)
})

it('moves a tied pair to a new string as one edit and refuses to displace a chord member', () => {
  const a = open(':4 0.1 0.1 r r')
  a.edit(tieForward(pos))
  a.edit(moveToString(pos, 2))
  const copy = open(a.current.bytes)
  const start = noteAt(copy.current.score, pos)
  expect(start).toMatchObject({ string: 5, fret: 5, realValue: 64 })
  expect(start.tieDestination).toBe(noteAt(copy.current.score, { ...pos, beat: 1 }))
  a.undo()
  expect(note(a, 0).fret).toBe(0)
  const b = open(':4 (0.1 0.2) r r r')
  const before = b.current
  expect(() => b.edit(moveToString(pos, 2))).toThrow(/다른 줄/)
  expect(b.current).toBe(before)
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

it('offers valid interval qualities, previews both tracks and saves an entire score once', () => {
  const { field, button, change, editor, apply } = mount(String.raw`\track "Guitar" \instrument 25 :1 3.1 | :1 2.1
    \track "Keys" \staff {score} \tuning piano \instrument 0 :1 c4 | :1 d4`)
  const read = () => open(editor.current.bytes).current.score.tracks.flatMap(t =>
    t.staves[0].bars.map(b => b.voices[0].beats[0].notes[0].realValue))
  const initial = read()
  change('transposeMode', 'interval')
  change('transposeNumber', 4)
  expect(field('transposeQuality').value).toBe('perfect')
  change('transposeNumber', 3)
  change('transposeQuality', 'minor')
  change('transposeDirection', -1)
  change('transposeRange', 'all')
  change('transposeScope', 'score')
  button('transposePreview').click()
  const result = field('transposeMode').form.querySelector('output')
  expect(result.hidden).toBe(false)
  expect(read()).toEqual(initial)
  expect(apply).not.toHaveBeenCalled()
  change('transposeScope', 'track')
  expect(result.hidden).toBe(true)
  change('transposeScope', 'score')
  button('transpose').click()
  expect(apply).toHaveBeenCalledTimes(1)
  expect(read()).toEqual(initial.map(n => n - 3))
  editor.undo()
  expect(read()).toEqual(initial)
  expect(editor.canUndo).toBe(false)
})

it('clears shared or chromatic-only options when they cease to apply', () => {
  const { field, button, change, editor, apply } = mount(':1 0.1')
  const global = [field('transposeKeys'), field('transposeHarmony')]
  expect(global.every(input => input.disabled)).toBe(true)
  change('transposeScope', 'score')
  for (const input of global) input.click()
  field('transposeChords').click()
  expect(global.every(input => input.checked)).toBe(true)
  change('transposeScope', 'track')
  expect(global.every(input => input.disabled && !input.checked)).toBe(true)
  expect(field('transposeChords').checked).toBe(true)
  change('transposeMode', 'interval')
  change('transposeNumber', 1)
  button('transpose').click()
  expect(apply).not.toHaveBeenCalled()
  change('transposeMode', 'degrees')
  expect(field('transposeNumber').value).toBe('2')
  expect(field('transposeChords').checked).toBe(false)
  expect(field('transposeChords').disabled).toBe(true)
  change('transposeMode', 'semitones')
  expect(field('transposeChords').checked).toBe(false)
  change('semitones', 2)
  button('transpose').click()
  expect(note(editor, 0).realValue).toBe(66)
})
