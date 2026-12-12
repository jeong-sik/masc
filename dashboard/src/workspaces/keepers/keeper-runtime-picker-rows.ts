/**
 * Rows of the Keeper runtime picker (keeper-runtime-picker.ts): the value the
 * field holds, and one line per offered choice. The open list offers only
 * choices known to answer, so a line names its choice and nothing else; the
 * value the field holds says why when it is not known to answer.
 */

import type { useRovingButtons } from '../../components/primitives/use-manual-tabs'
import { html } from '../../lib/html'
import { NO_RUNTIME_ASSIGNMENT_LABEL } from '../runtime/runtime-target-select'
import {
  targetChoiceId,
  targetChoiceLabel,
  targetNotAnsweringReason,
  type TargetChoice,
} from '../runtime/runtime-target-offer'

/** A lane by its name, a runtime by its model and provider. */
function choiceName(choice: TargetChoice) {
  switch (choice.kind) {
    case 'lane':
      return html`<span className="kp-rtpick-name">${choice.lane.id}</span>`
    case 'runtime':
      return html`
        <span className="kp-rtpick-name">${choice.runtime.model}</span>
        <span className="kp-rtpick-sub">${choice.runtime.provider}</span>
      `
    case 'unknown':
      return html`<span className="kp-rtpick-name mono">${choice.id}</span>`
  }
}

export function choiceRow(choice: TargetChoice, value: string, onPick: (id: string) => void, button: ReturnType<typeof useRovingButtons>) {
  const id = targetChoiceId(choice)
  return html`
    <li key=${id}>
      <button
        type="button"
        className="kp-rtpick-row"
        data-choice=${id}
        ...${button(id)}
        title=${id}
        aria-pressed=${id === value}
        onClick=${() => onPick(id)}
      >
        ${choiceName(choice)}
      </button>
    </li>
  `
}

/** The value the field holds, and the saved value when they differ. */
export function currentValue(current: TargetChoice | null, saved: TargetChoice | null, unsaved: boolean, id: string) {
  const reason = current === null ? null : targetNotAnsweringReason(current)
  return html`
    <span className="kp-rtpick-value" id=${id}>
      ${current === null
        ? html`<span className="kp-rtpick-name">${NO_RUNTIME_ASSIGNMENT_LABEL}</span>`
        : choiceName(current)}
      ${current?.kind === 'lane' && html`<span className="kp-rtpick-sub">레인</span>`}
      ${reason !== null && html`<span className="kp-pill" data-tone="warn">${reason}</span>`}
      ${unsaved && html`<span className="kp-rtpick-sub">저장 전 · 저장된 값 ${saved === null ? NO_RUNTIME_ASSIGNMENT_LABEL : targetChoiceLabel(saved)}</span>`}
    </span>
  `
}
