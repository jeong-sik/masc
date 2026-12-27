import { drumSetting, noteSound } from '../score-expression.mjs'
import { interpretation } from '../score-interpretation.mjs'
import { attr, children, gpPlace, one, refs } from './gp-tree.mjs'

const occupied = (node, key) => refs(node, key).filter(id => id !== '-1')

// Use the new document order. The lists that gpPlace uses describe the
// input, and are deliberately stale after moving a track or inserting bars.
function noteRows(tree) {
  if (!tree.noteSound.size) return []
  const rows = []
  for (const [bar, master] of children(one(tree.root, 'MasterBars'), 'MasterBar').entries()) {
    for (const [staff, measure] of refs(master, 'Bars').entries()) {
      for (const [voice, line] of refs(tree.row('Bars', measure), 'Voices').entries()) {
        for (const [beat, pulse] of occupied(tree.row('Voices', line), 'Beats').entries()) {
          for (const [note, id] of occupied(tree.row('Beats', pulse), 'Notes').entries()) {
            const setting = tree.noteSound.get(id)
            if (setting) rows.push({ staff, bar, voice, beat, note, ...noteSound(setting) })
          }
        }
      }
    }
  }
  return rows
}

export function expressionRows(tree) {
  const order = refs(one(tree.root, 'MasterTrack'), 'Tracks')
  const drums = order.flatMap((id, track) => {
    const setting = tree.drumMix.get(id)
    return setting ? [{ track, ...drumSetting(setting) }] : []
  })
  const tracks = order.flatMap((id, track) => {
    const setting = tree.interpretation.get(id)
    return setting ? [{ track, ...interpretation(setting) }] : []
  })
  return { notes: noteRows(tree), drums, tracks }
}

// One GPIF note ID can occur in several bar positions. All of its visits
// must agree until an edit gives the selected occurrence a private row.
export function bindExpression(tree, score, { notes, drums, tracks }) {
  for (const row of tracks) tree.interpretation.set(tree.order[row.track], Object.freeze(interpretation(row)))
  if (notes.length) {
    const slots = score.tracks.flatMap((part, track) => part.staves.map((_, staff) => ({ track, staff })))
    for (const row of notes) {
      const { head } = gpPlace(tree, score, { ...row, ...slots[row.staff] })
      const id = attr(head, 'id'), prior = tree.noteSound.get(id)
      if (!id || prior && (prior.duration !== row.duration || prior.offset !== row.offset || prior.db !== row.db))
        throw new Error('같은 GP 음표에 서로 다른 발음 설정이 있습니다.')
      tree.noteSound.set(id, Object.freeze(noteSound(row)))
    }
    if (noteRows(tree).length !== notes.length)
      throw new Error('여러 곳에서 쓰인 GP 음표에 일부 발음 설정이 빠졌습니다.')
  }
  for (const row of drums) {
    const setting = drumSetting(row)
    setting.rows.forEach(Object.freeze)
    Object.freeze(setting.rows)
    tree.drumMix.set(tree.order[row.track], Object.freeze(setting))
  }
}
