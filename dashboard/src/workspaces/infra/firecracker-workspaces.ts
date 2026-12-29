import { html } from '../../lib/html'
import type { SshPool } from './sandboxes-model'
import { MEASURE_AGAIN } from './sandbox-fleet-read'
import { poolShimWord, reachabilityWord } from './sandboxes-words'

export function poolChannelLabel(pool: SshPool): string | null {
  switch (pool.channel) {
    case 'FIRECRACKER_DEFAULT': return 'Firecracker · 새 Keeper 기본'
    case 'FIRECRACKER_POOL': return 'Firecracker · 직접 선택'
    default: return null
  }
}

function WorkspaceGuide() {
  return html`
    <details className="sbx-fc-guide">
      <summary>Mac에서 Firecracker 설정하기</summary>
      <p>중첩 가상화를 지원하는 Apple Silicon Mac에 Lima 2 이상과 설치본에 맞는 ARM64 게스트 실행 파일이 필요합니다. MASC 작업 공간 폴더에서 현재 설정부터 확인하세요.</p>
      <code>masc setup --base-path . --workspace-pool status</code>
      <p>새 Keeper의 기본 환경으로 쓰려면 다음 명령으로 게스트 실행까지 검증하세요. 처음에는 Linux 워커를 만듭니다. 워커는 2 CPU, 메모리 3 GiB, 디스크 16 GiB로 설정되고 게스트가 없어도 켜져 있습니다.</p>
      <code>masc setup --base-path . --workspace-pool firecracker</code>
      <p>설정 후 ‘${MEASURE_AGAIN}’를 누르고 새 Keeper 기본 표시를 확인하세요. 기존 Keeper는 그대로 유지됩니다. 직접 등록한 풀은 운영자가 관리합니다.</p>
      <p>관리 워커의 자동 배정만 끄려면 아래 명령을 실행하세요. 워커와 저장된 파일은 유지됩니다.</p>
      <code>masc setup --base-path . --workspace-pool off</code>
    </details>
  `
}

export function FirecrackerWorkspaces({ pools, filtering, complete }: {
  readonly pools: readonly SshPool[]
  readonly filtering: boolean
  readonly complete: boolean
}) {
  const workspaces = pools.filter((pool) => poolChannelLabel(pool) !== null)
  if (workspaces.length === 0) {
    if (filtering || !complete || pools.some((pool) => pool.channel !== 'SHELL')) return null
    return html`<div className="sbx-fc-help"><${WorkspaceGuide} /></div>`
  }
  return html`
    <section className="sbx-fc wka-card" aria-label="Firecracker 작업 공간">
      <strong>Firecracker 작업 공간</strong>
      <p>Keeper마다 파일을 따로 보관합니다. 게스트는 필요할 때 켜지고 유휴 상태가 되면 꺼집니다. 인터넷을 사용할 수 없습니다.</p>
      ${workspaces.map((pool) => {
        const reach = reachabilityWord(pool)
        const shim = poolShimWord(pool)
        return html`
          <div className="sbx-fc-row" key=${pool.name}>
            <div className="sbx-inline">
              <strong>${pool.name}</strong>
              ${pool.channel === 'FIRECRACKER_DEFAULT'
                ? html`<span className="sbx-pill" data-tone="info">새 Keeper 기본</span>`
                : html`<span className="sbx-pill" data-tone="muted">직접 선택</span>`}
            </div>
            <div>배정 Keeper <b>${pool.keepers === null || !complete ? '확인 필요' : pool.keepers.length}</b></div>
            <div>동시 요청 한도 <b>${pool.maxSessions ?? '미보고'}</b></div>
            <div>워커 SSH <b className="sbx-word" data-tone=${reach.tone} title=${reach.raw ?? undefined}>${reach.text}</b></div>
            <div>최근 게스트 응답 <b className="sbx-word" data-tone=${shim.tone} title=${shim.raw ?? undefined}>${shim.text}</b></div>
          </div>
        `
      })}
      <p>현재 실행 중인 게스트 수는 수집하지 않습니다. 아래 SSH 서버 표에서 배정된 Keeper를 확인하세요.</p>
      <${WorkspaceGuide} />
    </section>
  `
}
