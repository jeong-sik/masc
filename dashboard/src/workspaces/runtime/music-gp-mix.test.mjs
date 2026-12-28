// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern, tempoEvent } from '../../../../tools/alphatex/midi-source.mjs'
import { mixPath, performedSteps, stepped, stripAt, tempoSteps } from '../../../../tools/alphatex/score-mix.mjs'
import { scorePerformance } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { writtenMusic } from '../../../../tools/alphatex/studio-web/gp-composition.mjs'
import { writtenNote } from '../../../../tools/alphatex/studio-web/gp-composition-audition.mjs'
import { setAutomation, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editMix } from '../../../../tools/alphatex/studio-web/gp-mix-edit.mjs'
import { editSound } from '../../../../tools/alphatex/studio-web/gp-sound-change.mjs'
import { copyTrack } from '../../../../tools/alphatex/studio-web/gp-track-copy.mjs'
import { moveTrack, removeTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { copyWritten, deleteWritten, moveWritten, pasteWritten } from '../../../../tools/alphatex/studio-web/gp-range.mjs'
import { editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'

const deps = { engine, zip }
const at = { bar: 0, beat: 0, staff: 0, voice: 0, note: 0, track: 0 }
const editor = () => openGpArchive('\\track "Guitar" \\instrument 25 :4 0.1 r 0.1 r | 0.1 r r r | 0.1 r r r', deps)
const volume = { track: 0, bar: 0, position: 0, value: 32, linear: true, kind: 'volume' }
const pan = { track: 0, bar: 1, position: 0.25, value: 96, linear: false, kind: 'pan' }
const reopen = archive => openGpArchive(archive.current.bytes, deps)
const events = bytes => midiSourcePattern(importMidiSource(bytes)).events
const channel = (ev, code) => ev.filter(e => e.kind === 'channel' && (e.bytes[0] & 0xf0) === code)
const cc = (ev, id) => channel(ev, 0xb0).filter(e => e.bytes[1] === id).map(e => [e.tick, e.bytes[2]])
const programs = ev => channel(ev, 0xc0).map(e => [e.tick, e.bytes[1]])

it('reopens changes at their written positions and applies them on each visit, including audition', async () => {
  const a = editor()
  a.edit(setMeasure(at, { start: true }))
  a.edit(setMeasure({ ...at, bar: 1 }, { times: 2 }))
  a.edit(editMix(null, volume))
  a.edit(editMix(null, { ...volume, position: 0.5, value: 64, linear: false }))
  a.edit(editMix(null, pan))
  a.edit(editSound(0, null, { bar: 0, position: 0.5, value: 42 }))
  const saved = reopen(a)
  const performance = saved.performance()
  expect(performance.bars.map(b => b.index)).toEqual([0, 1, 0, 1, 2])
  const ev = events(performance.bytes)
  for (const start of [0, 7680]) {
    const level = cc(ev, 7)
    expect(level).toContainEqual([start, 32])
    expect(level).toContainEqual([start + 960, 48])
    expect(level).toContainEqual([start + 1920, 64])
    expect(cc(ev, 10)).toContainEqual([start + 4800, 96])
    const changes = programs(ev)
    expect(changes.findLast(([tick]) => tick <= start)?.[1]).toBe(25)
    expect(changes).toContainEqual([start + 1920, 42])
  }
  const { current } = saved
  const music = writtenMusic(current)
  for (const [beat, level, program] of [[0, 32, 25], [1, 48, 25], [2, 64, 42]]) {
    const pos = { ...at, beat }, state = music.state(pos)
    const heard = events(await writtenNote(current, pos, { pitch: 60, tick: state.tick }, state, saved))
    expect(cc(heard, 7)).toContainEqual([0, level])
    expect(programs(heard)).toContainEqual([0, program])
  }
})

it('restores the previous program when the second pass starts partway through a sound', () => {
  const a = editor()
  a.edit(setMeasure({ ...at, bar: 1 }, { start: true }))
  a.edit(setMeasure({ ...at, bar: 2 }, { times: 2 }))
  a.edit(editSound(0, null, { bar: 0, position: 0.5, value: 30 }))
  a.edit(editSound(0, null, { bar: 1, position: 0.5, value: 41 }))
  const result = reopen(a).performance()
  const changes = programs(events(result.bytes))
  expect(result.bars.filter(bar => bar.index === 1).map(bar =>
    changes.findLast(([tick]) => tick <= bar.tick)?.[1])).toEqual([30, 30])
})

it('restores a held tempo when a repeat skips back to a bar with no tempo point', () => {
  const a = editor()
  a.edit(setMeasure({ ...at, bar: 1 }, { start: true }))
  a.edit(setMeasure({ ...at, bar: 2 }, { times: 2 }))
  a.edit(setAutomation(at, 'Tempo', 0, 120, false, '2'))
  a.edit(setAutomation({ ...at, bar: 2 }, 'Tempo', 0.5, 140, false, '2'))
  const result = reopen(a).performance()
  const changes = events(result.bytes).map(tempoEvent).filter(Boolean)
  const bpm = tick => Math.round(changes.findLast(e => e.tick <= tick).value)
  expect(result.bars.map(b => bpm(b.tick))).toEqual([120, 120, 120, 120, 120])
  expect(result.bars.filter(b => b.index === 2).map(b => bpm(b.end - 1))).toEqual([140, 140])
})

it('plays the last of coincident imported tempo marks on both passes without rewriting them', () => {
  const a = editor()
  a.edit(setMeasure(at, { start: true }))
  a.edit(setMeasure({ ...at, bar: 1 }, { times: 2 }))
  const { score } = a.current
  const marks = score.masterBars[1].tempoAutomations
  for (const [position, bpm] of [[1.1, 100], [1.2, 150]])
    marks.push(engine.model.Automation.buildTempoAutomation(false, position, bpm, 2))
  const result = scorePerformance(engine, { score, settings: new engine.Settings() })
  const changes = midiSourcePattern(result.midi).events.map(tempoEvent).filter(Boolean)
  for (const bar of result.bars.filter(b => b.index === 1))
    expect(changes.find(e => e.tick === bar.end - 1)?.value).toBeCloseTo(150)
  expect(marks.slice(-2).map(p => p.ratioPosition)).toEqual([1.1, 1.2])
  const written = [{ tick: 0, end: 3840 }]
  expect(() => stepped([{ bar: 0, position: 0, value: 120 },
    { bar: 0, position: 0.00001, value: 150 }], written)).toThrow(/MIDI/)
})

it('finishes a tempo ramp at the first coincident mark and starts the next at the last mark', () => {
  const points = [[0, 100], [0.5, 140], [0.50001, 80], [0.75, 100]]
    .map(([position, value]) => ({ bar: 0, position, value, linear: true }))
  const changes = tempoSteps(points, [{ tick: 0, end: 3840 }])
  const at = tick => changes.filter(change => change.tick === tick).map(change => change.value)
  expect(at(960)).toEqual([120])
  expect(at(1872)).toEqual([139])
  expect(at(1920)).toEqual([80])
  expect(at(2400)).toEqual([90])
})

it('honors progressive tempo without changing the time signature or copying stale values into the next pass', () => {
  const a = editor()
  a.edit(setAutomation(at, 'Tempo', 0, 80, true, '2'))
  a.edit(setAutomation({ ...at, bar: 1 }, 'Tempo', 0, 120, false, '2'))
  const values = events(reopen(a).performance().bytes).map(tempoEvent).filter(Boolean)
  expect(values.find(change => change.tick === 1920)?.value).toBeCloseTo(100)
  expect(values.find(change => change.tick === 3840)?.value).toBeCloseTo(120)
  const bars = [{ tick: 0, end: 3 }, { tick: 3, end: 6 }]
  const down = stepped([{ ...volume, value: 120 }, { ...volume, bar: 1, value: 0, linear: false }], bars)
  expect(down.map(e => e.value)).toEqual([120, 80, 40, 0])
  const played = [0, 1, 0].map((index, i) => ({ index, tick: 3 * i, end: 3 * i + 3 }))
  expect(performedSteps(down, bars, played, 64).map(p => p.value)).toEqual([120, 80, 40, 0, 120, 80, 40])
})

it.each([['pan', 0, 0, 0], ['pan', 1, 0.25, 96], ['pan', 2, 0.5, 127],
  ['volume', 0, 0.75, 104], ['volume', 1, 0.125, 1], ['volume', 2, 0, 64]])(
  'opens a GP copy with just one %s point in bar %i at %f', (kind, bar, position, value) => {
    const a = editor()
    const point = { kind, bar, position, value, track: 0, linear: false }
    a.edit(editMix(null, point))
    const copy = reopen(a)
    expect(copy.current.mix).toEqual([point])
    const result = copy.performance()
    const tick = result.bars[bar].tick + position * 3840
    expect(cc(events(result.bytes), kind === 'volume' ? 7 : 10)).toContainEqual([tick, value])
  })

it('copies, moves and removes mixer points with their tracks and measures', () => {
  const a = editor()
  a.edit(editMix(null, pan))
  a.edit(copyTrack(at, { name: 'Second', empty: false }))
  expect(a.current.mix.map(p => p.track)).toEqual([0, 1])
  expect(reopen(a).current.mix).toEqual([pan, { ...pan, track: 1 }])
  a.edit(editMix({ ...pan, track: 1 }, { ...pan, track: 1, value: 7 }))
  a.edit(moveTrack(at, 1))
  expect(a.current.mix.map(p => p.value)).toEqual([7, 96])
  a.edit(removeTrack(at))
  expect(a.current.mix).toEqual([pan])
  a.edit(editMeasure(0, 'insert'))
  expect(a.current.mix[0].bar).toBe(2)
  a.edit(editMeasure(0, 'remove'))
  const block = copyWritten(a.current, 1, 1)
  a.edit(moveWritten(1, 1, 0))
  a.edit(pasteWritten(block, 2))
  const copy = reopen(a)
  expect(copy.current.mix.filter(p => p.position === 0.25).map(p => [p.bar, p.value])).toEqual([[0, 96], [2, 96]])
  const after = copy.performance()
  const setting = cc(events(after.bytes), 10)
  const base = stripAt(copy.current.score.tracks[0], 'pan')
  expect(after.bars.map(b => setting.findLast(([t]) => t <= b.tick)[1])).toEqual([base, base, base, 96])
  expect(after.bars.map(b => setting.findLast(([t]) => t < b.end)[1])).toEqual([96, base, 96, 96])
  a.undo()
  a.undo()
  expect(a.current.mix).toEqual([pan])
  a.edit(editMix(pan, null))
  expect(zip.unzipSync(a.current.bytes)[mixPath]).toBeUndefined()
  expect(reopen(a).current.mix).toEqual([])
})

it('carries a held level to the remaining music when the mark moves or is deleted', () => {
  const a = editor()
  a.edit(editMix(null, { ...volume, linear: false }))
  for (const edit of [moveWritten(0, 0, 3), deleteWritten(0, 0)]) {
    a.edit(edit)
    const result = reopen(a).performance()
    const level = cc(events(result.bytes), 7)
    for (const bar of result.bars) expect(level.findLast(([tick]) => tick <= bar.tick)[1]).toBe(32)
    a.undo()
  }
})

it('clips a ramp at both ends without making a later change in the destination its new target', () => {
  const a = editor()
  a.edit(editMix(null, volume))
  const end = { ...volume, bar: 2, value: 96, linear: false }
  a.edit(editMix(null, end))
  const middle = copyWritten(a.current, 1, 1)
  a.edit(editMix(end, { ...end, value: 120 }))
  a.edit(pasteWritten(middle, 0))
  const after = reopen(a).performance()
  const levels = cc(events(after.bytes), 7)
  const heard = tick => levels.findLast(([t]) => t <= tick)[1]
  expect(after.bars.map(bar => heard(bar.tick))).toEqual([64, 32, 76, 120])
  expect(heard(after.bars[0].end - 1)).toBe(95)
})

it('refuses an edit that would exceed the archive reader total after adding mix data', () => {
  const original = editor()
  original.edit(editMix(null, volume))
  const source = original.current.bytes
  const size = Object.values(zip.unzipSync(source)).reduce((n, entry) => n + entry.byteLength, 0)
  class Settings extends engine.Settings {
    constructor() {
      super()
      this.importer.maxDecodingBufferSize = size
    }
  }
  const small = openGpArchive(source, { engine: { importer: engine.importer, Settings }, zip })
  const before = small.current
  expect(() => small.edit(editMix(null, pan))).toThrow(/크기/)
  expect(small.current).toBe(before)
  expect(small.canUndo).toBe(false)
})

it('leaves the revision and redo intact on invalid or coincident points', () => {
  const a = editor()
  a.edit(editMix(null, volume))
  a.edit(editMix(null, pan))
  a.undo()
  const before = a.current
  for (const p of [volume, { ...volume, position: 0.00001 }, { ...pan, position: 1 },
    { ...pan, value: 128 }, { ...pan, track: 9 }, { ...pan, linear: 'true' }]) {
    expect(() => a.edit(editMix(null, p))).toThrow()
    expect(a.current).toBe(before)
    expect(a.canRedo).toBe(true)
  }
  a.redo()
  expect(a.current.mix).toContainEqual(pan)
  const broken = zip.zipSync({ ...zip.unzipSync(a.current.bytes), [mixPath]: zip.strToU8('[{}]') })
  expect(() => openGpArchive(broken, deps)).toThrow()
})
