/** Gives an account that is here another key, `POST /api/v1/setup/credential`. The key is in the request and in nothing else here. */

import { saveRuntimeSetupCredential, type CredentialReceipt } from '../../../api/dashboard-runtime'
import { DEFAULT_POST_TIMEOUT_MS } from '../../../config/constants'
import type { UndrawnAnswer } from '../save-line'
import { isUnheard } from './unheard'

/** Whether the account answers with it is not known until it is asked. */
export async function replaceKey(revision: string, account: string, key: string): Promise<UndrawnAnswer<CredentialReceipt, never>> {
  const answer = await saveRuntimeSetupCredential(account, key, revision, { timeoutMs: DEFAULT_POST_TIMEOUT_MS })
  if (answer.ok) return { kind: 'done', value: answer.value }
  if (answer.outcomeUncertain || isUnheard(answer.error)) return { kind: 'unheard', message: '' }
  const { kind, message } = answer.error
  // A sentence is all it says, of a key it cannot use and of settings that have moved on alike.
  return kind === 'validation' ? { kind: 'turned_down', message } : { kind: 'failed', message }
}
