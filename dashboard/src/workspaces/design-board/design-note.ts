/** Why a draft was made, in the words of its Keeper. */

import { useState } from 'react'
import './design-note.css'
import { html } from '../../lib/html'

// Five or six lines on a phone, where the picture comes below them.
const AT_FIRST = 140

/** The first letters of a text, with a sign if more of them follow. */
export function beginning(text: string, most: number): string {
  const letters = [...text]
  return letters.length > most ? `${letters.slice(0, most).join('').trimEnd()}…` : text
}

/** A person came for the picture, so the rest of a long note waits until they ask for it. */
export function Note({ text }: { text: string }) {
  const [open, setOpen] = useState(false)
  const first = beginning(text, AT_FIRST)
  if (first === text) return html`<p>${text}</p>`
  return html`
    <p className="db-long-note">
      ${open ? text : first} <button type="button" aria-expanded=${open} onClick=${() => setOpen(!open)}>${open ? '접기' : '더 보기'}</button>
    </p>`
}
