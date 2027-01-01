import { expect, it } from 'vitest'
import { noteById, notesFor, prepareTrackPositions, replaceNoteValues } from '../../../../tools/alphatex/studio-web/note-index.mjs'

function idleQueue() {
  const pending = new Map()
  let next = 0
  const prepare = prepareTrackPositions({
    requestIdleCallback(run) {
      pending.set(next, run)
      return next++
    },
    cancelIdleCallback(id) { pending.delete(id) },
  })
  function run(budget) {
    const [id, work] = pending.entries().next().value
    pending.delete(id)
    work({ timeRemaining: () => budget-- > 0 ? 1 : 0 })
  }
  return { prepare, run, pending }
}

function track() {
  const reads = []
  const notes = Array.from({ length: 200 }, (_, i) => ({
    get id() { reads.push(i); return i === 199 ? 0 : i },
    pitch: 60, tick: i * 480, duration: 240,
  }))
  return { notes, reads }
}

it('finishes the unindexed tail before picking, including a later occurrence of the same ID', () => {
  const { notes, reads } = track()
  const { prepare, run, pending } = idleQueue()
  prepare(notes)
  run(0)
  expect(reads).toHaveLength(0)
  run(1)
  expect(reads.length).toBeGreaterThan(0)
  expect(reads.length).toBeLessThan(notes.length)
  const selected = noteById(notes, 0)
  run(Infinity)
  expect(pending.size).toBe(0)
  expect(reads).toHaveLength(notes.length)
  expect(selected).toBe(notes.at(-1))
  expect(notesFor(notes, new Set([0, 3, -1]))).toEqual([notes[3], notes.at(-1)])
  expect(() => replaceNoteValues(notes, [[notes[0], { ...notes[0], pitch: 61 }]])).toThrow()
  const changed = { ...notes[199], pitch: 61 }
  const edited = replaceNoteValues(notes, [[notes[199], changed]])
  expect(noteById(edited, 0)).toBe(changed)
  expect(noteById(notes, 0).pitch).toBe(60)
})

it('uses a ready index for edits and drops unused work when the track changes', () => {
  const left = track(), right = track()
  const { prepare, run, pending } = idleQueue()
  prepare(left.notes)
  run(Infinity)
  prepare(right.notes)
  run(Infinity)
  expect(pending.size).toBe(0)
  left.reads.length = 0
  right.reads.length = 0
  const selected = noteById(right.notes, 8)
  expect(right.reads).toHaveLength(0)
  expect(selected).toBe(right.notes[8])
  expect(noteById(left.notes, 8)).toBe(left.notes[8])
  expect(left.reads).toContain(8)
})

it('keeps lookup and source order without an idle scheduler', () => {
  const { notes } = track()
  prepareTrackPositions({})(notes)
  expect(notesFor(notes, new Set([177, 1]))).toEqual([notes[1], notes[177]])
  expect(noteById(notes, -1)).toBeUndefined()
})
