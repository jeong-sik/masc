/** A placement is a suggestion on the original picture. Nothing is written until the person leaves a pin. */
import { computed, signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import { useEffect, useRef, type ChangeEvent, type KeyboardEvent, type PointerEvent } from 'react'
import { html } from '../../lib/html'
import type { MeasuredElement, Shot } from './design-answers'
import { nameOf, type Inspection } from './design-inspect'
import './design-arrange.css'

type Point = { readonly x: number; readonly y: number }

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
  readonly open: ReadonlySignal<boolean>
  readonly words: ReadonlySignal<string>
  readonly ready: ReadonlySignal<boolean>
}

// Each inspection belongs to one point, one drawing and one selected ancestor.
// Returning to the same coordinates on another drawing must not revive a proposal.
export function arrange({ item, path }: Extract<Inspection, { kind: 'found' }>): Arrangement {
  const selection = { target: item, parents: path.slice(0, path.indexOf(item)) }
  const edit = signal<Proposal | null>(null)
  // The other pins only need to know which handle to show. The submit
  // button only needs to know whether the proposal has anything to say.
  const open = computed(() => edit.value !== null)
  const words = computed(() => edit.value ? suggested(selection, edit.value) : '')
  const ready = computed(() => words.value !== '')
  return { ...selection, edit, open, words, ready }
}

/** Keep an item on the page. An edge already cut off must not jump when the other axis moves. */
function offset(start: number, size: number, limit: number, by: number) {
  const first = Math.min(0, Math.ceil(-start))
  const last = Math.max(0, Math.floor(limit - start - size))
  return Math.max(first, Math.min(last, Math.round(by)))
}

function move({ target, edit }: Arrangement, shot: Shot, x: number, y: number) {
  const before = edit.peek()
  if (!before) return
  const left = offset(target.x, target.width, shot.width, x)
  const top = offset(target.y, target.height, shot.height, y)
  if (left !== before.x || top !== before.y) edit.value = { ...before, x: left, y: top }
}

const STEP: Readonly<Record<string, Point>> = {
  ArrowUp: { x: 0, y: -1 }, ArrowDown: { x: 0, y: 1 },
  ArrowLeft: { x: -1, y: 0 }, ArrowRight: { x: 1, y: 0 },
}
const LARGE_STEP = 10

interface Drag {
  readonly id: number
  readonly point: Point
  readonly start: Point
  clientX: number
  clientY: number
  frame: number | null
}

/** Pointer coordinates are in the visible page. The proposal is in unscaled drawing pixels. */
function pointer(grip: HTMLButtonElement | null, shot: Shot, event: Pick<Drag, 'clientX' | 'clientY'>): Point | null {
  const box = grip?.parentElement?.getBoundingClientRect()
  if (!box || !box.width || !box.height) return null
  return {
    x: (event.clientX - box.left) * shot.width / box.width,
    y: (event.clientY - box.top) * shot.height / box.height,
  }
}

export function MoveHandle({ arrangement, shot, at, scale }: { arrangement: Arrangement; shot: Shot; at: Point; scale: number }) {
  const { target, edit } = arrangement
  const grip = useRef<HTMLButtonElement>(null)
  const drag = useRef<Drag | null>(null)
  const release = () => {
    if (drag.current?.frame != null) cancelAnimationFrame(drag.current.frame)
    drag.current = null
  }
  useEffect(() => {
    grip.current?.focus({ preventScroll: true })
    grip.current?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
    return release
  }, [arrangement])
  const current = edit.value
  if (!current) return null
  const down = (event: PointerEvent<HTMLButtonElement>) => {
    if (!event.isPrimary || event.button !== 0 || drag.current) return
    const point = pointer(event.currentTarget, shot, event)
    if (!point) return
    event.currentTarget.setPointerCapture(event.pointerId)
    drag.current = { id: event.pointerId, point, start: current, clientX: event.clientX, clientY: event.clientY, frame: null }
  }
  const place = (held: Drag, at: Pick<Drag, 'clientX' | 'clientY'> = held) => {
    const to = pointer(grip.current, shot, at)
    if (to) move(arrangement, shot, held.start.x + to.x - held.point.x, held.start.y + to.y - held.point.y)
  }
  // A burst of samples needs one measurement and one change to the live
  // description. Never wait on a frame for the release coordinate.
  const slide = (event: PointerEvent<HTMLButtonElement>) => {
    const held = drag.current
    if (!held || event.pointerId !== held.id) return
    held.clientX = event.clientX
    held.clientY = event.clientY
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
  const cancel = (event: PointerEvent<HTMLButtonElement>) => {
    const held = drag.current
    if (!held || held.id !== event.pointerId) return
    release()
    move(arrangement, shot, held.start.x, held.start.y)
  }
  const key = (event: KeyboardEvent<HTMLButtonElement>) => {
    const step = STEP[event.key]
    if (!step || drag.current || event.ctrlKey || event.altKey || event.metaKey) return
    event.preventDefault()
    const pace = event.shiftKey ? LARGE_STEP : 1
    move(arrangement, shot, current.x + step.x * pace, current.y + step.y * pace)
  }
  const across = (x: number) => `${x * 100 / shot.width}%`
  const downPage = (y: number) => `${y * 100 / shot.height}%`
  const transform = `translate(${current.x * scale}px, ${current.y * scale}px)`
  return html`
    <span className="db-move-preview">
      <span className="db-move-box" aria-hidden="true" style=${{
        transform, left: across(target.x), top: downPage(target.y), width: across(target.width), height: downPage(target.height),
      }}></span>
      <button type="button" ref=${grip} className="db-move-grip" data-in-hand="true"
        aria-label="선택한 요소 이동" title="끌어서 이동 · 방향키 1px · Shift와 방향키 10px"
        style=${{ transform, left: across(at.x), top: downPage(at.y) }}
        onPointerDown=${down} onPointerMove=${slide} onPointerUp=${drop}
        onPointerCancel=${cancel} onLostPointerCapture=${cancel} onKeyDown=${key}>
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 2v20M2 12h20M8 6l4-4 4 4M8 18l4 4 4-4M6 8l-4 4 4 4M18 8l4 4-4 4" /></svg>
      </button>
    </span>`
}

/** The selection is explicit because the pin itself still identifies the innermost hit. */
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
      onClick=${() => { arrangement.edit.value = open ? null : original }}>${open ? '제안 취소' : '배치·부품 제안'}</button>`
}

export function ArrangeOptions({ arrangement }: { arrangement: Arrangement }) {
  const { parents, target, edit } = arrangement
  const change = edit.value
  if (!change) return null
  return html`
    <div className="db-arrange" role="group" aria-label="배치와 부품 제안">
      <p role="status">${arrangement.words.value || '화살표 손잡이를 끌거나 방향키로 옮겨 보세요.'}</p>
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
