/**
 * The wardrobe of the Lanes screen: one button beside the list and the patchbay.
 *
 * It names the look that is worn, and opens the pictures of all. From the list and the patchbay a press puts the look
 * on again, unless that look could not be drawn: then the pictures are the way to another.
 */

import { signal } from '@preact/signals-react'
import {
  useEffect, useId, useLayoutEffect, useRef, useState, type CSSProperties, type FocusEvent as ReactFocusEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { html } from '../../../lib/html'
import { isDismissEscape, isUnmodifiedKeyDown } from '../../../lib/keyboard'
import { FIRST_LANES_PICTURE, LANES_LOOK_PREFS } from '../../../lib/user-prefs'
import { viewportWidth } from '../../../shell/shell-state'
import { LOOKS, type LookEntry, type LookId } from '../../../flow-views/catalogue'
import './look-frame.css'
import './look-picker.css'

/** The colours a look gives to what the screen draws around it. */
export function dressOf({ ground, ink, accent }: LookEntry): CSSProperties & Readonly<Record<`--lk-${string}`, string>> {
  return { '--lk-ground': ground, '--lk-ink': ink, '--lk-accent': accent }
}

const IDS = LANES_LOOK_PREFS.filter((id): id is LookId => id !== 'list')
const TILE_PX = 168
const GAP_PX = 12
const EDGE_PX = 12

/** As many side by side as the window has room for, and as many in each row as in the others. */
function inARow(count: number, width: number): number {
  const room = Math.max(1, Math.floor((width - 2 * EDGE_PX - GAP_PX) / (TILE_PX + GAP_PX)))
  return Math.ceil(count / Math.ceil(count / room))
}

/** The look worn last in this tab, to come back to from the list. */
const wornLast = signal<LookId | null>(null)

const Small = ({ look }: { readonly look: LookEntry }) => html`<img src=${look.small} alt="" draggable=${false} />`

function nextTile(key: string, at: number, count: number, across: number): number | null {
  const to = key === 'ArrowRight' ? at + 1 : key === 'ArrowLeft' ? at - 1
    : key === 'ArrowDown' ? at + across : key === 'ArrowUp' ? at - across
    : key === 'Home' ? 0 : key === 'End' ? count - 1 : null
  return to === null ? null : to >= 0 && to < count ? to : at
}

export function LookPicker({ chosen, worn, failed, onChoose }: {
  /** The look the reader chose. Null while they chose the list. */
  readonly chosen: LookId | null
  /** Whether that look is on the screen. */
  readonly worn: boolean
  /** Whether it could not be drawn. */
  readonly failed: boolean
  readonly onChoose: (id: LookId) => void
}) {
  const [open, setOpen] = useState(false)
  const width = open ? viewportWidth.value : 0
  // CSS and arrow keys use the very same live column count.
  const across = open ? inARow(IDS.length, width) : null
  const shut = () => setOpen(false)
  const box = useRef<HTMLDivElement>(null)
  const button = useRef<HTMLButtonElement>(null)
  const panel = useRef<HTMLDivElement>(null)
  const panelId = useId()
  useEffect(() => { if (chosen !== null) wornLast.value = chosen }, [chosen])
  const named = chosen ?? wornLast.value ?? FIRST_LANES_PICTURE
  const opens = worn || failed

  useLayoutEffect(() => {
    if (!open || panel.current === null) return
    // It hangs from the button, and moves to the left where the window ends.
    const from = box.current?.getBoundingClientRect().left ?? 0
    panel.current.style.left = `${Math.min(0, width - EDGE_PX - from - panel.current.offsetWidth)}px`
  }, [open, width, named])
  useLayoutEffect(() => {
    if (!open || panel.current === null) return
    const tiles = [...panel.current.querySelectorAll('button')]
    const at = tiles.find((tile) => tile.getAttribute('aria-pressed') === 'true') ?? tiles[0]
    at?.focus({ preventScroll: true })
  }, [open])
  useEffect(() => {
    if (!open) return undefined
    const onPress = (event: PointerEvent) => {
      if (box.current !== null && !event.composedPath().includes(box.current)) setOpen(false)
    }
    window.addEventListener('pointerdown', onPress, true)
    return () => window.removeEventListener('pointerdown', onPress, true)
  }, [open])

  const onKeyDown = (event: ReactKeyboardEvent) => {
    if (across === null) return
    if (isDismissEscape(event)) {
      event.preventDefault()
      shut()
      button.current?.focus()
      return
    }
    const tiles = [...panel.current?.querySelectorAll<HTMLElement>('button') ?? []]
    const at = tiles.findIndex((tile) => tile === event.target)
    const next = at === -1 || !isUnmodifiedKeyDown(event) ? null : nextTile(event.key, at, tiles.length, across)
    if (next === null) return
    event.preventDefault()
    tiles[next]?.focus()
  }
  // Safari gives a pressed button no focus. It goes to the nearest box that can have it, so this one can: past it, the
  // pictures would close under the press.
  return html`
    <div
      ref=${box}
      className="lk-wardrobe"
      tabIndex=${-1}
      onKeyDown=${onKeyDown}
      onBlur=${({ relatedTarget }: ReactFocusEvent) => {
        if (relatedTarget instanceof Node && !box.current?.contains(relatedTarget)) shut()
      }}
    >
      <button
        ref=${button}
        type="button"
        className="ln-view-btn"
        data-testid=${opens ? 'lanes-looks' : `lanes-look-${named}`}
        aria-pressed=${worn}
        aria-expanded=${opens || open ? open : undefined}
        aria-controls=${open ? panelId : undefined}
        onClick=${() => { if (open) shut(); else if (opens) setOpen(true); else onChoose(named) }}
      >
        <span className="lk-swatch" style=${dressOf(LOOKS[named])} aria-hidden="true"><${Small} look=${LOOKS[named]} /></span>
        ${LOOKS[named].name}
        ${opens && html`<span className="lk-chevron" aria-hidden="true"></span>`}
      </button>
      ${open && html`
        <div
          ref=${panel}
          id=${panelId}
          className="lk-looks"
          role="group"
          aria-label="모습"
          style=${{ '--lk-in-a-row': across, '--lk-tile': `${TILE_PX}px`, '--lk-gap': `${GAP_PX}px`, '--lk-edge': `${EDGE_PX}px` }}
        >
          ${IDS.map((id) => html`
            <button
              key=${id}
              type="button"
              className="lk-look"
              style=${dressOf(LOOKS[id])}
              data-testid=${`lanes-look-${id}`}
              aria-pressed=${chosen === id}
              onClick=${() => onChoose(id)}
            >
              <${Small} look=${LOOKS[id]} />
              <span>${LOOKS[id].name}</span>
            </button>
          `)}
        </div>
      `}
    </div>
  `
}
