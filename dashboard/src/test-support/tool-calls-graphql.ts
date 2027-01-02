import type { KeeperToolCallsRead_call$data } from '../__generated__/KeeperToolCallsRead_call.graphql'
import type { PassageEvidenceCallsQuery$data } from '../__generated__/PassageEvidenceCallsQuery.graphql'
import { parseGraphqlRequest } from './graphql-request'

type Turn = NonNullable<PassageEvidenceCallsQuery$data['keeperTurnToolCalls']>
type CallNode = Omit<KeeperToolCallsRead_call$data, ' $fragmentType'> & Pick<Turn['window']['calls'][number], 'surfacePost'>

/** A recorded call as a test writes it. What it leaves out was not recorded. */
export type StubCall = Partial<CallNode> & { readonly input?: unknown }

export interface StubCalls {
  readonly calls?: readonly StubCall[]
  readonly health?: string
  readonly staleReason?: string | null
  readonly truncated?: boolean
  readonly clockReversed?: boolean
  readonly ledgerFrom?: number | null
  readonly from?: number
  readonly until?: number
}

export interface ToolCallsRead {
  readonly kind: 'recent' | 'between' | 'calls' | 'failures' | 'turn'
  readonly keeper: string
  readonly limit: number
  /** The period a period read asked for. */
  readonly from: number
  readonly until: number
  readonly turnRef: string
}

const kinds: Readonly<Record<string, ToolCallsRead['kind']>> = {
  KeeperToolCallsReadRecentQuery: 'recent',
  KeeperToolCallsReadBetweenQuery: 'between',
  KeeperToolCallsReadConnectorQuery: 'calls',
  KeeperToolCallsReadFailuresQuery: 'failures',
  KeeperToolCallsReadTurnQuery: 'turn',
  PassageEvidenceCallsQuery: 'turn',
}

/** What a request asks of one Keeper's tool calls. Null when it reads something else. */
export function toolCallsRead(input: RequestInfo | URL, init?: RequestInit): ToolCallsRead | null {
  const request = parseGraphqlRequest(input, init)
  const kind = request && kinds[request.op]
  if (!kind) return null
  const { keeper, limit, from, until, turnRef } = request.vars
  return { kind, keeper: String(keeper), limit: Number(limit), from: Number(from), until: Number(until), turnRef: String(turnRef) }
}

function node({ input, ...fields }: StubCall): CallNode {
  return {
    ts: 100, recordKind: 'TOOL_CALL', tool: 'read', durationMs: null, outcome: 'SUCCEEDED', failureClass: null,
    executionId: null, hasMcpView: false, turnRef: null, inputFingerprint: null, taskId: null, model: null,
    resultBytes: null, truncatedTo: null, inputJson: JSON.stringify(input ?? null), output: '', storedOutput: null,
    surfacePost: null, ...fields,
  }
}

/** The `data` that answers this read. */
export function toolCallsData(read: ToolCallsRead, page: StubCalls = {}): Record<string, unknown> {
  const { health = 'ok', staleReason = null, truncated = false, ledgerFrom = 0, clockReversed = false } = page
  const calls = (page.calls ?? []).map(node)
  const source = { keeper: read.keeper, health, staleReason, calls }
  if (read.kind === 'recent') return { keeperToolCalls: { ...source, count: calls.length } }
  const window = { ...source, from: page.from ?? read.from, until: page.until ?? read.until, truncated, ledgerFrom }
  switch (read.kind) {
    case 'between': return { keeperToolCallsBetween: window }
    case 'calls': return { keeperConnectorCalls: window }
    case 'failures': return { keeperConnectorFailures: window }
    case 'turn': return { keeperTurnToolCalls: { clockReversed, window } }
  }
}

export function toolCallsReply(read: ToolCallsRead, page?: StubCalls): Response {
  return Response.json({ data: toolCallsData(read, page) })
}
