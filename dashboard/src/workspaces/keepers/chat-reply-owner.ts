/** Which response of a run owns the text of its reply. */

import type { ChatJournalTextOwner } from './types'

export interface ResponseOwner {
  readonly contentGeneration: number
  readonly streamScope: number
}

export interface CutReplyOwnership {
  readonly admitted: ResponseOwner | null
  readonly closed: ResponseOwner | null
}

export const FRESH_OWNERSHIP: CutReplyOwnership = {
  admitted: null,
  closed: null,
}

function ownerOrder(a: ResponseOwner, b: ResponseOwner): number {
  if (a.contentGeneration !== b.contentGeneration) {
    return a.contentGeneration - b.contentGeneration
  }
  return a.streamScope - b.streamScope
}

export function admitOwner(
  ownership: CutReplyOwnership,
  owner: ChatJournalTextOwner,
): { readonly accept: true; readonly ownership: CutReplyOwnership } | { readonly accept: false } {
  if (owner.kind === 'server_text') return { accept: true, ownership }
  const candidate: ResponseOwner = {
    contentGeneration: owner.contentGeneration,
    streamScope: owner.streamScope,
  }
  const closedOut = ownership.closed !== null && ownerOrder(candidate, ownership.closed) <= 0
  const precedesCurrent = ownership.admitted !== null && ownerOrder(candidate, ownership.admitted) < 0
  if (closedOut || precedesCurrent) {
    return { accept: false }
  }
  return {
    accept: true,
    ownership: { ...ownership, admitted: candidate },
  }
}

export function retireAttempt(ownership: CutReplyOwnership): CutReplyOwnership {
  let closed = ownership.closed
  if (ownership.admitted !== null) {
    if (closed === null || ownerOrder(closed, ownership.admitted) < 0) {
      closed = ownership.admitted
    }
  }
  return { admitted: null, closed }
}
