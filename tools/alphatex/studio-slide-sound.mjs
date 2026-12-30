// How a slide sounds in a MIDI file. A bend moves a whole channel, so the notes that
// slide leave the channel of their track for one where nothing else sounds.
import { fingersFor } from './studio-web/score-fingering.mjs'
import { linksOf, strokesOf } from './studio-joins.mjs'

const wheelCenter = 8192, wheelMax = 16383
const neck = 24 // semitones
const stepsPerSemitone = 8
const note = { off: 0x80, on: 0x90 }, control = 0xb0, wheel = 0xe0
const parameterControls = new Set([6, 38, 96, 97, 98, 99, 100, 101])

const channelEvent = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
export const setsBend = ([status, controller]) =>
  (status & 0xf0) === wheel || (status & 0xf0) === control && parameterControls.has(controller)
// How far the channel of these notes bends either way. An instrument can have a longer neck than most.
export const bendRangeOf = groups => Math.max(neck, ...groups.flatMap(([{ bends }]) => bends.map(({ end }) => Math.abs(end))))
// The registered parameter of the bend range, its value, and then no parameter,
// so that a later data entry of the file does not change it.
export const bendRangeEvents = (tick, channel, range) => [[101, 0], [100, 0], [6, range], [38, 0], [101, 127], [100, 127]]
  .map(bytes => channelEvent(tick, control | channel, ...bytes))

export function staffStrokes(notes, { instrument, positions }, ppq) {
  const fingers = fingersFor(notes, instrument, new Map(positions.map(({ id, string }) => [id, string])))
  const joins = new Map(positions.flatMap(({ id, join }) => join ? [[id, join]] : []))
  return strokesOf(notes, linksOf(notes, fingers, joins, ppq), ppq)
}

// Notes that start and slide together share a channel. A released note still rings and
// would bend with the next slide, so a channel rests for a quarter in between.
export function slideLanes(strokes, ppq) {
  const together = Map.groupBy(strokes, ({ tick, bends }) => JSON.stringify([tick, bends]))
  const lanes = []
  for (const group of [...together.values()].sort((a, b) => a[0].tick - b[0].tick)) {
    let lane = lanes.find(({ end }) => end + ppq <= group[0].tick)
    if (!lane) lanes.push(lane = { groups: [] })
    lane.groups.push(group)
    lane.end = Math.max(...group.map(({ tick, duration }) => tick + duration))
  }
  return lanes.map(({ groups }) => groups)
}

export function laneEvents(groups, channel, range) {
  const bend = (tick, semitones) => {
    const value = Math.min(wheelMax, wheelCenter + Math.round(semitones / range * wheelCenter))
    return channelEvent(tick, wheel | channel, value & 127, value >> 7)
  }
  // At one tick a note ends before the channel bends for the next one.
  const releases = [], bends = [], attacks = []
  for (const group of groups) {
    bends.push(bend(group[0].tick, 0))
    for (const { from, until, start, end } of group[0].bends) {
      const count = Math.max(1, Math.min(until - from, Math.ceil(Math.abs(end - start) * stepsPerSemitone)))
      for (let i = 1; i <= count; i++) bends.push(bend(Math.round(from + (until - from) * i / count), start + (end - start) * i / count))
    }
    for (const { tick, duration, pitch, velocity } of group) {
      attacks.push(channelEvent(tick, note.on | channel, pitch, velocity))
      releases.push(channelEvent(tick + duration, note.off | channel, pitch, 0))
    }
  }
  return [...releases, ...bends, ...attacks].sort((a, b) => a.tick - b.tick)
}
