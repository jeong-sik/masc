import { replaceChordGroup } from './gp-chord.mjs'
import { shiftedDiagram } from './gp-chord-shift.mjs'
import { problem } from './gp-transpose-fingering.mjs'
import { shiftedTonic } from './gp-transpose-keys.mjs'
import { children, gpPlace, integer, textOf } from './gp-tree.mjs'
import { readChord, readChordDefinition, tonics } from './harmony.mjs'

const octave = 12

export function shiftedChord(symbol, step) {
  const { tonic, name, bass } = readChordDefinition(symbol).parts
  const moved = shiftedTonic(tonic, step)
  if (step % octave === 0) return symbol
  const next = moved + name.slice(tonic.length)
  if (!bass) return next
  const bottom = shiftedTonic(bass, step)
  const pitch = readChord(bottom).notes[0].pc
  // The slash grammar accepts single accidentals, including E# and Cb.
  const member = readChord(next).notes.find(note => note.pc === pitch && tonics.includes(note.name))
  return next + '/' + (member?.name ?? bottom)
}

function linkedPlace(tree, score, pos, source, depth) {
  const place = gpPlace(tree, score, pos, depth)
  if (!source.chord || children(place.pulse, 'Chord').length !== 1 ||
      textOf(place.pulse, 'Chord') !== source.chordId)
    throw new Error('이 박에 연결된 코드 도표를 확인하세요.')
  return place
}

function checkLinks(next, staff, first, last, replacements) {
  const actual = next.score.tracks[staff.track.index]?.staves[staff.index]
  const fail = () => { throw new Error('다시 연 악보에서 코드 목록이나 박의 연결이 달라졌습니다.') }
  // Matching frets imply matching pitches and bass only on the same instrument.
  if (actual?.bars.length !== staff.bars.length || actual.capo !== staff.capo ||
      actual.transpositionPitch !== staff.transpositionPitch || actual.tuning.length !== staff.tuning.length ||
      actual.tuning.some((pitch, i) => pitch !== staff.tuning[i])) fail()
  for (const [key, original] of staff.chords ?? []) {
    const retained = actual.getChord(key)
    if (replacements.get(key)?.removed ? retained != null : retained?.uniqueId !== original.uniqueId) fail()
  }
  // A different staff may be transposed by another plan in the same edit.
  // On this staff check all written occurrences, including unselected bars.
  for (const bar of staff.bars) {
    const saved = actual.bars[bar.index]
    const inside = first <= bar.index && bar.index <= last
    if (saved.voices.length !== bar.voices.length) fail()
    for (const voice of bar.voices) {
      const after = saved.voices[voice.index].beats
      if (after.length !== voice.beats.length) fail()
      for (const source of voice.beats) {
        const replacement = inside ? replacements.get(source.chordId) : undefined
        const beat = after[source.index]
        if (beat.chordId !== (replacement?.id ?? source.chordId) ||
            !replacement && beat.chord?.uniqueId !== source.chord?.uniqueId) fail()
      }
    }
  }
  for (const replacement of replacements.values()) replacement.check(next)
}

export function planChordShift(tree, score, staff, { first, last }, step) {
  const track = staff.track.index
  if (score.tracks[track]?.staves[staff.index] !== staff) throw new Error('코드를 옮길 보표를 다시 선택하세요.')
  integer(first, 0, staff.bars.length - 1, '시작 마디')
  integer(last, first, staff.bars.length - 1, '마지막 마디')
  integer(step, -127, 127, '반음 수')
  const groups = new Map()
  let count = 0
  if (!staff.isPercussion) for (let bar = first; bar <= last; bar++) {
    for (const voice of staff.bars[bar].voices) for (const source of voice.beats) {
      if (!source.chordId) continue
      const pos = { track, staff: staff.index, bar, voice: voice.index, beat: source.index, note: 0 }
      try {
        const place = linkedPlace(tree, score, pos, source)
        if (!groups.has(source.chordId)) {
          const name = shiftedChord(source.chord.name, step)
          const value = shiftedDiagram(tree, score, place, pos, source, name, step)
          const unchanged = name === source.chord.name && value.strings.every((fret, i) => fret === source.chord.strings[i])
          groups.set(source.chordId, unchanged ? null : { value, rows: [] })
        }
        const group = groups.get(source.chordId)
        if (group) {
          group.rows.push({ pos, source })
          count++
        }
      } catch (error) { problem({ pos }, error.message) }
    }
  }
  return {
    count,
    change(draft, original, _views, archiveId) {
      if (original !== score) throw new Error('악보가 바뀌었습니다. 이조할 코드를 다시 확인하세요.')
      // Detach shared GPIF beats in the current draft, preserving any
      // transposed note heads already attached in this same transaction.
      const batch = new Map(), replacements = new Map()
      const indexed = { ...draft, at: (parent, key, i, edit) => draft.at(parent, key, i, edit, batch) }
      for (const [id, group] of groups) {
        if (!group) continue
        const rows = group.rows.map(({ pos, source }) => ({
          pos, source, place: linkedPlace(indexed, score, pos, source, 'beat'),
        }))
        replacements.set(id, replaceChordGroup(score, archiveId, rows, group.value))
      }
      return next => checkLinks(next, staff, first, last, replacements)
    },
  }
}
