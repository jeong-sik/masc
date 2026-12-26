/** What a person does to the steps of an order or a job. */

import type { BilingualCopy } from '../../lib/copy'
import { setOrder, stepBody, type Change } from './changes'
import type { Edit } from './edit'
import { orderNamed, stepsOf, type ChainRef, type ModelJob, type ModelSettings, type ModelStep } from './model-types'
import { heldBy, holdSame, spotOf, type Target } from './parts'
import { isOfTheModel, placeOf } from './refusals'
import type { Unsaved } from './save-line'
import { changedOnto, describeChanges, draftOf, drawDescribed, drawStep, offersSaid, type StepDraft } from './step-draft'
import { chainWords, modelWords, tokenWords } from './words'

type Steps = readonly ModelStep[]

/** The step a person took hold of: where it was, and what it was. */
export interface StepAt {
  readonly index: number
  readonly is: string
  /** The model it calls, when no other step of the list called it: that tells the step after somebody changed how it is called. */
  readonly onlyOf: string | null
}

const textOf = (step: ModelStep): string => JSON.stringify(stepBody(step))
const modelOf = (step: ModelStep): string => JSON.stringify([step.service, step.model])
const countOf = (steps: Steps, model: string): number => steps.filter((step) => modelOf(step) === model).length

/** A key for each step that stays with it when it moves. The same step twice is told apart by which one it is. */
export function stepKeys(steps: Steps): readonly string[] {
  const seen = new Map<string, number>()
  return steps.map((step) => {
    const text = textOf(step)
    const nth = (seen.get(text) ?? 0) + 1
    seen.set(text, nth)
    return `${nth} ${text}`
  })
}

export function stepAt(steps: Steps, index: number): StepAt | null {
  const step = steps[index]
  if (!step) return null
  const model = modelOf(step)
  return { index, is: textOf(step), onlyOf: countOf(steps, model) === 1 ? model : null }
}

/** Where that step is now, or -1. Somebody else may have moved it, changed how it is called, or put another in its place. */
export function locate(steps: Steps, at: StepAt): number {
  const here = steps[at.index]
  if (here && textOf(here) === at.is) return at.index
  const same = steps.findIndex((step) => textOf(step) === at.is)
  if (same !== -1 || at.onlyOf === null || countOf(steps, at.onlyOf) !== 1) return same
  return steps.findIndex((step) => modelOf(step) === at.onlyOf)
}

/**
 * The server says which step answers now, and it says so of the steps that are
 * saved. That stays true of the same step in its new place, and of a step that
 * still calls the same service.
 */
function answeringStep(before: Steps, after: Steps, step: number): number | null {
  const answering = before[step]
  if (!answering) return null
  const moved = after.indexOf(answering)
  if (moved !== -1) return moved
  return after.length === before.length && after[step]?.service === answering.service ? step : null
}

function carried(holder: Pick<ModelJob, 'answersNow' | 'resumesAt'>, before: Steps, after: Steps): Pick<ModelJob, 'steps' | 'answersNow' | 'resumesAt'> {
  const step = holder.answersNow ? answeringStep(before, after, holder.answersNow.step) : null
  return {
    steps: after,
    answersNow: holder.answersNow && step !== null ? { ...holder.answersNow, step } : null,
    resumesAt: holder.resumesAt,
  }
}

/** A job that followed the default order has steps of its own from the first change on. */
function drawSteps(settings: ModelSettings, chain: ChainRef, change: (steps: Steps) => Steps | null): ModelSettings | null {
  const steps = stepsOf(settings, chain)
  const next = steps && change(steps)
  if (!next) return null
  switch (chain.kind) {
    case 'order':
      return { ...settings, orders: settings.orders.map((order) => (order.name === chain.name ? { ...order, ...carried(order, steps, next) } : order)) }
    case 'job':
      return { ...settings, jobs: settings.jobs.map((job) => (job.name === chain.name ? { ...job, ...carried(job, steps, next), followsDefault: false, lacks: null } : job)) }
  }
}

export function chainTarget(chain: ChainRef): Target {
  switch (chain.kind) {
    case 'order':
      return { kind: 'order', order: chain.name }
    case 'job':
      return { kind: 'job', job: chain.name }
  }
}

/** The list a target is, or `null` for a target that is not one. */
function chainOf(target: Target): ChainRef | null {
  switch (target.kind) {
    case 'order':
      return { kind: 'order', name: target.order }
    case 'job':
      return { kind: 'job', name: target.job }
    case 'seat':
    case 'order_name':
    case 'service':
    case 'account':
    case 'keepers':
    case 'default':
    case 'spare':
    case 'cap':
    case 'model':
      return null
  }
}

function writeChain(settings: ModelSettings, chain: ChainRef): readonly Change[] {
  switch (chain.kind) {
    case 'order': {
      const order = orderNamed(settings, chain.name)
      return order ? [setOrder(order)] : []
    }
    case 'job': {
      const steps = stepsOf(settings, chain)
      return steps ? [{ change: 'set_job', job: chain.name, steps: steps.map(stepBody) }] : []
    }
  }
}

function chainEdit(
  chain: ChainRef,
  { says, deed }: Pick<Edit, 'says' | 'deed'>,
  change: (steps: Steps, settings: ModelSettings) => Steps | null,
  drafts: readonly StepDraft[] = [],
): Edit {
  return {
    target: chainTarget(chain),
    also: offersSaid(drafts),
    title: chainWords(chain),
    says,
    deed,
    draw: (settings) => {
      const described = drawDescribed(settings, drafts)
      return drawSteps(described, chain, (steps) => change(steps, described))
    },
    changes: (drawn, before) => [...describeChanges(before, stepsOf(drawn, chain) ?? [], drafts), ...writeChain(drawn, chain)],
  }
}

export function moveStep(chain: ChainRef, at: StepAt, step: ModelStep, to: number): Edit {
  const where = chainWords(chain)
  const model = modelWords(step)
  return chainEdit(
    chain,
    {
      says: { ko: `${where.ko}에서 ${model.ko} 모델을 ${to + 1}번으로 옮겼습니다.`, en: `Moved ${model.en} to number ${to + 1} in ${where.en}.` },
      deed: { ko: `${where.ko}에서 ${model.ko} 모델을 ${to + 1}번으로 옮긴 것`, en: `moving ${model.en} to number ${to + 1} in ${where.en}` },
    },
    (steps) => {
      const from = locate(steps, at)
      if (from === -1) return null
      const rest = steps.filter((_, index) => index !== from)
      return [...rest.slice(0, to), ...steps.slice(from, from + 1), ...rest.slice(to)]
    },
  )
}

/** What a person wrote down of the models along with the steps. */
const withSizes = (says: BilingualCopy, drafts: readonly StepDraft[]): BilingualCopy =>
  [...new Map(drafts.map(({ model, described }) => [model, described?.window ?? null]))].reduce(({ ko, en }, [model, window]) => (window === null
    ? { ko, en }
    : { ko: `${ko} ${model} 모델의 컨텍스트 크기는 ${tokenWords(window)}입니다.`, en: `${en} The context size of ${model} is ${tokenWords(window)}.` }), says)

/** `was` is the step as it stood in the editor before the person changed it. */
export function putStep(chain: ChainRef, at: StepAt, was: StepDraft, draft: StepDraft): Edit {
  const where = chainWords(chain)
  const model = modelWords(draft)
  const before = modelWords(was)
  return chainEdit(
    chain,
    {
      says: withSizes(before.ko === model.ko
        ? { ko: `${where.ko}의 ${at.index + 1}번을 ${model.ko} 모델로 저장했습니다.`, en: `Saved number ${at.index + 1} of ${where.en} as ${model.en}.` }
        : { ko: `${where.ko}의 ${at.index + 1}번을 바꿨습니다. ${before.ko} → ${model.ko}.`, en: `Changed number ${at.index + 1} of ${where.en}: ${before.en} → ${model.en}.` }, [draft]),
      deed: { ko: `${where.ko}의 ${at.index + 1}번을 ${model.ko} 모델로 저장한 것`, en: `saving number ${at.index + 1} of ${where.en} as ${model.en}` },
    },
    (steps, settings) => {
      const index = locate(steps, at)
      return index === -1
        ? null
        : steps.map((step, i) => (i === index ? drawStep(settings, changedOnto(draftOf(settings, step), was, draft)) : step))
    },
    [draft],
  )
}

/** One model by its name, several by how many they are. */
function modelsWords(steps: readonly Parameters<typeof modelWords>[0][]): BilingualCopy {
  const [only] = steps
  return steps.length === 1 && only
    ? { ko: `${modelWords(only).ko} 모델을`, en: modelWords(only).en }
    : { ko: `모델 ${steps.length}개를`, en: `${steps.length} models` }
}

function addingWords(chain: ChainRef, added: readonly Parameters<typeof modelWords>[0][]): BilingualCopy {
  const where = chainWords(chain)
  const what = modelsWords(added)
  return { ko: `${where.ko}에 ${what.ko} 더한 것`, en: `adding ${what.en} to ${where.en}` }
}

export function addSteps(chain: ChainRef, drafts: readonly StepDraft[]): Edit {
  const where = chainWords(chain)
  const what = modelsWords(drafts)
  return chainEdit(
    chain,
    {
      says: withSizes({ ko: `${where.ko}에 ${what.ko} 더했습니다.`, en: `Added ${what.en} to ${where.en}.` }, drafts),
      deed: addingWords(chain, drafts),
    },
    (steps, settings) => [...steps, ...drafts.map((draft) => drawStep(settings, draft))],
    drafts,
  )
}

export function removeSteps(chain: ChainRef, out: readonly { readonly at: StepAt; readonly step: ModelStep }[]): Edit {
  const where = chainWords(chain)
  const what = modelsWords(out.map(({ step }) => step))
  return chainEdit(
    chain,
    {
      says: { ko: `${where.ko}에서 ${what.ko} 뺐습니다.`, en: `Removed ${what.en} from ${where.en}.` },
      deed: { ko: `${where.ko}에서 ${what.ko} 뺀 것`, en: `removing ${what.en} from ${where.en}` },
    },
    (steps) => {
      const gone = out.map(({ at }) => locate(steps, at))
      return gone.every((index) => index === -1) ? null : steps.filter((_, index) => !gone.includes(index))
    },
  )
}

/**
 * The same change without the models no setting helps, when they are all that is wrong and something is left to save.
 * A job that takes over the steps of the default order can have some nobody chose for it: while it followed that
 * order, the server left them out by itself.
 */
export function withoutWrong({ edit, why }: Unsaved, stored: ModelSettings): { readonly count: number; readonly edit: Edit } | null {
  const chain = chainOf(edit.target)
  if (why.kind !== 'refused' || why.sent === null || chain === null) return null
  const steps = stepsOf(why.sent, chain) ?? []
  const wrong = new Set(why.refusals.map((refusal) => {
    const place = placeOf(refusal)
    const isHere = place !== null && place.kind !== 'seat' && spotOf(chainTarget(place)) === spotOf(edit.target)
    return isHere && isOfTheModel(refusal) ? place.step : null
  }))
  const out = [...wrong].flatMap((index) => {
    const at = index === null ? null : stepAt(steps, index)
    const step = index === null ? undefined : steps[index]
    return at && step ? [{ at, step }] : []
  })
  if (out.length < wrong.size || out.length === steps.length) return null
  const draw = (settings: ModelSettings) => {
    const drawn = edit.draw(settings)
    return drawn && removeSteps(chain, out).draw(drawn)
  }
  const left = draw(stored)
  const written = [chainTarget(chain)]
  if (!left || holdSame(heldBy(written, left), heldBy(written, stored))) return null
  const had = stepsOf(stored, chain)
  const where = chainWords(chain)
  const what = modelsWords(out.map(({ step }) => step))
  const says = { ko: `${where.ko}에서 ${what.ko} 빼고 저장했습니다.`, en: `Saved ${where.en} without ${what.en}.` }
  const were = new Set(stepKeys(had ?? []))
  const newIn = (list: Steps) => stepKeys(list).flatMap((key, index) => (were.has(key) ? [] : [index]))
  const leftSteps = stepsOf(left, chain) ?? []
  const added = newIn(leftSteps).flatMap((index) => leftSteps[index] ?? [])
  // An order that was made is made without them too. Of a list there was, all is done when only steps it had before are out.
  const deed = had === null || !newIn(steps).some((index) => wrong.has(index)) ? edit.deed
    : added.length > 0 ? addingWords(chain, added)
    : { ko: `${where.ko}에서 ${what.ko} 빼고 저장한 것`, en: `saving ${where.en} without ${what.en}` }
  return { count: out.length, edit: { ...edit, says, deed, draw } }
}
