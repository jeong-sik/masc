// Operator status of a connector with a gateway socket (Discord, Slack).

import { html } from '../../lib/html'
import type {
  DirectoryState,
  GateConnectorGateway,
  GatewayState,
} from '../../api/schemas/gate-connectors'
import { formatIsoTime } from './types'

const GATEWAY_STATE_DISPLAY: Record<GatewayState, { readonly label: string; readonly color: string }> = {
  connected: { label: '연결됨', color: 'var(--ok-fg)' },
  disconnected: { label: '끊김', color: 'var(--warn-fg)' },
  awaiting_hello: { label: 'hello 대기', color: 'var(--warn-fg)' },
  identifying: { label: '인증 중', color: 'var(--warn-fg)' },
  resuming: { label: '세션 이어받는 중', color: 'var(--warn-fg)' },
  reconnect_pending: { label: '재연결 대기', color: 'var(--warn-fg)' },
  failed: { label: '실패', color: 'var(--err-fg)' },
}

const DIRECTORY_STATE_LABEL: Record<DirectoryState, string> = {
  not_started: '아직 안 읽음',
  refreshing: '읽는 중',
  complete: '모두 읽음',
  partial: '일부만 읽음',
}

export function GateConnectorStatus({ gateway }: { readonly gateway: GateConnectorGateway }) {
  const state = GATEWAY_STATE_DISPLAY[gateway.gateway_state]
  const directory = gateway.directory
  const missingToken = !gateway.bot_token_present
    ? '봇 토큰 없음'
    : gateway.app_token_present === false
      ? '앱 토큰 없음'
      : null
  const failures: readonly (readonly [string, readonly string[]])[] = directory
    ? [
        ['권한 거부', directory.directory_permission_denied],
        ['인증 실패', directory.directory_authentication_failed],
        ['오류', directory.directory_errors],
      ]
    : []
  return html`
    <div data-testid="gate-connector-status" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-0)', fontSize: 'var(--fs-11)' }}>
      <div>
        게이트웨이 <span style=${{ color: state.color }}>${state.label}</span>
        ${' · '}${missingToken
          ? html`<span style=${{ color: 'var(--err-fg)' }}>${missingToken}</span>`
          : '토큰 있음'}
        ${' · '}READY ${formatIsoTime(gateway.last_ready_at)}
      </div>
      <div>
        트리거 <span className="mono">${gateway.trigger_policy}</span>
        ${directory && html`${' · '}봇 ${directory.bot_user_name ? `@${directory.bot_user_name}` : '미보고'} · 서버 ${directory.guild_count}`}
      </div>
      ${directory && html`<div>디렉터리 ${DIRECTORY_STATE_LABEL[directory.directory_state]}</div>`}
      ${failures
        .filter(([, scopes]) => scopes.length > 0)
        .map(([label, scopes]) => html`<div key=${label} style=${{ color: 'var(--warn-fg)' }}>${label}: ${scopes.join(', ')}</div>`)}
    </div>
  `
}
