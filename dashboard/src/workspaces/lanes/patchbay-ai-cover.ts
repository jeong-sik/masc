/** Makes a cover picture for the patch on the rack. The picture lands in the draft; a save keeps it. */

import { useState, type RefObject } from 'react'
import { pushShellToast } from '../../shell/shell-state'
import {
  AI_COVER_EXHAUSTED_NOTE,
  isAiCoverQuotaExhausted,
  tripAiCoverQuotaCircuitBreaker,
} from './lane-head-tile'
import type { ResolvedPatchIdentity } from './lane-identity'
import type { PatchbayPatch } from '../../patchbay/patchbay-model'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { WALKTHROUGH_AI_COVER_NOTE } from './patchbay-walkthrough'

export interface AiCover {
  readonly available: boolean
  readonly quotaExhausted: boolean
  readonly generating: boolean
  readonly note: string | null
  /** Undefined where no cover can be made. */
  readonly onGenerate: (() => void) | undefined
}

export function useAiCover(input: {
  readonly draft: PatchbayPatch | null
  readonly identity: ResolvedPatchIdentity | null
  /** The reader may change the patch as an operator. */
  readonly canEdit: boolean
  readonly inWalkthrough: boolean
  /** The server has a picture model. */
  readonly available: boolean
  readonly transport: PatchbayTransport
  readonly mountedRef: RefObject<boolean>
  /** The patch on the rack now, for an answer that comes late. */
  readonly currentPatchId: () => string | undefined
  readonly onCover: (patchId: string, coverUrl: string) => void
}): AiCover {
  const { draft, identity, inWalkthrough, available, transport, mountedRef } = input
  const [generating, setGenerating] = useState(false)
  const [quotaTripped, setQuotaTripped] = useState(() => isAiCoverQuotaExhausted())
  const [note, setNote] = useState<string | null>(null)
  const quotaExhausted = quotaTripped || isAiCoverQuotaExhausted()

  const run = async () => {
    if (draft === null || identity === null || !input.canEdit || inWalkthrough || !available
      || quotaTripped || isAiCoverQuotaExhausted() || generating || transport.generateLaneCover === undefined) {
      return
    }
    setGenerating(true)
    setNote(null)
    const targetPatchId = draft.id
    const res = await transport.generateLaneCover({ title: draft.name.trim() || draft.id, archetype: identity.archetype })
    if (!mountedRef.current) return
    setGenerating(false)
    if (input.currentPatchId() !== targetPatchId) return
    if (!res.ok) {
      setNote(res.error.message.trim() || '일시적 통신 오류로 생성하지 못했습니다. 다시 시도하세요.')
      return
    }
    switch (res.value.kind) {
      case 'generated':
        input.onCover(targetPatchId, res.value.coverUrl)
        setNote(null)
        pushShellToast('AI 커버가 생성되었습니다. 저장을 눌러 반영하세요.', 'success')
        return
      case 'unavailable':
        tripAiCoverQuotaCircuitBreaker()
        setQuotaTripped(true)
        setNote(`${AI_COVER_EXHAUSTED_NOTE}: ${res.value.reason}`)
        return
      case 'validation_failure':
        setNote(res.value.reason)
        return
    }
  }

  return {
    available,
    quotaExhausted,
    generating,
    note: inWalkthrough ? WALKTHROUGH_AI_COVER_NOTE : note,
    onGenerate: transport.generateLaneCover !== undefined && !inWalkthrough ? () => { void run() } : undefined,
  }
}
