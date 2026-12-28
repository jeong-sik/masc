// @vitest-environment jsdom
import { expect, it, onTestFinished } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { children, gpPlace, one, setProperty } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { trackTools } from '../../../../tools/alphatex/studio-web/gp-track-panel.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'
import { moveTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { copyTrack } from '../../../../tools/alphatex/studio-web/gp-track-copy.mjs'
import { addTrack } from '../../../../tools/alphatex/studio-web/gp-track-add.mjs'

const deps = { engine, zip }
const parts = 'Content/PartConfiguration', layout = 'Content/LayoutConfiguration'
const source = '\\track "Lead" \\instrument 25 :4 0.1 2.2 r r | 2.1 r r r '
  + '\\track "Bass" \\instrument 33 :4 0.4 r r r | r r r 3.3'
const at = (track, staff = 0) => ({ track, staff, bar: 0, voice: 0, beat: 0, note: 0 })
const open = (data = source) => openGpArchive(data, deps)
const saved = editor => open(editor.current.bytes)
const unpack = editor => zip.unzipSync(editor.current.bytes)

function panel(editor, pos) {
  const { tree, score } = editor.current
  const host = document.createElement('div')
  document.body.append(host)
  onTestFinished(() => host.remove())
  trackTools({ host, tree, score, pos, ...deps, place: gpPlace(tree, score, pos), apply: change => editor.edit(change) })
  return {
    field: name => host.querySelector('[data-gp-field="' + name + '"]'),
    action: name => host.querySelector('[data-gp-action="' + name + '"]'),
  }
}

it('edits the written reference and track identity without changing the sounding pitches', () => {
  const editor = open()
  editor.edit(setMeasure(at(0), { key: -2, minor: false }))
  const before = editor.current
  const { field, action } = panel(editor, at(0))
  const first = score => score.tracks[0].staves[0].bars[0]
  const sound = score => first(score).voices[0].beats.flatMap(b => b.notes.map(n => [n.realValue, n.string, n.fret]))
  field('trackName').value = 'Written in C'
  field('trackPitch').value = '10'
  field('trackOctave').value = '3'
  field('trackOctave').dispatchEvent(new Event('change', { bubbles: true }))
  expect(action('duplicateTrack').disabled).toBe(true)
  expect(editor.current).toBe(before)
  action('setTrack').click()
  const { score } = saved(editor).current
  expect(score.tracks[0].name).toBe('Written in C')
  expect(first(score).keySignature).toBe(0)
  expect(first(score).voices[0].beats[0].notes[0].displayValueWithoutBend).toBe(66)
  expect(sound(score)).toEqual(sound(before.score))
  expect(score.tracks[1].staves[0].displayTranspositionPitch).toBe(before.score.tracks[1].staves[0].displayTranspositionPitch)
  editor.undo()
  const restored = editor.current.score
  expect(restored.tracks[0].name).toBe(before.score.tracks[0].name)
  expect(first(restored).keySignature).toBe(-2)
  expect(sound(restored)).toEqual(sound(before.score))
})

it('can follow the capo with a uniform tuning but makes no suggestion for Drop D or drums', () => {
  const editor = open()
  editor.edit(tree => {
    const part = tree.row('Tracks', tree.order[0])
    setProperty(children(one(part, 'Staves'), 'Staff')[0], 'CapoFret', 'Fret', 2)
  })
  const { field, action } = panel(editor, at(0))
  action('trackTuningPitch').click()
  expect(field('trackPitch').value).toBe('2')
  expect(field('trackOctave').value).toBe('3')
  expect(action('duplicateTrack').disabled).toBe(true)
  action('setTrack').click()
  const stave = saved(editor).current.score.tracks[0].staves[0]
  expect(stave.displayTranspositionPitch).toBe(-10)
  expect(stave.bars[0].voices[0].beats[0].notes[0]).toMatchObject({ realValue: 66, fret: 0, displayValueWithoutBend: 76 })
  const drop = open('\\tuning E4 B3 G3 D3 A2 D2 :1 0.1')
  expect(panel(drop, at(0)).action('trackTuningPitch')).toBeNull()
  const kit = open('\\instrument percussion :1 38')
  expect(panel(kit, at(0)).field('trackPitch')).toBeNull()
})

it('applies notation, identity and mix together from the inspector and restores them in one undo', () => {
  const editor = open(), before = editor.current.bytes.slice()
  const { field, action } = panel(editor, at(0))
  const apply = action('setTrack')
  field('trackTab').click()
  expect(action('duplicateTrack').disabled).toBe(true)
  field('trackStandard').click()
  expect(apply.disabled).toBe(true)
  apply.click()
  expect(editor.canUndo).toBe(false)
  field('trackNumbered').click()
  field('trackSlash').click()
  field('trackName').value = 'Guide'
  field('trackVolume').value = '13'
  expect(apply.disabled).toBe(false)
  apply.click()
  const changed = saved(editor).current.score.tracks[0]
  expect(changed).toMatchObject({ name: 'Guide', playbackInfo: { volume: 13 } })
  expect(changed.staves[0]).toMatchObject({
    showNumbered: true, showSlash: true, showTablature: false, showStandardNotation: false,
  })
  editor.undo()
  expect(editor.canUndo).toBe(false)
  expect(editor.current.bytes).toEqual(before)
  editor.redo()
  const reopened = saved(editor)
  const restored = panel(reopened, at(0)).field
  expect(restored('trackNumbered').checked).toBe(true)
  expect(restored('trackSlash').checked).toBe(true)
  expect(restored('trackTab').checked).toBe(false)
  expect(restored('trackStandard').checked).toBe(false)
  expect(restored('trackName').value).toBe('Guide')
  expect(restored('trackVolume').value).toBe('13')
})

it('changes only the two notation nibbles, retaining layout, unknown bytes, the original and playback', () => {
  const files = unpack(open())
  // Two full-score groups starting at byte 9, then two six-byte solo parts.
  const bass = 10, soloBass = 22
  const part = files[parts] = Uint8Array.from([...files[parts], 71, 82])
  part[bass] = 0x82
  part[soloBass] = 0x24
  part[17] = 1 // solo part's multi-rest setting
  files[layout][6] = 0
  files['Content/private.bin'] = Uint8Array.of(4, 5, 6)
  const editor = open(zip.zipSync(files))
  const original = editor.current, midi = editor.performance().bytes
  editor.edit(setTrack(at(1), { notation: 15 }))
  const result = saved(editor)
  const after = unpack(result)
  const expected = part.slice()
  expected[bass] = 0x8f
  expected[soloBass] = 0x2f
  expect(after[parts]).toEqual(expected)
  expect(original.views[parts]).toEqual(part)
  expect(after[layout]).toEqual(files[layout])
  expect(after['Content/private.bin']).toEqual(files['Content/private.bin'])
  expect(result.current.score.tracks[1].staves[0]).toMatchObject({
    showTablature: true, showStandardNotation: true, showNumbered: true, showSlash: true,
  })
  expect(result.performance().bytes).toEqual(midi)

  result.edit(moveTrack(at(1), 0))
  result.edit(copyTrack(at(0), { name: 'Other', empty: false }))
  result.edit(setTrack(at(2), { notation: 8 }))
  const copy = saved(result)
  expect(copy.current.score.tracks[0].staves[0].showTablature).toBe(true)
  expect(copy.current.score.tracks[2].staves[0]).toMatchObject({
    showTablature: false, showStandardNotation: false, showNumbered: true, showSlash: false,
  })
  const moved = unpack(copy)[parts]
  expect([moved[9], moved[11], moved[17], moved[29]]).toEqual([0x8f, 0x88, 0x2f, 0x28])
})

it('edits full-score-only files without treating the opaque tail as additional parts', () => {
  const files = unpack(open())
  const part = files[parts] = Uint8Array.from([...files[parts].slice(0, 11), 100, 101, 102])
  new DataView(part.buffer).setUint32(0, 1)
  files[layout] = files[layout].slice(0, 8)
  const editor = open(zip.zipSync(files))
  editor.edit(setTrack(at(0), { notation: 6 }))
  const expected = part.slice()
  expected[9] = 6
  expect(unpack(editor)[parts]).toEqual(expected)
  expect(saved(editor).current.score.tracks[0].staves[0]).toMatchObject({
    showTablature: true, showStandardNotation: false, showSlash: true,
  })
})

it('creates a part table only on request in a bare GP and removes it on undo to an earlier edit', () => {
  const files = unpack(open())
  delete files[parts]
  delete files[layout]
  const editor = open(zip.zipSync(files))
  editor.edit(setTrack(at(0), { name: 'Lead A' }))
  expect(unpack(editor)[parts]).toBeUndefined()
  editor.edit(setTrack(at(1), { notation: 9 }))
  editor.undo()
  expect(unpack(editor)[parts]).toBeUndefined()
  expect(editor.current.score.tracks[0].name).toBe('Lead A')
  editor.redo()
  const result = saved(editor)
  expect(unpack(result)[layout]).toBeUndefined()
  result.edit(moveTrack(at(1), 0))
  const [bass, lead] = saved(result).current.score.tracks
  expect(bass.staves[0]).toMatchObject({ showStandardNotation: true, showNumbered: true, showTablature: false })
  expect(lead.name).toBe('Lead A')
  expect(lead.staves[0].showTablature).toBe(true)
})

it('applies both piano staves from the lower staff, and forbids TAB and numbered drum notation', () => {
  const editor = open()
  editor.edit(addTrack({ kind: 'piano' }, deps))
  editor.edit(addTrack({ kind: 'drums' }, deps))
  const keys = panel(editor, at(2, 1))
  expect(keys.field('trackTab').disabled).toBe(true)
  keys.field('trackNumbered').click()
  keys.action('setTrack').click()
  const drums = panel(editor, at(3))
  expect(drums.field('trackTab').disabled).toBe(true)
  expect(drums.field('trackNumbered').disabled).toBe(true)
  drums.field('trackSlash').click()
  drums.action('setTrack').click()
  const [, , piano, kit] = saved(editor).current.score.tracks
  expect(piano.staves).toHaveLength(2)
  for (const staff of piano.staves) expect(staff).toMatchObject({
    showStandardNotation: true, showNumbered: true, showTablature: false, showSlash: false,
  })
  expect(kit.staves[0]).toMatchObject({
    showStandardNotation: true, showNumbered: false, showTablature: false, showSlash: true,
  })
  editor.undo()
  const before = editor.current
  for (const [track, notation] of [[0, 0], [0, 16], [0, 1.5], [0, -1], [0, '1'], [2, 3], [3, 2], [3, 9]]) {
    expect(() => editor.edit(setTrack(at(track), { name: 'Discard', notation }))).toThrow(/표기/)
    expect(editor.current).toBe(before)
  }
  editor.redo()
  expect(editor.current.score.tracks[3].staves[0].showSlash).toBe(true)
})

it('rejects a missing part, a custom grouping, incomplete layout or an ambiguous view path without losing redo', () => {
  const original = open()
  for (const change of [
    files => { delete files[parts] },
    files => { new DataView(files[parts].buffer, files[parts].byteOffset).setUint32(0, 2) },
    files => { files[layout] = files[layout].slice(0, -1) },
    files => { files['Other/PartConfiguration'] = files[parts].slice() },
    files => { files['LayoutConfiguration'] = files[layout]; delete files[layout] },
  ]) {
    const files = unpack(original)
    change(files)
    const editor = open(zip.zipSync(files))
    editor.edit(setTrack(at(0), { name: 'Retained' }))
    editor.undo()
    const before = editor.current
    expect(() => editor.edit(setTrack(at(1), { name: 'Discard', notation: 5 }))).toThrow(/파트별/)
    expect(editor.current).toBe(before)
    editor.redo()
    expect(editor.current.score.tracks[0].name).toBe('Retained')
  }
})

it('cancels the entire edit when the GP reader loses the notation on only the second staff', () => {
  const original = open()
  original.edit(addTrack({ kind: 'piano' }, deps))
  const reader = { ...engine, importer: { ScoreLoader: {
    loadScoreFromBytes(bytes, settings) {
      const score = engine.importer.ScoreLoader.loadScoreFromBytes(bytes, settings)
      score.tracks[2].staves[1].showNumbered = false
      return score
    },
  } } }
  const editor = openGpArchive(original.current.bytes, { engine: reader, zip })
  const before = editor.current, prior = before.views[parts].slice()
  expect(() => editor.edit(setTrack(at(2), { name: 'Discard', volume: 1, notation: 9 }))).toThrow(/보표 표시/)
  expect(editor.current).toBe(before)
  expect(before.views[parts]).toEqual(prior)
  expect(editor.canUndo).toBe(false)
})
