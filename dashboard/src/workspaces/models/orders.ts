/** The orders, the default one first. Those nobody uses are folded away. */

import { useState } from 'react'
import { html } from '../../lib/html'
import { ShellIcon } from '../../shell/icons'
import { isInUse, walksAnOrder, type ModelOrder, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { NewOrder } from './new-order'
import { OrderCard } from './order-card'
import { OrderKeepers } from './order-keepers'
import { ContextCap } from './window-choice'
import { counted, say } from './words'

/** The default order is what most people come for, and the spare one is called last. The rest stay as the file has them. */
function inShownOrder(settings: ModelSettings): readonly ModelOrder[] {
  const rank = (order: ModelOrder) => (order.name === settings.defaultOrder ? 0 : order.name === settings.spareOrder ? 2 : 1)
  return [...settings.orders].sort((a, b) => rank(a) - rank(b))
}

export function Orders() {
  const { shown, editable } = useModels()
  const [adds, setAdds] = useState(shown.orders.length === 0)
  /** Orders made here stay in sight, though no Keeper is on them yet. */
  const [made, setMade] = useState<readonly string[]>([])
  const [all, setAll] = useState(false)
  const orders = inShownOrder(shown)
  const isShown = (order: ModelOrder) => made.includes(order.name) || isInUse(shown, order)
  const folded = orders.filter((order) => !isShown(order))
  const onNone = shown.keepers.filter((keeper) => !walksAnOrder(keeper))
  return html`
    <section className="mdl-orders" aria-labelledby="mdl-orders-title">
      <header className="mdl-section-head">
        <h2 id="mdl-orders-title">${say('순서', 'Order')}</h2>
        <p className="mdl-hint">${say('1번부터 부릅니다. 안 되면 다음으로 넘어갑니다.', 'Number 1 is called first. If it cannot answer, the next one is.')}</p>
        <span className="mdl-gap" />
        <${ContextCap} />
        ${editable && html`
          <button type="button" className="btn-ghost btn-sm" aria-expanded=${adds ? 'true' : 'false'} onClick=${() => setAdds(!adds)}>
            <${ShellIcon} name="plus" size=${13} />${say('새 순서', 'New order')}
          </button>
        `}
      </header>
      ${editable && adds && html`<${NewOrder} onClose=${() => setAdds(false)} onMade=${(name: string) => setMade([...made, name])} />`}
      ${orders.filter(isShown).map((order) => html`<${OrderCard} key=${order.name} order=${order} />`)}
      ${onNone.length > 0 && html`
        <article className="mdl-card" data-testid="models-no-order">
          <header className="mdl-card-head"><h3>${say('순서를 쓰지 않는 Keeper', 'Keepers on no order')}</h3></header>
          <p className="mdl-hint">${say('순서로 옮기면 누가 답하는지 보이고, 여기서 바꿀 수 있습니다.', 'Move them to an order to see who answers them, and to change it here.')}</p>
          <${OrderKeepers} keepers=${onNone} />
        </article>
      `}
      ${folded.length > 0 && html`
        <button type="button" className="mdl-fold" aria-expanded=${all ? 'true' : 'false'} onClick=${() => setAll(!all)}>
          ${all
            ? say('쓰는 Keeper가 없는 순서 접기', 'Hide the orders nobody uses')
            : say(`쓰는 Keeper가 없는 순서 ${folded.length}개 보기`, `Show ${counted(folded.length, 'order')} nobody uses`)}
        </button>
      `}
      ${all && folded.map((order) => html`<${OrderCard} key=${order.name} order=${order} />`)}
    </section>
  `
}
