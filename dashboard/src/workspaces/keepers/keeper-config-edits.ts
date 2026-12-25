/**
 * The edits of each Keeper's settings that nobody saved yet. The tab goes away with a look at any other one, and the
 * edits wait here, as those of the shared settings do in `settings-drafts.ts`.
 */

import { signal } from '@preact/signals-react'
import type { ConfigFieldSpec } from '../../api/config-schema'
import { holdUnsaved } from '../../core/unsaved'
import { changedKeeperField, hasHiddenListEdit, keeperValue, type KeeperFieldDraft } from './keeper-config-value'

export interface KeeperFieldEdit extends KeeperFieldDraft {
  /** What the file said when the person started on it. The file can change while an edit waits. */
  readonly from: string | null
}

/** The edits of one Keeper, by full key. */
export type KeeperEdits = Readonly<Record<string, KeeperFieldEdit>>

const NO_EDITS: KeeperEdits = Object.freeze({})

// Only a Keeper with an edit has an entry.
const edits = signal<ReadonlyMap<string, KeeperEdits>>(new Map())

holdUnsaved({
  isHeld: () => edits.peek().size > 0,
  forget: () => { edits.value = new Map() },
})

/** Read during render, it draws again when they change. */
export function keeperEdits(keeper: string): KeeperEdits {
  return edits.value.get(keeper) ?? NO_EDITS
}

function put(keeper: string, next: KeeperEdits): void {
  const all = new Map(edits.peek())
  if (Object.keys(next).length > 0) all.set(keeper, next)
  else all.delete(keeper)
  edits.value = all
}

const isUnsaved = (field: ConfigFieldSpec, draft: KeeperFieldDraft): boolean =>
  changedKeeperField(field, draft) || hasHiddenListEdit(field, draft)

/** Puts what was typed for one setting. What the file says already is no edit. */
export function editKeeperField(keeper: string, field: ConfigFieldSpec, draft: KeeperFieldDraft): void {
  const { [field.full_key]: waiting, ...others } = edits.peek().get(keeper) ?? NO_EDITS
  put(keeper, isUnsaved(field, draft)
    ? { ...others, [field.full_key]: { ...draft, from: waiting ? waiting.from : keeperValue(field) } }
    : others)
}

function keepWhere(keeper: string, isKept: (key: string, edit: KeeperFieldEdit) => boolean): void {
  const waiting = Object.entries(edits.peek().get(keeper) ?? NO_EDITS)
  const kept = waiting.filter(([key, edit]) => isKept(key, edit))
  if (kept.length < waiting.length) put(keeper, Object.fromEntries(kept))
}

/** Leaves out what the file, read again, says by now. */
export function settleKeeperEdits(keeper: string, fields: readonly ConfigFieldSpec[]): void {
  keepWhere(keeper, (key, edit) => {
    const field = fields.find(({ full_key }) => full_key === key)
    return field !== undefined && isUnsaved(field, edit)
  })
}

/** Leaves out these edits. One made after them stays. */
export function forgetKeeperEdits(keeper: string, gone: KeeperEdits): void {
  keepWhere(keeper, (key, edit) => gone[key] !== edit)
}

/** The settings on screen, by Keeper: how each reads its file again after a save. */
const onScreen = new Map<string, () => Promise<void>>()

export function followLateSaves(keeper: string, readAgain: () => Promise<void>): () => void {
  onScreen.set(keeper, readAgain)
  return () => { if (onScreen.get(keeper) === readAgain) onScreen.delete(keeper) }
}

/** A save went through after its tab was left. Settings opened again since hold the file from before it. */
export async function settleLateSave(keeper: string, written: KeeperEdits): Promise<void> {
  await onScreen.get(keeper)?.()
  forgetKeeperEdits(keeper, written)
}

/** Puts edits back that `forgetKeeperEdits` left out. One made since stays as it is. */
export function putBackKeeperEdits(keeper: string, dropped: KeeperEdits): void {
  put(keeper, { ...dropped, ...edits.peek().get(keeper) })
}
