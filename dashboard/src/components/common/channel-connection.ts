import { html } from '../../lib/html'
import type { ChannelConnection } from '../../api/schemas/gate-connectors'

interface ConnectionPill {
  readonly label: string
  readonly tone?: 'ok' | 'warn'
  readonly detail?: string
}

const CONNECTION_PILLS: Readonly<Record<ChannelConnection, ConnectionPill>> = {
  connected: { label: '연결됨', tone: 'ok' },
  unavailable: { label: '응답 불가', tone: 'warn', detail: '전송은 열려 있으나 현재 사용할 수 없습니다.' },
  disconnected: { label: '연결 끊김', tone: 'warn', detail: '커넥터 연결이 끊겨 있습니다.' },
  stale: { label: '상태 미확인', tone: 'warn', detail: '커넥터 상태를 최근에 확인하지 못했습니다.' },
  offline: { label: '꺼짐', detail: '커넥터가 꺼져 있거나 아직 설정되지 않았습니다.' },
}

export function ChannelConnectionPill({ state }: { readonly state: ChannelConnection }) {
  const pill = CONNECTION_PILLS[state]
  return html`<span className="kp-pill" data-connection=${state} data-tone=${pill.tone} title=${pill.detail}>${pill.label}</span>`
}
