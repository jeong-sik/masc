import { isRecord } from '../lib/type-guards'
import { apiGet } from '../core/transport'

export interface TraceTurn {
  readonly keeper: string
  readonly trace: string
  readonly turn: number
}

export interface TracePage {
  readonly events: readonly { readonly ts: string; readonly event: string; readonly status: string }[]
  readonly older: string | null
  readonly health: string
}

export function readKeeperTrace(scope: TraceTurn, cursor: string | null, signal: AbortSignal) {
  const query = new URLSearchParams({ trace_id: scope.trace, turn_id: String(scope.turn), limit: '50' })
  if (cursor !== null) query.set('cursor', cursor)
  return apiGet<TracePage>(`/api/v1/keepers/${encodeURIComponent(scope.keeper)}/runtime-trace?${query}`, {
    signal,
    decode(raw) {
      if (!isRecord(raw) || raw.keeper !== scope.keeper || raw.trace_id !== scope.trace || raw.turn_id !== scope.turn
        || !Array.isArray(raw.manifest_rows) || typeof raw.health !== 'string') {
        throw new Error('선택한 턴의 실행 기록을 확인할 수 없습니다.')
      }
      const older = raw.older_cursor
      if (older != null && (typeof older !== 'string' || older.length === 0 || older === cursor)) {
        throw new Error('이전 실행 기록의 위치를 확인할 수 없습니다.')
      }
      const events = raw.manifest_rows.map((row: unknown) => {
        if (!isRecord(row) || row.keeper_name !== scope.keeper || row.trace_id !== scope.trace
          || row.keeper_turn_id !== scope.turn || typeof row.event !== 'string'
          || typeof row.ts !== 'string' || typeof row.status !== 'string') {
          throw new Error('선택한 턴과 실행 이벤트가 일치하지 않습니다.')
        }
        return { ts: row.ts, event: row.event, status: row.status }
      })
      return { events, older: older ?? null, health: raw.health }
    },
  })
}
