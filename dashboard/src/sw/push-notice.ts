/**
 * What the dashboard's service worker shows for a push and does on a click,
 * as functions of what it read (docs/rfc/RFC-a-wait-reaches-the-operator-with-the-dashboard-closed.md
 * sections 3.4, 3.6 and 3.7). The worker itself only reads the browser's
 * state and acts on these answers.
 */

import { ROUTE } from '../routes/paths'
import {
  DASHBOARD_WORKER_SCOPE,
  WAIT_NOTICE_ICON,
  openWaitMessage,
  readWaitNoticeData,
  readWaitPath,
  readWaitSource,
  waitNoticeData,
  waitNoticeTag,
  type OpenWaitMessage,
  type WaitNoticeData,
} from '../shell/notifications/wait-notice'

/** A wait as the server pushes it. */
export interface PushedWait {
  readonly data: WaitNoticeData
  readonly title: string
  readonly body: string
}

/** The options the worker passes to `showNotification`. TypeScript's DOM types
 *  leave out `renotify`; only Chromium reads it. */
export interface NoticeOptions {
  readonly body: string
  readonly tag: string
  readonly icon: string
  readonly renotify: boolean
  readonly data?: WaitNoticeData
}

export interface NoticePlan {
  readonly title: string
  readonly options: NoticeOptions
  /** The wait whose notices are closed first, so this one sounds; null when
   *  it replaces them quietly by its tag. */
  readonly closeFirst: string | null
}

/** Both kinds carry the URL to open: a window that cannot be focused falls
 *  back to a new one. */
export type ClickPlan<Window> =
  | { readonly kind: 'focus'; readonly window: Window; readonly message: OpenWaitMessage; readonly url: string }
  | { readonly kind: 'open'; readonly url: string }

/** The dashboard without its trailing slash: `/` sends a browser there. */
const DASHBOARD_PATH = DASHBOARD_WORKER_SCOPE.slice(0, -1)

/** Shown when a push cannot be read: a push that shows nothing makes Safari
 *  take the permission back. */
export const UNREADABLE_PUSH_TITLE = 'masc'
export const UNREADABLE_PUSH_BODY = '확인할 일이 있습니다'
const UNREADABLE_PUSH_TAG = 'masc.wait.unreadable'

function stringField(value: Record<string, unknown>, name: string): string | null {
  const field = value[name]
  return typeof field === 'string' ? field : null
}

/** The push's JSON, or null when it is not a wait the server would send. */
export function readPushedWait(text: string | null): PushedWait | null {
  if (text === null) return null
  let value: unknown
  try {
    value = JSON.parse(text)
  } catch {
    return null
  }
  if (typeof value !== 'object' || value === null) return null
  const record = value as Record<string, unknown>
  const source = readWaitSource(record.source)
  const path = readWaitPath(record.path)
  const title = stringField(record, 'title')
  const body = stringField(record, 'body')
  if (source === null || path === null || title === null || body === null) return null
  return { data: waitNoticeData(source, path), title, body }
}

/** A window of the dashboard: the server serves it at /dashboard and below.
 *  Another page of the same origin is not one. */
export function isDashboardWindow(url: string): boolean {
  let pathname: string
  try {
    pathname = new URL(url).pathname
  } catch {
    return false
  }
  return pathname === DASHBOARD_PATH || pathname.startsWith(DASHBOARD_WORKER_SCOPE)
}

/**
 * The notice for a push. With a dashboard window open, that window tells a
 * wait that begins or begins again, so the push replaces its notice quietly by
 * the tag (Safari, which ignores tags, then shows both). With none, the
 * notices of the wait are closed first: a wait that waits again sounds again
 * though its ended notice is still there. Either way a wait with no notice yet
 * gets a new one.
 */
export function pushNoticePlan(wait: PushedWait | null, windowUrls: readonly string[]): NoticePlan {
  if (wait === null) {
    return {
      title: UNREADABLE_PUSH_TITLE,
      options: { body: UNREADABLE_PUSH_BODY, tag: UNREADABLE_PUSH_TAG, icon: WAIT_NOTICE_ICON, renotify: true },
      closeFirst: null,
    }
  }
  const sounds = !windowUrls.some(isDashboardWindow)
  return {
    title: wait.title,
    options: {
      body: wait.body,
      tag: waitNoticeTag(wait.data.path),
      icon: WAIT_NOTICE_ICON,
      renotify: sounds,
      data: wait.data,
    },
    closeFirst: sounds ? wait.data.path : null,
  }
}

/** Where a click on a notice leads: the wait's Inbox item in a dashboard window
 *  already open, or in a new one. A notice that is not a wait's opens the Inbox. */
export function clickPlan<Window extends { readonly url: string }>(
  data: unknown,
  windows: readonly Window[],
): ClickPlan<Window> {
  const path = readWaitNoticeData(data)?.path ?? ROUTE.workInbox
  const url = `${DASHBOARD_WORKER_SCOPE}#${path}`
  const window = windows.find((candidate) => isDashboardWindow(candidate.url))
  return window === undefined ? { kind: 'open', url } : { kind: 'focus', window, message: openWaitMessage(path), url }
}
