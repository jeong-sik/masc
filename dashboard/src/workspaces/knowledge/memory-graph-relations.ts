import './memory-graph-relations.css'
import { html } from 'htm/preact'
import type { ComponentChildren } from 'preact'
import { useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import type { GraphEdgePath, GraphNodeBox } from './memory-graph-model'

const RELATIONS_PER_PAGE = 4
const NUMBER = new Intl.NumberFormat('ko-KR')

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
    return html`<button type="button" class="mg-zoom-btn" aria-disabled=${disabled} tabIndex=${lastPage < 1 ? -1 : undefined} onClick=${() => {
      if (!disabled) onPage(target)
    }}>${text}</button>`
  }
  const start = count === 0 ? 0 : page * pageSize + 1
  const end = Math.min((page + 1) * pageSize, count)
  return html`
    <nav class="mg-tree-pages" aria-label=${label}
      onFocusIn=${() => setHasFocus(true)}
      onFocusOut=${(event: FocusEvent) => {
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

function RelationshipLane({ direction, relations, label, onFollow }: {
  readonly direction: Direction
  readonly relations: readonly Relation[]
  readonly label: (edge: GraphEdgePath) => string
  readonly onFollow: (target: GraphNodeBox) => void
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
    <section ref=${sectionRef} class=${`mg-relations mg-flow-${direction}`} aria-label=${title}>
      <h4>
        <span>${title} <small>${NUMBER.format(relations.length)}</small></span>
        <span class="mg-flow-arrow" aria-hidden="true">${direction === 'conflict' ? '↔' : html`
          <span class="mg-flow-arrow-stacked">↓</span>
          <span class="mg-flow-arrow-wide">→</span>
        `}</span>
      </h4>
      <ul>${relations.slice(start, start + RELATIONS_PER_PAGE).map(({ edge, target }) => html`
        <li key=${edge.id}>
          <button type="button" class="mg-link-btn mg-relation" onClick=${() => onFollow(target)}>
            <span class="mg-relation-kind">${label(edge)}</span>
            <span>${target.fullClaim}</span>
          </button>
          ${edge.reason && html`<p class="mg-relation-reason">${edge.reason}</p>`}
        </li>
      `)}</ul>
      <${GraphPageControls} label=${`${title} 페이지`} count=${relations.length}
        page=${page} pageSize=${RELATIONS_PER_PAGE} onPage=${setPage} />
    </section>
  `
}

export function MemoryRelationshipFlow({ current, edges, nodeById, label, onFollow, readingOrder = false, children }: {
  readonly current: GraphNodeBox
  readonly edges: readonly GraphEdgePath[]
  readonly nodeById: ReadonlyMap<string, GraphNodeBox>
  readonly label: (edge: GraphEdgePath) => string
  readonly onFollow: (target: GraphNodeBox) => void
  readonly readingOrder?: boolean
  readonly children: ComponentChildren
}) {
  const lanes = useMemo(() => {
    const grouped: Record<Direction, Relation[]> = { incoming: [], outgoing: [], conflict: [] }
    for (const edge of edges) {
      const outgoing = edge.fromId === current.id
      const target = nodeById.get(outgoing ? edge.toId : edge.fromId)
      if (!target) continue
      const direction = edge.kind === 'contradicts' ? 'conflict' : outgoing ? 'outgoing' : 'incoming'
      grouped[direction].push({ edge, target })
    }
    return grouped
  }, [current.id, edges, nodeById])
  const hasDirection = lanes.incoming.length > 0 || lanes.outgoing.length > 0
  const currentMemory = html`
    <div class="mg-flow-current" data-directed=${hasDirection && !readingOrder}>
      ${hasDirection && !readingOrder && html`<h4>현재 기억</h4>`}
      ${children}
    </div>
  `
  return html`
    <div class=${readingOrder ? 'mg-flow mg-flow--reading' : 'mg-flow'}>
      <div class="mg-flow-main">
        ${readingOrder && currentMemory}
        ${lanes.incoming.length > 0 && html`<${RelationshipLane} key="incoming" direction="incoming" relations=${lanes.incoming}
          label=${label} onFollow=${onFollow} />`}
        ${!readingOrder && currentMemory}
        ${lanes.outgoing.length > 0 && html`<${RelationshipLane} key="outgoing" direction="outgoing" relations=${lanes.outgoing}
          label=${label} onFollow=${onFollow} />`}
      </div>
      ${lanes.conflict.length > 0 && html`<${RelationshipLane} key="conflict" direction="conflict" relations=${lanes.conflict}
        label=${label} onFollow=${onFollow} />`}
    </div>
  `
}
