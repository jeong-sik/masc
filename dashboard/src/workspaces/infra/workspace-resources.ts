import type { ReactNode } from 'react'
import { html } from '../../lib/html'
import { formatBinaryBytes as bytes } from './host-storage-card'
import { formatUnixTs } from './types'
import type { LinkedWorker, MeasurementFailure, PoolView, RunningWorker } from './workspace-pool'

const int = new Intl.NumberFormat('ko-KR')
const short = (identity: string) => identity.split('/')[0]?.slice(0, 12)

function Gauge({ label, value, total, caption, detail, prefix }: {
  label: string; value: number | null; total: number; caption: string; detail: string; prefix: string
}) {
  return html`
    <div className="fc-meter">
      <span>${label}</span>
      <strong>${caption}</strong>
      ${value === null
        ? html`<div className="fc-track"></div>`
        : html`<meter aria-label=${prefix + label} title=${caption} min="0" max=${total} value=${value}></meter>`}
      <span>${detail}</span>
    </div>
  `
}

export function WorkerMeters({ worker }: { worker: RunningWorker | LinkedWorker }) {
  const u = worker.usage
  const memory = u.memory_total - u.memory_available
  const disk = u.disk_total - u.disk_available
  const prefix = 'local_shim' in worker ? '' : worker.name + ' '
  return html`
    <div className="fc-grid" role="group" aria-label=${`${worker.name} 워커 자원`}>
      <${Gauge} prefix=${prefix} label="CPU" value=${u.cpu_percent} total=${100}
        caption=${u.cpu_percent === null ? '측정 불가' : `${u.cpu_percent}%`} detail=${`${worker.cpus} vCPU`} />
      <${Gauge} prefix=${prefix} label="메모리" value=${memory} total=${u.memory_total}
        caption=${bytes(memory)} detail=${`${Math.round(100 * memory / u.memory_total)}% · ${bytes(u.memory_available)} 여유`} />
      <${Gauge} prefix=${prefix} label="디스크" value=${disk} total=${u.disk_total}
        caption=${bytes(disk)} detail=${`${Math.round(100 * disk / u.disk_total)}% · ${bytes(u.disk_available)} 여유`} />
    </div>`
}

function Version({ title, value, status, warning }: {
  title: string; value: string | undefined | null; status: string; warning?: boolean
}) {
  return html`<div>
    <dt>${title}</dt>
    <dd><code title=${value ?? undefined}>${value ? short(value) : '미확인'}</code></dd>
    <dd data-warning=${warning}>${status}</dd>
  </div>`
}

export function WorkerResources({ worker, view, canManage, upgrade }: {
  worker: RunningWorker; view: PoolView; canManage: boolean; upgrade: ReactNode
}) {
  const source = view.source
  const page = __MASC_SOURCE_IDENTITY__
  const u = worker.usage
  const pageMismatch = !!page && !!source && page !== source
  const shimMismatch = !!source && u.shim_source !== source
  const needsUpdate = shimMismatch || u.worker_current === false
  const started = view.server_started_at ? `${formatUnixTs(view.server_started_at)} 시작` : '시작 시각 미확인'
  const summary = needsUpdate ? '워커 업데이트 필요'
    : !source ? '서버 빌드 미확인' : u.worker_current ? '서비스와 게스트 설정 일치' : '게스트 설정 일치 · 서비스 버전 미확인'
  return html`
    <div className="fc-resources" aria-label="관리 워커 설정" role="group">
      <div className="fc-line">
        <strong>관리 워커 설정 · ${worker.name}</strong>
        <span className="sbx-pill" data-tone=${needsUpdate ? 'warn' : source && u.worker_current ? 'ok' : 'muted'}>${summary}</span>
      </div>
      <dl className="fc-versions">
        <${Version} title="실행 중인 서버" value=${source}
          status=${view.server_pid ? `${started} · PID ${view.server_pid}` : started} />
        <${Version} title="이 브라우저의 화면" value=${page} warning=${pageMismatch}
          status=${!page || !source ? '비교 불가' : pageMismatch ? '서버와 다름' : '서버와 일치'} />
        <${Version} title="워커 서비스 패키지" value=${u.worker_hash} warning=${u.worker_current === false}
          status=${u.worker_current === undefined ? '비교 불가' : u.worker_current ? '서버 제공본과 일치' : '서버 제공본과 다름'} />
        <${Version} title="워커의 게스트 설정" value=${u.shim_source} warning=${shimMismatch}
          status=${!source ? '비교 불가' : shimMismatch ? '서버와 다름' : '서버와 일치'} />
      </dl>
      ${pageMismatch && html`<p className="fc-build" data-tone="warn">
        화면을 새로고침하세요. 계속 다르면 서버와 같은 빌드의 대시보드가 설치됐는지 확인하세요.</p>`}
      ${needsUpdate && source && canManage && html`<div className="fc-build" data-tone="warn">
        ${!worker.local_shim
          ? html`<span>서버와 같은 버전의 ARM64 게스트 실행 파일을 MASC에 설치한 뒤 상태를 확인하세요.</span>`
          : u.guests === null || u.guests.length > 0
            ? html`<span>모든 VM이 꺼지고 자원 정리가 끝나면 업데이트할 수 있습니다.</span>`
            : html`<span>관리 워커가 비어 있습니다. 적용 내용을 먼저 확인하세요.</span>${upgrade}`}
      </div>`}
      <details>
        <summary>관리 워커 사양과 VM 할당 한도</summary>
        <p>서비스는 워커에 저장된 패키지의 SHA-256으로 비교합니다. 게스트 설정은 다음 기동에 사용할 실행 파일입니다.
          현재 게스트에서의 실제 동작은 실행 점검으로 확인하세요. Mac의 ARM64 실행 파일은 ${worker.local_shim ? '서버와 일치합니다.' : '일치를 확인하지 못했습니다.'}</p>
        <p>${worker.name} · ${worker.cpus} vCPU · ${bytes(worker.memory)} 메모리 · ${bytes(worker.disk)} 디스크</p>
        <p>작업 공간에 총 ${u.max_cpus} vCPU와 ${int.format(u.max_memory_mib)} MiB를 배정합니다.
          VM 한 대의 기본값은 ${u.guest_cpus} vCPU와 ${int.format(u.guest_memory_mib)} MiB입니다.</p>
        <p>CPU와 메모리, 디스크는 Linux 워커에서 측정합니다. 메모리와 디스크는 전체 용량에서 사용 가능한 공간을 뺀 값입니다.
          VM 수는 측정 순간의 값입니다. 짧은 작업은 측정 사이에 끝날 수 있습니다.</p>
      </details>
    </div>
  `
}

export const measurementHint = {
  catalog: 'Lima 워커 목록을 읽지 못했습니다. Lima 상태를 확인하세요.',
  address: '등록된 포트에 해당하는 Lima 워커를 하나로 특정할 수 없습니다.',
  power: 'Lima 워커가 실행 중이 아닙니다.',
  login: 'SSH 사용자와 Lima 로그인 사용자가 다릅니다.',
  pin: '등록된 호스트 키 파일의 주소, 단일 Ed25519 키와 접근 권한을 확인하세요.',
  identity: 'Lima 로그인 키의 경로와 소유자, 접근 권한을 확인하세요.',
  timeout: '시간 안에 워커 응답을 받지 못했습니다. 상태 확인을 눌러 다시 측정하세요.',
  ssh: 'SSH 연결이나 측정기 실행에 실패했습니다. 호스트 키와 워커 서비스를 확인하세요.',
  sample: '워커의 설정 또는 측정값을 확인할 수 없습니다.',
  service: '작업 공간 서비스가 중지됐습니다. 실행 점검으로 서비스를 다시 시작할 수 있습니다.',
} satisfies Record<MeasurementFailure, string>

export function hostNotice(view: PoolView): string | null {
  if (view.selection === 'operator') return `직접 관리하는 기본 연결 ${view.endpoint}을 유지합니다. 이 화면에서 해당 연결을 덮어쓸 수 없습니다.`
  const w = view.worker
  if (!w) return view.operation?.phase === 'running' ? null : '이 Mac에서 준비 상태를 확인하고 있습니다.'
  switch (w.state) {
    case 'operator': return null
    case 'linux': return '이 서버는 Linux에서 실행 중입니다. Linux에서는 KVM을 사용해 Firecracker를 직접 구성하세요. 이 마법사는 Mac용 Lima 워커를 관리합니다.'
    case 'unsupported': return '이 서버에서는 중첩 가상화를 사용할 수 없습니다. 호환되는 Apple Silicon Mac에서 설정하세요.'
    case 'lima_missing': return 'Linux 워커를 실행할 Lima가 없습니다. 이 Mac에 Lima 2 이상을 설치하고 다시 확인하세요.'
    case 'lima_version': return 'Lima 2 이상이 필요합니다. 이 Mac의 Lima를 업데이트한 뒤 다시 확인하세요.'
    case 'missing': return '기존 연결에 맞는 워커 기록을 찾지 못했습니다. 다른 워커를 만들지 않고 파일과 배정을 보존했습니다.'
    case 'unavailable': return w.reason ? measurementHint[w.reason]
      : '워커를 확인하지 못했습니다. Mac의 Lima, 워커 연결과 서비스 상태를 확인한 뒤 다시 측정하세요.'
    case 'transition': return 'Linux 워커가 상태를 변경하고 있습니다. 잠시 뒤 다시 측정합니다.'
    case 'stopped': return 'Linux 워커가 꺼져 있습니다. 실행 점검을 하면 워커와 점검용 VM을 켭니다.'
    case 'empty':
    case 'incomplete':
      if (!w.local_shim) return '이 설치본에 맞는 ARM64 게스트 실행 파일이 필요합니다. MASC 설치를 완료한 후 다시 확인하세요.'
      return w.state === 'incomplete' ? '완료되지 않은 설치가 있습니다. 받은 파일을 검사하고 이어서 진행할 수 있습니다.'
        : '이 Mac에서 Firecracker 작업 공간을 준비할 수 있습니다.'
    case 'running': return null
  }
}

export function ResourceStamp({ view, paused }: { view: PoolView; paused: boolean }) {
  return html`<span className="fc-stamp">
    ${view.observed_at !== null && `측정 ${formatUnixTs(view.observed_at)}`}
    ${view.refreshing && !paused && ' 갱신 중…'}
    ${paused && ' · 자동 측정 멈춤'}
  </span>`
}
