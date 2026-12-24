/** The orders, the default one first. Those nobody uses are folded away. */

import { useState } from 'react'
import { html } from '../../lib/html'
import { ShellIcon } from '../../shell/icons'
import { hasNoModel, isInUse, orderNamed, walksAnOrder, type ModelOrder, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { NewOrder } from './new-order'
import { OrderCard } from './order-card'
import { OrderKeepers } from './order-keepers'
import { OldWays } from './old-ways'
import { useNoteSpot } from './save-note'
import { keepsOldWays } from './who-uses-edits'
import { ContextCap } from './window-choice'
import { counted, say } from './words'

/** The default order is what most people come for, and the spare one is called last. The rest stay as the file has them. */
function inShownOrder(settings: ModelSettings): readonly ModelOrder[] {
  const rank = (order: ModelOrder) => (order.name === settings.defaultOrder ? 0 : order.name === settings.spareOrder ? 2 : 1)
  return [...settings.orders].sort((a, b) => rank(a) - rank(b))
}

/** The Keepers on no order: those without any model, and those that were given one the old way. */
function KeepersOnNone({ onNewOrder }: { readonly onNewOrder: (keeper: string) => void }) {
  const { shown } = useModels()
  const without = shown.keepers.filter(hasNoModel)
  const outside = shown.keepers.filter((keeper) => !walksAnOrder(keeper) && !hasNoModel(keeper))
  return html`
    ${without.length > 0 && html`
      <article className="mdl-card" data-testid="models-no-model">
        <header className="mdl-card-head"><h3>${say('모델이 없는 Keeper', 'Keepers without a model')}</h3></header>
        <p className="mdl-hint">${say('순서로 옮기면 답할 수 있습니다.', 'Move them to an order, and they can answer.')}</p>
        <${OrderKeepers} keepers=${without} jobs=${0} onNewOrder=${onNewOrder} />
      </article>
    `}
    ${outside.length > 0 && html`
      <article className="mdl-card" data-testid="models-no-order">
        <header className="mdl-card-head"><h3>${say('순서를 쓰지 않는 Keeper', 'Keepers on no order')}</h3></header>
        <p className="mdl-hint">${say('순서로 옮기면 누가 답하는지 보이고, 여기서 바꿀 수 있습니다.', 'Move them to an order to see who answers them, and to change it here.')}</p>
        <${OrderKeepers} keepers=${outside} jobs=${0} onNewOrder=${onNewOrder} />
      </article>
    `}
  `
}

/** The form of a new order. It opens by itself where the Keepers wait for a first order, and else when a person asks for it, for one Keeper or for no one in particular. */
type Adding = { readonly by: 'itself' } | { readonly by: 'person'; readonly keeper: string | null }

export function Orders() {
  const { stored, shown, mayChange } = useModels()
  const noteSpot = useNoteSpot()
  const [adds, setAdds] = useState<Adding | null>(stored.orders.length === 0 ? { by: 'itself' } : null)
  /** Orders made here stay in sight, though no Keeper is on them yet. So do those somebody has opened something in. */
  const [kept, setKept] = useState<readonly string[]>([])
  /** Of the folded ones, those that have something open: folding them would throw away what is written there. */
  const [held, setHeld] = useState<readonly string[]>([])
  /** The first name of each order that was renamed here: its card stays the same one, with what is open in it. */
  const [firstNames, setFirstNames] = useState<ReadonlyMap<string, string>>(new Map())
  const [all, setAll] = useState(false)
  const orders = inShownOrder(shown)
  const firstName = (name: string): string => {
    const first = firstNames.get(name)
    return first === undefined || orderNamed(shown, first) ? name : first
  }
  const isNew = ({ name }: ModelOrder) => !orderNamed(stored, name) && !orderNamed(stored, firstName(name))
  // One that is on its way, or has to say that it was not saved, stays in sight too.
  const isShown = (order: ModelOrder) =>
    kept.includes(firstName(order.name)) || isInUse(shown, order) || isNew(order) || noteSpot === `order ${order.name}`
  const folded = orders.filter((order) => !isShown(order))
  // What opened by itself, since there was no order, is not needed any more once there is one, unless the person has begun on it.
  // Keepers that have their models the old way do not wait for one.
  const isMaking = mayChange && adds !== null && (adds.by === 'person' || (stored.orders.length === 0 && !keepsOldWays(stored)))
  const addFor = (keeper: string) => setAdds({ by: 'person', keeper })
  const card = (order: ModelOrder) => {
    const first = firstName(order.name)
    const hold = (isHeld: boolean) => {
      if (isHeld && isShown(order)) setKept((before) => [...before, first])
      setHeld((before) => [...before.filter((name) => name !== first), ...(isHeld ? [first] : [])])
    }
    return html`<${OrderCard} key=${`order ${first}`} order=${order} onHold=${hold} onNewOrder=${addFor} onRenamed=${(to: string) =>
      setFirstNames(new Map([...firstNames].filter(([, other]) => other !== first)).set(to, first))} />`
  }
  // One list, so that a card which goes from one part of it to the other is still the same card.
  const cards = [
    ...orders.filter(isShown).map(card),
    html`<${KeepersOnNone} key="none" onNewOrder=${addFor} />`,
    folded.length > 0 && html`
      <button key="fold" type="button" className="mdl-fold" aria-expanded=${all ? 'true' : 'false'} onClick=${() => setAll(!all)}>
        ${all
          ? say('쓰는 Keeper가 없는 순서 접기', 'Hide the orders nobody uses')
          : say(`쓰는 Keeper가 없는 순서 ${folded.length}개 보기`, `Show ${counted(folded.length, 'order')} nobody uses`)}
      </button>
    `,
    ...folded.filter((order) => all || held.includes(firstName(order.name))).map(card),
  ]
  return html`
    <section className="mdl-orders" aria-labelledby="mdl-orders-title">
      <header className="mdl-section-head">
        <h2 id="mdl-orders-title">${say('순서', 'Order')}</h2>
        <p className="mdl-hint">${say('1번부터 부릅니다. 한도를 다 쓰거나 답하지 못하면 다음으로 넘어갑니다.', 'Number 1 is called first. When its allowance is used up or it cannot answer, the next one is called.')}</p>
        <span className="mdl-gap" />
        <${ContextCap} />
        ${mayChange && html`
          <button type="button" className="btn-ghost btn-sm" data-focus-home aria-expanded=${isMaking ? 'true' : 'false'} onClick=${() => setAdds(isMaking ? null : { by: 'person', keeper: null })}>
            <${ShellIcon} name="plus" size=${13} />${say('새 순서', 'New order')}
          </button>
        `}
      </header>
      ${keepsOldWays(stored) && html`<div className="mdl-note"><div className="mdl-note-text"><${OldWays} /></div></div>`}
      ${isMaking && html`<${NewOrder}
        keeper=${adds.by === 'person' ? adds.keeper : null}
        onBegun=${() => { if (adds.by === 'itself') setAdds({ by: 'person', keeper: null }) }}
        onClose=${() => setAdds(null)} onMade=${(name: string) => setKept([...kept, name])}
      />`}
      ${!isMaking && orders.length === 0 && !keepsOldWays(stored) && html`<p className="mdl-hint">${say('아직 순서가 없습니다.', 'There are no orders yet.')}</p>`}
      ${cards}
    </section>
  `
}
