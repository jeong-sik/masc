/**
 * Where a new account is called from. The orders that call its service call it too, so only the first account of a
 * service is put somewhere: at the end of an order, or in the first order there is.
 */

import type { BilingualCopy } from '../../../lib/copy'
import { addSteps } from '../chain-edits'
import type { Change } from '../changes'
import type { Edit } from '../edit'
import { accountsInOrder, ownSteps, seatName, serviceNamed, type ModelOffer, type ModelSettings, type ModelStep, type SeatName } from '../model-types'
import { newOrder } from '../order-edits'
import { keepsOldWays } from '../who-uses-edits'
import { modelWords } from '../words'
import type { Connecting } from './connect-account'
import type { FirstModel } from './connections-read'

export type CallPlan =
  /** `orders` call the service with all of its accounts. A step that names its accounts does not call a new one. */
  | { readonly kind: 'called'; readonly orders: readonly string[] }
  | { readonly kind: 'join'; readonly order: string; readonly first: FirstModel }
  /** No Keeper has a model yet: the first order is made with it, and every Keeper goes by that. */
  | { readonly kind: 'begin'; readonly first: FirstModel }
  /** There is no order, and a Keeper has a model that was set the old way. It goes on with that. */
  | { readonly kind: 'untouched' }
  /** Nothing will call it. A person chose that, or there is no model to suggest. */
  | { readonly kind: 'left_out' }

/** The plans that put a model somewhere. */
export type PlacePlan = Extract<CallPlan, { readonly first: FirstModel }>
/** How a model of an account was put into an order here. `null` when it was not. */
export type Put = (PlacePlan & {
  /** The other accounts its service had then. No order called them, and the step that was put in does. */
  readonly beside: readonly string[]
}) | null
/** `account` is the one it is put in for, where the settings have that already. */
export const putFor = (settings: ModelSettings, service: string, plan: PlacePlan, account: string | null = null): NonNullable<Put> =>
  ({ ...plan, beside: (serviceNamed(settings, service)?.accounts ?? []).flatMap(({ name }) => (name === account ? [] : name)) })
/** Whether a step has the model that was put in. */
export const isPut = (step: ModelStep, { first }: PlacePlan): boolean => step.model === first.model && (step.effort ?? null) === first.effort

/** What a person picked for a new account. Where that leads is read off the settings each time, as those move on. */
export interface Picked {
  readonly first: FirstModel
  /** `null` puts it nowhere yet. */
  readonly order: string | null
}

/** A service, and the models there are to put into an order. */
export interface Placeable {
  readonly service: string
  /** What goes into an order unless a person says otherwise. `null` where only the server knows which models it has. */
  readonly suggested: FirstModel | null
  readonly offers: readonly ModelOffer[]
}

/** The order that is made with the first account. The settings that come with MASC call theirs the same. */
export const FIRST_ORDER = 'main'

const callersOf = ({ orders }: ModelSettings, service: string) => orders.filter(({ steps }) => steps.some((step) => step.service === service))

export function planFor(settings: ModelSettings, { service, suggested }: Placeable, picked: Picked | null = null): CallPlan {
  const callers = callersOf(settings, service)
  if (callers.length > 0) {
    return { kind: 'called', orders: callers.filter(({ steps }) => steps.some((step) => step.service === service && !step.ownAccounts)).map(({ name }) => name) }
  }
  if (keepsOldWays(settings)) return { kind: 'untouched' }
  const first = picked?.first ?? suggested
  if (first === null || picked?.order === null) return { kind: 'left_out' }
  const order = settings.orders.find(({ name }) => name === picked?.order)?.name ?? settings.defaultOrder ?? settings.orders[0]?.name
  return order === undefined ? { kind: 'begin', first } : { kind: 'join', order, first }
}

/** The change that puts a model of the service into an order, or makes the first order with it. */
export function placing(settings: ModelSettings, service: string, plan: PlacePlan): Edit {
  const drafts = [{ service, ...plan.first, thinking: null, accounts: null, request: [], described: null }]
  return plan.kind === 'join'
    ? addSteps({ kind: 'order', name: plan.order }, drafts)
    : newOrder(settings, { name: FIRST_ORDER, drafts, window: null, everybody: true })
}

export interface ToSend {
  readonly connecting: Connecting
  /** Saved together with the connection. */
  readonly changes: readonly Change[]
  readonly put: Put
}

/** What goes out to connect an account. The settings can have moved on since the plan was shown, so it is held to what they say now. */
export function toSend(settings: ModelSettings, connecting: Connecting, plan: CallPlan): ToSend {
  const alone = { connecting, changes: [], put: null }
  if (!('service' in connecting)) return alone
  const { service } = connecting
  switch (plan.kind) {
    case 'join': {
      if (callersOf(settings, service).length > 0) return alone
      const { model, effort } = plan.first
      return { connecting: { ...connecting, call: { order: plan.order, model, ...(effort !== null && { effort }) } }, changes: [], put: putFor(settings, service, plan) }
    }
    case 'begin': {
      if (settings.orders.length > 0 || keepsOldWays(settings)) return alone
      const edit = placing(settings, service, plan)
      const drawn = edit.draw(settings)
      return drawn ? { connecting, changes: edit.changes(drawn, settings), put: putFor(settings, service, plan) } : alone
    }
    case 'called':
    case 'untouched':
    case 'left_out':
      return alone
  }
}

/** What calls an account. A job that goes by the default order does so through that. */
export interface Callers {
  readonly orders: readonly string[]
  readonly jobs: readonly string[]
  readonly seats: readonly SeatName[]
}

export function callersIn({ orders, jobs, media }: ModelSettings, account: string): Callers {
  const calls = (step: ModelStep): boolean => step.calls.some((call) => call.account === account)
  return {
    orders: orders.filter(({ steps }) => steps.some(calls)).map(({ name }) => name),
    jobs: jobs.filter((job) => ownSteps(job).some(calls)).map(({ name }) => name),
    seats: media.flatMap(({ seat, step }) => (step && calls(step) ? seatName(seat) ?? [] : [])),
  }
}

const AFTER_OTHERS: BilingualCopy = { ko: '이 계정은 먼저 있던 계정 다음에 부릅니다.', en: 'This account is called after the ones already there.' }
/** Which one a Keeper starts with goes by its name, so two of them can start with the same. */
export const SPREAD: BilingualCopy = { ko: 'Keeper를 이 계정들에 나눠 둡니다.', en: 'Keepers are spread over these accounts.' }

/**
 * The number an account has among those its service is called through, `null` when none is called before it, and `spread`
 * where the Keepers are spread over them. `account` is `null` for a new one, which always comes last.
 */
export function turnOf(settings: ModelSettings, service: string, account: string | null): number | 'spread' | null {
  const found = serviceNamed(settings, service)
  if (!found) return null
  // The server puts those of an undecided service in order with the first account that joins them.
  const inOrder = found.undecided ? found.accounts : accountsInOrder(found)
  const at = account === null ? inOrder.length : inOrder.findIndex(({ name }) => name === account)
  if (at < 0) return null
  const isSpread = found.start === 'BY_KEEPER'
  const others = isSpread ? inOrder.filter(({ name }) => name !== account) : inOrder.slice(0, at)
  if (!others.some(({ enabled }) => enabled)) return null
  return isSpread ? 'spread' : at + 1
}

const NAMES_SHOWN = 3

/** Names in quotes, the first few of them unless more are asked for. */
export function quotedNames(names: readonly BilingualCopy[], most = NAMES_SHOWN): BilingualCopy {
  const shown = names.slice(0, most)
  const rest = names.length - shown.length
  const ko = shown.map((name) => `「${name.ko}」`).join(' ')
  const en = shown.map((name) => `“${name.en}”`).join(', ')
  return rest > 0 ? { ko: `${ko} 외 ${rest}개`, en: `${en} and ${rest} more` } : { ko, en }
}

/** What becomes of the account besides its connection. */
export function planWords(plan: CallPlan): BilingualCopy {
  const alone: BilingualCopy = { ko: '연결만 합니다. 순서에 넣기 전에는 Keeper가 부르지 않습니다.', en: 'It is only connected. No Keeper calls it until it is in an order.' }
  switch (plan.kind) {
    case 'called': {
      const orders = quotedNames(plan.orders.map((name) => ({ ko: name, en: name })))
      return plan.orders.length === 0
        ? alone
        : { ko: `${orders.ko} 순서가 이 계정도 부르게 됩니다.`, en: `${orders.en} will call this account too.` }
    }
    case 'join': {
      const model = modelWords(plan.first)
      return {
        ko: `「${plan.order}」 순서의 맨 끝에 ${model.ko} 모델을 넣습니다. 앞의 모델이 모두 안 될 때 부릅니다.`,
        en: `${model.en} goes to the end of “${plan.order}”, called when the ones before it cannot answer.`,
      }
    }
    case 'begin': {
      const model = modelWords(plan.first)
      return {
        ko: `모든 Keeper가 ${model.ko} 모델로 답하게 됩니다.`,
        en: `Every Keeper will answer with ${model.en}.`,
      }
    }
    case 'untouched':
      return { ko: '연결만 합니다. Keeper는 지금 쓰는 모델을 그대로 씁니다.', en: 'It is only connected. Your Keepers go on with the models they use now.' }
    case 'left_out':
      return alone
  }
}

/** What connecting an account means for those of its service that are here already. `account` is `null` until it is connected. */
export function turnWords(settings: ModelSettings, service: string, plan: CallPlan, account: string | null = null): BilingualCopy | null {
  const turn = turnOf(settings, service, account)
  if (turn === null) return null
  const isCalled = plan.kind === 'join' || plan.kind === 'begin' || (plan.kind === 'called' && plan.orders.length > 0)
  const says = [
    ...(isCalled ? [turn === 'spread' ? SPREAD : AFTER_OTHERS] : []),
    ...(serviceNamed(settings, service)?.undecided
      ? [{ ko: '계정은 파일에 적힌 차례로 부르게 됩니다.', en: 'The accounts will be called in the order the file has them.' }]
      : []),
  ]
  return says.length === 0 ? null : { ko: says.map(({ ko }) => ko).join(' '), en: says.map(({ en }) => en).join(' ') }
}
