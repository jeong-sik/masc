import { useEffect, useRef, useState } from 'react'
import { html } from '../../lib/html'
import { VM_INTERNET_SECTION } from '../../routes/paths'
import { formatBinaryBytes as bytes } from './host-storage-card'
import { formatUnixTs, type WorkspaceViewProps } from './types'
import { canMonitor, newWorkerMemory, pendingMemory, useWorkspacePool, type PoolAction, type PoolOperation, type PoolView } from './workspace-pool'
import { WorkspaceInventory, type Bindings } from './workspace-inventory-view'
import { hostNotice, ResourceStamp, WorkerResources } from './workspace-resources'
import './workspace-console.css'

const actions = {
  enable: '새 Keeper 기본으로 설정',
  disable: '기본 배정 끄기',
  verify: '실행 점검',
  update_shim: '게스트 실행 파일 업데이트',
  update_worker: '워커 서비스와 게스트 업데이트',
  internet_on: 'VM 인터넷 켜기',
  internet_off: 'VM 인터넷 끄기',
} satisfies Record<PoolAction, string>

const labels = {
  preflight: '설치 환경 확인', busy: '워커 사용 가능 여부 확인', assets: '설치 파일 확인', firecracker: 'Firecracker 다운로드',
  kernel: 'Linux 커널 다운로드', debian: 'Debian 이미지 다운로드', disk: '워커 디스크 준비',
  worker: 'Linux 워커 연결', image: '게스트 이미지 준비', identity: '워커 신원 및 서비스 확인',
  idle: '사용 중인 VM 확인', updating: '게스트 실행 파일 교체와 워커 서비스 재시작',
  guest: '점검용 VM 명령 실행', saving: '설정 저장', replaced: '대상 워커 변경 확인',
  restored: '이전 서비스 복구 확인',
} satisfies Record<PoolOperation['progress']['step'], string>

const upgrade = (action: PoolAction) => action === 'update_shim' || action === 'update_worker'
const turnsInternet = (action: PoolAction) => action === 'internet_on' || action === 'internet_off'

function retryHint({ action, progress: { step } }: PoolOperation): string {
  if (upgrade(action) && (step === 'updating' || step === 'guest')) {
    return '서비스 상태 확인이 필요합니다. 워커에서 작업이나 복구가 계속 진행 중일 수 있습니다. 워커를 강제로 끄지 마세요. 상태 확인을 눌러 빌드가 일치하면 실행 점검을 하세요.'
  }
  if (turnsInternet(action) && step === 'worker') {
    return '워커가 바뀐 설정을 확인해 주지 않았습니다. 연결을 끊으려면 ‘긴급 차단’을 다시 누르세요. ‘실행 점검’은 저장값이 허용이면 인터넷을 다시 엽니다. 인터넷 설정을 지원하지 않는 워커는 ‘워커 서비스와 게스트 업데이트’를 먼저 하세요.'
  }
  switch (step) {
    case 'preflight': return 'Mac의 지원 여부와 Lima, 설치된 게스트 실행 파일을 확인하세요.'
    case 'busy': return '다른 설치나 워커 시작이 진행 중입니다. 끝난 뒤 상태 확인을 누르세요.'
    case 'replaced': return '확인한 뒤 워커 등록 정보가 바뀌어 중단했습니다. 상태 확인을 누르고 대상 워커를 다시 선택하세요.'
    case 'restored': return '이전 서비스가 다시 시작됐고 교체 전 패키지와 게스트 설정을 확인했습니다. 상태 확인을 누른 뒤 실행 점검으로 게스트 응답을 확인하세요.'
    case 'assets':
    case 'firecracker':
    case 'kernel':
    case 'debian': return '네트워크와 디스크 공간을 확인하세요. 다시 설치하면 검증을 마친 파일은 재사용하고 중단된 다운로드를 이어받습니다.'
    case 'disk':
    case 'image': return 'Linux 워커의 디스크 여유 공간과 이미지 준비 상태를 확인하세요.'
    case 'worker':
    case 'updating':
    case 'identity': return 'Lima 워커의 기동 상태와 등록된 SSH 연결을 확인하세요. 기존 호스트 키는 자동 교체하지 않습니다.'
    case 'idle': return 'VM이 사용 중이거나 파일을 준비하지 못했습니다. VM이 모두 꺼진 뒤 상태를 다시 확인하세요.'
    case 'guest': return 'VM이 모두 사용 중이면 자리가 날 때 다시 점검하세요. 작업 공간의 배정은 바꾸지 않았습니다.'
    case 'saving': return '저장 중 다른 변경이 있었거나 디스크 기록을 확인하지 못했습니다. 현재 설정을 다시 확인하세요.'
  }
}

function Operation({ op }: { op: PoolOperation }) {
  const progress = op.progress
  const step = op.action === 'update_worker' && progress.step === 'updating'
    ? '워커 서비스와 게스트 실행 파일 교체 및 연결 확인' : labels[progress.step]
  if (op.phase === 'failed') return html`
    <div className="fc-note" data-tone="warn">
      <div role="alert">
        <strong>${actions[op.action]}${progress.step === 'restored' ? ` 실패 · ${step}` : ` · ${step} 실패`}</strong>
        <p>${retryHint(op)}</p>
      </div>
      ${upgrade(op.action) && html`
        <a href="https://github.com/jeong-sik/masc/blob/main/docs/guides/FIRECRACKER.md"
          target="_blank" rel="noopener noreferrer">워커 서비스 점검과 복구 안내 ↗</a>`}
    </div>`
  if (op.phase === 'succeeded') return html`
    <div className="fc-complete" role="status">
      <span className="sbx-pill" data-tone="ok">완료</span>
      ${actions[op.action]} · ${formatUnixTs(op.finished_at)}
    </div>`
  return html`
    <div className="fc-note" role="status">
      <strong>${actions[op.action]} · ${step}</strong>
      ${'received' in progress
        ? html`<progress aria-label=${labels[progress.step]} max=${progress.total} value=${progress.received} />
            <span>${bytes(progress.received)} / ${bytes(progress.total)} · ${Math.floor(100 * progress.received / progress.total)}%</span>`
        : html`<progress aria-label=${step} />`}
      <p>${formatUnixTs(op.started_at)} 시작 · 화면을 닫아도 서버에서 계속 진행합니다.</p>
    </div>`
}

function enabledActions(view: PoolView): PoolAction[] {
  const w = view.worker
  const underway = view.operation?.phase === 'running' && !turnsInternet(view.operation.action)
  if (view.selection === 'operator' || underway) return []
  const options: PoolAction[] = []
  const exists = view.selection === 'default' || view.selection === 'manual'
  const ready = w?.state === 'stopped' || w?.state === 'running'
  if (view.selection !== 'default' && (ready || ((w?.state === 'empty' || w?.state === 'incomplete') && w.local_shim))) {
    options.push('enable')
  }
  const serviceStopped = w?.state === 'unavailable' && w.reason === 'service'
  if (exists && (ready || serviceStopped)) options.push('verify')
  if (exists && w?.state === 'running' && w.local_shim && view.source && w.usage.guests?.length === 0) {
    if (w.usage.worker_current === false && w.usage.worker_hash) options.push('update_worker')
    else if (w.usage.shim_source !== view.source) options.push('update_shim')
  }
  if (view.selection === 'default') options.push('disable')
  return options
}

function Review({ action, view, onCancel, onConfirm }: {
  action: PoolAction; view: PoolView; onCancel: () => void; onConfirm: () => void
}) {
  const title = useRef<HTMLHeadingElement>(null)
  useEffect(() => { title.current?.focus() }, [])
  const first = view.worker?.state === 'empty' || view.worker?.state === 'incomplete'
  const memory = pendingMemory(view)
  const fresh = newWorkerMemory(view)
  return html`
    <div className="fc-note fc-review" role="group" aria-label="적용 내용 확인"
      onKeyDown=${(ev: KeyboardEvent) => { if (ev.key === 'Escape') onCancel() }}>
      <h4 ref=${title} tabIndex="-1">${actions[action]} · 적용 내용 확인</h4>
      ${view.worker && 'name' in view.worker && html`<p>대상 워커 <strong>${view.worker.name}</strong></p>`}
      ${upgrade(action) ? html`
        <ol>
          <li>사용 중인 VM이 있는지 다시 확인합니다. 남아 있으면 업데이트를 시작하지 않습니다.</li>
          <li>${action === 'update_worker'
            ? '서버에 포함된 작업 공간 서비스와 같은 빌드의 게스트 실행 파일을 함께 적용합니다.'
            : '서버와 같은 빌드의 게스트 실행 파일을 적용합니다.'}${' '}
            게스트 이미지를 만드는 파일이 바뀐 빌드면 이미지도 바꿉니다. Linux 워커의 작업 공간 서비스만 다시 시작합니다. 새 요청이 잠시 실패할 수 있습니다.</li>
          ${action === 'update_worker' && html`<li>새 서비스의 자원 보고와 게스트 연결을 확인합니다. 이 단계에서 실패하면 이전 파일 복구를 시도합니다.</li>`}
          <li>점검용 VM에서 명령을 실행합니다. 기존 Keeper의 배정과 작업 파일은 그대로 유지합니다.</li>
        </ol>
      ` : action === 'disable' ? html`
        <p>새 Keeper를 만들 때 이 풀을 자동 선택하지 않습니다. 워커의 전원 상태와 기존 Keeper의 연결, 파일은 그대로 유지합니다.</p>
      ` : html`
        <ol>
          <li>${first ? '필요한 파일을 내려받고 Linux 워커를 준비합니다. 처음에는 몇 분이 걸릴 수 있습니다.'
            : '기존 Linux 워커에 연결합니다. 꺼져 있으면 켭니다.'}</li>
          ${memory && html`<li>${memory.of === 'worker' ? '워커를 껐다 켜서 메모리를' : '작업 공간 서비스를 잠시 닫고 VM 한 대의 메모리를'}${' '}
            <strong>${bytes(memory.bytes)}</strong>로 바꿉니다. 켜진 VM이 있으면 시작하지 않습니다. 바꾸는 동안에는 새 요청이 실패할 수 있습니다.</li>`}
          <li>점검용 VM 한 대를 켜고 Git, ripgrep, Python 실행을 확인합니다. 점검이 끝나면 유휴 시간이 지난 뒤 꺼집니다.</li>
          <li>${action === 'enable' ? '점검을 통과한 뒤 새 Keeper의 기본값을 저장합니다. 기존 Keeper는 그대로입니다.'
            : '배정과 파일을 유지합니다. 실행 점검에서는 기존 게스트 실행 파일을 교체하지 않습니다.'}</li>
        </ol>
        ${first && html`<p><strong>2 vCPU${fresh !== null && ` · 메모리 ${bytes(fresh)}`} · 디스크 최대 16 GiB</strong> · Linux 워커는 계속 켜져 있습니다.</p>`}
        <p>${first && '인터넷은 막힌 채로 시작합니다. 설치한 뒤 ‘VM 인터넷’ 스위치로 켤 수 있습니다. '}작업 파일은 Keeper별로 따로 보관합니다.</p>
      `}
      <div className="fc-actions">
        <button type="button" className="btn-ghost" onClick=${onCancel}>취소</button>
        <button type="button" className="btn-primary" onClick=${onConfirm}>
          ${action === 'update_worker' ? '워커와 게스트 업데이트 후 점검'
            : action === 'update_shim' ? '업데이트 후 점검' : action === 'disable' ? '자동 배정만 끄기'
            : action === 'verify' ? '점검 시작' : first ? '설치하고 기본값 저장' : '점검 후 기본값 저장'}
        </button>
      </div>
    </div>
  `
}

/** The switch reports the saved setting. The separate emergency action can only cut access,
 *  even if a second press arrives after the worker has already confirmed the first one. */
function InternetRow({ view, saving, applying, failedRead, uncertain, paused, onPress }: {
  view: PoolView; saving: PoolAction | null; applying: boolean; failedRead: boolean
  uncertain: boolean; paused: boolean; onPress: (action: 'internet_off' | 'internet_on') => void
}) {
  const on = view.internet
  const blocked = applying || failedRead || saving !== null
  const failed = view.operation?.phase === 'failed' && turnsInternet(view.operation.action)
  // A worker can apply "on" before both its reply and the attempt to restore "off" fail.
  // Explicitly re-asserting "off" is safe even when the file already says "off".
  const canCut = on || failed || uncertain
  const label = on ? '허용' : '차단'
  const applied = view.operation?.phase === 'succeeded' && view.operation.action === (on ? 'internet_on' : 'internet_off')
    ? view.operation : null
  const status = failedRead ? '상태 확인 필요'
    : saving === 'internet_off' ? '차단 중…'
    : saving === 'internet_on' ? '여는 중…'
    : uncertain || failed ? '적용 확인 필요'
    : applying ? '워커 작업 중'
    : paused && !applied ? '자동 측정 일시정지' : null
  return html`
    <div className="fc-internet" data-tone=${canCut ? 'warn' : 'idle'}>
      <div className="fc-actions">
        <strong id="fc-internet">VM 인터넷</strong>
        <button type="button" role="switch" className="ap-switch" aria-labelledby="fc-internet"
          aria-describedby="fc-internet-state fc-internet-scope"
          aria-checked=${on} aria-disabled=${blocked} aria-busy=${saving !== null}
          onClick=${() => { if (!blocked) onPress(on ? 'internet_off' : 'internet_on') }}>
          <span className="ap-switch-word">${status ? '저장값 · ' : ''}${label}</span>
        </button>
        <span id="fc-internet-state" role="status">
          ${status ? html`<span className="sbx-pill" data-tone="warn">${status}</span>`
            : applied && html`<span className="sbx-pill" data-tone="ok">${label} 적용 · ${formatUnixTs(applied.finished_at)}</span>`}
        </span>
      </div>
      <div className="fc-internet-scope" id="fc-internet-scope">
        ${view.endpoint ? html`<b>${view.endpoint}</b>` : '관리 풀'}의 모든 VM에 적용합니다.${' '}
        ${canCut ? '차단하면 열려 있는 외부 연결도 즉시 끊깁니다.' : '허용해도 공개 HTTPS만 열리고 Mac과 내부망은 계속 차단됩니다.'}
      </div>
      <button type="button" className=${canCut ? 'btn-danger' : 'btn-ghost'}
        aria-label="VM 인터넷 긴급 차단" aria-describedby="fc-internet-state fc-internet-scope"
        disabled=${!canCut || blocked} onClick=${() => { if (canCut && !blocked) onPress('internet_off') }}>
        긴급 차단
      </button>
    </div>
  `
}

interface Props extends Bindings {
  route?: WorkspaceViewProps['route']
  refreshKey: number
  onSettled: () => void
}
type Plan = {
  revision: string; action: PoolAction
  state: NonNullable<PoolView['worker']>['state'] | undefined
  workerName: string | null
  previous: string | null
  packageHash: string | undefined
  server: string | null
  pid: number | undefined
}

export function WorkspaceConsole({ route, refreshKey, onSettled, pools, complete, onOpen }: Props) {
  const control = useWorkspacePool(refreshKey, onSettled)
  const { view, writing, failure, uncertain, refresh, paused, setPaused } = control
  const internet = useRef<HTMLDivElement>(null)
  const requested = route?.query.section === VM_INTERNET_SECTION
  const ready = view !== null
  // Reopening the same destination should bring it back even halfway down the VM list.
  // Focus the group, never a control that another Enter could activate.
  useEffect(() => {
    if (!requested || !ready) return
    internet.current?.focus({ preventScroll: true })
    internet.current?.scrollIntoView?.({ block: 'nearest' })
  }, [requested, route, ready])
  const [plan, setPlan] = useState<Plan | null>(null)
  const [changed, setChanged] = useState(false)
  const origin = useRef<HTMLButtonElement | null>(null)
  const managed = view && (view.selection === 'default' || view.selection === 'manual')
  const worker = view?.worker
  const available = view && !failure ? enabledActions(view) : []
  const underway = writing ?? (view?.operation?.phase === 'running' ? view.operation.action
    : uncertain?.phase === 'checking' ? uncertain.action : null)
  const turning = underway !== null && turnsInternet(underway) ? underway : null
  // The switch shows its own progress. Every other operation takes the panel over.
  const applying = underway !== null && turning === null
  const notice = view && !applying ? hostNotice(view) : null
  const previous = worker?.state === 'running' ? worker.usage.shim_source : null
  const packageHash = worker?.state === 'running' ? worker.usage.worker_hash : undefined
  const memory = view && !failure && !applying ? pendingMemory(view) : null
  const refusedMemory = view && 'error' in view.worker_memory ? view.worker_memory.error : null
  const workerName = worker && 'name' in worker ? worker.name : null
  const canConfirm = plan !== null && view?.revision === plan.revision
    && plan.state === worker?.state && plan.workerName === workerName && available.includes(plan.action)
    && plan.server === view.source && plan.pid === view.server_pid
    && (!upgrade(plan.action) || (plan.previous === previous && plan.packageHash === packageHash))
  useEffect(() => {
    if (plan && !canConfirm) {
      setPlan(null)
      setChanged(true)
    }
  }, [plan, canConfirm])
  const start = (action: PoolAction) => {
    if (!view || !canConfirm) return
    setPlan(null)
    void control.start(action, view.revision)
  }
  const offer = (action: PoolAction, primary: boolean) => html`
    <button key=${action} type="button" className=${primary ? 'btn-primary' : 'btn-ghost'}
      aria-expanded=${canConfirm && plan?.action === action} disabled=${turning !== null}
      onClick=${(ev: { currentTarget: HTMLButtonElement }) => {
        if (!view) return
        origin.current = ev.currentTarget
        setChanged(false)
        setPlan({ revision: view.revision, state: worker?.state, action, previous, workerName,
          packageHash, server: view.source, pid: view.server_pid })
      }}>${action === 'enable' && worker?.state === 'incomplete' ? '이어서 설정' : actions[action]}</button>
  `
  return html`
    <section className="fc-console" aria-label="Firecracker 워커">
      ${view && (requested || managed) && html`
        <div ref=${internet} tabIndex=${-1} role="group" aria-label="Firecracker VM 인터넷" className="fc-internet-anchor">
          ${managed
            ? html`<${InternetRow} view=${view} saving=${turning} applying=${applying} failedRead=${failure !== null}
                uncertain=${uncertain !== null && turnsInternet(uncertain.action)} paused=${paused}
                onPress=${(action: PoolAction) => { void control.start(action, view.revision) }} />`
            : html`<p role="status">${view.selection === 'operator'
              ? '별도 관리하는 풀입니다. VM 인터넷은 해당 워커에서 관리합니다.'
              : 'VM 인터넷을 제어할 Firecracker 관리 풀이 없습니다.'}</p>`}
        </div>`}
      <div className="fc-line">
        <div className="sbx-inline">
          <strong>${canMonitor(worker ?? null) ? '워커와 VM' : 'Linux 워커 준비'}</strong>
          ${worker && 'name' in worker && worker.state !== 'running' && html`<span>${worker.name}</span>`}
          ${worker?.state === 'stopped' && html`<span className="sbx-pill" data-tone="idle">꺼짐</span>`}
          ${view && html`<${ResourceStamp} view=${view} paused=${paused} />`}
        </div>
        <div className="fc-actions">
          ${!applying && canMonitor(worker ?? null) && html`
            <button type="button" className="btn-ghost" aria-pressed=${!paused}
              onClick=${() => setPaused(!paused)}>${paused ? '자동 측정 재개' : '자동 측정 일시정지'}</button>`}
          ${!applying && html`<button type="button" className="btn-ghost" disabled=${view?.refreshing && !paused && !failure} onClick=${refresh}>상태 확인</button>`}
        </div>
      </div>
      ${failure && html`<p className="fc-problem" role="alert">${failure}${worker ? ' 아래 수치는 마지막으로 읽은 값입니다.' : ''}</p>`}
      ${control.rejected && html`<p className="fc-problem" role="alert">${control.rejected}</p>`}
      ${uncertain && html`<p className="fc-problem" role="status">${uncertain.phase === 'checking'
        ? '요청 결과를 확인 중입니다. 같은 요청을 다시 보내지 않습니다.'
        : '요청 결과를 확인하지 못했습니다. 현재 설정과 워커를 확인하세요.'}</p>`}
      ${turning ? null : writing ? html`<p role="status">설정 요청을 보내는 중…</p>`
        : view?.operation && !(turnsInternet(view.operation.action) && view.operation.phase === 'succeeded')
          ? html`<${Operation} op=${view.operation} />` : null}
      ${!view && !failure && html`<p role="status">워커 확인 중…</p>`}
      ${notice && html`<p className="fc-notice">${notice}</p>`}
      ${view && html`<${WorkspaceInventory} key=${view.terminal_revision ?? view.revision} view=${view}
        fresh=${!failure && !applying && !paused} refresh=${refresh}
        pools=${pools} complete=${complete} onOpen=${onOpen} />`}
      ${!applying && !failure && view?.selection !== 'operator'
        && (worker?.state === 'empty' || worker?.state === 'incomplete') && html`
        <div className="sbx-inline" role="group" aria-label="설치 전 확인">
          <span className="sbx-pill" data-tone="ok">가상화 지원</span>
          <span className="sbx-pill" data-tone="ok">Lima 설치됨</span>
          <span className="sbx-pill" data-tone=${worker.local_shim ? 'ok' : 'warn'}>
            ${worker.local_shim ? '게스트 실행 파일 확인됨' : '게스트 실행 파일 필요'}
          </span>
        </div>`}
      ${(worker?.state === 'lima_missing' || worker?.state === 'lima_version') && html`
        <a href="https://lima-vm.io/docs/installation/" target="_blank" rel="noopener noreferrer">Lima 설치 안내 ↗</a>`}
      ${worker?.state === 'running' && view && html`
        <${WorkerResources} worker=${worker} view=${view}
          canManage=${!failure && !applying && (view.selection === 'default' || view.selection === 'manual')}
          upgrade=${available.filter(upgrade).map(action => offer(action, false))} />`}
      ${memory && available.includes('verify') && html`
        <p className="fc-notice" role="status">설정대로면 ${memory.of === 'worker' ? '워커' : 'VM 한 대의'} 메모리가 ${bytes(memory.bytes)}입니다.${' '}
          ‘${actions.verify}’을 누르면 ${memory.of === 'worker' ? '워커를 껐다 켜서' : '작업 공간 서비스를 다시 시작해'} 맞춥니다.</p>`}
      ${refusedMemory && html`
        <p className="fc-notice" role="alert">워커 메모리 설정을 읽을 수 없습니다. 값을 고친 뒤 다시 확인하세요. <code>${refusedMemory}</code></p>`}
      ${view && !applying && html`
        <div className="fc-line fc-choice">
          <div>
            <strong>새 Keeper 기본 배정</strong>
            <span>${view.selection === 'default' ? '켜짐' : view.selection === 'operator' ? '별도 관리' : '꺼짐'}</span>
            ${view.endpoint && html`<span>${view.endpoint}</span>`}
          </div>
          <div className="fc-actions">
            ${available.filter(action => !upgrade(action))
              .map((action, index) => offer(action, index === 0 && action !== 'disable'))}
          </div>
        </div>
      `}
      ${plan && view && canConfirm && html`
        <${Review} action=${plan.action} view=${view} onCancel=${() => { setPlan(null); origin.current?.focus() }}
          onConfirm=${() => start(plan.action)} />`}
      ${changed && !applying && html`<p role="status">상태가 바뀌었습니다. 적용 내용을 다시 확인하세요.</p>`}
    </section>
  `
}
