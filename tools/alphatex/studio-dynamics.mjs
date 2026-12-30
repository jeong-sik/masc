// The eight alphaTab marks from PPP through FFF share the MIDI scale
// used by the editor, the score and GP export.
const softest = 15, increment = 16
export const dynamics = ['ppp', 'pp', 'p', 'mp', 'mf', 'f', 'ff', 'fff']
  .map((mark, index) => ({ mark, index, velocity: softest + index * increment }))

// What the fretting hand sounds is one mark softer than a pick.
export const unpicked = velocity => Math.max(1, velocity - increment)

// GP gives a chord one mark. A tied note belongs to an earlier attack.
export function attackDynamic(notes, tick) {
  let loudest = 0
  for (const note of notes) if (note.tick === tick) loudest = Math.max(loudest, note.velocity)
  if (!loudest) return null
  return dynamics[Math.round((Math.max(softest, loudest) - softest) / increment)]
}

function velocity(mark) {
  const dynamic = dynamics.find(d => d.mark === mark)
  if (!dynamic) throw new Error('목록에서 셈여림을 고르세요.')
  return dynamic.velocity
}

// Interpolate in musical time. Simultaneous chord tones get the same
// velocity regardless of the order in which they were selected.
export function dynamicChanges(notes, { from, to = from }) {
  const start = velocity(from), end = velocity(to)
  let first = Infinity, last = -Infinity
  for (const note of notes) {
    first = Math.min(first, note.tick)
    last = Math.max(last, note.tick)
  }
  if (start !== end && first === last) throw new Error('셈여림을 점차 바꾸려면 시작 박이 다른 음을 둘 이상 고르세요.')
  return notes.map(note => {
    const fraction = first === last ? 0 : (note.tick - first) / (last - first)
    return [note, { ...note, velocity: Math.round(start + (end - start) * fraction) }]
  })
}
