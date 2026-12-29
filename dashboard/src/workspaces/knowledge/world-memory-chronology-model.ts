/**
 * The World log's changes as the chronology shows them: each with the memory it touched, when that memory is still
 * shared, and an added relation with the two memories it joins.
 */

import { graphql, readInlineData } from 'relay-runtime'
import type {
  WorldMemoryChronologyModel_diff$data,
  WorldMemoryChronologyModel_diff$key,
} from '../../__generated__/WorldMemoryChronologyModel_diff.graphql'
import type { WorldEdgeKind, WorldMemoryEdge } from './memory-graph-model'
import type { WorldClaimRow } from './types'

const diffFragment = graphql`
  fragment WorldMemoryChronologyModel_diff on WorldMemoryDiff @inline {
    observedRev
    missingEvidence
    retainedFromSeq
    range {
      fromUnix
      toUnix
    }
    changes {
      __typename
      ... on WorldMemoryDiffClaimChange {
        seq
        recordedAt
        kind
        claimId
        revision
        actor
        summary
        claim
        previousClaim
        currentRef { claimId revision category }
      }
      ... on WorldMemoryDiffAddedEdge {
        seq
        recordedAt
        fromFactId
        currentRef { claimId revision category }
        replacement {
          predecessorFactId
          predecessorClaim
          successorClaim
        }
        endpoints {
          toFactId
          fromClaim
          toClaim
          kind
          reason
        }
      }
      ... on WorldMemoryDiffUpdatedIndex {
        seq
        recordedAt
        targetId
      }
    }
  }
`

type Change = WorldMemoryChronologyModel_diff$data['changes'][number]
type ClaimChange = Extract<Change, { readonly __typename: 'WorldMemoryDiffClaimChange' }>
type AddedEdge = Extract<Change, { readonly __typename: 'WorldMemoryDiffAddedEdge' }>

export const WORLD_MEMORY_CHANGE_LABELS = {
  added: '추가',
  updated: '수정',
  retracted: '철회',
  edge_added: '관계 추가',
  index_upserted: '색인 갱신',
}

export interface WorldMemoryChronicleRelation {
  readonly kind: WorldEdgeKind
  readonly sourceTitle: string
  readonly resultTitle: string
  readonly reason?: string
  /** The replaced memory. It is no longer on the map, and the log gave both sentences. */
  readonly retiredPredecessorId?: string
}

/** A change selected by its log number can predate recorded timestamps. */
export interface WorldMemoryLogEntry {
  /** The change's number in the World log, shown as `r<seq>`. No two changes share one. */
  readonly seq: number
  readonly kind: keyof typeof WORLD_MEMORY_CHANGE_LABELS
  readonly timestampSec: number | null
  /** What the change touched. Of a relation it is the raw `from` end, which may no longer be shared. */
  readonly factId: string
  /** The version of the memory that the change wrote. */
  readonly revision: number | null
  readonly claimLabel: string | null
  readonly previousClaimText: string | null
  readonly summary: string | null
  readonly authorKeeper: string | null
  readonly category: string | null
  /** The memory the change touched, when it is on the map now. */
  readonly currentClaimId: string | null
  readonly currentRevision?: number | null
  readonly relation?: WorldMemoryChronicleRelation
  /** The map and log could not yet establish one reader-visible revision. */
  readonly relationReadMismatch?: boolean
}

export interface WorldMemoryChronicleEvent extends WorldMemoryLogEntry {
  readonly timestampSec: number
}

export function chronicleDisplayFactId(event: WorldMemoryChronicleEvent): string | null {
  return event.kind === 'edge_added' ? null : event.factId
}

export const RELATION_GAP_NOTICE = '관계를 기록한 당시 두 문장을 확인할 수 없습니다.'
export const RELATION_READ_NOTICE = '지도와 변경 기록의 조회 시점이 일치할 때까지 관계 문장을 숨깁니다.'

export function missingRelation(event: WorldMemoryLogEntry): boolean {
  return event.kind === 'edge_added' && !event.relation
}

/** The sentence of the raw "from" memory at this change. A contradiction
 * keeps the recorded order, while directed edges are read cause first. */
export function recordedStatement(event: WorldMemoryLogEntry): string | null {
  const { relation } = event
  if (!relation) return event.claimLabel ?? event.summary
  return relation.kind === 'contradicts' ? relation.sourceTitle : relation.resultTitle
}

export interface WorldMemoryHistory {
  readonly events: readonly WorldMemoryLogEntry[]
  readonly rangeStartSec: number | null
  readonly rangeEndSec: number | null
  /** Changes of the range whose evidence the log no longer holds. They are not among `events`. */
  readonly missingEvidence: number
  /** The first change the log still holds. */
  readonly retainedFromSeq: number | null
}

export interface WorldMemoryChronology extends WorldMemoryHistory {
  /** Only dated changes, newest first. */
  readonly events: readonly WorldMemoryChronicleEvent[]
}

export interface WorldMemoryRelationRevisionRef {
  readonly seq: number
  /** The ledger's raw from_fact_id, before display direction is applied. */
  readonly factId: string
}

/** The shared memory that the changes are read against. */
export interface WorldMemoryNow {
  readonly claims: ReadonlyMap<string, WorldClaimRow>
  /** By the change that added the relation. */
  readonly edges: ReadonlyMap<number, WorldMemoryEdge>
  /** The log's last change when this map was read. `undefined` while the map may be behind. */
  readonly observedRev: number | undefined
}

export function indexWorldMemoryNow(
  claims: readonly WorldClaimRow[],
  edges: readonly WorldMemoryEdge[],
  observedRev: number | undefined,
): WorldMemoryNow {
  const edgesBySeq = new Map<number, WorldMemoryEdge>()
  for (const edge of edges) if (edge.createdSeq !== null) edgesBySeq.set(edge.createdSeq, edge)
  return { claims: new Map(claims.map((claim) => [claim.claimId, claim])), edges: edgesBySeq, observedRev }
}

export function visibleRelation(edge: WorldMemoryEdge, claims: WorldMemoryNow['claims']): boolean {
  return claims.has(edge.fromFactId) && claims.has(edge.toFactId)
}

function currentAtRead(id: string, ref: ClaimChange['currentRef'], map?: WorldMemoryNow) {
  // An explicit map belongs to the graph overlay. The reader uses the
  // server's active, shared reference from the history transaction itself.
  return map ? map.claims.get(id) : ref?.claimId === id ? ref : undefined
}

function claimEvent(change: ClaimChange, now?: WorldMemoryNow): WorldMemoryLogEntry | null {
  const current = currentAtRead(change.claimId, change.currentRef, now)
  const event = {
    seq: change.seq,
    timestampSec: change.recordedAt ?? null,
    factId: change.claimId,
    revision: change.revision,
    summary: change.summary,
    authorKeeper: change.actor,
    category: current?.category ?? null,
    currentClaimId: current?.claimId ?? null, currentRevision: current?.revision ?? null,
  }
  const before = change.previousClaim ?? null
  switch (change.kind) {
    case 'ADDED':
      return { ...event, kind: 'added', claimLabel: change.claim, previousClaimText: null }
    case 'UPDATED':
      return {
        ...event,
        kind: 'updated',
        claimLabel: change.claim,
        previousClaimText: before === change.claim ? null : before,
      }
    case 'RETRACTED':
      return { ...event, kind: 'retracted', claimLabel: before ?? change.claim, previousClaimText: null }
    default: {
      const unnamed: '%future added value' = change.kind
      void unnamed
      return null
    }
  }
}

export function readEdgeKind(kind: NonNullable<AddedEdge['endpoints']>['kind']): WorldEdgeKind | null {
  switch (kind) {
    case 'SUPERSEDES': return 'supersedes'
    case 'REFINES': return 'refines'
    case 'CONTRADICTS': return 'contradicts'
    default: {
      const unnamed: '%future added value' = kind
      void unnamed
      return null
    }
  }
}

function relationOf(change: AddedEdge, now: WorldMemoryNow | undefined, readsAgree: boolean): WorldMemoryChronicleRelation | undefined {
  // A graph overlay must also confirm it has the corresponding map.
  if (!readsAgree) return undefined
  if (change.replacement) {
    return {
      kind: 'supersedes',
      sourceTitle: change.replacement.predecessorClaim,
      resultTitle: change.replacement.successorClaim,
      retiredPredecessorId: change.replacement.predecessorFactId,
    }
  }
  const pair = change.endpoints
  if (!pair || pair.toFactId === change.fromFactId) return undefined
  const edge = now?.edges.get(change.seq)
  if (now && (!edge || edge.fromFactId !== change.fromFactId || edge.toFactId !== pair.toFactId
    || !visibleRelation(edge, now.claims))) return undefined
  const kind = edge?.kind ?? readEdgeKind(pair.kind)
  if (!kind) return undefined
  const [sourceTitle, resultTitle] = kind === 'contradicts'
    ? [pair.fromClaim, pair.toClaim] : [pair.toClaim, pair.fromClaim]
  return { kind, sourceTitle, resultTitle, reason: edge?.reason ?? pair.reason }
}

const NO_CLAIM = {
  revision: null, claimLabel: null, previousClaimText: null, summary: null, authorKeeper: null, category: null,
  currentClaimId: null,
} as const

function chronicleEvent(change: Change, now: WorldMemoryNow | undefined, readsAgree: boolean): WorldMemoryLogEntry | null {
  switch (change.__typename) {
    case 'WorldMemoryDiffClaimChange':
      return claimEvent(change, now)
    case 'WorldMemoryDiffAddedEdge': {
      const current = currentAtRead(change.fromFactId, change.currentRef, now)
      return {
        ...NO_CLAIM,
        seq: change.seq,
        kind: 'edge_added',
        timestampSec: change.recordedAt ?? null,
        factId: change.fromFactId,
        category: current?.category ?? null,
        currentClaimId: current?.claimId ?? null, currentRevision: current?.revision ?? null,
        relationReadMismatch: !readsAgree,
        relation: relationOf(change, now, readsAgree),
      }
    }
    case 'WorldMemoryDiffUpdatedIndex':
      return { ...NO_CLAIM, seq: change.seq, kind: 'index_upserted', timestampSec: change.recordedAt ?? null, factId: change.targetId }
    default: {
      const unnamed: '%other' = change.__typename
      void unnamed
      return null
    }
  }
}

/** Validate the unfiltered answer. Neither a missing date nor an unknown
 * kind may hide extra changes or turn another number into the one asked for. */
export function readNumberedChange(diff: WorldMemoryChronologyModel_diff$key, seq: number): WorldMemoryHistory | null {
  const { changes, missingEvidence, retainedFromSeq } = readInlineData(diffFragment, diff)
  const [change] = changes
  const event = change && chronicleEvent(change, undefined, true)
  if (changes.length > 1 || (change && event?.seq !== seq)) return null
  return {
    events: event ? [event] : [], rangeStartSec: null, rangeEndSec: null, missingEvidence,
    retainedFromSeq: retainedFromSeq ?? null,
  }
}

/** A change without a date has no place in a chronology. No period brings one, only a change asked for by its number. */
export function buildWorldMemoryChronology(
  diff: WorldMemoryChronologyModel_diff$key,
  now?: WorldMemoryNow,
): WorldMemoryChronology {
  const { observedRev, missingEvidence, retainedFromSeq, range, changes } = readInlineData(diffFragment, diff)
  const events = changes.flatMap((change) => chronicleEvent(change, now, !now || observedRev === now.observedRev) ?? [])
    .filter((event): event is WorldMemoryChronicleEvent => event.timestampSec !== null)
  events.sort((left, right) => right.timestampSec - left.timestampSec || right.seq - left.seq)
  return {
    events,
    rangeStartSec: range.fromUnix ?? null,
    rangeEndSec: range.toUnix ?? null,
    missingEvidence,
    retainedFromSeq: retainedFromSeq ?? null,
  }
}
