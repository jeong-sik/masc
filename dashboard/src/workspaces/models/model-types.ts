/**
 * The Models screen's names for the parts of `Query.modelSettings`.
 *
 * They come from the generated artifacts of the one query the screen sends, so
 * a field the server drops stops the build here.
 */

import type { modelsScreenQuery$data } from '../../__generated__/modelsScreenQuery.graphql'
import type { modelsScreenStep_step$data } from '../../__generated__/modelsScreenStep_step.graphql'

type ReadSettings = modelsScreenQuery$data['modelSettings']

type ReadService = ReadSettings['services'][number]

/** What a person says of a model its service does not describe. */
export interface Described {
  readonly window: number
  readonly tools: boolean
}

/** `said` is a description the server does not have yet. */
export type ModelOffer = ReadService['offers'][number] & { readonly said?: Described }
export type ModelService = Omit<ReadService, 'offers'> & { readonly offers: readonly ModelOffer[] }
export type ModelOrder = ReadSettings['orders'][number]
export type ModelSettings = Omit<ReadSettings, 'services'> & { readonly services: readonly ModelService[] }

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

/** Whether a model can do what a step is called for. Where the catalog does not say, it is not held against the model. */
export function canServe(offer: ModelOffer, use: StepUse): boolean {
  switch (use) {
    case 'order':
      return offer.takesTools
    case 'job':
      return true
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

/** A step of the default order as a job has it once it is one of its own. The server refuses a value the job does not send. */
function takenOver(settings: ModelSettings, job: ModelJob, step: ModelStep): ModelStep {
  const isApi = serviceNamed(settings, step.service)?.kind === 'API'
  const sends = (key: string) => isApi && (job.name === LIKE_A_KEEPER || SENT_BY_JOBS.includes(key))
  return { ...step, request: step.request.filter(({ key }) => sends(key)) }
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

/** Whether a Keeper walks an order. Of one that still has a model or a list set the old way, the server says nothing. */
export const walksAnOrder = (keeper: ModelKeeper): boolean => typeof keeper.order === 'string'

/** Nobody answers its next turn. */
export const isStuck = (keeper: ModelKeeper): boolean => walksAnOrder(keeper) && !keeper.next
