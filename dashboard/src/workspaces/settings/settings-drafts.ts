/**
 * The edits of runtime.toml that Save has not written yet, kept for the
 * signed-in session.
 *
 * The settings screen is unmounted whenever the screen changes, and its edits
 * lived only in that component, so a look at another screen dropped them
 * without a word. They wait here instead, and coming back shows them in the
 * save bar again. A reload or a closed tab loses them, so the browser asks
 * before either while one is held, as it does for the patchbay and Music
 * Studio drafts.
 */

import { signal } from '@preact/signals-react'
import type { ConfigPatchChange } from '../../api/config-schema'
import { sessionEpoch } from '../../core/auth'
import type { UnitScale } from './settings-number-format'

/** Number text that makes no number the field takes, and the unit the box
 *  counted it in: 0.3 typed in GiB stays 0.3 GiB when the box comes back. A
 *  box that counts only in the field's own unit has none. */
export interface InvalidNumberDraft {
  readonly op: 'invalid_number'
  readonly value: string
  readonly scale: UnitScale | null
}

/** One field's unsaved edit: a change to send, or number text that does not read yet. */
export type FieldDraft = ConfigPatchChange | InvalidNumberDraft

export interface StagedEdit {
  readonly draft: FieldDraft
  /** The value the field had when the person started on it. The file can change while an edit waits. */
  readonly from: unknown
}

/** The unsaved edits, by full key. */
export type StagedEdits = Readonly<Record<string, StagedEdit>>

const NO_EDITS: StagedEdits = Object.freeze({})

const edits = signal<StagedEdits>(NO_EDITS)

sessionEpoch.subscribe(() => {
  edits.value = NO_EDITS
})

/** The unsaved edits. Read during render, it draws again when they change. */
export function stagedEdits(): StagedEdits {
  return edits.value
}

export function updateStagedEdits(update: (current: StagedEdits) => StagedEdits): void {
  const next = update(edits.peek())
  edits.value = Object.keys(next).length === 0 ? NO_EDITS : next
}

export function forgetStagedEdits(): void {
  edits.value = NO_EDITS
}

export function warnOnUnsavedSettings(event: BeforeUnloadEvent): void {
  if (edits.peek() === NO_EDITS) return
  event.preventDefault()
  event.returnValue = ''
}

window.addEventListener('beforeunload', warnOnUnsavedSettings)
