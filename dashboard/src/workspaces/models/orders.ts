/** The orders, the default one first. Those nobody uses are folded away. */

import { useState } from 'react'
import { NAV_L2_SEGMENT_COPY } from '../../lib/copy'
import { html } from '../../lib/html'
import { ROUTE } from '../../routes/paths'
import { hasNoModel, isInUse, walksAnOrder, type ModelOrder, type ModelSettings } from './model-types'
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

/** The Keepers on no order: what those that were given a model the old way are changed on, and those that have none. */
function KeepersOnNone() {
  const { stored, onNavigate } = useModels()
  const without = stored.keepers.filter(hasNoModel)
  const outside = stored.keepers.filter((keeper) => !walksAnOrder(keeper) && !hasNoModel(keeper))
  const screen = NAV_L2_SEGMENT_COPY['model-lanes']
  return html`
    ${without.length > 0 && html`
      <article className="mdl-card" data-testid="models-no-model">
        <header className="mdl-card-head"><h3>${say('모델이 없는 Keeper', 'Keepers without a model')}</h3></header>
        <${OrderKeepers} keepers=${without} jobs=${0} />
      </article>
    `}
    ${outside.length > 0 && html`
      <article className="mdl-card" data-testid="models-no-order">
        <header className="mdl-card-head"><h3>${say('순서를 쓰지 않는 Keeper', 'Keepers on no order')}</h3></header>
        <p className="mdl-hint">
          ${say('모델을 순서로 정하지 않았습니다. 지금은 ', 'Their models are not set by an order. For now, change them on the ')}
          <button type="button" className="mdl-link" onClick=${() => onNavigate(ROUTE.runtimeLanes)}>${say(`「${screen.ko}」 화면`, `“${screen.en}” screen`)}</button>${say('에서 바꿉니다.', '.')}
        </p>
        <${OrderKeepers} keepers=${outside} jobs=${0} />
      </article>
    `}
  `
}

export function Orders() {
  const { stored } = useModels()
  const [all, setAll] = useState(false)
  const orders = inShownOrder(stored)
  const folded = orders.filter((order) => !isInUse(stored, order))
  const card = (order: ModelOrder) => html`<${OrderCard} key=${order.name} order=${order} />`
  return html`
    <section className="mdl-orders" aria-labelledby="mdl-orders-title">
      <header className="mdl-section-head">
        <h2 id="mdl-orders-title">${say('순서', 'Order')}</h2>
        <p className="mdl-hint">${say('1번부터 부릅니다. 안 되면 다음으로 넘어갑니다.', 'Number 1 is called first. If it cannot answer, the next one is.')}</p>
        <span className="mdl-gap" />
        <${ContextCap} />
      </header>
      ${orders.length === 0 && html`<p className="mdl-hint">${say('아직 순서가 없습니다.', 'There are no orders yet.')}</p>`}
      ${orders.filter((order) => !folded.includes(order)).map(card)}
      <${KeepersOnNone} />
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
