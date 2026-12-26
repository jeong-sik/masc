/**
 * Which drawing of a patch the Lanes stages show.
 *
 * A patch the reader has not edited carries the layout the server sent with
 * it. An edited one is sent to `Query.patchbayDraft` as it stands, and the
 * answer is drawn: this screen holds no copy of the layout rules.
 */

import { useEffect, useMemo, useState } from 'react'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { renderPatchToml, type PatchbayPatch, type PatchbayRackLayout } from '../../patchbay/patchbay-model'
import type { DraftViewOutcome, PatchbayTransport } from '../../patchbay/patchbay-relay'

export type StageReading =
  | { readonly kind: 'none' }
  /** `behind` is true while a newer edit of the same patch is being read. */
  | { readonly kind: 'drawn'; readonly patch: PatchbayPatch; readonly layout: PatchbayRackLayout; readonly behind: boolean }
  | { readonly kind: 'reading' }
  | { readonly kind: 'refused'; readonly reason: string }
  | { readonly kind: 'failed'; readonly message: string }
  /** The patch is edited and this transport cannot ask the server about it. */
  | { readonly kind: 'unreadable' }

interface DraftAnswer {
  readonly patchId: string
  readonly toml: string
  readonly res: Result<DraftViewOutcome, ApiError>
}

export function useStageReading(
  patch: PatchbayPatch | null,
  edited: boolean,
  viewDraft: PatchbayTransport['viewDraft'],
): StageReading {
  const toml = useMemo(() => (patch === null ? null : renderPatchToml(patch)), [patch])
  const patchId = patch?.id ?? null
  const carried = patch !== null && !edited && patch.layout !== undefined ? patch.layout : null
  const asks = patchId !== null && toml !== null && carried === null && viewDraft !== undefined
  const [answer, setAnswer] = useState<DraftAnswer | null>(null)

  useEffect(() => {
    if (!asks || viewDraft === undefined || patchId === null || toml === null) return undefined
    const controller = new AbortController()
    void viewDraft(patchId, toml, controller.signal).then((res) => {
      if (!controller.signal.aborted) setAnswer({ patchId, toml, res })
    })
    return () => controller.abort()
  }, [asks, viewDraft, patchId, toml])

  if (patch === null) return { kind: 'none' }
  if (carried !== null) return { kind: 'drawn', patch, layout: carried, behind: false }
  if (viewDraft === undefined) return { kind: 'unreadable' }
  if (answer === null || answer.patchId !== patch.id) return { kind: 'reading' }
  const current = answer.toml === toml
  if (!answer.res.ok) return current ? { kind: 'failed', message: answer.res.error.message } : { kind: 'reading' }
  const outcome = answer.res.value
  switch (outcome.kind) {
    case 'validation_failure':
      return current ? { kind: 'refused', reason: outcome.reason } : { kind: 'reading' }
    case 'viewed':
      if (outcome.patch.layout === undefined) {
        return current ? { kind: 'failed', message: '서버가 단 배치를 보내지 않았습니다' } : { kind: 'reading' }
      }
      return { kind: 'drawn', patch: outcome.patch, layout: outcome.patch.layout, behind: !current }
  }
}
