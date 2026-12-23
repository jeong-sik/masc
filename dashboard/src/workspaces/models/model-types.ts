/**
 * The Models screen's names for the parts of `Query.modelSettings`.
 *
 * They come from the generated artifacts of the one query the screen sends, so
 * a field the server drops stops the build here.
 */

import type { modelsScreenQuery$data } from '../../__generated__/modelsScreenQuery.graphql'
import type { modelsScreenStep_step$data } from '../../__generated__/modelsScreenStep_step.graphql'

export type ModelSettings = modelsScreenQuery$data['modelSettings']
export type ModelService = ModelSettings['services'][number]
export type ModelOrder = ModelSettings['orders'][number]

/** Orders, jobs and media seats read a step through one fragment. */
export type ModelStep = Omit<modelsScreenStep_step$data, ' $fragmentType'>
export type ModelCall = ModelStep['calls'][number]
export type ModelStanding = NonNullable<ModelCall['standing']>
export type ModelAccount = ModelService['accounts'][number]
export type ModelUsage = ModelAccount['usage'][number]
export type ModelKeeper = ModelSettings['keepers'][number]
export type ModelJob = ModelSettings['jobs'][number]
export type ModelMediaSeat = ModelSettings['media'][number]

/** A list of steps that is walked from the first one: an order, or an internal job. */
export type ChainRef =
  | { readonly kind: 'order'; readonly name: string }
  | { readonly kind: 'job'; readonly name: string }

export function serviceNamed(settings: ModelSettings, name: string): ModelService | undefined {
  return settings.services.find((service) => service.name === name)
}

export function orderNamed(settings: ModelSettings, name: string): ModelOrder | undefined {
  return settings.orders.find((order) => order.name === name)
}

/** The steps of a list. A job that follows the default order has the steps of that order. */
export function stepsOf(settings: ModelSettings, chain: ChainRef): readonly ModelStep[] | null {
  switch (chain.kind) {
    case 'order':
      return orderNamed(settings, chain.name)?.steps ?? null
    case 'job':
      return settings.jobs.find((entry) => entry.name === chain.name)?.steps ?? null
  }
}

/** The steps a job was given. One that follows the default order has the steps of that order, and none of its own. */
export const ownSteps = (job: ModelJob): readonly ModelStep[] => (job.followsDefault ? [] : job.steps)

/** Every step there is: of the orders, the internal jobs and the media seats. */
export function everyStep(settings: ModelSettings): readonly ModelStep[] {
  return [
    ...settings.orders.flatMap((order) => order.steps),
    ...settings.jobs.flatMap(ownSteps),
    ...settings.media.flatMap((media) => media.step ?? []),
  ]
}

/** The accounts of a service that every step calls, in their order. The rest answer only a step that names them. */
export function accountsInOrder(service: ModelService): readonly ModelAccount[] {
  return service.accounts
    .filter((account) => typeof account.place === 'number')
    .sort((a, b) => (a.place ?? 0) - (b.place ?? 0))
}

/** Whether several accounts are called one after another. Nobody has put those of an undecided service in order. */
export const areRanked = (service: ModelService): boolean => !service.undecided && accountsInOrder(service).length > 1

/** The accounts a step is called through: those it names, or those of its service. */
export function accountsFor(settings: ModelSettings, service: string, named: readonly string[] | null | undefined): readonly ModelAccount[] {
  const found = serviceNamed(settings, service)
  if (!found) return []
  if (!named) return accountsInOrder(found)
  return named.flatMap((name) => found.accounts.find((account) => account.name === name) ?? [])
}

/** The call at a place the server names, such as the one that answers now. */
export function callAt(steps: readonly ModelStep[], at: { readonly step: number; readonly account: string } | null | undefined): ModelCall | undefined {
  return at ? steps[at.step]?.calls.find((call) => call.account === at.account) : undefined
}

export function keepersOf(settings: ModelSettings, order: string): readonly ModelKeeper[] {
  return settings.keepers.filter((keeper) => keeper.order === order)
}

/** Whether a turn of some Keeper comes to this order: from those on it, or from another order that has nobody ready. */
export const isAwaited = (settings: ModelSettings, order: string): boolean =>
  settings.keepers.some((keeper) => keeper.order === order || keeper.next?.order === order)

/**
 * The call that answers the turns an order gets now, of the two the server names: the one for a turn that starts here,
 * and the one of a Keeper whose turn comes from another order. That turn goes past the steps that take less context
 * than its own order, so where no Keeper is on this one, its answer is the one that is given.
 */
export function answersIn(settings: ModelSettings, { name, answersNow }: ModelOrder): ModelOrder['answersNow'] {
  if (!answersNow || keepersOf(settings, name).length > 0) return answersNow
  return settings.keepers.find(({ next }) => next?.order === name)?.next ?? answersNow
}

export function isInUse(settings: ModelSettings, { name, fusionSeats }: ModelOrder): boolean {
  return settings.defaultOrder === name || settings.spareOrder === name || fusionSeats.length > 0 || keepersOf(settings, name).length > 0
}

/** The internal jobs that go by the default order for want of a model of their own, or will as soon as there is one. */
export function followingJobs(settings: ModelSettings): readonly ModelJob[] {
  return settings.jobs.filter((job) => job.enabled && (job.followsDefault || job.lacks === 'MODEL'))
}

/** Those of them that go by this order. */
export function followersOf(settings: ModelSettings, order: string): readonly ModelJob[] {
  return settings.defaultOrder === order ? followingJobs(settings) : []
}

/** Why the server answers no Keeper and does no job: it refuses the settings, or has not read them yet. */
export type Halt = { readonly kind: 'refused'; readonly why: string } | { readonly kind: 'unread' }

/** `null` while the server runs some settings, and before anything is given a model: the page asks for that instead. */
export function haltOf({ running, refusal, orders, keepers }: ModelSettings): Halt | null {
  if (running || (orders.length === 0 && !keepers.some(({ outsideOrders }) => outsideOrders))) return null
  return typeof refusal === 'string' ? { kind: 'refused', why: refusal } : { kind: 'unread' }
}

/** Whether a Keeper walks an order. Of one that still has a model or a list set the old way, the server says nothing. */
export const walksAnOrder = (keeper: ModelKeeper): boolean => typeof keeper.order === 'string'

/** Whether a Keeper has no model at all, neither from an order nor set the old way. */
export const hasNoModel = (keeper: ModelKeeper): boolean => !walksAnOrder(keeper) && !keeper.outsideOrders

/** Whether the server says who answers it. Where nobody of its order can, something that is no order may. */
export const isToldOf = (keeper: ModelKeeper): boolean => walksAnOrder(keeper) && !keeper.outsideOrders

/** Nobody answers its next turn. */
export const isStuck = (keeper: ModelKeeper): boolean => isToldOf(keeper) && !keeper.next
