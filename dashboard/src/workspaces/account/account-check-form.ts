/**
 * What a person asks an account for when they check it: a model of the list the
 * server gives, and how hard it thinks. An effort or the switch is asked only
 * of a model that takes one.
 */

import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { useId, useState, type ReactElement, type SyntheticEvent } from 'react'
import { everyEffort, type CheckChoice } from './account-check'
import { noModelsWords, type CheckOffer, type OfferedModels } from './account-check-offer'

/** The option that leaves a value to the service. No effort is an empty text. */
const UP_TO_SERVICE = ''
const THINKING = ['on', 'off'] as const

const upToService = () => resolveCopy({ ko: '서비스에 맡기기', en: 'Up to the service' })

function thinkingWord(value: typeof THINKING[number]): string {
  switch (value) {
    case 'on':
      return resolveCopy({ ko: '켜기', en: 'On' })
    case 'off':
      return resolveCopy({ ko: '끄기', en: 'Off' })
  }
}

function CloseButton({ onClose }: { readonly onClose: () => void }): ReactElement {
  return html`<button type="button" className="btn-ghost" onClick=${onClose}>${resolveCopy({ ko: '닫기', en: 'Close' })}</button>`
}

interface AccountCheckFormProps {
  readonly offer: CheckOffer
  readonly onCheck: (choice: CheckChoice) => void
  readonly onClose: () => void
}

export function AccountCheckForm({ offer, onCheck, onClose }: AccountCheckFormProps): ReactElement {
  switch (offer.kind) {
    case 'none':
      return html`
        <div className="ap-provider-verify-form">
          <p className="ap-provider-verify-note" role="status">${noModelsWords(offer.why)}</p>
          <${CloseButton} onClose=${onClose} />
        </div>
      `
    case 'models':
      return html`<${ChoiceForm} models=${offer.models} onCheck=${onCheck} onClose=${onClose} />`
  }
}

interface ChoiceFormProps {
  readonly models: OfferedModels
  readonly onCheck: (choice: CheckChoice) => void
  readonly onClose: () => void
}

function ChoiceForm({ models, onCheck, onClose }: ChoiceFormProps): ReactElement {
  const noteId = useId()
  const [model, setModel] = useState<string | null>(null)
  const [effort, setEffort] = useState(UP_TO_SERVICE)
  const [thinking, setThinking] = useState(UP_TO_SERVICE)

  // A list read again can drop the model that was chosen; the first one is then shown and asked for.
  const chosen = models.find((offered) => offered.model === model) ?? models[0]
  const efforts = chosen.efforts ?? everyEffort
  const chooseModel = (next: string) => {
    setModel(next)
    setEffort(UP_TO_SERVICE)
    setThinking(UP_TO_SERVICE)
  }
  return html`
    <form
      className="ap-provider-verify-form"
      onSubmit=${(ev: SyntheticEvent) => {
        ev.preventDefault()
        onCheck({
          model: chosen.model,
          effort: efforts.includes(effort) ? effort : null,
          thinking: chosen.thinkingSwitch && thinking !== UP_TO_SERVICE ? thinking === 'on' : null,
        })
      }}
    >
      <label className="ap-provider-verify-field ap-provider-verify-field--model">
        <span>${resolveCopy({ ko: '검증할 모델', en: 'Model to check' })}</span>
        <select className="ap-select" value=${chosen.model} onChange=${(ev: SyntheticEvent<HTMLSelectElement>) => chooseModel(ev.currentTarget.value)}>
          ${models.map((offered) => html`<option key=${offered.model} value=${offered.model}>${offered.model}</option>`)}
        </select>
      </label>
      ${efforts.length > 0 && html`
        <label className="ap-provider-verify-field">
          <span>${resolveCopy({ ko: '추론 강도', en: 'Effort' })}</span>
          <select
            className="ap-select"
            value=${efforts.includes(effort) ? effort : UP_TO_SERVICE}
            aria-describedby=${chosen.efforts === null ? noteId : undefined}
            onChange=${(ev: SyntheticEvent<HTMLSelectElement>) => setEffort(ev.currentTarget.value)}
          >
            <option value=${UP_TO_SERVICE}>${upToService()}</option>
            ${efforts.map((level) => html`<option key=${level} value=${level}>${level}</option>`)}
          </select>
        </label>
      `}
      ${chosen.thinkingSwitch && html`
        <label className="ap-provider-verify-field">
          <span>${resolveCopy({ ko: '생각하기', en: 'Thinking' })}</span>
          <select className="ap-select" value=${thinking} onChange=${(ev: SyntheticEvent<HTMLSelectElement>) => setThinking(ev.currentTarget.value)}>
            <option value=${UP_TO_SERVICE}>${upToService()}</option>
            ${THINKING.map((value) => html`<option key=${value} value=${value}>${thinkingWord(value)}</option>`)}
          </select>
        </label>
      `}
      <button type="submit" className="btn-primary">${resolveCopy({ ko: '검증하기', en: 'Check it' })}</button>
      <${CloseButton} onClose=${onClose} />
      ${chosen.efforts === null && html`
        <p id=${noteId} className="ap-provider-verify-note">${resolveCopy({
          ko: '이 모델이 받는 강도는 확인되지 않았습니다. 고른 값이 통하는지는 검증해야 알 수 있습니다.',
          en: 'Nobody says which efforts this model takes. The check tells whether the one you choose works.',
        })}</p>
      `}
    </form>
  `
}
