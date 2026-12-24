/**
 * A size the settings file holds as text, `2g` or `256m`, edited as a number and a unit. Docker and the microVM read
 * the letter as a binary unit, so `m` is MiB. Text in any other form keeps the plain box, which shows it as it is.
 */

import type { HTMLAttributes, SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import type { InvalidNumberDraft } from './settings-drafts'
import type { UnitScale } from './settings-number-format'
import type { TypedNumber } from './settings-number-input'

const UNITS = [{ letter: 'm', label: 'MiB' }, { letter: 'g', label: 'GiB' }] as const
type SizeUnit = (typeof UNITS)[number]

export interface SizeText {
  readonly amount: string
  readonly unit: SizeUnit
}

const scaleOf = ({ label }: SizeUnit): UnitScale => ({ label, factor: 1 })

/** The amount and unit of a size text, or null when it is written in another form. */
export function parseSizeText(text: string): SizeText | null {
  const [, amount, letter] = /^(\d+)([mg])$/i.exec(text.trim()) ?? []
  const unit = UNITS.find((option) => option.letter === letter?.toLowerCase())
  return amount === undefined || unit === undefined ? null : { amount, unit }
}

/** What a box that holds no size shows again: its text, in the unit it was typed in. */
export function sizeOfDraft({ value, scale }: InvalidNumberDraft): SizeText {
  return { amount: value, unit: UNITS.find(({ label }) => label === scale?.label) ?? UNITS[0] }
}

export function SizeInUnit({ size, control, unitLabel, disabled, onSize, onNoSize }: {
  readonly size: SizeText
  /** id, labels and descriptions the field gives its control. */
  readonly control: Pick<HTMLAttributes<HTMLElement>, 'id' | 'aria-labelledby' | 'aria-describedby' | 'aria-invalid'>
  readonly unitLabel: string
  readonly disabled: boolean
  readonly onSize: (text: string) => void
  /** The box holds no whole number of 1 or more, so there is nothing to save. */
  readonly onNoSize: (typed: TypedNumber) => void
}) {
  const stage = (amount: string, unit: SizeUnit) => {
    if (/^0*[1-9]\d*$/.test(amount)) onSize(`${amount}${unit.letter}`)
    else onNoSize({ text: amount, scale: scaleOf(unit), stored: null })
  }
  return html`
    <span className="set-number">
      <input type="number" min=${1} step=${1} ...${control} disabled=${disabled} value=${size.amount}
        onInput=${(e: SyntheticEvent) => stage((e.currentTarget as HTMLInputElement).value, size.unit)}
        className="mono tnum ap-input set-field-input" />
      <select className="ap-select set-unit-select" aria-label=${unitLabel} disabled=${disabled} value=${size.unit.label}
        onChange=${(e: SyntheticEvent) => {
          const { value } = e.currentTarget as HTMLSelectElement
          stage(size.amount, UNITS.find(({ label }) => label === value) ?? size.unit)
        }}>
        ${UNITS.map(({ label }) => html`<option key=${label} value=${label}>${label}</option>`)}
      </select>
    </span>
  `
}
