/** A login while it runs, as the row shows it. */

import type { SignInEvent } from './sign-in'

export interface LoginView {
  /** `null` until the server has started it. */
  readonly id: string | null
  readonly page: string | null
  readonly code: string | null
  /** The end of what the program shows. */
  readonly shown: string
  /** It takes a line now. */
  readonly asks: boolean
  /** Why the last line did not reach it. */
  readonly unsent: string | null
}

export const STARTING: LoginView = { id: null, page: null, code: null, shown: '', asks: false, unsent: null }

/** What fits under the row, of a program that draws a whole terminal. */
const LINES_SHOWN = 6

const lastLines = (text: string): string => text.split('\n').filter((line) => line.trim() !== '').slice(-LINES_SHOWN).join('\n')

export function afterEvent(login: LoginView, event: SignInEvent): LoginView {
  switch (event.kind) {
    case 'started':
      return { ...login, id: event.id }
    case 'page':
      return { ...login, page: event.url }
    case 'code':
      return { ...login, code: event.code }
    case 'text':
      return { ...login, shown: lastLines(event.whole ? event.text : login.shown + event.text) }
    case 'asks':
      return { ...login, asks: true, unsent: null }
  }
}
