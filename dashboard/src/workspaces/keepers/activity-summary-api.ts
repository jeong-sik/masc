import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { apiGet, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'

// GET /api/v1/keepers/<name>/activity-summary (RFC
// a-window-summary-starts-from-counted-facts §3.2). Every token is a closed
// set the server writes; an unknown one refuses the whole answer instead of
// being shown as something else.

export const turnOutcomes = [
  'completed', 'errored', 'cancelled', 'save_failed', 'stale_save', 'close_missing', 'process_exited', 'rolled_over',
] as const
export type TurnOutcome = typeof turnOutcomes[number]

export const failureClasses = [
  'dependency_unavailable', 'policy_rejection', 'runtime_failure', 'workflow_rejection', 'operator_cancelled',
] as const
export type FailureClass = typeof failureClasses[number]

export interface TurnRef {
  readonly traceId: string
  readonly turn: number
}

export type TurnEnd =
  | { readonly kind: 'closed'; readonly outcome: TurnOutcome }
  | { readonly kind: 'open' }
  | { readonly kind: 'not_in_log' }

export interface ToolCount {
  readonly tool: string
  readonly calls: number
  readonly repeated: number
  readonly failed: number
}

export interface SummaryTurn extends TurnRef {
  readonly openedAt: number | null
  readonly firstCallAt: number
  readonly lastCallAt: number
  readonly ended: TurnEnd
  readonly tools: readonly ToolCount[]
}

export type Attention =
  | { readonly kind: 'ended_not_completed'; readonly turn: TurnRef; readonly outcome: TurnOutcome; readonly calls: number }
  | { readonly kind: 'failed_calls'; readonly failureClass: FailureClass | null; readonly calls: number }
  | { readonly kind: 'repeated_calls'; readonly calls: number; readonly turns: number }

export interface ActivitySummary {
  readonly keeper: string
  readonly from: number
  readonly until: number
  readonly calls: number
  readonly callsOutsideTurns: number
  readonly truncated: boolean
  readonly ledgerFrom: number | null
  // Where the counting starts; [countedFrom, until) is what the counts are of.
  readonly countedFrom: number
  readonly turns: readonly SummaryTurn[]
  readonly attention: readonly Attention[]
}

type Fields = Readonly<Record<string, unknown>>

function fields(raw: unknown, where: string): Fields {
  if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) throw new Error(`${where} is not an object`)
  return raw as Fields
}

function num(o: Fields, key: string): number {
  const value = o[key]
  if (typeof value !== 'number' || !Number.isFinite(value)) throw new Error(`${key} is not a number`)
  return value
}

function count(o: Fields, key: string): number {
  const value = num(o, key)
  if (!Number.isInteger(value) || value < 0) throw new Error(`${key} is not a count`)
  return value
}

function str(o: Fields, key: string): string {
  const value = o[key]
  if (typeof value !== 'string') throw new Error(`${key} is not a string`)
  return value
}

function numOrNull(o: Fields, key: string): number | null {
  return o[key] === null ? null : num(o, key)
}

function list(o: Fields, key: string): readonly unknown[] {
  const value = o[key]
  if (!Array.isArray(value)) throw new Error(`${key} is not a list`)
  return value
}

function token<T extends string>(set: readonly T[], o: Fields, key: string): T {
  const value = str(o, key)
  const found = set.find(item => item === value)
  if (found === undefined) throw new Error(`${key} ${value} is unknown`)
  return found
}

function turnRef(o: Fields): TurnRef {
  return { traceId: str(o, 'trace_id'), turn: count(o, 'turn') }
}

function turnEnd(o: Fields): TurnEnd {
  const kind = str(o, 'ended')
  switch (kind) {
    case 'closed': return { kind, outcome: token(turnOutcomes, o, 'outcome') }
    case 'open':
    case 'not_in_log':
      if (o.outcome !== null) throw new Error(`a turn that is ${kind} has an outcome`)
      return { kind }
    default: throw new Error(`ended ${kind} is unknown`)
  }
}

function toolCount(raw: unknown): ToolCount {
  const o = fields(raw, 'tool')
  return { tool: str(o, 'tool'), calls: count(o, 'calls'), repeated: count(o, 'repeated'), failed: count(o, 'failed') }
}

function summaryTurn(raw: unknown): SummaryTurn {
  const o = fields(raw, 'turn')
  return {
    ...turnRef(o),
    openedAt: numOrNull(o, 'opened_at'),
    firstCallAt: num(o, 'first_call_at'),
    lastCallAt: num(o, 'last_call_at'),
    ended: turnEnd(o),
    tools: list(o, 'tools').map(toolCount),
  }
}

function attention(raw: unknown): Attention {
  const o = fields(raw, 'attention')
  const kind = str(o, 'kind')
  switch (kind) {
    case 'ended_not_completed':
      return { kind, turn: turnRef(o), outcome: token(turnOutcomes, o, 'outcome'), calls: count(o, 'calls') }
    case 'failed_calls':
      return {
        kind,
        failureClass: o.failure_class === null ? null : token(failureClasses, o, 'failure_class'),
        calls: count(o, 'calls'),
      }
    case 'repeated_calls': return { kind, calls: count(o, 'calls'), turns: count(o, 'turns') }
    default: throw new Error(`attention ${kind} is unknown`)
  }
}

export function decodeActivitySummary(raw: unknown, keeper: string): ActivitySummary {
  const o = fields(raw, 'summary')
  const owner = str(o, 'keeper')
  if (owner !== keeper) throw new Error(`the summary is of ${owner}, not ${keeper}`)
  if (typeof o.truncated !== 'boolean') throw new Error('truncated is not a boolean')
  return {
    keeper: owner,
    from: num(o, 'from'),
    until: num(o, 'until'),
    calls: count(o, 'calls'),
    callsOutsideTurns: count(o, 'calls_outside_turns'),
    truncated: o.truncated,
    ledgerFrom: numOrNull(o, 'ledger_from'),
    countedFrom: num(o, 'counted_from'),
    turns: list(o, 'turns').map(summaryTurn),
    attention: list(o, 'attention').map(attention),
  }
}

// [from, until) in Unix seconds, the server's clock unit.
export function fetchActivitySummaryApi(
  keeper: string, from: number, until: number, signal?: AbortSignal,
): Promise<Result<ActivitySummary, ApiError>> {
  const query = new URLSearchParams({ from: String(from), until: String(until) })
  return apiGet<ActivitySummary>(`/api/v1/keepers/${encodeURIComponent(keeper)}/activity-summary?${query}`, {
    signal,
    timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    decode: raw => decodeActivitySummary(raw, keeper),
  })
}
