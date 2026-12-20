// The public HTTPS tunnel of the webhook receiver, shown in the trigger drawer
// outside the wizard. The tunnel lives in server memory and stops with the
// server, so the place to see it, stop it and start it again has to stay
// reachable after the wizard that first opened it is gone.

import { useCallback, useEffect, useRef, useState } from 'react'
import { CheckCircle2, Link2, RefreshCw } from 'lucide-react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import { pushShellToast } from '../../shell/shell-state'
import {
  fetchWebhookTunnelStatus,
  startWebhookTunnel,
  stopWebhookTunnel,
  type WebhookTunnelProviderId,
  type WebhookTunnelState,
  type WebhookTunnelStatus,
} from '../runtime/addon-webhooks'

/** How often the shown strip asks again, so a tunnel process that died is not
 *  shown as running until someone presses a button. */
const TUNNEL_STATUS_REFRESH_MS = 10_000
/** Bound each status poll below the refresh cadence so a hung server surfaces a
 *  read failure instead of leaving a stale running badge on screen. */
const TUNNEL_STATUS_TIMEOUT_MS = 8_000

type TunnelRead =
  | { readonly kind: 'pending' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'read'; readonly status: WebhookTunnelStatus }

/** A start or stop that did not go through. */
type ActionFailure = { readonly action: 'start' | 'stop'; readonly message: string }

/** Whether a status snapshot still offers the action that failed. Once the
 *  tunnel moves to a state that does not offer that action (for example a
 *  failed open followed by a running poll, or a failed close followed by a
 *  stopped poll), the failure belongs to an earlier cycle and must be cleared
 *  rather than merely hidden so it cannot return later and mask [lastError]. */
function actionStillOffered(action: ActionFailure['action'], status: WebhookTunnelStatus): boolean {
  if (status.state !== 'running' && status.effectiveSource === 'configured' && status.effectivePublicOrigin !== null) {
    return false
  }
  switch (action) {
    case 'start':
      return status.state === 'stopped'
    case 'stop':
      return status.state === 'running' || status.state === 'starting'
  }
}

/** The line for a failed start or stop, while the tunnel is still in a state
 *  that offers the same action. */
function failureLine(failure: ActionFailure | null, status: WebhookTunnelStatus): string | null {
  if (failure === null || !actionStillOffered(failure.action, status)) return null
  switch (failure.action) {
    case 'start':
      return `터널을 열지 못했습니다: ${failure.message}`
    case 'stop':
      return status.state === 'starting'
        ? `터널 열기를 중단하지 못했습니다: ${failure.message}`
        : `터널을 닫지 못했습니다: ${failure.message}`
  }
}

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
  const [read, setRead] = useState<TunnelRead>({ kind: 'pending' })
  const [busy, setBusy] = useState(false)
  const [actionFailure, setActionFailure] = useState<ActionFailure | null>(null)
  const [chosenProvider, setChosenProvider] = useState<WebhookTunnelProviderId | null>(null)
  const mountedRef = useRef(true)
  const busyRef = useRef(false)
  const readSeqRef = useRef(0)

  const readStatus = useCallback(async () => {
    const startEpoch = currentSessionEpoch()
    const seq = ++readSeqRef.current
    const res = await fetchWebhookTunnelStatus(undefined, { timeoutMs: TUNNEL_STATUS_TIMEOUT_MS })
    // A newer read, or a start/stop that ran meanwhile, already knows better.
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || readSeqRef.current !== seq) return
    if (res.ok) {
      setRead({ kind: 'read', status: res.value })
      setActionFailure((prev) => (prev !== null && actionStillOffered(prev.action, res.value) ? prev : null))
    } else {
      setRead({ kind: 'failed', message: res.error.message })
    }
  }, [])

  // The tunnel process is outside the page: ask while the strip is on screen.
  useEffect(() => {
    mountedRef.current = true
    void readStatus()
    const timer = window.setInterval(() => {
      if (document.hidden || busyRef.current) return
      void readStatus()
    }, TUNNEL_STATUS_REFRESH_MS)
    return () => {
      mountedRef.current = false
      window.clearInterval(timer)
    }
  }, [readStatus])

  const runAction = async (
    kind: ActionFailure['action'],
    action: () => ReturnType<typeof stopWebhookTunnel>,
    onDone: (status: WebhookTunnelStatus) => void,
  ) => {
    if (busyRef.current) return
    const startEpoch = currentSessionEpoch()
    busyRef.current = true
    setBusy(true)
    setActionFailure(null)
    try {
      const res = await action()
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      // A status read that started before the answer must not overwrite it.
      readSeqRef.current += 1
      if (!res.ok) {
        setActionFailure({ action: kind, message: res.error.message })
        void readStatus()
        return
      }
      setRead({ kind: 'read', status: res.value })
      onDone(res.value)
    } finally {
      busyRef.current = false
      if (mountedRef.current) setBusy(false)
    }
  }

  if (read.kind === 'pending') return null

  if (read.kind === 'failed') {
    return html`
      <div className="pb-wiz-tunnel-panel" data-testid="pb-wh-tunnel-strip" data-state="unknown">
        <div className="pb-wiz-tunnel-head">
          <span role="alert">공개 HTTPS 터널 상태를 읽지 못했습니다: ${read.message}</span>
          <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" onClick=${() => void readStatus()}>
            <${RefreshCw} size=${12} aria-hidden="true" /> 다시 확인
          </button>
        </div>
      </div>
    `
  }

  const status = read.status
  const failure = failureLine(actionFailure, status)
  const installed = status.availableProviders.filter((p) => p.installed)
  const provider = installed.find((p) => p.id === chosenProvider)?.id ?? installed[0]?.id ?? null

  const start = () =>
    void runAction(
      'start',
      () => startWebhookTunnel(provider),
      (next) => {
        if (next.publicOrigin !== null) pushShellToast(`공개 HTTPS 터널을 열었습니다: ${next.publicOrigin}`, 'success')
      },
    )
  const stop = () =>
    void runAction('stop', stopWebhookTunnel, () => pushShellToast('공개 HTTPS 터널을 닫았습니다.', 'info'))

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
            onClick=${stop}
          >${busy ? '닫는 중...' : '터널 닫기'}</button>
        </div>
        ${status.publicOrigin !== null && html`<code className="mono">${status.publicOrigin}</code>`}
        ${status.provider !== null && html`<span className="pb-wiz-tunnel-scope">${restartNote(status.provider, status.state)}</span>`}
        ${failure !== null && html`<span role="alert">${failure}</span>`}
      </div>
    `
  }

  if (status.effectiveSource === 'configured' && status.effectivePublicOrigin !== null) {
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
                    onClick=${() => setChosenProvider(p.id)}
                  >${p.label}</button>
                `)}
              </div>
            `}
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--primary"
              data-testid="pb-wh-tunnel-start"
              disabled=${starting}
              onClick=${start}
            >
              <${Link2} size=${13} aria-hidden="true" />
              ${starting ? 'HTTPS 터널 여는 중...' : '공개 HTTPS 터널 열기'}
            </button>
            ${status.state === 'starting' && html`
              <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" disabled=${busy} onClick=${stop}>중단</button>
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
