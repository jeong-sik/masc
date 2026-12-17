/**
 * Keeper Config → 메신저 연결 (채팅방 대화용) 카드.
 *
 * Shows which chat connectors (Slack, Discord, Telegram, iMessage) route team
 * conversations directly to this Keeper, reusing the shared
 * `KeeperChannelBindingsQuery` resource cache (`useKeeperChannelBindings`) so
 * no duplicate network request is issued when the Keepers workspace is open.
 *
 * An Admin also manages the Keeper's own Slack bot here (`KeeperSlackBotSection`).
 */

import type { ReactElement } from 'react'
import { IdentityMark } from '../../components/common/identity-mark'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, canAccessAdmin, canAccessMemberWorkspace } from '../../core/auth'
import { RETAINED_VALUE_NOTE } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { readFailureMessage } from '../../lib/read-failure'
import { connectorTimelinePath, settingsConnectorsPath } from '../../routes/paths'
import { SETTINGS_CONNECTORS } from '../../routes/router'
import {
  channelBindingsFailure,
  channelsOf,
  loadKeeperChannelBindings,
  readKeeperChannelBindings,
  useKeeperChannelBindings,
  type ChannelConnection,
  type KeeperChannel,
} from './keeper-channel-bindings'
import { KeeperSlackBotSection } from './keeper-slack-bot-section'
import './keeper-config-sections.css'

export interface KeeperMessengerCardProps {
  readonly keeperName: string
  /** The `section` named by the address the Keepers screen is drawn for, for the Slack bot section. */
  readonly routeSection: string | undefined
}

interface ConnectionPill {
  readonly label: string
  readonly tone?: 'ok' | 'warn'
  readonly detail?: string
}

const CONNECTION_PILLS: Readonly<Record<ChannelConnection, ConnectionPill>> = {
  connected: { label: '연결됨', tone: 'ok' },
  unavailable: { label: '확인 필요', tone: 'warn', detail: '전송은 열려 있으나 현재 사용할 수 없습니다.' },
  disconnected: { label: '확인 필요', tone: 'warn', detail: '커넥터 연결이 끊겨 있습니다.' },
  stale: { label: '확인 필요', tone: 'warn', detail: '커넥터 상태를 최근에 확인하지 못했습니다.' },
  offline: { label: '꺼짐', detail: '커넥터가 꺼져 있거나 아직 설정되지 않았습니다.' },
}

function describeChannelBinding(ch: KeeperChannel): string {
  if (ch.ownApp) {
    return ch.connection === 'connected'
      ? '전용 봇 연결됨 · DM·스레드 스트리밍 지원'
      : '전용 봇 등록됨 · DM·스레드 스트리밍 지원'
  }
  const parts: string[] = []
  if (ch.channels > 0) parts.push(`채널 ${ch.channels}곳`)
  if (ch.servers > 0) parts.push(`서버 전체 ${ch.servers}곳`)
  if (ch.directMessages > 0) {
    parts.push(ch.directMessages === 1 ? '워크스페이스 DM 연결' : `워크스페이스 DM ${ch.directMessages}곳`)
  }
  return parts.length > 0 ? parts.join(' · ') : '채팅방 연결됨'
}

export function KeeperMessengerCard({ keeperName, routeSection }: KeeperMessengerCardProps): ReactElement {
  const session = authSession.value
  const canRead = canAccessMemberWorkspace(session)
  const canAdmin = canAccessAdmin(session)
  useKeeperChannelBindings(canRead)

  const read = readKeeperChannelBindings()
  const channels = channelsOf(read, keeperName)
  const failure = channelBindingsFailure(read)
  const unreadConnectors = read.kind === 'value' ? read.data.unread : []

  const notices: string[] = []
  if (failure !== null) {
    const prefix = read.kind === 'value' ? `메신저 연결 · ${RETAINED_VALUE_NOTE}` : '메신저 연결 조회 실패'
    notices.push(`${prefix}: ${readFailureMessage(failure)}`)
  }
  for (const connector of unreadConnectors) {
    notices.push(`${connector.displayName} 연결 읽기 실패: ${connector.reason}`)
  }

  const allConnectorsHref = `#${settingsConnectorsPath({ keeper: keeperName })}`

  const headerPill = (() => {
    if (!canRead) return null
    switch (read.kind) {
      case 'loading':
      case 'absent':
      case 'unreported':
        return null
      case 'failed':
        return html`<span className="kp-pill" data-tone="warn">조회 실패</span>`
      case 'value':
        if (channels.length > 0) {
          const liveConnected = channels.filter((ch) => ch.connection === 'connected').length
          if (liveConnected === channels.length) {
            return html`<span className="kp-pill" data-tone="ok">연결됨 ${liveConnected}</span>`
          }
          if (liveConnected > 0) {
            return html`<span className="kp-pill" data-tone="ok">연결됨 ${liveConnected}/${channels.length}</span>`
          }
          const hasAttention = channels.some((ch) => ch.connection !== 'offline')
          if (hasAttention) {
            return html`<span className="kp-pill" data-tone="warn">확인 필요 · 등록 ${channels.length}</span>`
          }
          return html`<span className="kp-pill">꺼짐 · 등록 ${channels.length}</span>`
        }
        if (unreadConnectors.length > 0) {
          return html`<span className="kp-pill" data-tone="warn">확인 필요</span>`
        }
        return html`<span className="kp-pill">미연결</span>`
    }
  })()

  return html`
    <section className="kp-card" aria-label="메신저 연결 (채팅방 대화용)" data-testid="keeper-messenger-card">
      <div className="kp-card-head">
        <h3>메신저 연결 (채팅방 대화용)</h3>
        ${headerPill}
      </div>
      <p className="kp-roster-sub kp-wrap-text">
        팀원이 Slack·Discord 채팅방에서 ${keeperName}를 불러 직접 대화하는 연결입니다.
      </p>

      ${!canRead
        ? html`
            <div className="kp-empty" role="status" data-testid="keeper-messenger-signed-out">
              로그인한 멤버만 메신저 연결을 볼 수 있습니다.
            </div>
          `
        : html`
            ${notices.length > 0 && html`
              <div
                className="kp-notice kp-identity-unread"
                data-tone="warn"
                role=${failure !== null ? 'alert' : 'status'}
                data-testid="keeper-messenger-notice"
              >
                <span>${notices.join(' · ')}</span>
                <${RefreshButton}
                  targetLabel="메신저 연결"
                  label="다시 시도"
                  onRefresh=${() => loadKeeperChannelBindings('manual')}
                />
              </div>
            `}

            ${read.kind === 'loading' && html`
              <div className="kp-empty" role="status" data-testid="keeper-messenger-loading">
                메신저 연결 확인 중…
              </div>
            `}

            ${(read.kind === 'absent' || read.kind === 'unreported') && html`
              <div className="kp-empty" role="status" data-testid="keeper-messenger-absent">
                ${read.reason || '메신저 연결 정보를 받지 못했습니다.'}
              </div>
            `}

            ${read.kind === 'value' && channels.length > 0 && html`
              <div data-testid="keeper-messenger-list">
                ${channels.map((ch) => {
                  const pill = CONNECTION_PILLS[ch.connection]
                  return html`
                    <div
                      key=${ch.connectorId}
                      className="ap-service-row"
                      role="group"
                      aria-label=${ch.displayName}
                      data-connector=${ch.connectorId}
                      data-connection=${ch.connection}
                    >
                      <div>
                        <div className="identity-named">
                          <${IdentityMark} providerId=${ch.connectorId} providerLabel=${ch.displayName} />
                          <div className="ap-service-name">${ch.displayName}</div>
                          <span className="kp-pill" data-tone=${pill.tone} title=${pill.detail}>${pill.label}</span>
                        </div>
                        <div className="ap-service-note">${describeChannelBinding(ch)}</div>
                      </div>
                      <div className="ap-service-actions">
                        ${canAdmin && html`
                          <a className="btn-ghost btn-sm"
                            href=${'#' + connectorTimelinePath({ kind: 'service', service: ch.connectorId, keeper: keeperName })}
                            aria-label=${ch.displayName + ' 활동 보기'}>활동 보기</a>
                        `}
                        <a
                          className="btn-ghost btn-sm"
                          href=${`#${settingsConnectorsPath({ connector: ch.connectorId, keeper: keeperName })}`}
                        >
                          ${canAdmin ? '관리 →' : '상태 보기 →'}
                        </a>
                      </div>
                    </div>
                  `
                })}
              </div>
            `}

            ${read.kind === 'value' && channels.length === 0 && unreadConnectors.length === 0 && html`
              <div className="kp-empty kp-messenger-empty" data-testid="keeper-messenger-empty">
                <p>
                  ${canAdmin
                    ? '아직 연결된 메신저가 없습니다. Slack 전용 봇이나 Discord 채널을 연결하면 채팅방에서 바로 대화할 수 있어요.'
                    : '아직 연결된 메신저가 없습니다. 메신저 연결 추가·변경은 관리자가 설정할 수 있어요.'}
                </p>
                <a className="btn-ghost btn-sm" href=${allConnectorsHref}>
                  ${canAdmin ? '메신저 연결하러 가기 →' : '커넥터 상태 보기 →'}
                </a>
              </div>
            `}

            ${canAdmin && html`<${KeeperSlackBotSection} key=${keeperName} keeperName=${keeperName} routeSection=${routeSection} />`}

            <div className="kp-lifecycle-bar kp-messenger-footer">
              <a className="btn-ghost btn-sm" href=${allConnectorsHref}>
                ${SETTINGS_CONNECTORS.label} 열기 →
              </a>
            </div>
          `}
    </section>
  `
}
