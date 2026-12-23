/** The window that connects an account. It stays open after one is connected, so another can follow. */

import { useEffect, useId, useRef } from 'react'
import { DialogOverlay } from '../../../components/common/dialog'
import { html } from '../../../lib/html'
import { ShellIcon } from '../../../shell/icons'
import { Blocked } from '../blocked'
import { useModels } from '../models-view'
import { say } from '../words'
import { ConnectPanel, useConnectSession } from './connect-panel'
import { outcomeWords, Press } from './connect-parts'
import { serviceRow } from './connect-session'
import { closeConnect, connectMissed, connectOpening, dismissMissed } from './opening'

function OpenWindow({ service }: { readonly service: string | null }) {
  const session = useConnectSession(service === null ? null : serviceRow({ service }))
  const search = useRef<HTMLInputElement>(null)
  const titleId = useId()
  // Leaving the screen closes it, so it does not wait there for the next visit.
  useEffect(() => closeConnect, [])
  // On a touch screen the focus would raise the keyboard over the list.
  const initialFocus = matchMedia('(pointer: fine)').matches ? search : undefined
  return html`
    <${DialogOverlay} labelledBy=${titleId} overlayClass="mdl-overlay" panelClass="mdl-dialog mdl-connect-window" initialFocusRef=${initialFocus} onClose=${closeConnect}>
      <header className="mdl-card-head">
        <h2 id=${titleId}>${say('계정 연결', 'Connect an account')}</h2>
        <span className="mdl-gap" />
        <button type="button" className="mdl-close" aria-label=${say('닫기', 'Close')} onClick=${closeConnect}><${ShellIcon} name="x" size=${14} /></button>
      </header>
      <${Blocked} />
      <${ConnectPanel} session=${session} search=${search} />
    <//>
  `
}

export function ConnectWindow() {
  const opening = connectOpening.value
  return opening && html`<${OpenWindow} service=${opening.service} />`
}

/** What came to nothing after the window was closed, said on the screen it was over. */
export function ConnectNote() {
  const { stored } = useModels()
  const missed = connectMissed.value
  return missed && html`
    <div className="mdl-note" role="alert">
      <div className="mdl-note-text"><p>${missed.service !== null && html`<b>${missed.service}</b>${' '}`}${outcomeWords(missed.outcome, stored)}</p></div>
      <div className="mdl-note-acts"><${Press} onPress=${dismissMissed}>${say('닫기', 'Close')}<//></div>
    </div>
  `
}
