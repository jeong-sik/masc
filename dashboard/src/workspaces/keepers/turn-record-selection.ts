import type { TurnRecordEntry } from '../../api/dashboard-turn-records'
import type { PromptCaptureIndexEntry } from './prompt-capture-wire'

export type RecordLink = 'standalone' | 'exact' | 'turn' | 'earlier' | 'unlinked' | 'ambiguous' | 'missing'

export function groupTurnRecords<T extends { readonly record: TurnRecordEntry }>(rows: readonly T[]) {
  const groups = new Map<string, T[]>()
  for (const row of rows) {
    const ref = row.record.turn_ref
    if (!ref) continue
    const group = groups.get(ref) ?? []
    group.push(row)
    groups.set(ref, group)
  }
  return groups
}

// A retry can reuse the turn, clock and block digests. Only the handoff
// receipt selects a request. A legacy timestamp can rule a row out but
// never promote it from turn-level history to an exact match.
export function selectPromptRecord<T extends { readonly record: TurnRecordEntry }>(
  entry: PromptCaptureIndexEntry | null | undefined, rows: readonly T[],
): { row: T | null; link: RecordLink } {
  if (!rows.length) return { row: null, link: 'missing' }
  const checked = (row: T, link: 'exact' | 'standalone' | 'turn'): { row: T | null; link: RecordLink } => {
    // A page may omit a second attempt with a different receipt. Only
    // a turn-only join needs retained uniqueness of the turn itself.
    if (link !== 'exact') {
      switch (row.record.turn_ref_status) {
        case 'multiple': return { row: null, link: 'ambiguous' }
        case 'unverified':
        case undefined: return { row: null, link: 'unlinked' }
        case 'unique': break
      }
    }
    switch (row.record.prompt_capture_issue) {
      case 'duplicate': return { row: null, link: 'ambiguous' }
      case 'unverified': return { row: null, link: 'unlinked' }
      case undefined: return { row, link }
    }
  }
  // Chat and an uncaptured turn know the turn reference only. Neither
  // array order nor the presence of counters selects an attempt.
  if (!entry) return rows.length === 1
    ? checked(rows[0]!, 'standalone')
    : { row: null, link: 'ambiguous' }
  const candidates = rows.filter(({ record }) => record.turn_ref === entry.turn_ref)
  const exact = entry.capture_id === undefined ? [] : candidates.filter(
    ({ record }) => record.prompt_capture_id === entry.capture_id,
  )
  if (exact.length === 1) return checked(exact[0]!, 'exact')
  if (exact.length > 1) return { row: null, link: 'ambiguous' }
  if (candidates.some(({ record }) => record.prompt_capture_id !== undefined)) {
    return { row: null, link: 'unlinked' }
  }
  if (candidates.length !== 1) return { row: null, link: 'ambiguous' }
  const legacy = candidates[0]!
  return legacy.record.ts < entry.captured_at
    ? { row: null, link: 'earlier' }
    : checked(legacy, 'turn')
}
