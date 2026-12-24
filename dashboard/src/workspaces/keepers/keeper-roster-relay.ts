/** One page of the Keeper roster, read through Relay. */

import { graphql } from 'relay-runtime'
import type { KeeperRosterRelayQuery$data } from '../../__generated__/KeeperRosterRelayQuery.graphql'
import { keeperGroupName } from '../../lib/keeper-group'
import type { KeeperRosterPageSlice } from './keeper-roster-pages'
import {
  decodeKeeperAttention,
  decodeKeeperLaneFailures,
  decodeKeeperPathRest,
  decodeKeeperTerminalFailure,
  type KeeperPathRestStatus,
} from '../../api/keeper-diagnostics'
import { err, ok, type Result } from '../../lib/result'
import { type ApiError, decodeFailed } from '../../core/transport'
import { readCandleAccountRevision } from '../../lib/candle-observation'
import { isKeeperEquipment, type KeeperEquipment } from '../../lib/keeper-portrait'
import { decodeValidatedTurnSlots, sumTurnSlots } from './turn-context'
import type { KeeperOwnership, KeeperPreparationRequirement, KeeperRosterItem } from './types'
import { isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString, asSafeInt, parseJsonOrNull } from '../../lib/json-coerce'
import type { KeeperListing } from './keeper-roster-read'
import { mapRelayPreparationRequirement } from './keeper-turns-relay'

export const keeperRosterRelayQuery = graphql`
  query KeeperRosterRelayQuery($fresh: Boolean, $name: String, $offset: Int) {
    keepers(fresh: $fresh, name: $name, offset: $offset) {
      observerInstanceId
      total
      limit
      truncated
      offset
      nextOffset
      rosterRevision
      candle {
        __typename
        ... on KeeperCandleReady {
          status
        }
        ... on KeeperCandleOff {
          status
        }
        ... on KeeperCandleDisabled {
          status
        }
      }
      members {
        name
        observation {
          __typename
          ... on KeeperRosterReady {
            group
            ownership {
              kind
              ownerAccountId
            }
            meta {
              sandboxProfile
            }
            status
            phase
            health
            paused
            keepaliveRunning
            activationMode
            runtimeId
            context {
              contextRatio
              contextTokens
              contextMax
              provenance
              estimatedContextRatio
              metricsUnavailableReason
            }
            attention {
              state
              summary
            }
            runtimeBlockerSummary
            runtimeBlockerSignature
            bootRefusal
            runtimePathRest {
              status
              runtimeId
              releaseAt
              releaseBasis
            }
            operatorDisposition
            operatorDispositionReason
            receiptDisposition {
              kind
              reason
            }
            failingSince
            nextAction
            runtimeLaneObservationJson
            lastFailure {
              cause
              atUnix
            }
            recentTurns {
              knownSince
              slots {
                startsAt
                ok
                rested
                failed
                scheduled
                reacted
                chat
                own
                unknown
              }
            }
            portrait {
              __typename
              ... on KeeperPortraitReady {
                equipment {
                  face
                  neck
                  head
                  hand
                  base
                  back
                }
              }
              ... on KeeperPortraitUnavailable {
                reason
              }
            }
            candleBalanceMilli
            candleAccountRevision
          }
          ... on KeeperRosterDeclared {
            group
            ownership {
              kind
              ownerAccountId
            }
            status
            phase
            keepaliveRunning
            attention {
              state
              summary
            }
            preparationRequirements
            bootRefusal
            portrait {
              __typename
              ... on KeeperPortraitReady {
                equipment {
                  face
                  neck
                  head
                  hand
                  base
                  back
                }
              }
              ... on KeeperPortraitUnavailable {
                reason
              }
            }
            candleBalanceMilli
            candleAccountRevision
          }
          ... on KeeperRosterUnreadable {
            group
            ownership {
              kind
              ownerAccountId
            }
            keepaliveRunning
            effectiveMetaError {
              message
            }
            persistedMeta {
              sandboxProfile
            }
            persistedActivationMode
            portrait {
              __typename
              ... on KeeperPortraitReady {
                equipment {
                  face
                  neck
                  head
                  hand
                  base
                  back
                }
              }
              ... on KeeperPortraitUnavailable {
                reason
              }
            }
            candleBalanceMilli
            candleAccountRevision
          }
        }
      }
    }
  }
`

function mapRelayOwnership(
  raw: { readonly kind: 'OPERATOR' | 'PERSON' | 'UNKNOWN' | '%future added value'; readonly ownerAccountId: string | null | undefined },
): Result<KeeperOwnership, ApiError> {
  switch (raw.kind) {
    case 'OPERATOR':
      return ok(OPERATOR_OWNERSHIP)
    case 'PERSON': {
      const ownerAccountId = asNonEmptyString(raw.ownerAccountId)
      return ok(ownerAccountId ? { kind: 'person', ownerAccountId } : UNKNOWN_OWNERSHIP)
    }
    case 'UNKNOWN':
      return ok(UNKNOWN_OWNERSHIP)
    default: {
      const unknownKind: '%future added value' = raw.kind
      return err(decodeFailed(`Query.keepers: 알 수 없는 KeeperOwnershipKind 값: ${String(unknownKind)}`, 'invalid_keeper_roster'))
    }
  }
}

function mapRelayAttention(
  raw: { readonly state: 'CLEAR' | 'RETRYING' | 'BLOCKED' | '%future added value'; readonly summary: string | null | undefined },
): Result<KeeperRosterItem['attention'], ApiError> {
  switch (raw.state) {
    case 'CLEAR':
      return ok(decodeKeeperAttention({ state: 'clear', summary: raw.summary }))
    case 'RETRYING':
      return ok(decodeKeeperAttention({ state: 'retrying', summary: raw.summary }))
    case 'BLOCKED':
      return ok(decodeKeeperAttention({ state: 'blocked', summary: raw.summary }))
    default: {
      const unknownState: '%future added value' = raw.state
      return err(decodeFailed(`Query.keepers: 알 수 없는 KeeperAttentionState 값: ${String(unknownState)}`, 'invalid_keeper_roster'))
    }
  }
}

function mapRelayContextProvenance(
  raw: 'MEASURED' | 'ESTIMATED' | 'UNAVAILABLE' | '%future added value',
): Result<'measured' | 'estimated' | 'unavailable', ApiError> {
  switch (raw) {
    case 'MEASURED':
      return ok('measured')
    case 'ESTIMATED':
      return ok('estimated')
    case 'UNAVAILABLE':
      return ok('unavailable')
    default: {
      const unknownProv: '%future added value' = raw
      return err(decodeFailed(`Query.keepers: 알 수 없는 KeeperContextProvenance 값: ${String(unknownProv)}`, 'invalid_keeper_roster'))
    }
  }
}

function mapRelayPathRestStatus(
  raw: 'SERVING' | 'RESTING' | 'UNASSIGNED' | 'NOT_LOADED' | '%future added value',
): Result<KeeperPathRestStatus, ApiError> {
  switch (raw) {
    case 'SERVING':
      return ok('serving')
    case 'RESTING':
      return ok('resting')
    case 'UNASSIGNED':
      return ok('unassigned')
    case 'NOT_LOADED':
      return ok('not_loaded')
    default: {
      const unknownStatus: '%future added value' = raw
      return err(decodeFailed(`Query.keepers: 알 수 없는 KeeperPathRestStatus 값: ${String(unknownStatus)}`, 'invalid_keeper_roster'))
    }
  }
}

function mapRelayPortrait(
  portrait:
    | { readonly __typename: 'KeeperPortraitReady'; readonly equipment: { readonly face: string; readonly neck: string; readonly head: string; readonly hand: string; readonly base: string; readonly back: string } }
    | { readonly __typename: 'KeeperPortraitUnavailable'; readonly reason: string }
    | { readonly __typename: '%other' },
): Result<KeeperEquipment | null, ApiError> {
  switch (portrait.__typename) {
    case 'KeeperPortraitReady':
      return ok(isKeeperEquipment(portrait.equipment) ? portrait.equipment : null)
    case 'KeeperPortraitUnavailable':
      return ok(null)
    default: {
      const unknownPortrait: '%other' = portrait.__typename
      return err(decodeFailed(`Query.keepers: 알 수 없는 KeeperPortraitReading 분기: ${String(unknownPortrait)}`, 'invalid_keeper_roster'))
    }
  }
}

export function mapRelayKeeperRosterPage(
  page: KeeperRosterRelayQuery$data['keepers'] | null | undefined,
  readOrder: number,
): Result<KeeperRosterPageSlice, ApiError> {
  if (!page || !Array.isArray(page.members as unknown)) {
    return err(decodeFailed('Query.keepers 응답 형식이 잘못되었습니다.', 'invalid_keeper_roster'))
  }
  let hasCandleProjection = false
  if (page.candle !== null && page.candle !== undefined) {
    switch (page.candle.__typename) {
      case 'KeeperCandleReady':
      case 'KeeperCandleOff':
      case 'KeeperCandleDisabled':
        hasCandleProjection = true
        break
      default: {
        const unknownCandle: '%other' = page.candle.__typename
        return err(decodeFailed(`Query.keepers: 알 수 없는 KeeperCandleObservation 분기: ${String(unknownCandle)}`, 'invalid_keeper_roster'))
      }
    }
  }

  const rows: KeeperRosterItem[] = []
  for (const keeper of page.members) {
    if (!isRecord(keeper) || !isRecord(keeper.observation)) {
      return err(decodeFailed('Query.keepers: Keeper 행 형식이 잘못되었습니다.', 'invalid_keeper_roster'))
    }
    const { name, observation: row } = keeper
    switch (row.__typename) {
      case 'KeeperRosterReady': {
        const ownershipRes = mapRelayOwnership(row.ownership)
        if (!ownershipRes.ok) return ownershipRes
        const provRes = mapRelayContextProvenance(row.context.provenance)
        if (!provRes.ok) return provRes
        const attRes = mapRelayAttention(row.attention)
        if (!attRes.ok) return attRes
        const restStatusRes = mapRelayPathRestStatus(row.runtimePathRest.status)
        if (!restStatusRes.ok) return restStatusRes
        const portraitRes = mapRelayPortrait(row.portrait)
        if (!portraitRes.ok) return portraitRes
        const lf = row.lastFailure && asNonEmptyString(row.lastFailure.cause)
          ? { cause: asNonEmptyString(row.lastFailure.cause)!, at_unix: asFiniteNumber(row.lastFailure.atUnix) }
          : null
        const recentTurns = row.recentTurns
          ? decodeValidatedTurnSlots({
              known_since: row.recentTurns.knownSince,
              slots: row.recentTurns.slots.map((slot) => ({
                starts_at: slot.startsAt,
                ok: slot.ok,
                rested: slot.rested,
                failed: slot.failed,
                scheduled: slot.scheduled,
                reacted: slot.reacted,
                chat: slot.chat,
                own: slot.own,
                unknown: slot.unknown,
              })),
            })
          : null
        const turnsBreakdown = recentTurns === null ? null : sumTurnSlots(recentTurns.slots)
        const turns24h = turnsBreakdown === null
          ? null
          : turnsBreakdown.ok + turnsBreakdown.rested + turnsBreakdown.failed
        const laneObs = parseJsonOrNull(row.runtimeLaneObservationJson)
        rows.push({
          name,
          declaration: null,
          ownership: ownershipRes.value,
          status: asNonEmptyString(row.status) ?? 'unknown',
          phase: asNonEmptyString(row.phase) ?? 'idle',
          health: asNonEmptyString(row.health) ?? 'unknown',
          paused: row.paused === true,
          keepalive_running: row.keepaliveRunning === true,
          activation_mode: asNonEmptyString(row.activationMode),
          runtime_id: asNonEmptyString(row.runtimeId),
          sandbox_profile: asNonEmptyString(row.meta.sandboxProfile),
          group: keeperGroupName(row.group),
          context_ratio: asFiniteNumber(row.context.contextRatio),
          context_tokens: asFiniteNumber(row.context.contextTokens),
          context_max: asFiniteNumber(row.context.contextMax),
          context_provenance: provRes.value,
          estimated_context_ratio: asFiniteNumber(row.context.estimatedContextRatio),
          context_unavailable_reason: asNonEmptyString(row.context.metricsUnavailableReason),
          attention: attRes.value,
          runtime_blocker_summary: asNonEmptyString(row.runtimeBlockerSummary),
          runtime_blocker_signature: asNonEmptyString(row.runtimeBlockerSignature),
          boot_refusal: asNonEmptyString(row.bootRefusal),
          runtime_path_rest: decodeKeeperPathRest({
            status: restStatusRes.value,
            runtime_id: row.runtimePathRest.runtimeId,
            release_at: row.runtimePathRest.releaseAt,
            release_basis: row.runtimePathRest.releaseBasis,
          }),
          operator_disposition: asNonEmptyString(row.operatorDisposition),
          operator_disposition_reason: asNonEmptyString(row.operatorDispositionReason),
          receipt_disposition: row.receiptDisposition == null ? null : {
            kind: row.receiptDisposition.kind.toLowerCase(),
            reason: row.receiptDisposition.reason.toLowerCase(),
          },
          failing_since: asFiniteNumber(row.failingSince),
          next_action: asNonEmptyString(row.nextAction),
          runtime_lane_failures: decodeKeeperLaneFailures(laneObs),
          last_terminal_failure: decodeKeeperTerminalFailure(laneObs),
          last_failure: lf,
          directory_issue: null,
          turns_24h: turns24h,
          turns_24h_breakdown: turnsBreakdown,
          recent_turns: recentTurns,
          candle_balance_milli: row.candleBalanceMilli ?? null,
          candle_account_revision: readCandleAccountRevision(row.candleAccountRevision),
          portrait_equipment: portraitRes.value,
          chat_control_token: null,
          waiting_summary: null,
          active_turn: null,
        })
        break
      }
      case 'KeeperRosterDeclared': {
        const ownershipRes = mapRelayOwnership(row.ownership)
        if (!ownershipRes.ok) return ownershipRes
        const attRes = mapRelayAttention(row.attention)
        if (!attRes.ok) return attRes
        const portraitRes = mapRelayPortrait(row.portrait)
        if (!portraitRes.ok) return portraitRes
        const requirements: KeeperPreparationRequirement[] = []
        for (const req of row.preparationRequirements) {
          const reqRes = mapRelayPreparationRequirement(req)
          if (!reqRes.ok) return reqRes
          requirements.push(reqRes.value)
        }
        rows.push({
          name,
          declaration: { requirements },
          ownership: ownershipRes.value,
          status: asNonEmptyString(row.status) ?? 'unknown',
          phase: asNonEmptyString(row.phase) ?? 'idle',
          health: 'unknown',
          paused: false,
          keepalive_running: row.keepaliveRunning === true,
          activation_mode: null,
          runtime_id: null,
          sandbox_profile: null,
          group: keeperGroupName(row.group),
          context_ratio: null,
          context_tokens: null,
          context_max: null,
          context_provenance: null,
          estimated_context_ratio: null,
          context_unavailable_reason: null,
          attention: attRes.value,
          runtime_blocker_summary: null,
          runtime_blocker_signature: null,
          boot_refusal: asNonEmptyString(row.bootRefusal),
          runtime_path_rest: null,
          operator_disposition: null,
          operator_disposition_reason: null,
          failing_since: null,
          next_action: null,
          runtime_lane_failures: [],
          last_terminal_failure: null,
          last_failure: null,
          directory_issue: null,
          turns_24h: null,
          turns_24h_breakdown: null,
          candle_balance_milli: row.candleBalanceMilli ?? null,
          candle_account_revision: readCandleAccountRevision(row.candleAccountRevision),
          portrait_equipment: portraitRes.value,
          chat_control_token: null,
          waiting_summary: null,
          active_turn: null,
        })
        break
      }
      case 'KeeperRosterUnreadable': {
        const ownershipRes = mapRelayOwnership(row.ownership)
        if (!ownershipRes.ok) return ownershipRes
        const portraitRes = mapRelayPortrait(row.portrait)
        if (!portraitRes.ok) return portraitRes
        const issue = asNonEmptyString(row.effectiveMetaError.message)
        rows.push({
          name,
          declaration: null,
          ownership: ownershipRes.value,
          status: 'unknown',
          phase: issue ? 'error' : 'idle',
          health: issue ? 'failing' : 'unknown',
          paused: false,
          keepalive_running: row.keepaliveRunning === true,
          activation_mode: asNonEmptyString(row.persistedActivationMode),
          runtime_id: null,
          sandbox_profile: row.persistedMeta ? asNonEmptyString(row.persistedMeta.sandboxProfile) : null,
          group: keeperGroupName(row.group),
          context_ratio: null,
          context_tokens: null,
          context_max: null,
          context_provenance: null,
          estimated_context_ratio: null,
          context_unavailable_reason: null,
          attention: issue !== null ? { state: 'blocked', summary: issue } : { state: 'clear' },
          runtime_blocker_summary: null,
          runtime_blocker_signature: null,
          runtime_path_rest: null,
          operator_disposition: null,
          operator_disposition_reason: null,
          failing_since: null,
          next_action: null,
          runtime_lane_failures: [],
          last_terminal_failure: null,
          last_failure: null,
          directory_issue: issue,
          turns_24h: null,
          turns_24h_breakdown: null,
          candle_balance_milli: row.candleBalanceMilli ?? null,
          candle_account_revision: readCandleAccountRevision(row.candleAccountRevision),
          portrait_equipment: portraitRes.value,
          chat_control_token: null,
          waiting_summary: null,
          active_turn: null,
        })
        break
      }
      default: {
        const unknownRow: '%other' = row.__typename
        return err(decodeFailed(`Query.keepers: 알 수 없는 KeeperRosterRow 분기: ${String(unknownRow)}`, 'invalid_keeper_roster'))
      }
    }
  }

  const total = asSafeInt(page.total)
  const listing: KeeperListing = {
    rows,
    total: total !== null && total >= 0 ? total : undefined,
    truncated: typeof page.truncated === 'boolean' ? page.truncated : undefined,
    observerInstance: asNonEmptyString(page.observerInstanceId),
    hasCandleProjection,
    readOrder,
  }
  return ok({
    listing,
    revision: page.rosterRevision ?? undefined,
    offset: page.offset ?? undefined,
    limit: page.limit,
    next: page.nextOffset ?? undefined,
  })
}

const OPERATOR_OWNERSHIP: KeeperOwnership = Object.freeze({ kind: 'operator' })

const UNKNOWN_OWNERSHIP: KeeperOwnership = Object.freeze({ kind: 'unknown' })
