/**
 * One Keeper's recorded tool calls: the newest ones, those of a period, those
 * of its connected services in a period or only their failures, or those of one
 * finished turn.
 *
 * Each way of asking is its own field, so an answer cannot be the newest calls
 * in place of what was asked. The server judges every outcome. A result whose
 * text is stored elsewhere arrives as a reference, never as the text.
 */

import { graphql, readInlineData } from 'relay-runtime'
import type { KeeperToolCallsReadBetweenQuery } from '../../__generated__/KeeperToolCallsReadBetweenQuery.graphql'
import type { KeeperToolCallsReadConnectorQuery } from '../../__generated__/KeeperToolCallsReadConnectorQuery.graphql'
import type { KeeperToolCallsReadFailuresQuery } from '../../__generated__/KeeperToolCallsReadFailuresQuery.graphql'
import type { KeeperToolCallsReadRecentQuery } from '../../__generated__/KeeperToolCallsReadRecentQuery.graphql'
import type { KeeperToolCallsReadTurnQuery } from '../../__generated__/KeeperToolCallsReadTurnQuery.graphql'
import type { KeeperToolCallsRead_call$key } from '../../__generated__/KeeperToolCallsRead_call.graphql'
import type {
  KeeperToolCallsRead_window$data,
  KeeperToolCallsRead_window$key,
} from '../../__generated__/KeeperToolCallsRead_window.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { decodeFailed, type ApiError } from '../../core/transport'
import { recordedToolOutcomeOf } from '../../lib/recorded-tool-outcome'
import { err, ok, type Result } from '../../lib/result'
import type { CallRange } from './connector-call-window'
import type { KeeperToolCallEntry, KeeperToolCallsData } from './types'

const callFragment = graphql`
  fragment KeeperToolCallsRead_call on KeeperToolCall @inline {
    ts
    recordKind
    tool
    durationMs
    outcome
    failureClass
    executionId
    hasMcpView
    turnRef
    inputFingerprint
    taskId
    model
    resultBytes
    truncatedTo
    inputJson
    output
    storedOutput {
      sha256
      bytes
      mime
      preview
    }
  }
`

const windowFragment = graphql`
  fragment KeeperToolCallsRead_window on KeeperToolCallWindow @inline {
    keeper
    from
    until
    truncated
    ledgerFrom
    health
    staleReason
    calls {
      ...KeeperToolCallsRead_call
    }
  }
`

const recentQuery = graphql`
  query KeeperToolCallsReadRecentQuery($keeper: String!, $limit: Int!) {
    keeperToolCalls(keeper: $keeper, limit: $limit) {
      keeper
      count
      health
      staleReason
      calls {
        ...KeeperToolCallsRead_call
      }
    }
  }
`

const betweenQuery = graphql`
  query KeeperToolCallsReadBetweenQuery($keeper: String!, $from: Float!, $until: Float!, $limit: Int!) {
    keeperToolCallsBetween(keeper: $keeper, from: $from, until: $until, limit: $limit) {
      ...KeeperToolCallsRead_window
    }
  }
`

const connectorQuery = graphql`
  query KeeperToolCallsReadConnectorQuery($keeper: String!, $from: Float!, $until: Float!, $limit: Int!) {
    keeperConnectorCalls(keeper: $keeper, from: $from, until: $until, limit: $limit) {
      ...KeeperToolCallsRead_window
    }
  }
`

const failuresQuery = graphql`
  query KeeperToolCallsReadFailuresQuery($keeper: String!, $from: Float!, $until: Float!, $limit: Int!) {
    keeperConnectorFailures(keeper: $keeper, from: $from, until: $until, limit: $limit) {
      ...KeeperToolCallsRead_window
    }
  }
`

const turnQuery = graphql`
  query KeeperToolCallsReadTurnQuery($keeper: String!, $turnRef: String!, $limit: Int!) {
    keeperTurnToolCalls(keeper: $keeper, turnRef: $turnRef, limit: $limit) {
      clockReversed
      window {
        ...KeeperToolCallsRead_window
      }
    }
  }
`

function entryOf(keeper: string, ref: KeeperToolCallsRead_call$key): KeeperToolCallEntry {
  const call = readInlineData(callFragment, ref)
  return {
    ts: call.ts,
    record_kind: call.recordKind === 'TOOL_CALL' ? 'tool_call' : 'lifecycle_event',
    keeper,
    tool: call.tool,
    duration_ms: call.durationMs != null && call.durationMs >= 0 ? call.durationMs : null,
    outcome: recordedToolOutcomeOf(call.outcome),
    failure_class: call.failureClass?.toLowerCase(),
    execution_id: call.executionId ?? undefined,
    ...(call.hasMcpView && { hasMcpView: true }),
    turn_ref: call.turnRef ?? undefined,
    input_fingerprint: call.inputFingerprint ?? undefined,
    task_id: call.taskId ?? undefined,
    model: call.model ?? undefined,
    result_bytes: call.resultBytes ?? undefined,
    truncated_to: call.truncatedTo ?? undefined,
    input: JSON.parse(call.inputJson) as unknown,
    // A tool can print the text of a reference. Only the object is one.
    output: call.storedOutput ? { _blob: { ...call.storedOutput } } : call.output,
  }
}

/** An input that is not JSON fails the read, as any answer that cannot be decoded. */
function entriesOf(keeper: string, calls: readonly KeeperToolCallsRead_call$key[]): Result<KeeperToolCallEntry[], ApiError> {
  try {
    return ok(calls.map(call => entryOf(keeper, call)))
  } catch {
    return err(decodeFailed('도구 호출의 입력을 읽을 수 없습니다.'))
  }
}

function windowOf(
  keeper: string, page: KeeperToolCallsRead_window$data, window: KeeperToolCallsData['window'],
): Result<KeeperToolCallsData, ApiError> {
  if (page.keeper !== keeper) return unmatched()
  const entries = entriesOf(keeper, page.calls)
  return !entries.ok ? entries : ok({
    keeper, count: page.calls.length, health: page.health, stale_reason: page.staleReason ?? null,
    entries: entries.value, window,
  })
}

const unmatched = () => err(decodeFailed('요청한 Keeper의 도구 기록이 아닙니다.'))

interface ReadOptions {
  readonly signal?: AbortSignal
  readonly timeoutMs: number
}

async function readRecent(keeper: string, limit: number, options: ReadOptions): Promise<Result<KeeperToolCallsData, ApiError>> {
  const answer = await fetchRelaySnapshot<KeeperToolCallsReadRecentQuery>(recentQuery, { keeper, limit }, options)
  if (!answer.ok) return answer
  const page = answer.value.keeperToolCalls
  if (page.keeper !== keeper) return unmatched()
  const entries = entriesOf(keeper, page.calls)
  return !entries.ok ? entries : ok({
    keeper, count: page.count, health: page.health, stale_reason: page.staleReason ?? null,
    entries: entries.value,
  })
}

// Keeper_tool_call_view.max_limit is the largest window the server returns.
export const KEEPER_TOOL_CALL_LIMIT = 200

export function readKeeperTurnToolCalls(keeper: string, turnRef: string, signal: AbortSignal) {
  return readTurn(keeper, turnRef, KEEPER_TOOL_CALL_LIMIT, { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS })
}

async function readTurn(
  keeper: string, turnRef: string, limit: number, options: ReadOptions, bounds?: { readonly from: number; readonly until: number },
): Promise<Result<KeeperToolCallsData, ApiError>> {
  const answer = await fetchRelaySnapshot<KeeperToolCallsReadTurnQuery>(
    turnQuery, { keeper, turnRef, limit }, { ...options, noStore: true })
  if (!answer.ok) return answer
  const turn = answer.value.keeperTurnToolCalls
  if (!turn) return err(decodeFailed('끝난 턴 기록에서 이 턴을 찾지 못했습니다.'))
  const page = readInlineData<KeeperToolCallsRead_window$key>(windowFragment, turn.window)
  // The link says when the turn ran. Another span means the log now holds something else.
  if (bounds && (page.from !== bounds.from || page.until !== bounds.until)) {
    return err(decodeFailed('링크의 턴 시각이 기록과 다릅니다.'))
  }
  return windowOf(keeper, page, {
    truncated: page.truncated, clockReversed: turn.clockReversed,
    // No retained row anywhere means an empty turn cannot be distinguished
    // from an expired one. Older servers omitted this time even with rows.
    partial: page.ledgerFrom == null ? page.calls.length === 0 : page.ledgerFrom > page.from,
  })
}

async function readFailures(
  keeper: string, from: number, until: number, limit: number, options: ReadOptions,
): Promise<Result<KeeperToolCallsData, ApiError>> {
  const answer = await fetchRelaySnapshot<KeeperToolCallsReadFailuresQuery>(
    failuresQuery, { keeper, from, until, limit }, { ...options, noStore: true })
  if (!answer.ok) return answer
  const page = readInlineData<KeeperToolCallsRead_window$key>(windowFragment, answer.value.keeperConnectorFailures)
  return windowOf(keeper, page, {
    truncated: page.truncated, scope: 'connector_failures', partial: page.ledgerFrom != null && page.ledgerFrom > from,
  })
}

async function readConnector(
  keeper: string, from: number, until: number, limit: number, options: ReadOptions,
): Promise<Result<KeeperToolCallsData, ApiError>> {
  const answer = await fetchRelaySnapshot<KeeperToolCallsReadConnectorQuery>(
    connectorQuery, { keeper, from, until, limit }, { ...options, noStore: true })
  if (!answer.ok) return answer
  const page = readInlineData<KeeperToolCallsRead_window$key>(windowFragment, answer.value.keeperConnectorCalls)
  return windowOf(keeper, page, {
    truncated: page.truncated, scope: 'connector_calls', partial: page.ledgerFrom != null && page.ledgerFrom > from,
    ledgerFrom: page.ledgerFrom ?? undefined,
  })
}

async function readBetween(
  keeper: string, from: number, until: number, limit: number, options: ReadOptions,
): Promise<Result<KeeperToolCallsData, ApiError>> {
  const answer = await fetchRelaySnapshot<KeeperToolCallsReadBetweenQuery>(
    betweenQuery, { keeper, from, until, limit }, options)
  if (!answer.ok) return answer
  const page = readInlineData<KeeperToolCallsRead_window$key>(windowFragment, answer.value.keeperToolCallsBetween)
  return windowOf(keeper, page, {
    truncated: page.truncated, partial: page.ledgerFrom != null && page.ledgerFrom > from, ledgerFrom: page.ledgerFrom ?? undefined,
  })
}

export async function readKeeperToolCalls(
  keeper: string, limit: number, signal?: AbortSignal, period?: CallRange,
): Promise<Result<KeeperToolCallsData, ApiError>> {
  const options = { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS }
  if (period?.kind && period.keeper !== keeper) return unmatched()
  switch (period?.kind) {
    case 'turn': return readTurn(keeper, period.turnRef, limit, options, period)
    case 'failure-turn': return readTurn(keeper, period.turnRef, limit, options)
    case 'calls': return readConnector(keeper, period.from, period.until, limit, options)
    case 'failures': return readFailures(keeper, period.from, period.until, limit, options)
    case undefined: return period
      ? readBetween(keeper, period.from, period.until, limit, options)
      : readRecent(keeper, limit, options)
  }
}
