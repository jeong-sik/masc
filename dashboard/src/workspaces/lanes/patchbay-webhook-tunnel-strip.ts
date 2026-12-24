// The public HTTPS tunnel of the webhook receiver, shown in the trigger drawer
// outside the wizard. The tunnel lives in server memory and stops with the
// server, so the place to see it, stop it and start it again has to stay
// reachable after the wizard that first opened it is gone.

import { CheckCircle2, Link2, RefreshCw } from 'lucide-react'
import { html } from '../../lib/html'
import type { WebhookTunnelProviderId, WebhookTunnelState } from '../runtime/addon-webhooks'
import { usesConfiguredAddress, useWebhookTunnel } from './patchbay-webhook-tunnel'

/** What a restart of the server does to the address, per tunnel tool. */
function restartNote(provider: WebhookTunnelProviderId, state: WebhookTunnelState): string {
  switch (provider) {
    case 'tailscale_funnel':
      return '서버를 다시 켜면 터널이 꺼집니다. 주소는 이 기기의 Tailscale 이름이라, 여기서 다시 켜면 같은 주소를 씁니다.'
    case 'cloudflared': {
      const lead = state === 'running' ? '이 주소는 임시입니다.' : 'Cloudflare Quick Tunnel 주소는 임시입니다.'
      return `${lead} 서버를 다시 켜면 터널이 꺼지고, 다시 켜면 주소가 바뀝니다. 외부 서비스에 등록한 Webhook 은 새 주소로 다시 등록해야 합니다.`
    }
  }
}

export function PatchbayWebhookTunnelStrip() {
  const tunnel = useWebhookTunnel(true)
  const { status, readError, failure, installed, provider, changing: busy } = tunnel

  if (readError !== null) {
    return html`
      <div className="pb-wiz-tunnel-panel" data-testid="pb-wh-tunnel-strip" data-state="unknown">
        <div className="pb-wiz-tunnel-head">
          <span role="alert">공개 HTTPS 터널 상태를 읽지 못했습니다: ${readError}</span>
          <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" onClick=${tunnel.reread}>
            <${RefreshCw} size=${12} aria-hidden="true" /> 다시 확인
          </button>
        </div>
      </div>
    `
  }
  if (status === null) return null

  if (status.state === 'running') {
    const label = status.availableProviders.find((p) => p.id === status.provider)?.label
    return html`
      <div className="pb-wiz-tunnel-panel" data-testid="pb-wh-tunnel-strip" data-state="running">
        <div className="pb-wiz-tunnel-head">
          <span className="pb-wiz-tunnel-state" data-tone="ok">
            <${CheckCircle2} size=${13} aria-hidden="true" />
            공개 HTTPS 터널 실행 중${label !== undefined ? ` (${label})` : ''}
          </span>
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--quiet"
            data-testid="pb-wh-tunnel-stop"
            disabled=${busy}
            onClick=${tunnel.stop}
          >${busy ? '닫는 중...' : '터널 닫기'}</button>
        </div>
        ${status.publicOrigin !== null && html`<code className="mono">${status.publicOrigin}</code>`}
        ${status.provider !== null && html`<span className="pb-wiz-tunnel-scope">${restartNote(status.provider, status.state)}</span>`}
        ${failure !== null && html`<span role="alert">${failure}</span>`}
      </div>
    `
  }

  if (usesConfiguredAddress(status)) {
    return html`
      <div className="pb-wiz-tunnel-panel" data-testid="pb-wh-tunnel-strip" data-state="configured">
        <span className="pb-wiz-tunnel-state" data-tone="ok">
          <${CheckCircle2} size=${13} aria-hidden="true" />
          설정된 공개 HTTPS 주소를 씁니다
        </span>
        <code className="mono">${status.effectivePublicOrigin}</code>
      </div>
    `
  }

  const starting = busy || status.state === 'starting'
  return html`
    <div className="pb-wiz-tunnel-panel" data-testid="pb-wh-tunnel-strip" data-state=${status.state}>
      <div className="pb-wiz-tunnel-head">
        <span>${status.state === 'starting'
          ? '공개 HTTPS 터널을 여는 중입니다.'
          : '공개 HTTPS 터널이 꺼져 있습니다. 터널 주소로 등록한 외부 Webhook 은 지금 도착하지 않습니다.'}</span>
        ${provider !== null && html`
          <div className="pb-wiz-tunnel-actions">
            ${installed.length > 1 && html`
              <div className="pb-wiz-tunnel-providers" role="group" aria-label="터널 공급자 선택">
                ${installed.map((p) => html`
                  <button
                    key=${p.id}
                    type="button"
                    className="pb-wiz-chip"
                    data-active=${provider === p.id ? 'true' : 'false'}
                    aria-pressed=${provider === p.id}
                    disabled=${starting}
                    onClick=${() => tunnel.pickProvider(p.id)}
                  >${p.label}</button>
                `)}
              </div>
            `}
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--primary"
              data-testid="pb-wh-tunnel-start"
              disabled=${starting}
              onClick=${tunnel.start}
            >
              <${Link2} size=${13} aria-hidden="true" />
              ${starting ? 'HTTPS 터널 여는 중...' : '공개 HTTPS 터널 열기'}
            </button>
            ${status.state === 'starting' && html`
              <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" disabled=${busy} onClick=${tunnel.stop}>중단</button>
            `}
          </div>
        `}
      </div>
      ${provider !== null
        ? html`<span className="pb-wiz-tunnel-scope">${restartNote(provider, status.state)}</span>`
        : html`
            <div className="pb-wiz-tunnel-row">
              <span>호스트 PATH 에 터널 도구가 없습니다:</span>
              ${status.availableProviders.map((p) => html`<code key=${p.id} className="mono">${p.installHint}</code>`)}
            </div>
          `}
      ${failure !== null
        ? html`<span role="alert">${failure}</span>`
        : status.lastError !== null && html`<span role="alert">터널이 꺼진 이유: ${status.lastError}</span>`}
    </div>
  `
}
