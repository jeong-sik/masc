import { graphql } from 'relay-runtime'
import type { PassageEvidenceCallsQuery, PassageEvidenceCallsQuery$data } from '../__generated__/PassageEvidenceCallsQuery.graphql'
import { readTurnApprovals } from '../api/patchbay-turn-approvals'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import { fetchRelaySnapshot } from '../core/relay-environment'
import { recordedToolOutcomeOf, type RecordedToolOutcome } from '../lib/recorded-tool-outcome'
import type { PassageAttempt } from './cable-passages'
import { readRunContext, type ReadRunContext } from './run-context'

/** What a call that posted to Slack or Discord left behind. */
export type PostObservation =
  | { readonly kind: 'posted'; readonly service: 'slack' | 'discord'; readonly hasReceipt: boolean
      readonly approvalRef?: string }
  | { readonly kind: 'not_sent' | 'applied_with_failure' | 'unconfirmed' }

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

// The rack shows what ran and what a post left behind. It never asks for a
// call's input or output.
const callsQuery = graphql`
  query PassageEvidenceCallsQuery($keeper: String!, $turnRef: String!) {
    keeperTurnToolCalls(keeper: $keeper, turnRef: $turnRef) {
      clockReversed
      window {
        keeper
        from
        until
        truncated
        health
        calls {
          tool
          ts
          outcome
          durationMs
          surfacePost {
            __typename
            ... on KeeperSurfacePostSent {
              service
              hasReceipt
              approvalRef
            }
            ... on KeeperSurfacePostFailed {
              effect
            }
          }
        }
      }
    }
  }
`

type Turn = NonNullable<PassageEvidenceCallsQuery$data['keeperTurnToolCalls']>
type SurfacePost = Turn['window']['calls'][number]['surfacePost']

function postObservation(post: SurfacePost): PostObservation | undefined {
  if (post?.__typename === 'KeeperSurfacePostSent') {
    const service = post.service === 'SLACK' ? 'slack' : post.service === 'DISCORD' ? 'discord' : null
    return service === null ? undefined
      : { kind: 'posted', service, hasReceipt: post.hasReceipt, approvalRef: post.approvalRef ?? undefined }
  }
  if (post?.__typename !== 'KeeperSurfacePostFailed') return undefined
  switch (post.effect) {
    case 'PROVEN_PRE_EFFECT': return { kind: 'not_sent' }
    case 'PROVEN_POST_EFFECT': return { kind: 'applied_with_failure' }
    case 'EFFECT_OUTCOME_UNKNOWN': return { kind: 'unconfirmed' }
    default: return undefined
  }
}

// Only a closed attempt has a call span, and the log must still give the same one.
async function readTurnCalls(keeper: string, turn: PassageAttempt, signal: AbortSignal): Promise<TurnCalls | null> {
  const answer = await fetchRelaySnapshot<PassageEvidenceCallsQuery>(
    callsQuery, { keeper, turnRef: turn.ref }, { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, noStore: true })
  const found = answer.ok ? answer.value.keeperTurnToolCalls : null
  if (!found || found.window.keeper !== keeper
    || found.window.from !== turn.start || found.window.until !== turn.until) return null
  const { calls, health, truncated } = found.window
  return {
    entries: calls.map(({ tool, ts, outcome, durationMs, surfacePost }) => ({
      tool, at: ts, outcome: recordedToolOutcomeOf(outcome), post: postObservation(surfacePost),
      durationMs: durationMs !== null && durationMs >= 0 ? durationMs : undefined,
    })),
    truncated, gap: health === 'coverage_gap', reversed: found.clockReversed,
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
