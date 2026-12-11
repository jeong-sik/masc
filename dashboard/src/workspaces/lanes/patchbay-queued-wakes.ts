/**
 * The cable wakes a Keeper has not taken yet (`Query.patchbayQueuedWakes`).
 *
 * A cable that wakes a Keeper asks the schedule ledger for a wake, and the ledger calls that schedule
 * succeeded once the wake is in the Keeper's queue. Whether a turn has read it is the queue's to say.
 * The server reads both at the time of the call and lists the wakes still in a queue. Nothing is stored.
 * A wake stays in the queue until the turn that took it ends, so a wake a running turn is reading is listed too.
 */

import { graphql } from 'relay-runtime'
import type { PatchbayQueuedWakesQuery$data } from '../../__generated__/PatchbayQueuedWakesQuery.graphql'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import {
  formatRelativeTimeKo,
  type PatchbayQueuedWake,
  type PatchbayQueuedWakesOutcome,
  type PatchbayQueuedWakesRead,
  type PatchbaySnapshot,
} from './patchbay-model'

export const patchbayQueuedWakesQuery = graphql`
  query PatchbayQueuedWakesQuery {
    patchbayQueuedWakes {
      __typename
      ... on PatchbayQueuedWakes {
        wakes {
          patchId
          cableId
          scheduleId
          keeperName
          queuedAt
        }
        unreadQueues {
          keeperName
          detail
        }
      }
      ... on PatchbayQueuedWakesUnreadable {
        detail
      }
    }
  }
`

export type ReadQueuedWakes = (signal: AbortSignal) => Promise<Result<PatchbayQueuedWakesOutcome, ApiError>>

type Payload = PatchbayQueuedWakesQuery$data['patchbayQueuedWakes']

export function decodeQueuedWakes(payload: Payload): Result<PatchbayQueuedWakesOutcome, string> {
  switch (payload.__typename) {
    case 'PatchbayQueuedWakes':
      return ok({
        kind: 'queued',
        wakes: payload.wakes.map((wake) => ({
          patchId: wake.patchId,
          cableId: wake.cableId,
          scheduleId: wake.scheduleId,
          keeperName: wake.keeperName,
          queuedAt: wake.queuedAt,
        })),
        unreadQueues: payload.unreadQueues.map((queue) => ({ keeperName: queue.keeperName, detail: queue.detail })),
      })
    case 'PatchbayQueuedWakesUnreadable':
      return ok({ kind: 'unreadable', detail: payload.detail })
    default:
      return err(`Unknown PatchbayQueuedWakesResult: ${payload.__typename}`)
  }
}

/** What reads a snapshot, and may be able to read queued wakes. */
interface SnapshotReader {
  readonly loadSnapshot: (signal: AbortSignal) => Promise<Result<PatchbaySnapshot, ApiError>>
  readonly queuedWakes?: ReadQueuedWakes
}

/**
 * A transport whose snapshot read asks, in the same round, which cable wakes are still queued, and hands the
 * answer back on the snapshot. A reader that redraws on each snapshot then never shows a wake as waiting
 * beside a snapshot read after it was taken. A failed ask does not fail the snapshot: the snapshot says the
 * ask failed. A transport that cannot read queued wakes is returned as it is.
 */
export function withQueuedWakes<T extends SnapshotReader>(transport: T): T {
  const readQueued = transport.queuedWakes
  if (readQueued === undefined) return transport
  return {
    ...transport,
    loadSnapshot: async (signal: AbortSignal): Promise<Result<PatchbaySnapshot, ApiError>> => {
      const [snapshot, queued] = await Promise.all([transport.loadSnapshot(signal), readQueued(signal)])
      if (!snapshot.ok) return snapshot
      const queuedWakes: PatchbayQueuedWakesRead = queued.ok
        ? queued.value
        : { kind: 'failed', message: queued.error.message }
      return ok({ ...snapshot.value, queuedWakes })
    },
  }
}

/** Several queued wakes read as one. */
export interface QueuedWakeSummary {
  readonly count: number
  /** Unix seconds: when the longest-waiting one entered its Keeper's queue. */
  readonly since: number
}

/** Null for no wakes. */
export function summarizeQueuedWakes(wakes: readonly PatchbayQueuedWake[]): QueuedWakeSummary | null {
  if (wakes.length === 0) return null
  const schedules = new Set(wakes.map((wake) => JSON.stringify([wake.keeperName, wake.scheduleId])))
  return { count: schedules.size, since: Math.min(...wakes.map((wake) => wake.queuedAt)) }
}

/**
 * The queue lets go of a wake only when the turn that took it ends. So "in the queue" covers a wake no turn
 * has taken and a wake a running turn is reading, and the words here are true of both.
 */
const UNTIL_TURN_ENDS = '깨움은 그것을 받은 턴이 끝나야 큐에서 빠져요.'

export const QUEUED_WAKES_TEXT = {
  inQueue: 'Keeper 큐에 남음',
  untilTurnEnds: UNTIL_TURN_ENDS,
  hint: `케이블이 보낸 깨움이 Keeper 큐에 남아 있어요. ${UNTIL_TURN_ENDS}`,
} as const

/** `큐에 남은 깨움 2건 · 3시간 전부터`, said beside the module that receives the wakes. */
export function queuedWakesText(summary: QueuedWakeSummary, nowSec: number): string {
  const since = formatRelativeTimeKo(summary.since, nowSec)
  return `큐에 남은 깨움 ${summary.count}건${since === null ? '' : ` · ${since}부터`}`
}

/** The log shows only its newest rows; older wakes of the cable can still be in a queue. */
export function queuedBeyondLogText(count: number): string {
  return `기록에 보이지 않는 깨움 ${count}건도 Keeper 큐에 남아 있어요.`
}

/** Queued wakes whose receiving module is not drawn on a stage of the row. */
export function queuedElsewhereText(word: string): string {
  return `단계에 없는 모듈 · ${word}`
}

export function queuedWakesFailedText(reason: string): string {
  return `Keeper 큐에 남은 깨움을 읽지 못했어요: ${reason}`
}

/** Says whose queue could not be read, so a missing mark is not read as "taken". */
export function unreadQueuesText(keeperNames: readonly string[]): string {
  return `큐를 읽지 못한 Keeper 가 있어서 큐에 남은 깨움이 빠졌을 수 있어요: ${keeperNames.join(', ')}`
}
