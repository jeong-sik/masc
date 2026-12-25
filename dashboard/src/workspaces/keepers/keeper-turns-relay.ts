/** The turns every Keeper runs now, read through Relay. */

import { graphql } from 'relay-runtime'
import type { KeeperTurnsRelayQuery$data } from '../../__generated__/KeeperTurnsRelayQuery.graphql'
import { err, ok, type Result } from '../../lib/result'
import { type ApiError, decodeFailed } from '../../core/transport'
import { decodeOpenActivities } from './turn-open-work'
import {
  decodeTurnPreparation,
  decodeTurnWorkContext,
  decodeWaitingSummary,
  decodeWaitingUnavailable,
} from './turn-context'
import type {
  KeeperActiveTurn,
  KeeperActiveTurnPreview,
  KeeperPreparationRequirement,
  KeeperRosterItem,
  KeeperWaitingSummary,
  KeeperWaitingUnavailable,
  TurnActivity,
} from './types'
import { isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../../lib/json-coerce'

export interface TurnListItem {
  readonly keeper_name: string
  readonly status: 'ok' | 'unavailable'
  readonly chat_control_token: string | null
  readonly active: KeeperRosterItem['active_turn']
  /** The running turn's interrupt token, kept only when the Owner names the
   * turn `autonomous`. A Steer may cut that turn; a chat operation another
   * client sent and a maintenance run are never Steer targets. */
  readonly autonomous_interrupt_token: string | null
  readonly waiting: KeeperWaitingSummary | KeeperWaitingUnavailable | null
}

export const keeperTurnsRelayQuery = graphql`
  query KeeperTurnsRelayQuery {
    keeperTurns {
      observerInstanceId
      waitingErrors {
        source
        waitingOn
        what
        wakeProducer
        nextAction
      }
      keepers {
        __typename
        ... on KeeperTurnReady {
          keeperName
          chatControlToken
          turn {
            lane
            turnRef
            startedAtUnix
            interruptToken
            ownerKey
            previewObservedThrough
            preview {
              statusText
              runtimeId
              activity
              openActivities {
                __typename
                ... on KeeperTurnOpenResponse {
                  channel
                  prefill {
                    processedTokens
                    totalTokens
                  }
                  startedAtUnix
                  sinceUnix
                }
                ... on KeeperTurnOpenTool {
                  toolUseId
                  name
                  stage
                  startedAtUnix
                  sinceUnix
                  cohort {
                    batchIndex
                    batchSize
                    concurrent
                  }
                  reach
                }
              }
              textTail
              lastTool
              lastFailure
              updatedAtUnix
              revision
              preparation {
                phase
                startedAtUnix
                state
              }
              workContext {
                taskId
                startReasons
              }
            }
          }
          waiting {
            state
            waitingCount
            stateHoldingCount
            sources {
              source
              count
            }
            dueAt
            waitingHeads {
              source
              what
              dueAt
              nextAction
            }
          }
        }
        ... on KeeperTurnUnavailable {
          keeperName
          detail
          waiting {
            state
            waitingCount
            stateHoldingCount
            sources {
              source
              count
            }
            dueAt
            waitingHeads {
              source
              what
              dueAt
              nextAction
            }
          }
        }
      }
    }
  }
`

export function mapRelayPreparationRequirement(
  raw: 'RUNTIME_CHECK_REQUIRED' | 'SANDBOX_CHECK_REQUIRED' | 'DECLARATION_INVALID' | '%future added value',
): Result<KeeperPreparationRequirement, ApiError> {
  switch (raw) {
    case 'RUNTIME_CHECK_REQUIRED':
      return ok('runtime_check_required')
    case 'SANDBOX_CHECK_REQUIRED':
      return ok('sandbox_check_required')
    case 'DECLARATION_INVALID':
      return ok('declaration_invalid')
    default: {
      const unknownReq: '%future added value' = raw
      return err(decodeFailed(`Query.keepers: 알 수 없는 KeeperPreparationRequirement 값: ${String(unknownReq)}`, 'invalid_keeper_roster'))
    }
  }
}

function mapRelayTurnLane(
  raw: 'AUTONOMOUS' | 'CHAT_OPERATION' | 'MAINTENANCE' | '%future added value',
): Result<'autonomous' | 'chat_operation' | 'maintenance', ApiError> {
  switch (raw) {
    case 'AUTONOMOUS':
      return ok('autonomous')
    case 'CHAT_OPERATION':
      return ok('chat_operation')
    case 'MAINTENANCE':
      return ok('maintenance')
    default: {
      const unknownLane: '%future added value' = raw
      return err(decodeFailed(`Query.keeperTurns: 알 수 없는 KeeperTurnLane 값: ${String(unknownLane)}`, 'invalid_keeper_turns'))
    }
  }
}

function mapRelayTurnActivity(
  raw: 'PREPARING' | 'AWAITING_RESPONSE' | 'RECEIVING_RESPONSE' | 'TOOL_OBSERVED' | 'FAILED' | '%future added value',
): Result<TurnActivity, ApiError> {
  switch (raw) {
    case 'PREPARING':
      return ok('preparing')
    case 'AWAITING_RESPONSE':
      return ok('waiting')
    case 'RECEIVING_RESPONSE':
      return ok('streaming')
    case 'TOOL_OBSERVED':
      return ok('tool')
    case 'FAILED':
      return ok('failed')
    default: {
      const unknownActivity: '%future added value' = raw
      return err(decodeFailed(`Query.keeperTurns: 알 수 없는 KeeperTurnActivity 값: ${String(unknownActivity)}`, 'invalid_keeper_turns'))
    }
  }
}

function mapRelayPreparationPhase(
  raw: 'TASK' | 'WORLD' | 'CONTEXT' | 'PROMPT' | 'TOOLS' | 'SKILLS' | 'LANE_INPUTS' | 'WORKSPACE_MEMORY' | 'WIKI' | '%future added value',
): Result<string, ApiError> {
  switch (raw) {
    case 'TASK':
      return ok('task')
    case 'WORLD':
      return ok('world')
    case 'CONTEXT':
      return ok('context')
    case 'PROMPT':
      return ok('prompt')
    case 'TOOLS':
      return ok('tools')
    case 'SKILLS':
      return ok('skills')
    case 'LANE_INPUTS':
      return ok('lane_inputs')
    case 'WORKSPACE_MEMORY':
      return ok('workspace_memory')
    case 'WIKI':
      return ok('wiki')
    default: {
      const unknownPhase: '%future added value' = raw
      return err(decodeFailed(`Query.keeperTurns: 알 수 없는 KeeperTurnPreparationPhase 값: ${String(unknownPhase)}`, 'invalid_keeper_turns'))
    }
  }
}

function mapRelayPreparationState(
  raw: 'ACTIVE' | 'PREPARED' | 'REJECTED' | 'RAISED' | 'CANCELLED' | '%future added value',
): Result<'active' | 'prepared' | 'rejected' | 'raised' | 'cancelled', ApiError> {
  switch (raw) {
    case 'ACTIVE':
      return ok('active')
    case 'PREPARED':
      return ok('prepared')
    case 'REJECTED':
      return ok('rejected')
    case 'RAISED':
      return ok('raised')
    case 'CANCELLED':
      return ok('cancelled')
    default: {
      const unknownState: '%future added value' = raw
      return err(decodeFailed(`Query.keeperTurns: 알 수 없는 KeeperTurnPreparationState 값: ${String(unknownState)}`, 'invalid_keeper_turns'))
    }
  }
}

function mapRelayWaitingState(
  raw: 'IDLE' | 'BUSY' | 'WAITING' | 'DEFERRED' | '%future added value',
): Result<KeeperWaitingSummary['state'], ApiError> {
  switch (raw) {
    case 'IDLE':
      return ok('idle')
    case 'BUSY':
      return ok('busy')
    case 'WAITING':
      return ok('waiting')
    case 'DEFERRED':
      return ok('deferred')
    default: {
      const unknownState: '%future added value' = raw
      return err(decodeFailed(`Query.keeperTurns: 알 수 없는 KeeperTurnWaitingState 값: ${String(unknownState)}`, 'invalid_keeper_turns'))
    }
  }
}

type RelayTurnWaiting = NonNullable<
  Extract<KeeperTurnsRelayQuery$data['keeperTurns']['keepers'][number], { readonly __typename: 'KeeperTurnReady' }>['waiting']
>

function mapRelayTurnWaiting(raw: RelayTurnWaiting | null | undefined): Result<KeeperWaitingSummary | null, ApiError> {
  if (!raw) return ok(null)
  const stateRes = mapRelayWaitingState(raw.state)
  if (!stateRes.ok) return stateRes
  const sources: Record<string, number> = {}
  for (const entry of raw.sources) {
    sources[entry.source] = entry.count
  }
  return ok(decodeWaitingSummary({
    state: stateRes.value,
    waiting_count: raw.waitingCount,
    state_holding_count: raw.stateHoldingCount,
    sources,
    due_at: raw.dueAt,
    waiting_heads: raw.waitingHeads.map((head) => ({
      source: head.source,
      what: head.what,
      next_action: head.nextAction,
      due_at: head.dueAt,
    })),
  }))
}

type RelayTurnPreview = NonNullable<
  NonNullable<
    Extract<KeeperTurnsRelayQuery$data['keeperTurns']['keepers'][number], { readonly __typename: 'KeeperTurnReady' }>['turn']
  >['preview']
>

function mapRelayTurnPreview(raw: RelayTurnPreview | null | undefined): Result<KeeperActiveTurnPreview | null, ApiError> {
  if (!raw) return ok(null)
  const activityRes = mapRelayTurnActivity(raw.activity)
  if (!activityRes.ok) return activityRes
  const updatedAt = asFiniteNumber(raw.updatedAtUnix)
  if (typeof raw.statusText !== 'string' || updatedAt === null) return ok(null)

  const openWire: Record<string, unknown>[] = []
  for (const entry of raw.openActivities) {
    switch (entry.__typename) {
      case 'KeeperTurnOpenResponse': {
        let channel: 'none' | 'thinking' | 'text'
        let prefill: { readonly processed_tokens: number; readonly total_tokens: number } | undefined
        switch (entry.channel) {
          case 'NO_CONTENT':
            channel = 'none'
            break
          case 'PREFILL':
            channel = 'none'
            prefill = entry.prefill
              ? {
                  processed_tokens: entry.prefill.processedTokens,
                  total_tokens: entry.prefill.totalTokens,
                }
              : undefined
            break
          case 'THINKING':
            channel = 'thinking'
            break
          case 'TEXT':
            channel = 'text'
            break
          default: {
            const unknownChannel: '%future added value' = entry.channel
            return err(decodeFailed(`Query.keeperTurns: 알 수 없는 KeeperTurnResponseChannel 값: ${String(unknownChannel)}`, 'invalid_keeper_turns'))
          }
        }
        openWire.push({
          kind: 'response',
          channel,
          ...(prefill !== undefined ? { prefill } : {}),
          started_at_unix: entry.startedAtUnix,
          since_unix: entry.sinceUnix,
        })
        break
      }
      case 'KeeperTurnOpenTool': {
        let stage: 'requested' | 'executing'
        switch (entry.stage) {
          case 'REQUESTED':
            stage = 'requested'
            break
          case 'EXECUTING':
            stage = 'executing'
            break
          default: {
            const unknownStage: '%future added value' = entry.stage
            return err(decodeFailed(`Query.keeperTurns: 알 수 없는 KeeperTurnToolStage 값: ${String(unknownStage)}`, 'invalid_keeper_turns'))
          }
        }
        openWire.push({
          kind: 'tool',
          tool_use_id: entry.toolUseId,
          name: entry.name,
          stage,
          started_at_unix: entry.startedAtUnix,
          since_unix: entry.sinceUnix,
          cohort: entry.cohort
            ? {
                batch_index: entry.cohort.batchIndex,
                batch_size: entry.cohort.batchSize,
                concurrent: entry.cohort.concurrent,
              }
            : null,
          reach: entry.reach,
        })
        break
      }
      default: {
        const unknownOpen: '%other' = entry.__typename
        return err(decodeFailed(`Query.keeperTurns: 알 수 없는 KeeperTurnOpenActivity 분기: ${String(unknownOpen)}`, 'invalid_keeper_turns'))
      }
    }
  }

  let preparation = null
  if (raw.preparation) {
    const phaseRes = mapRelayPreparationPhase(raw.preparation.phase)
    if (!phaseRes.ok) return phaseRes
    const stateRes = mapRelayPreparationState(raw.preparation.state)
    if (!stateRes.ok) return stateRes
    preparation = decodeTurnPreparation({
      phase: phaseRes.value,
      state: stateRes.value,
      started_at_unix: raw.preparation.startedAtUnix,
    })
  }

  const workContext = raw.workContext
    ? decodeTurnWorkContext({
        task_id: raw.workContext.taskId,
        start_reasons: raw.workContext.startReasons,
      })
    : null

  const revision = asFiniteNumber(raw.revision)
  return ok({
    status_text: raw.statusText,
    activity: activityRes.value,
    open_activities: decodeOpenActivities(openWire),
    preparation,
    work_context: workContext,
    text_tail: typeof raw.textTail === 'string' ? raw.textTail : '',
    last_tool: asNonEmptyString(raw.lastTool),
    last_failure: asNonEmptyString(raw.lastFailure),
    runtime_id: asNonEmptyString(raw.runtimeId),
    updated_at_unix: updatedAt,
    revision: revision !== null && Number.isInteger(revision) && revision >= 1 ? revision : null,
  })
}

export function mapRelayKeeperTurnsSnapshot(
  snapshot: KeeperTurnsRelayQuery$data['keeperTurns'] | null | undefined,
  readOrder: number,
): Result<KeeperTurns, ApiError> {
  if (!snapshot || !Array.isArray(snapshot.keepers as unknown) || !Array.isArray(snapshot.waitingErrors as unknown)) {
    return err(decodeFailed('Query.keeperTurns 응답 형식이 잘못되었습니다.', 'invalid_keeper_turns'))
  }
  const waitingUnavailable = decodeWaitingUnavailable(
    snapshot.waitingErrors.map((entry) => ({
      source: entry.source,
      waiting_on: entry.waitingOn,
      what: entry.what,
      wake_producer: entry.wakeProducer,
      next_action: entry.nextAction,
    })),
  )
  const map = new Map<string, TurnListItem>()
  for (const row of snapshot.keepers) {
    if (!isRecord(row)) {
      return err(decodeFailed('Query.keeperTurns: Keeper 턴 행 형식이 잘못되었습니다.', 'invalid_keeper_turns'))
    }
    switch (row.__typename) {
      case 'KeeperTurnReady': {
        const name = asNonEmptyString(row.keeperName)
        if (!name) continue
        let active: KeeperActiveTurn | null = null
        let autonomousInterruptToken: string | null = null
        if (row.turn) {
          const laneRes = mapRelayTurnLane(row.turn.lane)
          if (!laneRes.ok) return laneRes
          const previewRes = mapRelayTurnPreview(row.turn.preview)
          if (!previewRes.ok) return previewRes
          active = {
            lane: laneRes.value,
            turn_ref: asNonEmptyString(row.turn.turnRef),
            owner_key: asNonEmptyString(row.turn.ownerKey),
            preview_observed_through: asFiniteNumber(row.turn.previewObservedThrough),
            started_at_unix: asFiniteNumber(row.turn.startedAtUnix) ?? 0,
            preview: previewRes.value,
          }
          if (laneRes.value === 'autonomous') {
            autonomousInterruptToken = asNonEmptyString(row.turn.interruptToken)
          }
        }
        const waitingRes = waitingUnavailable
          ? ok(waitingUnavailable)
          : mapRelayTurnWaiting(row.waiting)
        if (!waitingRes.ok) return waitingRes
        map.set(name, {
          keeper_name: name,
          status: 'ok',
          chat_control_token: asNonEmptyString(row.chatControlToken),
          active,
          autonomous_interrupt_token: autonomousInterruptToken,
          waiting: waitingRes.value,
        })
        break
      }
      case 'KeeperTurnUnavailable': {
        const name = asNonEmptyString(row.keeperName)
        if (!name) continue
        const waitingRes = waitingUnavailable
          ? ok(waitingUnavailable)
          : mapRelayTurnWaiting(row.waiting)
        if (!waitingRes.ok) return waitingRes
        map.set(name, {
          keeper_name: name,
          status: 'unavailable',
          chat_control_token: null,
          active: null,
          autonomous_interrupt_token: null,
          waiting: waitingRes.value,
        })
        break
      }
      default: {
        const unknownRow: '%other' = row.__typename
        return err(decodeFailed(`Query.keeperTurns: 알 수 없는 KeeperTurnEntry 분기: ${String(unknownRow)}`, 'invalid_keeper_turns'))
      }
    }
  }
  return ok({
    observerInstance: asNonEmptyString(snapshot.observerInstanceId),
    rows: map,
    readOrder,
  })
}

export interface KeeperTurns {
  readonly observerInstance: string | null
  readonly rows: ReadonlyMap<string, TurnListItem>
  readonly readOrder: number
}
