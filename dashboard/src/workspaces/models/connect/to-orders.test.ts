import { expect, it } from 'vitest'
import { makeAccount, makeKeeper, makeOrder, makeService, makeSettings, makeStep } from '../../../test-support/model-settings'
import type { ModelSettings } from '../model-types'
import type { Put } from './connect-plan'
import { orderToSee } from './to-orders'

const mine = makeStep('glm', 'glm', { calls: [{ account: 'g', enabled: true, standing: null }] })
const other = makeStep('codex', 'sol', { calls: [{ account: 'c', enabled: true, standing: null }] })
/** `spare` is an order that nobody uses, and that is folded away. The default one is `main`. */
const withOrders = (calling: readonly string[], over: Partial<ModelSettings> = {}): ModelSettings => makeSettings({
  defaultOrder: 'main',
  services: [makeService('glm', [makeAccount('g', 0)]), makeService('codex', [makeAccount('c', 0)])],
  orders: ['spare', 'main', 'deep'].map((name) => makeOrder(name, calling.includes(name) ? [other, mine] : [other])),
  keepers: [makeKeeper('writer', 'deep')],
  ...over,
})
const intoDeep: Put = { kind: 'join', order: 'deep', first: { model: 'glm', effort: null }, beside: [] }
const intoFirst: Put = { kind: 'begin', first: { model: 'glm', effort: null }, beside: [] }

it.each<[string, ModelSettings, Put, string | null]>([
  ['the one it was put into, before others that call it', withOrders(['main', 'deep']), intoDeep, 'deep'],
  ['the first order there is, when it was made with it', withOrders(['main', 'deep']), intoFirst, 'main'],
  ['one that calls it, once a person has taken it out of there', withOrders(['main']), intoDeep, 'main'],
  ['one somebody uses, before one that is folded away', withOrders(['spare', 'deep']), null, 'deep'],
  ['one that is folded away, when no other calls it', withOrders(['spare']), null, 'spare'],
  ['the default one, while none calls it', withOrders([]), null, 'main'],
  ['the first in the list, when there is no default one either', withOrders([], { defaultOrder: null }), null, 'spare'],
  ['none, while there are no orders', withOrders([], { defaultOrder: null, orders: [] }), null, null],
])('leads from a new account to %s', (_, settings, put, order) => {
  expect(orderToSee(settings, 'g', put)).toBe(order)
})
