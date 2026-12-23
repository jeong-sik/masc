/** The steps a turn of a Keeper goes through: those of its order, then those of the spare one. Who is called, the server says. */

import { callAt, orderNamed, type ModelCall, type ModelKeeper, type ModelSettings, type ModelStep } from './model-types'
import { outlookOf, type Outlook } from './standing-words'

/** A call the server names as one of a Keeper's next turn. */
export type Place = NonNullable<ModelKeeper['next']>

export interface WalkedStep {
  readonly order: string
  readonly index: number
  readonly step: ModelStep
  /** It takes less context than the order of the Keeper, so a turn does not go on to it. */
  readonly isNarrow: boolean
}

export function walkOf(settings: ModelSettings, keeper: ModelKeeper): readonly WalkedStep[] {
  const own = typeof keeper.order === 'string' ? orderNamed(settings, keeper.order) : undefined
  if (!own) return []
  const first = own.steps.map((step, index) => ({ order: own.name, index, step, isNarrow: false }))
  const spare = settings.orders.find((order) => order.name === settings.spareOrder && order !== own)
  if (!spare) return first
  return [...first, ...spare.steps.map((step, index) => ({ order: spare.name, index, step, isNarrow: own.spareUnreached.includes(index) }))]
}

export function outlookAt(settings: ModelSettings, place: Place): Outlook {
  const call: ModelCall | undefined = callAt(orderNamed(settings, place.order)?.steps ?? [], place)
  return call ? outlookOf(call) : 'unknown'
}

/** `outside` hangs on a model that no order has. The server names none, nor says whether it is ready. */
export type TurnOutlook = Outlook | 'outside'

/** What comes of the next turn of a Keeper on an order: the best of the calls it makes. `null` when it makes none. */
export function outlookOfTurn(settings: ModelSettings, { next, nextAfter, outsideOrders }: ModelKeeper): TurnOutlook | null {
  const calls = [...(next ? [next] : []), ...nextAfter].map((place) => outlookAt(settings, place))
  if (calls.includes('answers')) return 'answers'
  if (calls.includes('unknown')) return 'unknown'
  if (outsideOrders) return 'outside'
  return calls.length > 0 ? 'retried' : null
}
