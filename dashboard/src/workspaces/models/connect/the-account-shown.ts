/**
 * A login and a new key are for the account as the screen shows it. The file can have another login or another address
 * under that name by now.
 */

import type { BilingualCopy } from '../../../lib/copy'
import type { ModelSettings } from '../model-types'

export const OVERTAKEN: BilingualCopy = {
  ko: '그 사이에 다른 곳에서 여기를 바꿨습니다. 그래도 하려면 다시 누르세요.',
  en: 'Somebody changed this meanwhile. Press again to do it anyway.',
}

export interface SelectedAccount {
  readonly revision: string
  readonly serviceName: string
  readonly account: string
  readonly scopeId: string | null
}

/** An explicit null is possible for a keyring. Missing settings or a missing row do not identify a keyring. */
export function selectionOf(settings: ModelSettings | null, name: string): SelectedAccount | null {
  if (!settings || settings.refusal !== null || settings.changedRevision !== null || !settings.revision.trim()) return null
  if (!settings.running && (settings.orders.length > 0 || settings.defaultOrder !== null)) return null
  const matches = settings.services.flatMap(service =>
    service.accounts.filter(item => item.name === name).map(account => ({ service, account })))
  const [match] = matches
  if (!match || matches.length !== 1) return null
  const { service, account } = match
  const scopeId = account.scopeId
  if (scopeId !== null && (typeof scopeId !== 'string' || !scopeId || scopeId.trim() !== scopeId)) return null
  return { account: name, serviceName: service.name, scopeId, revision: settings.revision }
}

export function stillSelected(target: SelectedAccount, settings: ModelSettings | null): boolean {
  const current = selectionOf(settings, target.account)
  return current !== null && current.revision === target.revision
    && current.serviceName === target.serviceName && current.scopeId === target.scopeId
}
