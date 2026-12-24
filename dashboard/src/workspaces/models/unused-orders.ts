/** The orders nobody uses, folded away where an order is chosen, with the button that shows them. */

import { html } from '../../lib/html'
import { isInUse, type ModelOrder, type ModelSettings } from './model-types'
import { counted, say } from './words'

/** Which of the orders to choose from are folded away. When nobody uses any of them, they are all there is to choose. */
export function foldedOrders(settings: ModelSettings, orders: readonly ModelOrder[]): {
  readonly inSight: readonly ModelOrder[]
  readonly folded: readonly ModelOrder[]
} {
  const inSight = orders.filter((order) => isInUse(settings, order))
  return inSight.length === 0 ? { inSight: orders, folded: [] } : { inSight, folded: orders.filter((order) => !inSight.includes(order)) }
}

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
