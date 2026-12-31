/**
 * How the shell shows the server's start: a pill in the top bar while the
 * server is not plainly serving, and a card in the gate while the session
 * cannot be read because the server is still starting.
 *
 * The glyphs are the ones the TUI uses for the same states: ◐ working,
 * ● done, ○ not yet, △ attention, ◌ no answer.
 */

import { html } from '../lib/html'
import type { ReactElement } from 'react'
import {
  SERVER_BOOT_STEPS,
  serverBoot,
  type ServerBoot,
  type ServerBootStep,
} from '../core/server-boot'
import { browserOnline } from '../core/server-boot-watch'

/** What the server is doing in each boot step, in the words a person would use. */
const STEP_COPY: Record<ServerBootStep, string> = {
  initializing: '시동을 거는 중입니다',
  restoring_records: 'Keeper 설정 기록과 실행 기록을 읽는 중입니다',
  creating_server_state: '서버 설정, Board, 자격 증명을 준비하는 중입니다',
  installing_keeper_owners: 'Keeper 담당을 준비하고 있습니다',
  restoring_shutdown_fences: '지난번 종료 때 남긴 표시를 확인하는 중입니다',
  reconciling_keeper_stores: '이 빌드가 읽지 못하는 Keeper 저장소를 가려내는 중입니다',
  recovering_transcript_tails: '지난번에 열어 둔 도구 호출을 정리하는 중입니다',
  closing_open_turns: '끝내지 못한 턴을 닫는 중입니다',
  removing_unnamed_evidence: '더 쓰지 않는 Add-on 파일을 지우는 중입니다',
  starting_executors: '실행기(executor)를 시작하고 있습니다',
  settling_restarts: '지난번에 끝내지 못한 작업을 마무리하는 중입니다',
  activating_owner_state: '프롬프트, 도구, MCP 자산을 올리는 중입니다',
  starting_keeper_loops: 'Keeper 루프를 돌리기 시작하는 중입니다',
}

const UNNAMED_STEP_COPY = '서버가 시작하는 중입니다'

type Booting = Extract<ServerBoot, { readonly kind: 'booting' }>

function stepCopy(boot: Booting): string {
  return boot.step === null ? UNNAMED_STEP_COPY : STEP_COPY[boot.step]
}

function stepPosition(boot: Booting): number | null {
  if (boot.step === null) return null
  return SERVER_BOOT_STEPS.indexOf(boot.step) + 1
}

/** One glyph per boot step. A step this bundle cannot place draws nothing: it would claim a position it does not know. */
function BootTrack({ boot }: { readonly boot: Booting }): ReactElement | null {
  const position = stepPosition(boot)
  if (position === null) return null
  const done = position - 1
  const label = `서버 시작 ${SERVER_BOOT_STEPS.length}단계 중 ${position}단계`
  return html`
    <span className="ap-boot-track" role="img" aria-label=${label}>
      ${SERVER_BOOT_STEPS.map((step, index) => {
        if (index < done) return html`<span key=${step} className="ap-boot-dot is-done" aria-hidden="true">●</span>`
        if (index === done) return html`<span key=${step} className="ap-boot-dot is-working" aria-hidden="true">◐</span>`
        return html`<span key=${step} className="ap-boot-dot" aria-hidden="true">○</span>`
      })}
    </span>
  `
}

interface PillMeta {
  readonly glyph: string
  readonly working: boolean
  readonly tone: 'synced' | 'warn' | 'err'
  readonly label: string
  readonly title: string
}

function pillMeta(boot: Exclude<ServerBoot, { readonly kind: 'serving' }>, online: boolean): PillMeta {
  switch (boot.kind) {
    case 'booting': {
      const position = stepPosition(boot)
      return {
        glyph: '◐',
        working: true,
        tone: 'synced',
        label: position === null ? '서버 시작 중' : `서버 시작 중 ${position}/${SERVER_BOOT_STEPS.length}`,
        title: stepCopy(boot),
      }
    }
    case 'not_ready':
      return {
        glyph: '△',
        working: false,
        tone: 'warn',
        label: '서버 준비 안 됨',
        title: '서버가 요청을 받을 준비가 되면 상태가 갱신됩니다',
      }
    case 'degraded':
      return {
        glyph: '△',
        working: false,
        tone: 'warn',
        label: '일부 시작 작업 실패',
        title: '서버는 일하고 있지만 시작할 때 돌린 작업 하나가 실패했습니다. 서버 로그를 확인하세요',
      }
    case 'unreachable':
      if (!online) {
        return {
          glyph: '◌',
          working: false,
          tone: 'err',
          label: '오프라인 · 서버 응답 없음',
          title: `네트워크가 오프라인 상태로 보고되며 서버가 응답하지 않습니다 (${boot.reason}). 1초마다 다시 확인합니다`,
        }
      }
      return {
        glyph: '◌',
        working: false,
        tone: 'err',
        label: '서버 응답 없음',
        title: `서버가 대답하지 않습니다 (${boot.reason}). 1초마다 다시 확인합니다`,
      }
  }
}

/** Show a boot status the active workspace reported (enriched with offline copy only when unreachable). */
export function ServerBootPill(): ReactElement | null {
  const boot = serverBoot.value
  if (boot === null || boot.kind === 'serving') return null
  const online = browserOnline.value
  const meta = pillMeta(boot, online)
  return html`
    <span
      className=${`ap-pill ap-pill--${meta.tone}`}
      role="status"
      title=${meta.title}
      data-testid="server-boot-pill"
      data-boot=${boot.kind}
      data-offline=${boot.kind === 'unreachable' && !online ? 'true' : undefined}
    >
      <span className=${`ap-boot-glyph${meta.working ? ' is-working' : ''}`} aria-hidden="true">${meta.glyph}</span>
      <span>${meta.label}</span>
    </span>
  `
}

/** The gate card for a server that is starting. */
export function ServerBootCard({ boot }: { readonly boot: Booting }): ReactElement {
  return html`
    <section className="ap-gate" role="status" data-testid="route-gate-booting" data-boot=${boot.kind}>
      <div className="ap-card">
        <span className="ap-eyebrow">SERVER STARTING</span>
        <h1 className="ap-card-title">서버가 열심히 켜지는 중입니다</h1>
        <p className="ap-muted">${stepCopy(boot)}</p>
        <${BootTrack} boot=${boot} />
        <p className="ap-muted">준비되면 바로 들어갑니다.</p>
      </div>
    </section>
  `
}
