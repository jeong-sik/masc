/**
 * From the list and the patchbay, the name reopens the last picture. The arrow lets a reader pick another
 * without mounting the first one. Within a picture the whole button opens the gallery for browsing.
 */

import { signal } from '@preact/signals-react'
import {
  useEffect, useId, useLayoutEffect, useRef, useState, type CSSProperties, type FocusEvent as ReactFocusEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { html } from '../../../lib/html'
import { isDismissEscape, isUnmodifiedKeyDown } from '../../../lib/keyboard'
import { THEMES } from '../../../lib/appearance-names'
import { FLOW_VIEW_IDS as IDS } from '../../../lib/flow-view-ids'
import { FIRST_LANES_PICTURE } from '../../../lib/user-prefs'
import { viewportHeight, viewportWidth } from '../../../shell/shell-state'
import { LOOKS, type LookEntry, type LookId } from '../../../flow-views/catalogue'
import './look-frame.css'
import './look-picker.css'

/** The colours a look gives to what the screen draws around it. */
export function dressOf(
  { ground, ink, accent, id }: LookEntry & { readonly id?: LookId },
  lookId: LookId | undefined = id,
): CSSProperties & Readonly<Record<`--lk-${string}`, string>> {
  const scheme = lookId !== undefined && Object.hasOwn(THEMES, lookId) ? THEMES[lookId].scheme : undefined
  return {
    '--lk-ground': ground,
    '--lk-ink': ink,
    '--lk-accent': accent,
    ...(scheme !== undefined ? { colorScheme: scheme } : {}),
  }
}

const TILE_PX = 168
const GAP_PX = 12
const EDGE_PX = 12
const COMPACT_WIDTH_PX = 420

/** As many side by side as the window has room for, and as many in each row as in the others. */
function inARow(count: number, width: number): number {
  if (count <= 1) return 1
  const room = width > 0 && width <= COMPACT_WIDTH_PX
    ? 2
    : Math.max(1, Math.floor((width - 2 * EDGE_PX - GAP_PX) / (TILE_PX + GAP_PX)))
  return Math.ceil(count / Math.ceil(count / room))
}

/** Bottom edge available to the dropdown, clearing `.ap-mobile-bar` and `.ap-main` safe-area padding. */
function availableBottom(menu: HTMLElement, fallbackHeight: number): number {
  let bottom = fallbackHeight
  const main = menu.closest('.ap-main')
  if (main !== null) {
    const rect = main.getBoundingClientRect()
    if (rect.height > 0) {
      const padBottom = Number.parseFloat(getComputedStyle(main).paddingBottom) || 0
      bottom = Math.min(bottom, rect.bottom - padBottom)
    }
  }
  const mobileBar = menu.ownerDocument.querySelector('.ap-mobile-bar')
  if (mobileBar !== null) {
    const rect = mobileBar.getBoundingClientRect()
    if (rect.height > 0 && rect.top > 0) {
      bottom = Math.min(bottom, rect.top)
    }
  }
  return bottom
}

/** Scroll only the picker when focus returns to a tile below the fold. */
function revealTile(panel: HTMLElement, tile: HTMLElement) {
  const top = tile.offsetTop - GAP_PX
  const bottom = tile.offsetTop + tile.offsetHeight + GAP_PX
  if (top < panel.scrollTop) panel.scrollTop = top
  else if (bottom > panel.scrollTop + panel.clientHeight) panel.scrollTop = bottom - panel.clientHeight
}

/** The look worn last in this tab, to come back to from the list. */
const wornLast = signal<LookId | null>(null)

const Small = ({ look }: { readonly look: LookEntry }) =>
  html`<img src=${look.small} alt="" draggable=${false} loading="lazy" decoding="async" />`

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
  const [barWidth, setBarWidth] = useState<number | null>(null)
  const width = open ? viewportWidth.value : 0
  const height = open ? viewportHeight.value : 0
  const measuredWidth = barWidth ?? width
  // CSS and arrow keys use the very same live column count.
  const across = open ? inARow(IDS.length, measuredWidth) : null
  const compact = open && measuredWidth > 0 && measuredWidth <= COMPACT_WIDTH_PX
  const shut = () => setOpen(false)
  const box = useRef<HTMLDivElement>(null)
  const button = useRef<HTMLButtonElement>(null)
  const arrow = useRef<HTMLButtonElement>(null)
  const panel = useRef<HTMLDivElement>(null)
  const panelId = useId()
  useEffect(() => { if (chosen !== null) wornLast.value = chosen }, [chosen])
  const named = chosen ?? wornLast.value ?? FIRST_LANES_PICTURE
  const opens = worn || failed

  useLayoutEffect(() => {
    const menu = panel.current
    if (!open || !menu) return
    let bar: Element | null = null
    const main = menu.closest('.ap-main')
    const place = () => {
      // The view bar can change size even with the window held still.
      // Measure the containing block, outside the entrance animation.
      if (bar !== menu.offsetParent) {
        if (bar) layout.unobserve(bar)
        bar = menu.offsetParent
        if (bar) layout.observe(bar)
      }
      setBarWidth(bar?.clientWidth || null)
      const top = bar ? bar.getBoundingClientRect().top + bar.clientTop : 0
      const bottom = availableBottom(menu, height)
      menu.style.maxHeight = `${Math.max(0, bottom - top - menu.offsetTop - EDGE_PX)}px`
      const focused = document.activeElement
      if (focused instanceof HTMLButtonElement && menu.contains(focused)) revealTile(menu, focused)
    }
    const layout = new ResizeObserver(place)
    layout.observe(menu)
    if (main) layout.observe(main)
    place()
    return () => layout.disconnect()
  }, [open, width, height, named, worn, failed])
  useLayoutEffect(() => {
    if (!open || panel.current === null) return
    const tiles = [...panel.current.querySelectorAll('button')]
    const at = tiles[IDS.indexOf(named)] ?? tiles[0]
    if (at !== undefined) {
      at.focus({ preventScroll: true })
      revealTile(panel.current, at)
    }
  }, [open, named])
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
      const trigger = arrow.current ?? button.current
      trigger?.focus()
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
        data-testid=${opens ? 'lanes-looks' : open ? 'lanes-reopen-look' : `lanes-look-${named}`}
        aria-pressed=${worn}
        aria-expanded=${opens ? open : undefined}
        aria-controls=${opens && open ? panelId : undefined}
        onClick=${() => {
          if (opens) setOpen(!open)
          else {
            shut()
            onChoose(named)
          }
        }}
      >
        <span className="lk-swatch" style=${dressOf(LOOKS[named], named)} aria-hidden="true"><${Small} look=${LOOKS[named]} /></span>
        ${LOOKS[named].name}
        ${opens && html`<span className="lk-chevron" aria-hidden="true"></span>`}
      </button>
      ${!opens && html`
        <button
          ref=${arrow}
          type="button"
          className="ln-view-btn lk-choose"
          aria-label="그림 선택"
          title="그림 선택"
          aria-expanded=${open}
          aria-controls=${open ? panelId : undefined}
          onClick=${() => setOpen(!open)}
        >
          <span className="lk-chevron" aria-hidden="true"></span>
        </button>
      `}
      ${open && html`
        <div
          ref=${panel}
          id=${panelId}
          className="lk-looks"
          data-compact=${compact ? 'true' : undefined}
          role="group"
          aria-label="모습"
          style=${{ '--lk-in-a-row': across, '--lk-tile': `${TILE_PX}px`, '--lk-gap': `${GAP_PX}px`, '--lk-edge': `${EDGE_PX}px` }}
        >
          ${IDS.map((id) => html`
            <button
              key=${id}
              type="button"
              className="lk-look"
              style=${dressOf(LOOKS[id], id)}
              data-testid=${`lanes-look-${id}`}
              aria-pressed=${chosen === id}
              aria-label=${LOOKS[id].name}
              aria-describedby=${`${panelId}-order-${id}`}
              onClick=${() => {
                if (!opens) {
                  shut()
                  button.current?.focus({ preventScroll: true })
                }
                onChoose(id)
              }}
            >
              <${Small} look=${LOOKS[id]} />
              <span>
                ${LOOKS[id].name}
                <small id=${`${panelId}-order-${id}`}>흐름 · ${LOOKS[id].order.label}</small>
              </span>
            </button>
          `)}
        </div>
      `}
    </div>
  `
}
