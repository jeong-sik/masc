/**
 * Lightweight `DashboardGateQueueQuery` reader for the App Shell (`shell/shell-state.ts`).
 *
 * Kept separate from `api/dashboard-gate-read.ts` so Shell boot never bundles
 * the full `DashboardGateQuery` Relay AST and Inbox gate mappers into `app-core`.
 */

import { graphql } from 'relay-runtime'
import type {
  DashboardGateApprovalQueuePhase,
  DashboardGateQueueQuery,
} from '../__generated__/DashboardGateQueueQuery.graphql'
import { fetchRelaySnapshot, type FetchRelaySnapshotOptions } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { asFiniteNumber, asNonEmptyString, asSafeInt } from '../lib/json-coerce'
import { ok, type Result } from '../lib/result'
import type { ApprovalQueuePhase } from '../types/gate'

const dashboardGateQueueQuery = graphql`
  query DashboardGateQueueQuery {
    dashboardGate {
      approvalQueue {
        __typename
        ... on DashboardGateApprovalQueueReady {
          items {
            approvalId
            keeperName
            toolName
            sequence
            requestedAt
            waitingSec
            phase
            waitsForPerson
            pushedToOperator
          }
        }
        ... on DashboardGateApprovalQueueUnavailable {
          code
          title
          operatorDetail
          severity
          icon
        }
      }
    }
  }
`

export function mapRelayApprovalQueuePhase(
  phase: DashboardGateApprovalQueuePhase,
): ApprovalQueuePhase | null {
  switch (phase) {
    case 'QUEUED':
      return 'queued'
    case 'JUDGING':
      return 'judging'
    case 'HUMAN_REQUIRED':
      return 'human_required'
    case 'BLOCKED':
      return 'blocked'
    default: {
      const unnamed: '%future added value' = phase
      void unnamed
      return null
    }
  }
}

export interface RelayGateQueueItem {
  readonly id: string
  readonly keeper: string
  readonly toolName: string
  readonly sequence: number
  readonly waitingSec: number | null
  readonly requestedAt: number | null
  readonly phase: ApprovalQueuePhase | null
  readonly waitsForPerson: boolean
  /** Whether the server pushes this row to the browsers of the operator's
   *  Admin accounts; null when it cannot say whose Keeper asks. */
  readonly pushedToOperator: boolean | null
}

export type RelayGateQueueDecodeResult =
  | { readonly ok: true; readonly rows: readonly RelayGateQueueItem[] }
  | { readonly ok: false; readonly unavailable: boolean; readonly error: string }

/**
 * Strict mapper for Shell's `DashboardGateQueueQuery` read.
 * Fails the whole queue when unavailable or
 * when any row violates `(approvalId, keeperName, toolName, sequence > 0)`.
 */
export function mapRelayDashboardGateQueue(
  approvalQueue: DashboardGateQueueQuery['response']['dashboardGate']['approvalQueue'] | null | undefined,
): RelayGateQueueDecodeResult {
  if (!approvalQueue) {
    return { ok: false, unavailable: false, error: '채널 Gate 응답 형식이 잘못되었습니다.' }
  }
  switch (approvalQueue.__typename) {
    case 'DashboardGateApprovalQueueUnavailable': {
      const reason =
        asNonEmptyString(approvalQueue.operatorDetail)
        ?? asNonEmptyString(approvalQueue.title)
        ?? 'unavailable'
      return { ok: false, unavailable: true, error: reason }
    }
    case 'DashboardGateApprovalQueueReady': {
      const rows: RelayGateQueueItem[] = []
      for (const row of approvalQueue.items) {
        const id = asNonEmptyString(row.approvalId)
        const keeper = asNonEmptyString(row.keeperName)
        const toolName = asNonEmptyString(row.toolName)
        const sequence = asSafeInt(row.sequence)
        if (!id || !keeper || !toolName || sequence === null || sequence <= 0) {
          return {
            ok: false,
            unavailable: false,
            error: '대기 목록에 서버 계약과 다른 줄이 있습니다(id·keeper_name·tool_name·sequence).',
          }
        }
        rows.push({
          id,
          keeper,
          toolName,
          sequence,
          waitingSec: asFiniteNumber(row.waitingSec),
          requestedAt: asFiniteNumber(row.requestedAt),
          phase: mapRelayApprovalQueuePhase(row.phase),
          waitsForPerson: row.waitsForPerson,
          pushedToOperator: row.pushedToOperator ?? null,
        })
      }
      return { ok: true, rows }
    }
    default: {
      const unnamed: '%other' = approvalQueue.__typename
      return {
        ok: false,
        unavailable: false,
        error: `알 수 없는 채널 Gate 대기열 응답 형식입니다: ${String(unnamed)}`,
      }
    }
  }
}

export async function readDashboardGateQueue(
  opts: FetchRelaySnapshotOptions = {},
): Promise<Result<RelayGateQueueDecodeResult, ApiError>> {
  const res = await fetchRelaySnapshot<DashboardGateQueueQuery>(
    dashboardGateQueueQuery,
    {},
    opts,
  )
  if (!res.ok) return res
  return ok(mapRelayDashboardGateQueue(res.value?.dashboardGate?.approvalQueue))
}
