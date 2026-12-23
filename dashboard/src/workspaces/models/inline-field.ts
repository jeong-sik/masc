/** One value written in the place where it is shown: a name, or a number. */

import { useId, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'
import type { Edit } from './edit'
import { FormNote } from './save-note'
import { SaveButton, useSaving } from './saving'
import type { Reading } from './readings'
import { say } from './words'

export interface InlineFieldProps<T> {
  readonly label: string
  readonly first: string
  /** Shown before the field, for a value that does not stand where it is read. */
  readonly head?: string
  readonly note?: string
  readonly isShort?: boolean
  readonly read: (text: string) => Reading<T>
  /** Saves the value. The field closes once that is done. */
  readonly onSave: (value: T, save: (edit: Edit) => void) => void
  readonly onClose: () => void
}

/** Gives the focus back to what had it when the calling component opened, such as the button of a menu. */
export function useOpener(): () => void {
  const [opener] = useState(() => document.activeElement)
  return () => { if (opener instanceof HTMLElement && opener.isConnected) opener.focus({ preventScroll: true }) }
}

export function InlineField<T>({ label, first, head, note, isShort, read, onSave, onClose }: InlineFieldProps<T>) {
  const [text, setText] = useState(first)
  const saving = useSaving()
  const giveBack = useOpener()
  const close = () => {
    onClose()
    giveBack()
  }
  const inputId = useId()
  const noteId = useId()
  const reading = read(text)
  const error = reading.ok ? null : reading.says
  return html`
    <form
      className="mdl-inline"
      onSubmit=${(event: SyntheticEvent) => {
        event.preventDefault()
        if (!reading.ok) return
        if (text.trim() === first) close()
        else onSave(reading.value, (edit) => saving.save(edit, close))
      }}
      onKeyDown=${(event: KeyboardEvent) => {
        if (event.key !== 'Escape' || !isUnmodifiedKeyDown(event)) return
        event.preventDefault()
        event.stopPropagation()
        close()
      }}
    >
      ${head && html`<label htmlFor=${inputId}>${head}</label>`}
      <input
        id=${inputId} className=${isShort ? 'ap-input mdl-tokens' : 'ap-input'} type="text" autoComplete="off" autoFocus
        aria-label=${head ? undefined : label} aria-invalid=${error ? 'true' : undefined} aria-describedby=${error || note ? noteId : undefined}
        value=${text} readOnly=${saving.isOut}
        onFocus=${(event: SyntheticEvent<HTMLInputElement>) => event.currentTarget.select()}
        onChange=${(event: SyntheticEvent<HTMLInputElement>) => setText(event.currentTarget.value)}
      />
      <${SaveButton} saving=${saving} label=${say('저장', 'Save')} canSave=${reading.ok} isSmall=${true} />
      <button type="button" className="btn-ghost btn-sm" onClick=${close}>${say('취소', 'Cancel')}</button>
      ${(error || note) && html`<p id=${noteId} className=${error ? 'ap-field-error' : 'mdl-hint'} role=${error ? 'alert' : undefined}>${error ?? note}</p>`}
      <${FormNote} saving=${saving} />
    </form>
  `
}
