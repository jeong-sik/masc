/**
 * A cable's wake log on the cable strip: the Keeper wakes a saved cable asked for, newest first.
 *
 * The server reads them from the schedule ledger by the patch and the cable (`Query.patchbayCableWakes`).
 * The ledger is the record, so the list shows what the server keeps and nothing is stored for it.
 * A carry cable makes no wake, and a pass merged into another cable's wake of the same Keeper is kept
 * under that other cable, so neither shows here. The ledger also drops a finished wake after its retention
 * window, so the list says what is left, not everything the cable ever did.
 * The list is read when the reader opens it and on 다시 읽기. It does not refresh by itself.
 */

import { useEffect, useRef, useState } from 'react'
import { graphql } from 'relay-runtime'
import type { PatchbayCableWakesQuery$data } from '../../__generated__/PatchbayCableWakesQuery.graphql'
import type { ApiError } from '../../core/transport'
import { html } from '../../lib/html'
import { err, ok, type Result } from '../../lib/result'
import { scheduleStatus } from '../work/schedule-observation'
import type { ScheduleStatus } from '../work/schedule-status'
import {
  formatRelativeTimeKo,
  parseInJack,
  type PatchbayCable,
  type PatchbayQueuedWakesRead,
  type PatchbayWakeMode,
} from './patchbay-model'
import {
  QUEUED_WAKES_TEXT,
  queuedBeyondLogText,
  queuedWakesFailedText,
  unreadQueuesText,
  type ReadQueuedWakes,
} from './patchbay-queued-wakes'
import './patchbay-cable-wakes.css'

export const patchbayCableWakesQuery = graphql`
  query PatchbayCableWakesQuery($patchId: String!, $cableId: String!, $limit: Int!) {
    patchbayCableWakes(patchId: $patchId, cableId: $cableId, limit: $limit) {
      __typename
      ... on PatchbayCableWakes {
        total
        newest {
          scheduleId
          keeperName
          requestedAt
          dueAt
          status
        }
      }
      ... on PatchbayCableWakesUnreadable {
        detail
      }
    }
  }
`

/** How many of a cable's wakes the strip lists. */
export const CABLE_WAKES_SHOWN = 10

/** Whether the cable ends where the engine wakes a Keeper: a Keeper's inbox or a group's port.
 *  A cable into a utility or an Add-on never asks for a wake, so it has no log. */
export function cableCanWakeKeeper(cable: Pick<PatchbayCable, 'toJack'>): boolean {
  const target = parseInJack(cable.toJack)
  if (target === null) return false
  switch (target.port.kind) {
    case 'keeper_inbox':
    case 'group_dispatch_one':
    case 'group_route_owner':
    case 'group_broadcast':
    case 'group_quorum':
      return true
    case 'utility_slot':
    case 'utility_trigger':
    case 'addon_refresh':
    case 'addon_act':
      return false
  }
}

export interface CableWake {
  readonly scheduleId: string
  /** Null when the stored wake names no Keeper the server can read. */
  readonly keeperName: string | null
  /** Unix seconds. */
  readonly requestedAt: number
  /** Unix seconds. */
  readonly dueAt: number
  readonly status: ScheduleStatus
}

export type CableWakesOutcome =
  | { readonly kind: 'wakes'; readonly newest: readonly CableWake[]; readonly total: number }
  | { readonly kind: 'unreadable'; readonly detail: string }

export type ReadCableWakes = (
  patchId: string,
  cableId: string,
  limit: number,
  signal: AbortSignal,
) => Promise<Result<CableWakesOutcome, ApiError>>

type Payload = PatchbayCableWakesQuery$data['patchbayCableWakes']

function wakeStatus(raw: string): Result<ScheduleStatus, string> {
  switch (raw) {
    case 'SCHEDULED':
      return ok('scheduled')
    case 'DUE':
      return ok('due')
    case 'RUNNING':
      return ok('running')
    case 'SUCCEEDED':
      return ok('succeeded')
    case 'FAILED':
      return ok('failed')
    case 'CANCELLED':
      return ok('cancelled')
    case 'EXPIRED':
      return ok('expired')
    default:
      return err(`Unknown PatchbayCableWakeStatus: ${raw}`)
  }
}

export function decodeCableWakes(payload: Payload): Result<CableWakesOutcome, string> {
  switch (payload.__typename) {
    case 'PatchbayCableWakes': {
      const newest: CableWake[] = []
      for (const wake of payload.newest) {
        const status = wakeStatus(wake.status)
        if (!status.ok) return status
        newest.push({
          scheduleId: wake.scheduleId,
          keeperName: wake.keeperName ?? null,
          requestedAt: wake.requestedAt,
          dueAt: wake.dueAt,
          status: status.value,
        })
      }
      return ok({ kind: 'wakes', newest, total: payload.total })
    }
    case 'PatchbayCableWakesUnreadable':
      return ok({ kind: 'unreadable', detail: payload.detail })
    default:
      return err(`Unknown PatchbayCableWakesResult: ${payload.__typename}`)
  }
}

export const CABLE_WAKES_TEXT = {
  open: '깨운 기록',
  region: '이 케이블이 깨운 기록',
  reading: '깨운 기록을 읽는 중…',
  reread: '다시 읽기',
  none: '이 케이블이 Keeper 를 깨운 기록이 남아 있지 않아요.',
  carry: '다음 턴에 동봉하는 케이블은 Keeper 를 깨우지 않아서 기록이 남지 않아요.',
  unnamedKeeper: '이름 없는 Keeper',
} as const

export function cableWakesFailedText(reason: string): string {
  return `깨운 기록을 읽지 못했어요: ${reason}`
}

export function cableWakesCountText(shown: number, total: number): string {
  return `최근 ${shown}건 · 남아 있는 ${total}건`
}

function wakeTitle(wake: CableWake): string {
  const at = (sec: number) => new Date(sec * 1000).toLocaleString('ko-KR')
  return `요청 ${at(wake.requestedAt)} · 예정 ${at(wake.dueAt)} · ${wake.scheduleId}`
}

/**
 * What the log knows about the wakes still in a Keeper's queue, from the read made with the log's own.
 * `none` is a transport that cannot ask: no row is marked, and nothing is said about it.
 */
type QueuedInLog = PatchbayQueuedWakesRead | { readonly kind: 'none' }

/** The schedules of this cable whose wake is still in a Keeper's queue. */
function queuedScheduleIds(queued: QueuedInLog, patchId: string, cableId: string): ReadonlySet<string> {
  switch (queued.kind) {
    case 'queued':
      return new Set(
        queued.wakes
          .filter((wake) => wake.patchId === patchId && wake.cableId === cableId)
          .map((wake) => wake.scheduleId),
      )
    case 'unreadable':
    case 'failed':
    case 'none':
      return new Set()
  }
}

/**
 * What the log says about the queue besides the marks on its rows, one line each:
 * why a mark may be missing (the queued wakes could not be read, or the queue of a Keeper the log names could
 * not), how many queued wakes of the cable are older than the rows shown, and what a mark means.
 */
function queuedNotes(
  queued: QueuedInLog,
  shown: readonly CableWake[],
  queuedIds: ReadonlySet<string>,
): readonly string[] {
  switch (queued.kind) {
    case 'queued': {
      const named = new Set(shown.map((wake) => wake.keeperName))
      const unread = queued.unreadQueues.map((queue) => queue.keeperName).filter((name) => named.has(name))
      const marked = shown.filter((wake) => queuedIds.has(wake.scheduleId)).length
      const beyond = queuedIds.size - marked
      return [
        ...(unread.length === 0 ? [] : [unreadQueuesText(unread)]),
        ...(beyond === 0 ? [] : [queuedBeyondLogText(beyond)]),
        ...(queuedIds.size === 0 ? [] : [QUEUED_WAKES_TEXT.untilTurnEnds]),
      ]
    }
    case 'unreadable':
      return [queuedWakesFailedText(queued.detail)]
    case 'failed':
      return [queuedWakesFailedText(queued.message)]
    case 'none':
      return []
  }
}

type LogState =
  | { readonly kind: 'closed' }
  | { readonly kind: 'reading' }
  | { readonly kind: 'read'; readonly outcome: CableWakesOutcome; readonly queued: QueuedInLog }
  | { readonly kind: 'failed'; readonly error: ApiError }

export interface CableWakeLogProps {
  readonly patchId: string
  readonly cableId: string
  /** The saved cable's wake mode: the log is the saved cable's, whatever the draft says now. */
  readonly wake: PatchbayWakeMode
  readonly read: ReadCableWakes
  /**
   * Reads the wakes still in a Keeper's queue. The log asks each time it reads, and marks its rows with the
   * answer: the ledger calls a wake delivered once it is in the queue, whether or not a turn has taken it.
   */
  readonly readQueued?: ReadQueuedWakes
  readonly nowSec: number
}

/** The strip's 깨운 기록 button and, while open, the list under the strip's controls.
 *  Mount it only for a saved cable that can wake a Keeper (`cableCanWakeKeeper`), with a key of the
 *  patch and the cable, so another cable starts closed. */
export function CableWakeLog(props: CableWakeLogProps) {
  const [state, setState] = useState<LogState>({ kind: 'closed' })
  const pending = useRef<AbortController | null>(null)
  // A read still out when the strip closes must not answer into a closed strip.
  useEffect(() => () => pending.current?.abort(), [])

  const readNow = () => {
    pending.current?.abort()
    const controller = new AbortController()
    pending.current = controller
    setState({ kind: 'reading' })
    const readQueued = props.readQueued
    const queuedRead: Promise<QueuedInLog> = readQueued === undefined
      ? Promise.resolve({ kind: 'none' })
      : readQueued(controller.signal).then((res) => (res.ok ? res.value : { kind: 'failed', message: res.error.message }))
    void Promise.all([
      props.read(props.patchId, props.cableId, CABLE_WAKES_SHOWN, controller.signal),
      queuedRead,
    ]).then(([res, queued]) => {
      if (controller.signal.aborted) return
      setState(res.ok ? { kind: 'read', outcome: res.value, queued } : { kind: 'failed', error: res.error })
    })
  }
  const toggle = () => {
    if (state.kind === 'closed') {
      readNow()
      return
    }
    pending.current?.abort()
    setState({ kind: 'closed' })
  }

  const body = (() => {
    switch (state.kind) {
      case 'closed':
        return null
      case 'reading':
        return html`<p className="pb-cable-wakes-note" role="status">${CABLE_WAKES_TEXT.reading}</p>`
      case 'failed':
        return html`<p className="pb-cable-wakes-note" role="alert">${cableWakesFailedText(state.error.message)}</p>`
      case 'read': {
        const outcome = state.outcome
        if (outcome.kind === 'unreadable') {
          return html`<p className="pb-cable-wakes-note" role="alert">${cableWakesFailedText(outcome.detail)}</p>`
        }
        if (outcome.newest.length === 0) {
          return html`<p className="pb-cable-wakes-note">
            ${props.wake === 'CARRY' ? CABLE_WAKES_TEXT.carry : CABLE_WAKES_TEXT.none}
          </p>`
        }
        const queuedIds = queuedScheduleIds(state.queued, props.patchId, props.cableId)
        const notes = queuedNotes(state.queued, outcome.newest, queuedIds)
        return html`
          ${outcome.total > outcome.newest.length && html`
            <p className="pb-cable-wakes-note">${cableWakesCountText(outcome.newest.length, outcome.total)}</p>
          `}
          ${notes.map((note) => html`
            <p key=${note} className="pb-cable-wakes-note" role="status" data-testid="pb-cable-wakes-queued-note">
              ${note}
            </p>
          `)}
          <ol className="pb-cable-wakes-list">
            ${outcome.newest.map((wake) => {
              const [statusLabel, statusTone] = scheduleStatus(wake.status)
              // The ledger's word says the wake reached the queue. While it is still there the row says so,
              // in the tone of work under way: a running turn may be reading it.
              const queued = queuedIds.has(wake.scheduleId)
              return html`
                <li
                  key=${wake.scheduleId}
                  className="pb-cable-wake"
                  title=${queued ? `${QUEUED_WAKES_TEXT.hint} · ${statusLabel} · ${wakeTitle(wake)}` : wakeTitle(wake)}
                  data-testid="pb-cable-wake"
                  data-queued=${queued ? 'true' : 'false'}
                >
                  <span className="pb-cable-wake-keeper">${wake.keeperName ?? CABLE_WAKES_TEXT.unnamedKeeper}</span>
                  <span className="pb-cable-wake-status" data-tone=${queued ? 'info' : statusTone}>
                    ${queued ? QUEUED_WAKES_TEXT.inQueue : statusLabel}
                  </span>
                  <span className="pb-cable-wake-at">${formatRelativeTimeKo(wake.requestedAt, props.nowSec)}</span>
                </li>
              `
            })}
          </ol>
        `
      }
    }
  })()

  const open = state.kind !== 'closed'
  return html`
    <button
      type="button"
      className="pb-btn pb-btn--sm"
      data-testid="pb-cable-wakes-btn"
      aria-expanded=${open}
      onClick=${toggle}
    >
      ${CABLE_WAKES_TEXT.open}
    </button>
    ${open && html`
      <div className="pb-cable-wakes" data-testid="pb-cable-wakes" role="region" aria-label=${CABLE_WAKES_TEXT.region}>
        ${body}
        <button
          type="button"
          className="pb-btn pb-btn--sm pb-cable-wakes-reread"
          data-testid="pb-cable-wakes-reread"
          disabled=${state.kind === 'reading'}
          onClick=${readNow}
        >
          ${CABLE_WAKES_TEXT.reread}
        </button>
      </div>
    `}
  `
}
