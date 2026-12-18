/**
 * Notification panel — the Quick-Peek body behind the top bar's notification pill.
 *
 * Lists what the current session can read, newest first, with a filter by kind.
 * A row click marks it read and opens where it happened. Browser push is
 * opt-in from here, and so is receiving waits with the dashboard closed; the
 * badge and this list never depend on either.
 */

import { html } from '../lib/html'
import { type ReactElement, useState, type SyntheticEvent } from 'react'
import { authSession, canAccessAdmin } from '../core/auth'
import { navigate } from '../routes/router'
import { closeActiveOverlay } from './shell-state'
import {
  SHELL_NOTIFICATION_KINDS,
  SHELL_NOTIFICATION_KIND_LABELS,
  formatNotificationClock,
  type ShellNotification,
  type ShellNotificationKind,
} from './notifications/model'
import { PushDevicesSection } from './notifications/push-devices'
import { pushPermission, requestPushPermission, workspaceReceivesPush } from './notifications/push'
import {
  markAllShellNotificationsRead,
  markShellNotificationRead,
  shellNotifications,
  unreadNotificationCount,
} from './notifications/store'

type NotificationFilter = 'all' | ShellNotificationKind

function pushNotice(): ReactElement | null {
  switch (pushPermission.value) {
    case 'unsupported':
      return html`<p className="ap-muted ap-notif-push-note" data-testid="notifications-push-state">
        이 브라우저는 브라우저 알림을 지원하지 않습니다. 알림은 배지와 이 목록에 표시됩니다.
      </p>`
    case 'granted':
      return html`<p className="ap-muted ap-notif-push-note" data-testid="notifications-push-state">
        브라우저 알림 켜짐 — 대시보드가 열려 있는 동안 도착한 알림을 브라우저도 띄웁니다.
      </p>`
    case 'denied':
      return html`<p className="ap-muted ap-notif-push-note" data-testid="notifications-push-state">
        브라우저 알림이 차단되어 있습니다. 브라우저의 사이트 설정에서 허용하면 켜집니다. 알림은 배지와 이 목록에 계속 표시됩니다.
      </p>`
    default:
      return null
  }
}

export function NotificationsOverlayBody(): ReactElement {
  const [selectedFilter, setFilter] = useState<NotificationFilter>('all')
  const admin = canAccessAdmin(authSession.value)
  const filter = !admin && selectedFilter === 'runtime' ? 'all' : selectedFilter
  const [requestingPush, setRequestingPush] = useState(false)
  const items = shellNotifications.value
  const unread = unreadNotificationCount.value
  const permission = pushPermission.value

  const counts = new Map<ShellNotificationKind, number>()
  for (const item of items) counts.set(item.kind, (counts.get(item.kind) ?? 0) + 1)
  const shown = filter === 'all' ? items : items.filter((item) => item.kind === filter)

  const open = (item: ShellNotification): void => {
    markShellNotificationRead(item.id)
    if (item.href !== null) {
      navigate(item.href)
      closeActiveOverlay()
    }
  }

  const enablePush = async (): Promise<void> => {
    setRequestingPush(true)
    try {
      await requestPushPermission()
    } finally {
      setRequestingPush(false)
    }
  }

  return html`
    <div className="ap-qpeek-stack ap-notif" data-testid="notifications-overlay">
      <div className="ap-inc-toolbar ap-notif-toolbar" role="group" aria-label="알림 종류">
        ${(
          ['all', ...SHELL_NOTIFICATION_KINDS] as readonly NotificationFilter[]
        ).filter(kind => admin || kind !== 'runtime').map((kind) => html`
          <button
            key=${kind}
            type="button"
            className=${`ap-notif-filter${filter === kind ? ' is-active' : ''}`}
            aria-pressed=${filter === kind ? 'true' : 'false'}
            data-testid=${`notifications-filter-${kind}`}
            onClick=${() => setFilter(kind)}
          >
            ${kind === 'all' ? '전체' : SHELL_NOTIFICATION_KIND_LABELS[kind]}
            <span className="tnum">${kind === 'all' ? items.length : (counts.get(kind) ?? 0)}</span>
          </button>
        `)}
        <button
          type="button"
          className="btn-ghost"
          disabled=${unread === 0}
          data-testid="notifications-mark-all-read"
          onClick=${markAllShellNotificationsRead}
        >
          전체 읽음
        </button>
        ${permission === 'default' && html`
          <button
            type="button"
            className="btn-ghost"
            disabled=${requestingPush}
            data-testid="notifications-enable-push"
            onClick=${(event: SyntheticEvent) => {
              event.stopPropagation()
              void enablePush()
            }}
          >
            ${requestingPush ? '요청 중…' : '브라우저 알림 켜기'}
          </button>
        `}
      </div>

      ${pushNotice()}
      ${admin && workspaceReceivesPush() && html`<${PushDevicesSection} />`}

      ${shown.length === 0
        ? html`<p className="ap-muted ap-notif-empty" data-testid="notifications-empty">
            ${items.length === 0
              ? '도착한 알림이 없습니다. 새 글·답글, Task 승인·거절, Ask 질문·답변, 승인 요청, 스케줄 실행·종료가 여기에 쌓입니다.'
              : '이 종류의 알림이 없습니다.'}
          </p>`
        : html`
            <ul className="ap-qpeek-list ap-notif-list">
              ${shown.map((item) => html`
                <li key=${item.id}>
                  <button
                    type="button"
                    className=${`ap-qpeek-card ap-notif-item${item.read ? '' : ' is-unread'}`}
                    data-testid="notification-item"
                    data-kind=${item.kind}
                    data-read=${item.read ? 'true' : 'false'}
                    aria-label=${`${SHELL_NOTIFICATION_KIND_LABELS[item.kind]} 알림: ${item.title}${item.read ? '' : ' (읽지 않음)'}`}
                    onClick=${() => open(item)}
                  >
                    <span className="ap-qpeek-card-top">
                      <span className="ap-notif-kind">${SHELL_NOTIFICATION_KIND_LABELS[item.kind]}</span>
                      <span className="mono ap-muted tnum">${formatNotificationClock(item.at)}</span>
                    </span>
                    <span className="ap-inc-summary">${item.title}</span>
                    <span className="ap-qpeek-card-text">${item.body}</span>
                  </button>
                </li>
              `)}
            </ul>
          `}
    </div>
  `
}
