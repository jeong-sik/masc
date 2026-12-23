/** The orders a Keeper can go by, each with its models in the order they are called. */

import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import type { ModelOrder, ModelSettings } from '../models/model-types'
import { modelWords, say } from '../models/words'
import './model-parts.css'

/** The order a Keeper is given, or that it has none of its own and goes where the default goes. */
export type OrderChoice = { readonly kind: 'default' } | { readonly kind: 'order'; readonly name: string }

function Models({ steps }: Pick<ModelOrder, 'steps'>) {
  return html`
    <span className="kp-order-models">
      ${steps.length === 0
        ? say('아직 모델이 없습니다.', 'No model yet.')
        : steps.map((step, index) => html`<span key=${index}>${index + 1}. ${resolveCopy(modelWords(step))}</span>`)}
    </span>
  `
}

export function OrderChoices({ settings, chosen, isDisabled, onChoose }: {
  readonly settings: ModelSettings
  /** `null` when it goes by neither. */
  readonly chosen: OrderChoice | null
  readonly isDisabled: boolean
  readonly onChoose: (choice: OrderChoice) => void
}) {
  const { orders, defaultOrder } = settings
  const isDefault = ({ name }: ModelOrder) => name === defaultOrder
  // The default is one choice and not two: a Keeper that is put on it has no order of its own.
  const inOrder = [...orders.filter(isDefault), ...orders.filter((order) => !isDefault(order))]
  return html`
    <div className="kp-orders" role="group" aria-label=${say('모델 순서', 'Model order')}>
      ${inOrder.map((order) => {
        const choice: OrderChoice = isDefault(order) ? { kind: 'default' } : { kind: 'order', name: order.name }
        const isChosen = chosen?.kind === 'order' ? chosen.name === order.name : chosen !== null && isDefault(order)
        return html`
          <button
            key=${order.name} type="button" className="kp-order" aria-pressed=${isChosen ? 'true' : 'false'} aria-disabled=${isDisabled}
            onClick=${() => { if (!isDisabled && !isChosen) onChoose(choice) }}
          >
            <span className="kp-order-name">${isDefault(order)
              ? say(`기본 순서를 따름 (${order.name})`, `Follow the default order (${order.name})`)
              : order.name}</span>
            <${Models} steps=${order.steps} />
          </button>
        `
      })}
    </div>
  `
}
