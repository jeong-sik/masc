// What alphaTab plays for a score, as a Standard MIDI File.
//
// alphaTab bends every note by itself and gives each track channels of its own.
// A MIDI file bends a whole channel, and a port has sixteen of them. So notes
// share a channel here only while one bend is right for all of them, and a
// score that needs more channels goes on to the next port.
import * as alphaTab from '@coderline/alphatab'
import { readScore } from './engine.mjs'
import { meterBytes, midiSourceFromTracks, tempoBytes } from './midi-source.mjs'

const ticksPerQuarter = 960
const drumChannel = 9
const melodicChannels = [0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 15]
const wheelCenter = 8192
const wheelMax = 16383
// alphaTab sets every channel to a bend range of sixteen semitones.
const wheelPerSemitone = wheelCenter / 16
// A released note still rings, and would bend with the next note on its
// channel. A channel rests this long before another bent note takes it. Most
// players know only the first port, so the rest shortens before a score takes
// a second one.
const restTicks = [960, 480, 240, 120, 0]

const type = { off: 0x80, on: 0x90, control: 0xb0, program: 0xc0, bend: 0xe0 }
// At one tick a note ends before its channel changes for the next note.
const order = [type.off, type.control, type.program, type.bend, type.on]
const meta = (tick, type, data) => ({ tick, kind: 'meta', type, data })
const clamp = (value, max) => Math.max(0, Math.min(max, Math.round(value)))

// alphaTab's calls for one score, track by track. It sends a struck note's own
// bends just before the note. Bends that no note follows go on with one that
// sounds already: a tie, or the target of a legato slide.
function performance(score, settings) {
  const tracks = score.tracks.map(() => ({ controls: [], notes: [], held: [], wheels: [] }))
  const conductor = []
  let shift = 0, end = 0, bends = [], wheel
  // A whammy bar that starts raised is set one tick before its note.
  const at = tick => Math.max(0, Math.round(tick + shift))
  const hold = bends => { for (const bend of bends) tracks[bend.track].held.push(bend) }
  new alphaTab.midi.MidiFileGenerator(score, settings, {
    addTickShift(ticks) { shift = ticks },
    addTimeSignature(tick, numerator, denominator) { conductor.push(meta(at(tick), 0x58, meterBytes({ numerator, denominator }))) },
    addTempo(tick, bpm) { conductor.push(meta(at(tick), 0x51, tempoBytes(bpm))) },
    addRest() {},
    addNoteBend(track, tick, channel, key, value) {
      wheel = undefined
      bends.push({ track, channel, key, tick: at(tick), value })
    },
    addNote(track, start, length, key, velocity, channel) {
      wheel = undefined
      const on = at(start), own = bend => bend.track === track && bend.channel === channel && bend.key === key && bend.tick >= on
      hold(bends.filter(bend => !own(bend)))
      // A brush longer than its beat gives notes that end before they start.
      tracks[track].notes.push({ channel, key: clamp(key, 127), velocity: clamp(velocity, 127), on,
        off: Math.max(on + 1, at(start + length)), bends: bends.filter(own) })
      bends = []
    },
    // One whammy bar or beat vibrato is an unbroken run of these.
    addBend(track, tick, channel, value) {
      if (!wheel) tracks[track].wheels.push(wheel = { channel, bends: [] })
      wheel.bends.push({ tick: at(tick), value })
    },
    addControlChange(track, tick, channel, controller, value) {
      tracks[track].controls.push({ tick: at(tick), channel, type: type.control, data: [controller, clamp(value, 127)] })
    },
    addProgramChange(track, tick, channel, program) {
      tracks[track].controls.push({ tick: at(tick), channel, type: type.program, data: [program] })
    },
    finishTrack(track, tick) { end = Math.max(end, at(tick)) },
  }).generate()
  hold(bends)
  return { tracks, conductor, end }
}

const bentTo = (note, tick) => note.bends.findLast(bend => bend.tick <= tick)?.value ?? wheelCenter

// The target of a legato slide is not struck. alphaTab bends it by its own key,
// but the note that slid there is what sounds, at exactly that pitch.
function holdBends({ notes, held }) {
  const carriers = new Map()
  for (const { channel, key, tick, value } of held) {
    const id = channel + ' ' + key
    if (!(carriers.get(id)?.note.off >= tick)) {
      const sounding = notes.filter(note => note.channel === channel && note.on < tick && note.off >= tick)
      const note = sounding.findLast(note => note.key === key)
        ?? sounding.findLast(note => note.key + (bentTo(note, tick) - wheelCenter) / wheelPerSemitone === key)
      if (!note) continue
      carriers.set(id, { note, offset: (key - note.key) * wheelPerSemitone })
    }
    const { note, offset } = carriers.get(id)
    note.bends.push({ tick, value: value + offset })
  }
}

// The pitch wheel a note hears while it sounds, as [tick, value] steps; none
// for a note that never leaves its own pitch. Equal text is an equal bend.
function wheelSteps(note, wheels) {
  const bars = wheels.filter(({ channel, bends }) => channel === note.channel && bends[0].tick <= note.off && bends.at(-1).tick > note.on)
    .flatMap(wheel => wheel.bends).sort((a, b) => a.tick - b.tick)
  let { bends } = note
  // The first value of a whammy bar comes twice, for the note and for the bar.
  if (bends.length === 1 && bends[0].value === bentTo({ bends: bars }, note.on)) bends = []
  const steps = [[note.on, wheelCenter]]
  let own = wheelCenter, bar = wheelCenter
  for (const { tick, value, isBar } of [...bends, ...bars.map(bend => ({ ...bend, isBar: true }))].sort((a, b) => a.tick - b.tick)) {
    if (tick > note.off) break
    if (isBar) bar = value
    else own = value
    const step = [Math.max(tick, note.on), clamp(own + bar - wheelCenter, wheelMax)]
    if (step[0] === steps.at(-1)[0]) steps[steps.length - 1] = step
    else if (step[1] !== steps.at(-1)[1]) steps.push(step)
  }
  return steps.every(([, value]) => value === wheelCenter) ? { steps: [], text: '' } : { steps, text: JSON.stringify(steps) }
}

// The channels one track's notes need. Unbent notes share one, except two of
// one key at a time; bent notes share one only as a chord bent as a whole.
function channelsFor(notes, rest) {
  const lanes = [{ bent: false, notes: [], sounding: [] }]
  for (const note of notes) {
    const bent = note.wheel.text !== '', pause = bent ? rest : 0
    const shares = other => other.off + pause <= note.on
      || other.key !== note.key && other.wheel.text === note.wheel.text
    let lane = lanes.find(lane => lane.bent === bent && lane.sounding.every(shares))
    if (!lane) lanes.push(lane = { bent, notes: [], sounding: [] })
    lane.sounding = [...lane.sounding.filter(other => other.off + pause > note.on), note]
    lane.notes.push(note)
  }
  return lanes.sort((a, b) => a.bent - b.bent).map(lane => lane.notes)
}

// A track stays on one port when its channels fit on one.
function takeChannels(ports, count) {
  let port = ports.find(port => port.free.length >= Math.min(count, melodicChannels.length))
  if (!port) ports.push(port = { number: ports.length, free: [...melodicChannels] })
  const taken = port.free.splice(0, count).map(channel => ({ port: port.number, channel }))
  return taken.length === count ? taken : [...taken, ...takeChannels(ports, count - taken.length)]
}

function trackEvents({ controls, lanes, routes }) {
  const events = []
  const put = (tick, type, { port, channel }, data) => events.push({ tick, type, port, bytes: [type | channel, ...data] })
  // alphaTab sets the two channels of a track alike.
  const settings = controls.filter(control => control.channel === controls[0].channel)
  for (const [index, notes] of lanes.entries()) {
    const route = routes[index]
    for (const { tick, type, data } of settings) put(tick, type, route, data)
    let written
    for (const { on, off, key, velocity, wheel } of notes) {
      if (wheel.text !== written) for (const [tick, value] of wheel.steps) put(tick, type.bend, route, [value & 127, value >> 7])
      written = wheel.text
      put(on, type.on, route, [key, velocity])
      put(off, type.off, route, [key, 0])
    }
  }
  events.sort((a, b) => a.tick - b.tick || order.indexOf(a.type) - order.indexOf(b.type))
  let port = 0
  return events.flatMap(({ tick, port: next, bytes }) => {
    const event = { tick, kind: 'channel', bytes }
    if (next === port) return [event]
    port = next
    return [meta(tick, 0x21, [port]), event]
  })
}

function selected(tracks, count) {
  if (tracks === undefined) return () => true
  if (!Array.isArray(tracks) || tracks.length === 0 || tracks.some(index => !Number.isInteger(index) || index < 0 || index >= count)) {
    throw new Error('audio track selection must contain existing score track indices')
  }
  return index => tracks.includes(index)
}

// The MIDI source document of a score, alphaTex or a Guitar Pro file. `tracks`
// keeps only those tracks' notes: the whole score is still played through, as a
// pickup or a grace note of one part moves the others.
export function scoreMidi(source, { tracks, notation } = {}) {
  const { score, settings } = readScore(source)
  const sounds = selected(tracks, score.tracks.length)
  const played = performance(score, settings)
  const parts = played.tracks.map((track, index) => {
    const drums = score.tracks[index].staves.some(staff => staff.isPercussion)
    if (!drums) holdBends(track)
    const notes = sounds(index) ? track.notes.toSorted((a, b) => a.on - b.on) : []
    for (const note of notes) note.wheel = drums ? { steps: [], text: '' } : wheelSteps(note, track.wheels)
    // alphaTab gives a drum track kit 0, then its first beat the default guitar.
    const controls = drums ? track.controls.filter(({ type: kind, data }) => kind !== type.program || data[0] === 0) : track.controls
    return { drums, notes, controls }
  })
  const lanesWith = rest => parts.map(part => part.drums ? [part.notes] : channelsFor(part.notes, rest))
  const melodic = lanes => lanes.reduce((sum, lane, index) => sum + (parts[index].drums ? 0 : lane.length), 0)
  let lanes
  for (const rest of restTicks) {
    const fit = lanesWith(rest)
    lanes ??= fit
    if (melodic(fit) <= melodicChannels.length) { lanes = fit; break }
  }
  const ports = []
  const lists = parts.map((part, index) => trackEvents({ controls: part.controls, lanes: lanes[index],
    routes: part.drums ? [{ port: 0, channel: drumChannel }] : takeChannels(ports, lanes[index].length) }))
  lists[0] = [...played.conductor, ...lists[0]].sort((a, b) => a.tick - b.tick)
  const end = parts.flatMap(part => part.notes).reduce((end, note) => Math.max(end, note.off), played.end)
  return midiSourceFromTracks(lists.map((events, index) => {
    const name = score.tracks[index].name
    return [...(name ? [meta(0, 0x03, [...Buffer.from(name)])] : []), ...events, meta(end, 0x2f, [])]
  }), { ppq: ticksPerQuarter, name: score.title || 'Score', notation })
}
