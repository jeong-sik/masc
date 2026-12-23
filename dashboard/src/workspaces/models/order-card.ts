/** One order: its steps, and the Keepers that walk it. */

import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { Chain } from './chain'
import { answersIn, followersOf, isAwaited, keepersOf, orderNamed, type ModelOrder } from './model-types'
import { useModels } from './models-view'
import { OrderKeepers } from './order-keepers'
import { stepState } from './standing-words'
import { clockWords, say, tokenWords } from './words'

/** What the server says of an order nobody can answer. `null` while somebody can, or while it has not answered yet. */
function StuckLine({ order }: { readonly order: ModelOrder }) {
  const { stored, now } = useModels()
  if (order.answersNow || order.steps.length === 0) return null
  const back = typeof order.resumesAt === 'number' ? clockWords(order.resumesAt, now) : null
  const asks = order.steps.map((step) => stepState(stored, step, now)).find((state) => state.tone === 'bad')
  return html`
    <p className="mdl-stuck">
      ${say('지금은 이 순서로 답할 수 없습니다.', 'Nothing in this order can answer right now.')}
      ${' '}${back ? say(`${back.ko}에 돌아옵니다.`, `Back ${back.en}.`) : asks?.words && `${resolveCopy(asks.words)}.`}
    </p>
  `
}

/**
 * The orders in use that the spare one is no help to: a turn does not go on to a
 * model that takes less context than it may have used. While another step can take
 * the turn, nothing is lost, and only the reason of a Keeper says so.
 */
function SpareLine({ order }: { readonly order: ModelOrder }) {
  const { stored } = useModels()
  const spare = stored.spareOrder === order.name ? orderNamed(stored, order.name) : undefined
  if (!spare) return null
  const canTake = (unreached: readonly number[]) =>
    spare.steps.some((step, index) => !unreached.includes(index) && !step.refusal && step.calls.some((call) => call.enabled))
  const left = stored.orders
    .filter(({ name, spareUnreached }) => spareUnreached.length > 0 && !canTake(spareUnreached) && keepersOf(stored, name).length > 0)
    .map(({ name }) => name)
  return left.length > 0 && html`
    <p className="mdl-hint" data-tone="rest">${say(
      `${left.map((name) => `「${name}」`).join(', ')} 순서는 여기로 넘어오지 못합니다. 이 순서의 컨텍스트가 더 좁습니다.`,
      `${left.map((name) => `“${name}”`).join(', ')} cannot go on to this order, which takes less context.`,
    )}</p>
  `
}

export function OrderCard({ order }: { readonly order: ModelOrder }) {
  const { stored } = useModels()
  const keepers = keepersOf(stored, order.name)
  return html`
    <article className="mdl-card" data-testid="models-order">
      <header className="mdl-card-head">
        <div className="mdl-card-title">
          <h3>${order.name}</h3>
          ${stored.defaultOrder === order.name && html`<span className="mdl-mark">${say('따로 정하지 않은 Keeper', 'Default')}</span>`}
          ${stored.spareOrder === order.name && html`<span className="mdl-mark">${say('다른 순서가 막혔을 때', 'When another order fails')}</span>`}
        </div>
        ${typeof order.window === 'number' && html`<span className="mdl-quiet tnum">${say(`컨텍스트 ${tokenWords(order.window)}`, `Context ${tokenWords(order.window)}`)}</span>`}
      </header>
      <${Chain} chain=${{ kind: 'order', name: order.name }} answersNow=${answersIn(stored, order)} isAwaited=${isAwaited(stored, order.name)} />
      <${StuckLine} order=${order} />
      <${SpareLine} order=${order} />
      <${OrderKeepers} keepers=${keepers} jobs=${followersOf(stored, order.name).length} />
      ${order.fusionSeats.length > 0 && html`<p className="mdl-hint">${say(
        `Fusion의 ${order.fusionSeats.join(', ')} 자리도 이 순서를 씁니다.`,
        `Fusion also uses it for ${order.fusionSeats.join(', ')}.`,
      )}</p>`}
    </article>
  `
}
