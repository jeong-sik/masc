/**
 * The patch edited in the rack that Save has not written yet.
 *
 * The rack is unmounted whenever the screen changes, and its edits lived only
 * in that component. The unsaved patch waits here instead, so coming back to
 * the rack shows it again. It is kept for the signed-in session, as the Music
 * Studio drafts are. A reload or a closed tab loses it, so the browser asks
 * before either while one is held.
 */

import { holdUnsaved } from '../core/unsaved'
import type { PatchbayJudge, PatchbayOutsideTextRule, PatchbayPatch } from './patchbay-model'

/** A rule that the operator is still filling in. Only "Add to patch" may
 *  put it into the document sent to the server. */
export interface NewApprovalRule {
  readonly initialKeeper: string
  readonly rule: PatchbayOutsideTextRule
}

/** Keep the target with the unfinished instructions. A catalogue entry
 *  adds a judge alone, a wiring entry also creates a scoped cable. */
export interface NewPatchJudge {
  readonly initialId: string
  readonly judge: PatchbayJudge
  readonly wiring: { readonly keeper: string; readonly effect: string; readonly splitKey: string | null } | null
}

export interface UnsavedPatch {
  readonly patch: PatchbayPatch
  /** True when no saved patch has this id yet. */
  readonly isNew: boolean
  /** Keep the patch's own edit state so cancelling a form alone leaves it clean. */
  readonly pending?: {
    readonly rule?: NewApprovalRule
    readonly judge?: NewPatchJudge
    readonly patchEdited: boolean
  }
}

let kept: UnsavedPatch | undefined

holdUnsaved({ isHeld: () => kept !== undefined, forget: forgetUnsavedPatch })

export function keepUnsavedPatch(patch: PatchbayPatch, isNew: boolean, pending?: UnsavedPatch['pending']): void {
  kept = { patch, isNew, ...(pending && { pending }) }
}

export function forgetUnsavedPatch(): void {
  kept = undefined
}

export function unsavedPatch(): UnsavedPatch | undefined {
  return kept
}
