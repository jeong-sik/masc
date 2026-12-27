// @vitest-environment jsdom
import { expect, it, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern, tempoEvent } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter as q } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { writtenMusic } from '../../../../tools/alphatex/studio-web/gp-composition.mjs'
import {
  passagePattern, passagePerformance, writtenNote, writtenPassage, writtenTransition,
} from '../../../../tools/alphatex/studio-web/gp-composition-audition.mjs'
import { setAutomation, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'
import { field, gpPlace } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const deps = { engine, zip }
const open = body => openGpArchive(String.raw`\track "First" \instrument 25 ` + body, deps)
const span = (bar, beat, anchor = bar, anchorBeat = beat) =>
  ({ track: 0, staff: 0, voice: 0, note: 0, bar, beat, anchor, anchorBeat })
const heard = bytes => midiSourcePattern(importMidiSource(bytes))
const attacks = played => played.notes.map(n => [n.start, n.pitch])
const program = played => played.events.find(event => event.kind === 'channel' && (event.bytes[0] & 0xf0) === 0xc0).bytes[1]

it('uses only the selected swung attack for A and the active part and tempo for single notes', async () => {
  const archive = open(String.raw`:8 r 0.4 :4 r r r | :4 0.4 r r r
    \track "Chosen" \instrument 25 :8 0.1 0.2 :4 r r r | :8 r 0.1 :4 r r r`)
  const pos = { ...span(0, 1), track: 1 }
  archive.edit(setMeasure(pos, { feel: 'Scottish8th' }))
  archive.edit(setMeasure(span(1, 0), { feel: 'Triplet8th' }))
  archive.edit(setTrack(span(0, 0), { program: 31 }))
  archive.edit(setAutomation(pos, 'Tempo', 0, 120, false, '2'))
  // The tempo changes between the performed attack (240) and printed
  // eighth (480). Both tempo marks must be heard in the note preview.
  archive.edit(setAutomation(pos, 'Tempo', 3 / 32, 60, false, '2'))
  const { current } = archive, before = current.bytes.slice()
  const render = vi.spyOn(archive, 'performance')
  const music = writtenMusic(current), state = music.state(pos)
  expect(state.range).toEqual({ firstBar: 1, lastBar: 1, startTick: q / 2, endTick: q })
  expect(state.editRange).toMatchObject({ startTick: 0, endTick: 4 * q })
  expect(state.nextTick).toBe(4 * q)
  expect(render).not.toHaveBeenCalled()
  const passage = heard(await writtenPassage(archive, pos))
  expect(attacks(passage)).toEqual([[0, 59]])
  expect(passage.ticks).toBe(3 * q / 4)
  const note = async tick => heard(await writtenNote(current, pos, { pitch: 66, tick }, state, archive))
  const here = await note(state.tick)
  expect(here.notes).toMatchObject([{ start: 0, pitch: 66, duration: passage.ticks }])
  expect(program(here)).toBe(25)
  expect(here.events.map(tempoEvent).filter(Boolean).map(t => [t.tick, t.value])).toEqual([[0, 120], [120, 60]])
  await expect(note(state.range.endTick)).rejects.toThrow()
  expect(() => music.insert(pos, { pitch: 66, tick: state.range.endTick })).toThrow()
  const next = await note(state.nextTick)
  expect(next.notes).toMatchObject([{ start: 0, pitch: 66, duration: 2 * q / 3 }])
  expect(render).toHaveBeenCalledTimes(1)
  const plan = music.insert(pos, { pitch: 66, string: 1, tick: state.nextTick })
  const leadIn = heard(await writtenTransition(current, pos, plan, deps))
  expect(attacks(leadIn)).toEqual([[0, 64], [q / 4, 59], [4 * q, 66]])
  expect(leadIn.ticks).toBe(4 * q + next.ticks)
  expect(archive.current).toBe(current)
  expect(current.bytes).toEqual(before)
})

it('keeps the pickup, a tie over the barline and the same two endpoints on a reverse drag', async () => {
  const archive = open(String.raw`\ac :8 0.1 0.2 | :8 0.2 r 0.3 r :2 r`)
  archive.edit(tieForward(span(0, 1)))
  const music = writtenMusic(archive.current)
  for (const pos of [span(0, 1, 1, 1), span(1, 1, 0, 1)]) {
    expect(music.state(pos).range).toEqual({ firstBar: 1, lastBar: 2, startTick: q / 2, endTick: 2 * q })
    const clip = heard(await writtenPassage(archive, pos))
    expect(clip.ticks).toBe(3 * q / 2)
    expect(clip.notes).toMatchObject([{ start: 0, pitch: 59, duration: q }])
  }
  const continuation = heard(await writtenPassage(archive, span(1, 0)))
  expect(continuation.notes).toMatchObject([{ start: 0, pitch: 59, duration: q / 2 }])
})

it('accepts an omitted same-bar anchor but rejects a missing or invalid beat at either end', async () => {
  const archive = open(':4 r 0.1 0.2 r')
  const music = writtenMusic(archive.current)
  const pos = { ...span(0, 1, 0, 2), anchor: undefined }
  const reversed = span(0, 2, 0, 1)
  const state = music.state(pos)
  expect(state.range).toEqual({ firstBar: 1, lastBar: 1, startTick: q, endTick: 3 * q })
  expect(music.state(reversed).selectionKey).toBe(state.selectionKey)
  expect(attacks(heard(await writtenPassage(archive, pos)))).toEqual([[0, 64], [q, 59]])
  for (const change of [{ beat: undefined }, { anchorBeat: 7 }, { beat: -1 }, { anchorBeat: '1' }]) {
    const invalid = { ...pos, ...change }
    expect(() => music.state(invalid)).toThrow()
    await expect(writtenPassage(archive, invalid)).rejects.toThrow()
  }
})

it('requires a principal beat for written harmony while audition can isolate the grace time', async () => {
  const archive = open(':4 0.1{gr} 0.2 r r r')
  const music = writtenMusic(archive.current)
  const grace = span(0, 0), withMain = span(0, 1, 0, 0), main = span(0, 1)
  expect(() => music.state(grace)).toThrow()
  const selected = music.state(withMain), single = music.state(main)
  expect(selected.range).toEqual(single.range)
  expect(selected.selectionKey).not.toBe(single.selectionKey)
  await expect(writtenNote(archive.current, main, { pitch: 66, tick: 0 }, selected, archive)).rejects.toThrow()
  const leading = heard(await writtenPassage(archive, grace))
  expect(leading.ticks).toBeGreaterThan(0)
  expect(attacks(leading)).toEqual([[0, 64]])
  const both = heard(await writtenPassage(archive, withMain))
  expect(both.ticks).toBe(leading.ticks + q)
  expect(attacks(both)).toEqual([[0, 64], [leading.ticks, 59]])
  const only = heard(await writtenPassage(archive, main))
  expect(only.ticks).toBe(q)
  expect(attacks(only)).toEqual([[0, 59]])
})

it('places the proposed note after the whole final bar without filling or overwriting its unselected tail', async () => {
  const archive = open(':4 r 0.2 r 0.3')
  const { current } = archive, pos = span(0, 1)
  const music = writtenMusic(current), state = music.state(pos)
  expect(state.range.endTick).toBe(2 * q)
  expect(state.nextBar).toBeNull()
  expect(state.nextTick).toBe(4 * q)
  const note = { tick: state.nextTick, pitch: 66, string: 1 }
  const plan = music.insert(pos, note)
  const isolated = heard(await writtenNote(current, pos, note, state, archive))
  expect(isolated.notes).toMatchObject([{ start: 0, pitch: 66, duration: q }])
  const transition = heard(await writtenTransition(current, pos, plan, deps))
  expect(attacks(transition)).toEqual([[q, 59], [3 * q, 55], [4 * q, 66]])
  expect(transition.ticks).toBe(5 * q)
  expect(archive.canUndo).toBe(false)
  expect(archive.current).toBe(current)
  archive.edit(plan.change)
  const reopened = openGpArchive(archive.current.bytes, deps)
  expect(attacks(heard(reopened.performance().bytes))).toEqual(attacks(transition))
  archive.undo()
  expect(archive.current.bytes).toEqual(current.bytes)
})

it('matches the first writable value of a 5/8 whole rest in note and lead-in previews', async () => {
  const archive = open(String.raw`\ts 5 8 :4 r r :8 0.2 | :1 r`)
  const { current } = archive, pos = span(0, 2)
  const music = writtenMusic(current), state = music.state(pos)
  const note = { tick: state.nextTick, pitch: 66, string: 1 }
  expect(state.nextTick).toBe(5 * q / 2)
  const proposed = heard(await writtenNote(current, pos, note, state, archive))
  expect(proposed.ticks).toBe(2 * q)
  const connected = heard(await writtenTransition(current, pos, music.insert(pos, note), deps))
  expect(connected.ticks).toBe(state.nextTick + proposed.ticks)
  expect(attacks(connected)).toEqual([[2 * q, 59], [state.nextTick, 66]])
  expect(archive.current).toBe(current)
})

it('hears the original of a simile for its full measure and refuses unrelated hidden beats', async () => {
  const archive = open(':4 r r 0.2 r | :4 0.1 r r r')
  const pos = span(1, 0)
  archive.edit((tree, score) => { field(gpPlace(tree, score, pos, 'bar').measure, 'SimileMark', 'Simple') })
  const music = writtenMusic(archive.current)
  expect(music.state(pos).range).toMatchObject({ startTick: 4 * q, endTick: 8 * q })
  const clip = heard(await writtenPassage(archive, pos))
  expect(clip.ticks).toBe(4 * q)
  expect(attacks(clip)).toEqual([[2 * q, 59]])
  expect(() => music.state(span(1, 1))).toThrow()
  await expect(writtenPassage(archive, span(1, 1))).rejects.toThrow()
})

it('shares one active part for A and similarity without leaking a different selection or revision', async () => {
  const archive = open(String.raw`:4 0.1 r r r \track "Other" \instrument 25 :4 0.2 r r r`)
  const { current } = archive, first = span(0, 0), other = { ...first, track: 1 }
  const state = writtenMusic(current).state(first)
  const render = vi.spyOn(archive, 'performance')
  const played = passagePerformance(archive, first), pattern = passagePattern(archive, first)
  expect(passagePattern(archive, span(0, 1))).toBe(pattern)
  expect(attacks(pattern)).toEqual([[0, 64]])
  expect(passagePerformance(archive, first)).toBe(played)
  expect(render).toHaveBeenCalledTimes(1)
  await expect(writtenNote(current, span(0, 2), { tick: 0, pitch: 65 }, state, archive)).rejects.toThrow()
  expect(attacks(heard(await writtenPassage(archive, other)))).toEqual([[0, 59]])
  expect(render).toHaveBeenCalledTimes(2)
  archive.edit(setTrack(other, { program: 31 }))
  const updated = writtenMusic(archive.current).state(other)
  const clip = heard(await writtenNote(archive.current, other, { tick: 0, pitch: 65 }, updated, archive))
  expect(program(clip)).toBe(31)
  expect(render).toHaveBeenCalledTimes(3)
  await expect(writtenNote(current, first, { tick: 0, pitch: 65 }, state, archive)).rejects.toThrow()
})
