// Edits replace the note array, including undo and switching projects. Reuse
// positions across the roll, notation, inspector and instrument controls.
const positions = new WeakMap()
const preparing = new WeakMap()
const blockSize = 32

function addPositions(notes, index, from, end) {
  for (let i = from; i < end; i++) index.set(notes[i].id, i)
}

function positionsOf(notes) {
  let index = positions.get(notes)
  if (!index) {
    // The first lookup finishes the remaining blocks synchronously. A
    // later note can still have the same ID as one already visited.
    const work = preparing.get(notes)
    index = work?.index ?? new Map()
    addPositions(notes, index, work?.next ?? 0, notes.length)
    positions.set(notes, index)
    preparing.delete(notes)
  }
  return index
}

// Only prepare the current track. A map that no selection has used can
// be dropped on a track switch, even if it was already filled.
export function prepareTrackPositions(host = globalThis) {
  let active
  return notes => {
    if (active?.notes === notes) return
    active?.cancel()
    active = undefined
    if (!notes || notes.length <= blockSize || positions.has(notes) || preparing.has(notes) ||
        typeof host.requestIdleCallback !== 'function' || typeof host.cancelIdleCallback !== 'function') return

    const work = { index: new Map(), next: 0 }
    preparing.set(notes, work)
    function advance(deadline) {
      task = undefined
      if (preparing.get(notes) !== work) return
      while (work.next < notes.length && deadline.timeRemaining() > 0) {
        const end = Math.min(work.next + blockSize, notes.length)
        addPositions(notes, work.index, work.next, end)
        work.next = end
      }
      if (work.next < notes.length) task = host.requestIdleCallback(advance)
    }
    let task = host.requestIdleCallback(advance)
    active = {
      notes,
      cancel() {
        if (task !== undefined) host.cancelIdleCallback(task)
        if (preparing.get(notes) === work) preparing.delete(notes)
      },
    }
  }
}

export function noteById(notes, id) {
  return notes[positionsOf(notes).get(id)]
}

// The order in the source determines which simultaneous attack is on top.
// The last picked ID, independently, identifies the lead note.
export function notesFor(notes, ids) {
  if (!ids.size) return []
  if (ids.size * Math.log2(ids.size) >= notes.length) return notes.filter(note => ids.has(note.id))
  const index = positionsOf(notes)
  const found = []
  for (const id of ids) {
    const i = index.get(id)
    if (i !== undefined) found.push(i)
  }
  return found.sort((a, b) => a - b).map(i => notes[i])
}

// An edit can leave attacks out of order. The latest release in each
// prefix and earliest attack in each suffix stay monotonic either way.
// Index blocks, so keeping undo history doesn't cost two doubles per note.
const bounds = new WeakMap()

// Changing note values keeps each ID in its source slot, even when a drag
// crosses other attacks. Insertions, removals and reorders get new indexes.
export function replaceNoteValues(notes, changes) {
  if (!changes.length) return notes
  const index = positionsOf(notes)
  const result = notes.slice()
  let retimed = false
  for (const [before, after] of changes) {
    const slot = index.get(before.id)
    if (notes[slot] !== before || after.id !== before.id)
      throw new Error('옮길 음표가 바뀌었습니다. 다시 골라 주세요.')
    result[slot] = after
    if (before.tick !== after.tick || before.duration !== after.duration) retimed = true
  }
  positions.set(result, index)
  if (!retimed && bounds.has(notes)) bounds.set(result, bounds.get(notes))
  return result
}

function boundsOf(notes) {
  const cached = bounds.get(notes)
  if (cached) return cached
  const blocks = Math.ceil(notes.length / blockSize)
  const releases = new Float64Array(blocks), attacks = new Float64Array(blocks)
  let latest = 0
  for (let block = 0; block < blocks; block++) {
    const stop = Math.min((block + 1) * blockSize, notes.length)
    let first = Infinity
    for (let i = block * blockSize; i < stop; i++) {
      const { tick, duration } = notes[i]
      // A zero-length event at the end still needs a visible attack.
      latest = Math.max(latest, tick + Math.max(1, duration))
      first = Math.min(first, tick)
    }
    releases[block] = latest
    attacks[block] = first
  }
  for (let i = blocks - 2; i >= 0; i--) attacks[i] = Math.min(attacks[i], attacks[i + 1])
  const edges = { releases, attacks, latest }
  bounds.set(notes, edges)
  return edges
}

export const writtenUntil = notes => boundsOf(notes).latest

// Include both endpoints for ties and zero-duration MIDI events. Each
// consumer decides which candidates in the outer blocks actually sound.
export function noteCandidates(notes, start, end) {
  if (notes.length <= blockSize) return notes
  const { releases, attacks } = boundsOf(notes)
  let low = 0, high = releases.length
  while (low < high) {
    const mid = Math.floor((low + high) / 2)
    if (releases[mid] < start) low = mid + 1
    else high = mid
  }
  const from = low
  high = attacks.length
  while (low < high) {
    const mid = Math.floor((low + high) / 2)
    if (attacks[mid] <= end) low = mid + 1
    else high = mid
  }
  return from === 0 && low === attacks.length ? notes : notes.slice(from * blockSize, low * blockSize)
}

// Prefer a sounding note or the closest note on the page, even after a
// move left the attacks out of order. Include held and zero-length notes.
export function noteInView(notes, first, end, tick) {
  const at = Math.max(first, Math.min(end - 1, tick))
  let closest, distance = Infinity
  for (const note of noteCandidates(notes, first, end)) {
    const last = note.tick + Math.max(note.duration, 1) - 1
    if (note.tick >= end || last < first) continue
    const gap = Math.max(note.tick - at, at - last, 0)
    if (!gap) return note
    if (gap < distance) {
      closest = note
      distance = gap
    }
  }
  return closest ?? notes[0]
}
