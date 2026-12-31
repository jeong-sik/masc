/**
 * Notification panel — the Quick-Peek body behind the top bar's notification pill.
 *
 * Lists what the current session can read, newest first, with a filter by kind.
 * A row click marks it read and opens where it happened. Browser push is
 * opt-in from here, and so is receiving waits with the dashboard closed; the
 * badge and this list never depend on either.
 */

import '../styles/features/quick-peek-overlays.css'
import { html } from '../lib/html'
import { type ReactElement, useLayoutEffect, useState, type SyntheticEvent } from 'react'
import { authSession, canAccessAdmin } from '../core/auth'
import { currentUiLang, type BilingualCopy, type UiLang } from '../lib/copy'
import { navigate } from '../routes/router'
import { activeOverlay, closeActiveOverlay } from './shell-state'
import {
  SHELL_NOTIFICATION_KINDS,
  SHELL_NOTIFICATION_KIND_LABELS,
  formatNotificationClock,
  type ShellNotification,
  type ShellNotificationKind,
} from './notifications/model'
import { PushDevicesSection } from './notifications/push-devices'
import { pushPermission, requestPushPermission, workspaceReceivesPush, type PushPermission } from './notifications/push'
import {
  markAllShellNotificationsRead,
  markShellNotificationRead,
  observeNotificationPanel,
  shellNotifications,
  unreadNotificationCount,
} from './notifications/store'

type NotificationFilter = 'all' | ShellNotificationKind

function matchesFilter(filter: NotificationFilter, kind: ShellNotificationKind): boolean {
  return filter === 'all' || filter === kind
}

const NOTICE_STATE: Record<Exclude<PushPermission, 'default'>, BilingualCopy> = {
  unsupported: {
    ko: '이 브라우저는 브라우저 알림을 지원하지 않습니다. 알림은 배지와 이 목록에 표시됩니다.',
    en: 'This browser does not support notifications. You can still see the badge and this list.',
  },
  granted: {
    ko: '브라우저 알림 켜짐 — 대시보드가 열려 있는 동안 도착한 알림을 브라우저도 띄웁니다.',
    en: 'Browser notifications are on while the dashboard is open.',
  },
  denied: {
    ko: '브라우저 알림이 차단되어 있습니다. 브라우저의 사이트 설정에서 허용하면 켜집니다. 알림은 배지와 이 목록에 계속 표시됩니다.',
    en: 'Browser notifications are blocked. Allow them in site settings. The badge and this list still work.',
  },
}

function rowName(item: ShellNotification, lang: UiLang): string {
  const kind = SHELL_NOTIFICATION_KIND_LABELS[item.kind][lang]
  return lang === 'en'
    ? `${item.title}, ${kind}${item.read ? '' : ', unread'}`
    : `${kind} 알림: ${item.title}${item.read ? '' : ' (읽지 않음)'}`
}

export function NotificationsOverlayBody(): ReactElement {
  const lang = currentUiLang()
  const [selectedFilter, setFilter] = useState<NotificationFilter>('all')
  const admin = canAccessAdmin(authSession.value)
  const filter = !admin && selectedFilter === 'runtime' ? 'all' : selectedFilter
  const [requestingPush, setRequestingPush] = useState(false)
  const items = shellNotifications.value
  const unread = unreadNotificationCount.value
  const permission = pushPermission.value

  const counts = new Map<ShellNotificationKind, number>()
  for (const item of items) counts.set(item.kind, (counts.get(item.kind) ?? 0) + 1)
  const shown = items.filter(item => matchesFilter(filter, item.kind))
  useLayoutEffect(() => observeNotificationPanel(kind =>
    activeOverlay.peek()?.kind === 'notifications' && document.visibilityState === 'visible'
    && matchesFilter(filter, kind),
  ), [filter])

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
      <div className="ap-inc-toolbar ap-notif-toolbar" role="group" aria-label=${lang === 'en' ? 'Notification types' : '알림 종류'}>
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
            ${kind === 'all' ? (lang === 'en' ? 'All' : '전체') : SHELL_NOTIFICATION_KIND_LABELS[kind][lang]}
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
          ${lang === 'en' ? 'Mark all as read' : '전체 읽음'}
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
            ${requestingPush
              ? (lang === 'en' ? 'Requesting permission…' : '요청 중…')
              : (lang === 'en' ? 'Enable browser notifications' : '브라우저 알림 켜기')}
          </button>
        `}
      </div>

      ${permission !== 'default' && html`
        <p className="ap-muted ap-notif-push-note" data-testid="notifications-push-state">${NOTICE_STATE[permission][lang]}</p>
      `}
      ${admin && workspaceReceivesPush() && html`<${PushDevicesSection} />`}

      ${shown.length === 0
        ? html`<p className="ap-muted ap-notif-empty" data-testid="notifications-empty">
            ${items.length === 0
              ? (lang === 'en'
                ? 'No notifications yet. Posts, replies, task decisions, questions, answers, approvals and schedule updates will appear here.'
                : '도착한 알림이 없습니다. 새 글·답글, Task 승인·반려, 질문·답변, 승인 요청, 예약 실행·종료가 여기에 쌓입니다.')
              : (lang === 'en' ? 'No notifications of this type.' : '이 종류의 알림이 없습니다.')}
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
                    aria-label=${rowName(item, lang)}
                    onClick=${() => open(item)}
                  >
                    <span className="ap-qpeek-card-top">
                      <span className="ap-notif-kind">${SHELL_NOTIFICATION_KIND_LABELS[item.kind][lang]}</span>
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
