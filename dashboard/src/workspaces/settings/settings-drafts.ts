/**
 * The settings edits Save has not written yet, kept per target (the
 * workspace's runtime.toml, or one Keeper's file) for the signed-in session.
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

/** A target's unsaved edits, by full key. */
export type SettingsDrafts = Readonly<Record<string, FieldDraft>>

const NO_DRAFTS: SettingsDrafts = Object.freeze({})

// Only targets that hold an edit have an entry.
const drafts = signal<ReadonlyMap<string, SettingsDrafts>>(new Map())

sessionEpoch.subscribe(() => {
  drafts.value = new Map()
})

/** The unsaved edits for `target`. Read during render, it draws again when they change. */
export function settingsDrafts(target: string): SettingsDrafts {
  return drafts.value.get(target) ?? NO_DRAFTS
}

export function updateSettingsDrafts(target: string, update: (current: SettingsDrafts) => SettingsDrafts): void {
  const current = drafts.peek()
  const value = update(current.get(target) ?? NO_DRAFTS)
  const next = new Map(current)
  if (Object.keys(value).length === 0) next.delete(target)
  else next.set(target, value)
  drafts.value = next
}

export function forgetSettingsDrafts(target: string): void {
  updateSettingsDrafts(target, () => NO_DRAFTS)
}

export function warnOnUnsavedSettings(event: BeforeUnloadEvent): void {
  if (drafts.peek().size === 0) return
  event.preventDefault()
  event.returnValue = ''
}

window.addEventListener('beforeunload', warnOnUnsavedSettings)
