/**
 * A number box that counts in a unit the person picks. 268,435,456 bytes
 * read 256 in MiB, and 128 typed in MiB stores 134,217,728. The box starts in
 * the largest unit the value reads in exactly. Picking another unit changes
 * how the box reads, never the number the file holds.
 */

import { type HTMLAttributes, type SyntheticEvent, useState } from 'react'
import type { ConfigNumberUnit } from '../../api/config-schema'
import { html } from '../../lib/html'
import type { InvalidNumberDraft } from './settings-drafts'
import {
  fittingScale, formatNumberInUnit, fromScale, inScale, readsLarger, unitWord, type UnitScale, type UnitScales,
} from './settings-number-format'

/** What a person typed in a number box: the text, the unit the box counted
 *  it in, and the number the file would hold, or null when the text is no
 *  number. Whether the field takes that number is the field's to say. */
export interface TypedNumber {
  readonly text: string
  readonly scale: UnitScale
  readonly stored: number | null
}

/** Why typed text is not a number the field takes. */
export function invalidNumberText(draft: InvalidNumberDraft, integer: boolean, unit: ConfigNumberUnit | null): string {
  const typed = draft.value.trim() === '' ? Number.NaN : Number(draft.value)
  if (!Number.isFinite(typed)) return integer ? '정수를 입력하세요.' : '숫자를 입력하세요.'
  const stored = draft.scale === null ? typed : fromScale(typed, draft.scale)
  const largest = integer ? Number.MAX_SAFE_INTEGER : Number.MAX_VALUE
  if (!(Math.abs(stored) <= largest)) return '너무 큰 수입니다.'
  if (!integer) return '숫자를 입력하세요.'
  const word = unit === null ? null : unitWord(unit)
  return draft.scale !== null && draft.scale.factor !== 1 && word !== null
    ? `${word}로 셀 때 정수가 되게 입력하세요.`
    : '정수를 입력하세요.'
}

export function NumberInScale({
  unit, scales, integer, written, invalid, defaultNumber, emptyLabel, control, unitId, unitLabel, disabled, onStage,
}: {
  readonly unit: ConfigNumberUnit
  readonly scales: UnitScales
  readonly integer: boolean
  /** What the file holds after the save; null while the box holds no number. */
  readonly written: number | null
  /** Typed text that makes no number the field takes. */
  readonly invalid: InvalidNumberDraft | null
  readonly defaultNumber: number | null
  readonly emptyLabel: string
  /** id, labels and descriptions the field gives its control. */
  readonly control: Pick<HTMLAttributes<HTMLElement>, 'id' | 'aria-labelledby' | 'aria-describedby' | 'aria-invalid'>
  /** Holds the unit the box counts in, for the box's description. */
  readonly unitId: string
  /** The unit picker's accessible name. */
  readonly unitLabel: string
  readonly disabled: boolean
  readonly onStage: (typed: TypedNumber) => void
}) {
  // A box that comes back to text it could not read counts in the unit the
  // text was typed in; otherwise in the unit its number reads in.
  const [scale, setScale] = useState<UnitScale>(() => invalid?.scale ?? fittingScale(written ?? defaultNumber, scales))

  // A whole number of bytes or seconds can need a fraction in a larger unit
  // (1.5 GiB), so only the field's own unit keeps integer steps.
  const step = integer && scale.factor === 1 ? 1 : 'any'

  const stage = (text: string, counted: UnitScale) => {
    const typed = text.trim() === '' ? Number.NaN : Number(text)
    onStage({ text, scale: counted, stored: Number.isFinite(typed) ? fromScale(typed, counted) : null })
  }

  const pick = (label: string) => {
    const next = scales.find((candidate) => candidate.label === label)
    if (next === undefined) return
    setScale(next)
    // Text that made no number in one unit may make one in another: 1.5 B
    // is no byte count, 1.5 KiB is 1,536 bytes.
    if (invalid !== null) stage(invalid.value, next)
  }

  // In its own unit a large count still reads in a larger one beside it.
  const reading = scale.factor === 1 && written !== null && readsLarger(written, scales)
    ? formatNumberInUnit(written, unit)
    : null
  const spoken = scale.factor === 1 ? (unitWord(unit) ?? scale.label) : scale.label

  return html`
    <input
      type="number"
      ...${control}
      disabled=${disabled}
      step=${step}
      placeholder=${defaultNumber === null ? emptyLabel : String(inScale(defaultNumber, scale))}
      value=${invalid?.value ?? (written === null ? '' : inScale(written, scale))}
      onInput=${(e: SyntheticEvent) => stage((e.target as HTMLInputElement).value, scale)}
      className="mono tnum ap-input set-field-input"
    />
    <span id=${unitId} className="sr-only">${spoken}${reading !== null && ` · ${reading}`}</span>
    <select
      className="ap-select set-unit-select"
      aria-label=${unitLabel}
      disabled=${disabled}
      value=${scale.label}
      onChange=${(e: SyntheticEvent) => pick((e.target as HTMLSelectElement).value)}
      data-testid="settings-number-scale"
    >
      ${scales.map((option) => html`<option key=${option.label} value=${option.label}>${option.label}</option>`)}
    </select>
    ${reading !== null && html`<span className="set-unit set-unit-read" aria-hidden="true">· ${reading}</span>`}
  `
}
