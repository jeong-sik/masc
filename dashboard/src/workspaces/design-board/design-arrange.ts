/** A placement is a suggestion on the original picture. Nothing is written until the person leaves a pin. */
import { computed, signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import { useEffect, useLayoutEffect, useRef, type ChangeEvent, type KeyboardEvent, type PointerEvent } from 'react'
import { html } from '../../lib/html'
import { isAtMostShifted, isDismissEscape } from '../../lib/keyboard'
import type { MeasuredElement, Shot } from './design-answers'
import { edgesFrom, openPull, type Pointer, type Pull } from './design-edge'
import type { Point } from './design-elements'
import { boxOn, nameOf, shiftedPixel, tidy, type Inspection } from './design-inspect'
import { received } from './design-leaf'
import { pointOn, type Reveal } from './design-pin-handle'
import type { Shelf } from './design-pictures'
import './design-arrange.css'

const PLACEMENT = {
  same: '그룹과 겹침 유지',
  front: '같은 그룹에서 한 단계 앞으로',
  back: '같은 그룹에서 한 단계 뒤로',
  lift: '그룹 밖으로 꺼내 그 그룹 바로 다음에 배치',
} as const

interface Proposal extends Point {
  readonly placement: keyof typeof PLACEMENT
  readonly reuse: boolean
}

const original: Proposal = { x: 0, y: 0, placement: 'same', reuse: false }

export interface Arrangement {
  readonly target: MeasuredElement
  readonly parents: readonly MeasuredElement[]
  readonly edit: Signal<Proposal | null>
  /** Only for the coordinates while dragging. Never part of a submitted note. */
  readonly preview: Signal<Point | null>
  readonly open: ReadonlySignal<boolean>
  readonly displaced: ReadonlySignal<boolean>
  toggle(): void
  readonly words: ReadonlySignal<string>
  readonly ready: ReadonlySignal<boolean>
}

/** What the pointer carried away from its place. The proposal stays with that element: cancelled once, it does not come back
 *  with the next look at it. */
export interface Carried {
  readonly mark: string
  readonly edit: Signal<Proposal | null>
}
export const carriedBy = (mark: string, { x, y }: Point): Carried => ({ mark, edit: signal<Proposal | null>({ ...original, x, y }) })

// Each inspection belongs to one point, one drawing and one selected ancestor.
// Returning to the same coordinates on another drawing must not revive a proposal.
export function arrange(
  { item, path }: Extract<Inspection, { kind: 'found' }>, beforeToggle: () => void, carried?: Carried,
): Arrangement {
  const selection = { target: item, parents: path.slice(0, path.indexOf(item)) }
  const edit = carried?.mark === item.mark ? carried.edit : signal<Proposal | null>(null)
  // The other pins only need to know which handle to show. The submit
  // button only needs to know whether the proposal has anything to say.
  const open = computed(() => edit.value !== null)
  const displaced = computed(() => {
    const by = edit.value
    return by !== null && (by.x !== 0 || by.y !== 0)
  })
  const words = computed(() => edit.value ? suggested(selection, edit.value) : '')
  const ready = computed(() => words.value !== '')
  function toggle() {
    beforeToggle()
    edit.value = open.peek() ? null : original
  }
  return { ...selection, edit, open, displaced, words, ready, toggle, preview: signal<Point | null>(null) }
}

/** Keep an item on the page. An edge already cut off must not jump when the other axis moves. */
function offset(start: number, size: number, limit: number, by: number) {
  const first = Math.min(0, Math.ceil(-start))
  const last = Math.max(0, Math.floor(limit - start - size))
  return Math.max(first, Math.min(last, Math.round(by)))
}

/** How far a box goes when it is drawn so far. */
export const shiftOf = ({ x, y, width, height }: MeasuredElement, shot: Shot, by: Point): Point =>
  ({ x: offset(x, width, shot.width, by.x), y: offset(y, height, shot.height, by.y) })

/** Scrolls the stage on for an element that is held at its edge, until it is at the end of the page and that is in sight. */
export function pullFor(sheet: HTMLElement, item: MeasuredElement, shot: Shot, { from, by, ...hand }: {
  /** Where it was pressed. */
  from: Pointer
  pointer: () => Pointer
  /** How far it is from its place. */
  by: () => Point | null
  follow: () => void
}): Pull | null {
  const edges = edgesFrom(sheet, from)
  return edges && openPull(edges, {
    ...hand,
    isAtEnd(axis, way) {
      const now = by()
      if (now === null) return true
      if (shiftOf(item, shot, { x: now.x, y: now.y, [axis]: now[axis] + way })[axis] !== now[axis]) return false
      // Held by its middle, an element at the end of the page is still half beyond the edge of the stage.
      const page = sheet.getBoundingClientRect(), { area } = edges
      if (axis === 'x') return way < 0 ? page.left >= area.left : page.right <= area.right
      return way < 0 ? page.top >= area.top : page.bottom <= area.bottom
    },
  })
}

function move({ target, edit }: Arrangement, shot: Shot, by: Point) {
  const before = edit.peek()
  if (!before) return
  const { x, y } = shiftOf(target, shot, by)
  if (x !== before.x || y !== before.y) edit.value = { ...before, x, y }
}

export const STEP: Readonly<Record<string, Point>> = {
  ArrowUp: { x: 0, y: -1 }, ArrowDown: { x: 0, y: 1 },
  ArrowLeft: { x: -1, y: 0 }, ArrowRight: { x: 1, y: 0 },
}
export const LARGE_STEP = 10

interface Drag {
  readonly id: number
  readonly point: Point
  readonly start: Point
  readonly pull: Pull | null
  clientX: number
  clientY: number
  frame: number | null
}

/** Pointer coordinates are in the visible page. The proposal is in unscaled drawing pixels. */
function pointer(piece: HTMLElement | null, shot: Shot, { clientX, clientY }: Pick<Drag, 'clientX' | 'clientY'>): Point | null {
  const box = piece?.parentElement?.getBoundingClientRect()
  return box ? pointOn(shot, box, clientX, clientY) : null
}

const translation = ({ x, y }: Point, scale: number) => `${x * scale}px ${y * scale}px`

/** The part of the picture that lies in this box, at some way from its place. */
export function pieceOf(shelf: Shelf, shot: Shot, scale: number, item: MeasuredElement, by?: Point) {
  const picture = received(shelf.picture(shot.picture))
  return {
    ...boxOn(shot, item),
    translate: by && translation(by, scale),
    backgroundImage: picture?.kind === 'here' ? `url("${picture.url}")` : undefined,
    backgroundPosition: `${-item.x * scale}px ${-item.y * scale}px`,
    backgroundSize: `${shot.width * scale}px ${shot.height * scale}px`,
  }
}

/** What the pointer carries, before it is let go. Its place is told from the box `around` it, or else from the page. */
export function InTheAir({ shelf, item, around, shot, by, scale, preview }: {
  shelf: Shelf; item: MeasuredElement; around?: MeasuredElement; shot: Shot; by: ReadonlySignal<Point>; scale: number
  preview?: Signal<Point | null>
}) {
  const piece = useRef<HTMLSpanElement>(null)
  const position = useRef<HTMLSpanElement>(null)
  // The crop and its outline stay the same for the whole drag. Only the
  // translation and the coordinates follow each sample, including edge scroll.
  useLayoutEffect(() => {
    const box = piece.current, label = position.current
    if (!box || !label) return
    const stop = by.subscribe(shift => {
      const x = shiftedPixel(item.x, shift.x), y = shiftedPixel(item.y, shift.y)
      box.style.translate = translation(shift, scale)
      label.style.left = `clamp(0px, ${x * scale}px, 100% - 12em)`
      label.style.top = `clamp(0px, ${y * scale}px - 2.4em, 100% - 2em)`
      label.textContent = `X ${tidy(x - (around?.x ?? 0))}　Y ${tidy(y - (around?.y ?? 0))}`
      if (preview) preview.value = { x, y }
    })
    return () => {
      stop()
      if (preview) preview.value = null
    }
  }, [by, item, around, scale, preview])
  return html`
    <span className="db-move-preview db-in-the-air" aria-hidden="true">
      <span className="db-move-box" data-lifted="true" ref=${piece} style=${pieceOf(shelf, shot, scale, item)}></span>
      <span className="db-drag-at" ref=${position}></span>
    </span>`
}

/** The sign on a handle that moves an element. */
export const MoveSign = () => html`
  <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 2v20M2 12h20M8 6l4-4 4 4M8 18l4 4 4-4M6 8l-4 4 4 4M18 8l4 4-4 4" /></svg>`

export function MoveHandle({ shelf, arrangement, shot, at, scale, reveal }: {
  shelf: Shelf; arrangement: Arrangement; shot: Shot; at: Point; scale: number
  reveal: Reveal
}) {
  const { target, edit } = arrangement
  const piece = useRef<HTMLButtonElement>(null)
  const grip = useRef<HTMLSpanElement>(null)
  const drag = useRef<Drag | null>(null)
  const release = () => {
    if (drag.current?.frame != null) cancelAnimationFrame(drag.current.frame)
    drag.current?.pull?.end()
    drag.current = null
    delete piece.current?.dataset.lifted
  }
  useEffect(() => {
    // A late measurement can open the proposal while the author is typing.
    // The explicit placement button is also in the panel. Activating it
    // should hand the arrow keys to the selected element.
    if (piece.current?.ownerDocument.activeElement?.matches('.db-words')) return release
    piece.current?.focus({ preventScroll: true })
    const stop = reveal(grip.current)
    return () => {
      stop?.()
      release()
    }
  }, [arrangement, reveal])
  const current = edit.value
  if (!current) return null
  const down = (event: PointerEvent<HTMLButtonElement>) => {
    if (!event.isPrimary || event.button !== 0 || drag.current) return
    // A finger on the rest of the piece scrolls the page.
    if (event.pointerType === 'touch' && !grip.current?.contains(event.target as Node)) return
    const sheet = event.currentTarget.parentElement
    const point = pointer(event.currentTarget, shot, event)
    if (!sheet || !point) return
    event.currentTarget.setPointerCapture(event.pointerId)
    event.currentTarget.dataset.lifted = 'true'
    const held: Drag = {
      id: event.pointerId, point, start: current, clientX: event.clientX, clientY: event.clientY, frame: null,
      pull: pullFor(sheet, target, shot, {
        from: event, pointer: () => held, by: () => edit.peek(), follow: () => place(held),
      }),
    }
    drag.current = held
  }
  const place = (held: Drag, at: Pick<Drag, 'clientX' | 'clientY'> = held) => {
    const to = pointer(piece.current, shot, at)
    if (to) move(arrangement, shot, { x: held.start.x + to.x - held.point.x, y: held.start.y + to.y - held.point.y })
  }
  // A burst of samples needs one measurement and one change to the live
  // description. Never wait on a frame for the release coordinate.
  const slide = (event: PointerEvent<HTMLButtonElement>) => {
    const held = drag.current
    if (!held || event.pointerId !== held.id) return
    held.clientX = event.clientX
    held.clientY = event.clientY
    held.pull?.moved()
    if (held.frame !== null) return
    held.frame = requestAnimationFrame(() => {
      held.frame = null
      if (drag.current === held) place(held)
    })
  }
  const drop = (event: PointerEvent<HTMLButtonElement>) => {
    const held = drag.current
    if (!held || event.pointerId !== held.id) return
    release()
    place(held, event)
  }
  const giveUp = (held: Drag) => {
    release()
    move(arrangement, shot, held.start)
  }
  const cancel = (event: PointerEvent<HTMLButtonElement>) => {
    if (drag.current?.id === event.pointerId) giveUp(drag.current)
  }
  const key = (event: KeyboardEvent<HTMLButtonElement>) => {
    if (drag.current !== null) {
      // This ends the move and not the proposal, which the board would close.
      if (!isDismissEscape(event)) return
      event.preventDefault()
      event.stopPropagation()
      giveUp(drag.current)
      return
    }
    const step = STEP[event.key]
    if (!step || !isAtMostShifted(event)) return
    event.preventDefault()
    const pace = event.shiftKey ? LARGE_STEP : 1
    move(arrangement, shot, { x: current.x + step.x * pace, y: current.y + step.y * pace })
  }
  return html`
    <span className="db-move-preview">
      <button type="button" ref=${piece} className="db-move-box" data-in-hand="true"
        aria-label="선택한 요소 이동" title="끌어서 이동 · 방향키 1px · Shift와 방향키 10px"
        style=${pieceOf(shelf, shot, scale, target, current)}
        onPointerDown=${down} onPointerMove=${slide} onPointerUp=${drop}
        onPointerCancel=${cancel} onLostPointerCapture=${cancel} onKeyDown=${key}>
        <span ref=${grip} className="db-move-grip" style=${{ left: (at.x - target.x) * scale, top: (at.y - target.y) * scale }}>
          <${MoveSign} />
        </span>
      </button>
    </span>`
}

/** Whoever reads this sees the path of the element. The word itself has its mark. */
function suggested({ target, parents }: Pick<Arrangement, 'target' | 'parents'>, change: Proposal): string {
  const requests: string[] = []
  if (change.x) requests.push(`${change.x > 0 ? '오른쪽' : '왼쪽'} ${Math.abs(change.x)}px`)
  if (change.y) requests.push(`${change.y > 0 ? '아래' : '위'} ${Math.abs(change.y)}px`)
  if (change.placement !== 'same') requests.push(PLACEMENT[change.placement])
  if (change.reuse) requests.push(target.part ? `「${target.part}」 부품 재사용` : '다시 쓸 수 있는 부품으로 만들기')
  if (!requests.length) return ''
  return `「${[...parents, target].map(nameOf).join(' › ')}」 ${requests.join(' · ')}`
}

export function ArrangeToggle({ arrangement }: { arrangement: Arrangement }) {
  const open = arrangement.open.value
  return html`
    <button type="button" className="db-arrange-toggle" aria-expanded=${open}
      onClick=${arrangement.toggle}>${open ? '제안 취소' : '배치·부품 제안'}</button>`
}

export function ArrangeOptions({ arrangement }: { arrangement: Arrangement }) {
  const { parents, target, edit } = arrangement
  const change = edit.value
  if (!change) return null
  return html`
    <div className="db-arrange" role="group" aria-label="배치와 부품 제안">
      <p role="status">${arrangement.words.value || '끌거나 방향키로 옮겨 보세요.'}</p>
      ${parents.length > 0 && html`
        <select aria-label="그룹과 겹치는 순서" value=${change.placement}
          onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => {
            const placement = currentTarget.value
            if (placement === 'front' || placement === 'back' || placement === 'same' || (placement === 'lift' && parents.length > 1)) {
              edit.value = { ...change, placement }
            }
          }}>
          ${Object.entries(PLACEMENT).map(([value, label]) => (value !== 'lift' || parents.length > 1)
            && html`<option key=${value} value=${value}>${label}</option>`)}
        </select>`}
      <label><input type="checkbox" checked=${change.reuse}
        onChange=${() => { edit.value = { ...change, reuse: !change.reuse } }} />
        ${target.part ? '이 부품 재사용' : '부품으로 만들기'}</label>
    </div>`
}
