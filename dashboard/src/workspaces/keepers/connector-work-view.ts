import { useLayoutEffect, useMemo, useRef, useState, type ChangeEvent, type ReactNode } from 'react'
import { ArrowUpRight, Cable, ChevronDown, ChevronLeft, ChevronRight, CircleAlert, CircleDashed, CircleDot, Clock3, Link2Off, ListTodo, Search, Tags, Target } from 'lucide-react'
import { KeeperBadge } from '../../components/keeper-badge'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { entityPath, patchbayPath, ROUTE, type ConnectorTimelineTarget } from '../../routes/paths'
import { executionKey, loadTaskSources, planningKey, useWorkTaskSources, type ExecutionTasks, type PlanningTasks } from '../work/task-sources'
import { ServiceMark } from './connector-timeline-event'
import { normalizeActivity, type TimelineRow } from './connector-timeline-model'
import { indexWork, workKey, workKinds, workTarget, type WorkGroup, type WorkKind, type WorkRef } from './connector-work-model'
import './connector-work-view.css'

const clock = new Intl.DateTimeFormat('ko-KR', { month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
const icons = { task: ListTodo, goal: Target, patch: Cable, other: Link2Off }
const kinds = Object.keys(workKinds) as WorkKind[]
const empty: readonly TimelineRow[] = []
const size = 35

function workLink(item?: WorkRef | null): ConnectorTimelineTarget | undefined {
  return item?.kind === 'task' || item?.kind === 'goal' ? { kind: item.kind, id: item.id } : undefined
}

export function useConnectorWork(active: boolean, rows: readonly TimelineRow[], target?: ConnectorTimelineTarget,
  onTarget?: (item: ConnectorTimelineTarget) => void, busy?: boolean) {
  useWorkTaskSources(active)
  // ResourceCache clears these snapshots at an epoch change. A refresh of
  // the same session should not detach a Task-only row from its Goal.
  const planning = active ? resourceCache.observeKeepingLastValue<PlanningTasks>(planningKey).value : null
  const execution = active ? resourceCache.observeKeepingLastValue<ExecutionTasks>(executionKey).value : null
  const plans = planning?.kind === 'value' ? planning.data : null
  const backlog = execution?.kind === 'value' ? execution.data : null
  const index = useMemo(() => indexWork(active ? rows : empty, {
    tasks: new Map(backlog?.tasks.map(t => [t.id, t])),
    goals: new Map(plans?.goals.map(g => [g.id, g])),
  }), [active, rows, plans, backlog])
  const observations = [planning, execution]
  const loading = observations.some(o => o?.kind === 'loading' || (o?.kind === 'value' && o.stale && !o.refreshError))
  const stale = backlog?.retained || observations.some(o => o?.kind === 'value' && o.stale)
  const partial = !plans || !backlog || backlog.omitted > 0 || stale
  const [selected, pick] = useState<WorkRef | null>(() => workTarget(target))
  const [kind, setKind] = useState<WorkKind | null>(() => selected?.kind ?? null)
  const [query, setQuery] = useState('')
  const [references, setReferences] = useState(false)
  const linked = workTarget(target)
  const routeKey = linked && workKey(linked.kind, linked.id)
  const [lastRoute, setLastRoute] = useState(routeKey)
  if (lastRoute !== routeKey) {
    // Back/forward between related items keeps the timeline filters.
    setLastRoute(routeKey)
    pick(linked)
    setKind(linked?.kind ?? null)
    if (kind !== linked?.kind) setQuery('')
  }
  const current = kind ?? index.ordered.find(item => item.kind !== 'other')?.kind ?? 'other'
  const needle = normalizeActivity(query)
  const choices = index.ordered.filter(item => item.kind === current && (!needle ||
    normalizeActivity([item.id, item.title, item.assignee, item.latest.operation,
      item.latest.flow === 'decision' ? item.latest.operationLabel : undefined].join(' ')).includes(needle)))
  const choice = selected ? index.groups.get(workKey(selected.kind, selected.id)) : choices[0]
  useLayoutEffect(() => {
    if (!active || busy || loading || selected || !choice) return
    // The first displayed choice must not move to a newly arrived event.
    pick({ kind: choice.kind, id: choice.id })
    setKind(choice.kind)
  }, [active, busy, loading, selected, choice])
  const choose = (item: WorkRef) => {
    pick({ kind: item.kind, id: item.id })
    if (current !== item.kind) setQuery('')
    setKind(item.kind)
    const next = workLink(item)
    if (next && workKey(item.kind, item.id) !== routeKey) onTarget?.(next)
  }
  const selectKind = (id: WorkKind) => {
    setQuery('')
    const first = index.ordered.find(item => item.kind === id)
    if (first) choose(first)
    else { setKind(id); pick(null) }
  }
  return {
    ...index, active, current, selectKind, choose, selected, query, setQuery, choices, choice, loading, stale, partial,
    references, setReferences,
    link: workLink(selected ?? choice),
    rows: active ? choice?.rows ?? empty : rows,
  }
}

type WorkSelection = ReturnType<typeof useConnectorWork>

function detailLink(item: WorkGroup) {
  switch (item.kind) {
    case 'task': return entityPath(ROUTE.workTasks, item.id)
    case 'goal': return entityPath(ROUTE.workGoals, item.id)
    case 'patch': return patchbayPath(item.id)
    case 'other': return null
  }
}

// Keep counts local to the same filtered rows as the selected work item.
const visibleServices = 5
function workServices(rows: readonly TimelineRow[]) {
  const services = new Map<string, { id: string; label: string; count: number }>()
  for (const { connection: { providerId: id, providerLabel: label } } of rows) {
    const service = services.get(id)
    if (service) service.count++
    else services.set(id, { id, label, count: 1 })
  }
  return [...services.values()]
}

function WorkRail({ work, personal }: { work: WorkSelection; personal?: boolean }) {
  const [limit, setLimit] = useState(size)
  const { current, choice, choices, selected } = work
  const active = choices.findIndex(item => item === choice)
  const list = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    setLimit(size)
    if (list.current) list.current.scrollTop = 0
  }, [current, work.query])
  useLayoutEffect(() => {
    if (!selected || !list.current) return
    const button = list.current.querySelector('button[aria-current="true"]')
    if (!button) return
    const bounds = list.current.getBoundingClientRect()
    const rect = button.getBoundingClientRect()
    if (rect.top < bounds.top) list.current.scrollTop += rect.top - bounds.top
    else if (rect.bottom > bounds.bottom) list.current.scrollTop += rect.bottom - bounds.bottom
  }, [choice?.key, selected, work.query])
  const visible = Math.max(limit, active + 1)
  return html`
    <aside className="ct-work-rail" aria-label="작업별 타임라인 선택">
      <div className="ct-work-tabs" role="group" aria-label="묶어 보기">
        ${kinds.filter(k => k !== 'patch' || !personal).map(k => html`
          <button key=${k} type="button" aria-pressed=${current === k}
            onClick=${() => work.selectKind(k)}>${workKinds[k]} <small>${work.ordered.filter(item => item.kind === k).length}</small>
          </button>`)}
      </div>
      <label className="ct-work-search">
        <${Search} size=${14} aria-hidden="true" />
        <input type="search" aria-label="작업 제목이나 ID 검색" placeholder="제목 · ID · 담당자 검색"
          value=${work.query} onChange=${(e: ChangeEvent<HTMLInputElement>) => work.setQuery(e.currentTarget.value)} />
      </label>
      ${active < 0 && choice && work.query && html`<div className="ct-work-mismatch" role="status">
        선택한 항목은 검색 결과에 없습니다.
        <button type="button" onClick=${() => work.setQuery('')}>검색어 지우기</button>
      </div>`}
      <select aria-label="작업 타임라인 선택" value=${choice?.key ?? ''}
        onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
          const item = work.groups.get(e.currentTarget.value)
          if (item) work.choose(item)
        }}>
        ${active < 0 && html`<option value=${choice?.key ?? ''} disabled>
          ${choice ? '선택 유지 · ' + choice.title : choices.length ? '대상 선택' : '해당 기록 없음'}
        </option>`}
        ${choices.map(item => html`<option key=${item.key} value=${item.key}>${item.title} · ${item.rows.length}건</option>`)}
      </select>
      <div className="ct-work-list" ref=${list}>
        ${choices.slice(0, visible).map(item => {
          const time = item.latest.instant
          const operation = item.latest.flow === 'decision' && item.latest.operationLabel
            ? item.latest.operationLabel : item.latest.operation
          const services = workServices(item.rows)
          const breakdown = services.map(s => s.label + ' ' + s.count + '건').join(' · ')
          return html`<button key=${item.key} type="button" className="ct-work-item" aria-current=${item === choice ? 'true' : undefined}
            title=${item.title + ' · ' + item.id} aria-description=${breakdown} onClick=${() => work.choose(item)}>
            <${item.waiting ? CircleDot : item.attention ? CircleAlert : CircleDashed} size=${16}
              data-attention=${!!(item.waiting || item.attention)} aria-hidden="true" />
            <bdi>${item.title}</bdi><small>${item.rows.length}건</small>
            <span>
              ${item.waiting > 0 ? html`<strong>응답 대기 ${item.waiting}</strong>`
                : item.attention > 0 ? html`<strong>확인 필요 ${item.attention}</strong>`
                  : item.state ?? item.latest.connection.providerLabel} · ${operation}
            </span>
            ${time && html`<time dateTime=${time.toISOString()}>${clock.format(time)}</time>`}
            <span className="ct-work-services" aria-hidden="true" title=${breakdown}>
              ${services.slice(0, visibleServices).map(s => html`<span key=${s.id} data-provider=${s.id}>
                <${ServiceMark} id=${s.id} label=${s.label} />${s.count > 1 ? s.count : null}
              </span>`)}
              ${services.length > visibleServices && html`<span>+${services.length - visibleServices}</span>`}
            </span>
          </button>`
        })}
        ${choices.length > visible && html`<button type="button" className="ct-next"
          onClick=${() => setLimit(visible + size)}>목록 더 보기 · ${choices.length - visible}개</button>`}
        ${!choices.length && html`<p>현재 필터에 해당하는 항목이 없습니다.</p>`}
      </div>
    </aside>
  `
}

function WorkSummary({ work, names }: { work: WorkSelection; names?: ReadonlyMap<string, string> }) {
  const { choice: item, choices } = work
  if (!item) return html`<div role="status" className="ct-empty">
    ${work.selected && html`<bdi>${workKinds[work.selected.kind]} · ${work.selected.id}</bdi><br />`}
    ${work.loading ? '작업을 확인하고 있습니다…' : '현재 조회 범위에 연결된 활동이 없습니다.'}
    ${choices.length > 0 && html`<button type="button" className="ct-next"
      onClick=${() => work.choose(choices[0]!)}>첫 항목 보기</button>`}
  </div>`
  const link = detailLink(item)
  const i = choices.indexOf(item)
  const related = Array.from(item.related, key => work.groups.get(key)).filter(group => !!group)
  return html`<header className="ct-work-summary">
    <div className="ct-work-title">
      <${icons[item.kind]} aria-hidden="true" size=${18} />
      <h3 title=${item.title}><bdi>${item.title}</bdi></h3>
      <button className="ct-references" type="button" aria-pressed=${work.references} title="참조 정보" aria-label="참조 정보"
        onClick=${() => work.setReferences(!work.references)}><${Tags} size=${15} aria-hidden="true" /></button>
      ${link && html`<a href=${'#' + link}>${workKinds[item.kind]} 열기 <${ArrowUpRight} size=${14} /></a>`}
      ${i >= 0 && choices.length > 1 && html`
        <span>${i + 1} / ${choices.length}</span>
        <button type="button" aria-label="이전 항목" disabled=${!i} onClick=${() => work.choose(choices[i - 1]!)}>
          <${ChevronLeft} size=${16} /></button>
        <button type="button" aria-label="다음 항목" disabled=${i + 1 >= choices.length} onClick=${() => work.choose(choices[i + 1]!)}>
          <${ChevronRight} size=${16} /></button>
      `}
    </div>
    <div className="ct-work-context">
      ${item.title !== item.id && item.id && html`<bdi>${item.id}</bdi>`}
      ${item.state && html`<span>${work.stale ? '이전 조회' : '현재'} ${item.state}</span>`}
      ${item.assignee && html`<span>담당 <bdi>${names?.get(item.assignee) ?? item.assignee}</bdi></span>`}
      <span><${Clock3} size=${13} aria-hidden="true" /> ${item.rows.length.toLocaleString()}건</span>
      ${item.waiting > 0 && html`<strong>응답 대기 ${item.waiting}</strong>`}
      ${item.attention > 0 && html`<strong>확인 필요 ${item.attention}</strong>`}
      ${item.keepers.size > 0 && html`<span className="ct-work-people">
        ${[...item.keepers].slice(0, 5).map(keeper => html`<span key=${keeper} title=${names?.get(keeper) ?? keeper}>
          <${KeeperBadge} id=${keeper} name=${names?.get(keeper)} size="sm" variant="sigil" portrait />
        </span>`)}Keeper ${item.keepers.size}명
      </span>`}
      ${item.fromCurrentTask > 0 && html`<span>${work.stale ? '이전 조회' : '현재'} 작업 연결 기준 ${item.fromCurrentTask}건</span>`}
      ${item.kind === 'other' && html`<span>작업·Goal·패치 ID가 없는 기록</span>`}
    </div>
    ${related.length > 0 && html`<nav className="ct-work-related" aria-label="관련 작업과 목표">
      ${related.map(group => html`<button key=${group.key} type="button" onClick=${() => work.choose(group)}>
        <${icons[group.kind]} size=${13} aria-hidden="true" />${workKinds[group.kind]} · <bdi>${group.title}</bdi>
      </button>`)}
    </nav>`}
  </header>`
}

export function WorkTimeline({ work, personal, names, children }: {
  work: WorkSelection
  personal?: boolean
  names?: ReadonlyMap<string, string>
  children: ReactNode
}) {
  const detail = useRef<HTMLDivElement>(null)
  const [expanded, setExpanded] = useState(false)
  const item = work.choice
  useLayoutEffect(() => {
    const scroll = detail.current?.querySelector('.ct-work-stream, .ct-column-scroll')
    if (scroll) { scroll.scrollTop = 0; scroll.scrollLeft = 0 }
  }, [work.choice?.key])
  return html`<div className="ct-work" data-expanded=${!item || expanded} data-kind=${item?.kind}
    data-references=${work.references} data-single-goal=${item?.kind === 'task' && item.related.size === 1}>
    ${item && html`<button className="ct-work-toggle" type="button" aria-expanded=${expanded}
      aria-label=${'작업 선택 및 상세 ' + (expanded ? '접기' : '펼치기') + ' · ' + item.rows.length + '건 · 응답 대기 ' + item.waiting + '건 · ' + workKinds[item.kind] + ' · ' + item.title}
      onClick=${() => setExpanded(!expanded)}>
      <${icons[item.kind]} size=${16} aria-hidden="true" />
      <bdi>${workKinds[item.kind]} · ${item.title}</bdi>
      <small>${item.rows.length.toLocaleString()}건</small>
      ${item.waiting > 0 && html`<strong>대기 ${item.waiting}</strong>`}
      <${ChevronDown} size=${16} aria-hidden="true" />
    </button>`}
    <${WorkRail} work=${work} personal=${personal} />
    <section className="ct-work-detail" ref=${detail} aria-label="선택한 작업 이력"
      onFocusCapture=${() => { if (!work.selected && work.choice) work.choose(work.choice) }}>
      ${work.partial && html`<div className="ct-work-note" role="status">
        ${work.stale
          ? work.loading ? '작업과 목표를 갱신하는 동안 이전 조회를 표시합니다.' : '작업과 목표를 갱신하지 못해 이전 조회를 표시합니다.'
          : work.loading ? '작업과 목표 확인 중…' : '작업·목표 목록 일부를 확인할 수 없어 기록의 ID를 함께 사용합니다.'}
        ${!work.loading && html`<button type="button" onClick=${() => void loadTaskSources('manual')}>다시 확인</button>`}
      </div>`}
      <${WorkSummary} work=${work} names=${names} />
      ${work.choice && children}
    </section>
  </div>`
}
