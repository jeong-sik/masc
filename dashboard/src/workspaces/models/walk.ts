/** The steps a turn of a Keeper goes through until one answers: those of its order, then those of the spare one. */

import { callAt, orderNamed, type ModelCall, type ModelKeeper, type ModelSettings, type ModelStep } from './model-types'
import { isRetry, toneOf } from './standing-words'

export interface WalkedStep {
  readonly order: string
  readonly index: number
  readonly step: ModelStep
  /** It takes less context than the order of the Keeper, so a turn does not go on to it. */
  readonly isNarrow: boolean
  /** The calls that are sure to be made when the turn comes here. */
  readonly calls: readonly ModelCall[]
}

export function walkOf(settings: ModelSettings, keeper: ModelKeeper): readonly WalkedStep[] {
  const own = typeof keeper.order === 'string' ? orderNamed(settings, keeper.order) : undefined
  if (!own) return []
  const first = own.steps.map((step, index) => ({ order: own.name, index, step, isNarrow: false, calls: step.calls }))
  const spare = settings.orders.find((order) => order.name === settings.spareOrder && order !== own)
  if (!spare) return first
  // Nobody is called twice for the same thing. Only the server can tell whether an account that was
  // called for this model is called again, so the calls of the spare order leave it out.
  const called = new Set(own.steps.flatMap((step) => step.calls.map((call) => `${call.account} ${step.model}`)))
  return [...first, ...spare.steps.map((step, index) => {
    const isNarrow = own.spareUnreached.includes(index)
    const calls = isNarrow ? [] : step.calls.filter((call) => !called.has(`${call.account} ${step.model}`))
    return { order: spare.name, index, step, isNarrow, calls }
  })]
}

const isReady = (call: ModelCall): boolean => toneOf(call.enabled, call.standing) === 'ok'

/** The first step with an account that is ready. */
export function firstReady(walk: readonly WalkedStep[]): WalkedStep | undefined {
  return walk.find(({ calls }) => calls.some(isReady))
}

/** Whether another account of the step is ready to be called for the same model. */
export function hasOtherReady({ calls }: WalkedStep, account: string): boolean {
  return calls.some((call) => call.account !== account && isReady(call))
}

/** The next turn of a Keeper has nobody left but accounts that did not answer last time. */
export function mayNotAnswer(settings: ModelSettings, keeper: ModelKeeper): boolean {
  const { next } = keeper
  return next !== null && next !== undefined
    && isRetry(callAt(orderNamed(settings, next.order)?.steps ?? [], next))
    && firstReady(walkOf(settings, keeper)) === undefined
}
