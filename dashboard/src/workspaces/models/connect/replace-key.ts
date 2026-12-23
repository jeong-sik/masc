/** Gives an account that is here another key, `POST /api/v1/setup/credential`. The key is in the request and in nothing else here. */

import { saveRuntimeSetupCredential } from '../../../api/dashboard-runtime'
import type { UndrawnAnswer } from '../save-line'

/** Whether the account answers with it is not known until it is asked. */
export async function replaceKey(revision: string, account: string, key: string): Promise<UndrawnAnswer<'replaced', never>> {
  const answer = await saveRuntimeSetupCredential(account, key, revision)
  if (answer.ok) return { kind: 'done', value: 'replaced' }
  const { kind, message } = answer.error
  // A sentence is all it says, of a key it cannot use and of settings that have moved on alike.
  return kind === 'validation' ? { kind: 'turned_down', message } : { kind: 'failed', message }
}
