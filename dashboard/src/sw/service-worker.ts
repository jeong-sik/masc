/**
 * The dashboard's service worker, served at /dashboard/sw.js. It shows the
 * waits the server pushes and opens their Inbox item on a click; it handles no
 * fetch, so the dashboard loads as it does without it.
 *
 * Built on its own into one classic script (dev/service-worker-plugin.ts) and
 * type-checked with the WebWorker library (tsconfig.sw.json).
 */

import { closeWaitNotices } from '../shell/notifications/wait-notice'
import { clickPlan, pushNoticePlan, readPushedWait } from './push-notice'

declare const self: ServiceWorkerGlobalScope

const WINDOWS = { type: 'window', includeUncontrolled: true } as const satisfies ClientQueryOptions

// The worker keeps no state, so a new one may take over at once: a dashboard
// tab left open would otherwise keep the old push handler.
self.addEventListener('install', () => {
  void self.skipWaiting()
})

/** The open windows of this origin. Without the list a push still shows, and
 *  sounds, and a click opens a new window. */
async function windowClients(): Promise<readonly WindowClient[]> {
  try {
    return await self.clients.matchAll(WINDOWS)
  } catch {
    return []
  }
}

async function showPush(text: string | null): Promise<void> {
  const windows = await windowClients()
  const plan = pushNoticePlan(readPushedWait(text), windows.map((client) => client.url))
  if (plan.closeFirst !== null) await closeWaitNotices(self.registration, plan.closeFirst)
  await self.registration.showNotification(plan.title, plan.options)
}

self.addEventListener('push', (event) => {
  event.waitUntil(showPush(event.data === null ? null : event.data.text()))
})

async function openNotice(data: unknown): Promise<void> {
  const plan = clickPlan(data, await windowClients())
  if (plan.kind === 'focus') {
    try {
      const focused = await plan.window.focus()
      focused.postMessage(plan.message)
      return
    } catch {
      // The browser refused to bring the window forward: open the item anew.
    }
  }
  await self.clients.openWindow(plan.url)
}

self.addEventListener('notificationclick', (event) => {
  event.notification.close()
  event.waitUntil(openNotice(event.notification.data))
})
