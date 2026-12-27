import { checkedInstrument, instrumentFor, staffFor, tunings } from '../studio-sheet.mjs'
import { drumChannel } from './harmony.mjs'
import { instrumentName } from './instruments.mjs'

export const rhythmFields = ['grid', 'voices', 'dotted', 'triplets', 'extend']
export const grids = [0, 1, 2, 4, 8, 16, 32, 64]

export function linesOf(source) {
  // The MIDI reader lists lanes by first event. A late entrance must not
  // change the order of the source tracks in the score or the inspector.
  const tracks = source.tracks.toSorted((a, b) => a.index - b.index || a.channel - b.channel)
  return [...tracks, ...source.parts].map((track, i) => {
    const { id, channel, notes, index } = track
    const name = track.name?.trim() || 'Track ' + (i + 1)
    const program = track.sound?.program ?? track.program ?? 0
    const drum = channel === drumChannel
    const label = (Number.isInteger(index) ? '트랙 ' + (index + 1) : '파트') + ' · CH ' + (channel + 1)
    const instrument = instrumentFor(source.sheet, track)
    return {
      id, order: i + 1, drum, label, count: notes.length, name, program,
      caption: instrumentName(program, drum),
      destination: id, enabled: true, staff: 'auto', grid: 0,
      dotted: true, triplets: true, extend: false, voices: true,
      tuning: 'source', capo: instrument.capo, frets: instrument.frets,
      instrument, written: !!staffFor(source.sheet, track),
    }
  })
}

export function switchLine(lines, changed, patch) {
  if (Object.hasOwn(patch, 'destination')) {
    const target = lines.find(line => line.id === patch.destination)
    if (!target?.enabled || target.drum !== changed.drum ||
        target !== changed && target.destination !== target.id)
      throw new Error('같은 종류의 악기 중 별도 트랙으로 쓸 곳을 고르세요.')
  }
  Object.assign(changed, patch)
  // If a group is moved, move all its inputs together. Deselecting
  // its destination restores each input's own settings and instrument.
  for (const line of lines) {
    if (line === changed || line.destination !== changed.id) continue
    line.destination = changed.enabled ? changed.destination : line.id
  }
  if (!changed.enabled) changed.destination = changed.id
}

export function instrumentOf(line) {
  const { instrument, tuning, capo, frets } = line
  const pitches = tuning === 'source' ? instrument.tuning : tunings[tuning]
  const clef = tuning === 'source'
    ? instrument.clef
    : pitches === tunings.Bass || pitches === tunings['5현 베이스'] ? 'bass8' : 'treble8'
  return checkedInstrument({ tuning: pitches, capo, frets, clef })
}

export function midiScorePlan(lines, flags) {
  const tracks = lines.filter(t => t.enabled).map(line => {
    const { id, name, destination, program, staff, grid, dotted, triplets, voices, extend } = line
    if (destination !== id) return { id, destination }
    const target = { id, name, destination, program, staff, grid, dotted, triplets, voices, extend }
    if (staff === 'tab') target.instrument = instrumentOf(line)
    return target
  })
  return { ...flags, tracks }
}
