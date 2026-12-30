/**
 * The marks of the channels a Keeper is bound through: one small glyph per connector.
 *
 * A mark has its connector's colour. A connector that is not set up to run is dimmed, and one that should carry
 * messages and cannot is drawn in the warning tone with a ring around it. Pointing at a mark names the connector, what leads to the Keeper through it, and
 * its state when it is not connected.
 */

import { html } from '../../lib/html'
import { IdentityMark } from '../../components/common/identity-mark'
import type { ChannelConnection } from '../../api/schemas/gate-connectors'
import type { KeeperChannel } from './keeper-channel-bindings'
import './keeper-channel-chips.css'

/** What the mark adds about a connector that is not connected, nothing when it is, and whether it warns. */
const CONNECTIONS: Readonly<Record<ChannelConnection, { readonly note: string | null; readonly warns: boolean }>> = {
  connected: { note: null, warns: false },
  unavailable: { note: '사용 불가', warns: true },
  disconnected: { note: '연결 끊김', warns: true },
  offline: { note: '오프라인', warns: false },
  stale: { note: '상태 확인 안 됨', warns: true },
}

/** What a mark says when pointed at, and what a screen reader reads for it. */
export function keeperChannelSays(channel: KeeperChannel): string {
  const leads: string[] = []
  if (channel.ownApp) leads.push('전용 앱')
  if (channel.servers > 0) leads.push(`서버 ${channel.servers}곳`)
  if (channel.channels > 0) leads.push(`채널 ${channel.channels}곳`)
  const { note } = CONNECTIONS[channel.connection]
  return [channel.displayName, leads.join(', '), ...(note === null ? [] : [note])].join(' · ')
}

export interface KeeperChannelChipsProps {
  readonly channels: readonly KeeperChannel[]
  /** `md` draws the marks at the size of the header's pills. */
  readonly size?: 'sm' | 'md'
}

export function KeeperChannelChips({ channels, size = 'sm' }: KeeperChannelChipsProps) {
  if (channels.length === 0) return null
  return html`
    <span
      className="kp-channels"
      role="img"
      data-size=${size}
      data-testid="keeper-channel-chips"
      aria-label=${`묶인 채널: ${channels.map(keeperChannelSays).join('; ')}`}
    >
      ${channels.map((channel) => html`
        <span
          key=${channel.connectorId}
          className="kp-channel-mark"
          data-connector=${channel.connectorId}
          data-connection=${channel.connection}
          data-warns=${CONNECTIONS[channel.connection].warns}
          title=${keeperChannelSays(channel)}
        >
          <${IdentityMark} brand=${CONNECTIONS[channel.connection].warns ? undefined : 'ink'}
            providerId=${channel.connectorId} providerLabel=${channel.displayName} />
        </span>
      `)}
    </span>
  `
}
