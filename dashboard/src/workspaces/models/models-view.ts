/** What every part of the Models screen draws from. */

import { createContext, useContext } from 'react'
import type { ModelSettings } from './model-types'

export interface ModelsView {
  /** What the server said. Who answers whom, and why, is read from this alone. */
  readonly stored: ModelSettings
  /** The server's clock at its answer, in Unix seconds. */
  readonly now: number
  /** The last read failed, so there may be newer settings than these. */
  readonly isBehind: boolean
  readonly onNavigate: (path: string) => void
}

export const ModelsContext = createContext<ModelsView | null>(null)

export function useModels(): ModelsView {
  const view = useContext(ModelsContext)
  if (view === null) throw new Error('a part of the Models screen is drawn outside of it')
  return view
}
