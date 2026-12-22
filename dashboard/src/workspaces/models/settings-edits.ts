/** What a person does to the orders themselves, to who uses them, and to the models they call. */

import type { BilingualCopy } from '../../lib/copy'
import { setOrder, type Change, type ReplacementBody } from './changes'
import { placesOfModel, type Edit } from './edit'
import { followingJobs, offerOf, orderNamed, type ModelOrder, type ModelSettings, type ModelStep } from './model-types'
import { describeChanges, draftOf, drawDescribed, drawStep, withModel, type StepDraft } from './step-draft'
import { counted, tokenWords, usersWords } from './words'

const quoted = (name: string): BilingualCopy => ({ ko: `「${name}」 순서`, en: `“${name}”` })

/** The jobs without a model of their own go where the default goes. */
function everybodyWords(settings: ModelSettings, order: string): BilingualCopy {
  const jobs = followingJobs(settings).length
  return jobs === 0
    ? { ko: `모든 Keeper가 「${order}」 순서를 씁니다.`, en: `Every Keeper now uses “${order}”.` }
    : { ko: `모든 Keeper와 내부 작업 ${jobs}개가 「${order}」 순서를 씁니다.`, en: `Every Keeper and ${counted(jobs, 'internal job')} now use “${order}”.` }
}

/** Everybody walks this order: it becomes the default, and no Keeper is set apart any more. */
function everybodyOn(settings: ModelSettings, order: string): ModelSettings {
  return {
    ...settings,
    defaultOrder: order,
    keepers: settings.keepers.map((keeper) => ({ ...keeper, order, followsDefault: true })),
  }
}

function sendEverybody(before: ModelSettings, order: string): readonly Change[] {
  const setApart = before.keepers.filter((keeper) => !keeper.followsDefault).map((keeper) => keeper.name)
  return [
    { change: 'set_default', order },
    ...(setApart.length > 0 ? [{ change: 'assign', keepers: setApart, order: null } as const] : []),
  ]
}

/** `before` is what the person sees now: the sentence after the save counts by it. */
export function newOrder(before: ModelSettings, name: string, drafts: readonly StepDraft[], everybody: boolean): Edit {
  const words = quoted(name)
  return {
    target: { kind: 'order', order: name },
    says: everybody ? everybodyWords(before, name) : { ko: `${words.ko}를 만들었습니다.`, en: `Made ${words.en}.` },
    draw: (settings) => {
      if (orderNamed(settings, name)) return null
      const described = drawDescribed(settings, drafts)
      const order: ModelOrder = {
        name,
        contextLimit: null,
        window: null,
        steps: drafts.map((draft) => drawStep(described, draft)),
        answersNow: null,
        resumesAt: null,
        fusionSeats: [],
        spareUnreached: [],
      }
      const drawn = { ...described, orders: [...described.orders, order] }
      return everybody ? everybodyOn(drawn, name) : drawn
    },
    changes: (drawn, before) => {
      const order = orderNamed(drawn, name)
      return order ? [...describeChanges(drawn, drafts), setOrder(order), ...(everybody ? sendEverybody(before, name) : [])] : []
    },
  }
}

export function renameOrder(name: string, to: string): Edit {
  const swap = <T extends string | null | undefined>(order: T): T | string => (order === name ? to : order)
  return {
    target: { kind: 'order_name', order: name },
    says: { ko: `순서 이름을 바꿨습니다. 새 이름은 「${to}」 입니다.`, en: `Renamed the order to “${to}”.` },
    draw: (settings) => orderNamed(settings, name) && !orderNamed(settings, to)
      ? {
          ...settings,
          defaultOrder: swap(settings.defaultOrder),
          spareOrder: swap(settings.spareOrder),
          orders: settings.orders.map((order) => (order.name === name ? { ...order, name: to } : order)),
          keepers: settings.keepers.map((keeper) => ({ ...keeper, order: swap(keeper.order) })),
        }
      : null,
    changes: () => [{ change: 'rename_order', order: name, to }],
  }
}

/** Removes an order. Whoever uses it moves to `to` in the same save. */
export function removeOrder(name: string, to: string | null): Edit {
  return {
    target: { kind: 'order_name', order: name },
    says: { ko: `「${name}」 순서를 지웠습니다.`, en: `Removed “${name}”.` },
    draw: (settings) => orderNamed(settings, name)
      ? {
          ...settings,
          defaultOrder: settings.defaultOrder === name ? to : settings.defaultOrder,
          spareOrder: settings.spareOrder === name ? null : settings.spareOrder,
          orders: settings.orders.filter((order) => order.name !== name),
          keepers: settings.keepers.map((keeper) => (keeper.order === name ? { ...keeper, order: to } : keeper)),
        }
      : null,
    changes: (drawn, before) => {
      const setApart = before.keepers.filter((keeper) => keeper.order === name && !keeper.followsDefault).map((keeper) => keeper.name)
      return [
        ...(before.defaultOrder === name && to !== null ? [{ change: 'set_default', order: to } as const] : []),
        ...(before.spareOrder === name ? [{ change: 'set_spare', order: null } as const] : []),
        ...(setApart.length > 0 && to !== null
          ? [{ change: 'assign', keepers: setApart, order: to === drawn.defaultOrder ? null : to } as const]
          : []),
        { change: 'remove_order', order: name },
      ]
    },
  }
}

export function useAsDefault(before: ModelSettings, name: string): Edit {
  const users = usersWords(before.keepers.filter((keeper) => keeper.followsDefault).length, followingJobs(before).length)
  return {
    target: { kind: 'default' },
    says: users === null
      ? { ko: `따로 정하지 않은 Keeper는 이제 「${name}」 순서를 씁니다.`, en: `“${name}” is now the default order.` }
      : { ko: `${users.ko} 이제 「${name}」 순서를 씁니다.`, en: `“${name}” is now the default order, for ${users.en}.` },
    draw: (settings) => orderNamed(settings, name)
      ? {
          ...settings,
          defaultOrder: name,
          keepers: settings.keepers.map((keeper) => (keeper.followsDefault ? { ...keeper, order: name } : keeper)),
        }
      : null,
    changes: () => [{ change: 'set_default', order: name }],
  }
}

export function useForEverybody(before: ModelSettings, name: string): Edit {
  return {
    target: { kind: 'default' },
    says: everybodyWords(before, name),
    draw: (settings) => (orderNamed(settings, name) ? everybodyOn(settings, name) : null),
    changes: (_, before) => sendEverybody(before, name),
  }
}

export function useAsSpare(name: string | null): Edit {
  return {
    target: { kind: 'spare' },
    says: name === null
      ? { ko: '예비 순서를 없앴습니다.', en: 'There is no spare order any more.' }
      : { ko: `모든 순서가 막히면 「${name}」 순서로 답합니다.`, en: `When every step of an order fails, “${name}” answers.` },
    draw: (settings) => (name === null || orderNamed(settings, name) ? { ...settings, spareOrder: name } : null),
    changes: () => [{ change: 'set_spare', order: name }],
  }
}

/** A Keeper that is put on the default order follows the default again: it has no order of its own there. */
export function assignKeepers(names: readonly string[], order: string): Edit {
  const who: BilingualCopy = names.length === 1
    ? { ko: `${names.join()} Keeper를`, en: names.join() }
    : { ko: `Keeper ${names.length}명을`, en: `${names.length} Keepers` }
  return {
    target: { kind: 'keepers', keepers: names },
    says: { ko: `${who.ko} 「${order}」 순서로 옮겼습니다.`, en: `Moved ${who.en} to “${order}”.` },
    draw: (settings) => orderNamed(settings, order) && names.every((name) => settings.keepers.some((keeper) => keeper.name === name))
      ? {
          ...settings,
          keepers: settings.keepers.map((keeper) =>
            names.includes(keeper.name) ? { ...keeper, order, followsDefault: settings.defaultOrder === order } : keeper),
        }
      : null,
    changes: (drawn) => [{ change: 'assign', keepers: names, order: drawn.defaultOrder === order ? null : order }],
  }
}

/** The window of an order. `null` follows the limit that holds for all of them. */
export function setOrderWindow(name: string, tokens: number | null): Edit {
  return {
    target: { kind: 'order', order: name },
    says: tokens === null
      ? { ko: `「${name}」 순서의 컨텍스트가 전체 상한을 따릅니다.`, en: `“${name}” now follows the limit for all orders.` }
      : { ko: `「${name}」 순서의 컨텍스트를 ${tokenWords(tokens)} 토큰까지로 정했습니다.`, en: `Set the context of “${name}” to ${tokenWords(tokens)} tokens.` },
    draw: (settings) => orderNamed(settings, name)
      ? { ...settings, orders: settings.orders.map((order) => (order.name === name ? { ...order, contextLimit: tokens } : order)) }
      : null,
    changes: (drawn) => {
      const order = orderNamed(drawn, name)
      return order ? [setOrder(order)] : []
    },
  }
}

export function setContextCap(tokens: number | null): Edit {
  return {
    target: { kind: 'cap' },
    says: tokens === null
      ? { ko: '전체 상한을 없앴습니다. 모델마다 받을 수 있는 만큼 씁니다.', en: 'Removed the limit. Each model uses all the context it takes.' }
      : { ko: `전체 상한을 ${tokenWords(tokens)} 토큰으로 정했습니다.`, en: `Set the limit for all orders to ${tokenWords(tokens)} tokens.` },
    draw: (settings) => ({ ...settings, contextCap: tokens }),
    changes: () => [{ change: 'set_context_cap', tokens }],
  }
}

export interface ModelRef {
  readonly service: string
  readonly model: string
}

/** What the steps take over. A key that is left out keeps what each step has, but no request value goes to another service. */
export interface Replacing {
  readonly effort?: string | null
  readonly request?: null
}

/** One model in the place of another, everywhere. */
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
  }
}
