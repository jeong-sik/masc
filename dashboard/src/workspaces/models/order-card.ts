/** One order: its steps, and the Keepers that walk it. A Keeper from another card can be dropped on it. */

import { useState, type DragEvent } from 'react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { Answers } from './answers'
import { useAsking } from './asking'
import { Chain } from './chain'
import { dragged, letGo } from './dragging'
import { answersIn, followersOf, isAwaited, keepersOf, orderNamed, type ModelOrder } from './model-types'
import { useModels } from './models-view'
import { OrderKeepers, useMoveKeeper } from './order-keepers'
import { OrderMenu, OrderRemoval, OrderRename } from './order-menu'
import { CardNote } from './save-note'
import { stepState } from './standing-words'
import { OrderWindow } from './window-choice'
import { clockWords, say } from './words'

/** What the server says of an order nobody can answer. While it runs no settings, that is no account's doing. */
function StuckLine({ order }: { readonly order: ModelOrder }) {
  const { stored, now } = useModels()
  const saved = orderNamed(stored, order.name)
  if (!saved || saved.answersNow || saved.steps.length === 0 || !stored.running) return null
  const back = typeof saved.resumesAt === 'number' ? clockWords(saved.resumesAt, now) : null
  const asks = saved.steps.map((step) => stepState(stored, step, now)).find((state) => state.tone === 'bad')
  return html`
    <p className="mdl-stuck">
      ${say('지금은 이 순서로 답할 수 없습니다.', 'Nothing in this order can answer right now.')}
      ${' '}${back ? say(`${back.ko}에 돌아옵니다.`, `Back ${back.en}.`) : asks?.words && `${resolveCopy(asks.words)}.`}
    </p>
  `
}

/**
 * The orders in use whose turns do not go on to the spare one, since a model of it takes less context than such a turn
 * may have used. While a turn goes on to one of them, only the reason of a Keeper says which it goes past.
 */
function SpareLine({ order }: { readonly order: ModelOrder }) {
  const { stored } = useModels()
  if (stored.spareOrder !== order.name) return null
  const left = stored.orders
    .filter(({ name, spareUnreached, goesOnToSpare }) => spareUnreached.length > 0 && !goesOnToSpare && keepersOf(stored, name).length > 0)
    .map(({ name }) => name)
  return left.length > 0 && html`
    <p className="mdl-hint" data-tone="rest">${say(
      `${left.map((name) => `「${name}」`).join(', ')} 순서는 여기로 넘어오지 못합니다. 이 순서의 컨텍스트가 더 좁습니다.`,
      `${left.map((name) => `“${name}”`).join(', ')} cannot go on to this order, which takes less context.`,
    )}</p>
  `
}

export function OrderCard({ order, onRenamed, onHold, onNewOrder }: {
  readonly order: ModelOrder
  readonly onRenamed: (to: string) => void
  /** Something was opened in the card, or closed. */
  readonly onHold: (isHeld: boolean) => void
  readonly onNewOrder: (keeper: string) => void
}) {
  const { shown, mayChange, canChange } = useModels()
  const moveKeeper = useMoveKeeper()
  const [asks, setAsks] = useState<'name' | 'removal' | null>(null)
  const [isOver, setIsOver] = useState(false)
  const asking = useAsking()
  const keepers = keepersOf(shown, order.name)
  const chain = { kind: 'order', name: order.name } as const
  const held = dragged.value
  const takes = canChange && held?.kind === 'keeper' && !keepers.some((keeper) => keeper.name === held.name)
  const ask = (what: 'name' | 'removal') => {
    setAsks(what)
    onHold(true)
  }
  const close = () => {
    setAsks(null)
    onHold(false)
  }
  return html`
    <article
      className="mdl-card" data-testid="models-order" data-order=${order.name} data-drop=${takes && isOver ? 'true' : undefined} data-takes=${takes ? 'true' : undefined}
      onDragOver=${(event: DragEvent) => {
        if (!takes) return
        event.preventDefault()
        event.dataTransfer.dropEffect = 'move'
        if (!isOver) setIsOver(true)
      }}
      onDragLeave=${(event: DragEvent<HTMLElement>) => {
        if (!(event.relatedTarget instanceof Node && event.currentTarget.contains(event.relatedTarget))) setIsOver(false)
      }}
      onDrop=${(event: DragEvent) => {
        setIsOver(false)
        if (!takes) return
        event.preventDefault()
        letGo()
        moveKeeper(held.name, order.name, false)
      }}
    >
      <header className="mdl-card-head">
        ${asks === 'name'
          ? html`<${OrderRename} name=${order.name} onClose=${close} onRenamed=${onRenamed} />`
          : html`
            <div className="mdl-card-title">
              <h3>${order.name}</h3>
              ${shown.defaultOrder === order.name && html`<span className="mdl-mark">${say('따로 정하지 않은 Keeper', 'Default')}</span>`}
              ${shown.spareOrder === order.name && html`<span className="mdl-mark">${say('다른 순서가 막혔을 때', 'When another order fails')}</span>`}
            </div>
            <${OrderWindow} order=${order} />
          `}
        ${mayChange && html`<${OrderMenu} order=${order} asking=${asking} onRename=${() => ask('name')} onRemove=${() => ask('removal')} />`}
      </header>
      ${asks === 'removal' && html`<${OrderRemoval} order=${order} onClose=${close} />`}
      <${Chain}
        chain=${chain} answersNow=${answersIn(shown, order)} isAwaited=${isAwaited(shown, order.name)}
        onOpened=${() => onHold(true)} onClosed=${() => onHold(false)}
      />
      <${Answers} asking=${asking} namesAccount=${true} />
      <${StuckLine} order=${order} />
      <${SpareLine} order=${order} />
      <${CardNote} spot=${`order ${order.name}`} />
      <${OrderKeepers} keepers=${keepers} jobs=${followersOf(shown, order.name).length} onNewOrder=${onNewOrder} />
      ${order.fusionSeats.length > 0 && html`<p className="mdl-hint">${say(
        `Fusion의 ${order.fusionSeats.join(', ')} 자리도 이 순서를 씁니다.`,
        `Fusion also uses it for ${order.fusionSeats.join(', ')}.`,
      )}</p>`}
    </article>
  `
}
