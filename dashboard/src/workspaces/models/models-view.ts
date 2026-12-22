/** What every part of the Models screen draws from. */

import { createContext, useContext } from 'react'
import { hasNote, type Entry } from './entries'
import { orderNamed, type ModelSettings } from './model-types'
import { sameTarget, type Target } from './parts'

export interface ModelsView {
  /** What the server said. Who answers whom, and why, is read from this alone. */
  readonly stored: ModelSettings
  /** The same with the edits on top that it does not have yet. What a person can change is drawn from this. */
  readonly shown: ModelSettings
  /** The edits as they stand on `stored`. */
  readonly entries: readonly Entry[]
  /** The server's clock at its answer, in Unix seconds. */
  readonly now: number
  /** `false` for a session that may only look. */
  readonly mayChange: boolean
  /** `false` as well while the settings file waits to be read. What is open then stays open, and nothing more is opened. */
  readonly editable: boolean
  readonly onNavigate: (path: string) => void
}

export const ModelsContext = createContext<ModelsView | null>(null)

export function useModels(): ModelsView {
  const view = useContext(ModelsContext)
  if (view === null) throw new Error('a part of the Models screen is drawn outside of it')
  return view
}

/** The edits of `target` that wait for the person and have a note for that. */
export function restingOn(entries: readonly Entry[], target: Target): readonly Entry[] {
  return entries.filter((entry) => hasNote(entry) && sameTarget(entry.edit.target, target))
}

/** Whether an order can be used. One that was made here and could not be saved is only there to be put right. */
export function isUsable({ stored, entries }: ModelsView, order: string): boolean {
  return orderNamed(stored, order) !== undefined || restingOn(entries, { kind: 'order', order }).length === 0
}
