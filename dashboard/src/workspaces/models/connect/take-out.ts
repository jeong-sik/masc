/** What goes with an account when its connection is taken back: the step it was put in by, and any other that only it answers. */

import { setOrder, type Change } from '../changes'
import { everyStep, orderNamed, ownSteps, seatName, type ModelOrder, type ModelSettings, type ModelStep } from '../model-types'
import { FIRST_ORDER, isPut, type Callers, type Put } from './connect-plan'

/** Whether nobody would answer the step without this account. The server takes such a step away, or keeps the account. */
const needs = (account: string) => ({ calls }: ModelStep): boolean =>
  calls.some((call) => call.enabled && call.account === account) && calls.every((call) => !call.enabled || call.account === account)

interface StepIn {
  readonly order: ModelOrder
  readonly step: ModelStep
}

/**
 * The step that was put in with the account, and the order that has it. The accounts that were there before answer it
 * too, and nothing called them until then. One that came later was connected to be called by it, so the step stays.
 */
function putIn(settings: ModelSettings, account: string, put: Put): StepIn | null {
  if (put === null) return null
  const isMine = ({ calls }: ModelStep): boolean =>
    calls.some((call) => call.account === account)
    && calls.every((call) => !call.enabled || call.account === account || put.beside.includes(call.account))
  const order = orderNamed(settings, put.kind === 'join' ? put.order : FIRST_ORDER)
  const step = order?.steps.filter((one) => isMine(one) && isPut(one, put)).at(-1)
  return order && step ? { order, step } : null
}

/** An order keeps at least one step. */
export function canTakeOut(settings: ModelSettings, account: string, put: Put): boolean {
  const mine = putIn(settings, account, put)?.step
  return settings.orders.every(({ steps }) => !steps.every((step) => step === mine || needs(account)(step)))
}

/** The order that keeps what was put in, as that is its only step and another account answers it too. The account by itself can still be disconnected. */
export function staysBehind(settings: ModelSettings, account: string, put: Put): string | null {
  const isRefused = settings.orders.some(({ steps }) => steps.every(needs(account)))
  return isRefused || canTakeOut(settings, account, put) ? null : putIn(settings, account, put)?.order.name ?? null
}

/** The places that would lose a step they had before the account came. Nothing brings one back, so a person is asked first. */
export function losesWith(settings: ModelSettings, account: string, put: Put): Callers {
  const mine = putIn(settings, account, put)?.step
  const isLost = (step: ModelStep): boolean => step !== mine && needs(account)(step)
  return {
    orders: settings.orders.filter(({ steps }) => steps.some(isLost)).map(({ name }) => name),
    jobs: settings.jobs.filter((job) => ownSteps(job).some(isLost)).map(({ name }) => name),
    seats: settings.media.flatMap(({ seat, step }) => (step && isLost(step) ? seatName(seat) ?? [] : [])),
  }
}

const isWithin = <T>(part: readonly T[], all: readonly T[]): boolean => part.every((one) => all.includes(one))

/**
 * The server takes away the steps that nobody would answer. The one that was put in goes by a change of its own where
 * another account answers it: that account would be called from then on, and was not before.
 *
 * `agreed` is what the person was told of. If another place would lose a step by now, the steps are left out of the
 * request, and the server turns it down for the places it names.
 */
export function takingOut(settings: ModelSettings, account: string, put: Put, agreed: Callers): readonly Change[] {
  const { orders, jobs, seats } = losesWith(settings, account, put)
  const isTold = isWithin(orders, agreed.orders) && isWithin(jobs, agreed.jobs) && isWithin(seats, agreed.seats)
  const mine = putIn(settings, account, put)
  return [
    ...(mine && !needs(account)(mine.step) ? [setOrder({ ...mine.order, steps: mine.order.steps.filter((step) => step !== mine.step) })] : []),
    { change: 'disconnect_account', account, with_steps: isTold && everyStep(settings).some(needs(account)) },
  ]
}
