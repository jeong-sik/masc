/** How a person lets an account in again that is here. */

import type { ModelAccount, ModelService } from '../model-types'

export type WayBackIn =
  | { readonly kind: 'key' }
  | { readonly kind: 'login' }
  /** MASC cannot open its login. The command signs in on the computer the server runs on. */
  | { readonly kind: 'terminal'; readonly command: string }

export function wayBackIn({ kind }: ModelService, { loginCommand }: ModelAccount): WayBackIn {
  if (kind === 'API') return { kind: 'key' }
  return typeof loginCommand === 'string' ? { kind: 'terminal', command: loginCommand } : { kind: 'login' }
}
