import { gpPlace } from './gp-tree.mjs'

// GPIF can use the same beat for different bars and staves. Resolve the
// whole selection before writing, so the reference counts stay valid.
export function beatBatch(tree) {
  const counts = new Map()
  return { ...tree, at: (parent, key, i, edit) => tree.at(parent, key, i, edit, counts) }
}

export function editableBeats(tree, score, positions) {
  const indexed = beatBatch(tree)
  return positions.map(pos => {
    const { pulse, bar } = gpPlace(indexed, score, pos, 'beat')
    if (!pulse || !bar.voices[pos.voice]?.beats[pos.beat])
      throw new Error((pos.bar + 1) + '마디에서 편집할 박을 찾을 수 없습니다.')
    return pulse
  })
}

export function address(beat) {
  const { voice, index } = beat, { bar } = voice, { staff } = bar
  return { track: staff.track.index, staff: staff.index, bar: bar.index, voice: voice.index, beat: index }
}
