/** What every part of the Models screen draws from. */

import { createContext, useContext, useMemo } from 'react'
import type { Edit } from './edit'
import type { ModelSettings } from './model-types'
import { modelsLine } from './models-read'
import { isUnheard, withOut } from './save-line'

export interface ModelsView {
  /** What the server said. Who answers whom, and why, is read from this alone, and a form starts from it. */
  readonly stored: ModelSettings
  /** The same with the change that is out. What stands on the screen is drawn from this. */
  readonly shown: ModelSettings
  /** The server's clock at its answer, in Unix seconds. */
  readonly now: number
  /** `false` for a session that may only look. */
  readonly mayChange: boolean
  /** The last read failed, so there may be newer settings than these. */
  readonly isBehind: boolean
  /** The settings have to be read before anything is saved: they are behind, or their file was changed outside MASC. */
  readonly isBlocked: boolean
  /** Aborted once the settings are another file than the one a model is chosen from now. */
  readonly fileChanged: AbortSignal
  /** Whether a change can go out now. None can while another one is out. What is open stays open. */
  readonly canChange: boolean
  /** Nobody knows yet whether the change that is out is saved. */
  readonly isUnheard: boolean
  /** Sends a change that is made without a form, and returns whether it went out. The screen says it when it is not saved. */
  readonly change: (edit: Edit) => boolean
  readonly onNavigate: (path: string) => void
}

export const ModelsContext = createContext<ModelsView | null>(null)

export function useModels(): ModelsView {
  const view = useContext(ModelsContext)
  if (view === null) throw new Error('a part of the Models screen is drawn outside of it')
  return view
}

export function useModelsView(read: Pick<ModelsView, 'stored' | 'now' | 'mayChange' | 'isBehind' | 'onNavigate'>): ModelsView {
  const { stored, mayChange, isBehind } = read
  const out = modelsLine.now.value
  const shown = useMemo(() => withOut(stored, out), [stored, out])
  const isBlocked = isBehind || typeof stored.changedRevision === 'string'
  const canChange = mayChange && !isBlocked && out === null
  const change = (edit: Edit): boolean => {
    if (canChange) void modelsLine.save(edit)
    return canChange
  }
  return { ...read, shown, isBlocked, fileChanged: modelsLine.fileChanged.value, canChange, isUnheard: isUnheard(out), change }
}
