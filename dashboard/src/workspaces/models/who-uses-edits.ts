/** What a person does to who goes by which order. */

import type { BilingualCopy } from '../../lib/copy'
import type { Change } from './changes'
import type { Edit } from './edit'
import { followingJobs, orderNamed, type ModelSettings } from './model-types'
import { counted, usersWords } from './words'

/** The jobs without a model of their own go where the default goes. */
export function everybodyWords(settings: ModelSettings, order: string): BilingualCopy {
  const jobs = followingJobs(settings).length
  return jobs === 0
    ? { ko: `모든 Keeper가 「${order}」 순서를 씁니다.`, en: `Every Keeper now uses “${order}”.` }
    : { ko: `모든 Keeper와 내부 작업 ${jobs}개가 「${order}」 순서를 씁니다.`, en: `Every Keeper and ${counted(jobs, 'internal job')} now use “${order}”.` }
}

/** Everybody walks this order: it becomes the default, and no Keeper is set apart any more. */
export function everybodyOn(settings: ModelSettings, order: string): ModelSettings {
  return {
    ...settings,
    defaultOrder: order,
    keepers: settings.keepers.map((keeper) => ({ ...keeper, order, followsDefault: true })),
  }
}

export function sendEverybody(before: ModelSettings, order: string): readonly Change[] {
  const setApart = before.keepers.filter((keeper) => !keeper.followsDefault).map((keeper) => keeper.name)
  return [
    { change: 'set_default', order },
    ...(setApart.length > 0 ? [{ change: 'assign', keepers: setApart, order: null } as const] : []),
  ]
}

export function useForEverybody(before: ModelSettings, name: string): Edit {
  return {
    target: { kind: 'default' },
    also: [{ kind: 'set_apart' }],
    title: { ko: `모든 Keeper가 「${name}」 순서 쓰기`, en: `Use “${name}” for every Keeper` },
    says: everybodyWords(before, name),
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

export function useAsSpare(name: string | null): Edit {
  return {
    target: { kind: 'spare' },
    title: name === null
      ? { ko: '예비 순서 없애기', en: 'Have no spare order' }
      : { ko: `다른 순서가 막혔을 때 「${name}」 순서 쓰기`, en: `Use “${name}” when another order fails` },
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
    title: { ko: `${who.ko} 「${order}」 순서로 옮기기`, en: `Move ${who.en} to “${order}”` },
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
