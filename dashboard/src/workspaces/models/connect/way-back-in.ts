/** How a person lets an account in again that is here. */

import type { ModelAccount, ModelService } from '../model-types'
import { credentialOf, hasNoProgram } from '../standing-words'

export type WayBackIn =
  | { readonly kind: 'key' }
  | { readonly kind: 'login' }
  /** MASC cannot open its login. The command signs in on the computer the server runs on. */
  | { readonly kind: 'terminal'; readonly command: string }
  /** Its program was given a key outside MASC. Nothing here can sign in to it, or save another key for it. */
  | { readonly kind: 'key_of_program' }
  /** Its program is not there, so nothing can sign in to it. */
  | { readonly kind: 'program' }

export function wayBackIn({ kind }: Pick<ModelService, 'kind'>, account: Pick<ModelAccount, 'enabled' | 'standing' | 'billing' | 'loginCommand'>): WayBackIn {
  if (hasNoProgram(account)) return { kind: 'program' }
  const { billing, loginCommand } = account
  if (credentialOf(kind, billing) === 'key') return { kind: kind === 'CLIENT' ? 'key_of_program' : 'key' }
  return typeof loginCommand === 'string' ? { kind: 'terminal', command: loginCommand } : { kind: 'login' }
}
