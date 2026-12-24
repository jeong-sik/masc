/** What a Keeper calls, in the words of the Models screen. */

import { resolveCopy } from '../../lib/copy'
import { hasNoModel } from '../models/model-types'
import { accountName, say } from '../models/words'
import { callWords, loginsOf, type CallNames } from '../runtime/call-words'
import { isPersonKeeper } from './keeper-access'
import type { KeeperRosterItem } from './types'

/**
 * What a person's Keeper calls is the one model its owner picked. An operator's goes by an order, or was given its model
 * the old way and is on none. The list of Keepers names both by an id and does not tell them apart, so which it is comes
 * from the model settings. `null` for one that has no model, and where those settings are not to be seen.
 */
export function assignedWords(names: CallNames | null, { name, runtime_id, ownership }: Pick<KeeperRosterItem, 'name' | 'runtime_id' | 'ownership'>): string | null {
  if (runtime_id === null) return null
  if (isPersonKeeper(ownership)) return callWords(names, runtime_id)
  const given = names?.settings.keepers.find((keeper) => keeper.name === name)
  if (given === undefined || hasNoModel(given)) return null
  const { order } = given
  return typeof order === 'string' ? say(`「${order}」 순서`, `“${order}” order`) : say('순서를 쓰지 않습니다', 'On no order')
}

/** The account the next turn of a Keeper goes to, with its login. `null` when nobody is ready to answer or it is not known. */
export function nextAccount(names: CallNames | null, { name, runtime_id, ownership }: Pick<KeeperRosterItem, 'name' | 'runtime_id' | 'ownership'>): { readonly id: string; readonly label: string } | null {
  if (!names) return null
  const { settings, runtimes } = names
  const id = isPersonKeeper(ownership)
    ? runtimes.find((runtime) => runtime.id === runtime_id)?.provider_id
    : settings.keepers.find((keeper) => keeper.name === name)?.next?.account
  if (typeof id !== 'string') return null
  const login = loginsOf(settings).get(id)
  return { id, label: [resolveCopy(accountName(settings, id)), login].filter((part) => part !== undefined).join(' · ') }
}
