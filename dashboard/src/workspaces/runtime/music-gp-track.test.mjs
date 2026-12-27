// @vitest-environment jsdom
import { expect, it, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { showGpEditor } from '../../../../tools/alphatex/studio-web/gp-editor.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editPitch, noteAt } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { copyTrack } from '../../../../tools/alphatex/studio-web/gp-track-copy.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'
import { append, field, one, textOf, words } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'

const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const pair = String.raw`\track "Lead" \instrument 25 :4 0.1 r r r | 0.1 r r r
  \track "Bass" \instrument 33 :4 0.4 r r r | r r r r`
const fixture = (source = pair, setup) => {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString(source, new engine.Settings())
  const score = input.readScore()
  setup?.(score)
  return new engine.exporter.Gp7Exporter().export(score)
}
const open = bytes => openGpArchive(bytes, { engine, zip })
const reopen = editor => open(editor.current.bytes)
const midi = bytes => midiSourcePattern(importMidiSource(bytes))
const heard = (editor, listen = false) => midi(editor.performance({ listen }).bytes)
const channels = (result, index) => result.events.filter(e => e.track === index && e.kind === 'channel')
const programAt = (events, tick) => events.findLast(e => e.tick <= tick && e.bytes[0] >> 4 === 12)?.bytes[1]
const cc = (events, key) => events.find(e => e.tick === 0 && e.bytes[0] >> 4 === 11 && e.bytes[1] === key)?.bytes[2]
const points = result => result.notes.map(n => [n.track, n.start, n.pitch, n.duration])
const strip = part => one(one(part, 'RSE'), 'ChannelStrip')
const partAt = (tree, index) => tree.row('Tracks', tree.order[index])

it('edits through the GP inspector, auditions the solo track and saves an independent copy with all notes', async () => {
  const host = document.createElement('section')
  document.body.append(host)
  const bytes = fixture(), before = bytes.slice()
  const shown = [], played = [], saved = []
  const bridge = {
    notationEngine: engine, signal: new AbortController().signal,
    drawScore(paper, score, track) {
      paper.replaceChildren()
      shown.push(score.tracks[track])
      return new Map()
    },
    createPlayer() {
      return { stop() {}, close() {}, play(make) { played.push(midi(make())) } }
    },
    encode: data => data.slice(),
    async command(request) {
      saved.push(request)
      return { title: 'Copy' }
    },
  }
  const modal = Object.getOwnPropertyDescriptor(HTMLDialogElement.prototype, 'showModal')
  Object.defineProperty(HTMLDialogElement.prototype, 'showModal', {
    configurable: true, value() { this.setAttribute('open', '') },
  })
  vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
  let editor
  try {
    editor = showGpEditor(host, { bridge, zip, bytes, title: 'Parts', position: at, saved() {}, closed() {} })
    const field = key => host.querySelector('[data-gp-field="' + key + '"]')
    const ui = key => host.querySelector('[data-gp="' + key + '"]')
    const action = key => host.querySelector('[data-gp-action="' + key + '"]')
    host.querySelector('[data-panel=track]').click()
    ui('profile').value = 'tab'
    ui('profile').dispatchEvent(new Event('change'))
    field('trackNumbered').click()
    for (const [key, value] of Object.entries({ trackName: '리드 & <앞>', trackShortName: 'Ld',
      trackColor: '#185a93', trackState: 'Solo', trackVolume: 12, trackBalance: 0, trackProgram: 27 })) {
      field(key).value = value
      field(key).dispatchEvent(new Event('input', { bubbles: true }))
    }
    expect(action('duplicateTrack').disabled).toBe(true)
    action('setTrack').click()
    expect(ui('profile').value).toBe('score-tab')
    expect(shown.at(-1).staves[0].showNumbered).toBe(true)
    ui('profile').value = 'tab'
    ui('profile').dispatchEvent(new Event('change'))
    ui('undo').click()
    expect(ui('profile').value).toBe('score-tab')
    expect(field('trackNumbered').checked).toBe(false)
    ui('redo').click()
    expect(field('trackNumbered').checked).toBe(true)
    expect(shown.at(-1)).toMatchObject({ name: '리드 & <앞>', shortName: 'Ld', color: { r: 24, g: 90, b: 147 },
      playbackInfo: { isSolo: true, volume: 12, balance: 0, program: 27 } })
    ui('play').click()
    expect(played[0].notes.map(n => n.track)).toEqual([0, 0])
    const events = channels(played[0], 0)
    expect([programAt(events, 0), cc(events, 7), cc(events, 10)]).toEqual([27, 96, 0])
    field('copyName').value = '두 번째 리드'
    action('duplicateTrack').click()
    expect(ui('track').value).toBe('2')
    expect(shown.at(-1).name).toBe('두 번째 리드')
    ui('profile').value = 'tab'
    ui('profile').dispatchEvent(new Event('change'))
    field('trackProgram').value = '28'
    action('setTrack').click()
    expect(ui('profile').value).toBe('tab')
    ui('undo').click()
    expect(shown.at(-1).playbackInfo.program).toBe(27)
    ui('redo').click()
    expect(shown.at(-1).playbackInfo.program).toBe(28)
    await ui('save').onclick()
    expect(saved[0].op).toBe('import')
    const result = open(saved[0].data)
    expect(result.current.score.tracks.map(t => t.playbackInfo.program)).toEqual([27, 33, 28])
    expect(result.current.score.tracks.map(t => t.staves[0].showNumbered)).toEqual([true, false, true])
    expect(new Set(heard(result).notes.map(n => n.track))).toEqual(new Set([0, 1, 2]))
    expect(new Set(heard(result, true).notes.map(n => n.track))).toEqual(new Set([0, 2]))
    const bass = midi(result.performance({ listen: true, part: 1 }).bytes)
    expect(new Set(bass.notes.map(note => note.track))).toEqual(new Set([1]))
    expect(() => result.performance({ part: 3 })).toThrow()
    expect(editor.dirty()).toBe(false)
    expect(bytes).toEqual(before)
  } finally {
    editor?.destroy()
    host.remove()
    vi.unstubAllGlobals()
    if (modal) Object.defineProperty(HTMLDialogElement.prototype, 'showModal', modal)
    else delete HTMLDialogElement.prototype.showModal
  }
})

it('reopens changed sound references at the original bars without flattening later automation or other RSE values', () => {
  const editor = open(fixture(pair, score => {
    const beat = score.tracks[0].staves[0].bars[1].voices[0].beats[0]
    beat.automations.push(engine.model.Automation.buildInstrumentAutomation(false, 0, 48))
  }))
  editor.edit(tree => {
    const channel = strip(partAt(tree, 0))
    const values = words(textOf(channel, 'Parameters'))
    values[0] = '0.12345'
    values[12] = '0.90625'
    field(channel, 'Parameters', values.join(' '))
    append(channel, 'OtherPlugin', 'a & b')
  })
  const before = heard(editor)
  editor.edit(setTrack(at, { balance: 16, program: 31, shortName: 'L' }))
  const first = reopen(editor)
  first.edit(setTrack(at, { name: 'Electric', shortName: '', program: 0 }))
  const result = reopen(first), part = partAt(result.current.tree, 0)
  expect(result.current.score.tracks[0].shortName).toBe('Electric')
  expect(words(textOf(strip(part), 'Parameters'))[0]).toBe('0.12345')
  expect(words(textOf(strip(part), 'Parameters'))[12]).toBe('0.90625')
  expect(textOf(strip(part), 'OtherPlugin')).toBe('a & b')
  const playback = heard(result), events = channels(playback, 0)
  expect([programAt(events, 0), programAt(events, 3840)]).toEqual([0, 48])
  expect([cc(events, 7), cc(events, 10)]).toEqual([112, 127])
  expect(points(playback)).toEqual(points(before))
  expect(channels(playback, 1).map(e => e.bytes)).toEqual(channels(before, 1).map(e => e.bytes))
})

it('uses the MIDI connection when a track has no sound definitions or existing channel strip', () => {
  const editor = open(fixture())
  editor.edit(tree => {
    const part = partAt(tree, 0)
    for (const tag of ['Sounds', 'Automations', 'RSE']) one(part, tag).remove()
    field(append(part, 'GeneralMidi'), 'Program', 41)
  })
  const before = points(heard(editor))
  editor.edit(setTrack(at, { state: 'Mute', volume: 0, balance: 8, program: 127 }))
  const copy = reopen(editor)
  expect(heard(copy, true).notes.map(n => n.track)).toEqual([1])
  const controls = channels(heard(copy), 0)
  expect([programAt(controls, 0), cc(controls, 7), cc(controls, 10)]).toEqual([127, 0, 64])
  expect(points(heard(copy))).toEqual(before)
  copy.edit(setTrack(at, { state: 'Default', volume: 16 }))
  const restored = heard(reopen(copy), true)
  expect(points(restored)).toEqual(before)
  expect(cc(channels(restored, 0), 7)).toBe(127)
})

it('clones every written occurrence once and edits the copied attack without changing the original voice or part layout', () => {
  const editor = open(fixture(pair, score => {
    const first = score.tracks[0]
    first.isVisibleOnMultiTrack = false
    first.staves[0].showTablature = false
    first.staves[0].showNumbered = true
    score.stylesheet.perTrackMultiBarRest = new Set([0])
  }))
  editor.edit(setMark(at, 'PalmMuted', true))
  editor.edit(setMeasure(at, { start: true, label: 'A', section: '처음' }))
  editor.edit(setMeasure({ ...at, bar: 1 }, { times: 2 }))
  const previous = editor.current
  const priorViews = Object.fromEntries(Object.entries(previous.views).map(([key, data]) => [key, data.slice()]))
  editor.edit(copyTrack(at, { name: 'Second', empty: false }))
  const next = { ...at, track: 2 }
  expect(previous.views).toEqual(priorViews)
  expect(noteAt(editor.current.score, next).isPalmMute).toBe(true)
  editor.undo()
  expect(editor.current.score.tracks).toHaveLength(2)
  expect(editor.current.views).toEqual(priorViews)
  editor.redo()
  editor.edit(setMark(next, 'PalmMuted', false))
  editor.edit(editPitch(next, 'move', { string: 1, fret: 3 }))
  const result = reopen(editor), { score } = result.current
  expect(score.masterBars[0].section.text).toBe('처음')
  expect(result.performance().bars.map(bar => bar.index)).toEqual([0, 1, 0, 1])
  expect(noteAt(score, at)).toMatchObject({ fret: 0, isPalmMute: true })
  expect(noteAt(score, next)).toMatchObject({ fret: 3, isPalmMute: false })
  expect(score.tracks.map(t => t.isVisibleOnMultiTrack)).toEqual([false, true, false])
  expect(score.tracks[2].staves[0]).toMatchObject({ showTablature: false, showNumbered: true })
  expect(score.stylesheet.perTrackMultiBarRest).toEqual(new Set([0, 2]))
  const notes = heard(result).notes
  expect(notes.filter(n => n.track === 2).map(n => n.pitch)).toEqual([67, 64, 67, 64])
  expect(notes.filter(n => n.track === 0).map(n => n.pitch)).toEqual([64, 64, 64, 64])
})

it('adds a blank part to the existing bars, then places the first attack in that part only', () => {
  const editor = open(fixture())
  const before = points(heard(editor))
  editor.edit(copyTrack(at, { name: 'Empty', empty: true }))
  const result = reopen(editor)
  expect(result.current.score.tracks[2].staves[0].bars.map(b => b.isEmpty)).toEqual([true, true])
  expect(points(heard(result))).toEqual(before)
  const target = { ...at, track: 2, bar: 1 }
  result.edit(editBeat(target, 'insert', { duration: 'Quarter' }))
  result.edit(editPitch(target, 'add', { string: 1, fret: 5 }))
  const playback = heard(reopen(result))
  expect(points(playback).filter(([track]) => track !== 2)).toEqual(before)
  expect(playback.notes.filter(n => n.track === 2)).toMatchObject([{ start: 3840, pitch: 69 }])
})

it('appends both staves of a selected part in their original order', () => {
  const bytes = fixture(String.raw`\track "High" \instrument 25 :4 0.1 r r r
    \track "Low" \instrument 25 :4 0.6 r r r`, score => {
    const second = score.tracks.pop()
    score.tracks[0].addStaff(second.staves[0])
  })
  const editor = open(bytes)
  const lower = { ...at, staff: 1 }
  editor.edit(copyTrack(lower, { name: 'Two staves', empty: false }))
  editor.edit(editPitch({ ...lower, track: 1 }, 'move', { string: 6, fret: 3 }))
  const { score } = reopen(editor).current
  expect(score.tracks.map(track => track.staves.length)).toEqual([2, 2])
  expect([at, lower, { ...at, track: 1 }, { ...lower, track: 1 }].map(pos => noteAt(score, pos).realValue))
    .toEqual([64, 40, 64, 43])
})

it('keeps the drum kit on a separate channel-ten port and rejects melodic program changes on percussion', () => {
  const editor = open(fixture(String.raw`\track "Kit" \instrument percussion :4 38 r r r`))
  expect(() => editor.edit(setTrack(at, { program: 27 }))).toThrow()
  editor.edit(copyTrack(at, { name: 'Copy kit', empty: false }))
  editor.edit(setTrack({ ...at, track: 1 }, { volume: 3 }))
  const result = reopen(editor)
  expect(new Set(result.current.score.tracks.map(t => t.playbackInfo.port)).size).toBe(2)
  const playback = heard(result)
  expect(playback.notes.map(n => n.channel)).toEqual([9, 9])
  expect(new Set(playback.notes.map(n => n.port)).size).toBe(2)
  expect(cc(channels(playback, 1), 7)).toBe(24)
  expect(cc(channels(playback, 0), 7)).not.toBe(24)
})

it('leaves the active track and redo chain intact after losing part-layout information or receiving bad edits', () => {
  const files = zip.unzipSync(fixture())
  const config = files['Content/PartConfiguration']
  // A full-score view and only one custom part for two tracks.
  new DataView(config.buffer, config.byteOffset, config.byteLength).setUint32(0, 2)
  const editor = open(zip.zipSync(files))
  editor.edit(setTrack(at, { name: 'Updated' }))
  editor.undo()
  const previous = editor.current
  expect(() => editor.edit(copyTrack(at, { name: 'Ambiguous', empty: false }))).toThrow()
  for (const bad of [{ name: ' ' }, { color: '#xxx' }, { volume: -1 }, { balance: 17 },
    { state: 'Both' }, { program: 128 }, { program: 1.5 }]) {
    expect(() => editor.edit(setTrack(at, { shortName: 'not saved', ...bad }))).toThrow()
    expect(editor.current).toBe(previous)
  }
  editor.redo()
  expect(editor.current.score.tracks[0].name).toBe('Updated')
})
