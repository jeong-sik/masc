import {
  memo, useDeferredValue, useEffect, useId, useLayoutEffect, useMemo, useRef, useState,
  type ChangeEvent, type ReactNode,
} from 'react'
import {
  ArrowDownWideNarrow, Check, ChevronDown, Clock3, ListFilter, Search, Users, X,
} from 'lucide-react'
import { html } from '../../lib/html'
import { IdentityMark } from '../../components/common/identity-mark'
import type { RecordedToolOutcome } from '../../lib/recorded-tool-outcome'
import { calendarDay, timelineOptions, type TimelineCall, type TimelineFilters, type TimelineSource } from './connector-timeline-model'
import './connector-timeline.css'

const outcomes = {
  succeeded: '완료', failed: '실패', deferred: '보류', unsettled: '미확정', malformed: '상태 확인 불가',
} satisfies Record<RecordedToolOutcome, string>

const dateLabel = new Intl.DateTimeFormat('ko-KR', { year: 'numeric', month: 'long', day: 'numeric', weekday: 'long' })
const clock = new Intl.DateTimeFormat('ko-KR', { hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23' })
type RenderResult = (row: TimelineCall) => ReactNode
interface TimelineProps {
  readonly sources: readonly TimelineSource[]
  readonly rows: readonly TimelineCall[]
  readonly renderResult: RenderResult
  readonly busy?: boolean
  readonly incomplete?: boolean
  readonly notice?: ReactNode
  readonly actions?: ReactNode
  readonly onKeeper?: (name: string) => void
  readonly onService?: (row: TimelineCall) => void
  readonly onSelection?: (filters: TimelineFilters) => void
  readonly onFilter?: (rows: readonly TimelineCall[]) => void
}

// Mount the actual inspector only near the visible page. Once activated it
// remains mounted so scrolling past a table does not lose its sort or page.
const TimelineBody = memo(function TimelineBody({ row, renderResult }: {
  readonly row: TimelineCall
  readonly renderResult: RenderResult
}) {
  const node = useRef<HTMLDivElement>(null)
  const [seen, show] = useState(() => typeof IntersectionObserver !== 'function')
  useEffect(() => {
    if (seen || !node.current) return
    const observer = new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) show(true)
    }, { rootMargin: '420px 0px' })
    observer.observe(node.current)
    return () => observer.disconnect()
  }, [seen])
  return html`<div className="ct-content" ref=${node}>
    ${seen ? renderResult(row) : html`<button type="button" className="ct-reveal" onClick=${() => show(true)}>결과 보기</button>`}
  </div>`
})

function toggle(items: readonly string[] = [], id: string) {
  return items.includes(id) ? items.filter(item => item !== id) : [...items, id]
}

type Panel = 'keepers' | 'services' | 'date'
const empty: TimelineFilters = {}
const batch = 12

export function ConnectorTimeline({ sources, rows, renderResult, notice, busy, incomplete, actions, onKeeper, onService, onSelection, onFilter }: TimelineProps) {
  const [filters, setFilters] = useState<TimelineFilters>(empty)
  const [panel, setPanel] = useState<Panel | null>(null)
  const [needle, setNeedle] = useState('')
  const [limit, setLimit] = useState(batch)
  const bar = useRef<HTMLDivElement>(null)
  const returnTo = useRef<HTMLButtonElement | null>(null)
  const panelId = useId()
  const next = useRef<HTMLButtonElement>(null)
  const close = () => { setPanel(null); setNeedle('') }
  const start = useRef<HTMLDivElement>(null)
  const pendingScroll = useRef(false)
  const returnToStart = () => {
    pendingScroll.current = true
    setLimit(batch)
  }
  useLayoutEffect(() => {
    // Keep the picker still during multi-select. Move the list once it
    // closes, including when closed with Escape or an outside click.
    if (panel || !pendingScroll.current) return
    pendingScroll.current = false
    const node = start.current
    const pane = node?.closest('.ct-pane')
    if (pane) pane.scrollTop = 0
    else if (node && node.getBoundingClientRect().top < 0) node.scrollIntoView?.({ block: 'start' })
  }, [filters, panel])
  const patch = (values: TimelineFilters) => {
    setFilters(prev => ({ ...prev, ...(values.services ? { tool: undefined } : {}), ...values }))
    returnToStart()
  }
  const reset = () => { setFilters(empty); returnToStart(); close() }
  const recent = (days: number) => {
    const today = new Date()
    const from = new Date(today)
    from.setDate(from.getDate() - days + 1)
    patch({ from: calendarDay(from), to: calendarDay(today) })
    close()
  }
  useEffect(() => {
    if (!panel) return
    const outside = (e: Event) => { if (!bar.current?.contains(e.target as Node)) close() }
    const escape = (e: KeyboardEvent) => {
      if (e.key !== 'Escape' || e.isComposing) return
      e.preventDefault()
      close()
      returnTo.current?.focus()
    }
    document.addEventListener('keydown', escape)
    document.addEventListener('pointerdown', outside)
    document.addEventListener('focusin', outside)
    return () => {
      document.removeEventListener('keydown', escape)
      document.removeEventListener('pointerdown', outside)
      document.removeEventListener('focusin', outside)
    }
  }, [panel])
  const { services, switches } = useMemo(() => {
    const list = new Map<string, string>()
    const switches = new Map<string, TimelineSource['connections']>()
    for (const source of sources) {
      switches.set(source.name, source.connections)
      for (const c of source.connections) list.set(c.providerId, c.providerLabel)
    }
    return { services: list, switches }
  }, [sources])
  // Give the next history slot to the committed picker choice, even if the
  // list is still rendering. Only retire result reads once their rows leave.
  useLayoutEffect(() => {
    onSelection?.({ keepers: filters.keepers, services: filters.services })
  }, [filters.keepers, filters.services, onSelection])
  const later = useDeferredValue(filters)
  const { results, counts, tools, total } = useMemo(() => timelineOptions(rows, later), [rows, later])
  const shown = useMemo(() => results.slice(0, limit), [results, limit])
  const lastFilter = useRef(later)
  useEffect(() => {
    if (lastFilter.current === later) return
    lastFilter.current = later
    onFilter?.(shown)
  }, [later, shown, onFilter])
  const remaining = results.length - shown.length
  useEffect(() => {
    if (remaining <= 0 || !next.current || typeof IntersectionObserver !== 'function') return
    const observer = new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) setLimit(n => n + batch)
    }, { rootMargin: '360px 0px' })
    observer.observe(next.current)
    return () => observer.disconnect()
  }, [remaining, limit])
  const input = (e: ChangeEvent<HTMLInputElement | HTMLSelectElement>) => e.currentTarget.value
  const chip = (key: string, label: string, remove: () => void) => html`
    <button type="button" key=${key} aria-label=${label + ' 필터 해제'} onClick=${remove}>
      <bdi>${label}</bdi><${X} size=${13} aria-hidden="true" />
    </button>`
  const picker = (id: Panel, label: string, count: number, Icon: typeof Users) => html`
    <button type="button" aria-expanded=${panel === id} aria-controls=${panel === id ? panelId : undefined}
      data-active=${count > 0} onClick=${(e: { currentTarget: HTMLButtonElement }) => {
        returnTo.current = e.currentTarget
        setNeedle('')
        setPanel(panel === id ? null : id)
      }}>
      <${Icon} size=${16} aria-hidden="true" />${label} ${count > 0 && html`<b>${count}</b>`}
      <${ChevronDown} size=${14} aria-hidden="true" />
    </button>`
  const keeperNames = useMemo(() => sources.map(s => s.name), [sources])
  const optionIds = panel === 'keepers' ? keeperNames : Array.from(services.keys())
  const choices = optionIds.filter(id =>
    (id + (panel === 'services' ? services.get(id) : '')).toLowerCase().includes(needle.trim().toLowerCase()))
  const selected = panel === 'keepers' ? filters.keepers : filters.services
  const hasDates = !!(filters.from || filters.to)
  const reversedDates = filters.from && filters.to && filters.from > filters.to
  const active = filters.keepers?.length || filters.services?.length || hasDates || !!filters.outcome
  return html`
    <div className="ct-view" ref=${start}>
      <div className="ct-controls" ref=${bar}>
        <div className="ct-title">
          <h2><${Clock3} size=${20} aria-hidden="true" />커넥터 타임라인</h2>
          <span className="ct-count" aria-live="polite">${results.length.toLocaleString()}건</span>
          <div className="ct-actions">${actions}</div>
        </div>
        <div className="ct-options">
          <label className="ct-search">
            <${Search} size=${16} aria-hidden="true" />
            <input type="search" aria-label="Keeper, 서비스, 작업 검색" placeholder="Keeper, 서비스, 작업 검색"
              value=${filters.query ?? ''} onChange=${(e: ChangeEvent<HTMLInputElement>) => patch({ query: input(e) })} />
          </label>
          ${picker('keepers', 'Keeper', filters.keepers?.length ?? 0, Users)}
          ${picker('services', '서비스', filters.services?.length ?? 0, ListFilter)}
          ${picker('date', '기간', Number(hasDates), Clock3)}
          <select aria-label="호출 상태" value=${filters.outcome ?? ''} onChange=${(e: ChangeEvent<HTMLSelectElement>) =>
            patch({ outcome: (input(e) || undefined) as RecordedToolOutcome | undefined })}>
            <option value="">모든 상태</option>
            ${Object.entries(outcomes).map(([id, name]) => html`<option key=${id} value=${id}>${name}</option>`)}
          </select>
          ${(tools.size > 1 || filters.tool) && html`
            <select aria-label="작업" value=${filters.tool ?? ''} onChange=${(e: ChangeEvent<HTMLSelectElement>) =>
              patch({ tool: input(e) || undefined })}>
              <option value="">모든 작업</option>
              ${Array.from(tools, ([id, name]) => html`<option key=${id} value=${id} title=${id}>${name}</option>`)}
            </select>`}
          <button type="button" className="ct-sort" onClick=${() => patch({ oldest: !filters.oldest })}>
            <${ArrowDownWideNarrow} size=${16} aria-hidden="true" /> ${filters.oldest ? '오래된 순' : '최신순'}
          </button>
        </div>
        ${panel && html`<div className="ct-panel" id=${panelId}>
          <div className="ct-panel-head">
            ${panel === 'date' ? html`<strong>호출일</strong>` : html`
              <input type="search" aria-label="필터 내 검색" value=${needle} placeholder=${panel === 'keepers' ? 'Keeper 찾기' : '서비스 찾기'}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => setNeedle(input(e))} />
            `}
            <button type="button" onClick=${() => {
              if (panel === 'date') patch({ from: '', to: '' })
              else patch({ [panel]: [] })
            }}>전체</button>
            <button type="button" onClick=${close}>완료</button>
          </div>
          ${panel === 'date' ? html`
            <div className="ct-dates">
              <button type="button" onClick=${() => recent(1)}>오늘</button>
              <button type="button" onClick=${() => recent(7)}>최근 7일</button>
              <button type="button" onClick=${() => recent(30)}>최근 30일</button>
            </div>
            <div className="ct-dates">
              <label>시작일<input type="date" aria-label="시작일" value=${filters.from ?? ''}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => patch({ from: input(e) })} /></label>
              <label>종료일<input type="date" aria-label="종료일" value=${filters.to ?? ''}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => patch({ to: input(e) })} /></label>
            </div>
          ` : html`
            <div className="ct-choices">
              ${choices.map(id => html`
                <button key=${id} type="button" aria-pressed=${!!selected?.includes(id)}
                  onClick=${() => patch({ [panel]: toggle(selected, id) })}>
                  ${panel === 'services' && html`<${IdentityMark} providerId=${id} providerLabel=${services.get(id)} />`}
                  <bdi>${panel === 'keepers' ? id : services.get(id)}</bdi>
                  ${panel === 'services' && html`<small aria-hidden="true">${counts.get(id) ?? 0}</small>`}
                  ${selected?.includes(id) && html`<${Check} size=${15} aria-hidden="true" />`}
                </button>`)}
              ${choices.length === 0 && html`<span>일치하는 항목이 없습니다.</span>`}
            </div>
          `}
        </div>`}
        ${(active || filters.query) && html`
          <div className="ct-picked">
            ${filters.keepers?.map(name => chip('keeper:' + name, name, () => patch({ keepers: toggle(filters.keepers, name) })))}
            ${filters.services?.map(id => chip('service:' + id, services.get(id) ?? id, () => patch({ services: toggle(filters.services, id) })))}
            ${filters.tool && chip('tool', tools.get(filters.tool) ?? filters.tool, () => patch({ tool: undefined }))}
            ${hasDates && chip('date', (filters.from || '처음') + ' – ' + (filters.to || '끝'), () => patch({ from: '', to: '' }))}
            ${filters.outcome && chip('outcome', outcomes[filters.outcome], () => patch({ outcome: undefined }))}
            <button type="button" className="ct-reset" onClick=${reset}>필터 초기화</button>
          </div>
        `}
      </div>
      ${counts.size > 1 && html`
        <nav className="ct-services" aria-label="서비스별 호출">
          <button type="button" aria-pressed=${!filters.services?.length} onClick=${() => patch({ services: [] })}>
            전체 <small>${total.toLocaleString()}</small>
          </button>
          ${Array.from(counts, ([id, count]) => html`
            <button type="button" key=${id} data-provider=${id}
              aria-pressed=${!!filters.services?.includes(id)} onClick=${() => patch({ services: [id] })}>
              <${IdentityMark} providerId=${id} providerLabel=${services.get(id)} />
              ${services.get(id)} <small>${count.toLocaleString()}</small>
            </button>`)}
        </nav>`}
      <div className="ct-notice">${notice}</div>
      ${reversedDates ? html`<p role="alert">종료일을 시작일과 같거나 더 늦게 선택하세요.</p>`
        : !shown.length && html`<div className="ct-empty" role="status">
          ${busy ? '커넥터 호출을 확인하고 있습니다…'
            : incomplete ? '조회가 불완전합니다. 위의 목록과 기록 상태를 확인하세요.'
              : active || filters.query ? '조건에 맞는 호출이 없습니다.' : '조회한 기록에 커넥터 호출이 없습니다.'}
        </div>`}
      <div className="ct-list">
        ${shown.map((row, i) => {
          const { connection, entry, instant, outcome } = row
          const label = connection.providerLabel
          const state = switches.get(entry.keeper)?.find(c => c.providerId === connection.providerId)?.state
          const day = instant ? dateLabel.format(instant) : '시각 미기록'
          return html`<div key=${row.id}>
            ${(i === 0 || shown[i - 1]?.day !== row.day) && html`<h3 className="ct-day">${day}</h3>`}
            <article className="ct-row" aria-label=${entry.keeper + ' · ' + label + ' · ' + row.operation}>
              <div className="ct-line">
                <time dateTime=${instant?.toISOString()} title=${instant?.toISOString()}>${instant ? clock.format(instant) : '—'}</time>
                <button type="button" className="ct-service" aria-label=${label + '만 보기'}
                  onClick=${() => patch({ services: [connection.providerId] })}>
                  <${IdentityMark} providerId=${connection.providerId} providerLabel=${label} /><bdi>${label}</bdi>
                </button>
                <span className="ct-operation" title=${entry.tool}>${row.operation}</span>
                <button type="button" className="ct-keeper" aria-label=${entry.keeper + ' Keeper만 보기'}
                  onClick=${() => patch({ keepers: [entry.keeper] })}>@<bdi>${entry.keeper}</bdi></button>
                ${state?.kind !== 'on' && html`<small>${state?.kind === 'off' ? '현재 꺼짐' : '연결 상태 미확인'}</small>`}
                <span className="ct-outcome" data-state=${outcome} title=${'호출 ' + outcomes[outcome]}>${outcomes[outcome]}</span>
                ${onKeeper && html`<button type="button" className="ct-go" onClick=${() => onKeeper(entry.keeper)}>대화 열기</button>`}
                ${onService && html`<button type="button" className="ct-go" onClick=${() => onService(row)}>서비스별 보기</button>`}
              </div>
              <${TimelineBody} row=${row} renderResult=${renderResult} />
            </article>
          </div>`
        })}
      </div>
      ${remaining > 0 && html`<button type="button" className="ct-next" ref=${next} onClick=${() => setLimit(n => n + batch)}>
        더 보기 · ${remaining}건 남음
      </button>`}
    </div>
  `
}
