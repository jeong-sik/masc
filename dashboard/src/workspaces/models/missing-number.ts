/**
 * A number an internal job waits for: how many calls an account takes at once, or how long an answer may be.
 * It is asked where the save was refused, and goes out with it.
 */

import { useId, useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { setAccount } from './account-edits'
import { withMore, type Edit } from './edit'
import type { Entry, EntryState } from './entries'
import { lengthNote, readCount, readLength, type Reading } from './inline-field'
import { setJob } from './job-edits'
import type { ModelAccount, ModelSettings } from './model-types'
import { modelsLine } from './models-read'
import { sameTarget } from './parts'
import { say } from './words'

export interface Missing {
  readonly of: 'calls' | 'length'
  readonly label: string
  readonly note: string | null
  /** What stands in the field before anything is written. */
  readonly first: string
  readonly read: (text: string) => Reading<number>
  readonly save: (value: number) => Promise<EntryState>
}

/** What the other accounts of the same service say, as a first guess. */
function countBeside(settings: ModelSettings, account: ModelAccount): number | null {
  const beside = settings.services.find((service) => service.accounts.includes(account))?.accounts ?? []
  return beside.find((other) => typeof other.maxConcurrent === 'number')?.maxConcurrent ?? null
}

/** The number a save was refused for, or `null` when it was refused for something else. */
export function missingOf(settings: ModelSettings, { id, edit, state }: Entry): Missing | null {
  if (state.kind !== 'refused') return null
  const named = state.refusals.flatMap((refusal) => (refusal.code === 'count_missing' ? [refusal.account] : []))
  const [first, ...rest] = settings.services.flatMap((service) => service.accounts).filter((account) => named.includes(account.name))
  if (first) {
    const counts = (account: ModelAccount, max: number): Edit => setAccount(account, { kind: 'max_concurrent', max })
    return {
      of: 'calls',
      label: say('한 번에 부르는 수', 'Calls at once'),
      note: null,
      first: String(countBeside(settings, first) ?? ''),
      read: readCount,
      save: (max) => modelsLine.retry(id, rest.reduce((all, account) => withMore(all, counts(account, max)), counts(first, max))),
    }
  }
  const job = state.refusals.find((refusal) => refusal.code === 'limit_missing')?.job
  if (job === undefined) return null
  return {
    of: 'length',
    label: say('답 길이', 'Answer length'),
    note: lengthNote(null),
    first: '',
    read: readLength,
    save: (tokens) => {
      const limit = setJob(job, { kind: 'max_output', tokens })
      // Somebody who took the limit of this job away gives it another one: the last word is the one to speak of.
      return sameTarget(edit.target, limit.target) ? modelsLine.add(limit) : modelsLine.retry(id, limit)
    },
  }
}

export function MissingNumber({ missing, onSent, onDiscard }: {
  readonly missing: Missing
  readonly onSent: (answer: Promise<EntryState>) => void
  readonly onDiscard: () => void
}) {
  const { label, note, read, save } = missing
  const [text, setText] = useState(missing.first)
  const inputId = useId()
  const noteId = useId()
  const reading = read(text)
  const error = reading.ok ? null : reading.says
  return html`
    <form
      className="mdl-inline"
      onSubmit=${(event: SyntheticEvent) => {
        event.preventDefault()
        if (reading.ok) onSent(save(reading.value))
      }}
    >
      <label htmlFor=${inputId}>${label}</label>
      <input
        id=${inputId} className="ap-input mdl-tokens" type="text" autoComplete="off" value=${text}
        aria-invalid=${error ? 'true' : undefined} aria-describedby=${error || note ? noteId : undefined}
        onChange=${(event: SyntheticEvent<HTMLInputElement>) => setText(event.currentTarget.value)}
      />
      <button type="submit" className="btn-primary btn-sm" disabled=${!reading.ok}>${say('저장', 'Save')}</button>
      <button type="button" className="btn-ghost btn-sm" onClick=${onDiscard}>${say('그만두기', 'Discard')}</button>
      ${(error || note) && html`<p id=${noteId} className=${error ? 'ap-field-error' : 'mdl-hint'} role=${error ? 'alert' : undefined}>${error ?? note}</p>`}
    </form>
  `
}
