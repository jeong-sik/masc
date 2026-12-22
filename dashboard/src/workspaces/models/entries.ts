/** The edits of the Models screen that the settings do not have yet: where each one stands, and how the screen looks with them. */

import { partsOf, type Edit, type NewOrderForm } from './edit'
import type { ModelSettings } from './model-types'
import { heldBy, holdSame, staysOnScreen, type Held } from './parts'
import type { Refusal } from './refusals'

export type EntryState =
  | { readonly kind: 'waiting' }
  /** `on` names the revisions it was sent on: settings of any other revision already have it. */
  | { readonly kind: 'sending'; readonly on: readonly string[] }
  /** `read` says that the settings that have it were read. */
  | { readonly kind: 'saved'; readonly on: readonly string[]; readonly read: boolean }
  /** `sent` is the settings as they would have been. The refusals number the steps by them. */
  | { readonly kind: 'refused'; readonly refusals: readonly Refusal[]; readonly sent: ModelSettings }
  /** Somebody else changed the same part meanwhile. */
  | { readonly kind: 'overtaken' }
  /** What it changes is not there any more. */
  | { readonly kind: 'gone' }
  /** The settings file was changed outside MASC, and nothing is saved before it is read. */
  | { readonly kind: 'held' }
  | { readonly kind: 'failed'; readonly message: string }

export interface Entry {
  readonly id: number
  readonly edit: Edit
  readonly state: EntryState
  /** What its parts held when it was last drawn. Nothing until it is first drawn. */
  readonly ground: Held
  /** What they would hold after a save whose answer was lost. It can still arrive. */
  readonly lost: Held | null
  /** The entries that waited for the person when the person made this one or sent it again. */
  readonly seen: readonly number[]
}

export const isOnItsWay = ({ state }: Entry): boolean => state.kind === 'waiting' || state.kind === 'sending'

/** Whether an entry waits for the person. */
export const isAtRest = (entry: Entry): boolean => !isOnItsWay(entry) && entry.state.kind !== 'saved'

/** Saved, but the settings that have it did not come: until they do, the entry is what shows it. */
export const isUnread = ({ state }: Entry): boolean => state.kind === 'saved' && !state.read

/** Whether a save that was given up on is in these settings after all. */
export function hasArrived({ edit, lost }: Entry, settings: ModelSettings): boolean {
  return lost !== null && holdSame(lost, heldBy(partsOf(edit), settings))
}

/** The form of a new order whose name somebody else has. It asks for another name, and nothing is drawn for it before. */
export function formOf({ edit, state }: Entry): NewOrderForm | null {
  const isTaken = state.kind === 'gone' || (state.kind === 'refused' && state.refusals.some(({ code }) => code === 'order_exists'))
  return (isTaken && edit.form) || null
}

/** Whether an entry waits for the person with a note that says why. A new order whose name is taken has its form again instead. */
export const hasNote = (entry: Entry): boolean => isAtRest(entry) && formOf(entry) === null

/** The entries as they stand on the settings there are now: one that waits for the person can have arrived, or have nothing left to change. */
export function entriesOn(settings: ModelSettings, entries: readonly Entry[]): readonly Entry[] {
  return entries.map((entry): Entry => {
    if (!isAtRest(entry)) return entry
    if (hasArrived(entry, settings)) return { ...entry, state: { kind: 'saved', on: [], read: true } }
    return entry.edit.draw(settings) === null ? { ...entry, state: { kind: 'gone' } } : entry
  })
}

function isDrawn(entry: Entry, revision: string): boolean {
  switch (entry.state.kind) {
    case 'waiting':
      return true
    case 'sending':
      return entry.state.on.includes(revision)
    // Once the settings with it were read they say it themselves. Taking it back can bring an earlier revision again.
    case 'saved':
      return !entry.state.read && entry.state.on.includes(revision)
    case 'refused':
    case 'overtaken':
    case 'held':
    case 'failed':
      return staysOnScreen(entry.edit.target) && formOf(entry) === null
    case 'gone':
      return false
  }
}

/** The settings as the screen shows them: what the server said, and on top the edits it does not have yet. */
export function withEdits(settings: ModelSettings, entries: readonly Entry[]): ModelSettings {
  return entriesOn(settings, entries).reduce(
    (drawn, entry) => (isDrawn(entry, settings.revision) ? entry.edit.draw(drawn) ?? drawn : drawn),
    settings,
  )
}
