import { readRunContext, type ReadRunContext } from './run-context'
import { readTurnApprovals } from '../api/patchbay-turn-approvals'
import type { RecordedToolOutcome } from '../lib/recorded-tool-outcome'
import type { PostObservation } from '../workspaces/keepers/types'
import type { PassageAttempt } from './cable-passages'

export interface RunCall {
  readonly tool: string
  readonly at: number
  readonly outcome: RecordedToolOutcome
  readonly durationMs?: number
  readonly post?: PostObservation
}

export interface TurnCalls {
  readonly entries: readonly RunCall[]
  readonly truncated: boolean
  readonly gap: boolean
  readonly reversed: boolean
}

// Share the timeline's exact-turn lookup and window validation. Never carry
// input/output bodies into the rack. Only a closed attempt has a call span.
async function readTurnCalls(keeper: string, turn: PassageAttempt, signal: AbortSignal): Promise<TurnCalls | null> {
  const { fetchKeeperToolCallsApi } = await import('../workspaces/keepers/keeper-turn-evidence-api')
  if (signal.aborted) return null
  const response = await fetchKeeperToolCallsApi(keeper, undefined, signal, 'workspace', {
    kind: 'turn', keeper, turnRef: turn.ref, from: turn.start, until: turn.until,
  }, 'patchbay')
  if (!response.ok) return null
  const { entries, health, retained, window } = response.value
  if (!window || retained || entries.some(row => row.record_kind !== 'tool_call')) return null
  return {
    entries: entries.map(({ tool, ts, outcome, duration_ms, post }) => ({
      tool, at: ts, outcome, post, durationMs: duration_ms > 0 ? duration_ms : undefined,
    })),
    truncated: window.truncated, gap: health === 'coverage_gap', reversed: window.clockReversed === true,
  }
}

// A wait detail needs only the other turn's record. It must not fetch
// that turn's prompt, memory, approval history or delegation graph.
async function readWaitRecord(keeper: string, ref: string, signal: AbortSignal) {
  const api = await import('../workspaces/keepers/keeper-turn-evidence-api')
  if (signal.aborted) return null
  const result = await api.fetchKeeperTurnRecordApi(keeper, ref, signal)
  if (!result.ok || signal.aborted) return null
  return { kind: result.value.turn_kind, requestMs: result.value.request_latency_ms }
}

export interface PassageEvidence {
  readonly approvals: typeof readTurnApprovals
  readonly calls: typeof readTurnCalls
  readonly context?: ReadRunContext
  readonly waitRecord?: typeof readWaitRecord
}

export const passageEvidence = { approvals: readTurnApprovals, calls: readTurnCalls, context: readRunContext, waitRecord: readWaitRecord }
