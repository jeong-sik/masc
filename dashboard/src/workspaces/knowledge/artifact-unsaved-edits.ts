/**
 * The block edits the draft editor has not saved yet, by artifact id, for the
 * signed-in session.
 *
 * The Artifacts screen is unmounted whenever the screen changes, and these
 * edits lived only in that component, so a look at the Wiki dropped them
 * without a word. They wait here instead, and coming back opens the draft with
 * them again. A reload or a closed tab loses them, so the browser asks before
 * either while one is held, as it does for the settings drafts.
 */

import { signal } from '@preact/signals-react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { holdUnsaved } from '../../core/unsaved'
import type { DraftBlock, DraftFullView } from '../../api/artifact-drafts'
import type { DraftDirtyBlockEntry, DraftDirtyBlockMap } from './unified-doc-editor'

// Only artifacts that hold an edit have an entry.
const edits = signal<ReadonlyMap<string, DraftDirtyBlockMap>>(new Map())

const waitingSaves = new Map<string, SettledDraftSave>()
const openEditors = new Map<string, TakeSettledSave>()
const savesInFlight = signal<ReadonlyMap<string, number>>(new Map())

holdUnsaved({
  isHeld: () => edits.peek().size > 0 || waitingSaves.size > 0,
  forget: () => {
    edits.value = new Map()
    waitingSaves.clear()
    openEditors.clear()
    savesInFlight.value = new Map()
  },
})

/** Every artifact's unsaved edits. Read during render, it draws again when they change. */
export function unsavedArtifactEdits(): ReadonlyMap<string, DraftDirtyBlockMap> {
  return edits.value
}

function sameBlocks(a: DraftDirtyBlockMap, b: DraftDirtyBlockMap): boolean {
  const ids = Object.keys(b)
  // Each edit is immutable. A new entry can have the same text as a deletion
  // or recovery already in flight. Its identity protects the later keystrokes.
  return Object.keys(a).length === ids.length && ids.every((id) => a[id] === b[id])
}

/** Keeps `blocks` as the artifact's unsaved edits. An empty map forgets the artifact. */
export function keepArtifactEdits(artifactId: string, blocks: DraftDirtyBlockMap): void {
  const current = edits.peek()
  if (sameBlocks(current.get(artifactId) ?? {}, blocks)) return
  const next = new Map(current)
  // Taken out first, so that the artifact edited last is the last key.
  next.delete(artifactId)
  if (Object.keys(blocks).length > 0) next.set(artifactId, blocks)
  edits.value = next
}

export function forgetArtifactEdits(artifactId: string): void {
  keepArtifactEdits(artifactId, {})
}

/**
 * True while a save of this artifact is unanswered, also one its last editor
 * left behind. A second save would then name the revision before the first, and
 * the server would read the first as another person's edit.
 */
export function artifactSaveInFlight(artifactId: string): boolean {
  return savesInFlight.value.has(artifactId)
}

/** Counts one save as unanswered until the returned function is called. */
export function beginArtifactSave(artifactId: string): () => void {
  const epoch = currentSessionEpoch()
  const add = (change: number) => {
    if (!isEpochCurrent(epoch)) return
    const next = new Map(savesInFlight.peek())
    const count = (next.get(artifactId) ?? 0) + change
    if (count > 0) next.set(artifactId, count)
    else next.delete(artifactId)
    savesInFlight.value = next
  }
  add(1)
  return () => add(-1)
}

/** One save the server took, and the draft revision it made. */
export interface SettledDraftSave {
  readonly sessionEpoch: number
  readonly generation: string
  readonly rev: number
  /** Blocks in which the server merged another person's edit. */
  readonly merged: readonly string[]
  /** The text sent, by block id. */
  readonly text: Readonly<Record<string, string>>
  readonly expected: number
  readonly changed: readonly DraftBlock[]
  readonly moved: readonly string[]
  readonly restored: {
    readonly original: string
    readonly inserted: string
    readonly entry: DraftDirtyBlockEntry
  } | null
  readonly deleted: readonly string[]
  readonly deletedEdits: DraftDirtyBlockMap
}

/** A later edit or deletion by a peer is possible. At the committed revision
 * itself the block must agree with the save, including its position in the tree
 * and its decoded content. Both bodies come through decodeDraftBlockBody. */
export function showsSave(view: DraftFullView, save: SettledDraftSave): boolean {
  if (view.target.generation !== save.generation || view.rev < save.rev) return false
  const current = new Map(view.blocks.map(block => [block.id, block]))
  return save.deleted.every(id => !current.has(id)) && save.changed.every(block => {
    const found = current.get(block.id)
    if (!found) return view.rev > save.rev
    if (found.rev !== save.rev) return found.rev > save.rev
    return found.parent === block.parent && JSON.stringify(found.body) === JSON.stringify(block.body)
  })
}

/** Apply a confirmed receipt once in whichever editor now owns the draft.
 * A move commits no text. Advance the base only for an edit that actually
 * started on the moved revision. A merge must keep its older base for diff3. */
export function afterVisibleSave(blocks: DraftDirtyBlockMap, save: SettledDraftSave, view: DraftFullView): DraftDirtyBlockMap {
  const next = { ...blocks }
  for (const [id, block] of Object.entries(blocks)) {
    const text = save.text[id]
    if ((text === block.text && block.baseRev <= save.rev) || block === save.deletedEdits[id]) {
      delete next[id]
    } else if (block.baseRev < save.rev && !save.merged.includes(id)
      && (text !== undefined || (save.moved.includes(id) && block.baseRev === save.expected))) {
      next[id] = { ...block, baseRev: save.rev }
    }
  }
  const { restored } = save
  if (restored && next[restored.original] === restored.entry
    && view.blocks.some(block => block.id === restored.inserted && block.rev === save.rev)) {
    delete next[restored.original]
  }
  return next
}

type TakeSettledSave = (save: SettledDraftSave) => Promise<void>

/** The open editor holds its own copy of the edits, so it takes the saves of the one before it. */
export function takeSettledSaves(artifactId: string, take: TakeSettledSave): () => void {
  openEditors.set(artifactId, take)
  const waiting = waitingSaves.get(artifactId)
  if (waiting && isEpochCurrent(waiting.sessionEpoch)) void take(waiting)
  return () => {
    if (openEditors.get(artifactId) === take) openEditors.delete(artifactId)
  }
}

/** Hold the receipt until an editor can check the saved body. */
export async function settleSaveAfterLeaving(artifactId: string, save: SettledDraftSave): Promise<void> {
  if (!isEpochCurrent(save.sessionEpoch)) return
  waitingSaves.set(artifactId, save)
  await openEditors.get(artifactId)?.(save)
}

export function releaseSettledSave(artifactId: string, save: SettledDraftSave): void {
  if (waitingSaves.get(artifactId) === save) waitingSaves.delete(artifactId)
}
