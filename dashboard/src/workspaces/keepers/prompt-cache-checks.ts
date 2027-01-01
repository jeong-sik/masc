import type { TurnRecordEntry } from '../../api/dashboard-turn-records'
import type { PromptCapture, PromptCaptureIndexEntry } from './prompt-capture-wire'
import { captureReading, preparationUsage, selectPromptRecord } from './prompt-cache-reading'
import { computeTurnCacheHit } from './turn-cache-hit'

type Check = {
  readonly unmatched: boolean
  readonly disputed: ReadonlySet<string | undefined>
}
export type CacheChecks = ReadonlyMap<string, Check>

// A different body can temporarily mask a dispute, never resolve it.
// Retain only IDs, with one separate bucket for unstamped history.
export function rememberCacheCheck(
  checks: CacheChecks, entry: PromptCaptureIndexEntry, detail: PromptCapture,
): CacheChecks {
  const state = captureReading(entry, detail)?.state
  const prior = checks.get(entry.turn_ref)
  const unmatched = state === 'capture_unmatched'
  const id = entry.capture_id
  const hadDispute = prior?.disputed.has(id) ?? false
  const disputed = state === 'measurement_conflict' || (hadDispute && state !== 'paired')
  if (unmatched === (prior?.unmatched ?? false) && disputed === hadDispute) return checks

  const ids = new Set(prior?.disputed)
  if (disputed) ids.add(id)
  else ids.delete(id)
  const next = new Map(checks)
  if (unmatched || ids.size) next.set(entry.turn_ref, { unmatched, disputed: ids })
  else next.delete(entry.turn_ref)
  return next
}

export function checkedReading(
  entry: PromptCaptureIndexEntry | undefined, detail: PromptCapture | null,
  turnRef: string | null, checks: CacheChecks,
): ReturnType<typeof captureReading> {
  const current = captureReading(entry, detail)
  const prior = turnRef ? checks.get(turnRef) : undefined
  if (!prior || current?.state === 'measurement_conflict' || current?.state === 'capture_unmatched'
    || current?.state === 'paired') return current
  if (prior.unmatched && !(entry && detail)) return { state: 'capture_unmatched' }
  if (prior.disputed.has(entry?.capture_id) || (!entry?.capture_id && prior.disputed.size)) {
    return { state: 'measurement_conflict' }
  }
  return current
}

// A turn-only record cannot tell which of two known preparations produced it.
export function checkedPromptRecord<T extends { readonly record: TurnRecordEntry }>(
  entry: PromptCaptureIndexEntry | null | undefined, rows: readonly T[], checks: CacheChecks,
) {
  const selection = selectPromptRecord(entry, rows)
  if (entry && selection.link === 'turn') {
    const disputed = checks.get(entry.turn_ref)?.disputed
    if (disputed && disputed.size > (disputed.has(entry.capture_id) ? 1 : 0)) {
      return { row: null, link: 'ambiguous' as const }
    }
  }
  return selection
}

// The chart and the timeline consume this same decision. Preserve chart
// positions, including a gap for each rejected reading.
export function historyCacheReader(
  records: readonly TurnRecordEntry[], entries: readonly PromptCaptureIndexEntry[] | null, checks: CacheChecks,
) {
  const byTurn = new Map<string, { record: TurnRecordEntry }[]>()
  for (const record of records) {
    const group = byTurn.get(record.turn_ref) ?? []
    group.push({ record })
    byTurn.set(record.turn_ref, group)
  }
  // A receipt can identify a different, healthy attempt at the same
  // turn. Reuse the panel's selection and settlement rules for that row.
  const reviewed = new Map<string, TurnRecordEntry | null>()
  for (const entry of entries ?? []) {
    const ref = entry.turn_ref
    const selection = checkedPromptRecord(entry, byTurn.get(ref) ?? [], checks)
    const reading = checkedReading(entry, null, ref, checks)
    const usage = preparationUsage(selection.row?.record ?? null, selection.link, reading)
    reviewed.set(ref, usage.range === 'conflict' && !usage.last ? null : usage.record)
  }
  return (record: TurnRecordEntry) => {
    if (record.prompt_capture_issue !== undefined) return null
    const ref = record.turn_ref
    if (reviewed.has(ref) ? reviewed.get(ref) !== record : checks.has(ref)) return null
    return computeTurnCacheHit(record)
  }
}
