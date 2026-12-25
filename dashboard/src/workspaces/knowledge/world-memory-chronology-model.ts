import type { WorldEdgeKind, WorldMemoryEdge } from './memory-graph-model'
import { type WorldClaimRow, type WorldDiffViewModel } from './types'
import { isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString, asSafeInt } from '../../lib/json-coerce'

const CLAIM_KINDS = ['added', 'updated', 'retracted'] as const
type ClaimKind = typeof CLAIM_KINDS[number]
type SupportKind = 'claim_joined' | 'claim_shrank'
type SystemKind = 'edge_added' | 'index_upserted' | 'digest_committed'

export interface WorldMemoryChronicleRelation {
  readonly kind: WorldEdgeKind
  readonly sourceTitle: string
  readonly resultTitle: string
  readonly reason?: string
  readonly retiredPredecessor?: { readonly factId: string; readonly observedRev: number }
}

export interface WorldMemoryChronicleEvent {
  readonly key: string
  readonly kind: ClaimKind | SupportKind | SystemKind
  readonly timestampSec: number | null
  readonly factId: string | null
  readonly claimLabel: string | null
  readonly previousClaimText: string | null
  readonly summary: string | null
  readonly authorKeeper: string | null
  readonly seq: number | null
  readonly category: string | null
  readonly currentClaimId: string | null
  /** Claim identity recorded on this change, even if it has since been retracted. */
  readonly recordedClaimId?: string | null
  readonly relation?: WorldMemoryChronicleRelation
}

export function sameChronicleRecord(left: WorldMemoryChronicleEvent, right: WorldMemoryChronicleEvent): boolean {
  return left.key === right.key && left.factId === right.factId && left.timestampSec === right.timestampSec
}

export function chronicleDisplayFactId(event: WorldMemoryChronicleEvent): string | null {
  // Edge revisions use the raw endpoint to join evidence, even when the endpoint is no longer public.
  return event.kind === 'edge_added' ? null : event.factId
}

export const WORLD_MEMORY_CHANGE_LABELS = {
  added: '추가',
  claim_joined: '지지 추가',
  claim_shrank: '지지 감소',
  updated: '수정',
  retracted: '철회',
  edge_added: '관계 추가',
  index_upserted: '색인 갱신',
  digest_committed: '요약 기록',
} satisfies Record<WorldMemoryChronicleEvent['kind'], string>

export interface WorldMemoryChronology {
  readonly events: readonly WorldMemoryChronicleEvent[]
  readonly rangeStartSec: number | null
  readonly rangeEndSec: number | null
}

export interface WorldMemoryRelationRevisionRef {
  readonly seq: number
  /** The ledger's raw from_fact_id, before display direction is applied. */
  readonly factId: string
}

const MAX_DATE_SECONDS = 8_640_000_000_000
const RFC3339 = /^(\d{4}-\d{2}-\d{2})T((?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d)(\.\d+)?(Z|[+-]\d{2}:\d{2})$/i

function asEpochSeconds(value: unknown): number | null {
  const seconds = asFiniteNumber(value)
  return seconds !== null && Math.abs(seconds) <= MAX_DATE_SECONDS ? seconds : null
}

function parseRecordedTime(value: unknown): number | null {
  const text = asNonEmptyString(value)
  const match = text && RFC3339.exec(text)
  if (!match) return null
  const [, day, clock, fraction, offset] = match
  const calendar = new Date(`${day}T00:00:00Z`)
  // Date.parse normalizes impossible dates such as February 30.
  if (!Number.isFinite(calendar.getTime()) || calendar.toISOString().slice(0, 10) !== day) return null
  const seconds = Date.parse(`${day}T${clock}${offset}`) / 1000
  return asEpochSeconds(seconds + (fraction ? Number(fraction) : 0))
}

function readSequence(value: unknown): number | null {
  const seq = asSafeInt(value)
  return seq !== null && seq > 0 ? seq : null
}

function readVersionText(value: unknown): string | null {
  return isRecord(value)
    ? asNonEmptyString(value.claim_text) ?? asNonEmptyString(value.claim) ?? asNonEmptyString(value.text)
    : asNonEmptyString(value)
}

function readClaimTarget(claimId: string | null, factId: string | null, payload: unknown): string | null {
  const kind = isRecord(payload) ? payload.kind : null
  // Ledger enrichment can also put a conflict_id in claim_id.
  if (kind === 'conflict_created' || kind === 'conflict_joined' || kind === 'conflict_dissolved') return null
  if (factId !== null && factId !== claimId
    && (factId.startsWith('conflict:') || factId.startsWith('conflict-'))) return null
  return claimId ?? factId
}

function claimEvent(
  raw: unknown,
  kind: ClaimKind,
  index: number,
  claimsById: ReadonlyMap<string, WorldClaimRow>,
): WorldMemoryChronicleEvent | null {
  const record = isRecord(raw) ? raw : null
  const claimId = asNonEmptyString(record?.claim_id)
  const factId = asNonEmptyString(record?.fact_id) ?? claimId
  const beforeText = asNonEmptyString(record?.before_text)
    ?? asNonEmptyString(record?.previous_claim)
    ?? readVersionText(record?.before)
  const afterText = asNonEmptyString(record?.claim_text)
    ?? asNonEmptyString(record?.claim)
    ?? readVersionText(record?.after)
  const claimLabel = record
    ? (kind === 'retracted' ? beforeText ?? afterText : afterText ?? beforeText)
    : asNonEmptyString(raw)
  const summary = asNonEmptyString(record?.summary)
  const authorKeeper = asNonEmptyString(record?.author_keeper)
  const timestampSec = asEpochSeconds(record?.ts)
    ?? asEpochSeconds(record?.recorded_at_unix)
    ?? parseRecordedTime(record?.recorded_at)
  const seq = readSequence(record?.seq)
  if (factId === null && claimLabel === null && summary === null && authorKeeper === null
    && timestampSec === null && seq === null) return null
  const payload = record?.payload ?? (kind === 'updated' ? record?.after : null)
  const targetId = readClaimTarget(claimId, factId, payload)
  const current = targetId === null ? undefined : claimsById.get(targetId)
  // The legacy ledger groups a new supporter with additions and a lost supporter with updates.
  const detail = isRecord(payload) ? payload.kind : null
  const eventKind = kind !== 'retracted' && (detail === 'claim_joined' || detail === 'claim_shrank')
    ? detail : kind

  return {
    key: seq === null ? `${kind}:row:${index}` : `${kind}:seq:${seq}`,
    kind: eventKind, timestampSec, factId, claimLabel, summary, authorKeeper, seq,
    previousClaimText: kind === 'updated' && afterText !== null && beforeText !== afterText ? beforeText : null,
    recordedClaimId: targetId,
    category: current?.category ?? null,
    currentClaimId: current?.claimId ?? null,
  }
}

function revisionEvent(
  revision: WorldDiffViewModel['revisions'][number],
  index: number,
  claimsById: ReadonlyMap<string, WorldClaimRow>,
  edgesBySeq: ReadonlyMap<number, WorldMemoryEdge>,
  replacementReadRev?: number,
): WorldMemoryChronicleEvent | null {
  const kind = revision.op
  // Claim revisions are already emitted above with version evidence.
  if (kind !== 'edge_added' && kind !== 'index_upserted' && kind !== 'digest_committed') return null
  const factId = asNonEmptyString(revision.factId)
  const seq = readSequence(revision.rev)
  const current = kind === 'edge_added' && factId !== null ? claimsById.get(factId) : undefined
  const edge = kind === 'edge_added' && seq !== null ? edgesBySeq.get(seq) : undefined
  const timestampSec = parseRecordedTime(revision.recordedAt)
  const replacement = revision.replacement
  const relation: WorldMemoryChronicleRelation | undefined =
    replacementReadRev !== undefined && timestampSec !== null && seq !== null && kind === 'edge_added'
      && replacement?.successor.factId === factId ? {
        kind: 'supersedes',
        sourceTitle: replacement.predecessor.claim,
        resultTitle: replacement.successor.claim,
        retiredPredecessor: { factId: replacement.predecessor.factId, observedRev: replacementReadRev },
      } : edge && edge.fromFactId === factId ? describeWorldMemoryRelation(edge, (id) => claimsById.get(id)) : undefined
  return {
    key: seq === null ? `${kind}:row:${index}` : `${kind}:seq:${seq}`,
    kind,
    timestampSec,
    factId,
    claimLabel: null,
    previousClaimText: null,
    summary: null,
    authorKeeper: null,
    seq,
    category: current?.category ?? null,
    currentClaimId: current?.claimId ?? null,
    ...(relation && { relation }),
  }
}

export function describeWorldMemoryRelation(
  edge: WorldMemoryEdge,
  findClaim: (id: string) => WorldClaimRow | undefined,
): WorldMemoryChronicleRelation | undefined {
  const from = findClaim(edge.fromFactId)
  const to = findClaim(edge.toFactId)
  if (!from || !to) return undefined
  const [source, result] = edge.kind === 'contradicts' ? [from, to] : [to, from]
  return { kind: edge.kind, sourceTitle: source.claim, resultTitle: result.claim, reason: edge.reason }
}

export function findDatedWorldMemoryRelation(
  events: readonly WorldMemoryChronicleEvent[],
  ref: WorldMemoryRelationRevisionRef,
): WorldMemoryChronicleEvent | undefined {
  return events.find((event) => event.kind === 'edge_added' && event.seq === ref.seq
    && event.factId === ref.factId && event.timestampSec !== null)
}

export function buildWorldMemoryChronology(
  diff: WorldDiffViewModel,
  claims: readonly WorldClaimRow[],
  edges: readonly WorldMemoryEdge[] = [],
  freshWorldRevision?: number,
): WorldMemoryChronology {
  const claimsById = new Map(claims.map((claim) => [claim.claimId, claim]))
  const edgesBySeq = new Map<number, WorldMemoryEdge>()
  const relationSequences = new Set<number>()
  for (const { op, rev } of diff.revisions) {
    if (op === 'edge_added' && rev > 0) relationSequences.add(rev)
  }
  if (relationSequences.size > 0) {
    for (const edge of edges) {
      const seq = readSequence(edge.createdSeq)
      if (seq !== null && relationSequences.has(seq)) edgesBySeq.set(seq, edge)
    }
  }
  const events: WorldMemoryChronicleEvent[] = []
  for (const kind of CLAIM_KINDS) {
    diff[kind].forEach((raw, index) => {
      const event = claimEvent(raw, kind, index, claimsById)
      if (event) events.push(event)
    })
  }

  const replacementReadRev = freshWorldRevision !== undefined && diff.sourceKind === 'world_memory_db'
    && diff.observedRev === freshWorldRevision
    ? diff.observedRev : undefined
  diff.revisions.forEach((revision, index) => {
    const event = revisionEvent(revision, index, claimsById, edgesBySeq, replacementReadRev)
    if (event) events.push(event)
  })

  events.sort((left, right) => {
    const leftTime = left.timestampSec ?? -Infinity
    const rightTime = right.timestampSec ?? -Infinity
    if (leftTime !== rightTime) return rightTime - leftTime
    return (right.seq ?? 0) - (left.seq ?? 0)
  })
  return {
    events,
    rangeStartSec: asEpochSeconds(diff.rangeStartSec),
    rangeEndSec: asEpochSeconds(diff.rangeEndSec),
  }
}
