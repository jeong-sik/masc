/** What Escape puts away on the rack, one thing a press. */

import { useEffect } from 'react'
import { isDismissEscape } from '../../lib/keyboard'
import type { CableFocus } from './patchbay-cable-focus'
import type { PresetSheetState } from './patchbay-preset-apply'
import type { RackDraft } from './patchbay-rack-draft'
import type { RackForms } from './patchbay-rack-forms'

export interface RackEscapeInput {
  /** A menu or the Keeper create dialog is open. It closes on its own Escape, so the rack keeps its state. */
  readonly yields: boolean
  readonly presetSheet: PresetSheetState
  readonly keeperCard: { readonly id: string; readonly open: boolean; readonly close: () => void }
  readonly focus: CableFocus
  readonly dismissCableSettings: () => void
  readonly desk: RackDraft
  readonly forms: RackForms
  readonly walkFormOpen: boolean
  /** On a practice page Escape dismisses selections only. Leaving the page is a navigation. */
  readonly practising: boolean
  /** Leaves the preset or the walkthrough on the rack; null while there is none. Stable otherwise. */
  readonly leaveSandbox: (() => void) | null
  readonly fullscreen: boolean
  /** Stable. */
  readonly closeFullscreen: () => void
}

export function useRackEscape(input: RackEscapeInput): void {
  const { yields, practising, walkFormOpen, leaveSandbox, fullscreen, closeFullscreen } = input
  const { opened: sheetOpened, close: closeSheet } = input.presetSheet
  const { id: keeperCardId, open: keeperCardOpen, close: closeKeeperCard } = input.keeperCard
  const { armedOutJack, dropCable, selectedCableId, pinnedFlowId } = input.focus
  const { dismissCableSettings } = input
  const { confirmsDelete, dropDelete } = input.desk
  const { setNewPatch, closeRename, closeNewGroup, closeWalk } = input.forms
  const renaming = input.forms.rename !== null
  const namingPatch = input.forms.newPatch !== null
  const namingGroup = input.forms.newGroup !== null
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      // A key something nearer the reader already handled, such as the module card's Esc, is not the rack's.
      if (!isDismissEscape(event) || yields) return
      // The native comparison dialog owns Escape even if the key targets body.
      if (document.querySelector('dialog[data-pb-version-review][open]')) return
      if (sheetOpened) {
        // Keep Escape in this layer while the save is pending, including
        // the browser's default cancel action on a held key.
        event.preventDefault()
        if (!event.repeat) closeSheet()
        return
      }
      if (event.repeat) return
      if (event.target instanceof Element && event.target.getAttribute('aria-controls') === keeperCardId) {
        event.preventDefault()
        closeKeeperCard()
      } else if (armedOutJack !== null) dropCable()
      else if (confirmsDelete) dropDelete()
      else if (keeperCardOpen) closeKeeperCard()
      else if (selectedCableId !== null || pinnedFlowId !== null) dismissCableSettings()
      else if (renaming) closeRename()
      else if (namingPatch) setNewPatch(null)
      else if (namingGroup) closeNewGroup()
      else if (walkFormOpen) closeWalk()
      else if (practising) return
      else if (leaveSandbox !== null) leaveSandbox()
      else if (fullscreen) closeFullscreen()
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [
    yields,
    sheetOpened,
    closeSheet,
    keeperCardId,
    keeperCardOpen,
    closeKeeperCard,
    armedOutJack,
    dropCable,
    confirmsDelete,
    dropDelete,
    selectedCableId,
    pinnedFlowId,
    dismissCableSettings,
    renaming,
    closeRename,
    namingPatch,
    setNewPatch,
    namingGroup,
    closeNewGroup,
    walkFormOpen,
    closeWalk,
    practising,
    leaveSandbox,
    fullscreen,
    closeFullscreen,
  ])
}
