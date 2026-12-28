// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { writtenCapacity } from '../../../../tools/alphatex/studio-web/gp-capacity.mjs'
import { setBeatText, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { rebarVoice } from '../../../../tools/alphatex/studio-web/gp-rebar.mjs'
import { one } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = bar => ({ bar, track: 0, voice: 0, staff: 0, beat: 0, note: 0 })
const open = score => openGpArchive(score, { engine, zip })
const lead = body => open('\\track "Lead" \\instrument 25 ' + body)
const line = (score, bar) => score.tracks[0].staves[0].bars[bar].voices[0].beats
const play = archive => midiSourcePattern(importMidiSource(archive.performance().bytes)).notes
  .map(({ track, start, pitch, duration }) => [track, start, pitch, duration])

it('keeps the longer pickup on another track and a free phrase between two deficient measures', () => {
  const archive = lead(':4 0.1 | :4 1.1 | :8 2.1 3.1 | :4 4.1 ' +
    '\\track "Other" \\instrument 25 :2 0.2 | :1 1.2 | :2 2.2 | :1 3.2')
  archive.edit(setMeasure(at(0), { pickup: true }))
  archive.edit(setMeasure(at(2), { free: true }))
  archive.edit(setBeatText(at(2), 'solo'))
  const before = archive.current, notes = play(archive)
  const timing = score => score.masterBars.map(b => [b.start, b.calculateDuration()])
  archive.edit(rebarVoice(at(0), 0, 3))
  const copy = open(archive.current.bytes), { score } = copy.current
  expect(timing(score)).toEqual(timing(before.score))
  expect(score.masterBars[1].start).toBe(2 * ticksPerQuarter)
  expect(score.masterBars.map(b => writtenCapacity(score, at(b.index)).status))
    .toEqual(['pickup', 'full', 'free', 'full'])
  expect(line(score, 0)).toMatchObject([{ duration: 4 }])
  expect(line(score, 2)).toMatchObject([{ duration: 8, text: 'solo' }, { duration: 8 }])
  expect(line(score, 3)[0].notes[0].fret).toBe(4)
  expect(play(copy)).toEqual(notes)
  archive.undo()
  expect(archive.current.bytes).toEqual(before.bytes)
  archive.redo()
  expect(archive.current.bytes).toEqual(copy.current.bytes)
})

it('extends only the final metered passage and preserves two consecutive free measures', () => {
  const archive = lead(':4 0.1 | :8 1.1 | :4 2.1 | :1 3.1 :4 4.1')
  for (const bar of [1, 2]) archive.edit(setMeasure(at(bar), { free: true }))
  const before = archive.current
  archive.edit(rebarVoice(at(0), 0, 3))
  const { score } = open(archive.current.bytes).current
  expect(score.masterBars.map(b => b.isFreeTime)).toEqual([false, true, true, false, false])
  expect(score.masterBars.map(b => line(score, b.index)[0].notes[0].fret)).toEqual([0, 1, 2, 3, 4])
  expect(line(score, 4).at(-1).isRest).toBe(true)
  archive.undo()
  expect(archive.current.bytes).toEqual(before.bytes)
})

it('preserves the redo branch when a later phrase spills into free time', () => {
  const archive = lead(':4 0.1 | :8 1.1 | :1 2.1 :4 3.1 | :4 4.1')
  for (const bar of [1, 3]) archive.edit(setMeasure(at(bar), { free: true }))
  archive.edit(setBeatText(at(0), 'return'))
  const after = archive.current
  archive.undo()
  const before = archive.current
  expect(() => archive.edit(rebarVoice(at(0), 0, 3))).toThrow(/3마디.*4마디/)
  expect(archive.current).toBe(before)
  expect(archive.canRedo).toBe(true)
  archive.redo()
  expect(archive.current.bytes).toEqual(after.bytes)
})

it.each([0, 1])('refuses links crossing either side of the untouched passage at %i', bar => {
  const archive = lead(':4 0.1 | :4 0.1 | :4 0.1')
  archive.edit(setMeasure(at(1), { free: true }))
  archive.edit(tieForward(at(bar)))
  const before = archive.current
  expect(() => archive.edit(rebarVoice(at(0), 0, 2))).toThrow(/자유 박자.*붙임줄/)
  expect(archive.current).toBe(before)
  const { score } = open(before.bytes).current
  expect(line(score, bar)[0].notes[0].tieDestination).toBe(line(score, bar + 1)[0].notes[0])
})

it('rejects a reopened copy which lost the free-time flag even when the notes match', () => {
  const archive = lead(':4 0.1 | :8 1.1 | :4 2.1')
  archive.edit(setMeasure(at(1), { free: true }))
  const before = archive.current
  expect(() => archive.edit((tree, score, ...context) => {
    const check = rebarVoice(at(0), 0, 2)(tree, score, ...context)
    one(tree.masters[1], 'FreeTime').remove()
    return check
  })).toThrow(/2마디.*자유 박자/)
  expect(archive.current).toBe(before)
})
