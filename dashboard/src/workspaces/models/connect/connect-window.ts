/** The window that connects an account. It stays open after one is connected, so another can follow. */

import { useEffect, useId, useRef } from 'react'
import { DialogOverlay } from '../../../components/common/dialog'
import { html } from '../../../lib/html'
import { ShellIcon } from '../../../shell/icons'
import { Blocked } from '../blocked'
import { useModels } from '../models-view'
import { say } from '../words'
import { ConnectPanel, useConnectSession } from './connect-panel'
import { isFocusLost, outcomeWords, Press } from './connect-parts'
import { serviceRow } from './connect-session'
import { closeConnect, connectMissed, connectOpening, dismissMissed, type Opening } from './opening'
import { goToOrder, ToOrders } from './to-orders'

/** The focus goes back to what the window was opened by. Once an account is let in again, the button that asked for that is gone. */
export function focusHome(): void {
  const home = document.querySelector<HTMLElement>('.mdl-head [data-focus-home]')
  if (home && isFocusLost(home)) home.focus({ preventScroll: true })
}

function OpenWindow({ service, account }: Opening) {
  const session = useConnectSession(service === null ? null : serviceRow({ service }), account)
  const search = useRef<HTMLInputElement>(null)
  const titleId = useId()
  const goesToOrder = useRef<string | null>(null)
  // Leaving the screen closes it, so it does not wait there for the next visit.
  useEffect(() => () => {
    closeConnect()
    // The dialog has to be done with the focus first.
    queueMicrotask(() => (goesToOrder.current === null ? focusHome() : goToOrder(goesToOrder.current)))
  }, [])
  const showOrder = (order: string) => {
    goesToOrder.current = order
    closeConnect()
  }
  // On a touch screen the focus would raise the keyboard over the list.
  const initialFocus = matchMedia('(pointer: fine)').matches ? search : undefined
  return html`
    <${DialogOverlay} labelledBy=${titleId} overlayClass="mdl-overlay" panelClass="mdl-dialog mdl-connect-window" initialFocusRef=${initialFocus} onClose=${closeConnect}>
      <header className="mdl-card-head">
        <h2 id=${titleId}>${say('모델 계정 연결', 'Connect a model account')}</h2>
        <span className="mdl-gap" />
        <button type="button" className="mdl-close" aria-label=${say('닫기', 'Close')} onClick=${closeConnect}><${ShellIcon} name="x" size=${14} /></button>
      </header>
      <${Blocked} onReadIn=${() => { void session.lookAgain() }} />
      <${ToOrders.Provider} value=${showOrder}><${ConnectPanel} session=${session} search=${search} /><//>
    <//>
  `
}

export function ConnectWindow() {
  const opening = connectOpening.value
  return opening && html`<${OpenWindow} ...${opening} />`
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
