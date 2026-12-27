/** The orders, the default one first. Those nobody uses are folded away. */

import { useEffect, useState } from 'react'
import { html } from '../../lib/html'
import { ShellIcon } from '../../shell/icons'
import { usableOffers } from './connect/step-to-ask'
import { goToOrder } from './connect/to-orders'
import { haltOf, inShownOrder, isInUse, orderNamed, walksAnOrder, type ModelOrder, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { NewOrder, type NewOrderUsers } from './new-order'
import { OrderCard } from './order-card'
import { removeUnused } from './order-edits'
import { OrderKeepers } from './order-keepers'
import { useNoteSpot } from './save-note'
import { isOrderFound, isUnassignedFound, sought } from './sought'
import { UnusedOrders } from './unused-orders'
import { ContextCap } from './window-choice'
import { say } from './words'

/** The Keepers on no order, which have no model. */
function KeepersOnNone({ onNewOrder }: { readonly onNewOrder: (keeper: string) => void }) {
  const { shown } = useModels()
  const looks = sought.value
  const without = shown.keepers.filter((keeper) => !walksAnOrder(keeper))
  if (without.length === 0) return null
  return html`
    <article className="mdl-card" hidden=${looks !== null && !isUnassignedFound(looks, shown)} data-unassigned="true" data-testid="models-no-model">
      <header className="mdl-card-head"><h3>${say('모델이 없는 Keeper', 'Keepers without a model')}</h3></header>
      <p className="mdl-hint">${say('순서로 옮기면 응답할 수 있습니다.', 'Move them to an order, and they can answer.')}</p>
      <${OrderKeepers} keepers=${without} jobs=${0} patches=${[]} onNewOrder=${onNewOrder} />
    </article>
  `
}

/**
 * Whether the first order can only be made by hand: there is an account, and nothing says which model of it to begin with.
 * A server of one's own lists its models once it is connected, and the form of a new order is where they are.
 */
const isToBeginByHand = (settings: ModelSettings): boolean =>
  haltOf(settings)?.kind === 'no_model' && settings.services.length > 0 && settings.services.every(({ offers }) => usableOffers(offers).length === 0)

export function Orders() {
  const { stored, shown, mayChange, canChange, change } = useModels()
  const noteSpot = useNoteSpot()
  /** Whom the order is for that is being made. */
  const [adds, setAdds] = useState<NewOrderUsers | null>(() => (isToBeginByHand(stored) ? 'nobody' : null))
  /** The order that was just made. Its card can be below the window, or under the line that says it is saved. */
  const [saved, setSaved] = useState<{ readonly name: string } | null>(null)
  useEffect(() => { if (saved !== null) goToOrder(saved.name) }, [saved])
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
  const looks = sought.value
  const isFound = (order: ModelOrder) =>
    looks === null || isNew(order) || noteSpot === `order ${order.name}` || isOrderFound(looks, shown, [order.name, firstName(order.name)])
  const unused = folded.filter(isFound)
  // Where nothing else has the words, those nobody uses are what was looked for.
  const isOnlyUnused = looks !== null && !orders.some((order) => isShown(order) && isFound(order))
  const isMaking = mayChange && adds !== null
  const addFor = (keeper: string) => setAdds({ keeper })
  const card = (order: ModelOrder) => {
    const first = firstName(order.name)
    const hold = (isHeld: boolean) => {
      if (isHeld && isShown(order)) setKept((before) => [...before, first])
      setHeld((before) => [...before.filter((name) => name !== first), ...(isHeld ? [first] : [])])
    }
    return html`<${OrderCard} key=${`order ${first}`} order=${order} isHidden=${!isFound(order)} onHold=${hold} onNewOrder=${addFor} onRenamed=${(to: string) =>
      setFirstNames(new Map([...firstNames].filter(([, other]) => other !== first)).set(to, first))} />`
  }
  const opens = (users: 'nobody' | 'everybody') => {
    const isOpen = isMaking && adds === users
    return { 'aria-expanded': isOpen, onClick: () => setAdds(isOpen ? null : users) }
  }
  const removeAll = () => {
    const edit = removeUnused(stored, unused.map(({ name }) => name))
    if (edit) change(edit)
  }
  // One list, so that a card which goes from one part of it to the other is still the same card.
  const cards = [
    ...orders.filter(isShown).map(card),
    html`<${KeepersOnNone} key="none" onNewOrder=${addFor} />`,
    unused.length > 0 && !isOnlyUnused && html`<div key="fold" className="mdl-unused">
      <${UnusedOrders} count=${unused.length} isOpen=${all} onToggle=${() => setAll(!all)} />
      ${mayChange && html`<button type="button" className="mdl-quiet" disabled=${!canChange} onClick=${removeAll}>${say(
        `${unused.length}개 모두 삭제`, `Remove ${unused.length === 1 ? 'it' : `all ${unused.length}`}`,
      )}</button>`}
    </div>`,
    ...folded.filter((order) => all || isOnlyUnused || held.includes(firstName(order.name))).map(card),
  ]
  const isNoneFound = looks !== null && !isMaking && !orders.some(isFound) && !isUnassignedFound(looks, shown)
  return html`
    <section className="mdl-orders" hidden=${isNoneFound} aria-labelledby="mdl-orders-title">
      <header className="mdl-section-head">
        <h2 id="mdl-orders-title">${say('모델 순서', 'Model order')}</h2>
        <div className="mdl-section-acts">
          <${ContextCap} />
          ${mayChange && orders.length > 0 && shown.keepers.length > 0 && html`
            <button type="button" className="btn-ghost btn-sm" ...${opens('everybody')}>${say('모든 Keeper의 모델 정하기', 'Set models for all Keepers')}</button>
          `}
          ${mayChange && html`
            <button type="button" className="btn-ghost btn-sm" data-focus-home ...${opens('nobody')}>
              <${ShellIcon} name="plus" size=${13} />${say('새 순서', 'New order')}
            </button>
          `}
        </div>
        <p className="mdl-hint">
          ${say('1번부터 호출합니다. 한도를 다 쓰거나 응답하지 못하면 다음으로 넘어갑니다.', 'Number 1 is called first. When it cannot answer, the next one is.')}
          ${mayChange && orders.length > 1 && shown.keepers.length > 0 && ` ${say('Keeper를 누르거나 끌면 다른 순서로 옮깁니다.', 'Press or drag a Keeper to move it to another order.')}`}
        </p>
      </header>
      ${isMaking && html`<${NewOrder}
        users=${adds} onClose=${() => setAdds(null)} onMade=${(name: string) => setKept([...kept, name])} onSaved=${(name: string) => {
          sought.value = null
          setSaved({ name })
        }}
      />`}
      ${!isMaking && orders.length === 0 && html`<p className="mdl-hint">${say('아직 순서가 없습니다.', 'There are no orders yet.')}</p>`}
      ${cards}
    </section>
  `
}
