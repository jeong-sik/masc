/**
 * Rows of the Keeper runtime picker (keeper-runtime-picker.ts): the value the
 * field holds, and one line per offered choice. The open list offers only
 * choices known to answer, so a line names its choice and nothing else; the
 * value the field holds says why when it is not known to answer.
 */

import { html } from '../../lib/html'
import { NO_RUNTIME_ASSIGNMENT_LABEL } from '../runtime/runtime-target-select'
import { standingShortLabel } from '../runtime/standing-view'
import { choiceId, laneHasVerified, runtimeIsVerified, type PickerChoice } from './keeper-runtime-picker-model'

const UNKNOWN_STANDING = '상태 모름'
const NO_VERIFIED_RUNTIME = '확인된 런타임 없음'

/** Why a choice is not known to answer, or `null` when it is. */
function notVerifiedReason(choice: PickerChoice): string | null {
  switch (choice.kind) {
    case 'lane':
      return laneHasVerified(choice.lane) ? null : NO_VERIFIED_RUNTIME
    case 'runtime':
      return runtimeIsVerified(choice.runtime) ? null : standingShortLabel(choice.runtime.standing)
    case 'unknown':
      return UNKNOWN_STANDING
  }
}

/** A lane by its name, a runtime by its model and provider. */
function choiceName(choice: PickerChoice) {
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

export function choiceRow(choice: PickerChoice, value: string, onPick: (id: string) => void) {
  const id = choiceId(choice)
  return html`
    <li key=${id}>
      <button
        type="button"
        className="kp-rtpick-row"
        data-choice=${id}
        title=${id}
        aria-pressed=${id === value}
        onClick=${() => onPick(id)}
      >
        ${choiceName(choice)}
      </button>
    </li>
  `
}

/** A value by its plain name, for prose. */
function choiceLabel(choice: PickerChoice | null): string {
  if (choice === null) return NO_RUNTIME_ASSIGNMENT_LABEL
  switch (choice.kind) {
    case 'lane':
      return choice.lane.id
    case 'runtime':
      return `${choice.runtime.model} (${choice.runtime.provider})`
    case 'unknown':
      return choice.id
  }
}

/** The value the field holds, and the saved value when they differ. */
export function currentValue(current: PickerChoice | null, saved: PickerChoice | null, unsaved: boolean) {
  const reason = current === null ? null : notVerifiedReason(current)
  return html`
    <span className="kp-rtpick-value">
      ${current === null
        ? html`<span className="kp-rtpick-name">${NO_RUNTIME_ASSIGNMENT_LABEL}</span>`
        : choiceName(current)}
      ${current?.kind === 'lane' && html`<span className="kp-rtpick-sub">레인</span>`}
      ${reason !== null && html`<span className="kp-pill" data-tone="warn">${reason}</span>`}
      ${unsaved && html`<span className="kp-rtpick-sub">저장 전 · 저장된 값 ${choiceLabel(saved)}</span>`}
    </span>
  `
}
