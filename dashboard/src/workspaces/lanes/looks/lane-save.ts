/** Saves a flow, or takes one back out, and says what the server holds after it. */

import { currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { renderPatchToml, type PatchbayPatch } from '../../../patchbay/patchbay-model'
import { savePatchDocument, saveRefusalMessage } from '../patchbay-rack-writes'
import type { PatchbayTransport } from '../../../patchbay/patchbay-relay'
import { CHANGED_ELSEWHERE } from './lane-plan'

export type SaveEnd =
  | { readonly kind: 'saved'; readonly patch: PatchbayPatch }
  | { readonly kind: 'id_taken'; readonly id: string }
  /** `why` is what the server said, in its own language. */
  | { readonly kind: 'refused'; readonly words: string; readonly why: string | null }
  /** Another person or workspace is signed in by now. */
  | { readonly kind: 'left' }

export interface FlowSaves {
  readonly save: (next: PatchbayPatch, isNew: boolean, over: string | undefined) => Promise<SaveEnd>
  readonly remove: (made: PatchbayPatch, revision: string) => Promise<SaveEnd>
}

const refused = (words: string, why: string | null = null): SaveEnd => ({ kind: 'refused', words, why })

const NOT_KNOWN = refused('저장됐는지 확인하지 못했습니다.')
const NOT_ALLOWED = refused('이 흐름을 바꿀 권한이 없습니다.')
const diskFailed = (why: string) => refused('저장하지 못했습니다. 서버가 디스크에 쓰지 못했습니다.', why)

export function createFlowSaves({ transport, flowNow, readAgain, keep }: {
  readonly transport: PatchbayTransport
  readonly flowNow: (id: string) => PatchbayPatch | undefined
  /** False when the flows could not be read again, and `flowNow` still answers from what was read before. */
  readonly readAgain: () => Promise<boolean>
  /** This is what the server holds, and it could not be read: the next save goes over it. */
  readonly keep: (saved: PatchbayPatch) => void
}): FlowSaves {
  /** A conflict comes as a validation failure like any other, so the version that is read now tells them apart. */
  const refusedOver = (now: PatchbayPatch | undefined, over: string | undefined, reason: string): SaveEnd =>
    (now?.revision === over ? refused('저장하지 못했습니다. 서버가 거절했습니다.', reason) : refused(CHANGED_ELSEWHERE))

  const save: FlowSaves['save'] = async (next, isNew, over) => {
    const epoch = currentSessionEpoch()
    const res = await savePatchDocument(transport, next, isNew)
    const read = isEpochCurrent(epoch) && await readAgain()
    if (!isEpochCurrent(epoch)) return { kind: 'left' }
    const now = flowNow(next.id)
    if (!res.ok) {
      // No answer came, so the flow that is read now says whether it was saved.
      const arrived = now !== undefined && now.revision !== over && renderPatchToml(now) === renderPatchToml(next)
      if (arrived) return { kind: 'saved', patch: now }
      return read ? refusedOver(now, over, res.error.message) : NOT_KNOWN
    }
    switch (res.value.kind) {
      case 'saved':
        if (!read) keep(res.value.patch)
        return { kind: 'saved', patch: res.value.patch }
      case 'already_exists': return { kind: 'id_taken', id: res.value.id }
      case 'validation_failure': return refusedOver(now, over, res.value.reason)
      case 'authority_denied': return NOT_ALLOWED
      case 'walk_refused': return refused(saveRefusalMessage(res.value))
      case 'storage_failure': return diskFailed(res.value.reason)
    }
  }

  const remove: FlowSaves['remove'] = async (made, revision) => {
    const epoch = currentSessionEpoch()
    const res = await transport.deletePatch(made.id, revision)
    const read = isEpochCurrent(epoch) && await readAgain()
    if (!isEpochCurrent(epoch)) return { kind: 'left' }
    const now = flowNow(made.id)
    if (!res.ok) {
      if (!read) return NOT_KNOWN
      return now === undefined ? { kind: 'saved', patch: made } : refusedOver(now, revision, res.error.message)
    }
    switch (res.value.kind) {
      case 'deleted':
      case 'not_found': return { kind: 'saved', patch: made }
      case 'validation_failure': return refusedOver(now, revision, res.value.reason)
      case 'authority_denied': return NOT_ALLOWED
      case 'storage_failure': return diskFailed(res.value.reason)
    }
  }

  return { save, remove }
}
