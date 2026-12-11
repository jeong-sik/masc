/**
 * Browser push for shell notifications (the page's own `Notification` API; no
 * service worker, so a push is shown only while the dashboard is open).
 *
 * Permission is never asked for on its own: the panel's button asks from a
 * click. Without permission every event still reaches the badge and the panel;
 * push is an add-on, not the record.
 */

import { signal } from '@preact/signals-react'
import type { ShellNotificationSeed } from './model'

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

/** Where a click on a push lands. Set once by the shell installer. */
export function setPushOpener(open: (href: string) => void): void {
  openRoute = open
}

/** Shows one push when permitted. False when it was not shown, for any reason. */
export function showPushNotification(item: Pick<ShellNotificationSeed, 'id' | 'title' | 'body' | 'href'>): boolean {
  if (pushPermission.peek() !== 'granted') return false
  const api = notificationApi()
  if (api === null) return false
  try {
    const shown = new api(item.title, {
      body: item.body,
      // One row per event: a re-observation replaces instead of stacking.
      tag: `masc.shell.notification:${item.id}`,
    })
    shown.onclick = () => {
      globalThis.focus()
      if (item.href !== null) openRoute(item.href)
      shown.close()
    }
    return true
  } catch {
    return false
  }
}
