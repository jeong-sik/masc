/** Puts one model in the place of another in every step that calls it. */

import { stepBody, type ReplacementBody } from './changes'
import type { Edit } from './edit'
import { everyStep, offerOf, type ModelSettings, type ModelStep } from './model-types'
import { placesOfModel, type ModelPlace, type Part } from './parts'
import { describeChanges, draftOf, drawDescribed, drawStep, foundApart, withModel, type ModelRef, type StepDraft } from './step-draft'

/** What the steps take over. A key that is left out keeps what each step has, but no request value goes to another service. */
export interface Replacing {
  readonly effort?: string | null
  readonly request?: null
}

/** The list a place is in. */
function listOf({ in: at }: ModelPlace): Part {
  switch (at.kind) {
    case 'order':
      return { kind: 'order', order: at.name }
    case 'job':
      return { kind: 'job', job: at.name }
    case 'seat':
      return { kind: 'seat', seat: at.seat }
  }
}

/** Two steps that come to the same one are one step: the later would have nobody new to call. */
function eachOnce(steps: readonly ModelStep[]): readonly ModelStep[] {
  const bodies = steps.map((step) => JSON.stringify(stepBody(step)))
  return steps.filter((_, index) => bodies.indexOf(bodies[index] ?? '') === index)
}

/** How many steps are gone with it, since they came to be the same as another one of their list. */
export function mergedBy(edit: Edit, settings: ModelSettings): number {
  const drawn = edit.draw(settings)
  return drawn ? everyStep(settings).length - everyStep(drawn).length : 0
}

/** How a step goes with the accounts the new model was found on. Within its service it keeps the accounts it names. */
export const foundApartAt = (settings: ModelSettings, { step }: ModelPlace, to: StepDraft): ReturnType<typeof foundApart> =>
  foundApart(settings, withModel(settings, draftOf(settings, step), to))

/** `before` is what the person sees now: the places are listed from it, and taking it back writes each of those lists again. */
export function replaceModel(before: ModelSettings, { service, model }: ModelRef, to: StepDraft, sets: Replacing): Edit {
  const isOld = (step: ModelStep) => step.service === service && step.model === model
  const swapIn = (settings: ModelSettings) => (step: ModelStep): ModelStep => {
    if (!isOld(step)) return step
    const kept = withModel(settings, draftOf(settings, step), to)
    return drawStep(settings, {
      ...kept,
      effort: sets.effort === undefined ? step.effort ?? null : sets.effort,
      request: sets.request === null ? [] : kept.request,
    })
  }
  return {
    target: { kind: 'model', service, model },
    also: [...placesOfModel(before, service, model).map(listOf), { kind: 'offer', service: to.service, model: to.model }],
    title: { ko: `${model} 모델을 ${to.model} 모델로 모두 바꾸기`, en: `Replace ${model} with ${to.model} everywhere` },
    says: { ko: `${model} 모델을 ${to.model} 모델로 모두 바꿨습니다.`, en: `Replaced ${model} with ${to.model} everywhere.` },
    deed: { ko: `${model} 모델을 ${to.model} 모델로 모두 바꾼 것`, en: `replacing ${model} with ${to.model} everywhere` },
    draw: (settings) => {
      if (placesOfModel(settings, service, model).length === 0) return null
      const described = drawDescribed(settings, [to])
      if (!described) return null
      const swap = swapIn(described)
      const swapAll = (steps: readonly ModelStep[]) => (steps.some(isOld) ? eachOnce(steps.map(swap)) : steps)
      return {
        ...described,
        orders: described.orders.map((order) => ({ ...order, steps: swapAll(order.steps) })),
        jobs: described.jobs.map((job) => ({ ...job, steps: swapAll(job.steps) })),
        media: described.media.map((entry) => (entry.step ? { ...entry, step: swap(entry.step) } : entry)),
      }
    },
    changes: (drawn, before) => {
      // What is left out stays as each step has it, so a switch the new model does not have is cleared by name.
      const hasSwitch = offerOf(drawn, to.service, to.model)?.thinkingSwitch === true
      const body: ReplacementBody = {
        service: to.service,
        model: to.model,
        ...sets,
        ...(!hasSwitch && { thinking: null }),
      }
      return [...describeChanges(before, everyStep(drawn), [to]), { change: 'replace_model', service, model, with: body }]
    },
  }
}
