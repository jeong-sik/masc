/** What goes with an account when its connection is taken back: the step it was put in by, and any other that only it answers. */

import type { Change } from '../changes'
import { everyStep, ownSteps, seatName, type ModelSettings, type ModelStep } from '../model-types'
import { FIRST_ORDER, type Callers, type Put } from './connect-plan'

/** Whether nobody would answer the step without this account. The server takes such a step away, or keeps the account. */
const needs = (account: string) => ({ calls }: ModelStep): boolean =>
  calls.some((call) => call.enabled && call.account === account) && calls.every((call) => !call.enabled || call.account === account)

/** An order keeps at least one step. */
export const canTakeOut = (settings: ModelSettings, account: string): boolean =>
  settings.orders.every(({ steps }) => !steps.every(needs(account)))

/** The step that was put in with the account. */
function stepOf({ orders }: ModelSettings, account: string, put: Put): ModelStep | undefined {
  if (put === null) return undefined
  const { model, effort } = put.first
  return orders
    .find(({ name }) => name === (put.kind === 'join' ? put.order : FIRST_ORDER))?.steps
    .filter((step) => needs(account)(step) && step.model === model && (step.effort ?? null) === effort)
    .at(-1)
}

/** The places that would lose a step they had before the account came. Nothing brings one back, so a person is asked first. */
export function losesWith(settings: ModelSettings, account: string, put: Put): Callers {
  const mine = stepOf(settings, account, put)
  const isLost = (step: ModelStep): boolean => step !== mine && needs(account)(step)
  return {
    orders: settings.orders.filter(({ steps }) => steps.some(isLost)).map(({ name }) => name),
    jobs: settings.jobs.filter((job) => ownSteps(job).some(isLost)).map(({ name }) => name),
    seats: settings.media.flatMap(({ seat, step }) => (step && isLost(step) ? seatName(seat) ?? [] : [])),
  }
}

const isWithin = <T>(part: readonly T[], all: readonly T[]): boolean => part.every((one) => all.includes(one))

/**
 * `agreed` is what the person was told of. If another place would lose a step by now, the steps are left out of the
 * request, and the server turns it down for the places it names.
 */
export function takingOut(settings: ModelSettings, account: string, put: Put, agreed: Callers): Change {
  const { orders, jobs, seats } = losesWith(settings, account, put)
  const isTold = isWithin(orders, agreed.orders) && isWithin(jobs, agreed.jobs) && isWithin(seats, agreed.seats)
  return { change: 'disconnect_account', account, with_steps: isTold && everyStep(settings).some(needs(account)) }
}
