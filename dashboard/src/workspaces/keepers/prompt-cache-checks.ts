import type { TurnRecordEntry } from '../../api/dashboard-turn-records'
import type { PromptCapture, PromptCaptureIndexEntry } from './prompt-capture-wire'
import { captureReading, preparationUsage } from './prompt-cache-reading'
import { groupTurnRecords, selectPromptRecord } from './turn-record-selection'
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
  const byTurn = groupTurnRecords(records.map(record => ({ record })))
  const byRef = new Map(entries?.map(entry => [entry.turn_ref, entry] as const))
  // Each chart point and badge must have the same evidence as the panel,
  // including when there is no capture or the index has not loaded yet.
  const reviewed = new Set<TurnRecordEntry>()
  for (const [ref, rows] of byTurn) {
    const entry = byRef.get(ref)
    const selection = checkedPromptRecord(entry, rows, checks)
    if (!selection.row) continue
    const reading = checkedReading(entry, null, ref, checks)
    const usage = preparationUsage(selection.row.record, selection.link, reading)
    if (usage.record && (usage.range !== 'conflict' || usage.last)) reviewed.add(usage.record)
  }
  return (record: TurnRecordEntry) => reviewed.has(record) ? computeTurnCacheHit(record) : null
}
