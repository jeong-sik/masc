/**
 * Wires notifications into the shell: says when the engine's five feeds are
 * re-read, watches the lists of what waits for a person, and says what "seen"
 * and "opened" mean for a notification.
 *
 * The engine (feed reads and diffs) is loaded on first use, so the shell's
 * first-load chunk carries only this schedule, the store, the push adapter and
 * the check of this browser's push subscription.
 */

import { activeWorkspaceId, authSession, canAccessAdmin, canAccessMemberWorkspace, sessionEpoch, workspaceTargets } from '../../core/auth'
import { watchDocumentNavigation } from '../../core/document-navigation'
import { extractObserverTopics, subscribeObserverFrames } from '../../core/observer'
import type { FetchReason } from '../../core/resource-cache'
import { savedUiLanguage, userPrefs } from '../../lib/user-prefs'
import { navigate } from '../../routes/router'
import { activeOverlay, closeActiveOverlay } from '../shell-state'
import { listenForWorkerOpens, notificationScope, setPushOpener, syncPushPermission, workspaceReceivesPush } from './push'
import { clearShellNotifications } from './store'
import { leadWaitNotices } from './notice-lead'
import { watchWaitingNotifications } from './waiting'
import { sharePushLanguage } from './push-language'

type NotificationEngine = typeof import('./engine')
export type NotificationFeedKey = import('./engine').NotificationFeedKey

/** The floor on how late an event is noticed with the stream quiet. */
export const NOTIFICATION_REFRESH_MS = 60_000
/** Observer frames arrive in bursts; one re-read serves the burst. */
export const NOTIFICATION_SSE_DEBOUNCE_MS = 1_500

/** Maps each observer topic to the specific feed(s) it affects, so an event on
 *  one surface does not re-read unrelated heavy feeds (tasks, schedules, board). */
export const NOTIFICATION_TOPIC_FEEDS: Readonly<Record<string, readonly NotificationFeedKey[]>> = {
  // Board
  board: ['board'],
  board_changed: ['board'],
  'notifications/board': ['board'],
  // Tasks and verdicts
  task: ['tasks'],
  tasks: ['tasks'],
  task_updated: ['tasks'],
  backlog: ['tasks'],
  planning: ['tasks'],
  verification: ['tasks'],
  verification_requests: ['tasks'],
  // Keeper asks
  ask: ['asks'],
  asks: ['asks'],
  keeper_ask: ['asks'],
  keeper_asks: ['asks'],
  // Schedules
  schedule: ['schedules'],
  schedules: ['schedules'],
  scheduled_automation: ['schedules'],
  schedule_store_changed: ['schedules'],
  scheduled_automation_changed: ['schedules'],
  schedule_failure: ['schedules'],
  // The operator's runtime alerts: the server announces when the list moves.
  runtime_alerts: ['runtime'],
}

let engine: NotificationEngine | undefined
let installation = 0

/** Re-reads the requested (or all) feeds and reports what changed. Safe to call often. */
export async function refreshShellNotifications(
  reason: FetchReason,
  opts?: { readonly feeds?: readonly NotificationFeedKey[] },
): Promise<void> {
  if (!canAccessMemberWorkspace(authSession.peek())) return
  if (!engine) {
    const epoch = sessionEpoch.peek()
    const owner = installation
    // Cache only a loaded module. A failed import is retried on the next refresh.
    engine = await import('./engine').catch(() => undefined)
    if (owner !== installation || epoch !== sessionEpoch.peek()) return
  }
  await engine?.refreshNotifications(reason, opts)
}

export function installShellNotifications(): () => void {
  const stopLanguage = userPrefs.subscribe(() => { void sharePushLanguage(savedUiLanguage) })
  const stopNavigation = watchDocumentNavigation(() => {
    void engine?.readQueuedNotifications()
  })
  const stopWorkerOpens = listenForWorkerOpens()
  const stopLead = leadWaitNotices()
  const waiting = watchWaitingNotifications()
  // The server drops a subscription without telling the browser; once an Admin
  // is signed in on the server at this origin's root, this browser lets go of
  // one the server no longer has. The session itself is followed: a reload
  // goes from probing to signed in without a new epoch.
  let devicesChecked: number | null = null
  const checkDevices = (): void => {
    const epoch = sessionEpoch.peek()
    if (devicesChecked === epoch || !canAccessAdmin(authSession.peek()) || !workspaceReceivesPush()) return
    devicesChecked = epoch
    const owner = installation
    void import('./web-push-device').then(
      ({ forgetDroppedSubscription }) => {
        if (owner !== installation || epoch !== sessionEpoch.peek()) return
        return forgetDroppedSubscription()
      },
      () => {
        // Clear checked marker so a later session/focus tick can retry after transient chunk load failure.
        if (owner === installation && devicesChecked === epoch) devicesChecked = null
      },
    )
  }
  const devicesFollows = [authSession, activeWorkspaceId, workspaceTargets, sessionEpoch]
    .map(source => source.subscribe(checkDevices))
  const unsubscribeDevices = (): void => {
    for (const stop of devicesFollows) stop()
  }

  let debounce: ReturnType<typeof setTimeout> | null = null
  const pendingFeeds = new Set<NotificationFeedKey>()

  // A session change makes every engine baseline someone else's, so the next
  // read primes again. Rows already listed, and what was seen waiting, go only
  // with the account or workspace they belong to: a credential refresh on the
  // same one keeps the panel and still tells what began to wait meanwhile.
  // Probing can finish without changing the epoch on the default workspace.
  let owner = notificationScope.peek()
  const unsubscribeScope = notificationScope.subscribe(next => {
    // A click belongs to this visit. Returning to the same workspace later
    // must not attach an old browser notification to its new rows.
    setPushOpener(href => {
      navigate(href)
      if (activeOverlay.peek()?.kind === 'notifications') closeActiveOverlay()
    })
    if (owner === next) return
    owner = next
    waiting.reset()
    clearShellNotifications()
  })
  const unsubscribeEpoch = sessionEpoch.subscribe(() => {
    if (debounce !== null) {
      clearTimeout(debounce)
      debounce = null
    }
    pendingFeeds.clear()
    engine?.resetNotificationEngine({ preserveCurrentEpochQueue: true })
    // A role change can leave the account and workspace unchanged.
    if (!canAccessAdmin(authSession.peek())) clearShellNotifications('runtime')
  })

  const unsubscribeFrames = subscribeObserverFrames((frame) => {
    const topics = extractObserverTopics(frame)
    let matched = false
    for (let i = 0; i < topics.length; i++) {
      const topic = topics[i]!
      if (!Object.prototype.hasOwnProperty.call(NOTIFICATION_TOPIC_FEEDS, topic)) continue
      const feeds = NOTIFICATION_TOPIC_FEEDS[topic]
      if (feeds) {
        matched = true
        for (let j = 0; j < feeds.length; j++) pendingFeeds.add(feeds[j]!)
      }
    }
    if (!matched) return
    if (debounce !== null) return
    debounce = setTimeout(() => {
      debounce = null
      const feeds = Array.from(pendingFeeds)
      pendingFeeds.clear()
      void refreshShellNotifications('sse', { feeds })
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
    installation += 1
    engine?.releaseNotificationReads()
    stopNavigation()
    stopLanguage()
    stopWorkerOpens()
    stopLead()
    unsubscribeDevices()
    waiting.stop()
    unsubscribeScope()
    unsubscribeEpoch()
    unsubscribeFrames()
    document.removeEventListener('visibilitychange', onVisibility)
    if (debounce !== null) clearTimeout(debounce)
    pendingFeeds.clear()
    clearInterval(interval)
    setPushOpener(() => {})
  }
}
