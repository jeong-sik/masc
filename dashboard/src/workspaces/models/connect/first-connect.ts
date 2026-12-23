/** What the Models screen is while nothing is connected: the connect window itself, without a window to open. */

import { useEffect, useRef } from 'react'
import { html } from '../../../lib/html'
import { ShellIcon } from '../../../shell/icons'
import { say } from '../words'
import { ConnectPanel, useConnectSession } from './connect-panel'
import { goToOrder, ToOrders } from './to-orders'

function Panel() {
  const session = useConnectSession()
  const search = useRef<HTMLInputElement>(null)
  return html`<${ConnectPanel} session=${session} search=${search} />`
}

export function FirstConnect({ canConnect, onBegin, onClose }: {
  /** `false` for a session that may only look. */
  readonly canConnect: boolean
  /** The person has begun here, so it stays until they close it, though an account is there by now. */
  readonly onBegin: () => void
  /** `null` while there is nothing else to show. */
  readonly onClose: (() => void) | null
}) {
  const goesToOrder = useRef<string | null>(null)
  // What takes its place has the focus first, as after any other way to close it.
  useEffect(() => () => {
    const order = goesToOrder.current
    if (order !== null) queueMicrotask(() => goToOrder(order))
  }, [])
  const showOrder = onClose && ((order: string) => {
    goesToOrder.current = order
    onClose()
  })
  return html`
    <section className="mdl-first-connect" aria-labelledby="mdl-first-title" onClickCapture=${canConnect ? onBegin : undefined}>
      <header className="mdl-card-head">
        <h2 id="mdl-first-title">${onClose ? say('모델 계정 연결', 'Connect a model account') : say('아직 연결한 모델 계정이 없습니다', 'No model account is connected yet')}</h2>
        <span className="mdl-gap" />
        ${onClose && html`<button type="button" className="mdl-close" aria-label=${say('닫기', 'Close')} onClick=${onClose}><${ShellIcon} name="x" size=${14} /></button>`}
      </header>
      <p>${say(
        'Claude Code나 Codex 같은 구독, 또는 API 키를 하나 연결하면 Keeper가 답할 수 있습니다.',
        'Connect a subscription such as Claude Code or Codex, or an API key, and your Keepers can answer.',
      )}</p>
      ${canConnect && html`<${ToOrders.Provider} value=${showOrder}><${Panel} /><//>`}
    </section>
  `
}
