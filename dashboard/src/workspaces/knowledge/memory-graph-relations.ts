import './memory-graph-relations.css'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import {
  type ReactNode,
  type RefObject,
  useEffect,
  useId,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type FocusEvent as ReactFocusEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import type { GraphEdgePath, GraphNodeBox } from './memory-graph-model'

const RELATIONS_PER_PAGE = 4
const NUMBER = new Intl.NumberFormat('ko-KR')
const REPLACEMENT_DATE = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium' })

type ReplacementRevision = NonNullable<GraphEdgePath['replacementRevision']>
export interface ReplacementRecords {
  readonly dateFor: (revision: ReplacementRevision) => Date | undefined
  readonly onOpen: (revision: ReplacementRevision) => void
}

export function GraphPageControls({ label, count, page, pageSize, onPage }: {
  readonly label: string
  readonly count: number
  readonly page: number
  readonly pageSize: number
  readonly onPage: (page: number) => void
}) {
  const [hasFocus, setHasFocus] = useState(false)
  const lastPage = Math.ceil(count / pageSize) - 1
  if (lastPage < 1 && !hasFocus) return null

  const pageButton = (text: string, target: number) => {
    const disabled = target === page || target < 0 || target > lastPage
    return html`<button type="button" className="mg-zoom-btn" aria-disabled=${disabled} tabIndex=${lastPage < 1 ? -1 : undefined} onClick=${() => {
      if (!disabled) onPage(target)
    }}>${text}</button>`
  }
  const start = count === 0 ? 0 : page * pageSize + 1
  const end = Math.min((page + 1) * pageSize, count)
  return html`
    <nav className="mg-tree-pages" aria-label=${label}
      onFocus=${() => setHasFocus(true)}
      onBlur=${(event: ReactFocusEvent) => {
        const next = event.relatedTarget
        setHasFocus(next instanceof Node && (event.currentTarget as HTMLElement).contains(next))
      }}>
      <span>${pageButton('처음', 0)} ${pageButton('이전', page - 1)}</span>
      <span role="status">${NUMBER.format(start)}–${NUMBER.format(end)} / ${NUMBER.format(count)}</span>
      <span>${pageButton('다음', page + 1)} ${pageButton('마지막', lastPage)}</span>
    </nav>
  `
}

type Direction = 'incoming' | 'outgoing' | 'conflict'
interface Relation {
  readonly edge: GraphEdgePath
  readonly target: GraphNodeBox
}

const LANES = {
  incoming: '선행 기억',
  outgoing: '후속 기억',
  conflict: '충돌',
} satisfies Record<Direction, string>

function relationDirection(edge: GraphEdgePath, currentId: string): Direction {
  return edge.kind === 'contradicts' ? 'conflict' : edge.fromId === currentId ? 'outgoing' : 'incoming'
}

export function OffscreenMemoryRelations({ currentId, edges, visibleEdges, nodes, label, onFollow, canvas }: {
  readonly currentId: string
  readonly edges: readonly GraphEdgePath[]
  readonly visibleEdges: readonly GraphEdgePath[]
  readonly nodes: ReadonlyMap<string, GraphNodeBox>
  readonly label: (edge: GraphEdgePath) => string
  readonly onFollow: (target: GraphNodeBox) => void
  readonly canvas: RefObject<SVGSVGElement>
}) {
  const panelId = useId()
  const layerRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)
  const focusedControl = useRef<HTMLElement | null>(null)
  const [open, setOpen] = useState(false)
  const [requestedPage, setPage] = useState(0)
  const count = edges.length - visibleEdges.length
  const page = Math.min(requestedPage, Math.max(0, Math.ceil(count / RELATIONS_PER_PAGE) - 1))
  const rows = useMemo(() => {
    if (!open) return []
    const visible = new Set(visibleEdges)
    const start = page * RELATIONS_PER_PAGE
    let hiddenIndex = 0
    const result: Relation[] = []
    for (const edge of edges) {
      if (visible.has(edge)) continue
      hiddenIndex += 1
      if (hiddenIndex <= start) continue
      const target = nodes.get(edge.fromId === currentId ? edge.toId : edge.fromId)
      if (target) result.push({ edge, target })
      if (result.length === RELATIONS_PER_PAGE) break
    }
    return result
  }, [open, edges, visibleEdges, nodes, currentId, page])
  useLayoutEffect(() => {
    if (requestedPage !== page) setPage(page)
    const focused = focusedControl.current
    if (focused && !focused.isConnected && document.activeElement === document.body) {
      triggerRef.current?.focus({ preventScroll: true })
    }
  }, [rows, requestedPage, page])
  useLayoutEffect(() => {
    const layer = layerRef.current
    return () => {
      if (layer?.contains(document.activeElement)) canvas.current?.focus({ preventScroll: true })
    }
  }, [canvas])
  // The canvas pans on wheel with a listener of its own on an element around
  // this list. That listener hears a wheel before any React handler runs, so
  // the list keeps its wheel from the canvas the same way: on the element.
  useEffect(() => {
    const layer = layerRef.current
    if (!layer) return
    const keepFromCanvas = (event: WheelEvent) => event.stopPropagation()
    layer.addEventListener('wheel', keepFromCanvas, { passive: true })
    return () => layer.removeEventListener('wheel', keepFromCanvas)
  }, [])
  useEffect(() => {
    const layer = layerRef.current
    if (!open || !layer) return
    const doc = layer.ownerDocument
    const dismiss = (event: PointerEvent) => {
      if (event.target instanceof Node && !layer.contains(event.target)) {
        focusedControl.current = null
        setOpen(false)
      }
    }
    doc.addEventListener('pointerdown', dismiss, true)
    return () => doc.removeEventListener('pointerdown', dismiss, true)
  }, [open])
  return html`
    <div className="mg-atlas-offscreen" ref=${layerRef}
      onFocus=${(event: ReactFocusEvent) => {
        if (event.target instanceof HTMLElement) focusedControl.current = event.target
      }}
      onBlur=${(event: ReactFocusEvent) => {
        if (event.relatedTarget instanceof Node && !layerRef.current?.contains(event.relatedTarget)) {
          focusedControl.current = null
          setOpen(false)
        }
      }}
      onKeyDown=${(event: ReactKeyboardEvent) => {
        if (!open || !isDismissEscape(event)) return
        event.preventDefault()
        event.stopPropagation()
        triggerRef.current?.focus({ preventScroll: true })
        setOpen(false)
      }}>
      <button type="button" ref=${triggerRef} className="mg-atlas-offscreen-trigger"
        aria-expanded=${open} aria-controls=${open ? panelId : undefined}
        onClick=${() => setOpen(!open)}>
        <i className="mg-selection-point" aria-hidden="true"></i>
        화면 밖 연결 <span>${NUMBER.format(count)}개</span>
      </button>
      ${open && html`
        <section id=${panelId} className="mg-atlas-offscreen-list" aria-label="화면 밖 연결">
          <ul>${rows.map(({ edge, target }) => html`
            <li key=${edge.id}>
              <button type="button" className="mg-atlas-offscreen-item" onClick=${() => {
                setOpen(false)
                onFollow(target)
              }}>
                <small data-tone=${edge.tone}>${LANES[relationDirection(edge, currentId)]}${edge.kind !== 'contradicts' && html` · ${label(edge)}`}</small>
                <strong dir="auto">${target.fullClaim}</strong>
              </button>
            </li>
          `)}</ul>
          <${GraphPageControls} label="화면 밖 연결 페이지" count=${count}
            page=${page} pageSize=${RELATIONS_PER_PAGE} onPage=${setPage} />
        </section>
      `}
    </div>
  `
}

function RelationshipLane({ direction, relations, label, onFollow, replacement }: {
  readonly direction: Direction
  readonly relations: readonly Relation[]
  readonly label: (edge: GraphEdgePath) => string
  readonly onFollow: (target: GraphNodeBox) => void
  readonly replacement?: ReplacementRecords
}) {
  const sectionRef = useRef<HTMLElement>(null)
  useLayoutEffect(() => {
    const section = sectionRef.current
    return () => {
      if (section?.contains(document.activeElement)) {
        section.closest('.mg-flow')?.querySelector<HTMLElement>('.mg-inspector-claim')?.focus({ preventScroll: true })
      }
    }
  }, [])
  const [requested, setPage] = useState(0)
  const page = Math.min(requested, Math.max(0, Math.ceil(relations.length / RELATIONS_PER_PAGE) - 1))
  useLayoutEffect(() => {
    if (requested !== page) setPage(page)
  }, [page, requested])
  const start = page * RELATIONS_PER_PAGE
  const title = LANES[direction]
  return html`
    <section ref=${sectionRef} className=${`mg-relations mg-flow-${direction}`} aria-label=${title}>
      <h4>
        <span>${title} <small>${NUMBER.format(relations.length)}</small></span>
        <span className="mg-flow-arrow" aria-hidden="true">${direction === 'conflict' ? '↔' : html`
          <span className="mg-flow-arrow-stacked">↓</span>
          <span className="mg-flow-arrow-wide">→</span>
        `}</span>
      </h4>
      <ul>${relations.slice(start, start + RELATIONS_PER_PAGE).map(({ edge, target }) => {
        const revision = edge.replacementRevision
        const date = revision && replacement?.dateFor(revision)
        return html`
          <li key=${edge.id}>
            <button type="button" className="mg-link-btn mg-relation" onClick=${() => onFollow(target)}>
              <span className="mg-relation-kind">${label(edge)}</span>
              <span>${target.fullClaim}</span>
            </button>
            ${edge.reason && html`<p className="mg-relation-reason">${edge.reason}</p>`}
            ${revision && replacement && html`
              <button type="button" className="mg-replacement-record" onClick=${() => replacement.onOpen(revision)}>
                <span>대체 기록</span>
                ${date ? html`<time dateTime=${date.toISOString()}>${REPLACEMENT_DATE.format(date)}</time>`
                  : html`<span className="mono">r${NUMBER.format(revision.seq)}</span>`}
                <span aria-hidden="true">↗</span>
              </button>
            `}
          </li>
        `
      })}</ul>
      <${GraphPageControls} label=${`${title} 페이지`} count=${relations.length}
        page=${page} pageSize=${RELATIONS_PER_PAGE} onPage=${setPage} />
    </section>
  `
}

export function MemoryRelationshipFlow({ current, edges, nodeById, label, onFollow, readingOrder = false, replacement, children }: {
  readonly current: GraphNodeBox
  readonly edges: readonly GraphEdgePath[]
  readonly nodeById: ReadonlyMap<string, GraphNodeBox>
  readonly label: (edge: GraphEdgePath) => string
  readonly onFollow: (target: GraphNodeBox) => void
  readonly readingOrder?: boolean
  readonly replacement?: ReplacementRecords
  readonly children: ReactNode
}) {
  const lanes = useMemo(() => {
    const grouped: Record<Direction, Relation[]> = { incoming: [], outgoing: [], conflict: [] }
    for (const edge of edges) {
      const outgoing = edge.fromId === current.id
      const target = nodeById.get(outgoing ? edge.toId : edge.fromId)
      if (!target) continue
      grouped[relationDirection(edge, current.id)].push({ edge, target })
    }
    return grouped
  }, [current.id, edges, nodeById])
  const hasDirection = lanes.incoming.length > 0 || lanes.outgoing.length > 0
  const currentMemory = html`
    <div className="mg-flow-current" data-directed=${hasDirection && !readingOrder}>
      ${hasDirection && !readingOrder && html`<h4>현재 기억</h4>`}
      ${children}
    </div>
  `
  return html`
    <div className=${readingOrder ? 'mg-flow mg-flow--reading' : 'mg-flow'}>
      <div className="mg-flow-main">
        ${readingOrder && currentMemory}
        ${lanes.incoming.length > 0 && html`<${RelationshipLane} key="incoming" direction="incoming" relations=${lanes.incoming}
          label=${label} onFollow=${onFollow} replacement=${replacement} />`}
        ${!readingOrder && currentMemory}
        ${lanes.outgoing.length > 0 && html`<${RelationshipLane} key="outgoing" direction="outgoing" relations=${lanes.outgoing}
          label=${label} onFollow=${onFollow} replacement=${replacement} />`}
      </div>
      ${lanes.conflict.length > 0 && html`<${RelationshipLane} key="conflict" direction="conflict" relations=${lanes.conflict}
        label=${label} onFollow=${onFollow} />`}
    </div>
  `
}
