// @vitest-environment jsdom
import { expect, it, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { gpInspector } from '../../../../tools/alphatex/studio-web/gp-inspector.mjs'
import { editPitch, noteAt } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { attr, field, gpPlace, one, property, setProperty, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const deps = { engine, zip }
const at = (beat, note = 0) => ({ track: 0, staff: 0, voice: 0, bar: 0, anchor: 0, beat, note })
const open = source => openGpArchive(source, deps)
const saved = editor => open(editor.current.bytes)
const notes = editor => midiSourcePattern(importMidiSource(editor.performance().bytes)).notes
const kit = editor => editor.current.score.tracks[0].percussionArticulations
const head = (editor, pos) => gpPlace(editor.current.tree, editor.current.score, pos).head
const index = (editor, pos) => noteAt(editor.current.score, pos).percussionArticulation
const hit = (editor, pos) => kit(editor)[index(editor, pos)]
const reference = (editor, pos) => Number(textOf(head(editor, pos), 'InstrumentArticulation'))

// Use a small declared kit. References to additional built-in hits are
// resolved as each beat is visited and are absent from InstrumentSet.
function withReferences(source, overrides) {
  const score = open('\\instrument percussion :4 ' + source)
  score.edit((tree, score) => {
    for (const [beat, raw, midi] of overrides) {
      const target = gpPlace(tree, score, at(beat), 'note').head
      field(target, 'InstrumentArticulation', raw)
      setProperty(target, 'Midi', 'Number', midi)
      setProperty(target, 'Fret', 'Fret', midi)
    }
  })
  return saved(score)
}

it('chooses a rim shot in the inspector even if first use reorders the kit on reopening', () => {
  const editor = withReferences('36 38 42 36', [[2, 92, 46], [3, 91, 38]])
  const original = editor.current.bytes, bytes = original.slice()
  const rim = index(editor, at(3)), snare = index(editor, at(1))
  const host = document.createElement('section'), apply = vi.fn()
  gpInspector(host, 'notes', editor.current, at(0), apply, deps)
  const select = host.querySelector('[data-gp-field="drum"]')
  const label = id => select.querySelector('option[value="' + id + '"]').textContent
  expect(label(rim)).not.toBe(label(snare))
  select.value = String(rim)
  host.querySelector('[data-gp-action="move"]').click()
  const [change] = apply.mock.calls[0]
  editor.edit(change)
  const copy = saved(editor)
  expect(index(copy, at(0))).not.toBe(rim)
  expect(hit(copy, at(0))).toBe(hit(copy, at(3)))
  expect(hit(copy, at(0))).toMatchObject({ id: 91, outputMidiNumber: 38 })
  expect(hit(copy, at(1))).toMatchObject({ id: 38, outputMidiNumber: 38 })
  expect(hit(copy, at(2))).toMatchObject({ id: 92, outputMidiNumber: 46 })
  expect(reference(copy, at(0))).toBe(91)
  expect(reference(copy, at(2))).toBe(92)
  expect(textOf(property(head(copy, at(0)), 'Fret'), 'Fret')).toBe('38')
  expect(textOf(property(head(copy, at(0)), 'Midi'), 'Number')).toBe('38')
  expect(notes(copy).map(n => n.pitch)).toEqual([38, 38, 46, 38])
  expect(original).toEqual(bytes)
  const written = editor.current
  expect(() => editor.edit(change)).toThrow(/다시 고르세요/)
  expect(editor.current).toBe(written)
  editor.undo()
  expect(editor.current.bytes).toEqual(bytes)
  expect(notes(editor).map(n => n.pitch)).toEqual([36, 38, 46, 38])
  editor.redo()
  expect(reference(saved(editor), at(0))).toBe(91)
})

it('writes a declared kit index and keeps two simultaneous articulations with the same MIDI key', () => {
  const editor = open('\\instrument percussion :4 38 91 38 91')
  const rim = index(editor, at(1))
  expect(reference(editor, at(1))).toBe(rim)
  expect(hit(editor, at(1))).toMatchObject({ id: 91, outputMidiNumber: 38 })
  editor.edit(editPitch(at(0), 'add', { articulation: rim }))
  const copy = saved(editor)
  expect(reference(copy, at(0, 1))).toBe(rim)
  expect(hit(copy, at(0)).id).toBe(38)
  expect(hit(copy, at(0, 1)).id).toBe(91)
  const chord = notes(copy).filter(n => n.start === 0)
  expect(chord.map(n => n.pitch)).toEqual([38, 38])
  expect(chord[0].port).not.toBe(chord[1].port)
  copy.edit(editPitch(at(0), 'remove'))
  expect(hit(saved(copy), at(0)).id).toBe(91)
})

it('detaches a shared GP note when changing only its first occurrence to a rim shot', () => {
  const editor = open('\\instrument percussion :4 38 91 38 91')
  editor.edit((tree, score) => {
    const shared = gpPlace(tree, score, at(0)).head
    tree.setLinks(gpPlace(tree, score, at(2), 'beat').pulse, 'Notes', [attr(shared, 'id')])
  })
  const source = saved(editor)
  expect(head(source, at(2))).toBe(head(source, at(0)))
  source.edit(editPitch(at(0), 'move', { articulation: index(source, at(1)) }))
  const copy = saved(source)
  expect(head(copy, at(2))).not.toBe(head(copy, at(0)))
  expect(hit(copy, at(0)).id).toBe(91)
  expect(hit(copy, at(2)).id).toBe(38)
  expect(notes(copy).map(n => n.pitch)).toEqual([38, 38, 38, 38])
})

it('keeps a built-in reference when the same articulation is also declared locally', () => {
  const editor = withReferences('38 91 38 91', [[0, 91, 38]])
  const local = index(editor, at(1))
  expect(index(editor, at(0))).toBe(local)
  editor.edit(editPitch(at(0), 'move', { articulation: local }))
  const copy = saved(editor)
  expect(reference(copy, at(0))).toBe(91)
  expect(reference(copy, at(1))).toBe(local)
  expect(hit(copy, at(0))).toBe(hit(copy, at(1)))
})

it('refuses a second kit definition when the reader collapses its identity into the first', () => {
  const editor = open('\\instrument percussion :1 38')
  editor.edit((tree, score) => {
    const set = one(gpPlace(tree, score, at(0)).part, 'InstrumentSet')
    const first = set.getElementsByTagName('Articulation')[0]
    const duplicate = first.cloneNode(true)
    field(duplicate, 'Name', 'Alternate stroke')
    first.parentNode.appendChild(duplicate)
  })
  const source = saved(editor)
  const before = source.current
  expect(kit(source)).toHaveLength(2)
  expect(() => source.edit(editPitch(at(0), 'move', { articulation: 1 }))).toThrow(/타악기 기호/)
  expect(source.current).toBe(before)
  expect(source.canUndo).toBe(false)
  expect(notes(source).map(n => n.pitch)).toEqual([38])
})

it('leaves a legacy element and variation intact instead of overwriting just the GP7 reference', () => {
  const editor = open('\\instrument percussion :2 38 36')
  editor.edit((tree, score) => {
    const target = gpPlace(tree, score, at(0), 'note').head
    setProperty(target, 'Element', 'Element', 1)
    setProperty(target, 'Variation', 'Variation', 0)
  })
  const source = saved(editor)
  const bytes = source.current.bytes.slice()
  expect(() => source.edit(editPitch(at(0), 'move', { articulation: index(source, at(1)) }))).toThrow(/별도 타격 기호/)
  expect(source.current.bytes).toEqual(bytes)
  expect(notes(source).map(n => n.pitch)).toEqual([38, 36])
})

it('rejects a changed symbol even when the reread model index and the output key still match', () => {
  const editor = withReferences('36 36 36 36', [[3, 91, 38]])
  const before = editor.current, rim = index(editor, at(3))
  const move = editPitch(at(0), 'move', { articulation: rim })
  expect(() => editor.edit((tree, score) => {
    const verify = move(tree, score)
    field(gpPlace(tree, score, at(0)).head, 'InstrumentArticulation', 38)
    return reopened => {
      const note = noteAt(reopened.score, at(0))
      expect(note.percussionArticulation).toBe(rim)
      expect(note.realValue).toBe(38)
      verify(reopened)
    }
  })).toThrow(/타악기 기호/)
  expect(editor.current).toBe(before)
  expect(editor.canUndo).toBe(false)
  expect(notes(editor).map(n => n.pitch)).toEqual([36, 36, 36, 38])
})

it('does not retarget a later hit that refers to an earlier dynamically registered slot', () => {
  const editor = withReferences('36 38 42 36', [[0, 91, 38], [1, 3, 38]])
  const before = editor.current, bytes = before.bytes.slice()
  expect(hit(editor, at(1)).id).toBe(91)
  expect(() => editor.edit(editPitch(at(0), 'remove'))).toThrow(/다른 타악기/)
  expect(() => editor.edit(editPitch(at(0), 'move', { articulation: index(editor, at(2)) }))).toThrow(/다른 타악기/)
  expect(editor.current).toBe(before)
  expect(before.bytes).toEqual(bytes)
  expect(editor.canUndo).toBe(false)
  expect(notes(editor).map(n => n.pitch)).toEqual([38, 38, 42, 36])
})
