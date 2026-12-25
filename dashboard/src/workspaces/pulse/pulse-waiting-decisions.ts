// The rows the shell holds that have come to rest on a person, as rows of the
// Pulse attention queue.
//
// The shell reads six lists for the quick peek and the Inbox: tool
// approvals, Keeper asks, the questions of installed Add-ons, Channel Gate
// rows, Goal confirmations and verifications. It reads them at boot, on the
// observer frames that name them, on reconnect, when the quick peek opens, and
// again by itself after a read that failed at the transport. The queue lists
// the same signals, so the first screen adds no read of its own.
// `pulse-model.ts` makes the rows of the first two, this module those of the
// other four, and the notes on a list that was not read whole cover all six.
//
// Not every row the shell holds waits on a person:
// - A Channel Gate row is listed when a person has to decide it
//   (`human_required`), when Auto Judge stopped on it (`blocked`), when no
//   judgment has started (`queued`: under the Manual mode that is the wait for
//   a person, and the row does not say which mode it is in), and when its
//   phase is not one this screen knows. A row Auto Judge is deciding
//   (`judging`) is on the Inbox, not here.
// - A verification request is listed when its review stopped before a
//   verdict, or is in a state this screen does not know. One under review, or
//   with no review recorded yet, is on the quick peek and the Tasks tab with
//   how long it has waited: nothing on the row says a person is needed.
// The rows left out are counted, and the queue says how many beside the
// list, so an empty list is not read as an empty Gate or verification queue.

import { readInstantMs } from '../../lib/format-time'
import { approvalPhaseView, decodeApprovalQueuePhase } from '../../lib/gate-approval-labels'
import {
  reviewObservationDetail,
  reviewObservationLabel,
} from '../../lib/review-observation'
import {
  ALL_HITL_SOURCES,
  HITL_SOURCE_LABELS,
  type HitlSourceKey,
  type HitlSourceState,
  type HitlSourceStatusMap,
  type PendingGateItem,
  type PendingVerificationItem,
} from '../../shell/shell-state'
import { addonAskKey } from '../runtime/addon-asks-read'
import type { LaneAddonAskRow } from '../runtime/types'
import type { AwaitingGoal } from '../work/inbox-goals'
import type { PulseAttentionItem } from './types'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import { ROUTE } from '../../routes/paths'

const MS_PER_SECOND = 1000
const INBOX_ROUTE = ROUTE.workInbox
const TASKS_ROUTE = ROUTE.workTasks

function secondsOf(ms: number | null): number | null {
  return ms === null ? null : ms / MS_PER_SECOND
}

/** Where a row the shell holds goes on this screen. */
type Placement =
  | { readonly kind: 'listed'; readonly row: PulseAttentionItem }
  /** It waits, and nothing on it says a person is needed: counted beside the
   *  list, not in it. */
  | { readonly kind: 'elsewhere' }
  /** It has its verdict and waits on nothing. */
  | { readonly kind: 'decided' }

function gatePlacement(gate: PendingGateItem): Placement {
  const row = {
    id: `gate:${gate.id}`,
    kind: 'gate',
    keeper: gate.keeper,
    sinceSec: gate.requestedAt,
    expiresAtSec: null,
    cause: null,
    route: INBOX_ROUTE,
    raw: gate,
  } as const
  const phase = decodeApprovalQueuePhase(gate.phase)
  if (phase === null) {
    return {
      kind: 'listed',
      row: {
        ...row,
        severity: 'warn',
        title: `채널 Gate · ${gate.toolName}`,
        detail: `단계 확인 불가 (${gate.phase})`,
      },
    }
  }
  switch (phase) {
    case 'judging':
      return { kind: 'elsewhere' }
    case 'human_required':
    case 'blocked':
      // The Keeper's call is held and the automatic path has ended.
      return {
        kind: 'listed',
        row: {
          ...row,
          severity: 'critical',
          title: `채널 Gate 승인 요청 · ${gate.toolName}`,
          detail: approvalPhaseView(phase).detail,
        },
      }
    case 'queued':
      return {
        kind: 'listed',
        row: {
          ...row,
          severity: 'warn',
          title: `채널 Gate 판정 대기 · ${gate.toolName}`,
          detail: approvalPhaseView(phase).detail,
        },
      }
  }
}

function addonAskRow(ask: LaneAddonAskRow): PulseAttentionItem {
  return {
    id: `addon-ask:${addonAskKey(ask)}`,
    kind: 'addon_ask',
    severity: 'warn',
    keeper: null,
    title: `Add-on 질문 · ${ask.title}`,
    detail: ask.questions[0]?.prompt ?? ask.ask_id,
    sinceSec: ask.asked_at,
    expiresAtSec: null,
    cause: null,
    route: INBOX_ROUTE,
    raw: ask,
  }
}

export type GoalToConfirm = Pick<AwaitingGoal, 'goalId' | 'title' | 'updatedAt' | 'pushedToOperator'>

function goalConfirmationRow({ goalId, title, updatedAt, pushedToOperator }: GoalToConfirm): PulseAttentionItem {
  return {
    id: `goal-confirmation:${goalId}`,
    kind: 'goal_confirmation',
    severity: 'warn',
    keeper: null,
    title: `Goal 완료 확인 · ${title}`,
    // The row carries the Goal's last change, not when it began to wait.
    // A later edit moves that forward, so the age can be short of the wait
    // and is never longer than it.
    detail: goalId,
    sinceSec: secondsOf(readInstantMs(updatedAt)),
    expiresAtSec: null,
    cause: null,
    route: INBOX_ROUTE,
    // The preview shows all of it, so what the row holds for Relay stays out.
    raw: { goalId, title, updatedAt, pushedToOperator },
  }
}

function verificationPlacement(verification: PendingVerificationItem): Placement {
  const review = verification.review
  switch (review.kind) {
    case 'absent':
    case 'unobserved':
    case 'running':
    case 'execution_pending':
      return { kind: 'elsewhere' }
    case 'approved':
    case 'rejected':
    case 'superseded':
      return { kind: 'decided' }
    case 'stopped':
    case 'unrecognized': {
      const observed = reviewObservationLabel(review)
      const headline = review.kind === 'stopped' ? '검증이 판정 없이 멈춤' : '검증 상태 확인 불가'
      const parts = [
        verification.taskId,
        verification.worker === null ? null : `by=${verification.worker}`,
        observed,
        reviewObservationDetail(review),
      ]
      return {
        kind: 'listed',
        row: {
          id: `verification:${verification.requestId}`,
          kind: 'verification',
          severity: 'warn',
          keeper: null,
          title: `${headline} · ${verification.title}`,
          detail: parts.filter((part) => part !== null && part !== '').join(' · '),
          sinceSec: secondsOf(verification.waitingSinceMs),
          expiresAtSec: null,
          cause: {
            key: `verification:${review.kind}:${review.kind === 'stopped' ? review.cause : review.state}`,
            label: observed === null ? headline : `${headline} · ${observed}`,
          },
          route: TASKS_ROUTE,
          raw: verification,
        },
      }
    }
  }
}

function listedRows(placements: readonly Placement[]): readonly PulseAttentionItem[] {
  return placements.flatMap((placement) => (placement.kind === 'listed' ? [placement.row] : []))
}

function elsewhereCount(placements: readonly Placement[]): number {
  return placements.filter((placement) => placement.kind === 'elsewhere').length
}

/** The rows among those the shell holds that have come to rest on a person,
 *  in the order given. The caller orders them with the rest of the queue. */
export function buildWaitingDecisionRows(params: {
  readonly addonAsks: readonly LaneAddonAskRow[]
  readonly gates: readonly PendingGateItem[]
  readonly goalConfirmations: readonly GoalToConfirm[]
  readonly verifications: readonly PendingVerificationItem[]
}): readonly PulseAttentionItem[] {
  return [
    ...params.addonAsks.map(addonAskRow),
    ...listedRows(params.gates.map(gatePlacement)),
    ...params.goalConfirmations.map(goalConfirmationRow),
    ...listedRows(params.verifications.map(verificationPlacement)),
  ]
}

/** The line that says how many rows the shell holds are not in the list
 *  because they wait on a verdict and not on a person, or `null` when there
 *  are none. The list being empty does not say those queues are. */
export function waitingElsewhereCount(params: {
  readonly gates: readonly PendingGateItem[]
  readonly verifications: readonly PendingVerificationItem[]
}): number {
  return (
    elsewhereCount(params.gates.map(gatePlacement))
    + elsewhereCount(params.verifications.map(verificationPlacement))
  )
}

export function waitingElsewhereNote(params: {
  readonly gates: readonly PendingGateItem[]
  readonly verifications: readonly PendingVerificationItem[]
}): string | null {
  const gatesJudging = elsewhereCount(params.gates.map(gatePlacement))
  const verificationsAwaitingVerdict = elsewhereCount(params.verifications.map(verificationPlacement))
  const parts: string[] = []
  if (gatesJudging > 0) parts.push(`판정 중인 채널 Gate ${gatesJudging}건`)
  if (verificationsAwaitingVerdict > 0) parts.push(`판정을 기다리는 검증 ${verificationsAwaitingVerdict}건`)
  return parts.length === 0 ? null : `목록 밖: ${parts.join(' · ')} (「${resolveCopy(NAV_SUBTAB_COPY.inbox)}」·「${resolveCopy(NAV_SUBTAB_COPY.tasks)}」에 있음)`
}

export interface WaitingDecisionSourceNotes {
  /** A source whose read failed: the queue cannot say it is empty. */
  readonly errors: readonly string[]
  /** A source not read, or read in part, with the reason the shell gave. */
  readonly unchecked: readonly string[]
  /** A source's first read is out. */
  readonly loading: boolean
}

type SourceNote =
  | { readonly kind: 'settled' }
  | { readonly kind: 'loading' }
  | { readonly kind: 'error'; readonly text: string }
  | { readonly kind: 'unchecked'; readonly text: string }

/** `reading`: the shell has a read out. `held`: rows of this source the shell
 *  still holds, which after a failed read are the last ones it read. */
function sourceNote(label: string, state: HitlSourceState, reading: boolean, held: number): SourceNote {
  switch (state.kind) {
    case 'ok':
      return { kind: 'settled' }
    case 'failed':
      return {
        kind: 'error',
        text: held > 0
          ? `${label} 조회 실패: ${state.message} (아래 ${label} 행은 마지막으로 읽은 것)`
          : `${label} 조회 실패: ${state.message}`,
      }
    case 'unread':
      return reading ? { kind: 'loading' } : { kind: 'unchecked', text: `${label} (조회 대기)` }
    case 'partial':
      return { kind: 'unchecked', text: `${label} (일부만 확인: ${state.message})` }
    case 'recovered':
      return { kind: 'unchecked', text: `${label} (복구본: ${state.message})` }
  }
}

/** What the queue has to say about the lists it takes from the shell. */
export function waitingDecisionSourceNotes(params: {
  readonly status: HitlSourceStatusMap
  readonly reading: boolean
  readonly held: Readonly<Record<HitlSourceKey, number>>
}): WaitingDecisionSourceNotes {
  const errors: string[] = []
  const unchecked: string[] = []
  let loading = false
  for (const key of ALL_HITL_SOURCES) {
    const note = sourceNote(HITL_SOURCE_LABELS[key], params.status[key], params.reading, params.held[key])
    switch (note.kind) {
      case 'settled':
        break
      case 'loading':
        loading = true
        break
      case 'error':
        errors.push(note.text)
        break
      case 'unchecked':
        unchecked.push(note.text)
        break
    }
  }
  return { errors, unchecked, loading }
}
