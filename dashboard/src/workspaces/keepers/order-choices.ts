/** The order a Keeper goes by, with its models in the order they are called. The other orders are listed on demand. */

import { useId, useRef, useState } from 'react'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { isInUse, type ModelOrder, type ModelSettings } from '../models/model-types'
import { keepsOldWays } from '../models/who-uses-edits'
import { counted, modelWords, say } from '../models/words'
import '../models/models.css'
import './model-parts.css'

/** The order a Keeper is given, or that it has none of its own and goes where the default goes. */
export type OrderChoice = { readonly kind: 'default' } | { readonly kind: 'order'; readonly name: string }

const isDefault = ({ defaultOrder }: ModelSettings, { name }: ModelOrder) => name === defaultOrder

function OrderWords({ settings, order }: { readonly settings: ModelSettings; readonly order: ModelOrder }) {
  const { name, steps } = order
  return html`
    <span className="kp-order-name">${isDefault(settings, order)
      ? say(`기본 순서를 따름 (${name})`, `Follows the default order (${name})`)
      : name}</span>
    <span className="kp-order-models">
      ${steps.length === 0
        ? say('아직 모델이 없습니다.', 'No model yet.')
        : steps.map((step, index) => html`<span key=${index}>${index + 1}. ${resolveCopy(modelWords(step))}</span>`)}
    </span>
  `
}

/** Said in place of an order when there is none to show. */
function noOrderWords(settings: ModelSettings, chosen: OrderChoice | null): string {
  switch (chosen?.kind) {
    case undefined:
      return say('쓰는 순서가 없습니다.', 'It is on no order.')
    case 'default':
      if (keepsOldWays(settings)) return say('설정 파일에 옛 방식으로 적힌 기본 모델을 따릅니다.', 'It follows the default model, which the settings file gives the old way.')
      return say('아직 기본 순서가 없습니다. 모델 화면에서 먼저 정하세요.', 'There is no default order yet. Set one on the Models screen first.')
    case 'order':
      return say(`「${chosen.name}」 순서가 없어졌습니다.`, `The order “${chosen.name}” is gone.`)
  }
}

/** The orders to change to. Those nobody uses are folded away, as on the Models screen. */
function OtherOrders({ id, settings, orders, isDisabled, onPick }: {
  readonly id: string
  readonly settings: ModelSettings
  readonly orders: readonly ModelOrder[]
  readonly isDisabled: boolean
  readonly onPick: (choice: OrderChoice) => void
}) {
  const [all, setAll] = useState(false)
  const used = orders.filter((order) => isInUse(settings, order))
  const folded = orders.filter((order) => !isInUse(settings, order))
  const button = (order: ModelOrder) => html`
    <button
      key=${order.name} type="button" className="kp-order" aria-disabled=${isDisabled}
      onClick=${() => { if (!isDisabled) onPick(isDefault(settings, order) ? { kind: 'default' } : { kind: 'order', name: order.name }) }}
    ><${OrderWords} settings=${settings} order=${order} /></button>
  `
  return html`
    <div id=${id} className="kp-orders" role="group" aria-label=${say('다른 순서', 'Other orders')}>
      ${used.map(button)}
      ${folded.length > 0 && html`
        <button type="button" className="mdl-fold" aria-expanded=${all ? 'true' : 'false'} onClick=${() => setAll(!all)}>
          ${all
            ? say('쓰는 Keeper가 없는 순서 접기', 'Hide the orders nobody uses')
            : say(`쓰는 Keeper가 없는 순서 ${folded.length}개 보기`, `Show ${counted(folded.length, 'order')} nobody uses`)}
        </button>
      `}
      ${all && folded.map(button)}
    </div>
  `
}

export function OrderChoices({ settings, chosen, isDisabled, onChoose }: {
  readonly settings: ModelSettings
  /** `null` when it goes by neither. */
  readonly chosen: OrderChoice | null
  /** Nothing can be picked right now. The orders can still be looked at. */
  readonly isDisabled: boolean
  /** `null` where the order is only shown. */
  readonly onChoose: ((choice: OrderChoice) => void) | null
}) {
  const [isOpen, setIsOpen] = useState(false)
  const opener = useRef<HTMLButtonElement>(null)
  const listId = useId()
  const { orders } = settings
  // The default is one choice and not two: a Keeper that is put on it has no order of its own.
  const current = orders.find((order) => (chosen?.kind === 'order' ? chosen.name === order.name : chosen !== null && isDefault(settings, order)))
  const inOrder = [...orders.filter((order) => isDefault(settings, order)), ...orders.filter((order) => !isDefault(settings, order))]
  const others = inOrder.filter((order) => order !== current)
  return html`
    <div className="kp-order-now" role="group" aria-label=${say('모델 순서', 'Model order')}>
      <p className="kp-order-line">${current ? html`<${OrderWords} settings=${settings} order=${current} />` : noOrderWords(settings, chosen)}</p>
      ${onChoose && others.length > 0 && html`
        <button
          ref=${opener} type="button" className="btn-ghost btn-sm" aria-expanded=${isOpen ? 'true' : 'false'}
          aria-controls=${isOpen ? listId : undefined} onClick=${() => setIsOpen(!isOpen)}
        >${current ? say('다른 순서로 바꾸기', 'Use another order') : say('순서 고르기', 'Choose an order')}</button>
      `}
    </div>
    ${onChoose && isOpen && html`<${OtherOrders}
      id=${listId} settings=${settings} orders=${others} isDisabled=${isDisabled}
      onPick=${(choice: OrderChoice) => {
        onChoose(choice)
        setIsOpen(false)
        // The button that was pressed goes with the list.
        opener.current?.focus()
      }}
    />`}
  `
}
