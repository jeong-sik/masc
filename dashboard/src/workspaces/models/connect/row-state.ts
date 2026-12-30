/** What a row of the connect window is doing, and what came of the last press. */

import type { BilingualCopy } from '../../../lib/copy'
import type { Lost } from '../only-steps'
import type { NotSaved } from '../save-line'
import type { StepAnswer } from './check-steps'
import type { Connected, Connecting } from './connect-account'
import type { CallPlan, Put } from './connect-plan'
import type { ConnectRefusal } from './connect-refusals'
import type { FirstModel } from './connections-read'
import type { SelectedAccount } from './the-account-shown'
import type { LoginView } from './login-view'

/** The model an account was asked for, and what came of that. */
export interface Heard {
  readonly selected: SelectedAccount
  readonly model: string
  readonly answer: StepAnswer
}

/** Whether the account answers, asked once when it has been connected and again when a person presses for it. */
export type Check = (
  | { readonly kind: 'asking' }
  /** There is no model to ask it for yet. */
  | { readonly kind: 'nothing' }
  | { readonly kind: 'over'; readonly heard: Heard; readonly revision: string }
  /** It was not asked. `message` is empty when the server gave no reason. */
  | { readonly kind: 'unasked'; readonly message: string }
  /** It was asked, or may have been, and no answer came to this page. */
  | { readonly kind: 'cut' }
) & { readonly revision?: string }

/** The account a row has in hand. */
export interface RowAccount {
  readonly name: string
  /** The saved connection or a person accepting a candidate after a lost reply. */
  readonly connected: Connected | { readonly kind: 'confirmed_by_user' } | null
  readonly put: Put
  /** What it is asked for while nothing calls it. */
  readonly first: FirstModel | null
  readonly check: Check
}

export type Act = 'connect' | 'sign_in' | 'place' | 'replace_key' | 'take_back'

export type Phase =
  | { readonly kind: 'idle' }
  | { readonly kind: 'busy'; readonly act: Exclude<Act, 'sign_in'> }
  | { readonly kind: 'signing_in'; readonly login: LoginView }

/** Why something was not done. */
export type Undone =
  | { readonly kind: 'refused'; readonly refusals: readonly ConnectRefusal[] }
  /** What it was for has changed so much that it can no longer be done. `says` is what happened. */
  | { readonly kind: 'gone'; readonly says: BilingualCopy | null }
  | Exclude<NotSaved, { readonly kind: 'refused' | 'gone' }>

export type KeyResult = 'accepted' | 'rejected' | 'unconfirmed'

/** What the last press came to, where the account itself does not show it. */
export type RowOutcome =
  /** `lost` are the steps the server says would go with the account, where a person has not agreed to just those. */
  | { readonly kind: 'undone'; readonly act: Act; readonly why: Undone; readonly lost?: Lost }
  | { readonly kind: 'key_warning'; readonly changed: boolean; readonly durabilityUnconfirmed: boolean; readonly lockReleaseUnconfirmed: boolean }
  /** No answer came, and the settings do not tell whether it was done. */
  | { readonly kind: 'unheard'; readonly act: 'sign_in' | 'sign_in_again' | 'replace_key' | 'connect' | 'take_back' }
  /** No answer came to a connection, and this account is new since. Only the person can say whether it is theirs. */
  | { readonly kind: 'perhaps'; readonly account: string; readonly selected: SelectedAccount; readonly put: Put; readonly first: FirstModel | null }
  | { readonly kind: 'taken_back'; readonly warnings: readonly BilingualCopy[] }

/** What stays of an outcome once its row has moved on: only what the person is asked. */
export const questionOf = (outcome: RowOutcome | null): RowOutcome | null => (outcome?.kind === 'perhaps' ? outcome : null)

export interface RowState {
  readonly phase: Phase
  readonly account: RowAccount | null
  readonly outcome: RowOutcome | null
  /** A login that was done, and has connected no account yet. The next try goes on from there. */
  readonly finishedLogin: string | null
}

export interface ToConnect {
  readonly connecting: Connecting
  readonly plan: CallPlan
  readonly first: FirstModel | null
}

export const IDLE: RowState = { phase: { kind: 'idle' }, account: null, outcome: null, finishedLogin: null }

/** What the form of a row goes by. While the row has an account in hand, what is going on is about that, and is said with it. */
export const ofForm = (state: RowState): RowState => (state.account ? IDLE : state)
