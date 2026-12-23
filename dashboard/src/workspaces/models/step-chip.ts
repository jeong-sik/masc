/** One step of a list: the model, its accounts, and what they can do now. */

import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { serviceNamed, type ModelCall, type ModelService, type ModelStep } from './model-types'
import { useModels } from './models-view'
import { outlookOf, stepState, toneOf, UNKNOWN } from './standing-words'
import { modelManner, say } from './words'

/** A dot for each account. Where only some of them can answer, the line beside the dots does not tell, so it is said to those who cannot see them. */
function AccountDots({ step }: { readonly step: ModelStep }) {
  if (step.refusal || step.calls.length === 0) return null
  const tones = step.calls.map((call) => toneOf(call.enabled, call.standing))
  const ready = tones.filter((tone) => tone === 'ok').length
  return html`
    <span className="mdl-dots" aria-hidden="true">
      ${step.calls.map(({ account }, index) => html`<span key=${account} className="mdl-dot" data-tone=${tones[index]} />`)}
    </span>
    ${ready > 0 && ready < tones.length && html`<span className="sr-only">${say(
      `계정 ${tones.length}개 가운데 ${ready}개가 지금 답할 수 있습니다.`,
      `${ready} of its ${tones.length} accounts can answer now.`,
    )}</span>`}
  `
}

/** Who a ready step is called through: the service, and the accounts when the step names its own. */
function serviceLine(service: ModelService | undefined, step: ModelStep): string {
  const label = service?.label ?? step.service
  if (!step.ownAccounts) return label
  const names = step.ownAccounts.map((name) => service?.accounts.find((account) => account.name === name)?.label ?? name)
  return `${label} · ${names.join(', ')}`
}

export interface StepChipProps {
  readonly step: ModelStep
  /** Its place in the list, `null` for a step that stands alone. */
  readonly number: number | null
  /** The call that answers now, when it is one of this step. */
  readonly answering: ModelCall | null
}

export function StepChip({ step, number, answering }: StepChipProps) {
  const { stored, now } = useModels()
  const state = stepState(stored, step, now)
  const outlook = answering && outlookOf(answering)
  const line = (): string => {
    switch (outlook) {
      case 'answers':
        return say('지금 답합니다', 'Answering now')
      case 'retried':
        return say('지난번에 답하지 못했지만 다시 불러 봅니다', 'No answer last time, tried again')
      case 'unknown':
        return resolveCopy(UNKNOWN)
      case null:
        return state.words ? resolveCopy(state.words) : serviceLine(serviceNamed(stored, step.service), step)
    }
  }
  const manner = modelManner(step)
  return html`
    <div
      className="mdl-step" data-tone=${outlook === 'answers' ? 'now' : state.tone} data-testid="models-step"
      data-misfit=${step.refusal ? 'true' : undefined} tabIndex=${step.refusal ? -1 : undefined}
    >
      ${number !== null && html`<span className="mdl-step-no tnum">${number}</span>`}
      <span className="mdl-step-model">
        <span className="mdl-step-name">${step.model}</span>
        ${manner && html`<span className="mdl-step-manner">${resolveCopy(manner)}</span>`}
      </span>
      <span className="mdl-step-line"><${AccountDots} step=${step} /><span>${line()}</span></span>
    </div>
  `
}
