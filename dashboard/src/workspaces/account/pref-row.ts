import '../../styles/features/account-prefs.css'
import type { ReactElement, ReactNode } from 'react'
import { html } from '../../lib/html'

/** One preference on one line: its name, then its control. `wide` puts the control under the name. */
export function PrefRow({ name, wide, children }: {
  readonly name: string
  readonly wide?: boolean
  readonly children?: ReactNode
}): ReactElement {
  return html`
    <div className=${`up-row${wide ? ' up-row--wide' : ''}`}>
      <div className="up-row-name">${name}</div>
      <div className="up-row-control">${children}</div>
    </div>
  `
}
