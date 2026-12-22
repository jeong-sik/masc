/** What every part of the Models screen draws from. */

import { createContext, useContext } from 'react'
import { isAtRest, type Entry } from './edit-line'
import { sameTarget, type Target } from './edit'
import type { ModelSettings } from './model-types'

export interface ModelsView {
  /** What the server said. Who answers whom, and why, is read from this alone. */
  readonly stored: ModelSettings
  /** The same with the edits on top that it does not have yet. What a person can change is drawn from this. */
  readonly shown: ModelSettings
  readonly entries: readonly Entry[]
  /** The server's clock at its answer, in Unix seconds. */
  readonly now: number
  /** `false` for a session that may only look, and while the settings file waits to be read. */
  readonly editable: boolean
  readonly onNavigate: (path: string) => void
}

export const ModelsContext = createContext<ModelsView | null>(null)

export function useModels(): ModelsView {
  const view = useContext(ModelsContext)
  if (view === null) throw new Error('a part of the Models screen is drawn outside of it')
  return view
}

/** The edit of `target` that waits for the person, if there is one. */
export function restingOn(entries: readonly Entry[], target: Target): Entry | undefined {
  return entries.find((entry) => isAtRest(entry.state) && sameTarget(entry.edit.target, target))
}
