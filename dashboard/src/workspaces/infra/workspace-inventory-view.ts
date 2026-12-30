import { useEffect, useId, useState } from 'react'
import type { ChangeEvent, KeyboardEvent } from 'react'
import { html } from '../../lib/html'
import { formatUnixTs } from './types'
import type { SshPool } from './sandboxes-model'
import type { PoolView } from './workspace-pool'
import { addPoint, inventory, selectGroups, type Filter, type Inventory, type Order, type Point, type Query } from './workspace-inventory'
import { WorkerRoutes } from './workspace-routes'
import { useWorkspaceTerminal } from './workspace-terminal'
import { WorkspaceCapacityView } from './workspace-capacity'
import { WorkspaceUsageHistory } from './workspace-history'
import { measurementHint } from './workspace-resources'
import './workspace-inventory.css'
import './workspace-operations.css'

const initial: Query = { filter: 'all', text: '', order: 'state' }
const options = [
  ['state', '실행 상태순'], ['cpu_cores', 'CPU 높은 순'], ['rss_bytes', '메모리 높은 순'], ['age_sec', '오래 켠 순'],
] as const

function count(total: number, partial: boolean) {
  return partial ? total > 0 ? `최소 ${total}대` : '미확인' : `${total}대`
}

function Capacity({ view }: { view: PoolView }) {
  const worker = view.worker
  const label = view.selection === 'default' ? '기본 풀 VM' : '관리 풀 VM'
  if (worker?.state !== 'running') return html`<div>
    <span>${label}</span><strong>—</strong>
    <small>${worker?.state === 'stopped' ? '워커 꺼짐' : view.selection === 'operator' ? '직접 관리' :
        worker?.state === 'empty' ? '미설치' : '측정 불가'}</small>
  </div>`
  const u = worker.usage
  const limits = u.scheduler?.capacity ?? u
  const slots = Math.min(Math.floor(limits.max_cpus / limits.guest_cpus), Math.floor(limits.max_memory_mib / limits.guest_memory_mib))
  const used = u.guests?.filter(g => g.state === 'running').length
  return html`<div>
    <span>${label}</span>
    <strong>${used === undefined ? '—' : `${used}대`}</strong>
    <small>기본 크기 최대 ${slots}대</small>
    ${used === undefined ? html`<small>목록 확인 중</small>` : html`
      <meter aria-label="실행 중인 VM" min="0" max=${Math.max(slots, used)} value=${used} title=${`${label} ${used}대`} />
    `}
  </div>`
}

function History({ at, data }: { at: number | null; data: Inventory }) {
  const { total, partial, locations } = data
  const [points, setPoints] = useState<readonly Point[]>([])
  const [open, setOpen] = useState(false)
  const id = useId()
  useEffect(() => {
    if (at !== null) setPoints(previous => addPoint(previous, { at, total, partial, locations }))
  }, [at, total, partial, locations])
  const peak = Math.max(1, ...points.map(p => p.total))
  const latest = at ?? points.at(-1)?.at
  return html`
    <button className="fc-history" type="button" aria-expanded=${open} aria-controls=${id}
      aria-label="VM 대수 측정 기록" onClick=${() => setOpen(!open)}>
      <span>최근 5분 <span aria-hidden="true">${open ? '▴' : '▾'}</span></span>
      ${points.length < 2 || latest === undefined ? html`<strong>${latest === undefined ? '—' : formatUnixTs(latest).slice(-8)}</strong>` : html`
      <svg viewBox="0 0 220 32" preserveAspectRatio="none" aria-hidden="true">
        <path d="M0 31H220 M0 16H220" stroke="var(--line-1)" strokeDasharray="3 3" />
        ${points.map(p => {
          const h = p.total ? 4 + 26 * p.total / peak : 3
          return html`<rect key=${p.at} x=${216 - (latest - p.at) * 0.715} y=${31 - h}
            width="4" height=${h} rx="1" fill=${p.partial ? 'var(--warn-fg)' : p.total ? 'var(--ok-fg)' : 'var(--fg-3)'}>
            <title>${formatUnixTs(p.at)} · ${count(p.total, p.partial)}</title>
          </rect>`
        })}
      </svg>`}
      <small>${points.length}회 측정 · 기록 보기</small>
    </button>
    <div className="fc-history-log" id=${id} hidden=${!open}>
      <p>마지막 측정까지 5분 동안 이 화면에서 확인한 VM입니다. 측정 사이에 시작하고 끝난 VM은 빠질 수 있습니다.</p>
      <ol>${[...points].reverse().map(p => html`<li key=${p.at}>
        <time>${formatUnixTs(p.at)}</time> <b>${count(p.total, p.partial)}</b>
        <div>${p.partial && html`<span>일부 미확인</span>`}${p.locations.map((loc, i) => html`<div key=${i}>${loc}</div>`)}</div>
      </li>`)}</ol>
    </div>
  `
}

function Summary({ data, view }: { data: Inventory; view: PoolView }) {
  return html`
    <div className="fc-summary" role="group" aria-label="Firecracker 실행 현황">
      <div>
        <span>실행 중인 VM</span>
        <strong data-active=${data.total > 0}>${count(data.total, data.partial)}</strong>
        <small>${data.partial ? '일부 미확인 · ' : ''}워커 ${data.measured}대 집계${data.checks > 0 && ` · 점검 ${data.checks}대 포함`}</small>
      </div>
      <${Capacity} view=${view} />
      <div>
        <span>추가 워커 VM</span>
        <strong>${count(data.linked, data.linkedPartial)}</strong>
        <small>${data.linkedHosts ? `Lima 워커 ${data.linkedHosts}대 집계` : data.linkedPartial ? '연결 확인 필요' : '확인된 추가 워커 없음'}</small>
      </div>
      <${History} at=${view.observed_at} data=${data} />
    </div>
    ${data.registryMissing && !(view.worker?.state === 'unavailable' && view.worker.reason === 'catalog') &&
      html`<p className="fc-unknown">Lima 목록을 읽지 못해 추가 워커를 집계하지 못했습니다.</p>`}
    ${data.excluded.map(row => html`<p className="fc-unknown" key=${row.endpoints.join(',')}>
      <strong>${row.endpoints.join(', ')}</strong> · 집계에서 제외했습니다. ${row.reason ? measurementHint[row.reason] : row.state === 'unverified'
        ? 'Lima 연결 정보와 등록된 사용자·호스트 키를 확인하세요.' : '호스트 키 확인이나 워커 조회를 마치지 못했습니다.'}
    </p>`)}
  `
}

function Controls({ data, query, set }: { data: Inventory; query: Query; set: (q: Query) => void }) {
  const label = (value: Filter) => {
    if (value === 'all') return '전체'
    const amount = value === 'running' ? data.total : data.unmatched
    const name = value === 'running' ? '실행 중' : '배정 확인 필요'
    return data.partial && !amount ? name : `${name} ${amount}`
  }
  return html`
    <div className="fc-filters">
      <div role="group" aria-label="VM 상태 필터">
        ${(['all', 'running', 'unmatched'] as const).map(value => html`
          <button key=${value} type="button" aria-pressed=${query.filter === value}
            onClick=${() => set({ ...query, filter: value })}>${label(value)}</button>`)}
      </div>
      <input type="search" aria-label="워커, Keeper, VM, Goal, Task, 도구 검색" placeholder="워커, Keeper, VM, 작업 검색" value=${query.text}
        onChange=${(e: ChangeEvent<HTMLInputElement>) => set({ ...query, text: e.currentTarget.value })}
        onKeyDown=${(e: KeyboardEvent<HTMLInputElement>) => {
          if (e.key === 'Escape' && !e.nativeEvent.isComposing) {
            e.stopPropagation()
            set({ ...query, text: '' })
          }
        }} />
      <select aria-label="VM 정렬" value=${query.order}
        onChange=${(e: ChangeEvent<HTMLSelectElement>) => set({ ...query, order: e.currentTarget.value as Order })}>
        ${options.map(([value, title]) => html`<option key=${value} value=${value}>${title}</option>`)}
      </select>
    </div>`
}

export interface Bindings {
  pools?: readonly SshPool[]
  complete?: boolean
  onOpen?: (keeper: string) => void
}

export function WorkspaceInventory({ view, fresh, refresh, pools = [], complete = false, onOpen }:
  Bindings & { view: PoolView; fresh: boolean; refresh?: () => void }) {
  const [query, set] = useState<Query>(initial)
  const data = inventory(view, pools, complete)
  const terminal = useWorkspaceTerminal(view, data.managed, fresh && complete, refresh)
  const groups = selectGroups(data.groups, query)
  const searching = query.text.trim().length > 0
  return html`
    ${terminal.dialog}
    ${data.visible && html`<div className="fc-inventory">
      <${Summary} data=${data} view=${view} />
      ${view.worker?.state === 'running' && html`<${WorkspaceCapacityView} worker=${view.worker} />`}
      ${data.groups.length > 0 && html`
        <${Controls} data=${data} query=${query} set=${set} />
        ${!complete && html`<p className="fc-unknown">Keeper 배정 목록을 확인하지 못했습니다. VM에 기록된 이름만 표시합니다.</p>`}
        ${groups.length === 0 && html`<div className="fc-no-match" role="status">
          ${data.partial ? '확인한 범위에 조건과 맞는 VM이 없습니다.' : '조건과 맞는 결과가 없습니다.'}
          <button className="btn-ghost" type="button" onClick=${() => set(initial)}>필터 초기화</button>
        </div>`}
        ${groups.map(g => html`<${WorkerRoutes} key=${g.host.name} group=${g} view=${view} onTerminal=${terminal.open}
          searching=${searching} onOpen=${onOpen} />`)}
      `}
      ${view.worker?.state === 'running' && view.worker.usage.scheduler && html`
        <${WorkspaceUsageHistory} key=${view.worker.name} history=${view.worker.usage.scheduler.history} />`}
      <details className="fc-scope">
        <summary>집계 범위와 측정 기준</summary>
        <p>관리 풀과 등록된 로컬 Lima 워커의 실행 중인 VM을 합산합니다. 주소와 사용자, 호스트 키를 확인하고 같은 워커의 여러 연결을 한 번만 셉니다. 일반 원격 서버와 종료 기록은 제외합니다.</p>
        <p>CPU와 메모리, 디스크 게이지에는 Linux 워커 전체의 사용량이 나옵니다. VM 행에는 Firecracker 프로세스의 CPU 사용량과 상주 메모리(RSS)가 나옵니다.</p>
        <p>요청 수와 유휴 종료 시간은 측정 시점의 값입니다. 새 요청이 오면 종료 시간이 바뀔 수 있습니다. 최근 명령은 이 서버의 Keeper 기록이며 현재 VM보다 앞설 수 있습니다.</p>
        <p>관리 풀의 요청 경로는 이 서버가 보낸 요청과 워커가 같은 VM에 연결한 기록이 맞을 때만 표시합니다. Task는 요청 당시 값이고 Goal은 현재 연결입니다. 서버를 다시 시작하면 이전 요청 경로를 확인할 수 없습니다.</p>
      </details>
    </div>`}`
}
