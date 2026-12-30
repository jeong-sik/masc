/** What a new account is asked, to see whether it answers. */

import { stepBody } from '../changes'
import { ownSteps, seatName, type ModelOffer, type ModelService, type ModelSettings, type ModelStep } from '../model-types'
import type { RefusedPlace } from '../refusals'
import type { CheckedStep } from './check-steps'
import type { FirstModel } from './connections-read'

/** The models a Keeper can use: they take tools, and it is known how much they read at once. */
export const usableOffers = (offers: readonly ModelOffer[]): readonly ModelOffer[] =>
  offers.filter((offer) => offer.takesTools && typeof offer.window === 'number')

interface Placed {
  readonly step: ModelStep
  readonly place: RefusedPlace
}

function placed({ orders, jobs, media }: ModelSettings): readonly Placed[] {
  return [
    ...orders.flatMap(({ name, steps }) => steps.map((step, at): Placed => ({ step, place: { kind: 'order', name, step: at } }))),
    ...jobs.flatMap((job) => ownSteps(job).map((step, at): Placed => ({ step, place: { kind: 'job', name: job.name, step: at } }))),
    ...media.flatMap((entry): readonly Placed[] => {
      const seat = seatName(entry.seat)
      return entry.step && seat ? [{ step: entry.step, place: { kind: 'seat', seat } }] : []
    }),
  ]
}

/** The service an account belongs to. `undefined` for one these settings do not have. */
export const serviceOfAccount = (settings: ModelSettings, account: string): ModelService | undefined =>
  settings.services.find(({ accounts }) => accounts.some(({ name }) => name === account))

/** A model to ask the account for when none is named. Which ones a server of this computer has, only that server knows. */
function anyModel({ accounts, offers }: ModelService, account: string): FirstModel | null {
  const [offer] = usableOffers(offers)
  const isLocal = accounts.some(({ name, billing }) => name === account && billing === 'LOCAL')
  return offer && !isLocal ? { model: offer.model, effort: null } : null
}

/**
 * The first step that calls the account, whole: the answer clears the mark of a step only when every value of it was
 * asked. While nothing calls it, the model that goes first, or one of the service that a Keeper can use.
 * `null` when there is nothing to ask of it yet.
 */
export function stepToAsk(settings: ModelSettings, account: string, first: FirstModel | null): CheckedStep | null {
  const called = placed(settings).find(({ step }) => !step.refusal && step.calls.some((call) => call.account === account))
  if (called) return { firstAccount: account, body: { ...stepBody(called.step), accounts: [account] }, place: called.place }
  const service = serviceOfAccount(settings, account)
  const model = service && (first ?? anyModel(service, account))
  if (!model) return null
  return {
    firstAccount: account,
    body: { service: service.name, model: model.model, ...(model.effort !== null && { effort: model.effort }), accounts: [account] },
    place: { kind: 'order', name: settings.defaultOrder ?? '', step: 0 },
  }
}
