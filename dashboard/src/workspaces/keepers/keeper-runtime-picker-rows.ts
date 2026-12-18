/**
 * Rows of the Keeper runtime picker (keeper-runtime-picker.ts): the value the
 * field holds, and one line per offered choice. A lane line names the models
 * it walks, so a lane whose name no longer says what it holds shows it. A
 * line under a readiness group adds its cause to the group's name; the value
 * the field holds says why when it is not known to answer.
 */

import type { useRovingButtons } from '../../components/primitives/use-manual-tabs'
import { html } from '../../lib/html'
import { NO_RUNTIME_ASSIGNMENT_LABEL } from '../runtime/runtime-target-select'
import {
  laneModelsLabel,
  targetChoiceId,
  targetChoiceLabel,
  targetNotAnsweringReason,
  type TargetChoice,
  type TargetLane,
} from '../runtime/runtime-target-offer'

/** Under a lane's name: the models it walks, and `레인` when `named`: where
 *  no heading says it is one. */
function laneSub(lane: TargetLane, named: boolean) {
  const text = [named ? '레인' : '', laneModelsLabel(lane)].filter((part) => part !== '').join(' · ')
  return text === '' ? null : html`<span className="kp-rtpick-sub">${text}</span>`
}

/** A lane by its name and models, a runtime by its model and provider. */
function choiceName(choice: TargetChoice, named = false) {
  switch (choice.kind) {
    case 'lane':
      return html`
        <span className="kp-rtpick-name">${choice.lane.id}</span>
        ${laneSub(choice.lane, named)}
      `
    case 'runtime':
      return html`
        <span className="kp-rtpick-name">${choice.runtime.model}</span>
        <span className="kp-rtpick-sub">${choice.runtime.provider}</span>
      `
    case 'unknown':
      return html`<span className="kp-rtpick-name mono">${choice.id}</span>`
  }
}

/** Under a readiness group: mark a lane as one, the group holding lanes and
 *  runtimes together, and add the line's cause. */
export interface GroupLine {
  readonly detail: string | null
}

/** One offered choice. */
export function choiceRow(
  choice: TargetChoice,
  value: string,
  onPick: (id: string) => void,
  button: ReturnType<typeof useRovingButtons>,
  grouped: GroupLine | null = null,
) {
  const id = targetChoiceId(choice)
  const detail = grouped?.detail ?? null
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
        ${choiceName(choice, grouped !== null)}
        ${detail !== null && html`<span className="kp-pill" data-tone="warn">${detail}</span>`}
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
        : choiceName(current, true)}
      ${reason !== null && html`<span className="kp-pill" data-tone="warn">${reason}</span>`}
      ${unsaved && html`<span className="kp-rtpick-sub">저장 전 · 저장된 값 ${saved === null ? NO_RUNTIME_ASSIGNMENT_LABEL : targetChoiceLabel(saved)}</span>`}
    </span>
  `
}
