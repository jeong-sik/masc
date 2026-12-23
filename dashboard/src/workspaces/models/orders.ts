/** The orders, the default one first. Those nobody uses are folded away. */

import { useState } from 'react'
import { html } from '../../lib/html'
import { isInUse, walksAnOrder, type ModelOrder, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { OrderCard } from './order-card'
import { OrderKeepers } from './order-keepers'
import { counted, say, tokenWords } from './words'

/** The default order is what most people come for, and the spare one is called last. The rest stay as the file has them. */
function inShownOrder(settings: ModelSettings): readonly ModelOrder[] {
  const rank = (order: ModelOrder) => (order.name === settings.defaultOrder ? 0 : order.name === settings.spareOrder ? 2 : 1)
  return [...settings.orders].sort((a, b) => rank(a) - rank(b))
}

function ContextCap() {
  const { contextCap } = useModels().stored
  return html`<span className="mdl-quiet tnum">${typeof contextCap === 'number'
    ? say(`컨텍스트 상한 ${tokenWords(contextCap)}`, `Context limit ${tokenWords(contextCap)}`)
    : say('컨텍스트 상한 없음', 'No context limit')}</span>`
}

export function Orders() {
  const { stored } = useModels()
  const [all, setAll] = useState(false)
  const orders = inShownOrder(stored)
  const folded = orders.filter((order) => !isInUse(stored, order))
  const onNone = stored.keepers.filter((keeper) => !walksAnOrder(keeper))
  const card = (order: ModelOrder) => html`<${OrderCard} key=${order.name} order=${order} />`
  return html`
    <section className="mdl-orders" aria-labelledby="mdl-orders-title">
      <header className="mdl-section-head">
        <h2 id="mdl-orders-title">${say('순서', 'Order')}</h2>
        <p className="mdl-hint">${say('1번부터 부릅니다. 안 되면 다음으로 넘어갑니다.', 'Number 1 is called first. If it cannot answer, the next one is.')}</p>
        <span className="mdl-gap" />
        <${ContextCap} />
      </header>
      ${orders.filter((order) => !folded.includes(order)).map(card)}
      ${onNone.length > 0 && html`
        <article className="mdl-card" data-testid="models-no-order">
          <header className="mdl-card-head"><h3>${say('순서를 쓰지 않는 Keeper', 'Keepers on no order')}</h3></header>
          <${OrderKeepers} keepers=${onNone} jobs=${0} />
        </article>
      `}
      ${folded.length > 0 && html`
        <button type="button" className="mdl-fold" aria-expanded=${all ? 'true' : 'false'} onClick=${() => setAll(!all)}>
          ${all
            ? say('쓰는 Keeper가 없는 순서 접기', 'Hide the orders nobody uses')
            : say(`쓰는 Keeper가 없는 순서 ${folded.length}개 보기`, `Show ${counted(folded.length, 'order')} nobody uses`)}
        </button>
      `}
      ${all && folded.map(card)}
    </section>
  `
}
