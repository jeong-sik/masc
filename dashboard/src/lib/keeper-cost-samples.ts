import { isCount, isRecord } from './type-guards'

export const KEEPER_COST_WINDOW_MINUTES = 24 * 60

/** Each decoded turn contributes to exactly one bucket per metric. An
 * unreadable turn record is accounted for separately by recordsRead. */
export interface KeeperCostSamples {
  readonly reported: number
  readonly unreported: number
  readonly unread: number
}

function validSum(samples: unknown, turns: number, total: unknown, tokens: boolean): boolean {
  if (!isRecord(samples)) return false
  const { reported, unreported, unread } = samples
  if (!isCount(reported) || !isCount(unreported) || !isCount(unread)
    || reported + unreported + unread !== turns) return false
  if (reported === 0) return total === null
  return tokens ? isCount(total) : typeof total === 'number' && Number.isFinite(total) && total >= 0
}

/** Both screens use one row per Keeper for the preceding day. Skipping a
 * bad row or counting a duplicate would change the sum and its coverage. */
export function validKeeperCostWindow(data: unknown): boolean {
  if (!isRecord(data) || data.windowMinutes !== KEEPER_COST_WINDOW_MINUTES || !Array.isArray(data.keepers)) return false
  const keepers = new Set<string>()
  for (const row of data.keepers) {
    if (!isRecord(row)) return false
    const { keeperName, recordsRead, sampleCount } = row
    if (typeof keeperName !== 'string' || !keeperName.trim() || keepers.has(keeperName)
      || (recordsRead !== 'COMPLETE' && recordsRead !== 'PARTIAL' && recordsRead !== 'FAILED')
      || !isCount(sampleCount) || (recordsRead === 'FAILED' && sampleCount !== 0)
      || !validSum(row.tokensSamples, sampleCount, row.totalTokens, true)
      || !validSum(row.costSamples, sampleCount, row.totalCostUsd, false)) return false
    keepers.add(keeperName)
  }
  return true
}

/** A missing metric on an otherwise readable record can still make a sum
 * partial. Keep explicit nulls separate from fields we could not read. */
export function sampleNote({ reported, unreported, unread }: KeeperCostSamples): string {
  if (unread === 0 && (unreported === 0 || reported === 0)) return ''
  return [
    reported ? `부분 합계 ${reported}건` : '',
    unreported ? `미보고 ${unreported}건` : '',
    unread ? `읽기 불가 ${unread}건` : '',
  ].filter(Boolean).join(' · ')
}
