/**
 * The patch edited in the Lanes rack that Save has not written yet.
 *
 * The rack is unmounted whenever the screen changes, and its edits lived only
 * in that component. The unsaved patch waits here instead, so coming back to
 * the rack shows it again. It is kept for the signed-in session, as the Music
 * Studio drafts are. A reload or a closed tab loses it, so the browser asks
 * before either while one is held.
 */

import { sessionEpoch } from '../../core/auth'
import type { PatchbayPatch } from './patchbay-model'

export interface UnsavedPatch {
  readonly patch: PatchbayPatch
  /** True when no saved patch has this id yet. */
  readonly isNew: boolean
}

let kept: UnsavedPatch | undefined

sessionEpoch.subscribe(() => {
  kept = undefined
})

export function keepUnsavedPatch(patch: PatchbayPatch, isNew: boolean): void {
  kept = { patch, isNew }
}

export function forgetUnsavedPatch(): void {
  kept = undefined
}

export function unsavedPatch(): UnsavedPatch | undefined {
  return kept
}

export function warnOnUnsavedPatch(event: BeforeUnloadEvent): void {
  if (kept === undefined) return
  event.preventDefault()
  event.returnValue = ''
}

window.addEventListener('beforeunload', warnOnUnsavedPatch)
