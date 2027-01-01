import { html } from '../../lib/html'
import type { RunningWorker, WorkspaceCapacity } from './workspace-pool'

const int = new Intl.NumberFormat('ko-KR')

export function additionalGuests(c: WorkspaceCapacity): number {
  return Math.min(Math.floor(c.available_cpus / c.guest_cpus), Math.floor(c.available_memory_mib / c.guest_memory_mib))
}

export function withheld(max: number, used: number, free: number, stopping: boolean) {
  const unavailable = Math.max(0, max - used - free)
  return { queued: stopping ? 0 : unavailable, closed: stopping ? unavailable : 0 }
}

function Budget({ label, max, used, free, unit, stopping }: {
  label: string; max: number; used: number; free: number; unit: string; stopping: boolean
}) {
  const { queued, closed } = withheld(max, used, free, stopping)
  return html`<div className="fc-budget">
    <div className="fc-line">
      <span>${label}</span><b>${int.format(free)} / ${int.format(max)} ${unit} 여유</b>
    </div>
    <div className="fc-budget-bar" aria-hidden="true">
      <i style=${{ flex: Math.min(used, max) }}></i><i style=${{ flex: queued + closed }}></i><i style=${{ flex: free }}></i>
    </div>
    <span>예약 ${int.format(used)} ${unit}${queued > 0 && ` · 대기 작업 우선 ${int.format(queued)} ${unit}`}${closed > 0 &&
      ` · 종료로 배정 중단 ${int.format(closed)} ${unit}`}</span>
  </div>`
}

export function WorkspaceCapacityView({ worker }: { worker: RunningWorker }) {
  const c = worker.usage.scheduler?.capacity
  if (!c) return html`<div className="fc-compact">
    <strong>관리 풀 추가 기동 가능 대수 미확인</strong>
    <span>${worker.usage.worker_current === false
      ? '관리 워커 설정에서 서비스를 업데이트하면 자원 예약과 사용 기록을 볼 수 있습니다.'
      : '워커가 예약 정보를 보내지 않았습니다. 실행 대수만으로 남은 자리를 계산할 수 없습니다.'}</span>
  </div>`
  const additional = additionalGuests(c)
  const queue = c.workspace_queue
  const allocated = c.reserved_cpus > c.max_cpus || c.reserved_memory_mib > c.max_memory_mib
  const priority = withheld(c.max_cpus, c.reserved_cpus, c.available_cpus, c.stopping).queued > 0
    || withheld(c.max_memory_mib, c.reserved_memory_mib, c.available_memory_mib, c.stopping).queued > 0
  const detail = c.stopping ? '서비스 종료 중' : allocated ? '기존 예약이 현재 한도를 초과합니다.'
    : !additional && c.unconfirmed ? '반환 확인 필요' : !additional && priority ? '대기 작업 우선'
    : !additional && (c.releasing || c.releasing_jobs) ? '자원 반환 중' : !additional && c.idle ? '유휴 VM이 자원을 보유 중'
    : !additional ? '예약 한도 도달' : `한 대당 ${c.guest_cpus} vCPU · ${int.format(c.guest_memory_mib)} MiB`
  return html`<section className="fc-ops" aria-label="관리 풀 예약과 가용 자원">
    <div className="fc-budgets">
      <div className="fc-headroom">
        <span>관리 풀 · 추가 기동 가능</span>
        <strong data-free=${additional > 0}>${additional}대</strong>
        <span>${detail}</span>
      </div>
      <${Budget} label="CPU" unit="vCPU" stopping=${c.stopping}
        max=${c.max_cpus} used=${c.reserved_cpus} free=${c.available_cpus} />
      <${Budget} label="메모리" unit="MiB" max=${c.max_memory_mib} stopping=${c.stopping}
        used=${c.reserved_memory_mib} free=${c.available_memory_mib} />
    </div>
    <div className="fc-states">
      <span>시작 중 <b>${c.starting}</b></span>
      <span>사용 중 <b>${c.busy}</b></span>
      <span>유휴 <b>${c.idle}</b></span>
      <span>반환 중 <b>${c.releasing}</b></span>
      ${c.unconfirmed > 0 && html`<span className="fc-unknown">반환 미확인 <b>${c.unconfirmed}</b></span>`}
      ${queue ? html`<span className="fc-queue" data-full=${queue.waiting >= queue.limit}>
        VM 배정 대기 <b>${queue.waiting}</b> / ${queue.limit}명
        <meter aria-label="VM 배정 대기" min="0" max=${Math.max(queue.limit, queue.waiting)}
          value=${queue.waiting} aria-valuetext=${`${queue.waiting}명 대기, 한도 ${queue.limit}명`} />
        ${queue.waiting >= queue.limit && '대기열 가득 참'}
      </span>` : html`<span>VM 배정 대기 미확인</span>`}
      <span>계산 작업 대기 <b>${c.queued_jobs}</b>건</span>
      ${(c.running_jobs > 0 || c.releasing_jobs > 0) && html`<span>계산 중 ${c.running_jobs}건 · 반환 중 ${c.releasing_jobs}건</span>`}
    </div>
    <details>
      <summary>가용 대수 계산 기준</summary>
      <p>이 워커에서 기본 크기(${c.guest_cpus} vCPU · ${int.format(c.guest_memory_mib)} MiB)로 새로 시작할 수 있는 VM 수입니다.
        대기 작업의 우선 배정분을 빼고 CPU와 메모리 중 먼저 소진되는 자원을 기준으로 합니다.</p>
      <p>유휴 VM과 반환이 끝나지 않은 자원도 예약에 포함됩니다. 자신의 VM이 켜져 있는 Keeper는 빈자리가 없어도 재사용할 수 있습니다.
        파일이 있는 기존 VM은 크기가 다를 수 있습니다. SSH 동시 요청 한도와 Linux의 실제 사용률은 별도로 측정합니다.</p>
      ${queue ? html`<p>VM 배정 대기는 자리가 나기를 기다리는 Keeper 수입니다. 여러 요청이 한 자리를 공유하고
        마지막 연결이 끊기면 대기가 취소됩니다. 자원이 반환되면 자동 배정합니다. 대기열이 가득 차면 새 Keeper는 기다릴 수 없습니다.</p>`
        : html`<p>이 워커는 배정 대기 정보를 보내지 않았습니다. 관리 워커 설정에서 서비스 버전을 확인하세요.</p>`}
    </details>
  </section>`
}
