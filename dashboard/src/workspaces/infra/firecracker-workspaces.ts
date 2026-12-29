import { html } from '../../lib/html'
import { sessionEpoch } from '../../core'
import { WorkspaceConsole } from './workspace-console'
import type { SshPool } from './sandboxes-model'
import { MEASURE_AGAIN } from './sandbox-fleet-read'
import { poolShimWord, reachabilityWord, type Word } from './sandboxes-words'
import { formatUnixTs } from './types'

export function poolChannelLabel(pool: SshPool): string | null {
  switch (pool.channel) {
    case 'FIRECRACKER_DEFAULT': return 'Firecracker · 새 Keeper 기본'
    case 'FIRECRACKER_POOL': return 'Firecracker · 직접 선택'
    default: return null
  }
}

type DispatchEvent = SshPool['keeperDispatches'][number]['event']

function failureLabel(event: Extract<DispatchEvent, { __typename: 'SandboxDispatchFailed' }>): string {
  switch (event.failure) {
    case 'LOCAL_TIMEOUT': return '로컬 대기 시간 초과'
    case 'REMOTE_TIMEOUT': return '원격 대기 시간 초과'
    case 'TRANSPORT_FAILED': return '연결 오류'
    case 'SHIM_REFUSED': return '게스트 실행 파일이 요청을 거절함'
    case 'TRAILER_DISAGREEMENT': return '종료 결과 불일치'
    default: return '원인 확인 필요'
  }
}

function dispatchOutcome(event: DispatchEvent): Word {
  if (event.__typename === 'SandboxDispatchFailed') {
    return { text: `명령 전달 오류 · ${failureLabel(event)}`, tone: 'warn', raw: event.failure }
  }
  const code = event.code ?? '미보고'
  switch (event.processStatus) {
    case 'EXITED':
      return event.code === 0
        ? { text: '명령 정상 종료', tone: 'ok', raw: null }
        : { text: `명령 종료 코드 ${code}`, tone: 'warn', raw: null }
    case 'SIGNALED': return { text: `신호 ${code}로 종료`, tone: 'warn', raw: null }
    case 'STOPPED': return { text: `신호 ${code}로 중지`, tone: 'warn', raw: null }
    default: return { text: '결과 확인 필요', tone: 'warn', raw: event.processStatus }
  }
}

function LastCommand({ pool, complete }: { readonly pool: SshPool; readonly complete: boolean }) {
  const latest = pool.lastDispatch
  if (!complete || pool.keepers === null) return html`<span>최근 실행 확인 필요 · 배정 목록 미확인</span>`
  if (pool.keepers.length === 0) return html`<span>이 풀에 배정된 Keeper가 없습니다.</span>`
  switch (latest.kind) {
    case 'unseen': return html`<span>이 서버에서 확인된 명령 기록이 없습니다.</span>`
    case 'unknown': return html`<span title=${latest.raw}>최근 실행 확인 필요 · 기록을 해석할 수 없음</span>`
    case 'observed': {
      const outcome = dispatchOutcome(latest.event)
      return html`
        <span>최근 실행</span>${' '}
        <strong>${latest.keeper}</strong>${' '}
        <span className="sbx-word" data-tone=${outcome.tone} title=${outcome.raw ?? undefined}>${outcome.text}</span>${' '}
        <time>${formatUnixTs(latest.event.atUnix)}</time>
      `
    }
  }
}

function KeeperDispatchWarnings({ pool }: { readonly pool: SshPool }) {
  const warnings = pool.keeperDispatches
    .map(dispatch => ({ ...dispatch, outcome: dispatchOutcome(dispatch.event) }))
    .filter(({ outcome }) => outcome.tone === 'warn')
  if (warnings.length === 0) return null
  return html`
    <details className="sbx-fc-warnings">
      <summary>Keeper별 마지막 실패 및 확인 필요 (확인한 기록 중 ${warnings.length}건)</summary>
      <p>개별 명령의 기록입니다. 도구의 최종 결과는 해당 Keeper의 대화에서 확인하세요.</p>
      <ul role="list">
        ${warnings.map(({ keeper, kind, event, outcome }) => html`
          <li key=${kind + ':' + keeper}>
            <strong>${keeper}</strong>${' '}
            <span className="sbx-word" data-tone=${outcome.tone} title=${outcome.raw ?? undefined}>${outcome.text}</span>${' '}
            ${kind === 'observed' ? html`<time>${formatUnixTs(event.atUnix)}</time>` : html`<span>시각 미확인</span>`}
          </li>
        `)}
      </ul>
    </details>
  `
}

function WorkspaceGuide() {
  return html`
    <details className="sbx-fc-guide">
      <summary>고급 설정 · 터미널에서 직접 실행하기</summary>
      <p>중첩 가상화를 지원하는 Apple Silicon Mac에 Lima 2 이상과 설치본에 맞는 ARM64 게스트 실행 파일이 필요합니다. MASC 작업 공간 폴더에서 현재 설정부터 확인하세요.</p>
      <code>masc setup --base-path . --workspace-pool status</code>
      <p>새 Keeper의 기본 환경으로 쓰려면 다음 명령으로 게스트 실행까지 검증하세요. 처음에는 Linux 워커를 만듭니다. 워커는 2 CPU, 메모리 3 GiB, 디스크 16 GiB로 설정되고 게스트가 없어도 켜져 있습니다.</p>
      <code>masc setup --base-path . --workspace-pool firecracker</code>
      <p>설정 후 ‘${MEASURE_AGAIN}’를 누르고 새 Keeper 기본 표시를 확인하세요. 기존 Keeper는 그대로 유지됩니다. 직접 등록한 풀은 운영자가 관리합니다.</p>
      <p>Keepers에서 새 Keeper를 만들 때 ‘원격 SSH’와 오프라인 연결을 확인하세요. ‘직접 켤 때만’을 골랐다면 생성 후 ‘켜기’를 누르고 대화에서 파일 읽기를 요청하세요.</p>
      <p>관리 워커의 자동 배정만 끄려면 아래 명령을 실행하세요. 워커와 저장된 파일은 유지됩니다.</p>
      <code>masc setup --base-path . --workspace-pool off</code>
    </details>
  `
}

export function FirecrackerWorkspaces({ pools, filtering, complete, refreshKey, onSettled }: {
  readonly pools: readonly SshPool[]
  readonly filtering: boolean
  readonly complete: boolean
  readonly refreshKey: number
  readonly onSettled: () => void
}) {
  const workspaces = pools.filter((pool) => poolChannelLabel(pool) !== null)
  const empty = workspaces.length === 0
  if (empty && filtering) return null
  // The admin API can read the managed worker while the independent fleet
  // inventory is pending. Never offer the empty-fleet guide on a partial read.
  const shellOnly = empty && complete && pools.every(pool => pool.channel === 'SHELL')
  return html`
    <section className=${shellOnly ? 'sbx-fc wka-card sbx-fc-help' : 'sbx-fc wka-card'} aria-label="Firecracker 작업 공간">
      <strong>Firecracker 작업 공간</strong>
      <p>필요할 때만 VM을 켭니다. 인터넷은 차단하고, VM이 꺼져도 파일은 Keeper별로 보관합니다.</p>
      ${!filtering && html`<${WorkspaceConsole} key=${sessionEpoch.value}
        refreshKey=${refreshKey} onSettled=${onSettled} />`}
      ${workspaces.map((pool, index) => {
        const reach = reachabilityWord(pool)
        const shim = poolShimWord(pool)
        return html`
          <div className="sbx-fc-row" key=${pool.name ?? index}>
            <div className="sbx-inline">
              <strong>${pool.name ?? pool.host ?? '이름 미보고'}</strong>
              ${pool.channel === 'FIRECRACKER_DEFAULT'
                ? html`<span className="sbx-pill" data-tone="info">새 Keeper 기본</span>`
                : html`<span className="sbx-pill" data-tone="muted">직접 선택</span>`}
            </div>
            <div>배정 Keeper <b>${pool.keepers === null || !complete ? '확인 필요' : pool.keepers.length}</b></div>
            <div>SSH 동시 요청 한도 <b>${pool.maxSessions ?? '미보고'}</b></div>
            <div>워커 SSH <b className="sbx-word" data-tone=${reach.tone} title=${reach.raw ?? undefined}>${reach.text}</b></div>
            <div className="sbx-fc-evidence">
              <span className="sbx-inline"><${LastCommand} pool=${pool} complete=${complete} /></span>
              ${pool.shim.kind === 'answered'
                ? html`
                    <span>마지막 게스트 점검 응답 ${pool.shim.observedAt ? html`<time>${formatUnixTs(pool.shim.observedAt)}</time>` : '시각 미보고'}</span>
                    <span>마지막 점검에서 본 빌드 <b className="sbx-word" data-tone=${shim.tone} title=${shim.raw ?? undefined}>${shim.text}</b></span>
                  `
                : html`<span>게스트 응답 <b className="sbx-word" data-tone=${shim.tone} title=${shim.raw ?? undefined}>${shim.text}</b></span>`}
            </div>
            <${KeeperDispatchWarnings} pool=${pool} />
            ${pool.shim.kind === 'answered' && pool.shim.parity.status.kind === 'known' && pool.shim.parity.status.code === 'mismatch' &&
              html`<p>마지막 게스트 응답의 빌드가 서버와 다릅니다. 이 표시는 점검 당시의 기록입니다. 명령의 성공 여부는 최근 실행에서 확인하세요.</p>`}
          </div>
        `
      })}
      ${!empty && html`<p>SSH 한도는 동시에 보낼 수 있는 요청 수입니다. 최근 명령과 점검은 서로 다른 게스트의 기록일 수 있습니다.</p>`}
      ${(!empty || shellOnly) && html`<${WorkspaceGuide} />`}
    </section>
  `
}
