import { useId, useState } from 'react'
import { html } from '../../lib/html'
import { entityPath, keeperPath, ROUTE } from '../../routes/paths'
import { formatBinaryBytes as bytes } from './host-storage-card'
import { formatUnixTs } from './types'
import { WorkerMeters } from './workspace-resources'
import { routeReceipts, type Route, type WorkerGroup } from './workspace-inventory'
import type { PoolView, WorkspaceGuest, WorkspaceReceipt } from './workspace-pool'
import { TerminalButton } from './workspace-terminal'

const icons = {
  server: 'M4 4h16v6H4z M4 14h16v6H4z M7 7h1 M7 17h1',
  keeper: 'M12 12a4.5 4.5 0 1 0 0-9 4.5 4.5 0 1 0 0 9 M4 21v-1a7 6 0 0 1 7-6h2a7 6 0 0 1 7 6v1',
  vm: 'M3 4h18v13H3z M7 8l3 2.5L7 13 M13 13h3 M8 21h8 M12 17v4',
  check: 'M9 3h6 M10 3v7L4 20q0 1 2 1h12q2 0 2-1l-6-10V3 M8 14h8',
}
function Icon({ name }: { name: keyof typeof icons }) {
  return html`<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor"
    strokeLinecap="round" strokeLinejoin="round" strokeWidth="1.7" aria-hidden="true"><path d=${icons[name]} /></svg>`
}

function duration(sec: number) {
  const minutes = Math.floor(sec / 60)
  if (minutes < 1) return `${sec}초`
  if (minutes < 60) return `${minutes}분`
  return `${Math.floor(minutes / 60)}시간 ${minutes % 60}분`
}

function activity(guest: WorkspaceGuest) {
  if (guest.state === 'stopped') return '실행 대수에서 제외'
  if (guest.users === undefined) return '요청 수 미확인'
  if (guest.terminal) return guest.users > 1 ? `운영자 터미널 · 요청 ${guest.users - 1}건` : '운영자 터미널 사용 중'
  if (guest.users > 0) return `요청 ${guest.users}건 처리 중`
  return `유휴 · 종료까지 약 ${guest.idle_left_sec}초`
}

const cores = (guest: WorkspaceGuest) => guest.cpu_cores == null ? '미측정' : `${guest.cpu_cores} 코어`
const rss = (guest: WorkspaceGuest) => guest.rss_bytes == null ? '미측정' : bytes(guest.rss_bytes)

function RequestPath({ call, current }: { call: WorkspaceReceipt; current: boolean }) {
  const kind = call.turn_kind === 'direct' ? '직접 요청' : call.turn_kind === 'autonomous' ? '자율 실행' : '요청 유형 미확인'
  return html`<div className="fc-origin">
    <span className="sbx-pill" data-tone=${current ? 'info' : 'muted'}>${current ? '처리 중' : '마지막 실행 연결'}</span>
    ${call.task_id && html`
      ${call.goal_ids?.length
        ? call.goal_ids.map(goal => html`<a key=${goal} href=${'#' + entityPath(ROUTE.workGoals, goal)}
             title="이 Task에 현재 연결된 Goal">${goal}</a>`)
        : html`<span>${call.goal_ids ? '연결된 Goal 없음' : 'Goal 미확인'}</span>`}
      <span aria-hidden="true">→</span>
      <a href=${'#' + entityPath(ROUTE.workTasks, call.task_id)}>${call.task_id}</a>
      <span aria-hidden="true">→</span>`}
    <strong>${call.tool ?? '도구 미확인'}</strong>
    <span>${kind}${!call.task_id && ' · Task 미확인'}</span>
    <time>${formatUnixTs(call.at)}</time>
  </div>`
}

function Details({ guest, route, group }: { guest: WorkspaceGuest; route: Route; group: WorkerGroup }) {
  const running = guest.state === 'running'
  return html`
    <dl className="fc-inspect">
      <div><dt>VM 이름</dt><dd>${guest.id ?? '미보고'}</dd></div>
      <div><dt>실행 세대</dt><dd><code>${guest.generation ?? '미보고'}</code></dd></div>
      <div><dt>할당한 자원</dt><dd>${guest.cpus} vCPU · ${bytes(guest.memory)}</dd></div>
      ${running && html`<div><dt>Firecracker 프로세스</dt><dd>CPU ${cores(guest)} · RSS ${rss(guest)}</dd></div>`}
      <div><dt>Linux 워커</dt><dd>${group.host.name}</dd></div>
      <div><dt>등록된 연결</dt><dd>${group.endpoints.join(', ') || '등록 정보 없음'}</dd></div>
    </dl>
    ${route.kind === 'label' && html`<p>${routeReceipts(group.managed, route).length
      ? '이 서버가 보낸 요청과 VM 연결은 확인했습니다. 현재 Keeper 배정은 미확인입니다.'
      : group.managed ? 'VM에 기록된 이름입니다. 현재 배정과 요청 경로를 확인하지 못했습니다.'
      : '같은 계정에 여러 작업 공간이 있을 수 있어 VM 이름만으로 요청자를 확인할 수 없습니다.'}</p>`}
    ${running && guest.users === undefined && html`<p>이 VM은 요청 수를 보고하지 않았습니다. CPU 사용량만으로 작업 여부를 알 수 없습니다.</p>`}
  `
}

type RouteProps = { group: WorkerGroup; view: PoolView; fresh: boolean; onOpen?: (keeper: string) => void }

function RouteLine({ route, group, view, fresh, onOpen }: RouteProps & { route: Route }) {
  const { keeper, guest, binding, kind } = route
  const [expanded, setExpanded] = useState(false)
  const id = useId()
  const running = guest?.state === 'running'
  const unknown = group.running === null
  const label = kind === 'check' ? '설치 점검용 VM' : keeper
  // A VM label can belong to another workspace on the same Linux login.
  // Its location is known, but the SSH route that started it is not.
  const latest = binding?.pool.keeperDispatches.find(d => d.keeper === keeper && d.kind === 'observed')
  const receipts = routeReceipts(group.managed, route)
  const identified = receipts.length > 0
  const location = (kind === 'label' && !identified) || kind === 'check'
  const endpoint = location ? group.host.name : binding?.pool.name ?? group.endpoints.join(' · ')
  const missing = group.managed && running && guest.users !== undefined
    ? guest.users - (guest.terminal ? 1 : 0) - (guest.requests?.length ?? 0) : 0
  const source = kind === 'check' ? '설치·실행 점검' : kind === 'label'
    ? (identified ? '요청 Keeper · 배정 미확인' : binding ? '배정 이름 일치 · 요청자 미확인'
      : guest?.state === 'stopped' ? '종료 기록의 VM 라벨' : 'VM 라벨 · 배정 확인 필요')
    : '배정 Keeper'
  const status = running ? '실행 중' : guest ? '종료됨' : unknown ? '대수 미확인'
    : group.managed ? '요청 대기' : '일치하는 VM 없음'
  return html`
    <li className="fc-route" data-running=${running} data-label-only=${kind === 'label' && !identified}>
      <div className="fc-flow">
        <div>
          <span className="fc-label" data-warn=${running && kind === 'label'}>
            <${Icon} name=${kind === 'check' ? 'check' : 'keeper'} />${source}
          </span>
          ${binding && onOpen ? html`<button className="fc-keeper" type="button"
            aria-label=${`${keeper} Keeper 샌드박스 설정`} onClick=${() => onOpen(keeper)}>
              ${label}<span aria-hidden="true"> ↗</span></button>` : html`<strong>${label}</strong>`}
          ${latest && !identified && html`<small>Keeper 최근 명령 ${formatUnixTs(latest.event.atUnix)}</small>`}
        </div>
        <i aria-hidden="true"></i>
        <div>
          <span className="fc-label"><${Icon} name="server" />${location ? 'Linux 워커' : group.managed ? '관리 풀' : '워커의 SSH 연결'}</span>
          <strong>${endpoint || group.host.name}</strong>
          ${running && kind !== 'check' && !identified && html`<small>${
            kind === 'managed' && guest.users === (guest.terminal ? 1 : 0)
              ? '처리 중인 Keeper 요청 없음' : '요청 경로 미확인'}</small>`}
        </div>
        <i aria-hidden="true"></i>
        <div>
          <span className="fc-label"><${Icon} name="vm" />게스트 VM</span>
          <strong className="fc-running">${status}${running && guest.age_sec !== undefined && ` · ${duration(guest.age_sec)}`}</strong>
          <small>${guest ? activity(guest) : unknown ? '목록을 읽지 못함' : group.managed ? '요청 시 자동 시작' : '배정 목록 기준'}</small>
          ${kind === 'standby' && binding && html`<a className="fc-watch-link"
            href=${'#' + keeperPath(keeper, 'work-sandbox')}>Keeper 출력 보기 ↗</a>`}
          ${group.managed && kind === 'managed' && running && guest.operator_console && guest.generation && html`
            <${TerminalButton} key=${JSON.stringify([view.revision, endpoint, keeper])}
              guest=${guest} view=${view} fresh=${fresh} />`}
        </div>
        ${guest && html`<div>
          <span className="fc-label">${running ? 'CPU · 상주 메모리' : '종료 전 할당량'}</span>
          <strong>${running ? `${cores(guest)} · ${rss(guest)}` : `${guest.cpus} vCPU · ${bytes(guest.memory)}`}</strong>
          ${running && html`<small>할당 ${guest.cpus} vCPU · ${bytes(guest.memory)}</small>`}
        </div>
        <button type="button" className="fc-inspect-toggle" aria-expanded=${expanded} aria-controls=${id}
          aria-label=${`${label} VM 상세`} onClick=${() => setExpanded(!expanded)}>
          <span aria-hidden="true">${expanded ? '⌃' : '⌄'}</span><span>상세</span>
        </button>`}
      </div>
      ${receipts.map((call, index) => html`<${RequestPath} key=${index} call=${call} current=${!!guest?.requests?.length} />`)}
      ${identified && missing > 0 && html`<small className="fc-unknown">처리 중인 요청 ${missing}건의 경로는 미확인입니다.</small>`}
      ${guest && html`<div className="fc-inspector" id=${id} hidden=${!expanded}>
        ${expanded && html`<${Details} guest=${guest} route=${route} group=${group} />`}
        ${expanded && running && kind !== 'check' && (kind !== 'managed' || !guest.operator_console || !guest.generation)
          && html`<p>터미널은 관리 풀에 배정된 운영 Keeper와 실행 중인 VM을 확인한 경우에 열 수 있습니다.</p>`}
      </div>`}
    </li>`
}

export function WorkerRoutes({ group, view, fresh, searching, onOpen }: RouteProps & { searching: boolean }) {
  const automatic = view.selection === 'default'
  const { host, managed, routes, running, assigned } = group
  const vcpus = host.usage.guests?.reduce((n, vm) => n + (vm.state === 'running' ? vm.cpus : 0), 0)
  const stopped = routes.filter(r => r.guest?.state === 'stopped')
  const standby = routes.filter(r => !r.guest)
  const fold = !searching && standby.length > 3
  const visible = routes.filter(r => r.guest?.state !== 'stopped' && (!fold || r.guest))
  const row = (r: Route) => html`<${RouteLine} key=${r.guest?.generation ?? `${r.kind}:${r.keeper}`}
    route=${r} group=${group} view=${view} fresh=${fresh} onOpen=${onOpen} />`
  return html`
    <section className="fc-host" aria-label=${`Linux 워커 ${host.name}`}>
      <div className="fc-host-head fc-line">
        <div className="sbx-inline">
          <${Icon} name="server" /><strong>${host.name}</strong>
          <span className="sbx-pill" data-tone=${managed ? 'info' : 'muted'}>
            ${managed ? automatic ? '새 Keeper 기본' : '관리 워커' : '추가 워커'}
          </span>
        </div>
        <div className="sbx-inline">
          <span>${assigned === null ? '배정 미확인' : `배정 ${assigned}명`}</span>
          ${'idle_sec' in host.usage && html`<span>유휴 ${host.usage.idle_sec}초 후 종료</span>`}
          <span className="sbx-pill" data-tone=${running === null ? 'warn' : running > 0 ? 'ok' : 'muted'}>
            ${running === null ? 'VM 집계 중' : running > 0 ? `VM ${running}대 실행 중` : '워커만 실행 중'}
          </span>
        </div>
      </div>
      <${WorkerMeters} worker=${host} />
      ${vcpus !== undefined && vcpus > host.cpus && html`<p className="fc-unknown">
        VM에 총 ${vcpus} vCPU를 할당해 워커 ${host.cpus} vCPU를 공유합니다. 실제 CPU 사용률은 위 게이지에서 확인하세요.
      </p>`}
      ${running === null && html`<p className="fc-unknown">VM 목록을 읽지 못했습니다. 다음 측정에서 다시 확인합니다.</p>`}
      ${visible.length > 0 && html`<ul className="fc-routes" role="list">${visible.map(row)}</ul>`}
      ${fold && html`<details className="fc-stopped">
        <summary>${running === null ? '배정 목록' : '일치하는 VM이 없는 Keeper'} ${standby.length}명</summary>
        <ul className="fc-routes" role="list">${standby.map(row)}</ul>
      </details>`}
      ${routes.length === 0 && running === 0 && html`<p>${assigned === 0 ? '배정된 Keeper가 없습니다.' : '실행 중인 VM이 없습니다.'}</p>`}
      ${stopped.length > 0 && html`<details className="fc-stopped" key=${searching} open=${searching || undefined}>
        <summary>종료 기록 ${stopped.length}건</summary>
        <ul className="fc-routes" role="list">${stopped.map(row)}</ul>
      </details>`}
    </section>`
}
