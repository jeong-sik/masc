/** One step while a person is choosing it, and how it is drawn before the server has answered for it. */

import type { Change } from './changes'
import {
  accountsFor,
  offerOf,
  serviceNamed,
  type Described,
  type ModelOffer,
  type ModelService,
  type ModelSettings,
  type ModelStep,
  type StepUse,
} from './model-types'
import type { Part } from './parts'

export interface StepDraft {
  readonly service: string
  readonly model: string
  /** `null` leaves the effort to the service. */
  readonly effort: string | null
  readonly thinking: boolean | null
  /** The accounts this step names, in order. `null` follows the service. */
  readonly accounts: readonly string[] | null
  readonly request: ModelStep['request']
  readonly described: Described | null
}

export function draftOf(settings: ModelSettings, step: ModelStep): StepDraft {
  return {
    service: step.service,
    model: step.model,
    effort: step.effort ?? null,
    thinking: step.thinking ?? null,
    accounts: step.ownAccounts ?? null,
    request: step.request,
    described: offerOf(settings, step.service, step.model)?.said ?? null,
  }
}

/** Whether a model takes an effort. A service that does not say which efforts it takes is not refused here. */
export function takesEffort(offer: ModelOffer | undefined, effort: string): boolean {
  return !offer?.efforts || offer.efforts.includes(effort)
}

/**
 * The draft with another model in it. The effort stays when the new model takes
 * it. The accounts and the request values are of a service, and stay while the
 * new model is called through the same one.
 */
export function withModel(settings: ModelSettings, before: StepDraft | null, service: string, model: string): StepDraft {
  const offer = offerOf(settings, service, model)
  const isSameService = before?.service === service
  return {
    service,
    model,
    effort: before !== null && before.effort !== null && takesEffort(offer, before.effort) ? before.effort : null,
    thinking: offer?.thinkingSwitch ? before?.thinking ?? null : null,
    accounts: isSameService ? before.accounts : null,
    request: isSameService ? before.request : [],
    described: offer?.said ?? null,
  }
}

/**
 * What a person changed of a step since they opened it, on the step as it is now. Somebody else can have changed the
 * rest of it meanwhile. How hard it thinks belongs to the model, and goes with it.
 */
export function changedOnto(now: StepDraft, was: StepDraft, draft: StepDraft): StepDraft {
  const pick = <T>(before: T, mine: T, theirs: T): T => (JSON.stringify(mine) === JSON.stringify(before) ? theirs : mine)
  if (draft.service !== was.service) return draft
  const values = { ...draft, accounts: pick(was.accounts, draft.accounts, now.accounts), request: pick(was.request, draft.request, now.request) }
  if (draft.model !== was.model) return values
  return { ...values, effort: pick(was.effort, draft.effort, now.effort), thinking: pick(was.thinking, draft.thinking, now.thinking) }
}

/** Whether the window is a person's to say: the service does not, and nobody has said it to the server yet. */
export function asksWindow(settings: ModelSettings, draft: StepDraft): boolean {
  const offer = offerOf(settings, draft.service, draft.model)
  return typeof offer?.window !== 'number' || offer.said !== undefined
}

/**
 * Whether the model uses tools, or `null` when the person has to say. An
 * official client brings its own, a service that lists the model has said it,
 * and no Keeper can do without them.
 */
export function usesTools(settings: ModelSettings, draft: StepDraft, uses: readonly StepUse[]): boolean | null {
  if (serviceNamed(settings, draft.service)?.kind !== 'API') return true
  const offer = offerOf(settings, draft.service, draft.model)
  if (offer && offer.said === undefined) return offer.takesTools
  return uses.includes('order') ? true : null
}

/** The models the drafts describe. */
export const offersSaid = (drafts: readonly StepDraft[]): readonly Part[] =>
  drafts.flatMap(({ service, model, described }) => (described === null ? [] : [{ kind: 'offer', service, model } as const]))

export function describeChanges(settings: ModelSettings, drafts: readonly StepDraft[]): readonly Change[] {
  return drafts.flatMap((draft): Change[] => {
    if (draft.described === null) return []
    const isApi = serviceNamed(settings, draft.service)?.kind === 'API'
    return [{
      change: 'describe_model',
      service: draft.service,
      model: draft.model,
      max_context: draft.described.window,
      ...(isApi && { tools_support: draft.described.tools }),
    }]
  })
}

function withOffer(service: ModelService, model: string, said: Described): ModelService {
  const known = service.offers.find((offer) => offer.model === model)
  const offer: ModelOffer = {
    ...(known ?? { model, efforts: null, thinkingSwitch: false, takesImages: null, makesImages: null }),
    window: said.window,
    takesTools: said.tools,
    said,
  }
  return {
    ...service,
    offers: known ? service.offers.map((entry) => (entry === known ? offer : entry)) : [...service.offers, offer],
  }
}

/** The settings with the models the drafts describe among the ones a service offers. */
export function drawDescribed(settings: ModelSettings, drafts: readonly StepDraft[]): ModelSettings {
  return drafts.reduce<ModelSettings>((drawn, draft) => {
    const { described } = draft
    if (described === null) return drawn
    return {
      ...drawn,
      services: drawn.services.map((service) =>
        service.name === draft.service ? withOffer(service, draft.model, described) : service),
    }
  }, settings)
}

/** The step a draft stands for. Its accounts carry the standing the server gave them; its window, and whether it can be called, are the server's to say. */
export function drawStep(settings: ModelSettings, draft: StepDraft): ModelStep {
  return {
    service: draft.service,
    model: draft.model,
    effort: draft.effort,
    thinking: draft.thinking,
    ownAccounts: draft.accounts,
    request: draft.request,
    window: null,
    calls: accountsFor(settings, draft.service, draft.accounts).map(({ name, enabled, standing }) => ({ account: name, enabled, standing })),
    refusal: null,
  }
}
