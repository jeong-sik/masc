import { signal } from '@preact/signals-react'
import { holdUnsaved } from '../../core/unsaved'
import type { Change, Receipt } from './skill-marketplace-api'
import type { Source } from './skill-marketplace-sources'

/** Stay on the revision the operator saw, even if the route is unmounted
 * and a later inventory shows another revision. No paths go to storage. */
export interface MarketDraft {
  readonly source: Source
  readonly revision: string
  readonly id: string
  readonly chosen: readonly string[]
}

type Work =
  | { kind: 'idle' }
  | { kind: 'editing'; draft: MarketDraft }
  | { kind: 'saving'; source: Source; draft: MarketDraft | null }
  | { kind: 'failed'; source: Source; draft: MarketDraft | null; message: string }
  | { kind: 'saved'; source: Source; change: Change; receipt: Receipt }

export const marketWork = signal<Work>({ kind: 'idle' })
export function hasUnsavedMarketWork(work: Work) {
  return work.kind === 'saving' || ('draft' in work && work.draft !== null)
}

holdUnsaved({
  isHeld: () => hasUnsavedMarketWork(marketWork.peek()),
  forget: () => { marketWork.value = { kind: 'idle' } },
})
