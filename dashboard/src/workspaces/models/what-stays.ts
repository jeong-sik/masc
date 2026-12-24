/** What of an account stays on this computer once it is disconnected. The server takes it out of the settings, and removes no key and no login. */

import { useEffect } from 'react'
import type { BilingualCopy } from '../../lib/copy'
import { loadRuntimeAccounts, readRuntimeAccounts } from '../runtime/operator-accounts-read'
import type { ProviderUsageScope } from '../runtime/types'
import type { ModelAccount } from './model-types'

/** `null` where nobody says what the account goes by, or its key is not there. A key that is written in the settings goes with them. */
export function staysWords(
  { name, login }: Pick<ModelAccount, 'name' | 'login'>, known: readonly Pick<ProviderUsageScope, 'providers' | 'credential_source' | 'credential_state'>[],
): BilingualCopy | null {
  const read = known.find(({ providers }) => providers.some(({ id }) => id === name))
  const source = read?.credential_state === 'configured' ? read.credential_source : null
  if (source?.kind === 'file') return { ko: '키는 이 컴퓨터에 남아 있습니다.', en: 'Its key is still on this computer.' }
  if (source?.kind === 'env') return { ko: `키는 환경 변수 ${source.name}에 남아 있습니다.`, en: `Its key is still in the environment variable ${source.name}.` }
  return typeof login === 'string' ? { ko: '로그인은 이 컴퓨터에 남아 있습니다.', en: 'Its login is still on this computer.' } : null
}

/** It is asked for while the account is there: the server names only the accounts it has. */
export function useWhatStays(account: ModelAccount): BilingualCopy | null {
  useEffect(() => { void loadRuntimeAccounts('mount') }, [])
  const read = readRuntimeAccounts()
  return staysWords(account, read.kind === 'value' && !read.stale ? read.data.provider_usage_windows : [])
}
