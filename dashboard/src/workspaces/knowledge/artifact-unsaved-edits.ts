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
import type { DraftDirtyBlockMap } from './unified-doc-editor'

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
  return Object.keys(a).length === ids.length
    && ids.every((id) => a[id]?.text === b[id]!.text && a[id]?.baseRev === b[id]!.baseRev)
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
  readonly changed: readonly string[]
  readonly deleted: readonly string[]
  readonly deletedEdits: DraftDirtyBlockMap
}

/**
 * Moves the edits made on top of that save onto the revision it made, as an open
 * editor does. The next save would otherwise name the revision before it, and
 * the server would read this session's own save as another person's edit:
 * putting the first text back would then lose to it. A block with another
 * person's edit merged in keeps its revision, so that the next save merges with
 * that edit instead of replacing it.
 */
export function rebaseOnSave(blocks: DraftDirtyBlockMap, save: SettledDraftSave): DraftDirtyBlockMap {
  return Object.fromEntries(Object.entries(blocks).map(([id, block]) =>
    save.text[id] !== undefined && block.baseRev < save.rev && !save.merged.includes(id)
      ? [id, { ...block, baseRev: save.rev }]
      : [id, block]))
}

/** Leaves out the blocks that still hold the text that save sent. */
export function withoutSaved(blocks: DraftDirtyBlockMap, save: SettledDraftSave): DraftDirtyBlockMap {
  return Object.fromEntries(Object.entries(blocks).filter(([id, block]) =>
    block.text !== save.text[id] || block.baseRev > save.rev))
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
