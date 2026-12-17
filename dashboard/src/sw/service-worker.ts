/**
 * The dashboard's service worker, served at /dashboard/sw.js. It shows the
 * waits the server pushes and opens their Inbox item on a click; it handles no
 * fetch, so the dashboard loads as it does without it.
 *
 * Built on its own into one classic script (dev/service-worker-plugin.ts) and
 * type-checked with the WebWorker library (tsconfig.sw.json).
 */

import { clickPlan, pushNoticePlan, readPushedWait } from './push-notice'

declare const self: ServiceWorkerGlobalScope

const WINDOWS = { type: 'window', includeUncontrolled: true } as const satisfies ClientQueryOptions

// The worker keeps no state, so a new one may take over at once: a dashboard
// tab left open would otherwise keep the old push handler.
self.addEventListener('install', () => {
  void self.skipWaiting()
})

async function windowUrls(): Promise<readonly string[]> {
  try {
    return (await self.clients.matchAll(WINDOWS)).map((client) => client.url)
  } catch {
    // Without the list the push still shows, and sounds.
    return []
  }
}

async function showPush(text: string | null): Promise<void> {
  const plan = pushNoticePlan(readPushedWait(text), await windowUrls())
  await self.registration.showNotification(plan.title, plan.options)
}

self.addEventListener('push', (event) => {
  event.waitUntil(showPush(event.data === null ? null : event.data.text()))
})

async function openNotice(data: unknown): Promise<void> {
  const plan = clickPlan(data, await self.clients.matchAll(WINDOWS))
  switch (plan.kind) {
    case 'focus': {
      const focused = await plan.window.focus()
      focused.postMessage(plan.message)
      return
    }
    case 'open':
      await self.clients.openWindow(plan.url)
      return
  }
}

self.addEventListener('notificationclick', (event) => {
  event.notification.close()
  event.waitUntil(openNotice(event.notification.data))
})
