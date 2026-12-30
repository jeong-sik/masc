/** A login while it runs, as the row shows it. */

import { stripAnsi } from '../../../core/setup-login-stream'
import type { LoginInput, SignInEvent } from './sign-in'

/** What was sent last, a line or a key. The server takes the next once this has reached the program. */
export type Sent =
  | { readonly kind: 'none' | 'delivered' }
  | { readonly kind: 'sending'; readonly what: LoginInput['kind'] }
  | { readonly kind: 'not_sent'; readonly why: string }
  | { readonly kind: 'unconfirmed' }

export interface LoginView {
  /** `null` until the server has started it. */
  readonly id: string | null
  readonly page: string | null
  /** What to type on that page. */
  readonly code: string | null
  /** What the program wrote, or its screen as it is now. */
  readonly written: string
  /** The program draws a whole terminal. It may wait for Enter alone. */
  readonly drawsScreen: boolean
  readonly sent: Sent
}

export const STARTING: LoginView = { id: null, page: null, code: null, written: '', drawsScreen: false, sent: { kind: 'none' } }

/** What fits under the row, of a program that writes line after line. */
const LINES_SHOWN = 6

/** More than those lines need, so that what a long login wrote does not pile up. */
const LETTERS_KEPT = 8_000

/** What a person sees of it: all of a screen, and the end of anything else. */
export function shownOf({ written, drawsScreen }: LoginView): string {
  const text = stripAnsi(written)
  return drawsScreen ? text : text.split(/\r?\n/).filter((line) => line.trim() !== '').slice(-LINES_SHOWN).join('\n')
}

/**
 * Whether the program can be sent a line. The server takes one from the start, and never says that the program waits
 * for one. A program that has shown nothing yet has asked for nothing. A login that gave a code goes on at its page,
 * and only one that draws a terminal can still ask for a key.
 */
export function takesLine(login: LoginView): boolean {
  const { id, page, code, drawsScreen } = login
  return id !== null && (drawsScreen || (code === null && (page !== null || shownOf(login) !== '')))
}

export function afterEvent(login: LoginView, event: SignInEvent): LoginView {
  switch (event.kind) {
    case 'started':
      return { ...login, id: event.id }
    case 'page':
      return { ...login, page: event.url }
    case 'code':
      return { ...login, code: event.code }
    // It comes in pieces that end anywhere, so the lines are made out when it is shown.
    case 'output':
      return { ...login, written: (login.written + event.text).slice(-LETTERS_KEPT) }
    case 'screen':
      return { ...login, written: event.text, drawsScreen: true }
    case 'delivered':
      return { ...login, sent: { kind: 'delivered' } }
  }
}
