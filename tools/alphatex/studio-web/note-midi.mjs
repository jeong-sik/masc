import { encodeMidiFile } from '../midi-source.mjs'

const MICROSECONDS_IN_MINUTE = 60_000_000

/** A song as it is written, for the player. */
export const plainly = { repeat: null, speed: 100, metronome: false, countIn: false }

const tempo = (tick, bpm) => {
  const quarter = Math.round(MICROSECONDS_IN_MINUTE / bpm)
  return { tick, kind: 'meta', type: 0x51, data: [quarter >> 16, (quarter >> 8) & 255, quarter & 255] }
}

// One note of a song as a song of its own. It lasts as long as it does there, through all its tempos.
export function noteMidi(song, note, sound) {
  return chordMidi(song, { ...note, notes: [note] }, sound)
}

function instrument(channel, { program, level, pan }) {
  const says = (at, status, ...data) => ({ tick: at, kind: 'channel', bytes: [status | channel, ...data] })
  return { says, controls: [says(0, 0xc0, program), says(0, 0xb0, 7, level), says(0, 0xb0, 10, pan)] }
}

// A scale is a listening exercise. Use the sound and tempo at the cursor
// throughout the octave without playing any notes from the source score.
export function scaleMidi({ ppq, tempos }, { channel, pitches, tick, velocity }, sound) {
  const { says, controls } = instrument(channel, sound)
  const eighth = Math.max(1, Math.round(ppq / 2))
  const bpm = tempos.findLast(t => t.tick <= tick)?.bpm ?? 120
  const events = [tempo(0, bpm), ...controls]
  let at = 0
  for (const pitch of pitches) {
    events.push(says(at, 0x90, pitch, velocity))
    at += eighth
    events.push(says(at, 0x80, pitch, 0))
  }
  events.push({ tick: at, kind: 'meta', type: 0x2f, data: [] })
  return encodeMidiFile({ division: ppq, tracks: [events] })
}

// An exercise in 4/4 with evenly spaced notes, louder on the beat. The last one
// rings until the bar is full, so that the exercise repeats in time.
const exercisePpq = 480, beatsInBar = 4, onBeat = 100, offBeat = 78
export function exerciseMidi({ bpm, pitches, notesPerBeat, channel }, sound) {
  const { says, controls } = instrument(channel, sound)
  const stepTicks = exercisePpq / notesPerBeat, barTicks = exercisePpq * beatsInBar
  const endTick = Math.ceil(pitches.length * stepTicks / barTicks) * barTicks
  const events = [tempo(0, bpm), { tick: 0, kind: 'meta', type: 0x58, data: [beatsInBar, 2, 24, 8] }, ...controls]
  for (const [i, pitch] of pitches.entries()) {
    const at = i * stepTicks
    events.push(says(at, 0x90, pitch, i % notesPerBeat ? offBeat : onBeat),
      says(i + 1 < pitches.length ? at + stepTicks : endTick, 0x80, pitch, 0))
  }
  events.push({ tick: endTick, kind: 'meta', type: 0x2f, data: [] })
  return { midi: encodeMidiFile({ division: exercisePpq, tracks: [events] }), stepTicks, endTick }
}

export function chordMidi({ ppq, tempos }, { channel, notes, tick, duration }, sound) {
  const { says, controls } = instrument(channel, sound)
  const first = tempos.findLast((t) => t.tick <= tick)?.bpm ?? 120
  const later = tempos.filter((t) => t.tick > tick && t.tick < tick + duration)
  return encodeMidiFile({ division: ppq, tracks: [[
    tempo(0, first),
    ...controls,
    ...notes.map(({ pitch, velocity }) => says(0, 0x90, pitch, velocity)),
    ...later.map((t) => tempo(t.tick - tick, t.bpm)),
    ...notes.map(({ pitch }) => says(duration, 0x80, pitch, 0)),
    { tick: duration, kind: 'meta', type: 0x2f, data: [] },
  ]] })
}
