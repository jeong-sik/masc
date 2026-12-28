/**
 * Browser notifications for shell notifications.
 *
 * Permission is never asked for on its own: the panel's button asks from a
 * click. Without permission every event still reaches the badge and the panel;
 * a browser notification is an add-on, not the record.
 *
 * A wait for the operator is told in one place per browser (RFC
 * a-wait-reaches-the-operator-with-the-dashboard-closed, section 3.6): by
 * push where this browser receives them, else by one dashboard tab
 * (./notice-lead.ts). The page and the service worker agree on the wait's
 * address (./wait-notice.ts). The page shows it, where the worker is
 * registered, through the worker: only those notices can be found again from
 * another tab or after a reload. Other notifications use the page's own
 * `Notification` and show only while the dashboard is open.
 */

import { computed, signal } from '@preact/signals-react'
import {
  activeWorkspaceId, authSession, canAccessAdmin, canAccessMemberWorkspace,
  currentSessionEpoch, isEpochCurrent, resolveWorkspaceUrl,
} from '../../core/auth'
import { inBrowserOrder } from './browser-order'
import type { ShellNotification } from './model'
import { leadsWaitNotices } from './notice-lead'
import { markShellNotificationRead, markWaitDisplayRead } from './store'
import {
  DASHBOARD_WORKER_SCOPE,
  WAIT_NOTICE_ICON,
  closeWaitNotices,
  readOpenWaitMessage,
  readWaitNoticeData,
  waitNoticeData,
  waitNoticeTag,
  type PageWaitDisplay,
  type WaitNoticeData,
  type WaitSource,
} from './wait-notice'

export type PushPermission = 'unsupported' | 'default' | 'granted' | 'denied'

type NotificationConstructor = typeof Notification

function notificationApi(): NotificationConstructor | null {
  const ctor = (globalThis as { Notification?: unknown }).Notification
  return typeof ctor === 'function' ? (ctor as NotificationConstructor) : null
}

export function readPushPermission(): PushPermission {
  const api = notificationApi()
  if (api === null) return 'unsupported'
  const permission = api.permission
  return permission === 'granted' || permission === 'denied' ? permission : 'default'
}

export const pushPermission = signal<PushPermission>(readPushPermission())

/** Picks up a permission changed in the browser's own settings. */
export function syncPushPermission(): PushPermission {
  pushPermission.value = readPushPermission()
  return pushPermission.value
}

/** Must run from a user gesture; resolves to the permission in effect after it. */
export async function requestPushPermission(): Promise<PushPermission> {
  const api = notificationApi()
  if (api === null) return 'unsupported'
  try {
    const result = await api.requestPermission()
    pushPermission.value = result === 'granted' || result === 'denied' ? result : 'default'
  } catch {
    // The browser refused the request itself; the permission is unchanged.
    pushPermission.value = readPushPermission()
  }
  return pushPermission.value
}

let openRoute: (href: string) => void = () => {}

/** A credential refresh for the same account and workspace keeps the rows. */
export const notificationScope = computed(() => {
  const session = authSession.value
  return session.kind === 'signed_in' && canAccessMemberWorkspace(session)
    ? JSON.stringify([activeWorkspaceId.value, session.accountId]) : null
})

/** Where a click on a push lands. Set once by the shell installer. */
export function setPushOpener(open: (href: string) => void): void {
  openRoute = open
}

/** Shows one push when permitted. False when it was not shown, for any reason. */
export function showPushNotification(item: Pick<ShellNotification, 'id' | 'kind' | 'title' | 'body' | 'href'>): boolean {
  if (pushPermission.peek() !== 'granted') return false
  const api = notificationApi()
  if (api === null) return false
  try {
    const owner = notificationScope.peek()
    const open = openRoute
    const shown = new api(item.title, {
      body: item.body,
      // One row per event: a re-observation replaces instead of stacking.
      tag: `masc.shell.notification:${item.id}`,
    })
    shown.onclick = () => {
      try {
        const session = authSession.peek()
        if (open !== openRoute || owner === null || owner !== notificationScope.peek()) return
        if (item.kind === 'runtime' && !canAccessAdmin(session)) return
        globalThis.focus()
        markShellNotificationRead(item.id)
        if (item.href !== null) open(item.href)
      } finally {
        shown.close()
      }
    }
    return true
  } catch {
    return false
  }
}

/** The service worker container, absent outside a secure context. */
function workerContainer(): ServiceWorkerContainer | null {
  const container = (globalThis.navigator as { serviceWorker?: ServiceWorkerContainer } | undefined)?.serviceWorker
  return container ?? null
}

/** The dashboard's worker registration in this browser, or null without one. */
export async function dashboardWorkerRegistration(): Promise<ServiceWorkerRegistration | null> {
  const container = workerContainer()
  if (container === null) return null
  return (await container.getRegistration(DASHBOARD_WORKER_SCOPE)) ?? null
}

/** Where a request to the workspace's server root goes when it is this
 *  origin's own server. */
const ORIGIN_ROOT = '/'

/** True when the active workspace is the server at this origin's root, the
 *  one this origin's worker and its single push subscription belong to. A
 *  workspace behind a path prefix is another server. */
export function workspaceReceivesPush(): boolean {
  return resolveWorkspaceUrl(ORIGIN_ROOT) === ORIGIN_ROOT
}

/** The registration the page shows and closes wait notices through. Only the
 *  server at this origin's root has it: a workspace behind a path prefix keeps
 *  to the notices its own tab shows, so one workspace never closes another's. */
async function waitNoticeRegistration(): Promise<ServiceWorkerRegistration | null> {
  // Only delivery can fall back to the page on a failed browser read.
  // Device changes need to distinguish that failure from an empty slot.
  return workspaceReceivesPush() ? dashboardWorkerRegistration().catch(() => null) : null
}

/** The push subscription the registration holds, or null without one or
 *  without PushManager (Safari on iOS outside a Home Screen app). */
export async function heldPushSubscription(registration: ServiceWorkerRegistration): Promise<PushSubscription | null> {
  return registration.pushManager?.getSubscription() ?? null
}

// An unlisted subscription may belong to a save in another tab. Leave it
// alone, but let this page tell waits until a successful check or save.
let unconfirmedEpoch: number | null = null

export function recordPushCheck(epoch: number, confirmed: boolean): void {
  if (isEpochCurrent(epoch)) unconfirmedEpoch = confirmed ? null : epoch
}

/** A wait as a notice tells it. */
export interface WaitNotification extends PageWaitDisplay {
  /** The Inbox item's route, which names the wait. */
  readonly path: string
  readonly title: string
  readonly body: string
  /** The server pushes it, as its row says: a wait of the operator's own
   *  Keeper, or a Goal confirmation. A row that cannot say is told. */
  readonly pushed: boolean
}

/** What a wait's notice is shown with. TypeScript's DOM types leave out
 *  `renotify`; only Chromium reads it. */
interface WaitNotificationOptions {
  readonly body: string
  readonly tag: string
  readonly icon: string
  readonly data: WaitNoticeData
  readonly renotify: boolean
}

/** The notices this tab showed itself, by wait path, where no worker shows
 *  them: nothing else can find them to close. */
const pageWaitNotices = new Map<string, { readonly source: WaitSource; readonly notice: Notification }>()

/**
 * Shows a wait that began, or began again, when permitted and when this tab
 * tells waits: not where a push tells it, and in one tab only. The wait's
 * notices are closed first, so the new one sounds on every browser though one
 * is still there. `stillWaits` is asked after each step the browser takes, so
 * a wait that ended meanwhile keeps no notice. False when it was not shown,
 * for any reason.
 */
export async function showWaitNotification(wait: WaitNotification, stillWaits: () => boolean): Promise<boolean> {
  // Read now: another tab may have been granted it since this one last looked.
  if (syncPushPermission() !== 'granted' || !leadsWaitNotices()) return false
  const tag = waitNoticeTag(wait.path)
  return inBrowserOrder(tag, scope => {
    // A native replacement by tag comes before we can retract our own
    // obsolete display. Never compete with a push outside its lock.
    const displayTag = scope === 'origin' ? tag : `masc.wait.page:${wait.pageNoticeId}`
    return displayWait(wait, displayTag, () => stillWaits() && leadsWaitNotices())
  })
}

async function displayWait(
  wait: WaitNotification,
  tag: string,
  stillWaits: () => boolean,
): Promise<boolean> {
  if (!stillWaits()) return false
  const { pageNoticeId } = wait
  const options: WaitNotificationOptions = {
    body: wait.body,
    tag,
    icon: WAIT_NOTICE_ICON,
    data: { ...waitNoticeData(wait.source, wait.path), pageNoticeId },
    renotify: true,
  }
  const registration = await waitNoticeRegistration()
  if (!stillWaits()) return false
  // The server pushes to a subscription while the account that saved it is an
  // Admin; a session that is not one gets no push to stay quiet for.
  if (
    wait.pushed
    && registration !== null
    && canAccessAdmin(authSession.peek())
    && (await heldPushSubscription(registration).catch(() => null)) !== null
    && unconfirmedEpoch !== currentSessionEpoch()
  ) {
    return false
  }
  // Only an active worker can show; one still installing leaves it to the page.
  if (registration !== null && registration.active !== null) {
    if (!stillWaits()) return false
    await closeWaitNotices(registration, wait.path, stillWaits)
    if (!stillWaits()) return false
    try {
      // A click reaches the worker, which brings a dashboard window forward.
      await registration.showNotification(wait.title, options)
      if (stillWaits()) return true
      // Another tab or a push may have replaced this display in the meantime.
      await closeWaitNotices(registration, wait.path, shown => shown.pageNoticeId === pageNoticeId)
      return false
    } catch {
      // The worker showed nothing: the page shows it below.
    }
  }
  const api = notificationApi()
  if (api === null || !stillWaits()) return false
  try {
    pageWaitNotices.get(wait.path)?.notice.close()
    const shown = new api(wait.title, options)
    pageWaitNotices.set(wait.path, { source: wait.source, notice: shown })
    const open = openRoute
    shown.onclick = () => {
      try {
        if (open !== openRoute || pageWaitNotices.get(wait.path)?.notice !== shown) return
        globalThis.focus()
        openWait(wait.path, pageNoticeId)
      } finally {
        shown.close()
      }
    }
    shown.onclose = () => {
      if (pageWaitNotices.get(wait.path)?.notice === shown) pageWaitNotices.delete(wait.path)
    }
    return true
  } catch {
    return false
  }
}

/**
 * Closes the notices of `source`'s waits that `ended` names. It is asked when
 * the browser has answered, so a wait that began again meanwhile keeps the
 * notice it was just given.
 */
export async function closeEndedWaitNotifications(
  source: WaitSource,
  ended: (path: string) => boolean,
): Promise<void> {
  for (const [path, shown] of pageWaitNotices) {
    if (shown.source === source && ended(path)) {
      shown.notice.close()
      pageWaitNotices.delete(path)
    }
  }
  const registration = await waitNoticeRegistration()
  if (registration === null) return
  let shown: readonly Notification[]
  try {
    shown = await registration.getNotifications()
  } catch {
    return
  }
  for (const notice of shown) {
    const data = readWaitNoticeData(notice.data)
    if (data !== null && data.source === source && ended(data.path)) notice.close()
  }
}

function openWait(path: string, pageNoticeId: string | undefined): void {
  if (pageNoticeId !== undefined) markWaitDisplayRead(path, pageNoticeId)
  openRoute(path)
}

/** Opens the item a clicked notice names when the worker brings this window
 *  forward. Returns the way to stop listening. */
export function listenForWorkerOpens(): () => void {
  const container = workerContainer()
  if (container === null) return () => {}
  const onMessage = (event: MessageEvent): void => {
    const message = readOpenWaitMessage(event.data)
    if (message !== null) openWait(message.path, message.pageNoticeId)
  }
  container.addEventListener('message', onMessage)
  return () => container.removeEventListener('message', onMessage)
}
