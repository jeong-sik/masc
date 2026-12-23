/** Saving from a form. The form stays open until the change is saved, and says why it was not. */

import { createContext, useContext, useEffect, useRef, useState, type MouseEvent, type ReactNode } from 'react'
import { html } from '../../lib/html'
import type { Edit } from './edit'
import { filledIn, missingOf, withNumbers, type Given } from './missing-number'
import { modelsLine } from './models-read'
import { useModels } from './models-view'
import type { Unsaved } from './save-line'
import { say } from './words'

/**
 * Sends a change of the form. `onSaved` is where the form closes. `onLost` hears that no answer came and the settings do
 * not have the change: it can still arrive.
 */
export type Save = (edit: Edit, onSaved?: () => void, onLost?: () => void) => void

export interface Saving {
  /** What was sent from this form is out. */
  readonly isOut: boolean
  readonly unsaved: Unsaved | null
  readonly save: Save
  /** Sends another change in the place of the one that was not saved. The form closes the same way. */
  readonly again: (edit: Edit) => void
  /** A number the last change was refused for, as it is written, `null` until somebody does. It goes out with the next one. */
  readonly number: string | null
  readonly writeNumber: (text: string) => void
  /** What was written there is no number. An empty field is none too, and the change goes out as it is. */
  readonly isNumberWrong: boolean
  /** A change of a field, which does nothing while what was sent from the form is out. */
  readonly field: <A extends readonly unknown[]>(change: (...args: A) => void) => (...args: A) => void
}

export function useSaving(): Saving {
  const { stored, canChange } = useModels()
  const [isOut, setIsOut] = useState(false)
  const [last, setLast] = useState<{ readonly unsaved: Unsaved; readonly onSaved: () => void; readonly onLost: () => void } | null>(null)
  const [number, writeNumber] = useState<string | null>(null)
  /** The numbers that were missing so far. One is asked for after the other, and all of them go out. */
  const given = useRef<readonly Given[]>([])
  const isOpen = useRef(false)
  useEffect(() => {
    isOpen.current = true
    return () => { isOpen.current = false }
  }, [])

  const missing = last && missingOf(stored, last.unsaved)
  const filled = missing && filledIn(missing, number)

  const save: Save = (edit, onSaved = () => {}, onLost = () => {}) => {
    if (!canChange) return
    if (filled) given.current = [...given.current, ...filled]
    writeNumber(null)
    setIsOut(true)
    setLast(null)
    void modelsLine.save(withNumbers(stored, edit, given.current), () => isOpen.current, last?.unsaved.why).then((outcome) => {
      if (!isOpen.current) return
      setIsOut(false)
      if (outcome.kind === 'saved') return onSaved()
      setLast({ unsaved: { edit, why: outcome }, onSaved, onLost })
      if (outcome.kind === 'failed' && outcome.held) onLost()
    })
  }
  return {
    isOut,
    unsaved: last?.unsaved ?? null,
    save,
    again: (edit) => save(edit, last?.onSaved, last?.onLost),
    number,
    writeNumber,
    isNumberWrong: missing !== null && filled === null && number !== null && number.trim() !== '',
    field: (change) => (...args) => { if (!isOut) change(...args) },
  }
}

const AreHeld = createContext(false)

/** Whether the fields around this one are held. A text field keeps the focus and takes no key. */
export const useAreHeld = (): boolean => useContext(AreHeld)

/**
 * The fields of a form. While what was sent from it is out they stand as they were sent: the form closes once that is
 * saved, and what somebody had changed meanwhile would be gone with it.
 */
export function Fields({ saving, children }: { readonly saving: Saving; readonly children: ReactNode }) {
  return html`
    <${AreHeld.Provider} value=${saving.isOut}>
      <div className="mdl-fields" role="group" aria-disabled=${saving.isOut ? 'true' : undefined}>${children}</div>
    <//>
  `
}

/** The button that saves a form. While the change is out it keeps the focus, and both of its words take the same room. */
export function SaveButton({ saving, label, canSave, isSmall = false, onPress }: {
  readonly saving: Saving
  readonly label: string
  /** `false` while the form is not filled in. */
  readonly canSave: boolean
  readonly isSmall?: boolean
  /** For fields that are no form of their own, as they can stand in another one. */
  readonly onPress?: (event: MouseEvent) => void
}) {
  const { canChange, isUnheard } = useModels()
  const isSaving = saving.isOut && !isUnheard
  return html`
    <button
      type=${onPress ? 'button' : 'submit'} className=${isSmall ? 'btn-primary btn-sm mdl-save' : 'btn-primary mdl-save'}
      disabled=${!canSave || saving.isNumberWrong} aria-disabled=${!canChange} onClick=${onPress}
    >
      <span aria-hidden=${isSaving}>${label}</span>
      <span aria-hidden=${!isSaving}>${say('저장하는 중', 'Saving')}</span>
    </button>
  `
}
