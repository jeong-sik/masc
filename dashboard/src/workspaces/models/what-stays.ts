/** What of an account stays on this computer once it is disconnected. The server takes it out of the settings, and removes no key and no login. */

import { useEffect } from 'react'
import type { BilingualCopy } from '../../lib/copy'
import { loadRuntimeAccounts, readRuntimeAccounts } from '../runtime/operator-accounts-read'
import type { ProviderUsageScope } from '../runtime/types'
import type { ModelAccount } from './model-types'
import { keyLeft } from './save'
import type { Asked } from './standing-words'

export interface Stays {
  /** Said while a person decides whether to take the account away. */
  readonly before: BilingualCopy
  /** Said once it is gone. */
  readonly words: BilingualCopy
  /** Of a key in a file the server speaks itself, in its answer to the save. The rest is told here. */
  readonly told: 'here' | 'by_server'
}

/** `null` where nobody says what the account goes by, or its key is not there. A key that is written in the settings goes with them. The file of an account that goes by a login holds that login. */
export function staysWords(
  { name, label, login }: Pick<ModelAccount, 'name' | 'label' | 'login'>, goesBy: Asked, known: readonly Pick<ProviderUsageScope, 'providers' | 'credential_source' | 'credential_state'>[],
): Stays | null {
  const read = known.find(({ providers }) => providers.some(({ id }) => id === name))
  const source = read?.credential_state === 'configured' ? read.credential_source : null
  if (source?.kind === 'file' && goesBy === 'key') {
    return { before: { ko: '키는 이 컴퓨터에 남습니다.', en: 'Its key stays on this computer.' }, words: keyLeft(label), told: 'by_server' }
  }
  if (source?.kind === 'env') {
    return {
      before: { ko: `키는 환경 변수 ${source.name}에 남습니다.`, en: `Its key stays in the environment variable ${source.name}.` },
      words: { ko: `키는 환경 변수 ${source.name}에 남아 있습니다.`, en: `Its key is still in the environment variable ${source.name}.` },
      told: 'here',
    }
  }
  return typeof login === 'string' || source?.kind === 'file'
    ? {
      before: { ko: '로그인은 이 컴퓨터에 남습니다.', en: 'Its login stays on this computer.' },
      words: { ko: '로그인은 이 컴퓨터에 남아 있습니다.', en: 'Its login is still on this computer.' },
      told: 'here',
    }
    : null
}

/** It is asked for while the account is there: the server names only the accounts it has. */
export function useWhatStays(account: ModelAccount, goesBy: Asked): Stays | null {
  useEffect(() => { void loadRuntimeAccounts('mount') }, [])
  const read = readRuntimeAccounts()
  return staysWords(account, goesBy, read.kind === 'value' && !read.stale ? read.data.provider_usage_windows : [])
}
