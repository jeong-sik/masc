import { isRecord } from '../../lib/type-guards'
import type { ConnectorTimelineTarget } from '../../routes/paths'

/** A summary is a time range. A post names a turn and the range the server read. */
export type TimelinePeriod =
  | { readonly from: number; readonly until: number; readonly kind?: never }
  | Extract<ConnectorTimelineTarget, { kind: 'turn' }>

export function callWindowParams(keeper: string, period?: TimelinePeriod): Record<string, string> {
  if (!period) return {}
  if (period.kind !== 'turn') return { from: String(period.from), until: String(period.until) }
  if (keeper !== period.keeper || !period.turnRef) throw new Error('턴과 Keeper가 일치하지 않습니다.')
  return { turn_ref: period.turnRef }
}

/** A successful response without the requested selection could be the latest
 * calls. In a personal summary the rows themselves carry no execution IDs. */
export function readCallWindow(raw: unknown, period?: TimelinePeriod) {
  if (!isRecord(raw) || typeof raw.truncated !== 'boolean') {
    if (period) throw new Error('도구 호출 응답에 조회 범위가 없습니다.')
    return undefined
  }
  if (period?.kind === 'turn') {
    if (raw.scope !== 'turn' || raw.from !== period.from || raw.until !== period.until) {
      throw new Error('도구 호출 응답의 턴 범위가 다릅니다.')
    }
    if (typeof raw.clock_reversed !== 'boolean') throw new Error('턴의 시각을 확인할 수 없습니다.')
    return { truncated: raw.truncated, clockReversed: raw.clock_reversed }
  }
  return { truncated: raw.truncated }
}
