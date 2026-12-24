/** How far the reader is in a walkthrough, and the button that runs the current step for them. */

import { useMemo } from 'react'
import type { CableFocus } from './patchbay-cable-focus'
import type { RackDraft } from './patchbay-rack-draft'
import type { OpenMenuControl } from './patchbay-rack-menus'
import type { RackSandbox } from './patchbay-rack-sandbox'
import type { RackWrites } from './patchbay-rack-writes'
import type { ShelfView } from './patchbay-shelf-view'
import type { RequestPreview } from './patchbay-signal-preview'
import {
  applyWalkthroughStepAutofill,
  evaluateWalkthroughProgress,
  type WalkthroughProgress,
} from './patchbay-walkthrough'

interface WalkthroughRunInput {
  readonly sandbox: RackSandbox
  readonly desk: RackDraft
  readonly focus: CableFocus
  readonly menu: OpenMenuControl
  readonly view: ShelfView
  readonly writes: RackWrites
}

export interface WalkthroughRun {
  /** Null while no walkthrough is on. */
  readonly progress: WalkthroughProgress | null
  readonly runStep: (preview: RequestPreview) => void
}

export function useWalkthroughRun(input: WalkthroughRunInput): WalkthroughRun {
  const { sandbox, desk, focus, menu, view } = input
  const { walkthrough, pulsedCableIds } = sandbox
  const { draft } = desk
  const { armedOutJack, selectedCableId } = focus
  const { expanded: expandedStrips } = view
  const openPopover = menu.name
  const seen = useMemo(
    () => ({ draft, armedOutJack, selectedCableId, openPopover, expandedStrips, pulsedCableIds }),
    [draft, armedOutJack, selectedCableId, openPopover, expandedStrips, pulsedCableIds],
  )
  const progress = useMemo(
    () => (walkthrough !== null ? evaluateWalkthroughProgress(walkthrough, seen) : null),
    [walkthrough, seen],
  )

  const runStep = (preview: RequestPreview) => {
    if (walkthrough === null || draft === null) return
    const step = applyWalkthroughStepAutofill(walkthrough, seen)
    if (step.closePopover) menu.close()
    if (step.expandStripKey !== undefined) view.openCard(step.expandStripKey)
    if (step.nextDraft !== null) {
      desk.replace(step.nextDraft)
      desk.dropDelete()
      input.writes.setNotice(null)
      sandbox.forgetPulses()
    }
    if (step.armedOutJack !== undefined) {
      focus.dropCable()
      if (step.armedOutJack !== null) focus.takeCable(step.armedOutJack)
    }
    if (step.selectedCableId !== undefined) focus.selectCable(step.selectedCableId)
    if (step.triggerPulse !== undefined) preview(step.triggerPulse, step.nextDraft)
  }
  return { progress, runStep }
}
