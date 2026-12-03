import {
  asFiniteNumber,
  asNonEmptyString,
  asSafeInt,
  isRecord,
  type WorldClaimRow,
  type WorldDiffViewModel,
} from './types'

const CLAIM_KINDS = ['added', 'updated', 'retracted'] as const
type ClaimKind = typeof CLAIM_KINDS[number]
type SystemKind = 'edge_added' | 'index_upserted' | 'digest_committed'

export interface WorldMemoryChronicleEvent {
  readonly key: string
  readonly kind: ClaimKind | SystemKind
  readonly timestampSec: number | null
  readonly factId: string | null
  readonly claimLabel: string | null
  readonly previousClaimText: string | null
  readonly summary: string | null
  readonly authorKeeper: string | null
  readonly seq: number | null
  readonly category: string | null
  readonly currentClaimId: string | null
}

export function sameChronicleRecord(left: WorldMemoryChronicleEvent, right: WorldMemoryChronicleEvent): boolean {
  return left.key === right.key && left.factId === right.factId && left.timestampSec === right.timestampSec
}

export const WORLD_MEMORY_CHANGE_LABELS = {
  added: '추가',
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
  const targetId = readClaimTarget(claimId, factId, record?.payload)
  const current = targetId === null ? undefined : claimsById.get(targetId)

  return {
    key: seq === null ? `${kind}:row:${index}` : `${kind}:seq:${seq}`,
    kind, timestampSec, factId, claimLabel, summary, authorKeeper, seq,
    previousClaimText: kind === 'updated' && afterText !== null && beforeText !== afterText ? beforeText : null,
    category: current?.category ?? null,
    currentClaimId: current?.claimId ?? null,
  }
}

export function buildWorldMemoryChronology(
  diff: WorldDiffViewModel,
  claims: readonly WorldClaimRow[],
): WorldMemoryChronology {
  const claimsById = new Map(claims.map((claim) => [claim.claimId, claim]))
  const events: WorldMemoryChronicleEvent[] = []
  for (const kind of CLAIM_KINDS) {
    diff[kind].forEach((raw, index) => {
      const event = claimEvent(raw, kind, index, claimsById)
      if (event) events.push(event)
    })
  }

  diff.revisions.forEach((revision, index) => {
    const kind = revision.op
    // Claim revisions are the same operations already emitted with version evidence above.
    if (kind !== 'edge_added' && kind !== 'index_upserted' && kind !== 'digest_committed') return
    const factId = asNonEmptyString(revision.factId)
    // The edge event stores from_fact_id as its target. Index and digest IDs are separate domains.
    const current = kind === 'edge_added' && factId !== null ? claimsById.get(factId) : undefined
    const seq = readSequence(revision.rev)
    events.push({
      key: seq === null ? `${kind}:row:${index}` : `${kind}:seq:${seq}`,
      kind,
      timestampSec: parseRecordedTime(revision.recordedAt),
      factId,
      claimLabel: null,
      previousClaimText: null,
      summary: null,
      authorKeeper: null,
      seq,
      category: current?.category ?? null,
      currentClaimId: current?.claimId ?? null,
    })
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
