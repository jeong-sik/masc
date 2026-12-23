/** What goes with an account when its connection is taken back: the step it was put in by, and any other that only it answers. */

import { disconnect, setOrder, type Change } from '../changes'
import { orderNamed, type ModelOrder, type ModelSettings, type ModelStep } from '../model-types'
import { answersAlone, isSamePlace, namedBy, placesOnlyOf, type Lost } from '../only-steps'
import { everyPlace, type ModelPlace } from '../parts'
import type { ConnectRefusal } from './connect-refusals'
import { FIRST_ORDER, isPut, type Put } from './connect-plan'

interface StepIn {
  readonly order: ModelOrder
  readonly at: number
}

/**
 * The step that was put in with the account, and the order that has it. The accounts that were there before answer it
 * too, and nothing called them until then. One that came later was connected to be called by it, so the step stays.
 */
function putIn(settings: ModelSettings, account: string, put: Put): StepIn | null {
  if (put === null) return null
  const isMine = (step: ModelStep): boolean =>
    isPut(step, put)
    && step.calls.some((call) => call.account === account)
    && step.calls.every((call) => !call.enabled || call.account === account || put.beside.includes(call.account))
  const order = orderNamed(settings, put.kind === 'join' ? put.order : FIRST_ORDER)
  const at = order ? order.steps.map(isMine).lastIndexOf(true) : -1
  return order && at !== -1 ? { order, at } : null
}

const isIt = (mine: StepIn | null, { in: at }: ModelPlace): boolean =>
  mine !== null && at.kind === 'order' && at.name === mine.order.name && at.step === mine.at

/** An order keeps at least one step. */
export function canTakeOut(settings: ModelSettings, account: string, put: Put): boolean {
  const mine = putIn(settings, account, put)
  const isAlone = answersAlone(settings, account)
  return settings.orders.every((order) => !order.steps.every((step, at) => (mine?.order === order && mine.at === at) || isAlone(step)))
}

/** The order that keeps what was put in, as that is its only step and another account answers it too. The account by itself can still be disconnected. */
export function staysBehind(settings: ModelSettings, account: string, put: Put): string | null {
  const isRefused = settings.orders.some(({ steps }) => steps.every(answersAlone(settings, account)))
  return isRefused || canTakeOut(settings, account, put) ? null : putIn(settings, account, put)?.order.name ?? null
}

/** Whether a step goes that was there before the account came. Nothing brings one back, so a person is asked first. */
export function losesMore(settings: ModelSettings, account: string, put: Put): boolean {
  const mine = putIn(settings, account, put)
  return placesOnlyOf(settings, account).some((place) => !isIt(mine, place))
}

/**
 * The step that was put in goes by a change of its own where another account answers it: that account would be called
 * from then on, and was not before. The steps after it move up, and `after` has each of `before` as it stands then.
 */
function withoutPut(settings: ModelSettings, account: string, put: Put) {
  const mine = putIn(settings, account, put)
  const step = mine?.order.steps[mine.at]
  const all = everyPlace(settings)
  if (!mine || !step || answersAlone(settings, account)(step)) return { settings, changes: [], before: all, after: all }
  const order = { ...mine.order, steps: mine.order.steps.filter((_, at) => at !== mine.at) }
  const next = { ...settings, orders: settings.orders.map((one) => (one === mine.order ? order : one)) }
  return { settings: next, changes: [setOrder(order)], before: all.filter((place) => !isIt(mine, place)), after: everyPlace(next) }
}

/** `agreed` is what the person was shown. A step that no longer stands where it did is not among it, and the server says what goes instead. */
export function takingOut(settings: ModelSettings, account: string, put: Put, agreed: readonly ModelPlace[]): readonly Change[] {
  const { changes, before, after } = withoutPut(settings, account, put)
  const isAgreed = (place: ModelPlace | undefined) => place !== undefined && agreed.some((one) => isSamePlace(one, place))
  return [...changes, disconnect(account, after.filter((_, index) => isAgreed(before[index])))]
}

/** What the server says would go instead of what was agreed to, by where it stands in these settings. */
export function namedInstead(settings: ModelSettings, account: string, put: Put, refusals: readonly ConnectRefusal[]): Lost | undefined {
  const { settings: next, before, after } = withoutPut(settings, account, put)
  const named = namedBy(refusals, next)
  if (named === null) return undefined
  return { on: settings.revision, places: before.filter((_, index) => named.some((place) => JSON.stringify(place.in) === JSON.stringify(after[index]?.in))) }
}
