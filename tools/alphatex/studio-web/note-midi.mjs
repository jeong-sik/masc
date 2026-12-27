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

export function chordMidi({ ppq, tempos }, { channel, notes, tick, duration }, { program, level, pan }) {
  const says = (at, status, ...data) => ({ tick: at, kind: 'channel', bytes: [status | channel, ...data] })
  const first = tempos.findLast((t) => t.tick <= tick)?.bpm ?? 120
  const later = tempos.filter((t) => t.tick > tick && t.tick < tick + duration)
  return encodeMidiFile({ division: ppq, tracks: [[
    tempo(0, first),
    says(0, 0xc0, program), says(0, 0xb0, 7, level), says(0, 0xb0, 10, pan),
    ...notes.map(({ pitch, velocity }) => says(0, 0x90, pitch, velocity)),
    ...later.map((t) => tempo(t.tick - tick, t.bpm)),
    ...notes.map(({ pitch }) => says(duration, 0x80, pitch, 0)),
    { tick: duration, kind: 'meta', type: 0x2f, data: [] },
  ]] })
}
