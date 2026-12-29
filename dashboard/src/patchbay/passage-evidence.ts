import { readTurnApprovals } from '../api/patchbay-turn-approvals'
import type { RecordedToolOutcome } from '../lib/recorded-tool-outcome'
import type { PassageAttempt } from './cable-passages'

export interface TurnCalls {
  readonly entries: readonly { readonly tool: string; readonly at: number; readonly outcome: RecordedToolOutcome }[]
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
  })
  if (!response.ok) return null
  const { entries, health, retained, window } = response.value
  if (!window || retained || entries.some(row => row.record_kind !== 'tool_call')) return null
  return {
    entries: entries.map(({ tool, ts, outcome }) => ({ tool, at: ts, outcome })),
    truncated: window.truncated, gap: health === 'coverage_gap', reversed: window.clockReversed === true,
  }
}

export const passageEvidence = { approvals: readTurnApprovals, calls: readTurnCalls }
export type PassageEvidence = typeof passageEvidence
