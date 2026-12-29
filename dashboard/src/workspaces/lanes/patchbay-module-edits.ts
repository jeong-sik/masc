/** Edits of the patch on the rack: its controls, its walks and the picked cable. */

import { splitInJack, splitOutJack } from '../../lib/patchbay-address'
import type { CableFocus } from './patchbay-cable-focus'
import {
  cableTouches,
  nextUniqueSlug,
  panelModuleKeys,
  removePanelFromPatch,
  removeUtilityFromPatch,
  removeWalkFromPatch,
  type ModelUtility,
  type PanelMemberKind,
  type PatchbayCable,
  type PatchbayControlKind,
  type PatchbayPatch,
  type PatchbayUtility,
  type PatchbayWalk,
} from '../../patchbay/patchbay-model'
import { utilityKey, walkKey } from './patchbay-rack-helpers'
import type { WalkChange } from './patchbay-walk-form'

const newControl = (kind: PatchbayControlKind, id: string): PatchbayUtility => (kind === 'GATE'
  ? { id, kind: 'GATE', gate: 'approval_clear', branches: [] }
  : { id, kind: 'SWITCH', gate: null, branches: ['ok=verdict:approved', 'fix=verdict:rejected'] })

function newMember(utilities: readonly PatchbayUtility[], preset: string, kind: PanelMemberKind): ModelUtility {
  const taken = utilities.flatMap((u) => 'fusionMember' in u && u.fusionPreset === preset && u.kind === kind
    ? [u.id, u.fusionMember] : [u.id])
  const id = nextUniqueSlug(kind === 'FUSION_PANEL' ? 'panel' : 'judge', taken)
  return {
    id, kind, fusionPreset: preset, fusionMember: id, branches: [], gate: null,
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
  readonly edit: (updater: (prev: PatchbayPatch) => PatchbayPatch) => void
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

    addMember: (preset: string, kind: PanelMemberKind) => {
      if (locked) return
      edit((prev) => ({ ...prev, utilities: [...prev.utilities, newMember(prev.utilities, preset, kind)] }))
    },
    removePanel: (preset: string) => {
      if (locked || draft === null) return
      edit((prev) => removePanelFromPatch(prev, preset))
      putDownCableOf(panelModuleKeys(draft, preset))
    },
    changeSeat: (seat: ModelUtility) => {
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

    changePickedCable: (fields: Partial<PatchbayCable>) => {
      if (locked || selectedCableId === null) return
      edit((prev) => ({
        ...prev,
        cables: prev.cables.map((c) => (c.id === selectedCableId ? { ...c, ...fields } : c)),
      }))
    },
    unplugPickedCable: () => {
      if (locked || selectedCableId === null) return
      edit((prev) => ({ ...prev, cables: prev.cables.filter((c) => c.id !== selectedCableId) }))
      selectCable(null)
    },
  }
}
