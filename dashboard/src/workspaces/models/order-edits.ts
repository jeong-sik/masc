/** What a person does to the orders themselves: which there are, their names, and how much their models read at once. */

import type { BilingualCopy } from '../../lib/copy'
import { setOrder, type Change } from './changes'
import type { Edit, NewOrderForm } from './edit'
import { orderNamed, type ModelOrder, type ModelSettings } from './model-types'
import type { Part } from './parts'
import { describeChanges, drawDescribed, drawStep, offersSaid } from './step-draft'
import { everybodyOn, everybodyWords, sendEverybody } from './who-uses-edits'
import { chainWords, tokenWords } from './words'

const quoted = (name: string): BilingualCopy => chainWords({ kind: 'order', name })

/** `before` is what the person sees now: the sentence after the save counts by it. */
export function newOrder(before: ModelSettings, form: NewOrderForm): Edit {
  const { name, drafts, everybody } = form
  const words = quoted(name)
  return {
    target: { kind: 'order', order: name },
    also: [...offersSaid(drafts), ...(everybody ? [{ kind: 'default' }, { kind: 'set_apart' }] as const : [])],
    form,
    title: { ko: `${words.ko} 만들기`, en: `Make ${words.en}` },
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
    title: { ko: `${quoted(name).ko}의 새 이름 「${to}」`, en: `Rename ${quoted(name).en} to “${to}”` },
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
    // It gives the name back and leaves what the order holds as it is.
    undoes: () => [],
  }
}

/** The Keepers that are on an order for themselves, and not because it is the default one. */
const setApartOn = (settings: ModelSettings, order: string): readonly string[] =>
  settings.keepers.filter((keeper) => keeper.order === order && !keeper.followsDefault).map((keeper) => keeper.name)

/** Removes an order. Whoever uses it moves to `to` in the same save. */
export function removeOrder(name: string, to: string | null): Edit {
  return {
    target: { kind: 'order_name', order: name },
    also: [{ kind: 'users', order: name }],
    title: { ko: `${quoted(name).ko} 지우기`, en: `Remove ${quoted(name).en}` },
    says: { ko: `${quoted(name).ko}를 지웠습니다.`, en: `Removed ${quoted(name).en}.` },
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
    undoes: (before): readonly Part[] => [
      { kind: 'order', order: name },
      { kind: 'keepers', keepers: setApartOn(before, name) },
      ...(before.defaultOrder === name ? [{ kind: 'default' } as const] : []),
      ...(before.spareOrder === name ? [{ kind: 'spare' } as const] : []),
    ],
  }
}

/** The window of an order. `null` follows the limit that holds for all of them. */
export function setOrderWindow(name: string, tokens: number | null): Edit {
  const words = quoted(name)
  return {
    target: { kind: 'order', order: name },
    title: words,
    says: tokens === null
      ? { ko: `${words.ko}의 컨텍스트가 전체 상한을 따릅니다.`, en: `${words.en} now follows the limit for all orders.` }
      : { ko: `${words.ko}의 컨텍스트를 ${tokenWords(tokens)} 토큰까지로 정했습니다.`, en: `Set the context of ${words.en} to ${tokenWords(tokens)} tokens.` },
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
    title: tokens === null
      ? { ko: '모든 순서의 컨텍스트 상한 없애기', en: 'Remove the context limit for all orders' }
      : { ko: `모든 순서의 컨텍스트 상한을 ${tokenWords(tokens)} 토큰으로 정하기`, en: `Set the context limit for all orders to ${tokenWords(tokens)} tokens` },
    says: tokens === null
      ? { ko: '전체 상한을 없앴습니다. 모델마다 받을 수 있는 만큼 씁니다.', en: 'Removed the limit. Each model uses all the context it takes.' }
      : { ko: `전체 상한을 ${tokenWords(tokens)} 토큰으로 정했습니다.`, en: `Set the limit for all orders to ${tokenWords(tokens)} tokens.` },
    draw: (settings) => ({ ...settings, contextCap: tokens }),
    changes: () => [{ change: 'set_context_cap', tokens }],
  }
}
