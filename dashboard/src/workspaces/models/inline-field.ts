/** One value written in the place where it is shown: a name, or a number. */

import { useId, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'
import { readTokens, say } from './words'

/** `says` is what is wrong with the text. It is `null` while there is nothing to say yet, as with an empty field. */
export type Reading<T> = { readonly ok: true; readonly value: T } | { readonly ok: false; readonly says: string | null }

export function readCount(text: string): Reading<number> {
  const count = Number(text.trim())
  if (text.trim() === '') return { ok: false, says: null }
  return Number.isInteger(count) && count > 0
    ? { ok: true, value: count }
    : { ok: false, says: say('1 이상인 수를 적어 주세요.', 'Write a whole number from 1 up.') }
}

/** How long an answer may be, in tokens. */
export function readLength(text: string): Reading<number> {
  const tokens = readTokens(text)
  if (tokens !== null) return { ok: true, value: tokens }
  return { ok: false, says: text.trim() === '' ? null : say('8k, 16000 처럼 적어 주세요.', 'Write it like 8k or 16000.') }
}

/** What stands under the field of that length, by the limit there is now. */
export function lengthNote(limit: number | null): string {
  const what = say('한 번 부를 때 받는 가장 긴 답입니다. 토큰으로 셉니다.', 'The longest answer one call may give, in tokens.')
  const how = limit === null
    ? say('8k 처럼 적으세요.', 'Write it like 8k.')
    : say('비우면 모델에 맡깁니다.', 'Leave it empty to leave it to the model.')
  return `${what} ${how}`
}

export interface InlineFieldProps<T> {
  readonly label: string
  readonly first: string
  /** Shown before the field, for a value that does not stand where it is read. */
  readonly head?: string
  readonly note?: string
  readonly isShort?: boolean
  readonly read: (text: string) => Reading<T>
  readonly onSave: (value: T) => void
  readonly onClose: () => void
}

/** Gives the focus back to what had it when the calling component opened, such as the button of a menu. */
export function useOpener(): () => void {
  const [opener] = useState(() => document.activeElement)
  return () => { if (opener instanceof HTMLElement && opener.isConnected) opener.focus({ preventScroll: true }) }
}

export function InlineField<T>({ label, first, head, note, isShort, read, onSave, onClose }: InlineFieldProps<T>) {
  const [text, setText] = useState(first)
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
        close()
        if (text.trim() !== first) onSave(reading.value)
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
        value=${text}
        onFocus=${(event: SyntheticEvent<HTMLInputElement>) => event.currentTarget.select()}
        onChange=${(event: SyntheticEvent<HTMLInputElement>) => setText(event.currentTarget.value)}
      />
      <button type="submit" className="btn-primary btn-sm" disabled=${!reading.ok}>${say('저장', 'Save')}</button>
      <button type="button" className="btn-ghost btn-sm" onClick=${close}>${say('취소', 'Cancel')}</button>
      ${(error || note) && html`<p id=${noteId} className=${error ? 'ap-field-error' : 'mdl-hint'} role=${error ? 'alert' : undefined}>${error ?? note}</p>`}
    </form>
  `
}
