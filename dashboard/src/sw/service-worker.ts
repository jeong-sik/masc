/**
 * The dashboard's service worker, served at /dashboard/sw.js. It shows the
 * waits the server pushes and opens their Inbox item on a click; it handles no
 * fetch, so the dashboard loads as it does without it.
 *
 * Built on its own into one classic script (dev/service-worker-plugin.ts) and
 * type-checked with the WebWorker library (tsconfig.sw.json).
 */

import { inBrowserOrder } from '../shell/notifications/browser-order'
import { closeWaitNotices } from '../shell/notifications/wait-notice'
import { clickPlan, pushNoticePlan, readPushedWait } from './push-notice'

declare const self: ServiceWorkerGlobalScope

const WINDOWS = { type: 'window', includeUncontrolled: true } as const satisfies ClientQueryOptions

// A dashboard tab left open would otherwise keep the old push handler.
self.addEventListener('install', () => {
  void self.skipWaiting()
})

/** The open windows of this origin. Without the list a click opens a new
 *  window. */
async function windowClients(): Promise<readonly WindowClient[]> {
  try {
    return await self.clients.matchAll(WINDOWS)
  } catch {
    return []
  }
}

async function showPush(text: string | null): Promise<void> {
  const plan = pushNoticePlan(readPushedWait(text))
  const path = plan.closeFirst
  if (path === null) return self.registration.showNotification(plan.title, plan.options)
  return inBrowserOrder(plan.options.tag, async scope => {
    await closeWaitNotices(self.registration, path)
    const tag = scope === 'origin' ? plan.options.tag : `push.${plan.options.tag}`
    await self.registration.showNotification(plan.title, { ...plan.options, tag })
  })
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
