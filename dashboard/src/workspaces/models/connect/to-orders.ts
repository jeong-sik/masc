/** The way from a new account to the order that was made with it. */

import { createContext, useContext } from 'react'
import { html } from '../../../lib/html'
import { say } from '../words'
import { Press } from './connect-parts'

/** Closes what lies over the orders. `null` where nothing does. */
export const ToOrders = createContext<(() => void) | null>(null)

/** The order that was made. What lay over it can have been opened from further down, and a form for a new order can stand above it. */
export function goToOrder(): void {
  const card = document.querySelector('.mdl-orders [data-testid="models-order"]')
  card?.querySelector('button')?.focus({ preventScroll: true })
  card?.scrollIntoView({ block: 'center' })
}

export function SeeOrders() {
  const toOrders = useContext(ToOrders)
  return toOrders && html`<${Press} onPress=${toOrders}>${say('순서 보기', 'See the order')}<//>`
}
