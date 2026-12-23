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

/** Which login the account is. `null` when it has none, or the server cannot tell. */
export const scopeOf = (settings: ModelSettings | null, name: string): string | null =>
  settings?.services.flatMap(({ accounts }) => accounts).find((account) => account.name === name)?.scopeId ?? null
