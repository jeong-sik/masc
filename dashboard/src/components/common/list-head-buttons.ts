/**
 * The buttons of a list pane's head (Tasks, Goals, Board…). A wide screen
 * shows their words. A phone puts them at the end of the search row, where
 * only icons fit; the words become their names.
 */
import type { ReactNode } from 'react'
import { html } from '../../lib/html'
import { ShellIcon } from '../../shell/icons'

export interface CreateButtonFace {
  readonly className: string
  readonly ariaLabel: string | undefined
  readonly content: ReactNode
}

/** The create button: "+ 새 Task" on a wide screen, a round + on a phone.
 *  While the form it opened is open it closes it: "닫기", or ×. */
export function createButtonFace(mobile: boolean, open: boolean, words: string): CreateButtonFace {
  if (!mobile) {
    return { className: 'btn-primary', ariaLabel: undefined, content: open ? '닫기' : `+ ${words}` }
  }
  return {
    className: 'btn-ghost btn-icon',
    ariaLabel: open ? `${words} 닫기` : words,
    content: html`<${ShellIcon} name=${open ? 'x' : 'plus'} size=${20} />`,
  }
}

/** The icon a phone's refresh button shows in place of "새로고침". */
export function refreshIcon(mobile: boolean): ReactNode | undefined {
  return mobile ? html`<${ShellIcon} name="refresh" size=${18} />` : undefined
}
