/** What a person does to who goes by which order. */

import type { BilingualCopy } from '../../lib/copy'
import type { Change } from './changes'
import type { Edit } from './edit'
import { followingJobs, keepersOf, orderNamed, type ModelKeeper, type ModelSettings } from './model-types'
import { counted, usersWords } from './words'

/**
 * Whether there is no order yet, and a Keeper was given its model the old way. The first order then leaves every Keeper
 * and the default where they are: what it would take away was written the old way, and nothing here can write it back.
 */
export const keepsOldWays = ({ orders, keepers }: ModelSettings): boolean =>
  orders.length === 0 && keepers.some(({ outsideOrders }) => outsideOrders)

/** The Keepers with a choice of their own, which they lose once an order is everybody's. */
const setApart = ({ keepers }: ModelSettings): readonly string[] => keepers.filter((keeper) => !keeper.followsDefault).map(({ name }) => name)

/** What is lost with an order for everybody: to be read before it is pressed, and once it is saved. `null` when no Keeper has a choice of its own. */
export function releasedWords(before: ModelSettings, isSaved: boolean): BilingualCopy | null {
  const { length } = setApart(before)
  if (length === 0) return null
  const who = counted(length, 'Keeper')
  return isSaved
    ? { ko: `따로 정했던 Keeper ${length}명의 배정은 풀렸습니다.`, en: `${who} set apart lost that choice.` }
    : { ko: `따로 정한 Keeper ${length}명의 배정이 풀립니다.`, en: `${who} set apart will lose that choice.` }
}

/** Said once it is saved. The jobs without a model of their own go where the default goes. */
export function everybodyWords(before: ModelSettings, order: string): BilingualCopy {
  const jobs = followingJobs(before).length
  const all = jobs === 0
    ? { ko: `모든 Keeper가 「${order}」 순서를 씁니다.`, en: `Every Keeper now uses “${order}”.` }
    : { ko: `모든 Keeper와 내부 작업 ${jobs}개가 「${order}」 순서를 씁니다.`, en: `Every Keeper and ${counted(jobs, 'internal job')} now use “${order}”.` }
  const released = releasedWords(before, true)
  return released === null ? all : { ko: `${all.ko} ${released.ko}`, en: `${all.en} ${released.en}` }
}

/** A Keeper as it is once it walks this order. */
export const walking = (keeper: ModelKeeper, order: string, followsDefault: boolean): ModelKeeper =>
  ({ ...keeper, order, followsDefault, outsideOrders: false })

/** Everybody walks this order: it becomes the default, and no Keeper is set apart any more. */
export function everybodyOn(settings: ModelSettings, order: string): ModelSettings {
  return { ...settings, defaultOrder: order, keepers: settings.keepers.map((keeper) => walking(keeper, order, true)) }
}

export function sendEverybody(before: ModelSettings, order: string): readonly Change[] {
  const released = setApart(before)
  return [
    { change: 'set_default', order },
    ...(released.length > 0 ? [{ change: 'assign', keepers: released, order: null } as const] : []),
  ]
}

export function useForEverybody(before: ModelSettings, name: string): Edit {
  return {
    target: { kind: 'default' },
    also: [{ kind: 'set_apart' }],
    title: { ko: `모든 Keeper가 「${name}」 순서 쓰기`, en: `Use “${name}” for every Keeper` },
    says: everybodyWords(before, name),
    deed: { ko: `모든 Keeper를 「${name}」 순서로 옮긴 것`, en: `moving every Keeper to “${name}”` },
    draw: (settings) => (orderNamed(settings, name) ? everybodyOn(settings, name) : null),
    changes: (_, before) => sendEverybody(before, name),
  }
}

export function useAsDefault(before: ModelSettings, name: string): Edit {
  const users = usersWords(before.keepers.filter((keeper) => keeper.followsDefault).length, followingJobs(before).length)
  return {
    target: { kind: 'default' },
    title: { ko: `따로 정하지 않은 Keeper가 「${name}」 순서 쓰기`, en: `Make “${name}” the default order` },
    says: users === null
      ? { ko: `따로 정하지 않은 Keeper는 이제 「${name}」 순서를 씁니다.`, en: `“${name}” is now the default order.` }
      : { ko: `${users.ko} 이제 「${name}」 순서를 씁니다.`, en: `“${name}” is now the default order, for ${users.en}.` },
    deed: { ko: `「${name}」 순서를 기본 순서로 정한 것`, en: `making “${name}” the default order` },
    draw: (settings) => orderNamed(settings, name)
      ? {
          ...settings,
          defaultOrder: name,
          keepers: settings.keepers.map((keeper) => (keeper.followsDefault ? walking(keeper, name, true) : keeper)),
        }
      : null,
    changes: () => [{ change: 'set_default', order: name }],
  }
}

export function useAsSpare(name: string | null): Edit {
  return {
    target: { kind: 'spare' },
    title: name === null
      ? { ko: '예비 순서 없애기', en: 'Have no spare order' }
      : { ko: `다른 순서가 막혔을 때 「${name}」 순서 쓰기`, en: `Use “${name}” when another order fails` },
    says: name === null
      ? { ko: '예비 순서를 없앴습니다.', en: 'There is no spare order any more.' }
      : { ko: `한 순서의 모델이 모두 안 되면 「${name}」 순서로 넘어갑니다.`, en: `When every step of an order fails, “${name}” answers.` },
    deed: name === null
      ? { ko: '예비 순서를 없앤 것', en: 'having no spare order' }
      : { ko: `「${name}」 순서를 예비 순서로 정한 것`, en: `making “${name}” the spare order` },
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
    title: { ko: `${who.ko} 「${order}」 순서로 옮기기`, en: `Move ${who.en} to “${order}”` },
    says: { ko: `${who.ko} 「${order}」 순서로 옮겼습니다.`, en: `Moved ${who.en} to “${order}”.` },
    deed: { ko: `${who.ko} 「${order}」 순서로 옮긴 것`, en: `moving ${who.en} to “${order}”` },
    draw: (settings) => orderNamed(settings, order) && names.every((name) => settings.keepers.some((keeper) => keeper.name === name))
      ? {
          ...settings,
          keepers: settings.keepers.map((keeper) =>
            names.includes(keeper.name) ? walking(keeper, order, settings.defaultOrder === order) : keeper),
        }
      : null,
    changes: (drawn) => [{ change: 'assign', keepers: names, order: drawn.defaultOrder === order ? null : order }],
  }
}

/** The orders that the last Keeper leaves with a change, which is why their cards are folded away after it. */
export function emptiedWords(before: ModelSettings, edit: Edit): readonly BilingualCopy[] {
  const drawn = edit.draw(before)
  const left = drawn?.orders.filter(({ name }) => keepersOf(before, name).length > 0 && keepersOf(drawn, name).length === 0) ?? []
  const [only] = left
  if (only === undefined) return []
  return left.length === 1
    ? [{ ko: `「${only.name}」 순서를 쓰는 Keeper가 이제 없습니다.`, en: `No Keeper uses “${only.name}” now.` }]
    : [{ ko: `순서 ${left.length}개는 쓰는 Keeper가 이제 없습니다.`, en: `No Keeper uses ${left.length} of the orders now.` }]
}
