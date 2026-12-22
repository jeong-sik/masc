/** Makes an order: press the models in the order they are called, and save. The name is filled in from the first one. */

import { useId, useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import type { NewOrderForm } from './edit'
import { useOpener } from './inline-field'
import { orderNamed, type ModelSettings } from './model-types'
import { modelsLine } from './models-read'
import { useModels } from './models-view'
import { newOrder } from './order-edits'
import type { StepDraft } from './step-draft'
import { StepEditor } from './step-editor'
import { counted, say } from './words'

/** A name no order has: the model's own, or that with a number. */
function freeName(settings: ModelSettings, model: string): string {
  const name = model.split('/').at(-1) ?? model
  if (!orderNamed(settings, name)) return name
  let nth = 2
  while (orderNamed(settings, `${name}-${nth}`)) nth += 1
  return `${name}-${nth}`
}

export function NewOrder({ taken, onClose, onMade }: {
  /** What was written before the name turned out to be taken. */
  readonly taken?: NewOrderForm
  readonly onClose: () => void
  readonly onMade: (name: string) => void
}) {
  const { shown } = useModels()
  const giveBack = useOpener()
  const close = () => {
    onClose()
    giveBack()
  }
  const [typed, setTyped] = useState(taken?.name ?? '')
  // The first order there is has nobody else to serve.
  const [everybody, setEverybody] = useState(taken?.everybody ?? shown.orders.length === 0)
  const nameId = useId()
  const name = typed.trim()
  const isTaken = name !== '' && (name === taken?.name || orderNamed(shown, name) !== undefined)
  const count = shown.keepers.length
  return html`
    <article className="mdl-card" data-testid="models-new-order">
      <${StepEditor}
        label=${say('새 순서', 'New order')}
        first=${taken?.drafts ?? []}
        many=${true}
        use="order"
        isReady=${!isTaken}
        reach=${(at: number) => (!everybody
          ? say('저장한 뒤 Keeper를 끌어서 넣습니다. 지금 답하는 모델은 그대로입니다.', 'Drag Keepers onto it once it is saved. What answers now stays the same.')
          : at === 0
            ? say(`Keeper ${count}명이 이 모델을 먼저 부릅니다.`, `Called first for ${counted(count, 'Keeper')}.`)
            : say(`Keeper ${count}명이 앞의 모델이 안 될 때 이 모델을 부릅니다.`, `Called for ${counted(count, 'Keeper')} when the ones before it fail.`))}
        saveLabel=${say('만들기', 'Make it')}
        head=${html`
          <div className="mdl-new-name">
            <label htmlFor=${nameId}>${say('새 순서', 'New order')}</label>
            <input
              id=${nameId} className="ap-input" type="text" autoComplete="off" autoFocus=${taken !== undefined} value=${typed}
              placeholder=${say('이름 (비우면 첫 모델 이름)', 'Name (left empty: the first model)')}
              aria-invalid=${isTaken ? 'true' : undefined}
              onChange=${(event: SyntheticEvent<HTMLInputElement>) => setTyped(event.currentTarget.value)}
            />
            ${isTaken && html`<span className="ap-field-error" role="alert">${say('이미 있는 이름입니다.', 'There is already an order with this name.')}</span>`}
          </div>
        `}
        foot=${count > 0 && html`
          <label className="mdl-check">
            <input type="checkbox" checked=${everybody} onChange=${(event: SyntheticEvent<HTMLInputElement>) => setEverybody(event.currentTarget.checked)} />
            ${say(`모든 Keeper ${count}명이 이 순서를 씁니다`, `Use it for ${count === 1 ? 'your Keeper' : `all ${count} Keepers`}`)}
          </label>
        `}
        onClose=${close}
        onSave=${(drafts: readonly StepDraft[]) => {
          const [first] = drafts
          if (!first) return
          const made = name === '' ? freeName(shown, first.model) : name
          close()
          onMade(made)
          void modelsLine.add(newOrder(shown, { name: made, drafts, everybody }))
        }}
      />
    </article>
  `
}
