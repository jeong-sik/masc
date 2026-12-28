import { concertSignature } from './gp-concert-key.mjs'
import { matchesPart } from './gp-transpose-keys.mjs'

const octave = 12

export class ConcertKeyError extends Error {}

// Read concert signatures from the masters. The rendered written key
// alone does not tell us whether a six-accidental key used flats or sharps.
export function concertPlan({ tree, score }, tracks, first = 1, last = score.masterBars.length) {
  const changes = []
  const keys = new Map()
  for (const index of tracks) {
    for (const staff of score.tracks[index].staves) {
      if (staff.isPercussion || staff.displayTranspositionPitch === 0) continue
      const chromatic = staff.displayTranspositionPitch % octave !== 0
      if (chromatic) for (let i = first - 1; i < last; i++) {
        const key = keys.get(i) ?? (tree && concertSignature(tree.masters[i]))
        if (!key || !matchesPart(staff, staff.bars[i], key)) {
          const where = (index + 1) + '번 트랙 ' + (staff.index + 1) + '번 보표 ' + (i + 1) + '마디'
          throw new ConcertKeyError(where + '의 실음 조표와 이조 설정을 확인하세요.')
        }
        keys.set(i, key)
      }
      changes.push({ index, staff: staff.index, chromatic })
    }
  }
  if (!changes.length) return null
  return (copy, engine) => {
    if (copy === score) throw new Error('콘서트 톤은 표시할 악보 사본에 적용하세요.')
    for (const change of changes) {
      const staff = copy.tracks[change.index].staves[change.staff]
      staff.displayTranspositionPitch = 0
      if (!change.chromatic) continue
      for (const [i, { fifths, key }] of keys) {
        const bar = staff.bars[i]
        bar.keySignature = fifths
        bar.keySignatureType = Number(key.scale === 'minor')
        // Forced accidentals describe the written note. Let the concert
        // key choose the spelling after moving it to the sounding staff.
        for (const voice of bar.voices) for (const beat of voice.beats) for (const note of beat.notes)
          note.accidentalMode = engine.model.NoteAccidentalMode.Default
      }
    }
  }
}
