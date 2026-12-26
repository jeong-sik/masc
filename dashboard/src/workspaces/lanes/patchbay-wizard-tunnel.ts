/** The public HTTPS tunnel, opened from the last step of the trigger wizard. */

import { CheckCircle2, Copy, Link2, RefreshCw } from 'lucide-react'
import { html } from '../../lib/html'
import { copyWithToast } from '../../shell/copy-with-toast'
import type { WebhookTunnelStatus } from '../runtime/addon-webhooks'
import { usesConfiguredAddress, type WebhookTunnel } from './patchbay-webhook-tunnel'
import { ToggleChip } from './patchbay-wizard-parts'

/** The command that opens a tunnel by hand to the server this page came from. */
function TunnelCommand(props: { readonly command: string }) {
  return html`
    <div className="pb-wiz-tunnel-row">
      <code className="mono">${props.command}</code>
      <button
        type="button"
        className="pb-btn pb-btn--sm pb-btn--quiet"
        onClick=${() => void copyWithToast('터널 명령', props.command)}
      ><${Copy} size=${12} aria-hidden="true" /> 복사</button>
    </div>
  `
}

function shellSingleQuote(value: string): string {
  return `'${value.replace(/[\x00-\x1f\x7f]/g, '').replace(/'/g, "'\\''")}'`
}

export function WizardTunnelPanel(props: {
  readonly tunnel: WebhookTunnel
  /** The endpoint on this server, before a tunnel is put in front of it. */
  readonly localEndpoint: string
  /** The address shown to the operator is one only this computer can reach. */
  readonly isLocal: boolean
}) {
  const { tunnel, isLocal } = props
  const { status } = tunnel
  const problem = tunnel.failure ?? tunnel.readError ?? status?.lastError ?? null
  const command = URL.canParse(props.localEndpoint)
    ? `cloudflared tunnel --url ${shellSingleQuote(new URL(props.localEndpoint).origin)}`
    : null
  if (tunnel.unsupported || status === null) {
    return html`
      ${isLocal && command !== null && html`
        <div className="pb-wiz-tunnel-note">
          <span>외부 서비스(GitHub·Stripe·Slack 등)는 로컬 주소에 직접 접속할 수 없습니다. 터널을 열어 공개 HTTPS 주소를 연결하세요:</span>
          <${TunnelCommand} command=${command} />
        </div>
      `}
      ${!tunnel.unsupported && problem !== null && html`
        <div className="ap-error" role="alert" data-testid="pb-wiz-tunnel-error">${problem}</div>
      `}
    `
  }
  const { state } = status
  const isOpen = state === 'running' || state === 'starting'
  if (!isLocal && !isOpen && status.effectiveSource !== 'configured') return null
  return html`
    <div className="pb-wiz-tunnel-panel" data-testid="pb-wiz-tunnel-panel" data-state=${state}>
      ${state === 'running' && status.publicOrigin !== null && html`
        <div className="pb-wiz-tunnel-head">
          <span className="pb-wiz-tunnel-state" data-tone="ok">
            <${CheckCircle2} size=${13} aria-hidden="true" />
            공개 HTTPS 터널 실행 중 (${status.provider === 'tailscale_funnel' ? 'Tailscale Funnel' : 'Cloudflare Quick Tunnel'})
          </span>
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--quiet"
            data-testid="pb-wiz-tunnel-stop"
            disabled=${tunnel.changing}
            onClick=${tunnel.stop}
          >${tunnel.changing ? '닫는 중...' : '터널 닫기'}</button>
        </div>
        <span className="pb-wiz-tunnel-scope">
          안전 범위: 서명된 Webhook 수신(<code className="mono">${status.scope}</code>)만 허용하며 대시보드·MCP·관리 API는 차단합니다.
        </span>
      `}
      ${usesConfiguredAddress(status) && html`
        <div className="pb-wiz-tunnel-head">
          <span className="pb-wiz-tunnel-state" data-tone="ok">
            <${CheckCircle2} size=${13} aria-hidden="true" />
            설정된 공개 HTTPS 주소(${status.effectivePublicOrigin})가 적용됐습니다.
          </span>
        </div>
      `}
      ${state !== 'running' && status.effectiveSource === 'none' && html`
        <${ClosedTunnel} tunnel=${tunnel} status=${status} command=${command} />
      `}
      ${problem !== null && html`
        <div className="ap-error" role="alert" data-testid="pb-wiz-tunnel-error">${problem}</div>
      `}
    </div>
  `
}

function ClosedTunnel(props: {
  readonly tunnel: WebhookTunnel
  readonly status: WebhookTunnelStatus
  readonly command: string | null
}) {
  const { tunnel, status, command } = props
  const { installed } = tunnel
  const starting = status.state === 'starting'
  const reread = (label: string, disabled: boolean) => html`
    <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" disabled=${disabled} onClick=${tunnel.reread}>
      <${RefreshCw} size=${12} aria-hidden="true" />
      ${label}
    </button>
  `
  return html`
    <div className="pb-wiz-tunnel-head">
      <span>외부 서비스(GitHub·Stripe·Slack·Linear)가 이 로컬 MASC로 이벤트를 보낼 수 있게 Webhook 전용 임시 HTTPS 주소를 1클릭으로 엽니다.</span>
      ${installed.length > 0 && html`
        <div className="pb-wiz-tunnel-actions">
          ${installed.length > 1 && html`
            <div className="pb-wiz-tunnel-providers" role="group" aria-label="터널 제공자 선택">
              ${installed.map((p) => html`
                <${ToggleChip}
                  key=${p.id}
                  className="pb-wiz-chip"
                  active=${tunnel.provider === p.id}
                  disabled=${tunnel.changing}
                  onPick=${() => tunnel.pickProvider(p.id)}
                >${p.label}<//>
              `)}
            </div>
          `}
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--primary"
            data-testid="pb-wiz-tunnel-start"
            disabled=${tunnel.changing || starting}
            onClick=${tunnel.start}
          >
            <${Link2} size=${13} aria-hidden="true" />
            ${tunnel.changing || starting ? 'HTTPS 터널 여는 중...' : '공개 HTTPS 터널 열기'}
          </button>
          ${starting && html`
            ${reread('다시 확인', tunnel.rereading || tunnel.changing)}
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--quiet"
              data-testid="pb-wiz-tunnel-stop"
              disabled=${tunnel.changing}
              onClick=${tunnel.stop}
            >중단</button>
          `}
        </div>
      `}
    </div>
    ${installed.length > 0
      ? html`
          <span className="pb-wiz-tunnel-scope">
            안전 범위: 서명된 Webhook 수신(<code className="mono">${status.scope}</code>)만 통과시키며 대시보드·MCP·관리 API는 차단합니다.
          </span>
        `
      : html`
          <div className="pb-wiz-tunnel-missing" data-testid="pb-wiz-tunnel-missing">
            <span>호스트 PATH에 터널 도구가 아직 없습니다. 설치 후 다시 확인하면 1클릭으로 열 수 있습니다:</span>
            <div className="pb-wiz-tunnel-row">
              ${status.availableProviders.map((p) => html`<code key=${p.id} className="mono">${p.installHint}</code>`)}
              ${reread(tunnel.rereading ? '확인 중...' : '다시 확인', tunnel.rereading)}
            </div>
            ${command !== null && html`<${TunnelCommand} command=${command} />`}
          </div>
        `}
  `
}
