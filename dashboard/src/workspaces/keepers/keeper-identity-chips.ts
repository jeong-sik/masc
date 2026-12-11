/**
 * The marks of a Keeper's attached outside services: one small glyph per service.
 *
 * A service that is switched off for the Keeper is dimmed, and one whose state the server could not read
 * is drawn in the warning tone. Pointing at a mark names the service and its state. With more services
 * than slots the last slot counts the rest, and takes the warning tone when one of them is unreadable.
 */

import { html } from '../../lib/html'
import { IdentityMark } from '../../components/common/identity-mark'
import type { IdentityConnection } from './keeper-identity-connections'
import './keeper-identity-chips.css'

/** What a mark says when pointed at, and what a screen reader reads for it. */
export function identityConnectionSays(connection: IdentityConnection): string {
  switch (connection.state.kind) {
    case 'on':
      return `${connection.providerLabel} · 연결됨`
    case 'off':
      return `${connection.providerLabel} · 비활성화`
    case 'unreadable':
      return `${connection.providerLabel} · ⚠ ${connection.state.detail}`
  }
}

export interface KeeperIdentityChipsProps {
  readonly connections: readonly IdentityConnection[]
  /** How many slots the marks may take. With more services than slots, the last slot counts the rest. */
  readonly slots: number
  /** `md` draws the marks at the size of the header's pills. */
  readonly size?: 'sm' | 'md'
}

export function KeeperIdentityChips({ connections, slots, size = 'sm' }: KeeperIdentityChipsProps) {
  if (connections.length === 0) return null
  const shown = connections.length <= slots ? connections : connections.slice(0, slots - 1)
  const folded = connections.slice(shown.length)
  return html`
    <span
      className="kp-identity"
      role="img"
      data-size=${size}
      data-testid="keeper-identity-chips"
      aria-label=${`연결된 서비스: ${connections.map(identityConnectionSays).join(', ')}`}
    >
      ${shown.map((connection) => html`
        <span
          key=${connection.providerId}
          className="kp-identity-chip"
          data-provider=${connection.providerId}
          data-state=${connection.state.kind}
          title=${identityConnectionSays(connection)}
        >
          <${IdentityMark} providerId=${connection.providerId} providerLabel=${connection.providerLabel} />
        </span>
      `)}
      ${folded.length > 0 && html`
        <span
          className="kp-identity-more"
          data-unreadable=${folded.some((connection) => connection.state.kind === 'unreadable')}
          title=${folded.map(identityConnectionSays).join('\n')}
        >
          +${folded.length}
        </span>
      `}
    </span>
  `
}
