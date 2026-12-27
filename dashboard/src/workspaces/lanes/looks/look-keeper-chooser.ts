/** The Keepers by face and name, for a line that is laid without a drag. */

import { useEffect, useLayoutEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { html } from '../../../lib/html'
import { isDismissEscape, isSubmitEnter } from '../../../lib/keyboard'
import { matchesSearchQuery } from '../../../lib/shortcut-search'
import { ACTIVITY_WORD } from '../../../lib/keeper-activity'
import { Face } from './look-parts'
import type { Faces } from '../../../flow-views/open-stage'
import type { SceneKeeper } from '../../../flow-views/scene'

export function KeeperChooser({ keepers, faces, refusal, onChoose, onClose, label, autoFocus = true }: {
  readonly label: string
  readonly autoFocus?: boolean
  readonly keepers: readonly SceneKeeper[]
  readonly faces: Faces
  /** Why this Keeper cannot be chosen. Null when it can. */
  readonly refusal: (keeper: string) => string | null
  readonly onChoose: (keeper: string) => void
  readonly onClose: () => void
}) {
  const [query, setQuery] = useState('')
  const field = useRef<HTMLInputElement>(null)
  useEffect(() => { if (autoFocus) field.current?.focus({ preventScroll: true }) }, [autoFocus])
  // The card hangs by a corner, so a list that grows shorter would pull the field away from the hand.
  const list = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => { if (list.current !== null) list.current.style.minHeight = `${list.current.offsetHeight}px` }, [])

  const asked = query.trim()
  const rows = keepers
    .filter((keeper) => asked === '' || matchesSearchQuery(asked, [keeper.name, keeper.group]))
    .map(({ name, activity }) => ({ name, stopped: activity === 'down', refused: refusal(name) }))
  const free = rows.filter((row) => row.refused === null)
  const refused = rows.filter((row) => row.refused !== null)
  const reasons = new Set(refused.map((row) => row.refused))
  // The disabled results still count. A blocked exact name must never
  // submit its first enabled neighbour, even if that neighbour is alone.
  const target = rows.length === 1 ? rows[0] : rows.find(row => row.name === asked)
  return html`
    <div
      className="lk-chooser"
      role="group"
      aria-label=${label}
      onKeyDown=${(event: ReactKeyboardEvent) => {
        if (!isDismissEscape(event)) return
        event.preventDefault()
        onClose()
      }}
    >
      <input
        ref=${field}
        type="text"
        className="lk-field"
        aria-label="Keeper 이름"
        placeholder="Keeper 이름"
        value=${query}
        onInput=${(event: SyntheticEvent<HTMLInputElement>) => setQuery(event.currentTarget.value)}
        onKeyDown=${(event: ReactKeyboardEvent) => {
          if (!isSubmitEnter(event)) return
          // The focus moves to a button now, and this Enter would press it.
          event.preventDefault()
          if (!event.repeat && asked !== '' && target?.refused === null) onChoose(target.name)
        }}
      />
      <div ref=${list}>${free.length === 0 && reasons.size === 1
        ? html`<p className="lk-soft">${[...reasons][0]}</p>`
        : html`
            <ul className="lk-keepers">
              ${[...free, ...refused].map(({ name, stopped, refused: why }) => html`
                <li key=${name}>
                  <button type="button" disabled=${why !== null} onClick=${() => onChoose(name)}>
                    <${Face} name=${name} faces=${faces} />
                    <span>${name}${why !== null ? html`<small>${why}</small>` : stopped && html`<small>${ACTIVITY_WORD.down}</small>`}</span>
                  </button>
                </li>
              `)}
            </ul>
          `}</div>
      <footer className="lk-foot"><button type="button" className="lk-quiet" onClick=${onClose}>취소</button></footer>
    </div>
  `
}
