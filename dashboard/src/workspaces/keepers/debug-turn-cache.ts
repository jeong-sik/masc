import type { TurnRecordEntry } from '../../api/dashboard-turn-records'
import type { PromptCapture, PromptCaptureIndexEntry } from './prompt-capture-wire'
import { captureReading, selectPromptRecord } from './prompt-cache-reading'
import { computeTurnCacheHit } from './turn-cache-hit'

type Issue = 'measurement_conflict' | 'capture_unmatched'
type Check = { readonly state: Issue; readonly captureId: string | undefined }
export type CacheChecks = ReadonlyMap<string, Check>

// Remember the failed comparison across tab/selection changes, not the
// prompt body. An unfinished re-read cannot undo a confirmed conflict.
export function rememberCacheCheck(
  checks: CacheChecks, entry: PromptCaptureIndexEntry, detail: PromptCapture,
): CacheChecks {
  const result = captureReading(entry, detail)
  const prior = checks.get(entry.turn_ref)
  if (result?.state === 'measurement_conflict' || result?.state === 'capture_unmatched') {
    if (prior?.state === result.state && prior.captureId === entry.capture_id) return checks
    const next = new Map(checks)
    next.set(entry.turn_ref, { state: result.state, captureId: entry.capture_id })
    return next
  }
  if (!prior || (prior.state === 'measurement_conflict' && result?.state !== 'paired'
    && (!entry.capture_id || entry.capture_id === prior.captureId))) return checks
  const next = new Map(checks)
  next.delete(entry.turn_ref)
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
  return { state: prior.state }
}

// The chart and the timeline consume this same decision. Preserve chart
// positions, including a gap for each rejected reading.
export function historyCacheReader(
  records: readonly TurnRecordEntry[], entries: readonly PromptCaptureIndexEntry[] | null, checks: CacheChecks,
) {
  const blocked = new Set(checks.keys())
  const verified = new Set<TurnRecordEntry>()
  const byTurn = new Map(entries?.map(entry => [entry.turn_ref, entry] as const))
  for (const entry of byTurn.values()) {
    if (captureReading(entry)?.state === 'capture_unmatched') blocked.add(entry.turn_ref)
  }
  for (const [turnRef, check] of checks) {
    if (check.state !== 'measurement_conflict' || !check.captureId) continue
    const entry = byTurn.get(turnRef)
    if (entry?.capture_id !== check.captureId || captureReading(entry)?.state === 'capture_unmatched') continue
    const candidates = records.filter(r => r.turn_ref === turnRef).map(record => ({ record }))
    const selection = selectPromptRecord(entry, candidates)
    if (selection.link === 'exact' && selection.row) verified.add(selection.row.record)
  }
  return (record: TurnRecordEntry) => {
    if (record.prompt_capture_issue !== undefined) return null
    const hit = computeTurnCacheHit(record)
    if (!blocked.has(record.turn_ref)) return hit
    return verified.has(record) && hit?.scope === 'per_request' ? hit : null
  }
}
