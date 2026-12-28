// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern, tempoEvent } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setAutomation, setMeasure, tempoAt } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { writeParts, readPassage } from '../../../../tools/alphatex/studio-web/gp-voice-exchange.mjs'
import { passageData } from '../../../../tools/alphatex/studio-web/gp-voice-data.mjs'

const deps = { engine, zip }
const at = (bar, anchor = bar) => ({ bar, anchor, track: 0, voice: 0, staff: 0, beat: 0, note: 0 })
const open = value => openGpArchive(value, deps)
const guitar = str => open('\\track "Private" \\instrument 25 ' + str)
const tempo = (editor, bar, bpm, linear = false, unit = '2', position = 0) =>
  editor.edit(setAutomation(at(bar), 'Tempo', position, bpm, linear, unit))
const send = (source, pos = at(0)) => writeParts(source.current, pos, [0], { ...deps, sections: true, tempo: true })
const receive = (target, text, bar = 0, options = {}) =>
  readPassage(text, target.current, at(bar), deps, () => ({ targets: [0], sections: true, tempo: true, ...options }))
const time = (editor, bar, position = 0) => tempoAt(editor.current.tree, bar, position)
const heard = editor => midiSourcePattern(importMidiSource(editor.performance().bytes)).events.map(tempoEvent).filter(Boolean)

it('repeats a ramp, rest and rehearsal section twice, restoring the next tempo in GP and playback', () => {
  const source = guitar(':1 0.1 | r')
  source.edit(setMeasure(at(0), { label: 'B', section: '후렴 <A> & 끝' }))
  tempo(source, 0, 80, true)
  tempo(source, 1, 120)
  tempo(source, 1, 64, false, '3', 0.5)
  const original = source.current.bytes.slice()
  const text = send(source, at(1, 0))
  expect(source.current.bytes).toEqual(original)
  expect(text).not.toMatch(/Private|Automation|MasterTrack/)
  const target = guitar(':1 0.6 | 0.6 | 0.6 | 0.6 | 0.6 | 0.6 | 0.6')
  tempo(target, 0, 110)
  tempo(target, 2, 130)
  tempo(target, 5, 140, false, '2', 0.5)
  for (const bar of [0, 2, 6]) target.edit(setMeasure(at(bar), { label: 'Z', section: '기존' }))
  const before = target.current
  const plan = receive(target, text, 1, { times: 2 })
  expect(plan.move).toMatchObject({ anchor: 1, bar: 4 })
  expect(plan.description).toContain('1곳 지우기')
  const accept = target.prepare(plan.change)
  expect(target.current).toBe(before)
  accept()
  const result = open(target.current.bytes)
  const bars = result.current.score.masterBars
  expect(bars.map(bar => bar.section?.marker)).toEqual(['Z', 'B', undefined, 'B', undefined, undefined, 'Z'])
  expect(bars[3].section.text).toBe('후렴 <A> & 끝')
  expect(result.current.score.tracks[0].staves[0].bars.map(bar =>
    bar.voices[0].beats[0].notes.map(n => n.realValue))).toEqual([[40], [64], [], [64], [], [40], [40]])
  for (const bar of [1, 3]) {
    expect(time(result, bar)).toEqual({ bpm: '80', linear: true, unit: '2' })
    expect(time(result, bar + 1, 0.5)).toEqual({ bpm: '64', linear: false, unit: '3' })
  }
  expect(time(result, 5).bpm).toBe('130')
  expect(time(result, 5, 0.5).bpm).toBe('140')
  const events = heard(result)
  const tempoAtBar = bar => events.findLast(p => p.tick <= bar * 3840).value
  for (const [bar, bpm] of [[0, 110], [1, 80], [1.5, 100], [2, 120], [2.5, 96], [3, 80], [4.5, 96], [5, 130], [5.5, 140]])
    expect(tempoAtBar(bar)).toBeCloseTo(bpm, 2)
  target.undo()
  expect(target.current.bytes).toEqual(before.bytes)
  target.redo()
  expect(target.current.bytes).toEqual(result.current.bytes)
})

it('carries an earlier steady tempo into the first bar, preserves an existing endpoint and honors both opt-outs', () => {
  const source = guitar(':1 r | 0.1')
  tempo(source, 0, 55, false, '4')
  source.edit(setMeasure(at(1), { label: 'F', section: 'Finale' }))
  const text = send(source, at(1))
  const target = guitar(':1 r | r | r')
  tempo(target, 0, 90)
  tempo(target, 2, 80)
  target.edit(setMeasure(at(1), { label: 'I', section: 'Intro' }))
  const before = target.current
  const apply = options => target.edit(receive(target, text, 1, options).change)
  apply({ sections: false })
  expect(time(target, 1)).toEqual({ bpm: '55', unit: '4', linear: false })
  expect(time(target, 2).bpm).toBe('80')
  expect(target.current.score.masterBars[1].section.text).toBe('Intro')
  target.undo()
  apply({ tempo: false })
  expect(time(target, 1).bpm).toBe('')
  expect(target.current.score.masterBars[1].section.text).toBe('Finale')
  target.undo()
  expect(target.current.bytes).toEqual(before.bytes)
  const plain = writeParts(source.current, at(1), [0], deps)
  expect(() => receive(target, plain)).toThrow(/보낸 쪽/)
  expect(plain).not.toContain('Finale')
})

it('refuses a ramp cut at either edge and refuses a destination that would change surrounding music', () => {
  const source = guitar(':1 0.1 | r | r')
  tempo(source, 0, 85, true)
  tempo(source, 2, 100)
  expect(() => send(source, at(0))).toThrow(/변화/)
  expect(() => send(source, at(2, 1))).toThrow(/변화/)
  const text = send(source, at(2))
  const before = source.current
  expect(() => receive(source, text, 1)).toThrow(/변화/)
  expect(() => receive(source, text, 0)).toThrow(/변화/)
  for (const times of [0, 0.5, 100, 4, NaN]) expect(() => receive(source, text, 0, { times })).toThrow()
  expect(source.current).toBe(before)
  const short = guitar('\\ts 3 4 :1 r')
  expect(() => receive(short, text)).toThrow(/박자표/)
  expect(short.canUndo).toBe(false)
})

it('checks expanded master text against the reader limit before allocating copies', () => {
  const source = guitar(':1 0.1'), target = guitar(':1 r | r')
  source.edit(setMeasure(at(0), { label: 'A', section: '가'.repeat(80) }))
  const text = send(source)
  class SmallSettings extends engine.Settings {
    constructor() { super(); this.importer.maxDecodingBufferSize = 400 }
  }
  const limited = { ...deps, engine: { ...engine, Settings: SmallSettings } }
  const before = target.current
  expect(() => readPassage(text, target.current, at(0), limited,
    () => ({ targets: [0], times: 2, sections: true }))).toThrow(/크기 한도/)
  expect(target.current).toBe(before)
})

it('checks embedded master data even if the destination will only take the notes', () => {
  const editor = guitar(':1 0.1')
  editor.edit(setMeasure(at(0), { label: 'A', section: 'Intro' }))
  tempo(editor, 0, 96)
  const valid = send(editor)
  for (const change of [
    d => { d.version = 2 }, d => { d.sections = [] }, d => { d.sections[0].extra = 3 },
    d => { d.sections[0].label = '\u0000' }, d => { d.tempo[0].duration = -1 },
    d => { d.tempo[0].points[0].position = 0.5 }, d => { d.tempo[0].points[0].bpm = 0 },
    d => { d.tempo[0].points[0].linear = true }, d => { d.tempo[0].points[0].unit = '99' },
    d => { d.tempo[0].points.push({ ...d.tempo[0].points[0], position: 0.000001 }) },
    d => { d.tempo[0].points[0].xml = 'bad' },
  ]) {
    const data = JSON.parse(valid)
    change(data)
    expect(() => passageData(JSON.stringify(data))).toThrow()
  }
})
