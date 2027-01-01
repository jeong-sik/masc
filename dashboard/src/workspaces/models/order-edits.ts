/** What a person does to the orders themselves: which there are, their names, and how much their models read at once. */

import type { BilingualCopy } from '../../lib/copy'
import { setOrder, type Change } from './changes'
import { joined, type Edit } from './edit'
import { orderNamed, patchesNaming, type ModelOrder, type ModelSettings } from './model-types'
import { describeChanges, drawDescribed, drawStep, offersSaid, withSizes, type StepDraft } from './step-draft'
import { assignKeepers, everybodyOn, everybodyWords, sendEverybody } from './who-uses-edits'
import { chainWords, patchesWords, tokenWords } from './words'

/** What a person writes to make an order. */
export interface NewOrderForm {
  readonly name: string
  readonly drafts: readonly StepDraft[]
  /** `null` follows the limit that holds for all orders. */
  readonly window: number | null
  readonly everybody: boolean
}

const reselect = {
  ko: '새 설정에서 순서를 만들지 못했습니다. 순서 이름과 모델 목록을 다시 확인하세요.',
  en: 'Could not create this order in the new settings. Check the order name and the model list again.',
}

const quoted = (name: string): BilingualCopy => chainWords({ kind: 'order', name })

/** `before` is what the person sees now: the sentence after the save counts by it. */
export function newOrder(before: ModelSettings, { name, drafts, window, everybody }: NewOrderForm): Edit {
  const words = quoted(name)
  return {
    target: { kind: 'order', order: name },
    also: [...offersSaid(drafts), ...(everybody ? [{ kind: 'default' }, { kind: 'set_apart' }] as const : [])],
    title: { ko: `${words.ko} 만들기`, en: `Make ${words.en}` },
    says: withSizes(everybody ? everybodyWords(before, name) : { ko: `${words.ko}를 만들었습니다.`, en: `Made ${words.en}.` }, drafts),
    deed: everybody
      ? { ko: `${words.ko}를 만들고 모든 Keeper를 옮긴 것`, en: `making ${words.en} and moving every Keeper to it` }
      : { ko: `${words.ko}를 만든 것`, en: `making ${words.en}` },
    gone: drafts.some((draft) => draft.listedOn !== undefined) ? reselect : { ko: '그 사이에 같은 이름의 순서가 생겼습니다.', en: 'Somebody made an order of this name meanwhile.' },
    draw: (settings) => {
      if (orderNamed(settings, name)) return null
      const described = drawDescribed(settings, drafts)
      if (!described) return null
      const order: ModelOrder = {
        name,
        contextLimit: window,
        window: null,
        steps: drafts.map((draft) => drawStep(described, draft)),
        answersNow: null,
        resumesAt: null,
        takesSpare: true,
        goesOnToSpare: false,
        spareUnreached: [],
      }
      const drawn = { ...described, orders: [...described.orders, order] }
      return everybody ? everybodyOn(drawn, name) : drawn
    },
    changes: (drawn, before) => {
      const order = orderNamed(drawn, name)
      return order ? [...describeChanges(before, order.steps, drafts), setOrder(order), ...(everybody ? sendEverybody(before, name) : [])] : []
    },
  }
}

/** An order that one Keeper goes over to at once. Taking it back puts the Keeper where it was, and the order is gone. */
export function newOrderFor(before: ModelSettings, form: Omit<NewOrderForm, 'everybody'>, keeper: string): Edit {
  const words = quoted(form.name)
  return {
    ...joined(newOrder(before, { ...form, everybody: false }), assignKeepers([keeper], form.name)),
    title: { ko: `${keeper} Keeper가 쓸 ${words.ko} 만들기`, en: `Make ${words.en} for ${keeper}` },
    says: withSizes({ ko: `${words.ko}를 만들고 ${keeper} Keeper를 옮겼습니다.`, en: `Made ${words.en} and moved ${keeper} to it.` }, form.drafts),
    deed: { ko: `${words.ko}를 만들고 ${keeper} Keeper를 옮긴 것`, en: `making ${words.en} and moving ${keeper} to it` },
    gone: form.drafts.some((draft) => draft.listedOn !== undefined) ? reselect : {
      ko: '그 사이에 같은 이름의 순서가 생겼거나 Keeper가 없어졌습니다.',
      en: 'Somebody made an order of this name meanwhile, or the Keeper is gone.',
    },
  }
}

/** What is left to do in the patches that have the old name of an order. */
export function patchesAfterRename(settings: ModelSettings, order: string): BilingualCopy | null {
  const names = patchesNaming(settings, order)
  if (names.length === 0) return null
  const patches = patchesWords(names)
  return { ko: `${patches.ko}에서도 이름을 바꾸세요.`, en: `Change the name in ${patches.en} too.` }
}

/** What is left to do in the patches whose order is gone. Nobody answers them until then. */
export function patchesAfterRemoval(settings: ModelSettings, order: string): BilingualCopy | null {
  const names = patchesNaming(settings, order)
  if (names.length === 0) return null
  const patches = patchesWords(names)
  return { ko: `${patches.ko}에서 다른 순서를 고르세요.`, en: `Choose another order in ${patches.en}.` }
}

const followedBy = (says: BilingualCopy, more: BilingualCopy | null): BilingualCopy =>
  more === null ? says : { ko: `${says.ko} ${more.ko}`, en: `${says.en} ${more.en}` }

/** Gives an order another name, and everybody who is on it goes by that. */
export function renameOrder(before: ModelSettings, name: string, to: string): Edit {
  const swap = <T extends string | null | undefined>(order: T): T | string => (order === name ? to : order)
  return {
    target: { kind: 'order_name', order: name },
    // Taken back, the new name is there no more. Somebody can have given another order the old one since.
    also: [{ kind: 'order_name', order: to }],
    title: { ko: `${quoted(name).ko}의 새 이름 「${to}」`, en: `Rename ${quoted(name).en} to “${to}”` },
    says: followedBy({ ko: `순서 이름을 바꿨습니다. 새 이름은 「${to}」입니다.`, en: `Renamed the order to “${to}”.` }, patchesAfterRename(before, name)),
    deed: { ko: `${quoted(name).ko}의 이름을 바꾼 것`, en: `renaming ${quoted(name).en}` },
    gone: { ko: '그 사이에 이 순서가 없어졌거나, 새 이름을 다른 순서가 쓰고 있습니다.', en: 'The order is gone, or another one has the new name.' },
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

/** The Keepers that are on an order for themselves, and not because it is the default one. */
const setApartOn = (settings: ModelSettings, order: string): readonly string[] =>
  settings.keepers.filter((keeper) => keeper.order === order && !keeper.followsDefault).map((keeper) => keeper.name)

/** Removes an order. Whoever uses it moves to `to` in the same save. */
export function removeOrder(before: ModelSettings, name: string, to: string | null): Edit {
  const isSpare = before.spareOrder === name
  return {
    target: { kind: 'order_name', order: name },
    // Taking it back writes the order again, and everybody who was on it.
    also: [
      { kind: 'order', order: name },
      { kind: 'users', order: name },
      { kind: 'keepers', keepers: setApartOn(before, name) },
      ...(before.defaultOrder === name ? [{ kind: 'default' } as const] : []),
      ...(isSpare ? [{ kind: 'spare' } as const] : []),
    ],
    title: { ko: `${quoted(name).ko} 삭제`, en: `Remove ${quoted(name).en}` },
    says: followedBy(isSpare
      ? { ko: `${quoted(name).ko}를 삭제했습니다. 이제 예비 순서가 없습니다.`, en: `Removed ${quoted(name).en}. There is no spare order now.` }
      : { ko: `${quoted(name).ko}를 삭제했습니다.`, en: `Removed ${quoted(name).en}.` }, patchesAfterRemoval(before, name)),
    deed: { ko: `${quoted(name).ko}를 삭제한 것`, en: `removing ${quoted(name).en}` },
    draw: (settings) => {
      if (!orderNamed(settings, name)) return null
      const defaultOrder = settings.defaultOrder === name ? to : settings.defaultOrder
      return {
        ...settings,
        defaultOrder,
        spareOrder: settings.spareOrder === name ? null : settings.spareOrder,
        orders: settings.orders.filter((order) => order.name !== name),
        keepers: settings.keepers.map((keeper) =>
          (keeper.order === name ? { ...keeper, order: to, followsDefault: to !== null && to === defaultOrder } : keeper)),
      }
    },
    changes: (drawn, before): readonly Change[] => {
      const keepers = setApartOn(before, name)
      return [
        ...(before.defaultOrder === name && to !== null ? [{ change: 'set_default', order: to } as const] : []),
        ...(before.spareOrder === name ? [{ change: 'set_spare', order: null } as const] : []),
        ...(keepers.length > 0 && to !== null
          ? [{ change: 'assign', keepers, order: to === drawn.defaultOrder ? null : to } as const]
          : []),
        { change: 'remove_order', order: name },
      ]
    },
  }
}

/** The window of an order. `null` follows the limit that holds for all of them. */
export function setOrderWindow(name: string, tokens: number | null): Edit {
  const words = quoted(name)
  return {
    target: { kind: 'order', order: name },
    title: words,
    says: tokens === null
      ? { ko: `${words.ko}의 컨텍스트가 기본 상한을 따릅니다.`, en: `${words.en} now goes by the default context limit.` }
      : { ko: `${words.ko}의 컨텍스트를 ${tokenWords(tokens)} 토큰까지로 정했습니다.`, en: `Set the context of ${words.en} to ${tokenWords(tokens)} tokens.` },
    deed: tokens === null
      ? { ko: `${words.ko}의 컨텍스트를 기본 상한에 맡긴 것`, en: `leaving ${words.en} to the default context limit` }
      : { ko: `${words.ko}의 컨텍스트를 ${tokenWords(tokens)} 토큰까지로 정한 것`, en: `setting the context of ${words.en} to ${tokenWords(tokens)} tokens` },
    draw: (settings) => orderNamed(settings, name)
      ? { ...settings, orders: settings.orders.map((order) => (order.name === name ? { ...order, contextLimit: tokens } : order)) }
      : null,
    changes: (drawn) => {
      const order = orderNamed(drawn, name)
      return order ? [setOrder(order)] : []
    },
  }
}

/** Whether a turn that nobody of the order answers goes on in the spare one. */
export function setTakesSpare(name: string, takesSpare: boolean): Edit {
  const words = quoted(name)
  return {
    target: { kind: 'order', order: name },
    title: takesSpare
      ? { ko: `${words.ko}를 예비 순서로 넘어가게 하기`, en: `Let ${words.en} go on to the spare order` }
      : { ko: `${words.ko}를 예비 순서로 넘어가지 않게 하기`, en: `Keep ${words.en} off the spare order` },
    says: takesSpare
      ? { ko: `${words.ko}의 모델이 모두 안 되면 예비 순서로 넘어갑니다.`, en: `When every model of ${words.en} fails, the spare order answers.` }
      : { ko: `${words.ko}는 모델이 모두 안 되어도 예비 순서로 넘어가지 않습니다.`, en: `${words.en} does not go on to the spare order, even when every model fails.` },
    deed: takesSpare
      ? { ko: `${words.ko}를 예비 순서로 넘어가게 한 것`, en: `letting ${words.en} go on to the spare order` }
      : { ko: `${words.ko}를 예비 순서로 넘어가지 않게 한 것`, en: `keeping ${words.en} off the spare order` },
    draw: (settings) => orderNamed(settings, name)
      ? { ...settings, orders: settings.orders.map((order) => (order.name === name ? { ...order, takesSpare, goesOnToSpare: takesSpare && order.goesOnToSpare } : order)) }
      : null,
    changes: () => [{ change: 'set_takes_spare', order: name, takes_spare: takesSpare }],
  }
}

export function setContextCap(tokens: number | null): Edit {
  return {
    target: { kind: 'cap' },
    title: tokens === null
      ? { ko: '기본 컨텍스트 상한 없애기', en: 'Remove the default context limit' }
      : { ko: `기본 컨텍스트 상한을 ${tokenWords(tokens)} 토큰으로 정하기`, en: `Set the default context limit to ${tokenWords(tokens)} tokens` },
    says: tokens === null
      ? { ko: '기본 컨텍스트 상한을 없앴습니다. 따로 정하지 않은 순서와 내부 작업은 받을 수 있는 만큼 씁니다.', en: 'Removed the default context limit. Internal jobs and orders with no limit of their own use all their models take.' }
      : { ko: `기본 컨텍스트 상한을 ${tokenWords(tokens)} 토큰으로 정했습니다.`, en: `Set the default context limit to ${tokenWords(tokens)} tokens.` },
    deed: tokens === null
      ? { ko: '기본 컨텍스트 상한을 없앤 것', en: 'removing the default context limit' }
      : { ko: `기본 컨텍스트 상한을 ${tokenWords(tokens)} 토큰으로 정한 것`, en: `setting the default context limit to ${tokenWords(tokens)} tokens` },
    draw: (settings) => ({ ...settings, contextCap: tokens }),
    changes: () => [{ change: 'set_context_cap', tokens }],
  }
}

/** Removes orders that nobody uses, all in one save. `null` when there are none. */
export function removeUnused(before: ModelSettings, names: readonly string[]): Edit | null {
  // The last one goes first: taken back, each is written after those that stood before it.
  const [last, ...earlier] = [...names].reverse().map((name) => removeOrder(before, name, null))
  if (!last || earlier.length === 0) return last ?? null
  const those: BilingualCopy = { ko: `쓰는 Keeper가 없는 순서 ${names.length}개`, en: `${names.length} orders nobody uses` }
  return {
    ...earlier.reduce((edit, more) => joined(edit, more), last),
    title: { ko: `${those.ko} 삭제`, en: `Remove ${those.en}` },
    says: { ko: `${those.ko}를 삭제했습니다.`, en: `Removed ${those.en}.` },
    deed: { ko: `${those.ko}를 삭제한 것`, en: `removing ${those.en}` },
  }
}
