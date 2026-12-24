/** The button that shows the orders nobody uses, and puts them away again. */

import { html } from '../../lib/html'
import { counted, say } from './words'

export function UnusedOrders({ count, isOpen, onToggle }: {
  readonly count: number
  readonly isOpen: boolean
  readonly onToggle: () => void
}) {
  return html`
    <button type="button" className="mdl-fold" aria-expanded=${isOpen ? 'true' : 'false'} onClick=${onToggle}>
      ${isOpen
        ? say('쓰는 Keeper가 없는 순서 접기', 'Hide the orders nobody uses')
        : say(`쓰는 Keeper가 없는 순서 ${count}개 보기`, `Show ${counted(count, 'order')} nobody uses`)}
    </button>
  `
}
