/**
 * A number an internal job waits for: how many calls an account takes at once, or how long an answer may be.
 * It is asked where the save was refused, and goes out with the change that waits for it.
 */

import { useId, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { setAccount } from './account-edits'
import { joined, type Edit } from './edit'
import { setJob } from './job-edits'
import { stepsOf, type ModelAccount, type ModelSettings } from './model-types'
import { lengthNote, readCount, readLength, type Reading } from './readings'
import type { RefusedPlace } from './refusals'
import type { Unsaved } from './save-line'
import { say } from './words'

/** A number that was written for a refused change. */
export interface Given {
  readonly edit: Edit
  /** Whether a change still needs it. `drawn` is the settings with that change: another model can be in it by now. */
  readonly isNeeded: (drawn: ModelSettings) => boolean
}

export interface Missing {
  readonly label: string
  readonly note: string | null
  /** What stands in the field at first: what another account of the same service says. */
  readonly first: string
  readonly read: (text: string) => Reading<number>
  readonly give: (value: number) => readonly Given[]
}

function countBeside(settings: ModelSettings, account: ModelAccount): number | null {
  const beside = settings.services.find((service) => service.accounts.includes(account))?.accounts ?? []
  return beside.find((other) => typeof other.maxConcurrent === 'number')?.maxConcurrent ?? null
}

/** Whether the steps of a place call an account. */
function calls(settings: ModelSettings, place: RefusedPlace, account: string): boolean {
  const steps = place.kind === 'seat' ? [] : stepsOf(settings, place) ?? []
  return steps.some((step) => step.calls.some((call) => call.account === account))
}

/** The number a save was refused for, or `null` when it was refused for something else. */
export function missingOf(settings: ModelSettings, { why }: Unsaved): Missing | null {
  if (why.kind !== 'refused') return null
  const accounts = settings.services.flatMap((service) => service.accounts)
  const asked = why.refusals.flatMap((refusal) => {
    const account = refusal.code === 'count_missing' ? accounts.find((entry) => entry.name === refusal.account) : undefined
    return refusal.code === 'count_missing' && account ? [{ account, place: refusal.place }] : []
  })
  const first = accounts.find((account) => asked.some((entry) => entry.account === account))
  if (first) {
    return {
      label: say('동시 호출 제한', 'Concurrency limit'),
      note: null,
      first: String(countBeside(settings, first) ?? ''),
      read: readCount,
      give: (max) => [...new Set(asked.map(({ account }) => account))].map((account) => ({
        edit: setAccount(account, { kind: 'max_concurrent', max }),
        isNeeded: (drawn) => asked.some((entry) => entry.account === account && calls(drawn, entry.place, account.name)),
      })),
    }
  }
  const limited = why.refusals.find((refusal) => refusal.code === 'limit_missing')?.job
  const job = settings.jobs.find((entry) => entry.name === limited)
  // Whoever took a limit away did that in the field that takes another one.
  if (!job || typeof job.maxOutputTokens === 'number') return null
  return {
    label: say('출력 길이', 'Output length'),
    note: lengthNote(null),
    first: '',
    read: readLength,
    give: (tokens) => [{
      edit: setJob(job.name, { kind: 'max_output', tokens }),
      isNeeded: (drawn) => drawn.jobs.some((entry) => entry.name === job.name && entry.enabled),
    }],
  }
}

/** What saves the number in the field, `null` while it cannot be read. `written` is `null` until somebody types there. */
export function filledIn({ first, read, give }: Missing, written: string | null): readonly Given[] | null {
  const reading = read(written ?? first)
  return reading.ok ? give(reading.value) : null
}

/** A change with the numbers it needs. */
export function withNumbers(settings: ModelSettings, edit: Edit, given: readonly Given[]): Edit {
  const drawn = edit.draw(settings)
  return drawn ? given.filter(({ isNeeded }) => isNeeded(drawn)).map((entry) => entry.edit).reduce(joined, edit) : edit
}

/** The field for it. It is no form of its own: it stands in the one that sends the number. */
export function MissingNumber({ missing, written, onWrite }: {
  readonly missing: Missing
  readonly written: string | null
  readonly onWrite: (text: string) => void
}) {
  const { label, note, first, read } = missing
  const inputId = useId()
  const noteId = useId()
  const text = written ?? first
  const reading = read(text)
  const error = reading.ok ? null : reading.says
  return html`
    <div className="mdl-inline">
      <label htmlFor=${inputId}>${label}</label>
      <input
        id=${inputId} className="ap-input mdl-tokens" type="text" autoComplete="off" value=${text}
        aria-invalid=${error ? 'true' : undefined} aria-describedby=${error || note ? noteId : undefined}
        onChange=${(event: SyntheticEvent<HTMLInputElement>) => onWrite(event.currentTarget.value)}
      />
      ${(error || note) && html`<p id=${noteId} className=${error ? 'ap-field-error' : 'mdl-hint'} role=${error ? 'alert' : undefined}>${error ?? note}</p>`}
    </div>
  `
}
