// MASC Dashboard — the errors a Goal read raises when its source cannot answer.

import { goalStoreUnavailableSummary } from '../lib/goal-store-unavailable-labels'
import type { GoalSourceUnavailable } from '../types'
import type {
  GoalStoreMirrorStatus,
  GoalStoreResetStep,
  GoalStoreUnavailable,
  GoalStoreUnavailableReason,
} from '../types/goal-store-unavailable'

/** The envelope named a Goal source failure but its members do not parse. */
export class GoalStoreEnvelopeError extends Error {
  constructor(detail: string) {
    super(`invalid goal_store_unavailable envelope: ${detail}`)
    this.name = 'GoalStoreEnvelopeError'
  }
}

/** A fetch answered with a parsed Goal source failure instead of a snapshot. */
export class GoalSourceUnavailableError extends Error {
  readonly unavailable: GoalSourceUnavailable

  constructor(unavailable: GoalSourceUnavailable) {
    super(goalSourceUnavailableMessage(unavailable))
    this.name = 'GoalSourceUnavailableError'
    this.unavailable = unavailable
  }
}

function goalSourceUnavailableMessage(unavailable: GoalSourceUnavailable): string {
  switch (unavailable.kind) {
    case 'unavailable':
      return goalStoreUnavailableSummary(unavailable)
    case 'links_unavailable':
      return unavailable.detail
    default: {
      const unhandled: never = unavailable
      return unhandled
    }
  }
}

/** `GoalStoreUnavailable` as the queries read it. */
interface RelayUnavailableShape {
  readonly reason: string
  readonly field: string | null | undefined
  readonly file: string
  readonly mirror: {
    readonly status: string
    readonly goalCount: number | null | undefined
  }
  readonly resetStep: string
}

function mapUnavailableReason(raw: string): GoalStoreUnavailableReason {
  switch (raw) {
    case 'MISSING_AFTER_INIT':
      return 'missing_after_init'
    case 'UNREADABLE':
      return 'unreadable'
    case 'NONREGULAR':
      return 'nonregular'
    case 'NOT_JSON':
      return 'not_json'
    case 'SCHEMA_REJECTED':
      return 'schema_rejected'
    default:
      throw new GoalStoreEnvelopeError(`unknown reason: ${raw}`)
  }
}

function mapMirrorStatus(raw: string): GoalStoreMirrorStatus {
  switch (raw) {
    case 'MIRROR_ABSENT':
      return 'mirror_absent'
    case 'MIRROR_UNREADABLE':
      return 'mirror_unreadable'
    case 'MIRROR_NONREGULAR':
      return 'mirror_nonregular'
    case 'MIRROR_DECODES':
      return 'mirror_decodes'
    case 'MIRROR_REJECTED':
      return 'mirror_rejected'
    default:
      throw new GoalStoreEnvelopeError(`unknown mirror status: ${raw}`)
  }
}

function mapResetStep(raw: string): GoalStoreResetStep {
  switch (raw) {
    case 'REPAIR_FIELD':
      return 'repair_field'
    case 'RESET_GOAL_STORE':
      return 'reset_goal_store'
    case 'RESTORE_PERMISSION':
      return 'restore_permission'
    case 'INSPECT_PATH':
      return 'inspect_path'
    default:
      throw new GoalStoreEnvelopeError(`unknown resetStep: ${raw}`)
  }
}

function mapRelayGoalStoreUnavailable(raw: RelayUnavailableShape): GoalStoreUnavailable {
  const reason = mapUnavailableReason(raw.reason)
  const mirrorStatus = mapMirrorStatus(raw.mirror.status)
  const resetStep = mapResetStep(raw.resetStep)
  const file = raw.file.trim()
  if (!file) {
    throw new GoalStoreEnvelopeError('file must be non-empty')
  }
  const field = raw.field ?? null
  if (reason === 'schema_rejected' && field === null) {
    throw new GoalStoreEnvelopeError('schema_rejected requires field')
  }
  if (reason !== 'schema_rejected' && field !== null) {
    throw new GoalStoreEnvelopeError(`${reason} must not carry field`)
  }
  const goalCount = raw.mirror.goalCount ?? null
  if (mirrorStatus === 'mirror_decodes') {
    if (typeof goalCount !== 'number' || !Number.isSafeInteger(goalCount) || goalCount < 0) {
      throw new GoalStoreEnvelopeError('mirror_decodes requires non-negative integer goalCount')
    }
  } else if (goalCount !== null) {
    throw new GoalStoreEnvelopeError(`${mirrorStatus} must not carry goalCount`)
  }
  return {
    kind: 'unavailable',
    reason,
    field,
    file,
    mirror: {
      status: mirrorStatus,
      goalCount,
    },
    resetStep,
  }
}

export function relayGoalStoreUnavailableError(raw: RelayUnavailableShape): GoalSourceUnavailableError {
  return new GoalSourceUnavailableError(mapRelayGoalStoreUnavailable(raw))
}
