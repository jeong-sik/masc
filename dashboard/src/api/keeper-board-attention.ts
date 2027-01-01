/**
 * Read-only Keeper Board-Attention query (`Query.keeperBoardAttention`).
 *
 * Strictly read-only per `docs/constitution.xml` `<keeper_attention>`:
 * surfaces waiting/failed/held candidate counts and candidate/partition ledger
 * read errors with zero mutation or re-enqueue actions.
 */

import { graphql } from 'relay-runtime'
import type { KeeperBoardAttentionQuery } from '../__generated__/KeeperBoardAttentionQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import { keeperRosterSources } from '../core/observer'
import { fetchRelaySnapshot } from '../core/relay-environment'
import { type FetchReason, resourceCache } from '../core/resource-cache'
import { type ApiError, decodeFailed } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { isRecord } from '../lib/type-guards'

export const keeperBoardAttentionQuery = graphql`
  query KeeperBoardAttentionQuery($keeper: String!) {
    keeperBoardAttention(keeper: $keeper) {
      keepers {
        keeperName
        waiting {
          count
          oldestCreatedAt
        }
        failed {
          count
          latestFailedAt
        }
        held {
          reason
          count
          latestBlockedAt
        }
      }
      errors {
        __typename
        ... on KeeperBoardAttentionLedgerUnavailable {
          keeperName
          ledger
        }
        ... on KeeperBoardAttentionRowsUnreadable {
          keeperName
          ledger
          rows
        }
      }
    }
  }
`

export type BoardAttentionHeldReason =
  | 'candidate_membership_conflict'
  | 'durable_partition_invariant'
  | 'exact_flow_replayed'
  | 'exact_flow_bookkeeping_failed'
  | 'exact_completion_failed'
  | 'unexpected_worker_failure'
  | 'exact_execution_quarantined'

export type BoardAttentionLedger = 'candidate' | 'partition'

export interface KeeperBoardAttentionWaiting {
  readonly count: number
  readonly oldestCreatedAt: number
}

export interface KeeperBoardAttentionFailed {
  readonly count: number
  readonly latestFailedAt: number
}

export interface KeeperBoardAttentionHeld {
  readonly reason: BoardAttentionHeldReason
  readonly count: number
  readonly latestBlockedAt: number
}

export interface KeeperBoardAttentionKeeper {
  readonly keeperName: string
  readonly waiting: KeeperBoardAttentionWaiting | null
  readonly failed: KeeperBoardAttentionFailed | null
  readonly held: readonly KeeperBoardAttentionHeld[]
}

export type KeeperBoardAttentionReadError =
  | {
      readonly kind: 'ledger_unavailable'
      readonly keeperName: string
      readonly ledger: BoardAttentionLedger
    }
  | {
      readonly kind: 'rows_unreadable'
      readonly keeperName: string
      readonly ledger: BoardAttentionLedger
      readonly rows: number
    }

export interface KeeperBoardAttentionData {
  readonly keeper: string
  readonly keepers: readonly KeeperBoardAttentionKeeper[]
  readonly errors: readonly KeeperBoardAttentionReadError[]
}

type AttentionPayload = KeeperBoardAttentionQuery['response']['keeperBoardAttention']
type WireKeeper = AttentionPayload['keepers'][number]
type WireHeldReason = WireKeeper['held'][number]['reason']
type WireReadError = AttentionPayload['errors'][number]
type WireLedger = Extract<
  WireReadError,
  { readonly __typename: 'KeeperBoardAttentionLedgerUnavailable' }
>['ledger']

const UNREADABLE = 'Query.keeperBoardAttention 응답 형식을 해석하지 못했습니다.'

function nonEmptyName(raw: unknown, field: string): Result<string, ApiError> {
  if (typeof raw !== 'string' || raw.trim() === '' || raw !== raw.trim()) {
    return err(decodeFailed(`${UNREADABLE} (${field})`, 'invalid_board_attention'))
  }
  return ok(raw.trim())
}

function positiveCount(raw: unknown, field: string): Result<number, ApiError> {
  if (typeof raw !== 'number' || !Number.isSafeInteger(raw) || raw <= 0) {
    return err(decodeFailed(`${UNREADABLE} (${field})`, 'invalid_board_attention'))
  }
  return ok(raw)
}

function finiteNumber(raw: unknown, field: string): Result<number, ApiError> {
  if (typeof raw !== 'number' || !Number.isFinite(raw)) {
    return err(decodeFailed(`${UNREADABLE} (${field})`, 'invalid_board_attention'))
  }
  return ok(raw)
}

function decodeHeldReason(raw: WireHeldReason): Result<BoardAttentionHeldReason, ApiError> {
  switch (raw) {
    case 'CANDIDATE_MEMBERSHIP_CONFLICT':
      return ok('candidate_membership_conflict')
    case 'DURABLE_PARTITION_INVARIANT':
      return ok('durable_partition_invariant')
    case 'EXACT_FLOW_REPLAYED':
      return ok('exact_flow_replayed')
    case 'EXACT_FLOW_BOOKKEEPING_FAILED':
      return ok('exact_flow_bookkeeping_failed')
    case 'EXACT_COMPLETION_FAILED':
      return ok('exact_completion_failed')
    case 'UNEXPECTED_WORKER_FAILURE':
      return ok('unexpected_worker_failure')
    case 'EXACT_EXECUTION_QUARANTINED':
      return ok('exact_execution_quarantined')
    default: {
      const unknownReason: '%future added value' = raw
      return err(
        decodeFailed(
          `${UNREADABLE} (알 수 없는 보류 사유: ${String(unknownReason)})`,
          'invalid_board_attention',
        ),
      )
    }
  }
}

function decodeLedger(raw: WireLedger): Result<BoardAttentionLedger, ApiError> {
  switch (raw) {
    case 'CANDIDATE':
      return ok('candidate')
    case 'PARTITION':
      return ok('partition')
    default: {
      const unknownLedger: '%future added value' = raw
      return err(
        decodeFailed(
          `${UNREADABLE} (알 수 없는 원장: ${String(unknownLedger)})`,
          'invalid_board_attention',
        ),
      )
    }
  }
}

function decodeKeeperRow(raw: WireKeeper): Result<KeeperBoardAttentionKeeper, ApiError> {
  const row: unknown = raw
  if (!isRecord(row) || !Array.isArray(row.held)) {
    return err(decodeFailed(`${UNREADABLE} (keepers 항목)`, 'invalid_board_attention'))
  }
  const keeperName = nonEmptyName(raw.keeperName, 'keeperName')
  if (!keeperName.ok) return keeperName

  let waiting: KeeperBoardAttentionWaiting | null = null
  if (raw.waiting === undefined || raw.failed === undefined) {
    return err(decodeFailed(`${UNREADABLE} (waiting / failed 누락)`, 'invalid_board_attention'))
  }
  if (raw.waiting !== null) {
    const rawWaiting: unknown = raw.waiting
    if (!isRecord(rawWaiting)) {
      return err(decodeFailed(`${UNREADABLE} (waiting)`, 'invalid_board_attention'))
    }
    const count = positiveCount(raw.waiting.count, 'waiting.count')
    if (!count.ok) return count
    const oldestCreatedAt = finiteNumber(raw.waiting.oldestCreatedAt, 'waiting.oldestCreatedAt')
    if (!oldestCreatedAt.ok) return oldestCreatedAt
    waiting = { count: count.value, oldestCreatedAt: oldestCreatedAt.value }
  }

  let failed: KeeperBoardAttentionFailed | null = null
  if (raw.failed !== null) {
    const rawFailed: unknown = raw.failed
    if (!isRecord(rawFailed)) {
      return err(decodeFailed(`${UNREADABLE} (failed)`, 'invalid_board_attention'))
    }
    const count = positiveCount(raw.failed.count, 'failed.count')
    if (!count.ok) return count
    const latestFailedAt = finiteNumber(raw.failed.latestFailedAt, 'failed.latestFailedAt')
    if (!latestFailedAt.ok) return latestFailedAt
    failed = { count: count.value, latestFailedAt: latestFailedAt.value }
  }

  const held: KeeperBoardAttentionHeld[] = []
  for (const item of raw.held) {
    const rawItem: unknown = item
    if (!isRecord(rawItem)) {
      return err(decodeFailed(`${UNREADABLE} (held 항목)`, 'invalid_board_attention'))
    }
    const reason = decodeHeldReason(item.reason)
    if (!reason.ok) return reason
    if (held.some((existing) => existing.reason === reason.value)) {
      return err(decodeFailed(`${UNREADABLE} (held.reason 중복)`, 'invalid_board_attention'))
    }
    const count = positiveCount(item.count, 'held.count')
    if (!count.ok) return count
    const latestBlockedAt = finiteNumber(item.latestBlockedAt, 'held.latestBlockedAt')
    if (!latestBlockedAt.ok) return latestBlockedAt
    held.push({
      reason: reason.value,
      count: count.value,
      latestBlockedAt: latestBlockedAt.value,
    })
  }

  return ok({ keeperName: keeperName.value, waiting, failed, held })
}

function decodeReadError(raw: WireReadError): Result<KeeperBoardAttentionReadError, ApiError> {
  const entry: unknown = raw
  if (!isRecord(entry)) {
    return err(decodeFailed(`${UNREADABLE} (errors 항목)`, 'invalid_board_attention'))
  }
  switch (raw.__typename) {
    case 'KeeperBoardAttentionLedgerUnavailable': {
      const keeperName = nonEmptyName(raw.keeperName, 'error.keeperName')
      if (!keeperName.ok) return keeperName
      const ledger = decodeLedger(raw.ledger)
      if (!ledger.ok) return ledger
      return ok({ kind: 'ledger_unavailable', keeperName: keeperName.value, ledger: ledger.value })
    }
    case 'KeeperBoardAttentionRowsUnreadable': {
      const keeperName = nonEmptyName(raw.keeperName, 'error.keeperName')
      if (!keeperName.ok) return keeperName
      const ledger = decodeLedger(raw.ledger)
      if (!ledger.ok) return ledger
      const rows = positiveCount(raw.rows, 'error.rows')
      if (!rows.ok) return rows
      return ok({
        kind: 'rows_unreadable',
        keeperName: keeperName.value,
        ledger: ledger.value,
        rows: rows.value,
      })
    }
    case '%other':
      return err(decodeFailed(`${UNREADABLE} (알 수 없는 오류 유형)`, 'invalid_board_attention'))
    default: {
      const exhaustive: never = raw
      void exhaustive
      return err(decodeFailed(`${UNREADABLE} (알 수 없는 오류 유형)`, 'invalid_board_attention'))
    }
  }
}

export function decodeKeeperBoardAttention(
  raw: AttentionPayload,
  requestedKeeper: string,
): Result<KeeperBoardAttentionData, ApiError> {
  const payload: unknown = raw
  if (!isRecord(payload) || !Array.isArray(payload.keepers) || !Array.isArray(payload.errors)) {
    return err(decodeFailed(UNREADABLE, 'invalid_board_attention'))
  }
  const keepers: KeeperBoardAttentionKeeper[] = []
  for (const row of raw.keepers) {
    const decoded = decodeKeeperRow(row)
    if (!decoded.ok) return decoded
    if (decoded.value.keeperName !== requestedKeeper) continue
    if (keepers.length) return err(decodeFailed(`${UNREADABLE} (keeperName 중복)`, 'invalid_board_attention'))
    keepers.push(decoded.value)
  }
  const errors: KeeperBoardAttentionReadError[] = []
  for (const item of raw.errors) {
    const decoded = decodeReadError(item)
    if (!decoded.ok) return decoded
    if (decoded.value.keeperName === requestedKeeper) errors.push(decoded.value)
  }
  return ok({ keeper: requestedKeeper, keepers, errors })
}

export function boardAttentionKey(keeperName: string): string {
  return `keepers:board-attention:${keeperName}`
}

export function boardAttentionEntryFor(
  data: KeeperBoardAttentionData,
  keeperName: string,
): KeeperBoardAttentionKeeper | null {
  if (data.keeper !== keeperName) return null
  return data.keepers.find((row) => row.keeperName === keeperName) ?? null
}

export function observeKeeperBoardAttention(keeperName: string) {
  return resourceCache.observe<KeeperBoardAttentionData>(boardAttentionKey(keeperName))
}

export function loadKeeperBoardAttention(
  keeperName: string,
  reason: FetchReason = 'mount',
) {
  return resourceCache.fetch<KeeperBoardAttentionData>(
    boardAttentionKey(keeperName),
    async (signal) => {
      const res = await fetchRelaySnapshot<KeeperBoardAttentionQuery>(
        keeperBoardAttentionQuery,
        { keeper: keeperName },
        { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      )
      if (!res.ok) return res
      return decodeKeeperBoardAttention(res.value.keeperBoardAttention, keeperName)
    },
    {
      ttlMs: 15_000,
      topics: ['board', 'keeper', keeperRosterSources.turns],
      reason,
    },
  )
}
