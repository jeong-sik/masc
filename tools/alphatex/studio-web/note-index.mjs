// Edits replace the note array, including undo and switching projects. Reuse
// positions across the roll, notation, inspector and instrument controls.
const positions = new WeakMap()

function positionsOf(notes) {
  let index = positions.get(notes)
  if (!index) {
    index = new Map()
    for (let i = 0; i < notes.length; i++) index.set(notes[i].id, i)
    positions.set(notes, index)
  }
  return index
}

export function noteById(notes, id) {
  return notes[positionsOf(notes).get(id)]
}

// The order in the source determines which simultaneous attack is on top.
// The last picked ID, independently, identifies the lead note.
export function notesFor(notes, ids) {
  if (!ids.size) return []
  if (ids.size >= notes.length) return notes.filter(note => ids.has(note.id))
  const positions = positionsOf(notes)
  const found = []
  for (const id of ids) {
    const i = positions.get(id)
    if (i !== undefined) found.push(i)
  }
  return found.sort((a, b) => a - b).map(i => notes[i])
}
