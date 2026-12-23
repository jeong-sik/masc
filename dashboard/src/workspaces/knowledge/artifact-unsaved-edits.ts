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
import { sessionEpoch } from '../../core/auth'
import type { DraftDirtyBlockMap } from './unified-doc-editor'

// Only artifacts that hold an edit have an entry.
const edits = signal<ReadonlyMap<string, DraftDirtyBlockMap>>(new Map())

sessionEpoch.subscribe(() => {
  edits.value = new Map()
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
  if (Object.keys(blocks).length === 0) next.delete(artifactId)
  else next.set(artifactId, blocks)
  edits.value = next
}

export function forgetArtifactEdits(artifactId: string): void {
  keepArtifactEdits(artifactId, {})
}

function warnOnUnsavedArtifactEdits(event: BeforeUnloadEvent): void {
  if (edits.peek().size === 0) return
  event.preventDefault()
  event.returnValue = ''
}

window.addEventListener('beforeunload', warnOnUnsavedArtifactEdits)
