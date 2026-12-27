/** The cables of the patch on the rack: with the activity the server recorded, and which are not saved. */

import { useMemo } from 'react'
import { cablesWithActivity } from './patchbay-cable-activity'
import { cableSignature, type PatchbayCable, type PatchbayPatch } from '../../patchbay/patchbay-model'
import type { PatchbayPreset } from './patchbay-presets'
import type { RackDraft } from './patchbay-rack-draft'
import { NO_CABLES } from './patchbay-rack-helpers'
import type { RackSnapshot } from './patchbay-rack-snapshot'

export interface RackCables {
  /** The saved patch the rack shows; null for a new draft, a preset and a walkthrough. */
  readonly savedPatchId: string | null
  /** That patch as the last read left it. */
  readonly savedPatch: PatchbayPatch | null
  readonly savedCables: readonly PatchbayCable[]
  readonly cables: readonly PatchbayCable[]
  readonly unsavedIds: ReadonlySet<string>
}

export interface SavedPassageRoute {
  readonly patchId: string
  readonly cable: PatchbayCable
  readonly logKey: string
}

/** Passage lines belong to one patch, cable ID and pair of jacks
 * (Patchbay_passage.tally_at). A filter edit keeps that history. Reusing
 * the ID with a different end does not. Each session opens its own log. */
export function savedPassageRoute(
  { savedPatchId, savedCables }: Pick<RackCables, 'savedPatchId' | 'savedCables'>,
  selected: PatchbayCable,
  epoch: number,
): SavedPassageRoute | null {
  if (savedPatchId === null) return null
  const cable = savedCables.find(({ id }) => id === selected.id)
  if (!cable) return null
  const key = (c: PatchbayCable) => JSON.stringify([epoch, savedPatchId, c.id, c.fromJack, c.toJack])
  const logKey = key(cable)
  return key(selected) === logKey ? { patchId: savedPatchId, cable, logKey } : null
}

export function useRackCables(input: {
  readonly desk: RackDraft
  readonly preset: PatchbayPreset | null
  /** A preset preview or a walkthrough is on. */
  readonly inSandbox: boolean
  readonly patches: readonly PatchbayPatch[]
  readonly lastRead: RackSnapshot['lastRead']
  readonly epoch: number
}): RackCables {
  const { preset, patches, epoch } = input
  const { draft, isNew } = input.desk
  const readEpoch = input.lastRead.epoch
  const savedPatchId = !input.inSandbox && !isNew ? draft?.id ?? null : null
  const savedPatch = savedPatchId === null ? null : patches.find((patch) => patch.id === savedPatchId) ?? null
  const savedCables = readEpoch === epoch ? savedPatch?.cables ?? NO_CABLES : NO_CABLES
  const cables = useMemo(() => {
    if (draft === null) return NO_CABLES
    if (savedPatchId === null) return draft.cables
    return cablesWithActivity(draft.cables, savedCables)
  }, [draft, savedPatchId, savedCables])
  const unsavedIds = useMemo<ReadonlySet<string>>(() => {
    if (draft === null) return new Set()
    const stored = isNew ? undefined : patches.find((p) => p.id === draft.id)
    const saved = new Set((preset?.patch ?? stored)?.cables.map(cableSignature))
    return new Set(draft.cables.filter((c) => !saved.has(cableSignature(c))).map((c) => c.id))
  }, [draft, preset, patches, isNew])
  return { savedPatchId, savedPatch, savedCables, cables, unsavedIds }
}
