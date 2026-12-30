/** Edits of the patch on the rack: its controls, its walks and the picked cable. */

import { splitInJack, splitOutJack } from '../../lib/patchbay-address'
import type { CableFocus } from './patchbay-cable-focus'
import {
  cableTouches,
  isPanelSeat,
  missingPanelBoundaries,
  nextUniqueSlug,
  panelModuleKeys,
  removePanelFromPatch,
  removeUtilityFromPatch,
  removeWalkFromPatch,
  verdictSwitch,
  type PanelStep,
  type PanelStepKind,
  type PatchbayCable,
  type PatchbayControlKind,
  type PatchbayPatch,
  type PatchbayUtility,
  type PatchbayWalk,
} from '../../patchbay/patchbay-model'
import { panelKey, utilityKey, walkKey } from './patchbay-rack-helpers'
import type { CableSettings, DraftChange } from './patchbay-rack-draft'
import type { WalkChange } from './patchbay-walk-form'

const newControl = (kind: PatchbayControlKind, id: string): PatchbayUtility => (kind === 'GATE'
  ? { id, kind: 'GATE', gate: 'approval_clear', branches: [] }
  : verdictSwitch(id))

function newStep(panelPreset: string, kind: PanelStepKind, id: string): PanelStep {
  const fields = { id, panelPreset, branches: [], gate: null }
  return kind === 'COLLECT' ? { ...fields, kind, minAnswered: 1 } : {
    ...fields, kind,
    modelSeat: { order: null, instructions: '', webTools: false, maxOutputTokens: null, timeoutS: null },
  }
}

export function moduleEdits(input: {
  readonly draft: PatchbayPatch | null
  readonly cables: readonly PatchbayCable[]
  readonly focus: CableFocus
  /** The shape of the patch cannot change. */
  readonly locked: boolean
  /** The reader may write a walk now. */
  readonly writesWalks: boolean
  readonly edit: (change: DraftChange) => void
  readonly closeWalkForm: () => void
}) {
  const { draft, cables, focus, locked, writesWalks, edit } = input
  const { selectedCableId, selectCable } = focus
  /** A removed jack cannot stay picked or start a new cable. */
  const putDownCableOf = (addresses: ReadonlySet<string>) => {
    const picked = cables.find((c) => c.id === selectedCableId)
    if (picked !== undefined && cableTouches(picked, addresses)) selectCable(null)
    const source = focus.armedOutJack === null ? null : splitOutJack(focus.armedOutJack)
    if (source !== null && addresses.has(source.module)) {
      focus.dropCable()
      return
    }
    for (const input of ['pointer', 'focus'] as const) {
      const jack = focus.receivingJacks[input]
      if (jack === null) continue
      const target = splitInJack(jack)
      if (target !== null && addresses.has(target.module)) focus.leaveInJack(input, jack)
    }
  }

  return {
    addControl: (kind: PatchbayControlKind) => {
      if (locked || draft === null) return
      const id = nextUniqueSlug(kind === 'GATE' ? 'gate' : 'switch', draft.utilities.map((u) => u.id))
      edit((prev) => ({ ...prev, utilities: [...prev.utilities, newControl(kind, id)] }))
    },
    removeControl: (utilityId: string) => {
      if (locked) return
      edit((prev) => removeUtilityFromPatch(prev, utilityId))
      putDownCableOf(new Set([utilityKey(utilityId)]))
    },
    setControlGate: (utilityId: string, gate: string | null) => {
      if (locked) return
      edit((prev) => ({
        ...prev,
        utilities: prev.utilities.map((u) => (u.id === utilityId ? { ...u, gate: gate ?? 'true' } : u)),
      }))
    },

    completeBoundaries: (panelPreset: string) => {
      if (locked) return
      edit((prev) => {
        const missing = missingPanelBoundaries(panelPreset, prev.utilities)
        if (missing.length === 0) return prev
        const taken = prev.utilities.map((u) => u.id)
        const boundaries = missing.map((kind) => ({
          panelPreset, kind, branches: [], gate: null,
          id: nextUniqueSlug(kind === 'PANEL_INPUT' ? 'input' : 'output', taken),
        }))
        const dock = panelKey(panelPreset)
        return {
          ...prev,
          mounted: prev.mounted?.includes(dock) ? prev.mounted : [...(prev.mounted ?? []), dock],
          utilities: [...prev.utilities, ...boundaries],
        }
      })
    },
    addStep: (preset: string, kind: PanelStepKind, id: string) => {
      if (locked) return
      edit((prev) => {
        if (prev.utilities.some((u) => u.id === id)
          || !prev.utilities.some((u) => isPanelSeat(u) && u.panelPreset === preset)) return prev
        return { ...prev, utilities: [...prev.utilities, newStep(preset, kind, id)] }
      })
    },
    removePanel: (preset: string) => {
      if (locked || draft === null) return
      edit((prev) => removePanelFromPatch(prev, preset))
      putDownCableOf(panelModuleKeys(draft, preset))
    },
    changeStep: (seat: PanelStep) => {
      if (locked) return
      edit((prev) => ({ ...prev, utilities: prev.utilities.map((u) => u.id === seat.id ? seat : u) }))
    },

    addWalk: (walk: PatchbayWalk) => {
      if (!writesWalks) return
      edit((prev) => ({ ...prev, walks: [...prev.walks, walk] }))
      input.closeWalkForm()
    },
    changeWalk: (walkId: string, change: WalkChange) => {
      if (!writesWalks) return
      edit((prev) => ({ ...prev, walks: prev.walks.map((w) => (w.id === walkId ? { ...w, ...change } : w)) }))
    },
    removeWalk: (walkId: string) => {
      if (!writesWalks) return
      edit((prev) => removeWalkFromPatch(prev, walkId))
      putDownCableOf(new Set([walkKey(walkId)]))
    },

    changePickedCable: (fields: CableSettings) => {
      if (locked || selectedCableId === null) return
      edit({ kind: 'settings', id: selectedCableId, fields })
    },
    unplugPickedCable: () => {
      if (locked || selectedCableId === null) return
      edit({ kind: 'unplug', id: selectedCableId })
      selectCable(null)
    },
  }
}
