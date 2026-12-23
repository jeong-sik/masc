/** What a row of the connect window is doing, and what came of the last press. */

import type { NotSaved } from '../save-line'
import type { StepAnswer } from './check-steps'
import type { Connected, Connecting } from './connect-account'
import type { CallPlan, Put } from './connect-plan'
import type { ConnectRefusal } from './connect-refusals'
import type { FirstModel } from './connections-read'
import type { LoginView } from './login-view'

/** The model an account was asked for, and what came of that. */
export interface Heard {
  readonly model: string
  readonly answer: StepAnswer
}

/** Whether the account answers, asked once when it has been connected and again when a person presses for it. */
export type Check =
  | { readonly kind: 'asking' }
  /** There is no model to ask it for yet. */
  | { readonly kind: 'nothing' }
  /** `heard` is `null` when no answer came: the stream ended early, or there was no way to ask. */
  | { readonly kind: 'over'; readonly heard: Heard | null }

/** The account a row has in hand. */
export interface RowAccount {
  readonly name: string
  /** What the server said of connecting it here. `null` for one that was here before. */
  readonly connected: Connected | null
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
  | Exclude<NotSaved, { readonly kind: 'refused' }>

/** What the last press came to, where the account itself does not show it. */
export type RowOutcome =
  | { readonly kind: 'undone'; readonly act: Act; readonly why: Undone }
  /** No answer came, and the settings do not tell whether it was done. The account is asked then. */
  | { readonly kind: 'unheard'; readonly act: 'sign_in' | 'replace_key' }
  | { readonly kind: 'taken_back'; readonly warnings: readonly string[] }

export interface RowState {
  readonly phase: Phase
  readonly account: RowAccount | null
  readonly outcome: RowOutcome | null
}

export interface ToConnect {
  readonly connecting: Connecting
  readonly plan: CallPlan
  readonly first: FirstModel | null
}

export const IDLE: RowState = { phase: { kind: 'idle' }, account: null, outcome: null }

/** What the form of a row goes by. While the row has an account in hand, what is going on is about that, and is said with it. */
export const ofForm = (state: RowState): RowState => (state.account ? IDLE : state)
