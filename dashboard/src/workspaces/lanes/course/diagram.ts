import { useLayoutEffect, useMemo, useState } from 'react'
import { html } from '../../../lib/html'
import type { PatchbayMemberStatus } from '../../../patchbay/patchbay-model'
import { ports, type Activity } from './activity'
import {
  buildLessonDiagram,
  type DiagramMember,
  type DiagramSourceCard,
  type DiagramSwitchNode,
  type DiagramTargetCard,
  type DiagramWire,
  type WireVerdict,
} from './diagram-model'

export interface PatchDiagramProps {
  readonly task: Activity
  readonly selectionNote?: string
  readonly selected: ReadonlySet<string>
  readonly checked: boolean
  readonly hoveredCableId: string | null
  readonly onToggleCable: (cableId: string) => void
  readonly onHoverCable: (cableId: string | null) => void
}

interface Point {
  readonly x: number
  readonly y: number
}

interface BoardGeometry {
  readonly width: number
  readonly height: number
  readonly anchors: ReadonlyMap<string, Point>
}

const EMPTY_GEOMETRY: BoardGeometry = { width: 0, height: 0, anchors: new Map() }

const MEMBER_STATUS_LABEL: Readonly<Record<PatchbayMemberStatus, string>> = {
  IDLE: '대기',
  BUSY: '작업 중',
  STOPPED: '중지',
}

export const verdictMeta: Readonly<Record<WireVerdict, { readonly mark: string; readonly label: string }>> = {
  open: { mark: '✓', label: '열림' },
  closed: { mark: '×', label: '닫힘' },
  dynamic: { mark: '?', label: '보류' },
  'links-unread': { mark: '?', label: '목표 미확인' },
  outside: { mark: '⊘', label: '목표 제외' },
  other: { mark: '—', label: '다른 신호' },
  upstream: { mark: '↥', label: '입구에서 멈춤' },
}

function fmt(value: number): string {
  return String(Math.round(value * 10) / 10)
}

function bezierPath(from: Point, to: Point, arrowOffset: number): string {
  const landX = Math.max(from.x + 10, to.x - arrowOffset - 5)
  const reach = Math.max(12, Math.abs(landX - from.x) * 0.5)
  return `M ${fmt(from.x)} ${fmt(from.y)} C ${fmt(from.x + reach)} ${fmt(from.y)}, ${fmt(landX - reach)} ${fmt(to.y)}, ${fmt(landX)} ${fmt(to.y)} L ${fmt(to.x)} ${fmt(to.y)}`
}

function useNarrowContainer(root: HTMLElement | null): boolean {
  const [narrow, setNarrow] = useState(false)
  useLayoutEffect(() => {
    if (!root) return undefined
    const read = () => {
      const width = root.clientWidth
      if (width <= 0) {
        setNarrow(false)
        return
      }
      const rem = parseFloat(window.getComputedStyle(document.documentElement).fontSize) || 16
      setNarrow(width < rem * 45)
    }
    read()
    if (typeof ResizeObserver === 'undefined') return undefined
    const observer = new ResizeObserver(read)
    observer.observe(root)
    return () => observer.disconnect()
  }, [root])
  return narrow
}

function useBoardGeometry(stage: HTMLDivElement | null, active: boolean, signature: string): BoardGeometry {
  const [geometry, setGeometry] = useState<BoardGeometry>(EMPTY_GEOMETRY)
  useLayoutEffect(() => {
    if (!active || !stage) {
      setGeometry(EMPTY_GEOMETRY)
      return undefined
    }
    let frame: number | null = null
    const measure = () => {
      frame = null
      const origin = stage.getBoundingClientRect()
      if (origin.width <= 0 || origin.height <= 0) {
        setGeometry(EMPTY_GEOMETRY)
        return
      }
      const anchors = new Map<string, Point>()
      for (const el of stage.querySelectorAll<HTMLElement>('[data-pc-anchor]')) {
        const key = el.dataset.pcAnchor
        if (!key) continue
        const rect = el.getBoundingClientRect()
        if (rect.width === 0 && rect.height === 0) continue
        anchors.set(key, {
          x: rect.left - origin.left - stage.clientLeft + rect.width / 2,
          y: rect.top - origin.top - stage.clientTop + rect.height / 2,
        })
      }
      setGeometry({ width: stage.clientWidth, height: stage.clientHeight, anchors })
    }
    const schedule = () => {
      if (frame === null) frame = window.requestAnimationFrame(measure)
    }
    measure()
    window.addEventListener('resize', schedule)
    const observer = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(schedule)
    observer?.observe(stage)
    for (const child of stage.children) {
      if (child instanceof HTMLElement) observer?.observe(child)
    }
    return () => {
      if (frame !== null) window.cancelAnimationFrame(frame)
      observer?.disconnect()
      window.removeEventListener('resize', schedule)
    }
  }, [stage, active, signature])
  return geometry
}

function MemberRoster({ members }: { readonly members: readonly DiagramMember[] }) {
  if (members.length === 0) return html`<small className="pb-recipe-warn">명단 확인 불가</small>`
  return html`
    <div className="pc-member-list" aria-label="그룹 구성원 상태">
      ${members.map((member) => {
        const state = member.status.toLowerCase()
        return html`
          <span key=${member.name} className="pc-member-chip" data-member=${member.name} data-status=${state}>
            <span className="pb-dot" data-state=${state} aria-hidden="true"></span>
            <span className="pc-member-name mono">${member.name}</span>
            <span className="pc-member-state">${MEMBER_STATUS_LABEL[member.status]}</span>
          </span>
        `
      })}
    </div>
  `
}

function WireBadges({ wire }: { readonly wire: DiagramWire }) {
  return html`
    <span className="pc-wire-badges">
      ${wire.badges.map((badge, idx) => html`
        <span key=${idx} className="pc-badge" data-badge-kind=${badge.kind}>${badge.label}</span>
      `)}
    </span>
  `
}

function WireStateTag({ wire, selected, checked }: {
  readonly wire: DiagramWire
  readonly selected: boolean
  readonly checked: boolean
}) {
  if (checked) {
    const meta = verdictMeta[wire.verdict]
    return html`
      <span className="pc-verdict-tag" data-verdict=${wire.verdict}>
        <span aria-hidden="true">${meta.mark}</span> ${meta.label}
      </span>
    `
  }
  if (!selected) return null
  return html`<span className="pc-selected-tag">선택함</span>`
}

function wireAriaLabel(wire: DiagramWire, selected: boolean, checked: boolean): string {
  const base = wire.viaSwitch
    ? `판정 분기 배선 ${wire.index}: ${wire.viaSwitch.branchLabel} → ${wire.role}`
    : `배선 ${wire.index}: ${wire.sourceLabel} → ${wire.role} (${wire.conditionSummary})`
  if (checked) return `${base}, 결과 ${verdictMeta[wire.verdict].label}`
  return selected ? `${base}, 선택함` : base
}

function SourceCard({ card, activeJacks, checked, openJacks }: {
  readonly card: DiagramSourceCard
  readonly activeJacks: ReadonlySet<string>
  readonly checked: boolean
  readonly openJacks: ReadonlySet<string>
}) {
  const hasActive = card.sockets.some((s) => activeJacks.has(s.jack))
  const hasIncoming = card.sockets.some((s) => s.incoming)
  return html`
    <article
      className="pc-diagram-card pc-source-card"
      data-kind=${card.isGroup ? 'group' : 'source'}
      data-highlighted=${hasActive ? 'true' : undefined}
      data-has-incoming=${hasIncoming ? 'true' : undefined}
      aria-label=${`발신 ${card.kindLabel} ${card.title}`}
    >
      <div className="pc-card-head">
        <span className="pc-card-kicker">${card.kindLabel}${card.sub ? ` · ${card.sub}` : ''}</span>
        <strong className="pc-card-title">${card.title}</strong>
      </div>
      ${card.isGroup && html`<${MemberRoster} members=${card.members} />`}
      <ul className="pc-socket-list" aria-label="내보냄 잭">
        ${card.sockets.map((socket) => {
          const lit = activeJacks.has(socket.jack)
          const open = checked && openJacks.has(socket.jack)
          return html`
            <li
              key=${socket.jack}
              className="pc-socket-row pc-socket-row--out"
              data-incoming=${socket.incoming ? 'true' : undefined}
              data-highlighted=${lit ? 'true' : undefined}
              data-verdict=${open ? 'open' : undefined}
            >
              <span className="pc-socket-copy">
                <span className="pc-socket-label">${socket.label}</span>
                ${socket.code && html`<code className="pc-socket-code mono">${socket.code}</code>`}
                ${socket.incoming && html`<span className="pc-incoming-pill">들어온 신호</span>`}
              </span>
              <span
                className="pc-sock pc-sock--out"
                data-pc-anchor=${`out:${socket.jack}`}
                data-incoming=${socket.incoming ? 'true' : undefined}
                data-highlighted=${lit ? 'true' : undefined}
                data-verdict=${open ? 'open' : undefined}
                aria-hidden="true"
              >
                <span className="pc-sock-core"></span>
              </span>
            </li>
          `
        })}
      </ul>
    </article>
  `
}

function TargetCard({ card, activeCableIds, selectedCableIds, checked, openCableIds, onHoverCable }: {
  readonly card: DiagramTargetCard
  readonly activeCableIds: ReadonlySet<string>
  readonly selectedCableIds: ReadonlySet<string>
  readonly checked: boolean
  readonly openCableIds: ReadonlySet<string>
  readonly onHoverCable: (cableId: string | null) => void
}) {
  const allCableIds = card.sockets.flatMap((s) => s.cableIds)
  const primaryCableId = allCableIds.length === 1 ? allCableIds[0]! : null
  const highlighted = allCableIds.some((id) => activeCableIds.has(id))
  const chosen = !checked && allCableIds.some((id) => selectedCableIds.has(id))
  const opened = checked && allCableIds.some((id) => openCableIds.has(id))
  return html`
    <article
      className="pc-diagram-card pc-target-card"
      data-testid=${`course-target-${card.key}`}
      data-target-kind=${card.kind}
      data-highlighted=${highlighted ? 'true' : undefined}
      data-selected=${chosen ? 'true' : undefined}
      data-verdict=${opened ? 'open' : undefined}
      aria-label=${`수신 ${card.kindLabel} ${card.title}`}
      onMouseEnter=${primaryCableId ? () => onHoverCable(primaryCableId) : undefined}
      onMouseLeave=${primaryCableId ? () => onHoverCable(null) : undefined}
    >
      ${card.sockets.map((socket) => {
        const sockLit = socket.cableIds.some((id) => activeCableIds.has(id))
        const sockChosen = !checked && socket.cableIds.some((id) => selectedCableIds.has(id))
        const sockOpen = checked && socket.cableIds.some((id) => openCableIds.has(id))
        return html`
          <span
            key=${socket.jack}
            className="pc-sock pc-sock--in"
            data-pc-anchor=${`in:${socket.jack}`}
            data-highlighted=${sockLit ? 'true' : undefined}
            data-selected=${sockChosen ? 'true' : undefined}
            data-verdict=${sockOpen ? 'open' : undefined}
            aria-hidden="true"
          >
            <span className="pc-sock-cup"></span>
          </span>
        `
      })}
      <div className="pc-target-body">
        <div className="pc-card-head">
          <span className="pc-card-kicker">${card.kindLabel} · <span className="mono">${card.sub}</span></span>
          <strong className="pc-card-title">${card.title}</strong>
          ${card.kind === 'group' && html`<span className="pc-role-tag">${card.roleSummary}</span>`}
        </div>
        <div className="pc-target-meta">
          <span className="pc-delivery-pill">${card.deliveryLabel}</span>
          ${card.kind === 'keeper' && html`<span className="pc-wake-note">${card.wakeLabel}</span>`}
        </div>
        ${card.kind === 'group' && html`<${MemberRoster} members=${card.members} />`}
      </div>
    </article>
  `
}

function SwitchCard({ node, selected, selectionNote, checked, hoveredCableId, onToggleCable, onHoverCable }: {
  readonly node: DiagramSwitchNode
  readonly selectionNote?: string
  readonly selected: ReadonlySet<string>
  readonly checked: boolean
  readonly hoveredCableId: string | null
  readonly onToggleCable: (cableId: string) => void
  readonly onHoverCable: (cableId: string | null) => void
}) {
  const anySelected = !checked && node.branches.some((b) => selected.has(b.wire.cableId))
  const anyHighlighted = hoveredCableId === node.inputCableId || node.branches.some((b) => hoveredCableId === b.wire.cableId)
  return html`
    <div
      className="pc-switch-card"
      data-testid="course-diagram-switch"
      data-selected=${anySelected ? 'true' : undefined}
      data-highlighted=${anyHighlighted ? 'true' : undefined}
      data-verdict=${checked ? node.inputVerdict : undefined}
    >
      <span
        className="pc-port-pin pc-port-pin--in"
        data-pc-anchor=${`switch-in:${node.utilityId}`}
        aria-hidden="true"
      ></span>
      <div className="pc-switch-head">
        <span className="pc-card-kicker">제어 · Switch</span>
        <strong className="pc-card-title">${node.title}</strong>
        ${node.scopeLabel && html`<span className="pc-badge" data-badge-kind="scope">입구 · ${node.scopeLabel}</span>`}
        ${checked && html`<span className="pc-verdict-tag" data-verdict=${node.inputVerdict}>
          입구 ${verdictMeta[node.inputVerdict].label}
        </span>`}
      </div>
      <div className="pc-switch-branches">
        ${node.branches.map((branch) => {
          const { wire } = branch
          const isSelected = selected.has(wire.cableId)
          const isHighlighted = hoveredCableId === wire.cableId
          return html`
            <button
              key=${wire.cableId}
              type="button"
              className="pc-wire-card pc-switch-branch"
              data-testid=${`course-wire-${wire.cableId}`}
              data-cable-id=${wire.cableId}
              data-selected=${isSelected ? 'true' : undefined}
              data-highlighted=${isHighlighted ? 'true' : undefined}
              data-verdict=${checked ? wire.verdict : undefined}
              aria-pressed=${isSelected}
              aria-label=${wireAriaLabel(wire, isSelected, checked)}
              onClick=${() => onToggleCable(wire.cableId)}
              onMouseEnter=${() => onHoverCable(wire.cableId)}
              onMouseLeave=${() => onHoverCable(null)}
              onFocus=${() => onHoverCable(wire.cableId)}
              onBlur=${() => onHoverCable(null)}
            >
              <span className="pc-wire-head">
                <span className="pc-wire-num tnum">선 ${wire.index}</span>
                <strong className="pc-wire-role">${wire.role}</strong>
                <${WireStateTag} wire=${wire} selected=${isSelected} checked=${checked} />
              </span>
              <span className="pc-wire-badges">
                <span className="pc-badge" data-badge-kind="branch">${branch.ruleLabel}</span>
              </span>
              ${isSelected && selectionNote && html`<small>${selectionNote}</small>`}
              <span
                className="pc-port-pin pc-port-pin--out"
                data-pc-anchor=${`branch-out:${branch.jack}`}
                aria-hidden="true"
              ></span>
            </button>
          `
        })}
      </div>
    </div>
  `
}

interface SvgSegment {
  readonly id: string
  readonly cableId: string
  readonly from: Point
  readonly to: Point
  readonly arrowOffset: number
  readonly selected: boolean
  readonly highlighted: boolean
  readonly verdict: WireVerdict | undefined
}

export function PatchDiagram({
  task,
  selectionNote,
  selected,
  checked,
  hoveredCableId,
  onToggleCable,
  onHoverCable,
}: PatchDiagramProps) {
  const model = useMemo(() => buildLessonDiagram(task, ports), [task])
  const [rootEl, setRootEl] = useState<HTMLElement | null>(null)
  const [stageEl, setStageEl] = useState<HTMLDivElement | null>(null)
  const narrow = useNarrowContainer(rootEl)
  const signature = JSON.stringify([model.patchId, task.from, task.goal, task.availability, checked, [...selected]])
  const geometry = useBoardGeometry(stageEl, !narrow, signature)

  const activeCableIds = useMemo(() => {
    const set = new Set<string>()
    if (hoveredCableId) set.add(hoveredCableId)
    return set
  }, [hoveredCableId])

  const openCableIds = useMemo(
    () => new Set(model.wires.filter((w) => w.verdict === 'open').map((w) => w.cableId)),
    [model.wires],
  )

  const activeSourceJacks = useMemo(() => {
    const set = new Set<string>()
    for (const wire of model.wires) {
      if (hoveredCableId === wire.cableId) set.add(wire.sourceJack)
    }
    if (model.switchNode && hoveredCableId === model.switchNode.inputCableId) set.add(model.switchNode.fromJack)
    return set
  }, [model.wires, model.switchNode, hoveredCableId])

  const openSourceJacks = useMemo(() => {
    const set = new Set<string>()
    for (const wire of model.wires) {
      if (wire.verdict === 'open') set.add(wire.sourceJack)
    }
    return set
  }, [model.wires])

  const sourceByJack = useMemo(() => {
    const map = new Map<string, { readonly card: DiagramSourceCard; readonly incoming: boolean; readonly label: string }>()
    for (const card of model.sources) {
      for (const sock of card.sockets) {
        map.set(sock.jack, { card, incoming: sock.incoming, label: sock.label })
      }
    }
    return map
  }, [model.sources])

  const targetByKey = useMemo(
    () => new Map(model.targets.map((target) => [target.key, target])),
    [model.targets],
  )

  const segments: readonly SvgSegment[] = useMemo(() => {
    if (narrow || geometry.anchors.size === 0) return []
    const out: SvgSegment[] = []
    for (const wire of model.directWires) {
      const fromSrc = geometry.anchors.get(`out:${wire.fromJack}`)
      const toMid = geometry.anchors.get(`wire-in:${wire.cableId}`)
      const fromMid = geometry.anchors.get(`wire-out:${wire.cableId}`)
      const toDst = geometry.anchors.get(`in:${wire.toJack}`)
      const isSelected = selected.has(wire.cableId)
      const isHighlighted = hoveredCableId === wire.cableId
      const verdict = checked ? wire.verdict : undefined
      if (fromSrc && toMid) {
        out.push({ id: `${wire.cableId}:L`, cableId: wire.cableId, from: fromSrc, to: toMid, arrowOffset: 10, selected: isSelected, highlighted: isHighlighted, verdict })
      }
      if (fromMid && toDst) {
        out.push({ id: `${wire.cableId}:R`, cableId: wire.cableId, from: fromMid, to: toDst, arrowOffset: 15, selected: isSelected, highlighted: isHighlighted, verdict })
      }
    }
    if (model.switchNode) {
      const sw = model.switchNode
      const fromSrc = geometry.anchors.get(`out:${sw.fromJack}`)
      const toSw = geometry.anchors.get(`switch-in:${sw.utilityId}`)
      const swSelected = sw.branches.some((b) => selected.has(b.wire.cableId))
      const swHighlighted = hoveredCableId === sw.inputCableId || sw.branches.some((b) => hoveredCableId === b.wire.cableId)
      if (fromSrc && toSw) {
        out.push({
          id: `${sw.inputCableId}:in`,
          cableId: sw.inputCableId,
          from: fromSrc,
          to: toSw,
          arrowOffset: 10,
          selected: swSelected,
          highlighted: swHighlighted,
          verdict: checked ? sw.inputVerdict : undefined,
        })
      }
      for (const branch of sw.branches) {
        const fromBr = geometry.anchors.get(`branch-out:${branch.jack}`)
        const toDst = geometry.anchors.get(`in:${branch.wire.toJack}`)
        if (fromBr && toDst) {
          out.push({
            id: `${branch.wire.cableId}:arm`,
            cableId: branch.wire.cableId,
            from: fromBr,
            to: toDst,
            arrowOffset: 15,
            selected: selected.has(branch.wire.cableId),
            highlighted: hoveredCableId === branch.wire.cableId,
            verdict: checked ? branch.wire.verdict : undefined,
          })
        }
      }
    }
    return out
  }, [narrow, geometry.anchors, model.directWires, model.switchNode, selected, hoveredCableId, checked])

  const hasHover = hoveredCableId !== null
  const groupCount = model.targets.filter((t) => t.kind === 'group').length
    + model.sources.filter((s) => s.isGroup).length

  return html`
    <section
      ref=${setRootEl}
      className="pc-box pc-diagram"
      data-testid="course-diagram"
      data-mode=${narrow ? 'stack' : 'board'}
      aria-label="패치 배선과 수신 대상"
    >
      <header className="pc-diagram-bar">
        <div className="pc-diagram-id">
          <span className="pc-diagram-kicker">패치 배선도</span>
          <strong className="mono">${model.patchId}</strong>
          <span className="pc-diagram-counts tnum">
            발신 ${model.sources.length} · 배선 ${model.wires.length} · 수신 ${model.targets.length}${groupCount > 0 ? ` · 그룹 ${groupCount}` : ''}
          </span>
        </div>
        <div className="pc-diagram-event" aria-label="들어온 신호 요약">
          <span className="pc-incoming-pill">들어온 신호</span>
          <strong>${model.incomingLabel}</strong>
          ${model.incomingGoalLabel && html`
            <span className="pc-badge" data-badge-kind=${model.incomingGoalMissing ? 'warn' : 'scope'}>
              ${model.incomingGoalLabel}
            </span>
          `}
          ${model.allBusy && html`<span className="pc-badge" data-badge-kind="warn">모든 그룹 구성원 작업 중</span>`}
        </div>
      </header>

      ${narrow ? html`
        <div className="pc-diagram-flow" role="list" aria-label="배선 경로 목록">
          ${model.wires.map((wire) => {
            const isSelected = selected.has(wire.cableId)
            const isHighlighted = hoveredCableId === wire.cableId
            const src = sourceByJack.get(wire.sourceJack)
            const target = targetByKey.get(wire.targetKey)
            return html`
              <div
                key=${wire.cableId}
                role="listitem"
                className="pc-flow-item"
                data-selected=${isSelected ? 'true' : undefined}
                data-highlighted=${isHighlighted ? 'true' : undefined}
                data-verdict=${checked ? wire.verdict : undefined}
              >
                <div className="pc-flow-node pc-flow-node--src" data-incoming=${src?.incoming ? 'true' : undefined}>
                  <span className="pc-sock pc-sock--out" data-incoming=${src?.incoming ? 'true' : undefined} aria-hidden="true">
                    <span className="pc-sock-core"></span>
                  </span>
                  <div className="pc-flow-copy">
                    <span className="pc-card-kicker">${src?.card.kindLabel ?? '발신'} · ${src?.card.title ?? ''}</span>
                    <span className="pc-flow-title">
                      <strong>${src?.label ?? wire.sourceLabel}</strong>
                      ${src?.incoming && html`<span className="pc-incoming-pill">들어온 신호</span>`}
                    </span>
                    ${src?.card.isGroup && html`<${MemberRoster} members=${src.card.members} />`}
                  </div>
                </div>
                <button
                  type="button"
                  className="pc-wire-card pc-flow-wire"
                  data-testid=${`course-wire-${wire.cableId}`}
                  data-cable-id=${wire.cableId}
                  data-selected=${isSelected ? 'true' : undefined}
                  data-highlighted=${isHighlighted ? 'true' : undefined}
                  data-verdict=${checked ? wire.verdict : undefined}
                  aria-pressed=${isSelected}
                  aria-label=${wireAriaLabel(wire, isSelected, checked)}
                  onClick=${() => onToggleCable(wire.cableId)}
                  onMouseEnter=${() => onHoverCable(wire.cableId)}
                  onMouseLeave=${() => onHoverCable(null)}
                  onFocus=${() => onHoverCable(wire.cableId)}
                  onBlur=${() => onHoverCable(null)}
                >
                  <span className="pc-wire-head">
                    <span className="pc-wire-num tnum">선 ${wire.index}${wire.viaSwitch ? ' · 판정 분기' : ''}</span>
                    <strong className="pc-wire-role">${wire.role}</strong>
                    <${WireStateTag} wire=${wire} selected=${isSelected} checked=${checked} />
                  </span>
                  <${WireBadges} wire=${wire} />
                  ${isSelected && selectionNote && html`<small>${selectionNote}</small>`}
                </button>
                ${target && html`
                  <div
                    className="pc-flow-node pc-flow-node--dst"
                    data-testid=${`course-target-${target.key}`}
                    data-target-kind=${target.kind}
                  >
                    <span className="pc-sock pc-sock--in" aria-hidden="true"><span className="pc-sock-cup"></span></span>
                    <div className="pc-flow-copy">
                      <span className="pc-card-kicker">${target.kindLabel} · <span className="mono">${target.sub}</span></span>
                      <strong className="pc-flow-title">${target.title}</strong>
                      <span className="pc-target-meta">
                        <span className="pc-delivery-pill">${target.deliveryLabel}</span>
                        ${target.kind === 'keeper' && html`<span className="pc-wake-note">${target.wakeLabel}</span>`}
                      </span>
                      ${target.kind === 'group' && html`<${MemberRoster} members=${target.members} />`}
                    </div>
                  </div>
                `}
              </div>
            `
          })}
        </div>
      ` : html`
        <div className="pc-diagram-stage" ref=${setStageEl}>
          <div className="pc-diagram-col" data-col="sources">
            <span className="pc-col-head">1. 발신 · 내보냄 잭</span>
            <div className="pc-col-stack">
              ${model.sources.map((card) => html`
                <${SourceCard}
                  key=${card.key}
                  card=${card}
                  activeJacks=${activeSourceJacks}
                  checked=${checked}
                  openJacks=${openSourceJacks}
                />
              `)}
            </div>
          </div>

          <div className="pc-diagram-col" data-col="wires">
            <span className="pc-col-head">${model.switchNode ? '2. 패치 배선 · 판정 분기' : '2. 패치 배선 · 조건'}</span>
            <div className="pc-col-stack">
              ${model.directWires.map((wire) => {
                const isSelected = selected.has(wire.cableId)
                const isHighlighted = hoveredCableId === wire.cableId
                return html`
                  <button
                    key=${wire.cableId}
                    type="button"
                    className="pc-wire-card"
                    data-testid=${`course-wire-${wire.cableId}`}
                    data-cable-id=${wire.cableId}
                    data-selected=${isSelected ? 'true' : undefined}
                    data-highlighted=${isHighlighted ? 'true' : undefined}
                    data-verdict=${checked ? wire.verdict : undefined}
                    aria-pressed=${isSelected}
                    aria-label=${wireAriaLabel(wire, isSelected, checked)}
                    onClick=${() => onToggleCable(wire.cableId)}
                    onMouseEnter=${() => onHoverCable(wire.cableId)}
                    onMouseLeave=${() => onHoverCable(null)}
                    onFocus=${() => onHoverCable(wire.cableId)}
                    onBlur=${() => onHoverCable(null)}
                  >
                    <span className="pc-port-pin pc-port-pin--in" data-pc-anchor=${`wire-in:${wire.cableId}`} aria-hidden="true"></span>
                    <span className="pc-wire-head">
                      <span className="pc-wire-num tnum">선 ${wire.index}</span>
                      <strong className="pc-wire-role">${wire.role}</strong>
                      <${WireStateTag} wire=${wire} selected=${isSelected} checked=${checked} />
                    </span>
                    <${WireBadges} wire=${wire} />
                    ${isSelected && selectionNote && html`<small>${selectionNote}</small>`}
                    <span className="pc-port-pin pc-port-pin--out" data-pc-anchor=${`wire-out:${wire.cableId}`} aria-hidden="true"></span>
                  </button>
                `
              })}
              ${model.switchNode && html`
                <${SwitchCard}
                  node=${model.switchNode}
                  selected=${selected}
                  selectionNote=${selectionNote}
                  checked=${checked}
                  hoveredCableId=${hoveredCableId}
                  onToggleCable=${onToggleCable}
                  onHoverCable=${onHoverCable}
                />
              `}
            </div>
          </div>

          <div className="pc-diagram-col" data-col="targets">
            <span className="pc-col-head">3. 대상 그룹 · Keeper (받음 잭)</span>
            <div className="pc-col-stack">
              ${model.targets.map((card) => html`
                <${TargetCard}
                  key=${card.key}
                  card=${card}
                  activeCableIds=${activeCableIds}
                  selectedCableIds=${selected}
                  checked=${checked}
                  openCableIds=${openCableIds}
                  onHoverCable=${onHoverCable}
                />
              `)}
            </div>
          </div>

          <svg
            className="pc-diagram-svg"
            data-testid="course-diagram-svg"
            width=${geometry.width}
            height=${geometry.height}
            viewBox=${geometry.width > 0 && geometry.height > 0 ? `0 0 ${fmt(geometry.width)} ${fmt(geometry.height)}` : undefined}
            aria-hidden="true"
          >
            ${segments.map((seg) => {
              const d = bezierPath(seg.from, seg.to, seg.arrowOffset)
              const dimmed = hasHover && !seg.highlighted
              return html`
                <g
                  key=${seg.id}
                  className="pc-svg-wire"
                  data-selected=${!checked && seg.selected ? 'true' : undefined}
                  data-highlighted=${seg.highlighted ? 'true' : undefined}
                  data-dimmed=${dimmed ? 'true' : undefined}
                  data-verdict=${seg.verdict}
                >
                  <path className="pc-svg-shadow" d=${d} />
                  <path className="pc-svg-glow" d=${d} />
                  <path className="pc-svg-core" d=${d} />
                  <polygon
                    className="pc-svg-arrow"
                    points="-5,-3.6 3.5,0 -5,3.6 -2.6,0"
                    transform=${`translate(${fmt(seg.to.x - seg.arrowOffset)}, ${fmt(seg.to.y)})`}
                  />
                  <circle className="pc-svg-plug" cx=${fmt(seg.from.x)} cy=${fmt(seg.from.y)} r="3" />
                  <circle className="pc-svg-plug" cx=${fmt(seg.to.x)} cy=${fmt(seg.to.y)} r="2.6" />
                </g>
              `
            })}
          </svg>
        </div>
      `}

      <footer className="pc-diagram-foot">
        <div className="pc-diagram-legend">
          ${checked ? html`
            ${[...new Set(model.wires.map(wire => wire.verdict))].map(state => html`
              <span key=${state} className="pc-verdict-tag" data-verdict=${state}>
                <span aria-hidden="true">${verdictMeta[state].mark}</span> ${verdictMeta[state].label}
              </span>
            `)}
          ` : html`
            <span>배선 카드를 누르거나 아래 문제에서 예상 경로를 고르세요. 정답 확인 전에는 통과 결과를 미리 표시하지 않습니다.</span>
          `}
        </div>
        ${model.mentionsGroupCapability && !model.hasGroupTarget && html`
          <small className="pc-diagram-note">
            이 강의는 역할별 가상 Keeper(desk)로 배선을 연습합니다. 실제 패치베이에서는 그룹(담당자·한 명·전원·지정 인원)이나 Keeper를 받을 곳으로 고를 수 있습니다.
          </small>
        `}
      </footer>
    </section>
  `
}
