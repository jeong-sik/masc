/** One order: its steps, and the Keepers that walk it. A Keeper from another card can be dropped on it. */

import { useState, type DragEvent } from 'react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { Chain } from './chain'
import { chainTarget } from './chain-edits'
import { dragged, letGo } from './dragging'
import { EntryNote } from './entry-note'
import { followersOf, keepersOf, orderNamed, type ModelOrder } from './model-types'
import { isUsable, restingOn, useModels } from './models-view'
import { OrderKeepers, moveKeeper } from './order-keepers'
import { OrderMenu, OrderRemoval, OrderRename } from './order-menu'
import { stepState, toneOf } from './standing-words'
import { OrderWindow } from './window-choice'
import { accountName, clockWords, say } from './words'

/**
 * The account a turn ends at while others behind it are ready: it needs a key and has none, and the turn does not go
 * past it. `null` when nobody in the order is ready.
 */
function stoppedAt({ steps }: ModelOrder): string | null {
  const calls = steps.flatMap((step) => (step.refusal ? [] : step.calls))
  if (!calls.some((call) => toneOf(call.enabled, call.standing) === 'ok')) return null
  return calls.find((call) => call.enabled && call.standing?.cause === 'KEY_MISSING')?.account ?? null
}

/** What the server says of an order nobody can answer. `null` while somebody can, or while it has not answered yet. */
function StuckLine({ order }: { readonly order: ModelOrder }) {
  const { stored, now } = useModels()
  const saved = orderNamed(stored, order.name)
  if (!saved || saved.answersNow || saved.steps.length === 0) return null
  const back = typeof saved.resumesAt === 'number' ? clockWords(saved.resumesAt, now) : null
  const at = stoppedAt(saved)
  const stop = at === null ? null : accountName(stored, at)
  const asks = saved.steps.map((step) => stepState(stored, step, now)).find((state) => state.tone === 'bad')
  return html`
    <p className="mdl-stuck">
      ${say('지금은 이 순서로 답할 수 없습니다.', 'Nothing in this order can answer right now.')}
      ${' '}${back
        ? say(`${back.ko}에 돌아옵니다.`, `Back ${back.en}.`)
        : stop !== null
          ? say(`${stop.ko} 계정에 API 키가 없어 거기서 멈춥니다. 키를 넣거나 계정을 끄세요.`, `A turn stops at the ${stop.en}, which has no API key. Add one, or turn the account off.`)
          : asks?.words && `${resolveCopy(asks.words)}.`}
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

export function OrderCard({ order, onRenamed }: { readonly order: ModelOrder; readonly onRenamed: (to: string) => void }) {
  const view = useModels()
  const { shown, entries } = view
  const editable = view.editable && isUsable(view, order.name)
  const [asks, setAsks] = useState<'name' | 'removal' | null>(null)
  const [isOver, setIsOver] = useState(false)
  const keepers = keepersOf(shown, order.name)
  const chain = { kind: 'order', name: order.name } as const
  const notes = [...restingOn(entries, chainTarget(chain)), ...restingOn(entries, { kind: 'order_name', order: order.name })]
  const held = dragged.value
  const takes = editable && held?.kind === 'keeper' && !keepers.some((keeper) => keeper.name === held.name)
  const close = () => setAsks(null)
  return html`
    <article
      className="mdl-card" data-testid="models-order" data-drop=${takes && isOver ? 'true' : undefined} data-takes=${takes ? 'true' : undefined}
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
        ${editable && html`<${OrderMenu} order=${order} onRename=${() => setAsks('name')} onRemove=${() => setAsks('removal')} />`}
      </header>
      ${asks === 'removal' && html`<${OrderRemoval} order=${order} onClose=${close} />`}
      <${Chain} chain=${chain} answersNow=${order.answersNow} isAwaited=${keepers.length > 0} />
      <${StuckLine} order=${order} />
      <${SpareLine} order=${order} />
      ${notes.map((entry) => html`<${EntryNote} key=${entry.id} entry=${entry} />`)}
      <${OrderKeepers} keepers=${keepers} jobs=${followersOf(shown, order.name).length} />
      ${order.fusionSeats.length > 0 && html`<p className="mdl-hint">${say(
        `Fusion의 ${order.fusionSeats.join(', ')} 자리도 이 순서를 씁니다.`,
        `Fusion also uses it for ${order.fusionSeats.join(', ')}.`,
      )}</p>`}
    </article>
  `
}
