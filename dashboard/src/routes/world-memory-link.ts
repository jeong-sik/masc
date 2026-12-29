import { MEMORY_HISTORY_PATH } from './paths'

/** An event is a log position. It need not be a claim revision. */
export function worldMemoryEventHref(seq: number) {
  return `#${MEMORY_HISTORY_PATH}&change=${seq}`
}

// worldMemoryDiff uses GraphQL Int for both ends of its inclusive range.
export function isWorldMemorySequence(seq: number | null | undefined): seq is number {
  return seq != null && Number.isInteger(seq) && seq > 0 && seq <= 2_147_483_647
}

export function readWorldMemoryEvent(value: string): number | null {
  const seq = coordinate(value)
  return isWorldMemorySequence(seq) ? seq : null
}

interface WorldMemoryLinkVersion {
  readonly revision: number
  readonly seq: number
}

export interface WorldMemoryReplyLink {
  readonly claimId: string
  readonly version: WorldMemoryLinkVersion | null
}

function coordinate(value: string | undefined): number | null {
  if (!value || !/^[1-9]\d*$/.test(value)) return null
  const number = Number(value)
  return Number.isSafeInteger(number) ? number : null
}

export function readWorldMemoryReplyLink(claim: string | undefined, revision: string | undefined, seq: string | undefined): WorldMemoryReplyLink | null {
  const claimId = claim?.trim()
  if (!claimId || (revision === undefined && seq === undefined)) return null
  const version = coordinate(revision)
  const updatedSeq = coordinate(seq)
  return { claimId, version: version !== null && updatedSeq !== null ? { revision: version, seq: updatedSeq } : null }
}

export function worldMemoryReplyHref({ factId, revision, updatedSeq }: {
  readonly factId: string
  readonly revision: number
  readonly updatedSeq: number
}): string {
  return `#/knowledge/memory?${new URLSearchParams({ claim: factId, claim_revision: String(revision), claim_seq: String(updatedSeq) })}`
}
