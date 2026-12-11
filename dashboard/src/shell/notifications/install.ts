/**
 * Wires the notification engine into the shell: says when the four feeds are
 * re-read, and what "seen" and "opened" mean for a notification.
 *
 * The engine (feed reads and diffs) is loaded on first use, so the shell's
 * first-load chunk carries only this schedule, the store and the push adapter.
 */

import { activeWorkspaceId, authSession, canAccessMemberWorkspace, sessionEpoch } from '../../core/auth'
import { extractObserverTopics, subscribeObserverFrames } from '../../core/observer'
import type { FetchReason } from '../../core/resource-cache'
import { navigate } from '../../routes/router'
import { activeOverlay } from '../shell-state'
import { setPushOpener, syncPushPermission } from './push'
import {
  clearShellNotifications, setNotificationPanelOpenPredicate,
} from './store'

type NotificationEngine = typeof import('./engine')

/** The floor on how late an event is noticed with the stream quiet. */
export const NOTIFICATION_REFRESH_MS = 60_000
/** Observer frames arrive in bursts; one re-read serves the burst. */
export const NOTIFICATION_SSE_DEBOUNCE_MS = 1_500

/** Topics whose data a notification is derived from. Unknown ones are ignored. */
export const NOTIFICATION_TOPICS: ReadonlySet<string> = new Set([
  // Board
  'board', 'board_changed', 'board_post', 'board_comment', 'notifications/board',
  // Tasks and verdicts
  'task', 'tasks', 'task_updated', 'backlog', 'planning',
  'verification', 'verification_requests',
  // Keeper asks
  'ask', 'asks', 'keeper_ask', 'keeper_asks',
  // Schedules
  'schedule', 'schedules', 'scheduled_automation', 'schedule_store_changed',
  'scheduled_automation_changed', 'schedule_failure',
])

let engineLoading: Promise<NotificationEngine> | null = null

function loadEngine(): Promise<NotificationEngine> {
  if (engineLoading === null) {
    // A chunk that failed to load is retried on the next refresh, not held.
    engineLoading = import('./engine').catch((error: unknown) => {
      engineLoading = null
      throw error
    })
  }
  return engineLoading
}

/** Re-reads the four feeds and reports what changed. Safe to call often. */
export function refreshShellNotifications(reason: FetchReason): Promise<void> {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve()
  return loadEngine()
    .then((engine) => engine.refreshNotifications(reason))
    .catch(() => undefined)
}

/** Whose data the rows describe: the account and the workspace together. */
function notificationScopeIdentity(): string {
  const session = authSession.peek()
  const account = 'accountId' in session ? session.accountId : session.kind
  return `${activeWorkspaceId.peek()}\u0000${account}`
}

export function installShellNotifications(): () => void {
  setNotificationPanelOpenPredicate(() => activeOverlay.peek()?.kind === 'notifications')
  setPushOpener((href) => {
    navigate(href)
  })

  // A session change makes every baseline someone else's, so the next read
  // primes again. Rows already listed go only with the account or workspace
  // they belong to: a credential refresh on the same one keeps the panel.
  let previousIdentity = notificationScopeIdentity()
  const unsubscribeEpoch = sessionEpoch.subscribe(() => {
    void engineLoading?.then((engine) => engine.resetNotificationEngine()).catch(() => undefined)
    const identity = notificationScopeIdentity()
    if (identity === previousIdentity) return
    previousIdentity = identity
    clearShellNotifications()
  })

  let debounce: ReturnType<typeof setTimeout> | null = null
  const unsubscribeFrames = subscribeObserverFrames((frame) => {
    if (!extractObserverTopics(frame).some((topic) => NOTIFICATION_TOPICS.has(topic))) return
    if (debounce !== null) return
    debounce = setTimeout(() => {
      debounce = null
      void refreshShellNotifications('sse')
    }, NOTIFICATION_SSE_DEBOUNCE_MS)
  })

  const onVisibility = (): void => {
    // A permission changed in the browser's own settings shows on the way back.
    syncPushPermission()
  }
  document.addEventListener('visibilitychange', onVisibility)
  const interval = setInterval(() => {
    void refreshShellNotifications('sse')
  }, NOTIFICATION_REFRESH_MS)
  void refreshShellNotifications('mount')

  return () => {
    unsubscribeEpoch()
    unsubscribeFrames()
    document.removeEventListener('visibilitychange', onVisibility)
    if (debounce !== null) clearTimeout(debounce)
    clearInterval(interval)
    setNotificationPanelOpenPredicate(() => false)
    setPushOpener(() => {})
  }
}

export function resetShellNotificationsForTests(): void {
  setNotificationPanelOpenPredicate(() => false)
  setPushOpener(() => {})
}
