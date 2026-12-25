/** Says where a new account will be called from, and lets a person put it elsewhere or nowhere. */

import { useState, type SyntheticEvent } from 'react'
import { resolveCopy, type BilingualCopy } from '../../../lib/copy'
import { html } from '../../../lib/html'
import { ContextDropLine, dropWith, type ContextDrop } from '../context-drop'
import { inShownOrder, orderNamed, type ModelOrder, type ModelSettings } from '../model-types'
import { foldedOrders } from '../unused-orders'
import { effortWords, say } from '../words'
import { Press, showWhole } from './connect-parts'
import { FIRST_ORDER, planWords, type CallPlan, type Picked, type Placeable } from './connect-plan'
import type { FirstModel } from './connections-read'
import { usableOffers } from './step-to-ask'

/** The choice that puts it nowhere, and the effort that is left to the service: both are an empty value. */
const NONE = ''

type Changed = SyntheticEvent<HTMLSelectElement>

function PlanChoice({ settings, placeable, plan, picked, onPick }: PlanLineProps) {
  const placed = plan.kind === 'join' || plan.kind === 'begin' ? plan.first : null
  const first = placed ?? picked?.first ?? placeable.suggested
  const { inSight, folded } = foldedOrders(settings, inShownOrder(settings))
  const option = ({ name }: ModelOrder) => html`<option key=${name} value=${name}>${name}</option>`
  if (first === null) return null
  const place = (order: string, model: FirstModel) => onPick({ order: order === NONE ? null : order, first: model })
  const order = plan.kind === 'join' ? plan.order : plan.kind === 'begin' ? FIRST_ORDER : NONE
  const usable = usableOffers(placeable.offers)
  const models = [...new Set([first.model, ...usable.map(({ model }) => model)])]
  const takes = usable.find(({ model }) => model === first.model)?.efforts ?? []
  const efforts = first.effort === null || takes.includes(first.effort) ? takes : [first.effort, ...takes]
  const pickModel = (model: string) => {
    const kept = first.effort !== null && usable.find((offer) => offer.model === model)?.efforts?.includes(first.effort) ? first.effort : null
    place(order, { model, effort: kept })
  }
  return html`
    <div ref=${showWhole} className="mdl-plan-choice" role="group" aria-label=${say('순서에 넣기', 'Put into an order')}>
      <label>
        <span className="mdl-label">${say('순서', 'Order')}</span>
        <select className="ap-select" autoFocus value=${order} onChange=${(event: Changed) => place(event.currentTarget.value, first)}>
          ${settings.orders.length === 0
            ? html`<option value=${FIRST_ORDER}>${say('첫 순서 만들기', 'Make the first order')}</option>`
            : inSight.map(option)}
          <option value=${NONE}>${say('아직 넣지 않기', 'Not yet')}</option>
          ${folded.length > 0 && html`<optgroup label=${say('쓰는 Keeper가 없는 순서', 'Orders nobody uses')}>${folded.map(option)}</optgroup>`}
        </select>
      </label>
      ${placed && html`
        <label>
          <span className="mdl-label">${say('모델', 'Model')}</span>
          <select className="ap-select" value=${first.model} onChange=${(event: Changed) => pickModel(event.currentTarget.value)}>
            ${models.map((model) => html`<option key=${model} value=${model}>${model}</option>`)}
          </select>
        </label>
        ${efforts.length > 0 && html`
          <label>
            <span className="mdl-label">${say('추론 강도', 'Effort')}</span>
            <select
              className="ap-select" value=${first.effort ?? NONE}
              onChange=${(event: Changed) => place(order, { ...first, effort: event.currentTarget.value === NONE ? null : event.currentTarget.value })}
            >
              <option value=${NONE}>${resolveCopy(effortWords(null))}</option>
              ${efforts.map((effort) => html`<option key=${effort} value=${effort}>${effort}</option>`)}
            </select>
          </label>
        `}
      `}
    </div>
  `
}

/** What the order loses of its context. A service comes into the settings with its first account, so until then only its offers say how large its models are. */
function dropFor(settings: ModelSettings, { offers }: Placeable, plan: CallPlan): ContextDrop | null {
  if (plan.kind !== 'join') return null
  const order = orderNamed(settings, plan.order)
  const size = offers.find(({ model }) => model === plan.first.model)?.window
  return order && typeof size === 'number' ? dropWith(settings, order, [size]) : null
}

export interface PlanLineProps {
  readonly settings: ModelSettings
  readonly placeable: Placeable
  readonly plan: CallPlan
  /** What it means for the accounts that are here already. */
  readonly turn: BilingualCopy | null
  /** `null` until the person chooses. */
  readonly picked: Picked | null
  readonly onPick: (picked: Picked) => void
}

export function PlanLine(props: PlanLineProps) {
  const { settings, placeable, plan, turn } = props
  const [isChoosing, setChoosing] = useState(false)
  const says = [planWords(settings, plan), ...(turn === null ? [] : [turn])]
  const drop = dropFor(settings, placeable, plan)
  const canChoose = plan.kind !== 'called' && placeable.suggested !== null
  return html`
    <div className="mdl-plan">
      <p className="mdl-hint">
        ${says.map((words) => resolveCopy(words)).join(' ')}
        ${canChoose && !isChoosing && html`${' '}<${Press} look="quiet" label=${say('넣을 곳과 모델 바꾸기', 'Change where it goes, and the model')} onPress=${() => setChoosing(true)}>${say('바꾸기', 'Change')}<//>`}
      </p>
      ${drop && html`<${ContextDropLine} drop=${drop} />`}
      ${canChoose && isChoosing && html`<${PlanChoice} ...${props} />`}
    </div>
  `
}
