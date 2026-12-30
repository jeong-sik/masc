/** One write at a time from the rack to the server, and what the reader is told when one fails. */

import { useCallback, useRef, useState, type RefObject } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { ok, type Result } from '../../lib/result'
import { isModelUtility, panelStepProblem, renderPatchToml, type PatchbayPatch } from '../../patchbay/patchbay-model'
import { storageFailureMessage } from './patchbay-rack-helpers'
import type { PatchbayTransport, SavePatchOutcome } from '../../patchbay/patchbay-relay'
import { walkRefusalsMessage } from '../../patchbay/patchbay-walk-law'
import { patchWriteBase } from './patchbay-edit-rights'

type RackNotice = { readonly kind: 'notice' | 'saveFailure'; readonly message: string }

export interface RackWrites {
  /** The controls that write are off. */
  readonly saving: boolean
  readonly setSaving: (saving: boolean) => void
  /** A patch is being saved or deleted. Set before the next render, so a second press in the same tick is refused. */
  readonly inFlightRef: RefObject<boolean>
  /** What the reader is told of the last write or step that failed. */
  readonly notice: RackNotice | null
  readonly saveFailed: (message: string) => void
  readonly setNotice: (notice: string | null) => void
}

export function useRackWrites(): RackWrites {
  const [saving, setSaving] = useState(false)
  const [notice, show] = useState<RackNotice | null>(null)
  const setNotice = useCallback((message: string | null) =>
    show(message === null ? null : { kind: 'notice', message }), [])
  const saveFailed = useCallback((message: string) => show({ kind: 'saveFailure', message }), [])
  const inFlightRef = useRef(false)
  return { saving, setSaving, inFlightRef, notice, setNotice, saveFailed }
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
  for (const seat of patch.utilities) {
    if (!isModelUtility(seat) && seat.kind !== 'COLLECT') continue
    const problem = panelStepProblem(seat)
    if (problem !== null) {
      return ok({ kind: 'validation_failure' as const, reason: `모델 흐름 · ${seat.id} — ${problem.reason}` })
    }
  }
  const startEpoch = currentSessionEpoch()
  const res = await transport.savePatch(patch.id, renderPatchToml(patch), start.creating, start.revision)
  if (start.source && start.source.current === start.base && isEpochCurrent(startEpoch)
    && res.ok && res.value.kind === 'saved' && res.value.patch.id === patch.id
    && res.value.patch.revision !== start.revision) {
    start.source.current = res.value.patch
  }
  return res
}

type SaveRefusal = Exclude<SavePatchOutcome, { readonly kind: 'saved' | 'already_exists' }>

/** Why the server did not take a patch, in words. */
export function saveRefusalMessage(outcome: SaveRefusal): string {
  switch (outcome.kind) {
    case 'revision_conflict':
      return '원본이 변경되었거나 사라져 저장하지 않았습니다. 초안을 보관한 뒤 최신 저장본을 확인하세요.'
    case 'validation_failure':
    case 'authority_denied':
      return outcome.reason
    case 'walk_refused':
      return walkRefusalsMessage(outcome.refusals)
    case 'storage_failure':
      return storageFailureMessage(outcome.reason)
  }
}
