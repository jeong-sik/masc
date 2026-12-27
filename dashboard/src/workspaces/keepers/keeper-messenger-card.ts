/**
 * Keeper Config → 메신저 카드.
 *
 * Shows which chat connectors (Slack, Discord, Telegram, iMessage) route team
 * conversations directly to this Keeper. For an Admin the Keeper's own Slack
 * bot stands here with its form in place of the Slack row. Reuses the shared
 * `KeeperChannelBindingsQuery` resource cache (`useKeeperChannelBindings`) so
 * no duplicate network request is issued when the Keepers workspace is open.
 */

import type { ReactElement } from 'react'
import { ChannelConnectionPill } from '../../components/common/channel-connection'
import { IdentityMark } from '../../components/common/identity-mark'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, canAccessAdmin, canAccessMemberWorkspace } from '../../core/auth'
import { RETAINED_VALUE_NOTE } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { readFailureMessage } from '../../lib/read-failure'
import { connectorTimelinePath, ROUTE, settingsConnectorsPath } from '../../routes/paths'
import { openScreenLabel } from '../../routes/screen-name'
import {
  channelBindingsFailure,
  channelsOf,
  loadKeeperChannelBindings,
  readKeeperChannelBindings,
  useKeeperChannelBindings,
  type KeeperChannel,
} from './keeper-channel-bindings'
import './keeper-config-sections.css'

export interface KeeperMessengerCardProps {
  readonly keeperName: string
  /** The Keeper's own Slack bot, for the person who may change it. It takes the place of the Slack row. */
  readonly slackBot?: ReactElement | null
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
  return parts.length > 0 ? parts.join(' · ') : '채팅방 연결됨'
}

export function KeeperMessengerCard({ keeperName, slackBot = null }: KeeperMessengerCardProps): ReactElement {
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const canAdmin = canAccessAdmin(session)
  useKeeperChannelBindings(canAdmin)

  const read = readKeeperChannelBindings()
  const channels = channelsOf(read, keeperName)
  const rows = slackBot === null ? channels : channels.filter((channel) => channel.ownApp !== true)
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
    if (!canAdmin) return null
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
          return html`<span className="kp-pill">오프라인 · 등록 ${channels.length}</span>`
        }
        if (unreadConnectors.length > 0) {
          return html`<span className="kp-pill" data-tone="warn">확인 필요</span>`
        }
        return null
    }
  })()

  return html`
    <section className="kp-card" aria-label="메신저" data-testid="keeper-messenger-card">
      <div className="kp-card-head">
        <h3>메신저</h3>
        <div className="kp-pill-row">
          ${headerPill}
          ${canReadMember && html`<a className="btn-ghost btn-sm" href=${allConnectorsHref}>${canAdmin ? `${slackBot !== null ? 'Discord · Telegram · iMessage' : '메신저'} 잇기` : openScreenLabel(ROUTE.settingsConnectors)} →</a>`}
        </div>
      </div>

      ${!canReadMember
        ? html`
            <div className="kp-empty" role="status" data-testid="keeper-messenger-signed-out">
              로그인한 구성원만 메신저 연결을 볼 수 있습니다.
            </div>
          `
        : !canAdmin
        ? html`
            <div className="kp-empty" role="status" data-testid="keeper-messenger-admin-only">
              메신저 연결 상태와 채널 바인딩은 관리자만 볼 수 있습니다.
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

            ${slackBot}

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

            ${rows.length > 0 && html`
              <div data-testid="keeper-messenger-list">
                ${rows.map((ch) => {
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
                          <${ChannelConnectionPill} state=${ch.connection} />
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

            ${read.kind === 'value' && slackBot === null && rows.length === 0 && unreadConnectors.length === 0 && html`
              <p className="kp-roster-sub kp-wrap-text" data-testid="keeper-messenger-empty">
                ${canAdmin
                  ? '연결된 메신저가 없습니다.'
                  : '연결된 메신저가 없습니다. 메신저와 대화방은 관리자가 잇습니다.'}
              </p>
            `}
          `}
    </section>
  `
}
