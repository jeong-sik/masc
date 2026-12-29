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
export type ModelOffer = ModelService['offers'][number]
export type ModelKeeper = ModelSettings['keepers'][number]
export type ModelJob = ModelSettings['jobs'][number]
export type ModelMediaSeat = ModelSettings['media'][number]
export type ModelPatch = ModelSettings['patches'][number]

/** A list of steps that is walked from the first one: an order, or an internal job. */
export type ChainRef =
  | { readonly kind: 'order'; readonly name: string }
  | { readonly kind: 'job'; readonly name: string }

export type SeatName = 'reads_images' | 'makes_images'

/** The name a write gives a media seat, or `null` for a seat this build does not know. */
export function seatName(seat: ModelMediaSeat['seat']): SeatName | null {
  switch (seat) {
    case 'READS_IMAGES':
      return 'reads_images'
    case 'MAKES_IMAGES':
      return 'makes_images'
    default: {
      const unnamed: '%future added value' = seat
      void unnamed
      return null
    }
  }
}

/** What a step is called for. */
export type StepUse = ChainRef['kind'] | SeatName

/** What calls a model: an order, an internal job, or a media seat. */
export type Caller = ChainRef | { readonly kind: 'seat'; readonly seat: SeatName }

/** The services a caller goes through as the settings have it, in its order. */
export function servicesOf(settings: ModelSettings, caller: Caller): readonly string[] {
  const steps = caller.kind === 'seat'
    ? settings.media.flatMap(({ seat, step }) => (step && seatName(seat) === caller.seat ? [step] : []))
    : stepsOf(settings, caller) ?? []
  return steps.map(({ service }) => service)
}

export const useOf = (caller: Caller): StepUse => (caller.kind === 'seat' ? caller.seat : caller.kind)

/** A candidate can be selected for further questions even when the account
 * has not yet reported a capability. Saving requires separate evidence. */
export type Candidate = Pick<ModelOffer, 'takesImages' | 'makesImages'> & { readonly takesTools: boolean | null }

export function canServe(offer: Candidate, use: StepUse): boolean {
  switch (use) {
    case 'order':
      return offer.takesTools !== false
    // One that makes images and takes no tools writes no answer.
    case 'job':
      return offer.takesTools !== false || offer.makesImages !== true
    case 'reads_images':
      return offer.takesImages !== false
    case 'makes_images':
      return offer.makesImages !== false
  }
}

export function serviceNamed(settings: ModelSettings, name: string): ModelService | undefined {
  return settings.services.find((service) => service.name === name)
}

export function orderNamed(settings: ModelSettings, name: string): ModelOrder | undefined {
  return settings.orders.find((order) => order.name === name)
}

export function offerOf(settings: ModelSettings, service: string, model: string): ModelOffer | undefined {
  return serviceNamed(settings, service)?.offers.find((offer) => offer.model === model)
}

/** MASC writes the request of an internal job. Of the values of a step it sends which hosts behind a service may read it. */
const SENT_BY_JOBS: readonly string[] = ['provider-only', 'provider-ignore']
/** The job that goes out like the answer of a Keeper, with every value of the step. */
const LIKE_A_KEEPER = 'verifier_exact'

/** For a job that writes its own request, keep only service routing.
 *  Runtime_toml_orders.values_sent rejects the other order options. */
export function internalJobStep(step: ModelStep, kind: ModelService['kind'] | undefined): ModelStep {
  return { ...step, request: kind === 'API' ? step.request.filter(({ key }) => SENT_BY_JOBS.includes(key)) : [] }
}

function takenOver(settings: ModelSettings, job: ModelJob, step: ModelStep): ModelStep {
  const kind = serviceNamed(settings, step.service)?.kind
  return job.name === LIKE_A_KEEPER && kind === 'API' ? step : internalJobStep(step, kind)
}

/** The steps of a list as they are changed. A job that follows the default order takes them over with the first change. */
export function stepsOf(settings: ModelSettings, chain: ChainRef): readonly ModelStep[] | null {
  switch (chain.kind) {
    case 'order':
      return orderNamed(settings, chain.name)?.steps ?? null
    case 'job': {
      const job = settings.jobs.find((entry) => entry.name === chain.name)
      return job?.followsDefault ? job.steps.map((step) => takenOver(settings, job, step)) : job?.steps ?? null
    }
  }
}

/** A running installation can advertise a job before it has settings.
 *  A disabled job or one missing a model already has a table. */
export function hasJobTable(job: ModelJob): boolean {
  return job.lacks !== 'TABLE'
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

/** The patches that call an order: a seat or a judge of theirs names it, or names none while it is the default one. */
export function patchesOf(settings: ModelSettings, order: string): readonly ModelPatch[] {
  return settings.patches.filter(({ orders, followsDefault }) => orders.includes(order) || (followsDefault && settings.defaultOrder === order))
}

/** The names of the patches that have an order written in them, which a change here does not reach. */
export const patchesNaming = (settings: ModelSettings, order: string): readonly string[] =>
  settings.patches.flatMap(({ name, orders }) => (orders.includes(order) ? [name] : []))

/** The patches with an order written in them that is not there. Nobody answers what they ask of it. */
export const patchesAstray = (settings: ModelSettings): readonly ModelPatch[] =>
  settings.patches.filter(({ orders }) => orders.some((order) => !orderNamed(settings, order)))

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

export function isInUse(settings: ModelSettings, { name }: ModelOrder): boolean {
  return settings.defaultOrder === name || settings.spareOrder === name || keepersOf(settings, name).length > 0 || patchesOf(settings, name).length > 0
}

/** The default order is what most people come for, and the spare one is called last. The rest stay as the file has them. */
export function inShownOrder(settings: ModelSettings): readonly ModelOrder[] {
  const rank = (order: ModelOrder) => (order.name === settings.defaultOrder ? 0 : order.name === settings.spareOrder ? 2 : 1)
  return [...settings.orders].sort((a, b) => rank(a) - rank(b))
}

/** The internal jobs that go by the default order for want of a model of their own, or will as soon as there is one. */
export function followingJobs(settings: ModelSettings): readonly ModelJob[] {
  return settings.jobs.filter((job) => job.enabled && (job.followsDefault || job.lacks === 'MODEL'))
}

/** Those of them that go by this order. */
export function followersOf(settings: ModelSettings, order: string): readonly ModelJob[] {
  return settings.defaultOrder === order ? followingJobs(settings) : []
}

/** Why the server answers no Keeper and does no job: it refuses the settings, has not read them yet, or no order is in them so far. */
export type Halt = { readonly kind: 'refused'; readonly why: string } | { readonly kind: 'unread' } | { readonly kind: 'no_model' }

/** `null` while the server runs some settings. */
export function haltOf({ running, refusal, changedRevision }: ModelSettings): Halt | null {
  if (running) return null
  if (typeof refusal === 'string') return { kind: 'refused', why: refusal }
  return { kind: typeof changedRevision === 'string' ? 'unread' : 'no_model' }
}

/** Whether a Keeper walks an order. One that does not has no model: its settings name no order, or one that is not there. */
export const walksAnOrder = (keeper: ModelKeeper): boolean => typeof keeper.order === 'string'

/** Nobody is called for its next turn. */
export const isStuck = (keeper: ModelKeeper): boolean => walksAnOrder(keeper) && !keeper.next
