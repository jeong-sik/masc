/**
 * Autonomous turns in the Keeper Chat transcript.
 *
 * The exact direct pages (`/chat/history/page`) carry only the direct
 * conversation. A turn that a schedule, a patch cable or an Add-on such as the
 * radio woke is autonomous and stays on the transcript route
 * (`/chat/history`). That route also repeats the chat-store tail, so this
 * reader keeps only the rows the server marks with `autonomous_turn`.
 */

import { apiGet, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { decodeHistoryRow } from './chat-history-api'
import type { ChatTranscriptEntry } from './types'

export function fetchKeeperAutonomousTurnsApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<readonly ChatTranscriptEntry[], ApiError>> {
  return apiGet<readonly ChatTranscriptEntry[]>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/chat/history`,
    {
      signal,
      decode: (raw) => {
        if (!Array.isArray(raw)) throw new Error('Invalid chat transcript')
        const turns: ChatTranscriptEntry[] = []
        for (const row of raw) {
          if (!isRecord(row) || !isRecord(row.autonomous_turn)) continue
          // The server writes the turn's Turn_ref as `turn_id`. Carried as the
          // row's turn ref, it lets 「답변의 근거」 open this turn.
          const entry = decodeHistoryRow({ ...row, turn_ref: row.autonomous_turn.turn_id })
          if (entry) turns.push(entry)
        }
        return turns
      },
    },
  )
}

/**
 * Places autonomous turns among the direct rows by start time. The direct rows
 * keep their append order. While older direct rows exist outside `direct` (an
 * unread page or rows past the render window), a turn older than every row in
 * `direct` waits for them: shown now, it would sit above rows that arrive later.
 */
export function withAutonomousTurns(
  direct: readonly ChatTranscriptEntry[],
  autonomous: readonly ChatTranscriptEntry[],
  olderRowsOutside: boolean,
): readonly ChatTranscriptEntry[] {
  if (autonomous.length === 0) return direct
  const floor = olderRowsOutside
    ? direct.reduce((oldest, row) => Math.min(oldest, row.ts), Number.POSITIVE_INFINITY)
    : Number.NEGATIVE_INFINITY
  const loaded = new Set(direct.map(row => row.id))
  const turns = autonomous
    .filter(row => row.ts >= floor && !loaded.has(row.id))
    .sort((a, b) => a.ts - b.ts)
  if (turns.length === 0) return direct
  const merged: ChatTranscriptEntry[] = []
  let next = 0
  for (const row of direct) {
    while (next < turns.length && turns[next]!.ts < row.ts) merged.push(turns[next++]!)
    merged.push(row)
  }
  while (next < turns.length) merged.push(turns[next++]!)
  return merged
}
