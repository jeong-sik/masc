/** Personal controls next to the picture picker. The menu always lists the unfiltered sources. */
import { ListFilter, X } from 'lucide-react'
import { useMemo, useRef, useState, type ChangeEvent, type ReactNode } from 'react'
import { PopoverMenu, type PopoverMenuControls } from '../../../components/primitives/popover-menu'
import type { Observed } from '../../../core/resource-cache'
import { html } from '../../../lib/html'
import { keeperGroupName } from '../../../lib/keeper-group'
import { matchesSearchQuery } from '../../../lib/shortcut-search'
import type { KeeperListing } from '../../keepers/keeper-roster-read'
import type { ExecutionTasks } from '../../work/task-sources'
import type { FlowRead } from '../lanes-flows-view'
import type { LanesGoal } from '../lanes-model'
import { ALL_VISIBLE, filterCount, type LookFilters, type PictureFilters } from './look-filters'
import { cableGoals, heldGoal } from './look-scope'
import './look-filter-menu.css'

export function LookFilterMenu({ control, children }: { readonly control: PictureFilters; readonly children: ReactNode }) {
  const bar = useRef<HTMLDivElement>(null)
  const { filters, warning } = control.state.value
  const count = filterCount(filters)
  const label = count === 0 ? '필터' : `필터 ${count}`
  return html`
    <div className="lk-filter-bar" ref=${bar}>
      <${PopoverMenu}
        role="dialog" fitViewport=${true} ariaLabel=${label}
        triggerClassName="ln-view-btn" triggerPressed=${count > 0} triggerTestId="lanes-look-filter"
        triggerLabel=${html`<${ListFilter} size=${16} aria-hidden="true" />${label}`}
        popoverClassName="lk-filter-menu"
      >
        ${({ close }: PopoverMenuControls) => html`
          <header>
            <strong>그림 필터</strong>
            <button type="button" className="ln-view-btn" onClick=${() => { control.change(ALL_VISIBLE); close() }}>전체 초기화</button>
            <button type="button" className="ln-view-btn" aria-label="필터 닫기" onClick=${close}><${X} size=${16} /></button>
          </header>
          <div className="lk-filter-flags">
            <label><input type="checkbox" checked=${filters.working}
              onChange=${() => control.change({ ...filters, working: !filters.working })} />작업 중인 Keeper만</label>
            <label><input type="checkbox" checked=${filters.hideQuiet}
              onChange=${() => control.change({ ...filters, hideQuiet: !filters.hideQuiet })} />조용한 흐름 숨기기</label>
          </div>
          ${children}
          <p>${warning ?? '이 브라우저의 내 계정에 저장됩니다.'}<br />
            필터는 흐름의 실행에 영향을 주지 않으며 질문은 계속 표시됩니다.</p>
        `}
      <//>
      ${count > 0 && html`
        <button type="button" aria-label="그림 필터 초기화" title="그림 필터 초기화" className="ln-view-btn"
          onClick=${() => {
            control.change(ALL_VISIBLE)
            bar.current?.querySelector<HTMLButtonElement>('[aria-haspopup="dialog"]')?.focus()
          }}><${X} size=${14} /></button>
      `}
      ${warning !== null && html`<span role="status">${warning}</span>`}
    </div>
  `
}

const facets = ['flows', 'goals', 'keepers', 'groups'] as const
type Facet = typeof facets[number]
const labels = { flows: '흐름', goals: 'Goal', keepers: 'Keeper', groups: '그룹' }
const idsOf = (f: LookFilters, field: Facet) => field === 'keepers' || field === 'groups' ? f[field] : f[field].ids

interface Sources {
  readonly flows: FlowRead
  readonly roster: Observed<KeeperListing>
  readonly tasks: Observed<ExecutionTasks>
  readonly goals: readonly LanesGoal[]
}

/** A partial list can still contain usable choices. Only mention the sources this tab needs. */
function choiceNotice(facet: Facet, { flows, roster, tasks }: Sources) {
  const pending: string[] = [], failed: string[] = []
  function need(name: string, read: FlowRead | Observed<unknown>) {
    if (read.kind === 'loading') pending.push(name)
    else if (read.kind !== 'value') failed.push(name)
  }
  if (facet !== 'keepers') need('흐름', flows)
  if (facet !== 'flows') need('Keeper 목록', roster)
  if (facet === 'goals') need('작업', tasks)
  if (failed.length > 0) return failed.join('·') + '을 읽지 못해 일부 항목이 빠질 수 있습니다.'
  return pending.length > 0 ? pending.join('·') + '을 불러오는 중입니다.' : null
}

/** Offer Goals with something to show even if the planning read did not supply their titles. */
function options({ flows, roster: listing, tasks, goals }: Sources) {
  const snapshot = flows.kind === 'value' ? flows.snapshot : null
  const keepers = listing.kind === 'value' ? listing.data.rows : []
  const roster = new Map(keepers.map(k => [k.name, k.name]))
  const groups = new Map(snapshot?.groups.map(g => [g.id, g.name]))
  for (const k of keepers) {
    const group = keeperGroupName(k.group)
    if (group !== null && !groups.has(group)) groups.set(group, group)
  }
  const linked = new Set<string>()
  if (snapshot !== null) {
    for (const ids of cableGoals(snapshot, keepers).values()) for (const id of ids) if (typeof id === 'string') linked.add(id)
  }
  for (const task of tasks.kind === 'value' ? tasks.data.tasks : []) {
    const held = heldGoal(task)
    // A task alone can put a Goal in the picture only through a Keeper the reader can see.
    if (held !== null && roster.has(held.name)) linked.add(held.id)
  }
  const titles = new Map(goals.map(g => [g.id, g.title]))
  return {
    flows: new Map(snapshot?.patches.map(p => [p.id, p.name.trim() || p.id])),
    goals: new Map([...linked].map(id => [id, titles.get(id) ?? id])),
    keepers: roster,
    groups,
  }
}

export function LookFilterChoices(props: Sources & { readonly control: PictureFilters; readonly goalNotice: string | null }) {
  const { control, flows, roster, tasks, goals } = props
  const { filters } = control.state.value
  const [facet, setFacet] = useState<Facet>(() => facets.find(field => idsOf(filters, field).length > 0) ?? 'flows')
  const [query, setQuery] = useState('')
  const search = useRef<HTMLInputElement>(null)
  const items = useMemo(() => options({ flows, roster, tasks, goals }), [flows, roster, tasks, goals])[facet]
  const notice = choiceNotice(facet, props)
  const missing = notice === null ? '현재 목록에 없음' : '목록 확인 전'
  const ids = idsOf(filters, facet)
  const choice = facet === 'keepers' || facet === 'groups' ? null : filters[facet]
  const selected = new Set(ids)
  // Keep an absent selection removable during refresh and after a rename or deletion.
  const rows = [...new Set([...items.keys(), ...ids])].filter(id => matchesSearchQuery(query, [id, items.get(id)]))
  const toggle = (id: string) => {
    const next = selected.has(id) ? ids.filter(value => value !== id) : [...ids, id]
    // Clearing a selection that disappeared from the source also removes its checkbox.
    if (!items.has(id)) search.current?.focus({ preventScroll: true })
    control.change({ ...filters, [facet]: choice === null ? next : { ...choice, ids: next } })
  }
  return html`
    <div className="lk-filter-facets" role="group" aria-label="필터 대상">
      ${facets.map(field => {
        const count = idsOf(filters, field).length
        return html`<button type="button" key=${field} className="ln-view-btn" aria-pressed=${field === facet}
          onClick=${() => { setFacet(field); setQuery('') }}>${labels[field]}${count > 0 && html`<b>${count}</b>`}</button>`
      })}
    </div>
    ${choice === null ? html`<p>선택한 Keeper와 그룹 구성원이 주고받는 연결을 표시합니다.</p>` : html`
      <div role="group" aria-label="표시 방법" className="lk-filter-modes">
        ${(['hide', 'only'] as const).map(mode => html`
          <button type="button" key=${mode} className="ln-view-btn" aria-pressed=${choice.mode === mode}
            onClick=${() => control.change({ ...filters, [facet]: { ...choice, mode } })}>
            ${mode === 'hide' ? '선택 숨기기' : '선택만 보기'}
          </button>
        `)}
      </div>
    `}
    ${facet === 'goals' && html`
      <p>연결이나 현재 Keeper의 작업에 쓰이는 Goal을 고르세요. 여러 Goal이 쓰는 연결은 모두 숨길 때 사라집니다. Goal 없는 신호도 받으면 남습니다.</p>
      ${props.goalNotice !== null && html`<p role="status">${props.goalNotice}</p>`}
    `}
    ${notice !== null && html`<p role="status">${notice}</p>`}
    <input ref=${search} className="ap-input" type="search" placeholder=${labels[facet] + ' 이름 또는 ID 검색'}
      aria-label=${labels[facet] + ' 검색'} value=${query} autoComplete="off"
      onChange=${(e: ChangeEvent<HTMLInputElement>) => setQuery(e.currentTarget.value)} />
    <div className="lk-filter-rows" key=${facet} role="group" aria-label=${labels[facet] + ' 선택'}>
      ${rows.length === 0 && notice === null && html`<p role="status">${query ? '검색 결과가 없습니다.' : '선택할 항목이 없습니다.'}</p>`}
      ${rows.map(id => {
        const title = items.get(id)
        return html`
          <label key=${id}>
            <input type="checkbox" checked=${selected.has(id)} value=${id} onChange=${() => toggle(id)} />
            <span>${title ?? id}
              ${title !== id && html`<small>${title === undefined ? missing : id}</small>`}
            </span>
          </label>
        `
      })}
    </div>
  `
}
