import { html } from '../../lib/html'
import type { ChannelConnection } from '../../api/schemas/gate-connectors'

interface ConnectionPill {
  readonly label: string
  readonly tone?: 'ok' | 'warn'
  readonly detail?: string
}

const CONNECTION_PILLS: Readonly<Record<ChannelConnection, ConnectionPill>> = {
  connected: { label: '연결됨', tone: 'ok' },
  unavailable: { label: '응답 불가', tone: 'warn', detail: '이 연결로 지금 메시지를 주고받을 수 없습니다.' },
  disconnected: { label: '연결 끊김', tone: 'warn', detail: '커넥터 연결이 끊겨 있습니다.' },
  stale: { label: '상태 미확인', tone: 'warn', detail: '커넥터 상태를 최근에 확인하지 못했습니다.' },
  offline: { label: '오프라인' },
}

export function ChannelConnectionPill({ state }: { readonly state: ChannelConnection }) {
  const pill = CONNECTION_PILLS[state]
  return html`<span className="kp-pill" data-connection=${state} data-tone=${pill.tone} title=${pill.detail}>${pill.label}</span>`
}
