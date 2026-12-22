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
  type ModelAccount,
  type ModelSettings,
  type ModelStep,
  type SeatName,
} from './model-types'

export type AccountField = 'enabled' | 'label' | 'max_concurrent'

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

export function sameTarget(a: Target, b: Target): boolean {
  return JSON.stringify(a) === JSON.stringify(b)
}

/**
 * Whether an edit that is not saved stays on the screen. An order, a job, a seat and the accounts of a service are
 * things a person goes on changing, and a refusal names one of their steps: they stay the way the person left them,
 * and the next change goes on top. Any other edit is one choice. It goes back, and the next choice takes its place.
 */
export function staysOnScreen(target: Target): boolean {
  switch (target.kind) {
    case 'order':
    case 'job':
    case 'seat':
    case 'service':
      return true
    case 'order_name':
    case 'account':
    case 'keepers':
    case 'default':
    case 'spare':
    case 'cap':
    case 'model':
      return false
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
      return placesOfModel(settings, part.service, part.model)
    case 'offer': {
      const offer = offerOf(settings, part.service, part.model)
      return offer && [offer.window ?? null, offer.takesTools]
    }
  }
}

export interface ModelPlace {
  readonly in: { readonly kind: 'order' | 'job'; readonly name: string; readonly step: number } | { readonly kind: 'seat'; readonly seat: SeatName }
  readonly effort: string | null
  readonly request: ModelStep['request']
}

/** Every step that calls one model, in the order the screen shows them. */
export function placesOfModel(settings: ModelSettings, service: string, model: string): readonly ModelPlace[] {
  const inChain = (kind: 'order' | 'job') => (chain: { readonly name: string; readonly steps: ModelSettings['orders'][number]['steps'] }) =>
    chain.steps.flatMap((step, index): ModelPlace[] =>
      step.service === service && step.model === model
        ? [{ in: { kind, name: chain.name, step: index }, effort: step.effort ?? null, request: step.request }]
        : [])
  return [
    ...settings.orders.flatMap(inChain('order')),
    ...settings.jobs.map((job) => ({ name: job.name, steps: ownSteps(job) })).flatMap(inChain('job')),
    ...settings.media.flatMap((entry): ModelPlace[] => {
      const seat = seatName(entry.seat)
      return seat !== null && entry.step?.service === service && entry.step.model === model
        ? [{ in: { kind: 'seat', seat }, effort: entry.step.effort ?? null, request: entry.step.request }]
        : []
    }),
  ]
}
