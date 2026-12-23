/** The way from a new account to the order that was made with it. */

import { createContext, useContext } from 'react'
import { html } from '../../../lib/html'
import { say } from '../words'
import { Press } from './connect-parts'

/** Closes what lies over the orders. `null` where nothing does. */
export const ToOrders = createContext<(() => void) | null>(null)

export function SeeOrders() {
  const toOrders = useContext(ToOrders)
  return toOrders && html`<${Press} onPress=${toOrders}>${say('순서 보기', 'See the order')}<//>`
}
