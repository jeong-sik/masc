// What alphaTab plays for a score, as a Standard MIDI File.
//
// alphaTab bends every note by itself and gives each track channels of its own.
// A MIDI file bends a whole channel, and a port has sixteen of them. So notes
// share a channel here only while one bend is right for all of them, and a
// score that needs more channels goes on to the next port.
import { midiPortCount, midiSourceFromTracks, tempoBytes } from './midi-source.mjs'
import { performedMeters, performedPedals, ringingUntil, sustainController } from './score-performance-map.mjs'
import { scoreExpression } from './score-expression.mjs'
import { noteWheel, soundNotes, wheelCenter } from './score-note-sound.mjs'
import { drumLanes } from './score-drum-mix.mjs'
import { interpretTrack, shortestNote } from './score-interpretation.mjs'
import { controllers, cueOffset, mixLanes, performedSteps, stripAt, tempoPoints, tempoSteps, writtenBars } from './score-mix.mjs'

export const ticksPerQuarter = 960
const drumChannel = 9
const melodicChannels = [0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 15]
const wheelMax = 16383
// alphaTab counts 512 steps to a semitone and sets every channel to a bend range
// of sixteen of them. A slide can cross a whole neck, so the range here is wider.
const alphaTabSteps = 512
const bendRange = 24
const bendRangeController = 6 // data entry; alphaTab enters nothing else with it
// A released note still rings, and would bend with the next note on its
// channel. A channel rests this long before another bent note takes it. Most
// players know only the first port, so the rest shortens before a score takes
// a second one.
const restTicks = [960, 480, 240, 120, 0]

const type = { off: 0x80, on: 0x90, control: 0xb0, program: 0xc0, bend: 0xe0 }
const bankSelect = [0, 32]
// At one tick a note ends before its channel changes for the next note.
const order = [type.off, type.control, type.program, type.bend, type.on]
const meta = (tick, type, data) => ({ tick, kind: 'meta', type, data })
const clamp = (value, max) => Math.max(0, Math.min(max, Math.round(value)))
const semitones = wheel => (wheel - wheelCenter) / alphaTabSteps

const keyOf = note => note.calculateRealValue(true, true)

// alphaTab's calls for one score, kept by track. A call names a channel and a
// key but not its note, so this follows the generator from note to note, in
// methods the pinned alphaTab keeps private. What moves a string is kept in
// parts, in semitones, that add up: its own bends and slides, the whammy bar,
// beat vibrato.
function performance(alphaTab, score, settings, captureTab, onTickLookup, captureSources) {
  const legatoSlide = alphaTab.model.SlideOutType.Legato
  const isSlideTarget = note => !note.isTieDestination && note.slideOrigin?.slideOutType === legatoSlide

  // A tie or the target of a legato slide is not struck: the note struck before
  // it goes on sounding, as many semitones away as the slides took it.
  function struckNote(note) {
    let slid = 0
    for (;;) {
      if (isSlideTarget(note)) {
        slid += keyOf(note) - keyOf(note.slideOrigin)
        note = note.slideOrigin
      } else if (note.isTieDestination) note = note.tieOrigin
      else return { struck: note, slid }
    }
  }

  const tracks = score.tracks.map(() => ({ controls: [], notes: [], runs: [], rests: [] }))
  const conductor = [], strings = new Map()
  let shift = 0, end = 0, beatNow, noteNow
  const at = tick => Math.max(0, Math.round(tick + shift))

  class Generator extends alphaTab.midi.MidiFileGenerator {
    _generateNonTempoAutomation(beat, change, barStart) {
      const kind = alphaTab.model.AutomationType
      if (change.type === kind.Instrument || change.type === kind.Bank)
        barStart += cueOffset(beat, change) - beat.playbackStart
      super._generateNonTempoAutomation(beat, change, barStart)
    }
    _addProgramChange(track, tick, channel, program) {
      // Source channels can be shared by tracks that get separate output channels.
      this._handler.addProgramChange(track.index, tick, channel, program)
    }
    _generateBeat(beat, ...args) {
      beatNow = { beat, hasBar: beat.hasWhammyBar, run: { moves: [] }, strings: [] }
      super._generateBeat(beat, ...args)
      for (const moves of beatNow.strings) moves.push(...beatNow.run.moves)
    }
    _generateNote(note, beatStart, beatDuration, tempo, ...args) {
      const { struck, slid } = struckNote(note), start = at(beatStart), { beat } = note
      if (struck === note) strings.set(note, [])
      const moves = strings.get(struck) ?? []
      beatNow.strings.push(moves)
      // alphaTab leaves out a slide from a note with a bend or a whammy bar.
      if (isSlideTarget(note)) moves.push({ tick: start, part: 'own', bend: slid })
      noteNow = { moves, start, slid, isBarFirst: !note.hasBend && beat.hasWhammyBar }
      if (captureSources) noteNow.source = note
      if (captureTab && note.string > 0) noteNow.position = { string: note.string, fret: note.fret }
      super._generateNote(note, beatStart, beatDuration, tempo, ...args)
      // alphaTab moves the bar along with the first note of a beat, but not where
      // that note has a bend, a trill or tremolo picking.
      if (beat.hasWhammyBar && note.index === 0 && !beatNow.run.moves.length) {
        this._generateWhammy(beat, beatStart, { noteOnly: beatDuration }, beat.voice.bar.staff.track.playbackInfo.secondaryChannel, tempo)
      }
      noteNow = undefined
    }
  }
  const generator = new Generator(score, settings, {
    addTickShift(ticks) { shift = ticks },
    // Emit signatures after the generator has resolved the actual visits.
    addTimeSignature() {},
    // The Studio click is played on the transport and export clocks,
    // separate from the ordinary MIDI notes of the selected instruments.
    addMetronome() {},
    addTempo(tick, bpm) { conductor.push(meta(at(tick), 0x51, tempoBytes(bpm))) },
    addRest(track, tick) {
      if (captureSources) tracks[track].rests.push({ tick: at(tick), beat: beatNow.beat })
    },
    // alphaTab raises a bend or the bar one tick before its beat, where the last
    // note still sounds. Here it starts with the beat.
    addNoteBend(track, tick, channel, key, value) {
      const { moves, start, slid, isBarFirst } = noteNow, bend = semitones(value)
      // Under a whammy bar, a note's first bend is the first value of the bar.
      if (isBarFirst) moves.push({ tick: start, part: 'bar', bend })
      else moves.push({ tick: Math.max(at(tick), start), part: 'own', bend: bend + slid })
      noteNow.isBarFirst = false
    },
    addBend(track, tick, channel, value) {
      const { hasBar, run } = beatNow, from = Math.max(at(tick), noteNow?.start ?? 0)
      if (!run.moves.length) {
        tracks[track].runs.push(Object.assign(run, { channel }))
        // Beat vibrato is made with the bar as well, and starts from its rest.
        if (!hasBar) run.moves.push({ tick: from, part: 'bar', bend: 0 })
      }
      run.moves.push({ tick: from, part: noteNow ? 'bar' : 'beat', bend: semitones(value) })
    },
    addNote(track, start, length, key, velocity, channel) {
      const on = at(start)
      if (captureSources && beatNow?.beat.deadSlapped && !beatNow.stopped) {
        tracks[track].rests.push({ tick: on, beat: beatNow.beat })
        beatNow.stopped = true
      }
      // A tremolo or a trill strikes the target of a slide, at the target's key.
      tracks[track].notes.push({ channel, key: clamp(key, 127), velocity: clamp(velocity, 127), on,
        ...(captureSources && noteNow && { source: noteNow.source, strike: noteNow }),
        ...(noteNow?.position && { position: noteNow.position }),
        off: Math.max(on + shortestNote, at(start + length)), moves: noteNow?.moves ?? [], slid: noteNow?.slid ?? 0 })
    },
    addControlChange(track, tick, channel, controller, value) {
      const setting = controller === bendRangeController ? bendRange : clamp(value, 127)
      tracks[track].controls.push({ tick: at(tick), channel, type: type.control, data: [controller, setting] })
    },
    addProgramChange(track, tick, channel, program) {
      tracks[track].controls.push({ tick: at(tick), channel, type: type.program, data: [program] })
    },
    finishTrack(track, tick) { end = Math.max(end, at(tick)) },
  })
  generator.generate()
  onTickLookup?.(generator.tickLookup, shift)
  // Grace notes before the first beat sound in the first bar.
  const bars = generator.tickLookup.masterBars.map((bar, index) =>
    ({ tick: index ? at(bar.start) : 0, end: at(bar.end), index: bar.masterBar.index }))
  for (const meter of performedMeters(score.masterBars, bars, ticksPerQuarter)) conductor.push(meter)
  return { tracks, conductor, end: Math.max(end, bars.at(-1)?.end ?? 0), bars }
}

// The pitch wheel a note hears while it sounds, as [tick, value] steps; none
// for a note that never leaves its own pitch. Equal text is an equal bend.
// A whammy bar or the vibrato of a beat moves whatever sounds on its channel.
function wheelSteps({ channel, on, off, moves, slid }, runs) {
  const around = runs.filter(run => run.channel === channel && run.moves[0].tick < off && run.moves.at(-1).tick > on)
  const steps = [[on, wheelCenter]], parts = { own: slid, bar: 0, beat: 0 }
  for (const { tick, part, bend } of [...moves, ...around.flatMap(run => run.moves)].sort((a, b) => a.tick - b.tick)) {
    if (tick > off) break
    parts[part] = bend
    const away = parts.own - slid + parts.bar + parts.beat
    const step = [Math.max(tick, on), clamp(wheelCenter * (1 + away / bendRange), wheelMax)]
    if (step[0] === steps.at(-1)[0]) steps[steps.length - 1] = step
    else if (step[1] !== steps.at(-1)[1]) steps.push(step)
  }
  return noteWheel(steps)
}

// The channels one track's notes need. Unbent notes share one, except two of
// one key at a time; bent notes share one only as a chord bent as a whole.
function channelsFor(notes, rest) {
  const lanes = []
  for (const note of notes) {
    const bent = note.wheel.text !== '', pause = bent ? rest : 0
    const shares = other => (other.ringingUntil ?? other.off) + pause <= note.on
      || other.key !== note.key && other.wheel.text === note.wheel.text
    let lane = lanes.find(lane => lane.bent === bent && lane.sounding.every(shares))
    if (!lane) lanes.push(lane = { bent, notes: [], sounding: [] })
    lane.sounding = [...lane.sounding.filter(other => (other.ringingUntil ?? other.off) + pause > note.on), note]
    lane.notes.push(note)
  }
  return lanes.sort((a, b) => a.bent - b.bent).map(lane => lane.notes)
}

// A track stays on one port when its channels fit on one.
function takeChannels(ports, count) {
  let port = ports.find(port => port.free.length >= Math.min(count, melodicChannels.length))
  if (!port && ports.length >= midiPortCount) throw new Error('악기를 나눌 수 있는 MIDI 포트를 모두 사용했습니다.')
  if (!port) ports.push(port = { number: ports.length, free: [...melodicChannels] })
  const taken = port.free.splice(0, count).map(channel => ({ port: port.number, channel }))
  return taken.length === count ? taken : [...taken, ...takeChannels(ports, count - taken.length)]
}

function trackEvents({ controls, lanes, routes, kit }) {
  const events = []
  const put = (tick, type, { port, channel }, data) => events.push({ tick, type, port, bytes: [type | channel, ...data] })
  for (const [index, notes] of lanes.entries()) {
    const route = routes[index]
    const settings = kit ? kit[index].controls : controls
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

// Standard MIDI carries one conductor key. Undo each staff's written
// transposition in fifths and write only an unambiguous concert key.
function concertKeys(score, bars, sounds, concertKeyAtBar) {
  const staves = score.tracks.flatMap((track, i) => sounds(i) ? track.staves.filter(s => !s.isPercussion) : [])
  if (!staves.length) return []
  // A written C on a B instrument admits B or C flat as the sounding
  // key. Keep the master spelling, then prefer a staff in concert pitch.
  const octave = 12, fifthsPerSemitone = 7, limit = 7
  const direct = staves.find(staff => staff.displayTranspositionPitch % octave === 0)
  const events = []
  let previous = { fifths: 0, minor: 0 }
  for (const { tick, index } of bars) {
    const original = concertKeyAtBar?.(index)
    let key = original
    for (const staff of staves) {
      const bar = staff.bars[index], shift = staff.displayTranspositionPitch
      if (!bar || !Number.isInteger(shift) || !Number.isInteger(bar.keySignature) ||
          Math.abs(bar.keySignature) > limit || ![0, 1].includes(bar.keySignatureType)) return []
      // Seven fifths are one semitone modulo an octave. Keep the source
      // spelling (e.g. C flat) when only the octave changes.
      let fifths = bar.keySignature + fifthsPerSemitone * (shift % octave)
      if (Math.abs(fifths) > limit) fifths -= Math.round(fifths / octave) * octave
      const minor = bar.keySignatureType
      if (key && ((key.fifths - fifths) % octave !== 0 || key.minor !== minor)) return []
      if (!key || !original && staff === direct) key = { fifths, minor }
    }
    if (previous.fifths !== key.fifths || previous.minor !== key.minor)
      events.push(meta(tick, 0x59, [key.fifths & 0xff, key.minor]))
    previous = key
  }
  return events
}

// A repeated section can begin between two program changes. Restore the
// program and bank that were active at that written downbeat. An explicit
// change on the downbeat itself must remain last at the same tick.
function returnToSound(played, score, kinds) {
  const jumps = played.bars.filter((bar, i, bars) => i && bar.index !== bars[i - 1].index + 1)
  if (!jumps.length) return
  for (const track of score.tracks) {
    if (track.staves.some(s => s.isPercussion)) continue
    const changes = []
    for (const bar of track.staves[0].bars) {
      for (const beat of bar.voices[0]?.beats ?? []) {
        for (const event of beat.automations) {
          if (event.type === kinds.Instrument || event.type === kinds.Bank)
            changes.push({ bar: bar.index, offset: cueOffset(beat, event), kind: event.type, value: event.value })
        }
      }
    }
    if (!changes.some(c => c.bar || c.offset > 0)) continue
    const { program, bank, primaryChannel: channel } = track.playbackInfo
    const { controls } = played.tracks[track.index]
    const ordered = changes.sort((a, b) => a.bar - b.bar || a.offset - b.offset)
    const before = new Map()
    let cursor = 0, currentProgram = program, currentBank = bank
    for (const bar of score.masterBars) {
      before.set(bar.index, { program: currentProgram, bank: currentBank })
      while (cursor < ordered.length && ordered[cursor].bar === bar.index) {
        const event = ordered[cursor++]
        if (event.kind === kinds.Instrument) currentProgram = event.value
        else currentBank = event.value
      }
    }
    const restored = []
    for (const { tick, index } of jumps) {
      const start = before.get(index)
      restored.push({ tick, channel, type: type.control, data: [0, start.bank >> 7] },
        { tick, channel, type: type.control, data: [32, start.bank & 127] },
        { tick, channel, type: type.program, data: [start.program] })
    }
    played.tracks[track.index].controls = restored.concat(controls)
  }
}

function automate(played, score, mix) {
  const tempos = tempoPoints(score)
  // A jump may return to a bar with no tempo event of its own. Restore
  // the written tempo for stepped changes as well as gradual changes.
  const remapTempo = tempos.some(p => p.linear) || tempos.length > 0 &&
    played.bars.some((bar, i, bars) => i && bar.index !== bars[i - 1].index + 1)
  if (!mix.length && !remapTempo) return
  const bars = writtenBars(score)
  if (remapTempo) {
    const changes = performedSteps(tempoSteps(tempos, bars), bars, played.bars, score.tempo)
    played.conductor = played.conductor.filter(event => event.type !== 0x51)
    if (!changes.length || changes[0].tick !== 0) changes.unshift({ tick: 0, value: score.tempo })
    for (const event of changes) played.conductor.push(meta(event.tick, 0x51, tempoBytes(event.value)))
  }
  for (const [index, group] of mixLanes(mix, bars)) {
    const track = score.tracks[index], { controls } = played.tracks[index]
    const channel = track.playbackInfo.primaryChannel
    for (const [kind, steps] of Object.entries(group)) {
      if (!steps.length) continue
      const start = stripAt(track, kind)
      for (const { tick, value } of performedSteps(steps, bars, played.bars, start))
        controls.push({ tick, channel, type: type.control, data: [controllers[kind], value] })
    }
  }
}

// The score with its MIDI source document, and its bars in the order they play.
export function scorePerformance(alphaTab, { score, settings }, {
  tracks, notation, concertKeyAtBar, onTabAttack, onTickLookup, preserveSilentTracks = false, mix = [], expression,
} = {}) {
  // An explicitly silent ensemble can still provide the conductor and
  // repeat timeline for a local recording. Ordinary audio needs a part.
  const silent = preserveSilentTracks && Array.isArray(tracks) && tracks.length === 0
  const sounds = silent ? () => false : selected(tracks, score.tracks.length)
  const { sounds: dynamics, kits, styles } = scoreExpression(alphaTab, score, expression)
  const isDrums = track => track.staves.some(staff => staff.isPercussion)
  const played = performance(alphaTab, score, settings, !!onTabAttack, onTickLookup, dynamics.size > 0 || styles.size > 0)
  returnToSound(played, score, alphaTab.model.AutomationType)
  automate(played, score, mix)
  const pedals = performedPedals(score, alphaTab.model.SustainPedalMarkerType, played.bars, played.end)
  const parts = played.tracks.map((track, index) => {
    const drums = isDrums(score.tracks[index])
    const attacks = sounds(index) ? track.notes.toSorted((a, b) => a.on - b.on) : []
    for (const note of attacks) note.wheel = drums ? { steps: [], text: '' } : wheelSteps(note, track.runs)
    const shifted = soundNotes(attacks, dynamics)
    const notes = styles.has(index) ? interpretTrack(shifted, track.rests, played.end, styles.get(index), dynamics) : shifted
    // alphaTab sets the two channels of a track alike.
    const common = track.controls.filter(control => control.channel === track.controls[0].channel)
    // A bank number takes the drum channel off its kits in some players.
    const controls = drums ? common.filter(({ type: kind, data: [number] }) =>
      kind !== type.control || !bankSelect.includes(number)) : common
    const pedal = pedals.get(index)
    if (pedal && sounds(index)) {
      for (const { tick, value } of pedal) controls.push({ tick, type: type.control, data: [sustainController, value] })
      for (const note of notes) {
        if (note.wheel.text) note.ringingUntil = ringingUntil(note.off, pedal)
      }
    }
    const kit = drums ? drumLanes(notes, controls, kits.get(index)) : null
    return { drums, notes, controls, kit }
  })
  const lanesWith = rest => parts.map(part => part.kit ? part.kit.map(group => group.notes) : channelsFor(part.notes, rest))
  const melodic = lanes => lanes.reduce((sum, lane, index) => sum + (parts[index].drums ? 0 : lane.length), 0)
  let lanes
  for (const rest of restTicks) {
    const fit = lanesWith(rest)
    lanes ??= fit
    if (melodic(fit) <= melodicChannels.length) { lanes = fit; break }
  }
  const ports = []
  // Drum kits always play on channel 10. Give each kit its own port so
  // controllers, mute and overlapping hits cannot leak between kits.
  let nextKitPort = 0
  const routes = parts.map((part, index) => {
    if (!part.drums) return takeChannels(ports, lanes[index].length)
    if (nextKitPort + lanes[index].length > midiPortCount)
      throw new Error('타악기 트랙을 나눌 수 있는 MIDI 포트를 모두 사용했습니다.')
    return lanes[index].map(() => ({ port: nextKitPort++, channel: drumChannel }))
  })
  // Reserve sounding lanes first. Playback can stay on one port, but a
  // Studio import needs a channel event to retain each editable staff.
  for (const [index, own] of routes.entries()) {
    if (own.length || !preserveSilentTracks && !ports[0].free.length) continue
    own.push(...takeChannels(ports, 1))
    lanes[index].push([])
  }
  const lists = parts.map(({ controls, kit }, index) => trackEvents({ controls, kit, lanes: lanes[index], routes: routes[index] }))
  // Distinct repetitions, grace notes and overlapping unisons only get
  // their final times, ports and MIDI channels after playback expansion.
  if (onTabAttack) for (const [track, groups] of lanes.entries()) for (const [index, notes] of groups.entries()) {
    for (const { on, key, position } of notes) if (position) {
      onTabAttack({ track, ...routes[track][index], tick: on, pitch: key }, position)
    }
  }
  lists[0] = [...played.conductor, ...concertKeys(score, played.bars, sounds, concertKeyAtBar), ...lists[0]].sort((a, b) => a.tick - b.tick)
  let end = played.end
  for (const groups of lanes) for (const notes of groups) for (const note of notes) end = Math.max(end, note.off)
  const midi = midiSourceFromTracks(lists.map((events, index) => {
    const name = score.tracks[index].name
    return [...(name ? [meta(0, 0x03, [...new TextEncoder().encode(name)])] : []), ...events, meta(end, 0x2f, [])]
  }), { ppq: ticksPerQuarter, name: score.title.trim() || 'Score', notation })
  return { score, midi, bars: played.bars }
}
