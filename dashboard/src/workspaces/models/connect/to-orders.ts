/** The way from a new account to the order that calls it. */

import { createContext, useContext } from 'react'
import { html } from '../../../lib/html'
import { isInUse, type ModelSettings } from '../model-types'
import { showEverything } from '../sought'
import { say } from '../words'
import { callersIn, FIRST_ORDER, type Put } from './connect-plan'
import { Press } from './connect-parts'

/** Closes what lies over the orders, and goes to the one of this name. */
export const ToOrders = createContext<(order: string) => void>(goToOrder)

/**
 * The order it was put into, or else one that calls it, before one that is folded away. While none does it is the
 * default one, where a person can put it in. `null` while there are no orders.
 */
export function orderToSee(settings: ModelSettings, account: string, put: Put): string | null {
  const calling = callersIn(settings, account).orders
  const given = put?.kind === 'join' ? put.order : put && FIRST_ORDER
  const inUse = settings.orders.find((order) => calling.includes(order.name) && isInUse(settings, order))?.name
  return calling.find((name) => name === given) ?? inUse ?? calling[0] ?? settings.defaultOrder ?? settings.orders[0]?.name ?? null
}

/**
 * What lay over the order can have been opened from further down, and a form for a new order can stand above it. For one
 * that nobody uses, and that is folded away, it goes to the button that shows it.
 */
export function goToOrder(name: string): void {
  showEverything()
  const card = [...document.querySelectorAll<HTMLElement>('.mdl-orders [data-testid="models-order"]')].find((one) => one.dataset.order === name)
  const at = card?.querySelector('button') ?? document.querySelector<HTMLElement>('.mdl-orders > .mdl-fold')
  at?.focus({ preventScroll: true })
  ;(card ?? at)?.scrollIntoView({ block: 'center' })
}

export function SeeOrders({ order }: { readonly order: string }) {
  const toOrders = useContext(ToOrders)
  return html`<${Press} onPress=${() => toOrders(order)}>${say('순서 보기', 'See the order')}<//>`
}
