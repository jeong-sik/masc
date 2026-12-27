// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { showGpEditor } from '../../../../tools/alphatex/studio-web/gp-editor.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editPitch, noteAt } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { addTrack } from '../../../../tools/alphatex/studio-web/gp-track-add.mjs'
import { moveTrack, removeTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'

const source = '\\track "Original" \\instrument 25 :4 0.1 r r r | 1.1 r r r'
const deps = { engine, zip }
const at = (track, staff = 0, bar = 0) => ({ track, staff, bar, voice: 0, beat: 0, note: 0 })
const open = (data = source) => openGpArchive(data, deps)
const saved = editor => open(editor.current.bytes)
const heard = editor => midiSourcePattern(importMidiSource(editor.performance().bytes)).notes
const sound = (editor, track) => heard(editor).filter(note => note.track === track)

function place(editor, pos, value) {
  editor.edit(editBeat(pos, 'insert', { duration: 'Quarter' }))
  editor.edit(editPitch(pos, 'add', value))
}

it.each([
  ['guitar', 6, 25, 40], ['electric', 7, 27, 35], ['bass', 4, 33, 28], ['bass', 5, 33, 23],
])('adds a %s with %i strings and plays its lowest open string on both passes', (kind, strings, program, pitch) => {
  const editor = open()
  editor.edit(setMeasure(at(0), { start: true, key: -1 }))
  editor.edit(setMeasure(at(0, 0, 1), { times: 2 }))
  const before = sound(editor, 0).map(n => [n.start, n.pitch])
  editor.edit(addTrack({ kind, strings, name: 'Part <A> & B', color: '#0f5abb' }, deps))
  const copy = saved(editor)
  const [original, track] = copy.current.score.tracks
  expect(track).toMatchObject({ name: 'Part <A> & B', color: { r: 15, g: 90, b: 187 }, playbackInfo: { program } })
  expect(track.staves[0].tuning).toHaveLength(strings)
  expect(track.staves[0].bars.map(b => b.isEmpty)).toEqual([true, true])
  expect(track.staves[0].showStandardNotation && track.staves[0].showTablature).toBe(true)
  expect([original.playbackInfo.primaryChannel, original.playbackInfo.secondaryChannel])
    .not.toContain(track.playbackInfo.primaryChannel)
  expect(sound(copy, 1)).toEqual([])
  const second = at(1, 0, 1)
  place(copy, second, { string: strings, fret: 0 })
  const result = saved(copy)
  expect(noteAt(result.current.score, second)).toMatchObject({ fret: 0, realValue: pitch })
  expect(sound(result, 1).map(n => [n.start, n.pitch])).toEqual([[3840, pitch], [11520, pitch]])
  expect(sound(result, 0).map(n => [n.start, n.pitch])).toEqual(before)
  editor.undo()
  expect(editor.current.score.tracks).toHaveLength(1)
  editor.redo()
  expect(saved(editor).current.score.tracks[1].staves[0].tuning).toHaveLength(strings)
})

it('adds a piano grand staff, writes on each clef and keeps both when changing order', () => {
  const editor = open()
  editor.edit(addTrack({ kind: 'piano' }, deps))
  const piano = saved(editor).current.score.tracks[1]
  expect(piano.staves.map(staff => staff.bars[1].clef)).toEqual([engine.model.Clef.G2, engine.model.Clef.F4])
  expect(piano.staves.every(staff => !staff.isStringed && staff.showStandardNotation && !staff.showTablature)).toBe(true)
  place(editor, at(1), { midi: 64 })
  place(editor, at(1, 1), { midi: 48 })
  editor.edit(moveTrack(at(1, 1), 0))
  const result = saved(editor)
  expect(result.current.score.tracks.map(track => track.staves.length)).toEqual([2, 1])
  expect([0, 1].map(staff => noteAt(result.current.score, at(0, staff)).realValue)).toEqual([64, 48])
  expect(sound(result, 0).map(n => n.pitch).sort((a, b) => a - b)).toEqual([48, 64])
  result.edit(removeTrack(at(0, 1)))
  expect(sound(saved(result), 0).map(n => n.pitch)).toEqual([64, 65])
})

it('keeps drum articulations and separates kits on independent channel-ten ports', () => {
  const editor = open()
  editor.edit(addTrack({ kind: 'drums' }, deps))
  editor.edit(addTrack({ kind: 'drums', name: 'Second' }, deps))
  for (const track of [1, 2]) {
    const part = editor.current.score.tracks[track]
    expect(part.staves[0]).toMatchObject({ isPercussion: true, showTablature: false })
    expect(part.playbackInfo.primaryChannel).toBe(9)
    const articulation = part.percussionArticulations.findIndex(item => item.outputMidiNumber === 38)
    expect(articulation).toBeGreaterThanOrEqual(0)
    place(editor, at(track), { articulation })
  }
  const result = saved(editor)
  const kits = result.current.score.tracks.slice(1)
  expect(new Set(kits.map(t => t.playbackInfo.port)).size).toBe(2)
  const notes = heard(result).filter(n => n.track !== 0)
  expect(notes.map(n => [n.channel, n.pitch])).toEqual([[9, 38], [9, 38]])
  expect(new Set(notes.map(n => n.port)).size).toBe(2)
})

it('retains explicit display choices and a single pitched staff through a GP round trip', () => {
  const editor = open()
  editor.edit(addTrack({ kind: 'electric', notation: 'tab' }, deps))
  editor.edit(addTrack({ kind: 'keyboard', program: 73, notation: 'numbered' }, deps))
  editor.edit(addTrack({ kind: 'bass', notation: 'slash' }, deps))
  const { score } = saved(editor).current
  const [guitar, keyboard, bass] = score.tracks.slice(1)
  expect(guitar.staves[0]).toMatchObject({ showTablature: true, showStandardNotation: false })
  expect(keyboard.staves).toHaveLength(1)
  expect(keyboard.playbackInfo.program).toBe(73)
  expect(keyboard.staves[0]).toMatchObject({ isStringed: false, showNumbered: true, showTablature: false })
  expect(bass.staves[0]).toMatchObject({ showSlash: true, showStandardNotation: false, showTablature: false })
})

it('preserves the open score and redo history if an instrument or a layout cannot be represented', () => {
  const editor = open()
  editor.edit(addTrack({ kind: 'bass' }, deps))
  editor.undo()
  const original = editor.current
  for (const options of [{ kind: 'constructor' }, { kind: 'guitar', strings: 4 }, { kind: 'drums', program: 4 },
    { kind: 'drums', notation: 'tab' }, { kind: 'bass', name: ' ' }, { kind: 'keyboard', color: '#bad' },
    { kind: 'keyboard', program: 128 }]) expect(() => editor.edit(addTrack(options, deps))).toThrow()
  expect(() => editor.edit(addTrack({ kind: 'guitar' }))).toThrow(/기보 엔진/)
  expect(editor.current).toBe(original)
  editor.redo()
  expect(saved(editor).current.score.tracks).toHaveLength(2)
  const files = zip.unzipSync(original.bytes)
  delete files['Content/PartConfiguration']
  const partial = open(zip.zipSync(files)), previous = partial.current
  expect(() => partial.edit(addTrack({ kind: 'piano' }, deps))).toThrow(/파트별/)
  expect(partial.current).toBe(previous)
  delete files['Content/LayoutConfiguration']
  const bare = open(zip.zipSync(files))
  bare.edit(addTrack({ kind: 'guitar' }, deps))
  const prior = bare.current
  expect(() => bare.edit(addTrack({ kind: 'keyboard', notation: 'numbered' }, deps))).toThrow(/보표 표시/)
  expect(bare.current).toBe(prior)
  expect(saved(bare).current.score.tracks[1].staves[0].tuning).toHaveLength(6)
})

it('adds, moves and confirms removal through the GP inspector while retaining cursor history and a saveable copy', async () => {
  const host = document.createElement('section')
  document.body.append(host)
  const modal = Object.getOwnPropertyDescriptor(HTMLDialogElement.prototype, 'showModal')
  Object.defineProperty(HTMLDialogElement.prototype, 'showModal', {
    configurable: true, value() { this.setAttribute('open', '') },
  })
  vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
  const savedCopies = []
  const bridge = {
    signal: new AbortController().signal, notationEngine: engine, encode: bytes => bytes.slice(),
    drawScore() { return new Map() },
    async command(request) { savedCopies.push(request.data); return { title: 'Copy' } },
  }
  let panel
  onTestFinished(() => {
    panel?.destroy()
    host.remove()
    vi.unstubAllGlobals()
    if (modal) Object.defineProperty(HTMLDialogElement.prototype, 'showModal', modal)
    else Reflect.deleteProperty(HTMLDialogElement.prototype, 'showModal')
  })
  panel = showGpEditor(host, { bridge, zip, bytes: open().current.bytes, title: 'Parts',
    position: at(0, 0, 1), saved() {}, closed() {} })
  const field = key => host.querySelector('[data-gp-field=' + key + ']')
  const action = key => host.querySelector('[data-gp-action=' + key + ']')
  const ui = key => host.querySelector('[data-gp=' + key + ']')
  const change = (key, value) => {
    const control = field(key)
    control.value = value
    control.dispatchEvent(new Event('change', { bubbles: true }))
  }
  host.querySelector('[data-panel=track]').click()
  expect(action('removeTrack').disabled).toBe(true)
  change('trackName', 'Pending')
  expect(action('addTrack').disabled).toBe(true)
  change('trackName', 'Original')
  change('newTrackKind', 'piano')
  expect(field('newTrackStrings').parentElement.hidden).toBe(true)
  change('newTrackName', 'Keys')
  action('addTrack').click()
  expect([ui('track').value, ui('staff').options.length, ui('bar').value]).toEqual(['1', 2, '2'])
  change('moveTrackTo', '1')
  action('moveTrack').click()
  expect([ui('track').value, field('trackName').value]).toEqual(['0', 'Keys'])
  action('removeTrack').click()
  action('cancelRemoveTrack').click()
  expect(ui('track').options.length).toBe(2)
  action('removeTrack').click()
  action('confirmRemoveTrack').click()
  expect([ui('track').options.length, field('trackName').value]).toEqual([1, 'Original'])
  ui('undo').click()
  expect(field('trackName').value).toBe('Keys')
  await ui('save').onclick()
  const copy = open(savedCopies[0])
  expect(copy.current.score.tracks.map(part => part.name)).toEqual(['Keys', 'Original'])
  expect(copy.current.score.tracks[0].staves).toHaveLength(2)
})
