import type { ReactNode } from 'react'
import { html } from '../../lib/html'
import { formatBinaryBytes as bytes } from './host-storage-card'
import { formatUnixTs } from './types'
import type { PoolView, RunningWorker } from './workspace-pool'

const int = new Intl.NumberFormat('ko-KR')
const short = (identity: string) => identity.split('/')[0]?.slice(0, 10)

function Gauge({ label, value, total, caption, detail }: {
  label: string; value: number | null; total: number; caption: string; detail: string
}) {
  return html`
    <div className="fc-meter">
      <span>${label}</span>
      <strong>${caption}</strong>
      ${value === null
        ? html`<div className="fc-track"></div>`
        : html`<meter aria-label=${label} title=${caption} min="0" max=${total} value=${value}></meter>`}
      <span>${detail}</span>
    </div>
  `
}

export function WorkerResources({ worker, source, canManage, upgrade }: {
  worker: RunningWorker; source: string | null; canManage: boolean; upgrade: ReactNode
}) {
  const u = worker.usage
  const running = u.guests?.filter(g => g.state === 'running').length ?? null
  const slots = Math.min(Math.floor(u.max_cpus / u.guest_cpus), Math.floor(u.max_memory_mib / u.guest_memory_mib))
  const memory = u.memory_total - u.memory_available
  const disk = u.disk_total - u.disk_available
  const current = source !== null && u.shim_source === source
  return html`
    <div className="fc-resources" aria-label="Linux 워커 자원" role="group">
      <div className="fc-grid">
        <${Gauge} label="실행 중인 VM" value=${running} total=${slots}
          caption=${running === null ? '집계 중' : `${running} / ${slots}대`} detail=${`유휴 ${u.idle_sec}초 후 종료`} />
        <${Gauge} label="CPU" value=${u.cpu_percent} total=${100}
          caption=${u.cpu_percent === null ? '측정 불가' : `${u.cpu_percent}%`}
          detail=${`워커 전체 · ${worker.cpus} vCPU`} />
        <${Gauge} label="메모리" value=${memory} total=${u.memory_total}
          caption=${bytes(memory)} detail=${`${Math.round(100 * memory / u.memory_total)}% 사용 · ${bytes(u.memory_available)} 여유`} />
        <${Gauge} label="디스크" value=${disk} total=${u.disk_total}
          caption=${bytes(disk)} detail=${`${Math.round(100 * disk / u.disk_total)}% 사용 · ${bytes(u.disk_available)} 여유`} />
      </div>
      ${u.guests === null
        ? html`<p>VM 목록을 아직 읽지 못했습니다. 다음 측정에서 다시 확인합니다.</p>`
        : u.guests.length === 0
        ? html`<p>지금은 Linux 워커만 켜져 있습니다. Keeper가 파일을 열거나 명령을 실행하면 VM이 켜집니다.</p>`
        : html`<ul role="list" className="fc-guests">
            ${u.guests.map(g => html`
              <li key=${g.keeper}>
                <strong>${g.keeper === '.install' ? '설치 점검용 VM' : g.keeper}</strong>
                <span className="sbx-pill" data-tone=${g.state === 'running' ? 'ok' : 'muted'}>
                  ${g.state === 'running' ? '실행 중' : '종료됨'}
                </span>
                ${g.cpus} vCPU · ${bytes(g.memory)} 할당
              </li>`)}
          </ul>`}
      <div className="fc-build" data-tone=${current ? 'ok' : 'warn'}>
        <strong>${current ? '워커 설정과 서버 빌드 일치' : source ? '워커 설정과 서버 빌드가 다릅니다' : '서버 빌드 미확인'}</strong>
        <span>워커 <code title=${u.shim_source}>${short(u.shim_source)}</code></span>
        ${source && html`<span>서버 <code title=${source}>${short(source)}</code></span>`}
        ${!current && source && canManage && (!worker.local_shim
          ? html`<span>서버와 같은 버전의 ARM64 게스트 실행 파일을 MASC에 설치한 뒤 상태를 확인하세요.</span>`
          : u.guests === null || u.guests.length > 0
            ? html`<span>모든 VM이 꺼지고 자원 정리가 끝나면 업데이트할 수 있습니다.</span>`
            : upgrade)}
      </div>
      <details>
        <summary>워커 사양과 측정 기준</summary>
        <p>${worker.name} · ${worker.cpus} vCPU · ${bytes(worker.memory)} 메모리 · ${bytes(worker.disk)} 디스크</p>
        <p>작업 공간에 총 ${u.max_cpus} vCPU와 ${int.format(u.max_memory_mib)} MiB를 배정합니다.
          VM 한 대의 기본값은 ${u.guest_cpus} vCPU와 ${int.format(u.guest_memory_mib)} MiB입니다.</p>
        <p>CPU와 메모리, 디스크는 Linux 워커에서 측정합니다. 메모리와 디스크는 전체 용량에서 사용 가능한 공간을 뺀 값입니다.
          VM 수는 측정 순간의 값입니다. 짧은 작업은 측정 사이에 끝날 수 있습니다.</p>
      </details>
    </div>
  `
}

export function hostNotice(view: PoolView): string | null {
  if (view.selection === 'operator') return `직접 관리하는 기본 연결 ${view.endpoint}을 유지합니다. 이 화면에서 해당 연결을 덮어쓸 수 없습니다.`
  const w = view.worker
  if (!w) return view.operation?.phase === 'running' ? null : '이 Mac에서 준비 상태를 확인하고 있습니다.'
  switch (w.state) {
    case 'linux': return '이 서버는 Linux에서 실행 중입니다. Linux에서는 KVM을 사용해 Firecracker를 직접 구성하세요. 이 마법사는 Mac용 Lima 워커를 관리합니다.'
    case 'unsupported': return '이 서버에서는 중첩 가상화를 사용할 수 없습니다. 호환되는 Apple Silicon Mac에서 설정하세요.'
    case 'lima_missing': return 'Linux 워커를 실행할 Lima가 없습니다. 이 Mac에 Lima 2 이상을 설치하고 다시 확인하세요.'
    case 'lima_version': return 'Lima 2 이상이 필요합니다. 이 Mac의 Lima를 업데이트한 뒤 다시 확인하세요.'
    case 'missing': return '기존 연결에 맞는 워커 기록을 찾지 못했습니다. 다른 워커를 만들지 않고 파일과 배정을 보존했습니다.'
    case 'unavailable': return '워커를 확인하지 못했습니다. Mac의 Lima, 워커 연결과 서비스 상태를 확인한 뒤 다시 측정하세요.'
    case 'transition': return 'Linux 워커가 상태를 변경하고 있습니다. 잠시 뒤 다시 측정합니다.'
    case 'stopped': return 'Linux 워커가 꺼져 있습니다. 실행 점검을 하면 워커와 점검용 VM을 켭니다.'
    case 'empty':
    case 'incomplete':
      if (!w.local_shim) return '이 설치본에 맞는 ARM64 게스트 실행 파일이 필요합니다. MASC 설치를 완료한 후 다시 확인하세요.'
      return w.state === 'incomplete' ? '완료되지 않은 설치가 있습니다. 받은 파일을 검사하고 이어서 진행할 수 있습니다.'
        : '이 Mac에서 오프라인 작업 공간을 준비할 수 있습니다.'
    case 'running': return null
  }
}

export function ResourceStamp({ view, paused }: { view: PoolView; paused: boolean }) {
  return html`<span className="fc-stamp">
    ${view.refreshing && !paused ? '측정 중…' : view.observed_at === null ? null : `측정 ${formatUnixTs(view.observed_at)}`}
    ${paused && ' · 자동 측정 멈춤'}
  </span>`
}
