/** One step while a person is choosing it, and how it is drawn before the server has answered for it. */

import type { BilingualCopy } from '../../lib/copy'
import serverContract from '../account/account-check-contract.json'
import type { Change } from './changes'
import type { ListedModel } from './connect/listed-models'
import {
  accountsFor,
  everyStep,
  offerOf,
  serviceNamed,
  type Caller,
  type ModelOffer,
  type ModelService,
  type ModelSettings,
  type ModelStep,
  type StepUse,
} from './model-types'
import { callersOf, callerSpot, type Part } from './parts'
import { modelManner, NO_EFFORT, THINKING_ON, tokenWords } from './words'

/** Names a person can choose, independent of a model's supported levels. */
export const ALL_EFFORTS: readonly string[] = serverContract.efforts

/** What a person says of a model its service does not describe. `null` is what nobody has said yet. */
export interface Described {
  readonly window: number | null
  readonly tools: boolean | null
}

type Said = { readonly [Key in keyof Described]: NonNullable<Described[Key]> }

export interface ModelRef {
  readonly service: string
  readonly model: string
  /** What an account said of the model when it was asked for its list. It goes for one that the settings do not have. */
  readonly listed?: ListedModel | null
  /** The accounts that have said they have it, for a model nobody else lists. */
  readonly foundOn?: readonly string[]
  /** The settings the account listing came from, including a description copied from a sibling step. */
  readonly listedOn?: { readonly revision: string; readonly changed?: AbortSignal }
}

export interface StepDraft extends ModelRef {
  /** `null` leaves the effort to the service. */
  readonly effort: string | null
  readonly thinking: boolean | null
  /** The accounts this step names, in order. `null` follows the service. */
  readonly accounts: readonly string[] | null
  readonly request: ModelStep['request']
  /** `null` leaves what is known of the model as it is. It is of the model, so the steps of one list that call it share it. */
  readonly described: Described | null
}

/** What a person typed after the name of a model, as far as it goes for this one. */
export interface Wanted {
  readonly effort: string | null
  /** How much the model reads, where nobody else says it. */
  readonly window: number | null
  /** How much of the context the order is to use. It is typed after a model whose own size is known. */
  readonly limit: number | null
}

/** How hard a step thinks. */
export type Manner = Pick<StepDraft, 'effort' | 'thinking'>

export const mannerOf = (draft: Manner | undefined): Manner => ({ effort: draft?.effort ?? null, thinking: draft?.thinking ?? null })
export const isSameManner = (one: Manner, other: Manner): boolean => one.effort === other.effort && one.thinking === other.thinking

function toSay(offer: ModelOffer | undefined, listed: ListedModel | null = null): Described | null {
  if (typeof offer?.window === 'number') return null
  return { window: listed?.window ?? null, tools: offer?.takesTools ?? listed?.takesTools ?? null }
}

export function draftOf(settings: ModelSettings, step: ModelStep): StepDraft {
  return {
    service: step.service,
    model: step.model,
    effort: step.effort ?? null,
    thinking: step.thinking ?? null,
    accounts: step.ownAccounts ?? null,
    request: step.request,
    described: toSay(offerOf(settings, step.service, step.model)),
  }
}

/** What is known of how hard a model can think. `efforts` is empty for one that takes none, and `null` when nobody has named them. */
export type Thinks = Pick<ModelOffer, 'efforts' | 'thinkingSwitch'>

/** Of a name nobody has listed, its service says what goes for such names. */
export function howItThinks(settings: ModelSettings, { service, model, listed }: ModelRef): Thinks {
  const offer = offerOf(settings, service, model)
  if (offer?.unverifiedEfforts) return { efforts: listed?.efforts ?? null, thinkingSwitch: offer.thinkingSwitch }
  return offer ?? listed ?? { efforts: serviceNamed(settings, service)?.unknownModelEfforts, thinkingSwitch: false }
}

/** Whether a model takes an effort. One nobody has named the efforts of is not refused here, and no effort at all is how a switch is off. */
export function takesEffort({ efforts, thinkingSwitch }: Thinks, effort: string): boolean {
  return !efforts || efforts.includes(effort) || (thinkingSwitch && effort === NO_EFFORT)
}

/**
 * The draft with another model in it. The effort stays when the new model takes
 * it. The accounts and the request values are of a service, and stay while the
 * new model is called through the same one.
 */
export function withModel(settings: ModelSettings, before: StepDraft | null, ref: ModelRef): StepDraft {
  const { service, model, listed = null, foundOn = [] } = ref
  const thinks = howItThinks(settings, ref)
  const isSameService = before?.service === service
  return {
    service,
    model,
    listed,
    foundOn,
    ...(ref.listedOn !== undefined || listed !== null || foundOn.length > 0
      ? { listedOn: ref.listedOn ?? { revision: settings.revision } } : {}),
    effort: before !== null && before.effort !== null && takesEffort(thinks, before.effort) ? before.effort : null,
    thinking: thinks.thinkingSwitch ? before?.thinking ?? null : null,
    accounts: isSameService ? before.accounts : null,
    request: isSameService ? before.request : [],
    described: toSay(offerOf(settings, service, model), listed),
  }
}

/** The draft with what was typed after the name of its model. An effort that is named says that it thinks. */
export function withWanted(draft: StepDraft, { effort, window }: Wanted): StepDraft {
  return {
    ...draft,
    ...(effort !== null && { effort, thinking: null }),
    ...(window !== null && draft.described !== null && { described: { ...draft.described, window } }),
  }
}

/** What was asked of how hard to think and is not in the draft, because its model does not take it. A kept effort says that it thinks. */
export function mannerLost(asked: Manner, { effort, thinking }: Manner): BilingualCopy | null {
  if (asked.effort !== effort) return modelManner({ effort: asked.effort })
  if (asked.thinking === thinking || (asked.thinking && effort !== null)) return null
  return asked.thinking ? THINKING_ON : modelManner({ thinking: asked.thinking })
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

/** Whether a person says how large the context of a model is: its service does not, or somebody has written it down before. */
export function isDescribedByHand(offer: ModelOffer | undefined): boolean {
  return typeof offer?.window !== 'number' || offer.described
}

/** An API model's ability is independent of what its callers require. */
export function usesTools(settings: ModelSettings, draft: StepDraft): boolean | null {
  if (serviceNamed(settings, draft.service)?.kind === 'CLIENT') return true
  const offer = offerOf(settings, draft.service, draft.model)
  // A listing may supply efforts for a saved declaration. Its tool flag
  // cannot silently replace the answer displayed in the editor.
  if (offer) return offer.described ? null : offer.takesTools
  return draft.listed?.takesTools ?? null
}

export function requiresTools(settings: ModelSettings, draft: StepDraft, uses: readonly StepUse[]): boolean {
  return uses.includes('order') || callersOf(settings, draft.service, draft.model).some(({ kind }) => kind === 'order')
}

export function withKnownTools(settings: ModelSettings, draft: StepDraft): StepDraft {
  const tools = draft.described && usesTools(settings, draft)
  return draft.described === null || tools === null ? draft : { ...draft, described: { ...draft.described, tools } }
}

/** A model name on an account is only evidence for the file used to ask it. */
export const needsListing = (settings: ModelSettings, draft: StepDraft): boolean =>
  draft.listedOn !== undefined && (draft.listedOn.changed?.aborted === true ||
    draft.listedOn.revision !== settings.revision || typeof settings.changedRevision === 'string')

/** A saved declaration or a person's explicit answer can satisfy a requirement.
 * A negative answer stays negative when a job is changed to a Keeper order. */
export function readyFor(settings: ModelSettings, draft: StepDraft, uses: readonly StepUse[]): boolean {
  if (needsListing(settings, draft) || isUnfinished(draft)) return false
  if (!requiresTools(settings, draft, uses)) return true
  const declared = draft.described?.tools ?? offerOf(settings, draft.service, draft.model)?.takesTools
  return (usesTools(settings, draft) ?? declared) === true
}

const callsOf = ({ service, model }: ModelRef) => (step: ModelRef): boolean => step.service === service && step.model === model

/** Keep the source of a shared description even after its original step is removed. */
function sharing(draft: StepDraft, from: StepDraft): StepDraft {
  if (draft.listedOn?.changed?.aborted || from.listedOn?.changed?.aborted) return draft
  if (draft.listedOn && from.listedOn && draft.listedOn.revision !== from.listedOn.revision) return draft
  return { ...draft, described: from.described, ...(from.listedOn !== undefined && { listedOn: from.listedOn }) }
}

export const withDraft = (drafts: readonly StepDraft[], at: number, next: StepDraft): readonly StepDraft[] =>
  drafts.map((draft, index) => (index === at ? next : callsOf(next)(draft) ? sharing(draft, next) : draft))

export function withAdded(settings: ModelSettings, drafts: readonly StepDraft[], ref: ModelRef, wanted: Wanted): readonly StepDraft[] {
  const added = withWanted(withModel(settings, null, ref), wanted)
  const same = drafts.find((draft) => callsOf(ref)(draft) && !needsListing(settings, draft))
  return same && wanted.window === null ? [...drafts, sharing(added, same)] : withDraft([...drafts, added], drafts.length, added)
}

/**
 * How a step goes with the accounts its model was found on: it calls none of
 * those, or others too that nobody asked for it. `null` when there is nothing
 * to say of them.
 */
export function foundApart(settings: ModelSettings, { service, accounts, foundOn = [] }: StepDraft): 'calls_none' | 'calls_others' | null {
  if (foundOn.length === 0) return null
  const called = accountsFor(settings, service, accounts).filter(({ enabled }) => enabled)
  const having = called.filter(({ name }) => foundOn.includes(name)).length
  return having === 0 ? 'calls_none' : having < called.length ? 'calls_others' : null
}

/** What the person says of the model, once all of it is said. */
export function saidOf({ described }: StepDraft): Said | null {
  return described === null || described.window === null || described.tools === null ? null : { window: described.window, tools: described.tools }
}

/** Whether something of the model has to be said before the draft can be saved. */
export const isUnfinished = (draft: StepDraft): boolean => draft.described !== null && saidOf(draft) === null

/** Adds what a person wrote down of the models: once for each, as only the first draft of a model describes it. */
export function withSizes(says: BilingualCopy, drafts: readonly StepDraft[]): BilingualCopy {
  const sizes = drafts.flatMap((draft, index) => {
    const said = drafts.findIndex(callsOf(draft)) === index ? saidOf(draft) : null
    return said ? [{ model: draft.model, size: tokenWords(said.window) }] : []
  })
  return {
    ko: [says.ko, ...sizes.map(({ model, size }) => `${model} 모델의 컨텍스트 크기는 ${size}입니다.`)].join(' '),
    en: [says.en, ...sizes.map(({ model, size }) => `The context size of ${model} is ${size}.`)].join(' '),
  }
}

/** The models that saving the drafts can describe: what the person says of one, or the efforts that go with the first one chosen. */
export const offersSaid = (drafts: readonly StepDraft[]): readonly Part[] =>
  drafts.filter((draft) => saidOf(draft) !== null || draft.effort !== null).map(({ service, model }) => ({ kind: 'offer', service, model }))

/** What else calls a model the person describes. Its context and its tools are of the model, so they change there too. */
export function alsoChanged(settings: ModelSettings, draft: StepDraft, here: Caller | null): readonly Caller[] {
  if (saidOf(draft) === null) return []
  return callersOf(settings, draft.service, draft.model).filter((caller) => here === null || callerSpot(caller) !== callerSpot(here))
}

/** The server requires an explicit allowlist for some API models. An edit can
 * declare the levels it asks for and keep levels used by already admitted steps.
 * Refused steps elsewhere and unselected menu items provide no evidence. */
function effortsToDeclare(before: ModelSettings, draft: StepDraft, calls: readonly ModelStep[]): readonly string[] | undefined {
  if (serviceNamed(before, draft.service)?.kind !== 'API') return undefined
  const local = offerOf(before, draft.service, draft.model)?.unverifiedEfforts
  const limits = howItThinks(before, draft).efforts
  if (!local && limits) return undefined
  const levels = (steps: readonly ModelStep[]) =>
    steps.flatMap((step) => (!step.refusal && typeof step.effort === 'string' ? [step.effort] : []))
  const admitted = new Set([...(local ?? []), ...levels(everyStep(before).filter(callsOf(draft)))])
  const requested = levels(calls)
  const added = requested.filter((level) => !admitted.has(level))
  if (added.length === 0 || (limits && !added.every((level) => limits.includes(level)))) return undefined
  for (const level of requested) admitted.add(level)
  return ALL_EFFORTS.filter((level) => admitted.has(level))
}

export function describeChanges(before: ModelSettings, steps: readonly ModelStep[], drafts: readonly StepDraft[]): readonly Change[] {
  return drafts.flatMap((draft, index): readonly Change[] => {
    if (drafts.findIndex(callsOf(draft)) !== index) return []
    const { service, model } = draft
    const calls = steps.filter(callsOf(draft))
    if (calls.length === 0) return []
    const isApi = serviceNamed(before, service)?.kind === 'API'
    const offer = offerOf(before, service, model)
    const efforts = effortsToDeclare(before, draft, calls)
    const said = saidOf(draft)
    const readsImages = offer ? null : draft.listed?.takesImages
    if (!said && !efforts) return []
    const tools = said?.tools ?? offer?.takesTools ?? draft.listed?.takesTools
    if (isApi && typeof tools !== 'boolean') return []
    return [{
      change: 'describe_model',
      service,
      model,
      max_context: said?.window ?? (offer?.described ? offer.window ?? null : null),
      ...(isApi && typeof tools === 'boolean' && { tools_support: tools }),
      ...(efforts && { efforts }),
      ...(isApi && typeof readsImages === 'boolean' && { images_support: readsImages }),
    }]
  })
}

function withOffer(service: ModelService, { model, listed }: ModelRef, { window, tools }: Said): ModelService {
  const known = service.offers.find((offer) => offer.model === model)
  const offer: ModelOffer = {
    ...(known ?? { model, efforts: service.unknownModelEfforts, unverifiedEfforts: null, thinkingSwitch: false, takesImages: null, ...listed, makesImages: null }),
    window,
    takesTools: tools,
    described: true,
  }
  return {
    ...service,
    offers: known ? service.offers.map((entry) => (entry === known ? offer : entry)) : [...service.offers, offer],
  }
}

/** The settings with the models the drafts describe among the ones a service offers. */
export function drawDescribed(settings: ModelSettings, drafts: readonly StepDraft[]): ModelSettings | null {
  // The save line can draw an edit again after a revision conflict, without a mounted editor.
  if (drafts.some((draft) => needsListing(settings, draft))) return null
  return drafts.reduce<ModelSettings>((drawn, draft) => {
    const said = saidOf(draft)
    return said === null ? drawn : {
      ...drawn,
      services: drawn.services.map((service) => (service.name === draft.service ? withOffer(service, draft, said) : service)),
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
