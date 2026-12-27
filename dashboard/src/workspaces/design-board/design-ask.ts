import { signal } from '@preact/signals-react'
import { designAskLink } from '../../routes/paths'
import type { AskPlace, LaneAddonAskRow } from '../runtime/types'

export const DESIGN_STUDIO = 'design-studio'

/** The question that a board has open, by `addonAskKey`. The strip above the page offers the others meanwhile. */
export const askOnBoard = signal<string | null>(null)

/** The question list carries the live package, so the shell does not
 *  have to read every installation's rows to find the board. */
export function boardOfAsk(ask: LaneAddonAskRow): AskPlace | undefined {
  if (ask.addon_id !== DESIGN_STUDIO) return undefined
  return { path: designAskLink(ask.declaration_id, ask.ask_id), label: '그림 보고 고르기' }
}
