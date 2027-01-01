import { apiGet } from '../../core/transport'
import { canonicalTurnRef } from '../../keeper-delivery-provenance'
import { Schema } from '../../lib/wire-schema'
import { turnOutcomes } from './activity-summary-api'
import { ordinaryMemoryIdPattern } from './keeper-memory-postcards-api'

export interface WriteLocation {
  readonly keeper: string
  readonly turnRef: string
  readonly executionId: string
}

const Id = Schema.String.pipe(Schema.pattern(ordinaryMemoryIdPattern))
const End = Schema.NullOr(Schema.Literal(...turnOutcomes))
const Cursor = Schema.NullOr(Schema.NonEmptyString)
const Seq = Schema.NonNegativeInt
const Assembly = Schema.Union(
  Schema.Struct({ status: Schema.Literal('missing', 'unobserved', 'unavailable') }),
  Schema.Struct({
    status: Schema.Literal('observed'), before: Schema.Boolean, after: Schema.Boolean,
    later: Schema.NullOr(Schema.Array(Seq)),
  }),
)
const Journal = Schema.Union(
  Schema.Struct({ status: Schema.Literal('conflict', 'unavailable') }),
  Schema.Struct({
    status: Schema.Literal('direct', 'compacted'), from_checkpoint: Schema.NullOr(Seq),
    matched_seq: Seq, through_seq: Seq, through_revision: Seq,
    moves: Schema.Array(Schema.Struct({ seq: Seq, target: Id, relation: Schema.Literal('revision', 'merge') })),
    removed_at: Schema.NullOr(Seq),
  }),
)
const Subsequent = Schema.Struct({
  coverage: Schema.Literal('complete', 'more', 'gap', 'reset', 'overlap', 'missing', 'ambiguous'),
  next: Cursor, source_found: Schema.Boolean, source_outcome: End,
  turns: Schema.Array(Schema.Struct({
    turn_ref: Schema.NonEmptyString, distance: Schema.NonNegativeInt, runtime: Schema.String,
    outcome: End, assembly: Assembly,
  })),
})
const coordinate = {
  keeper: Schema.NonEmptyString, turn_ref: Schema.NonEmptyString, execution_id: Schema.NonEmptyString, cursor: Cursor,
}
const Committed = Schema.Struct({
  ...coordinate, outcome: Schema.Literal('committed'), before: Id, after: Id, revision: Seq,
  disposition: Schema.Literal('inserted', 'reobserved'), invalidated: Schema.NonNegativeInt,
  summary_retained: Schema.NullOr(Schema.Boolean), journal: Journal, subsequent: Subsequent,
})
export type Replacement = Schema.Schema.Type<typeof Committed>
const parse = Schema.decodeUnknownSync(Schema.Union(
  Schema.Struct({ ...coordinate, outcome: Schema.Literal('unchanged', 'refused', 'unconfirmed') }),
  Committed,
), { onExcessProperty: 'error' })

function requireEvidence(valid: boolean) {
  if (!valid) throw new Error('요청한 교체 기록을 확인할 수 없습니다.')
}

// Validate wire coordinates before displaying a server verdict. This view
// never interprets a tool receipt or joins journal rows on its own.
function decode(raw: unknown, location: WriteLocation, cursor: string | null) {
  const value = parse(raw)
  requireEvidence(value.keeper === location.keeper && value.turn_ref === location.turnRef
    && value.execution_id === location.executionId && value.cursor === cursor)
  if (value.outcome !== 'committed') {
    requireEvidence(cursor === null)
    return value
  }
  const { journal, subsequent: page } = value
  requireEvidence(value.before !== value.after && Number.isSafeInteger(value.revision)
    && value.revision > 0 && Number.isSafeInteger(value.invalidated))
  const named = new Set<number>()
  if ('moves' in journal) {
    let seq = journal.matched_seq
    requireEvidence(journal.from_checkpoint === null || (Number.isSafeInteger(journal.from_checkpoint)
      && journal.from_checkpoint > 0 && journal.from_checkpoint < seq))
    requireEvidence(Number.isSafeInteger(seq) && seq > 0 && Number.isSafeInteger(journal.through_seq)
      && Number.isSafeInteger(journal.through_revision) && journal.through_revision >= value.revision)
    const ids = new Set([value.before, value.after])
    for (const move of journal.moves) {
      requireEvidence(Number.isSafeInteger(move.seq) && move.seq > seq && !ids.has(move.target))
      ids.add(move.target)
      named.add(move.seq)
      seq = move.seq
    }
    requireEvidence(seq <= journal.through_seq && (journal.removed_at === null
      || (Number.isSafeInteger(journal.removed_at) && journal.removed_at > seq && journal.removed_at <= journal.through_seq)))
  }
  requireEvidence((page.coverage === 'more') === (page.next !== null)
    && (page.next === null || (page.next !== cursor && page.turns.length > 0)))
  if (!page.source_found) {
    requireEvidence(page.turns.length === 0 && page.source_outcome === null
      && ['missing', 'ambiguous', 'overlap', 'gap'].includes(page.coverage))
  } else {
    requireEvidence(!['missing', 'ambiguous'].includes(page.coverage))
  }
  const seen = new Set([value.turn_ref])
  let previous = cursor === null ? 0 : null
  for (const { turn_ref, distance, assembly } of page.turns) {
    requireEvidence(canonicalTurnRef(turn_ref) && !seen.has(turn_ref))
    requireEvidence(Number.isSafeInteger(distance) && distance > 0 && (previous === null || distance === previous + 1))
    previous = distance
    seen.add(turn_ref)
    if (assembly.status === 'observed') {
      const { later } = assembly
      requireEvidence((later !== null) === ('moves' in journal))
      if (later !== null) requireEvidence(later.every(seq => named.has(seq)) && new Set(later).size === later.length)
    }
  }
  return value
}

export function readReplacement(location: WriteLocation, cursor: string | null, signal: AbortSignal) {
  const query = new URLSearchParams({ turn_ref: location.turnRef, execution_id: location.executionId })
  if (cursor !== null) query.set('cursor', cursor)
  const path = `/api/v1/keepers/${encodeURIComponent(location.keeper)}/memory-replacement?${query}`
  return apiGet(path, { signal, cache: 'no-store', decode: raw => decode(raw, location, cursor) })
}
