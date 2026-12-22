/** Puts one model in the place of another in every step that calls it. */

import type { ReplacementBody } from './changes'
import type { Edit } from './edit'
import { offerOf, type ModelSettings, type ModelStep } from './model-types'
import { placesOfModel, type ModelPlace, type Part } from './parts'
import { describeChanges, draftOf, drawDescribed, drawStep, offersSaid, withModel, type StepDraft } from './step-draft'

export interface ModelRef {
  readonly service: string
  readonly model: string
}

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

export function replaceModel({ service, model }: ModelRef, to: StepDraft, sets: Replacing): Edit {
  const swap = (settings: ModelSettings) => (step: ModelStep): ModelStep => {
    if (step.service !== service || step.model !== model) return step
    const kept = withModel(settings, draftOf(settings, step), to.service, to.model)
    return drawStep(settings, {
      ...kept,
      effort: sets.effort === undefined ? step.effort ?? null : sets.effort,
      request: sets.request === null ? [] : kept.request,
    })
  }
  return {
    target: { kind: 'model', service, model },
    also: offersSaid([to]),
    title: { ko: `${model} 모델을 ${to.model} 모델로 모두 바꾸기`, en: `Replace ${model} with ${to.model} everywhere` },
    says: { ko: `${model} 모델을 ${to.model} 모델로 모두 바꿨습니다.`, en: `Replaced ${model} with ${to.model} everywhere.` },
    draw: (settings) => {
      if (placesOfModel(settings, service, model).length === 0) return null
      const described = drawDescribed(settings, [to])
      const change = swap(described)
      return {
        ...described,
        orders: described.orders.map((order) => ({ ...order, steps: order.steps.map(change) })),
        jobs: described.jobs.map((job) => ({ ...job, steps: job.steps.map(change) })),
        media: described.media.map((entry) => (entry.step ? { ...entry, step: change(entry.step) } : entry)),
      }
    },
    changes: (drawn) => {
      // What is left out stays as each step has it, so a switch the new model does not have is cleared by name.
      const hasSwitch = offerOf(drawn, to.service, to.model)?.thinkingSwitch === true
      const body: ReplacementBody = {
        service: to.service,
        model: to.model,
        ...sets,
        ...(!hasSwitch && { thinking: null }),
      }
      return [...describeChanges(drawn, [to]), { change: 'replace_model', service, model, with: body }]
    },
    // Taking it back writes each list it was in again, with every other step in it.
    undoes: (before) => [...placesOfModel(before, service, model).map(listOf), ...offersSaid([to])],
  }
}
