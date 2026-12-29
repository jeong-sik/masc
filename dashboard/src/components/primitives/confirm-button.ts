/** A button for what cannot be taken back. It says what is lost, and asks once, before it acts. */

import type { ReactNode } from 'react'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { PopoverMenu, type PopoverMenuControls } from './popover-menu'

interface ConfirmButtonProps {
  /** What it does, in a word or two. The yes to the question says the same. */
  readonly children: ReactNode
  /** Its name, which tells the buttons of a list apart. */
  readonly label: string
  /** What is lost, or `null` when nothing is: then it acts at once. */
  readonly question: string | null
  readonly className: string
  readonly testId?: string
  /** It takes no press for now, and keeps the focus. */
  readonly isWaiting?: boolean
  readonly onConfirm: () => void
}

export function ConfirmButton({ children, label, question, className, testId, isWaiting = false, onConfirm }: ConfirmButtonProps) {
  if (question === null) {
    return html`
      <button
        type="button" className=${className} aria-label=${label} aria-disabled=${isWaiting ? 'true' : undefined} data-testid=${testId}
        onKeyDown=${preventRepeatedEnter}
        onClick=${isWaiting ? undefined : onConfirm}
      >${children}</button>
    `
  }
  return html`
    <${PopoverMenu}
      role="dialog" align="right" fitViewport=${true} ariaLabel=${label} popoverClassName="pm-ask"
      triggerLabel=${children} triggerClassName=${className} triggerTestId=${testId} triggerWaits=${isWaiting}
    >${({ close }: PopoverMenuControls) => html`
      <p>${question}</p>
      <div className="pm-ask-acts">
        <button type="button" className="btn-ghost btn-sm" onClick=${close}>${resolveCopy({ ko: '취소', en: 'Cancel' })}</button>
        <button
          type="button" className="btn-primary btn-sm ap-danger-solid" aria-disabled=${isWaiting ? 'true' : undefined}
          onKeyDown=${preventRepeatedEnter}
          onClick=${() => {
            if (isWaiting) return
            close()
            onConfirm()
          }}
        >${children}</button>
      </div>
    `}<//>
  `
}
