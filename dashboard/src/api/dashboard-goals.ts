// MASC Dashboard — the errors a Goal read raises when its source cannot answer.

import { goalStoreUnavailableSummary } from '../lib/goal-store-unavailable-labels'
import type { GoalSourceUnavailable } from '../types'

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
