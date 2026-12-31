/** What Escape puts away on the rack, one thing a press. */

import { useShortcutHandler } from '../../core/shortcut-dispatcher'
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
  useShortcutHandler(
    sheetOpened ? 'modal' : 'workspace',
    (event) => {
      // A key something nearer the reader already handled, such as the module card's Esc, is not the rack's.
      if (!isDismissEscape(event) || yields) return false
      if (sheetOpened) {
        // Keep Escape in this layer while the save is pending, including
        // the browser's default cancel action on a held key.
        event.preventDefault()
        if (!event.repeat) closeSheet()
        return true
      }
      // An open dialog still owns Escape if its focused control is removed
      // or disabled and the key lands on document.body. The preset dialog
      // above is the only one whose close action belongs to the rack.
      if (event.repeat) return false
      if (event.target instanceof Element && event.target.getAttribute('aria-controls') === keeperCardId) {
        event.preventDefault()
        closeKeeperCard()
        return true
      }
      if (armedOutJack !== null) { dropCable(); return true }
      if (confirmsDelete) { dropDelete(); return true }
      if (keeperCardOpen) { closeKeeperCard(); return true }
      if (selectedCableId !== null || pinnedFlowId !== null) { dismissCableSettings(); return true }
      if (renaming) { closeRename(); return true }
      if (namingPatch) { setNewPatch(null); return true }
      if (namingGroup) { closeNewGroup(); return true }
      if (walkFormOpen) { closeWalk(); return true }
      if (practising) return false
      if (leaveSandbox !== null) { leaveSandbox(); return true }
      if (fullscreen) { closeFullscreen(); return true }
      return false
    },
    {
      id: 'lanes:patchbay-rack-escape',
      allowInEditable: true,
      excludeModalElement: sheetOpened
        ? () => input.presetSheet.panelRef.current?.closest('dialog') ?? input.presetSheet.panelRef.current
        : undefined,
    },
  )
}
