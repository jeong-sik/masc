/**
 * The parts of the model settings a save writes, and what each of them holds. Two people who change the same part have
 * to hear of each other. What they do to different parts does not meet.
 */

import { setOrder, stepBody } from './changes'
import {
  accountsInOrder,
  offerOf,
  orderNamed,
  ownSteps,
  seatName,
  serviceNamed,
  type Caller,
  type ModelAccount,
  type ModelSettings,
  type ModelStep,
  type SeatName,
} from './model-types'

/** `there` is whether there is an account of the name. */
export type AccountField = 'enabled' | 'label' | 'max_concurrent' | 'there'

/** What an edit is about. */
export type Target =
  /** The steps and the window of one order. */
  | { readonly kind: 'order'; readonly order: string }
  /** Whether there is an order of this name. */
  | { readonly kind: 'order_name'; readonly order: string }
  | { readonly kind: 'job'; readonly job: string }
  | { readonly kind: 'seat'; readonly seat: SeatName }
  /** The accounts of a service in their order, and which of them a Keeper starts at. */
  | { readonly kind: 'service'; readonly service: string }
  | { readonly kind: 'account'; readonly account: string; readonly field: AccountField }
  | { readonly kind: 'keepers'; readonly keepers: readonly string[] }
  | { readonly kind: 'default' }
  | { readonly kind: 'spare' }
  | { readonly kind: 'cap' }
  /** Every step that calls one model. */
  | { readonly kind: 'model'; readonly service: string; readonly model: string }

export type Part =
  | Target
  /** How much a model reads at once, and whether it uses tools. */
  | { readonly kind: 'offer'; readonly service: string; readonly model: string }
  /** The Keepers that do not go by the default order, and the order of each. */
  | { readonly kind: 'set_apart' }
  /** Who goes by one order. */
  | { readonly kind: 'users'; readonly order: string }

/** Where the screen speaks of something: at the card that stands for it, or at the foot of the screen when none does. */
export type Spot = 'foot' | `${'order' | 'job' | 'seat' | 'service' | 'account'} ${string}`

export function spotOf(target: Target): Spot {
  switch (target.kind) {
    case 'order':
    case 'order_name':
      return `order ${target.order}`
    case 'job':
      return `job ${target.job}`
    case 'seat':
      return `seat ${target.seat}`
    case 'service':
      return `service ${target.service}`
    case 'account':
      return `account ${target.account}`
    case 'keepers':
    case 'default':
    case 'spare':
    case 'cap':
    case 'model':
      return 'foot'
  }
}

/** What some parts hold at one time, each under its own name. */
export type Held = Readonly<Record<string, string>>

export function heldBy(parts: readonly Part[], settings: ModelSettings): Held {
  return Object.fromEntries(parts.map((part) => [JSON.stringify(part), JSON.stringify(readPart(part, settings) ?? null)]))
}

/** Whether the parts that both speak of hold the same. */
export function holdSame(a: Held, b: Held): boolean {
  return Object.entries(a).every(([part, held]) => b[part] === undefined || b[part] === held)
}

function readField(account: ModelAccount, field: AccountField): unknown {
  switch (field) {
    case 'enabled':
      return account.enabled
    case 'label':
      return account.label
    case 'max_concurrent':
      return account.maxConcurrent
    case 'there':
      return true
  }
}

function readPart(part: Part, settings: ModelSettings): unknown {
  switch (part.kind) {
    case 'order': {
      const order = orderNamed(settings, part.order)
      return order && setOrder(order)
    }
    case 'order_name':
      return orderNamed(settings, part.order) !== undefined
    case 'users':
      return [
        settings.defaultOrder === part.order,
        settings.spareOrder === part.order,
        settings.keepers.filter((keeper) => keeper.order === part.order).map((keeper) => keeper.name),
      ]
    case 'job': {
      const job = settings.jobs.find((entry) => entry.name === part.job)
      return job && [job.followsDefault, ownSteps(job).map(stepBody), job.enabled, job.maxOutputTokens ?? null]
    }
    case 'seat': {
      const step = settings.media.find((entry) => seatName(entry.seat) === part.seat)?.step
      return step && stepBody(step)
    }
    case 'service': {
      const service = serviceNamed(settings, part.service)
      return service && [accountsInOrder(service).map((account) => account.name), service.start]
    }
    case 'account': {
      const account = settings.services.flatMap((service) => service.accounts).find((entry) => entry.name === part.account)
      return account && readField(account, part.field)
    }
    case 'keepers':
      return part.keepers.map((name) => {
        const keeper = settings.keepers.find((entry) => entry.name === name)
        return keeper && (keeper.followsDefault ? [name] : [name, keeper.order ?? null])
      })
    case 'set_apart':
      return settings.keepers.filter((keeper) => !keeper.followsDefault).map((keeper) => [keeper.name, keeper.order ?? null])
    case 'default':
      return settings.defaultOrder
    case 'spare':
      return settings.spareOrder
    case 'cap':
      return settings.contextCap
    case 'model':
      return placesOfModel(settings, part.service, part.model).map((place) => [place.in, stepBody(place.step)])
    case 'offer': {
      const offer = offerOf(settings, part.service, part.model)
      return offer && [offer.window ?? null, offer.takesTools]
    }
  }
}

/**
 * The accounts that go into a part when it is written as it stands in these settings. The server turns down a change that
 * names an account it does not have.
 */
export function accountsNamed(part: Part, settings: ModelSettings): readonly string[] {
  const own = (steps: readonly ModelStep[]) => steps.flatMap(({ ownAccounts }) => ownAccounts ?? [])
  switch (part.kind) {
    case 'account':
      return [part.account]
    case 'service': {
      const service = serviceNamed(settings, part.service)
      return service ? accountsInOrder(service).map(({ name }) => name) : []
    }
    case 'order':
      return own(orderNamed(settings, part.order)?.steps ?? [])
    case 'job':
      return own(settings.jobs.filter(({ name }) => name === part.job).flatMap(ownSteps))
    case 'seat':
      return own(settings.media.flatMap(({ seat, step }) => (step && seatName(seat) === part.seat ? [step] : [])))
    case 'model':
      return own(placesOfModel(settings, part.service, part.model).map(({ step }) => step))
    case 'order_name':
    case 'users':
    case 'keepers':
    case 'set_apart':
    case 'default':
    case 'spare':
    case 'cap':
    case 'offer':
      return []
  }
}

export type PlaceIn =
  | { readonly kind: 'order' | 'job'; readonly name: string; readonly step: number }
  | { readonly kind: 'seat'; readonly seat: SeatName }

/** One step that calls a model, by where it stands. */
export interface ModelPlace {
  readonly in: PlaceIn
  readonly step: ModelStep
}

/** Every step there is, in the order the screen shows them. */
export function everyPlace(settings: ModelSettings): readonly ModelPlace[] {
  const inChain = (kind: 'order' | 'job', name: string, steps: readonly ModelStep[]) =>
    steps.map((step, index): ModelPlace => ({ in: { kind, name, step: index }, step }))
  return [
    ...settings.orders.flatMap(({ name, steps }) => inChain('order', name, steps)),
    ...settings.jobs.flatMap((job) => inChain('job', job.name, ownSteps(job))),
    ...settings.media.flatMap(({ seat: at, step }): ModelPlace[] => {
      const seat = seatName(at)
      return seat !== null && step ? [{ in: { kind: 'seat', seat }, step }] : []
    }),
  ]
}

/** Those that call one model. */
export const placesOfModel = (settings: ModelSettings, service: string, model: string): readonly ModelPlace[] =>
  everyPlace(settings).filter(({ step }) => step.service === service && step.model === model)

export const callerSpot = (caller: Caller): Spot => (caller.kind === 'seat' ? `seat ${caller.seat}` : `${caller.kind} ${caller.name}`)

/** What calls one model, each once. */
export function callersOf(settings: ModelSettings, service: string, model: string): readonly Caller[] {
  const callers = placesOfModel(settings, service, model).map((place): Caller =>
    (place.in.kind === 'seat' ? place.in : { kind: place.in.kind, name: place.in.name }))
  const spots = callers.map(callerSpot)
  return callers.filter((_, index) => spots.indexOf(spots[index] ?? 'foot') === index)
}
