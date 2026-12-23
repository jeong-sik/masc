/** What a Keeper calls, in the words of the Models screen. */

import { resolveCopy } from '../../lib/copy'
import { accountName, chainWords } from '../models/words'
import { callWords, loginsOf, type CallNames } from '../runtime/model-names'
import { isPersonKeeper } from './keeper-access'
import type { KeeperRosterItem } from './types'

/** An operator's Keeper goes by an order, a person's calls the one model its owner picked. `null` for one that has neither. */
export function assignedWords(names: CallNames | null, { runtime_id, ownership }: Pick<KeeperRosterItem, 'runtime_id' | 'ownership'>): string | null {
  if (runtime_id === null) return null
  return isPersonKeeper(ownership) ? callWords(names, runtime_id) : resolveCopy(chainWords({ kind: 'order', name: runtime_id }))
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
