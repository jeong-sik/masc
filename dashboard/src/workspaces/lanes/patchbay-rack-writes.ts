/** One write at a time from the rack to the server, and what the reader is told when one fails. */

import { useRef, useState, type RefObject } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { ok, type Result } from '../../lib/result'
import { samePatchAuthority, storedTarget } from './patchbay-edit-rights'
import { renderPatchToml, type PatchbayPatch } from '../../patchbay/patchbay-model'
import { storageFailureMessage } from './patchbay-rack-helpers'
import type { PatchbayTransport, SavePatchOutcome } from '../../patchbay/patchbay-relay'
import { walkRefusalsMessage } from '../../patchbay/patchbay-walk-law'

export interface RackWrites {
  /** The controls that write are off. */
  readonly saving: boolean
  readonly setSaving: (saving: boolean) => void
  /** A patch is being saved or deleted. Set before the next render, so a second press in the same tick is refused. */
  readonly inFlightRef: RefObject<boolean>
  /** What the reader is told of the last write or step that failed. */
  readonly notice: string | null
  readonly setNotice: (notice: string | null) => void
}

export function useRackWrites(): RackWrites {
  const [saving, setSaving] = useState(false)
  const [notice, setNotice] = useState<string | null>(null)
  const inFlightRef = useRef(false)
  return { saving, setSaving, inFlightRef, notice, setNotice }
}

/** Every operation on the document uses the revision this edit started on.
 * The latest listing can withhold an operation but cannot advance that revision. */
export function patchWriteBase(patch: PatchbayPatch, isNew: boolean) {
  const source = patch.editBase
  const base = source?.current
  const revision = base?.id === patch.id ? base.revision : undefined
  const creating = isNew && base == null
  if (!creating && !revision) return null
  return { source, base, revision, creating }
}

/** A plan or a previous version belongs to the file whose edit began here.
 * The same document bytes can be listed under another owner. */
export function currentPatchEdit(patch: PatchbayPatch, isNew: boolean, listed: PatchbayPatch | null) {
  const start = patchWriteBase(patch, isNew)
  if (!start) return null
  if (start.creating) return listed === null ? start : null
  if (!start.base || !listed || storedTarget(listed).block !== null || listed.id !== patch.id
    || listed.revision !== start.revision || !samePatchAuthority(start.base, listed)) return null
  return start
}

/** Saves a patch over the version its edit began from. An edit is never rebased on another tab's update. A
 *  successful write can advance just the draft that submitted it, even while the rack is unmounted. */
export async function savePatchDocument(
  transport: PatchbayTransport,
  patch: PatchbayPatch,
  isNew: boolean,
): Promise<Result<SavePatchOutcome, ApiError>> {
  const start = patchWriteBase(patch, isNew)
  if (start === null) {
    return ok({ kind: 'validation_failure' as const, reason: '편집을 시작한 버전을 읽지 못했습니다. 초안을 복사하고 변경을 버린 뒤 다시 읽어 주세요.' })
  }
  const { source, base, revision, creating } = start
  const startEpoch = currentSessionEpoch()
  const res = await transport.savePatch(patch.id, renderPatchToml(patch), creating, revision)
  if (source && source.current === base && isEpochCurrent(startEpoch)
    && res.ok && res.value.kind === 'saved' && res.value.patch.id === patch.id
    && res.value.patch.revision !== revision) {
    source.current = res.value.patch
  }
  return res
}

type SaveRefusal = Exclude<SavePatchOutcome, { readonly kind: 'saved' | 'already_exists' }>

/** Why the server did not take a patch, in words. */
export function saveRefusalMessage(outcome: SaveRefusal): string {
  switch (outcome.kind) {
    case 'validation_failure':
    case 'authority_denied':
      return outcome.reason
    case 'walk_refused':
      return walkRefusalsMessage(outcome.refusals)
    case 'storage_failure':
      return storageFailureMessage(outcome.reason)
  }
}
