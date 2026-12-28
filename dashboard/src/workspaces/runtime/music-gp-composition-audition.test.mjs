// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern, tempoEvent } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter as q } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { writtenMusic } from '../../../../tools/alphatex/studio-web/gp-composition.mjs'
import { writtenNote, writtenPassage, writtenTransition } from '../../../../tools/alphatex/studio-web/gp-composition-audition.mjs'
import { setAutomation, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'

const deps = { engine, zip }
const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const second = { ...at, bar: 1 }
const guitar = source => openGpArchive(String.raw`\track "Lead" \instrument 25 ` + source, deps)
const heard = bytes => midiSourcePattern(importMidiSource(bytes))
const attacks = clip => clip.notes.map(n => [n.start, n.pitch])
const channels = clip => clip.events.filter(e => e.kind === 'channel').map(e => e.bytes)
function idea(current, pos = at) {
  const music = writtenMusic(current)
  return music.insert(pos, { pitch: 66, string: 1, tick: music.state(pos).nextTick })
}

it('auditions one note at the written tempo and duration with the active program and channel strip', async () => {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString(String.raw`\track "Lead" \instrument 25 :8 0.1 r r r r r r r | :4 0.1 r r r`, new engine.Settings())
  const score = input.readScore()
  const beat = score.tracks[0].staves[0].bars[1].voices[0].beats[0]
  beat.automations.push(engine.model.Automation.buildInstrumentAutomation(false, 0, 48))
  const archive = openGpArchive(new engine.exporter.Gp7Exporter().export(score), deps)
  archive.edit(setTrack(at, { program: 27, volume: 12, balance: 4 }))
  archive.edit(setAutomation(at, 'Tempo', 0, 75))
  archive.edit(setAutomation(second, 'Tempo', 0, 120))
  const { current } = archive, state = writtenMusic(current).state(at)
  const here = heard(await writtenNote(current, at, { pitch: 67, tick: 0 }, state, archive))
  expect(here.notes).toMatchObject([{ pitch: 67, start: 0, duration: q / 2, velocity: 96 }])
  expect(here.events.map(tempoEvent).find(Boolean).micros).toBe(800000)
  expect(channels(here)).toEqual(expect.arrayContaining([[0xc0, 27], [0xb0, 7, 96], [0xb0, 10, 32]]))
  const next = heard(await writtenNote(current, at, { pitch: 66, tick: state.nextTick }, state, archive))
  expect(next.notes).toMatchObject([{ pitch: 66, start: 0, duration: q }])
  expect(next.events.map(tempoEvent).find(Boolean).micros).toBe(500000)
  expect(channels(next)).toContainEqual([0xc0, 48])
  expect(archive.current).toBe(current)
})

it('uses just the chosen part and first pass through a backwards selection', async () => {
  const archive = guitar(String.raw`:4 0.1 r r r | :4 r r r r
    \track "Other" \instrument 25 :4 r r r r | :4 2.1 r r r`)
  archive.edit(setMeasure(at, { start: true }))
  archive.edit(setMeasure(second, { times: 2 }))
  expect(archive.performance().bars.map(row => row.index)).toEqual([0, 1, 0, 1])
  const passage = heard(await writtenPassage(archive, { ...at, track: 1, anchor: 1 }))
  expect(passage.ticks).toBe(8 * q)
  expect(attacks(passage)).toEqual([[4 * q, 66]])
  const end = heard(await writtenPassage(archive, { ...second, track: 1 }))
  expect(end.ticks).toBe(4 * q)
  expect(attacks(end)).toEqual([[0, 66]])
})

it('rebases a note tied from the pickup into the selected bar', async () => {
  const archive = guitar(String.raw`\ac :4 0.1 | :4 0.1 r r r`)
  archive.edit(tieForward(at))
  const clip = heard(await writtenPassage(archive, second))
  expect(clip.notes).toMatchObject([{ pitch: 64, start: 0, duration: q }])
  expect(clip.ticks).toBe(4 * q)
})

it('ends with the first swung beat, leaving the next attack and the live redo chain alone', async () => {
  const archive = guitar(':4 0.1 r r r | :8 r 0.1 r r r r r r')
  archive.edit(setMeasure(second, { feel: 'Triplet8th' }))
  archive.edit(setTrack(at, { program: 31 }))
  archive.undo()
  const { current } = archive, original = current.bytes.slice()
  const clip = heard(await writtenTransition(current, at, idea(current), deps))
  expect(attacks(clip)).toEqual([[0, 64], [4 * q, 66]])
  expect(clip.ticks).toBe(4 * q + 2 * q / 3)
  expect(archive.current).toBe(current)
  expect(current.bytes).toEqual(original)
  expect(archive.canRedo).toBe(true)
  archive.redo()
  expect(archive.current.score.tracks[0].playbackInfo.program).toBe(31)
  expect(attacks(heard(archive.performance().bytes))).toEqual([[0, 64], [4 * q + 2 * q / 3, 64]])
})

it('previews a new final measure without saving it and lets the same edit be applied once', async () => {
  const archive = guitar(':4 0.1 r r r')
  const { current } = archive, plan = idea(current)
  const clip = heard(await writtenTransition(current, at, plan, deps))
  expect(clip.ticks).toBe(5 * q)
  expect(attacks(clip)).toEqual([[0, 64], [4 * q, 66]])
  expect(archive.current).toBe(current)
  expect(current.score.masterBars).toHaveLength(1)
  expect(archive.dirty).toBe(false)
  expect(archive.canUndo).toBe(false)
  archive.edit(plan.change)
  const opened = openGpArchive(archive.current.bytes, deps)
  expect(opened.current.score.masterBars).toHaveLength(2)
  expect(attacks(heard(opened.performance().bytes))).toEqual(attacks(clip))
  archive.undo()
  expect(archive.current.score.masterBars).toHaveLength(1)
})

it('uses the last selected measure and the visit that actually leads into the candidate', async () => {
  const archive = guitar(':1 r | :4 0.1 r r r | :4 r r r r')
  archive.edit(setMeasure(at, { start: true }))
  archive.edit(setMeasure(second, { times: 2 }))
  const pos = { ...at, anchor: 1 }
  const { current } = archive
  const clip = heard(await writtenTransition(current, pos, idea(current, pos), deps))
  expect(clip.ticks).toBe(5 * q)
  expect(attacks(clip)).toEqual([[0, 64], [4 * q, 66]])

  archive.edit(setMeasure(second, { endings: '1' }))
  archive.edit(setMeasure({ ...at, bar: 2 }, { endings: '2' }))
  expect(archive.performance().bars.map(row => row.index)).toEqual([0, 1, 0, 2])
  const split = archive.current
  await expect(writtenTransition(split, pos, idea(split, pos), deps)).rejects.toThrow()
  await expect(writtenPassage(archive, { ...second, anchor: 2 })).rejects.toThrow()
  expect(archive.current).toBe(split)
})

it('sounds a proposed chord tone together with the existing note and leaves the source alone', async () => {
  const archive = guitar(':4 r r r r | :4 0.2 r r r')
  const { current } = archive
  const clip = heard(await writtenTransition(current, at, idea(current), deps))
  expect(attacks(clip).sort((a, b) => a[1] - b[1])).toEqual([[4 * q, 59], [4 * q, 66]])
  expect(attacks(heard(archive.performance().bytes))).toEqual([[4 * q, 59]])
  expect(archive.canUndo).toBe(false)
})

it('keeps percussion available as a passage without previewing a pitched suggestion on it', async () => {
  const archive = openGpArchive(String.raw`\track "Kit" \instrument percussion :4 38 r r r`, deps)
  const { current } = archive, state = writtenMusic(current).state(at)
  await expect(writtenNote(current, at, { pitch: 66, tick: 0 }, state, archive)).rejects.toThrow()
  const clip = heard(await writtenPassage(archive, at))
  expect(clip.notes).toMatchObject([{ start: 0, channel: 9, pitch: 38 }])
})

it('rejects a displaced candidate, invalid note, changed selection and stale archive without an edit', async () => {
  const archive = guitar(':4 0.1 r r r | :4 r r r r')
  const { current } = archive, plan = idea(current), state = writtenMusic(current).state(at)
  const proposed = { tick: plan.tick, pitch: plan.pitch }
  for (const invalid of [{ pitch: 128 }, { tick: q }, { tick: plan.tick + 1 }, { tick: -1 }])
    await expect(writtenNote(current, at, { ...proposed, ...invalid }, state, archive)).rejects.toThrow()
  await expect(writtenNote(current, second, proposed, state, archive)).rejects.toThrow()
  await expect(writtenPassage(archive, { ...at, anchor: 2 })).rejects.toThrow()
  for (const invalid of [{ pitch: 67 }, { tick: 0 }, { move: at }, { change() {} }])
    await expect(writtenTransition(current, at, { ...plan, ...invalid }, deps)).rejects.toThrow()
  expect(archive.current).toBe(current)
  expect(archive.canUndo).toBe(false)
  const other = openGpArchive(current.bytes, deps)
  archive.edit(setTrack(at, { volume: 12 }))
  for (const changed of [archive.current, other.current]) {
    await expect(writtenNote(changed, at, proposed, state, archive)).rejects.toThrow()
    await expect(writtenTransition(changed, at, plan, deps)).rejects.toThrow()
  }
  expect(other.canUndo).toBe(false)
  archive.undo()
  expect(archive.canUndo).toBe(false)
})
