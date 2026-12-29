/** Connected cable ends are another arrangement of the rack's real sockets.
 * Positions are display state. Neither a drag on a grip nor changing spacing edits the draft. */
import {
  useLayoutEffect, useMemo, useRef, useState,
  type KeyboardEvent, type MouseEvent, type PointerEvent, type ReactNode, type SyntheticEvent,
} from 'react'
import { html } from '../../lib/html'
import { humanModuleTitle, type PatchbayCable, type PatchbayUtility } from '../../patchbay/patchbay-model'
import { clamp } from '../../components/common/pan-zoom'
import { inSocket, outSocket, type RackJacks } from './patchbay-jack-bay'
import { kindLabel } from './patchbay-hidden-modules'
import { wiringColumns, type WiringCard } from './patchbay-connected-layout'
import type { PatchbayCablesSvgProps, Point2D } from './patchbay-cables-svg'
import './patchbay-connected-shelf.css'

type Shape = NonNullable<PatchbayCablesSvgProps['horizontal']>
type Side = 'out' | 'in'
const ORIGIN = { x: 0, y: 0 }

export interface WiringOverlay {
  readonly cards: ReactNode
  readonly shape: Shape
  readonly layoutKey: string
}

interface RackShelfProps {
  readonly documentKey: string
  readonly connected: boolean
  readonly cables: readonly PatchbayCable[]
  readonly groups: ReadonlyMap<string, string>
  readonly utilities: ReadonlyMap<string, PatchbayUtility>
  readonly jacks: RackJacks
  readonly onPick: (id: string) => void
  readonly onClearFilters: () => void
  readonly showHidden: (() => void) | null
  readonly canvas: (overlay?: WiringOverlay) => ReactNode
  readonly picker: ReactNode
}

function Grip({ name, at, move }: {
  readonly name: string
  readonly at: Point2D
  readonly move: (next: Point2D) => void
}) {
  const grab = useRef<{ id: number; origin: Point2D; start: Point2D } | null>(null)
  return html`
    <button type="button" className="pb-connected-grip" aria-label=${`${name} 위치 이동`}
      title="끌거나 방향키로 이동 · 두 번 누르면 원래 위치"
      onClick=${(e: MouseEvent) => e.stopPropagation()}
      onDoubleClick=${() => move(ORIGIN)}
      onPointerDown=${(e: PointerEvent<HTMLButtonElement>) => {
        if (!e.isPrimary || e.button !== 0) return
        e.currentTarget.setPointerCapture(e.pointerId)
        grab.current = { id: e.pointerId, origin: at, start: { x: e.clientX, y: e.clientY } }
      }}
      onPointerMove=${(e: PointerEvent<HTMLButtonElement>) => {
        const g = grab.current
        if (g?.id !== e.pointerId) return
        move({ x: Math.round(g.origin.x + e.clientX - g.start.x), y: Math.round(g.origin.y + e.clientY - g.start.y) })
      }}
      onPointerCancel=${(e: PointerEvent<HTMLButtonElement>) => {
        if (grab.current?.id === e.pointerId) move(grab.current.origin)
        grab.current = null
      }}
      onLostPointerCapture=${() => { grab.current = null }}
      onKeyDown=${(e: KeyboardEvent<HTMLButtonElement>) => {
        const step = e.shiftKey ? 24 : 8
        switch (e.key) {
          case 'ArrowLeft': move({ ...at, x: at.x - step }); break
          case 'ArrowRight': move({ ...at, x: at.x + step }); break
          case 'ArrowUp': move({ ...at, y: at.y - step }); break
          case 'ArrowDown': move({ ...at, y: at.y + step }); break
          case 'Home': move(ORIGIN); break
          default: return
        }
        e.preventDefault()
        e.stopPropagation()
      }}>
      <svg width="14" height="18" viewBox="0 0 14 18" fill="currentColor" aria-hidden="true">
        ${[3, 9, 15].map(y => html`<g key=${y}><circle cx="4" cy=${y} r="1.5" /><circle cx="10" cy=${y} r="1.5" /></g>`)}
      </svg>
    </button>
  `
}

/** Keep just one chassis and one socket per address when changing edit scope. */
export function RackShelf({ documentKey, connected, cables, jacks, groups, utilities, canvas, picker, onPick, onClearFilters, showHidden }: RackShelfProps) {
  const viewport = useRef<HTMLDivElement>(null)
  const [width, setWidth] = useState(0)
  useLayoutEffect(() => {
    if (!connected) return
    const el = viewport.current
    if (!el) return
    const read = () => setWidth(el.clientWidth)
    read()
    const observer = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(read)
    observer?.observe(el)
    return () => observer?.disconnect()
  }, [connected])
  // Use the space left by the inspector and sidebar. Only an explicit increase in spacing
  // should put the other end of a connection off the edge of a phone.
  const compact = width > 0 && width < 640
  const minAcross = compact ? 56 : 112
  const [customAcross, setAcross] = useState<number | null>(null)
  const [customBetween, setBetween] = useState<number | null>(null)
  // Reserve a fifth of the available width for cables, rounded down to a slider step.
  const autoAcross = width > 0 ? Math.min(232, Math.floor((width / 5) / 4) * 4) : 232
  const across = Math.max(minAcross, customAcross ?? autoAcross)
  const between = customBetween ?? (compact ? 10 : 16)
  const [shape, setShape] = useState<Shape>('step')
  const [spacing, setSpacing] = useState(false)
  const [positions, setPositions] = useState<ReadonlyMap<string, Point2D>>(new Map())
  const columns = useMemo(() => connected ? wiringColumns(cables) : null, [connected, cables])
  // Reset only the layout. Remounting the full shelf would lose its scroll
  // position when the first cable creates a draft on an empty rack.
  const [layoutFor, setLayoutFor] = useState(documentKey)
  if (layoutFor !== documentKey) {
    setLayoutFor(documentKey)
    setAcross(null)
    setBetween(null)
    setShape('step')
    setSpacing(false)
    setPositions(new Map())
  }
  if (!columns) return canvas()
  const { senders, receivers, unavailable } = columns

  function card(item: WiringCard, side: Side) {
    const { key, ports, address } = item
    const id = `${side}:${key}`
    const title = humanModuleTitle(address, groups, utilities)
    const type = address.kind === 'addon' ? `Add-on · ${address.runId}` : kindLabel(address)
    const pos = positions.get(id) ?? ORIGIN
    // Leave a clear path between the furthest sender and the nearest receiver.
    const inward = (across - (compact ? 40 : 80)) / 2
    const outward = compact ? 6 : 24
    const constrain = ({ x, y }: Point2D) => ({
      x: side === 'out' ? clamp(x, -outward, inward) : clamp(x, -inward, outward),
      y: clamp(y, 6 - between, 240),
    })
    const at = constrain(pos)
    const move = (next: Point2D) => setPositions(previous => {
      const moved = new Map(previous)
      moved.set(id, constrain(next))
      return moved
    })
    const many = ports.length > 1
    const heading = html`
      <div className="pb-connected-title">
        <div title=${key}>
          <span>${type}</span>
          <h3 title=${title}>${title}</h3>
        </div>
        <${Grip} name=${title} at=${at} move=${move} />
      </div>
    `
    return html`
      <article key=${key} className="pb-connected-card" aria-label=${title} data-module=${key}
        data-multiple=${many} data-active=${ports.some(p => jacks.focused?.has(p.jack) || jacks.armed === p.jack)}
        style=${{
          marginTop: `calc(${item.skip} * (var(--pb-connected-row) + var(--pb-between)) + ${at.y}px)`,
          left: `${at.x}px`,
        }}>
        ${heading}
        ${ports.map((port, index) => html`
          <div className="pb-connected-port" key=${port.jack}>
            ${many && html`<span className="pb-connected-index" aria-hidden="true">${String(index + 1).padStart(2, '0')}</span>`}
            ${side === 'out' ? outSocket(port, 'top', title, jacks) : inSocket(port, 'bot', title, jacks)}
          </div>
        `)}
      </article>
    `
  }
  const cards = html`
    <div className="pb-connected-bank" data-side="out" role="group" aria-label="보내는 모듈">
      ${senders.map(item => card(item, 'out'))}
    </div>
    <div className="pb-connected-bank" data-side="in" role="group" aria-label="받는 모듈">
      ${receivers.map(item => card(item, 'in'))}
    </div>
  `
  const layoutKey = JSON.stringify([across, between, [...positions], cables.map(c => [c.fromJack, c.toJack])])
  const resetSpacing = () => { setAcross(null); setBetween(null) }
  return html`
    <div className="pb-connected" data-testid="pb-connected" data-compact=${compact || undefined}
      style=${{ '--pb-across': `${across}px`, '--pb-between': `${between}px` }}>
      <div className="pb-connected-tools">
        <span>보냄 ${senders.length} · 받음 ${receivers.length} · 연결 ${cables.length}</span>
        ${picker}
        <button className="pb-btn" type="button" aria-expanded=${spacing}
          onClick=${() => setSpacing(!spacing)}>간격</button>
        <button className="pb-btn pb-btn--quiet" type="button" onClick=${() => setPositions(new Map())}>자동 정렬</button>
      </div>
      ${spacing && html`
        <div className="pb-connected-spacing" role="group" aria-label="배치 조절">
          <label>좌우 간격 <input type="range" min=${minAcross} max="560" step="4" value=${across}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => setAcross(e.currentTarget.valueAsNumber)} />
            <output>${across}px</output></label>
          <label>모듈 사이 <input type="range" min="8" max="96" step="2" value=${between}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => setBetween(e.currentTarget.valueAsNumber)} />
            <output>${between}px</output></label>
          <div className="pb-seg-group" role="group" aria-label="케이블 모양">
            <button type="button" className="pb-seg-item" aria-pressed=${shape === 'step'} onClick=${() => setShape('step')}>직각</button>
            <button type="button" className="pb-seg-item" aria-pressed=${shape === 'curve'} onClick=${() => setShape('curve')}>곡선</button>
          </div>
          <button type="button" className="pb-btn pb-btn--quiet" onClick=${resetSpacing}>기본 간격</button>
        </div>
      `}
      ${cables.length === 0 && html`
        <div className="pb-connected-message">
          ${showHidden ? '이 연결에 쓰이는 모듈을 숨겼습니다.' : '선택한 분류에 해당하는 연결이 없습니다.'}
          <button type="button" className="pb-btn" onClick=${showHidden ?? onClearFilters}>
            ${showHidden ? '숨긴 모듈 표시' : '분류 해제'}
          </button>
        </div>
      `}
      ${unavailable.map(cable => html`
        <button key=${cable.id} type="button" className="pb-btn pb-connected-unknown" onClick=${() => onPick(cable.id)}>
          잭 확인 필요 · ${cable.fromJack} → ${cable.toJack}
        </button>
      `)}
      <div className="pb-connected-scroll" ref=${viewport}>
        ${canvas({ cards, layoutKey, shape })}
      </div>
    </div>
  `
}
