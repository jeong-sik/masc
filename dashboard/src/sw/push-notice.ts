/**
 * What the dashboard's service worker shows for a push and does on a click,
 * as functions of what it read (docs/rfc/RFC-a-wait-reaches-the-operator-with-the-dashboard-closed.md
 * sections 3.4, 3.6 and 3.7). The worker itself only reads the browser's
 * state and acts on these answers.
 */

import { decodeApprovalQueuePhase } from '../lib/gate-approval-labels'
import { isCount, isNonBlank, isRecord } from '../lib/type-guards'
import type { BilingualCopy, UiLang } from '../lib/ui-language'
import { ROUTE } from '../routes/paths'
import { GOAL_TITLE, gateApprovalCopy, installationBody, questionTitle, toolApprovalCopy } from '../shell/notifications/wait-copy'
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
  type WaitSource,
} from '../shell/notifications/wait-notice'

/** A wait as the server pushes it. */
export interface PushedWait {
  readonly data: WaitNoticeData
  readonly title: string | BilingualCopy
  readonly body: string | BilingualCopy
}

/** The options the worker passes to `showNotification`. TypeScript's DOM types
 *  leave out `renotify`; only Chromium reads it. */
export interface NoticeOptions {
  readonly body: string
  readonly lang?: UiLang
  readonly tag: string
  readonly icon: string
  readonly renotify: boolean
  readonly data?: WaitNoticeData
}

export interface NoticePlan {
  readonly title: string
  readonly options: NoticeOptions
  /** The wait whose notices are closed first, so the new one sounds on every
   *  browser: Safari keeps two notices of one tag, and only Chromium reads
   *  `renotify`. Null for a push that names no wait. */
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
const UNREADABLE_PUSH_BODY: BilingualCopy = { ko: '확인할 일이 있습니다', en: 'Check your Inbox' }
const UNREADABLE_PUSH_TAG = 'masc.wait.unreadable'

/** The server omits labels when they would cost a character of the
 * original message. An incomplete set cannot change the text or route. */
function waitWords(source: WaitSource, title: string, body: string, labels: unknown): Pick<PushedWait, 'title' | 'body'> {
  const original = { title, body }
  if (source === 'planning') return { title: GOAL_TITLE, body }
  if (!isRecord(labels)) return original
  if (source === 'addon_asks') {
    return isCount(labels.count) ? { title, body: installationBody(labels.count) } : original
  }
  if (!isNonBlank(labels.keeper)) return original
  if (source === 'asks') return { title: questionTitle(labels.keeper), body }
  if (!isNonBlank(labels.tool)) return original
  switch (source) {
    case 'approvals': return toolApprovalCopy(labels.keeper, labels.tool)
    case 'gate': {
      const phase = decodeApprovalQueuePhase(labels.phase)
      return phase === null || phase === 'judging' ? original : gateApprovalCopy(labels.keeper, labels.tool, phase)
    }
  }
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
  if (!isRecord(value)) return null
  const source = readWaitSource(value.source)
  const path = readWaitPath(value.path)
  const { title, body, labels } = value
  if (source === null || path === null || typeof title !== 'string' || typeof body !== 'string') return null
  return { data: waitNoticeData(source, path), ...waitWords(source, title, body, labels) }
}

export function pushNoticeTag(wait: PushedWait | null): string {
  return wait === null ? UNREADABLE_PUSH_TAG : waitNoticeTag(wait.data.path)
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
 * The notice for a push. A browser that receives pushes tells its waits by
 * them alone (the dashboard page stays quiet there), so every push sounds,
 * an open dashboard window or not: the wait's notices are closed first, which
 * makes even a wait that waits again a new notice.
 */
export function pushNoticePlan(wait: PushedWait | null, lang: UiLang): NoticePlan {
  const tag = pushNoticeTag(wait)
  if (wait === null) {
    return {
      title: UNREADABLE_PUSH_TITLE,
      options: { body: UNREADABLE_PUSH_BODY[lang], lang, tag, icon: WAIT_NOTICE_ICON, renotify: true },
      closeFirst: null,
    }
  }
  return {
    title: typeof wait.title === 'string' ? wait.title : wait.title[lang],
    options: {
      body: typeof wait.body === 'string' ? wait.body : wait.body[lang],
      ...(typeof wait.title === 'string' && typeof wait.body === 'string' ? {} : { lang }),
      tag,
      icon: WAIT_NOTICE_ICON,
      renotify: true,
      data: wait.data,
    },
    closeFirst: wait.data.path,
  }
}

/** Where a click on a notice leads: the wait's Inbox item in a dashboard window
 *  already open, or in a new one. A notice that is not a wait's opens the Inbox. */
export function clickPlan<Window extends { readonly url: string }>(
  data: unknown,
  windows: readonly Window[],
): ClickPlan<Window> {
  const notice = readWaitNoticeData(data)
  const path = notice?.path ?? ROUTE.workInbox
  const url = `${DASHBOARD_WORKER_SCOPE}#${path}`
  const window = windows.find((candidate) => isDashboardWindow(candidate.url))
  return window === undefined
    ? { kind: 'open', url }
    : { kind: 'focus', window, message: openWaitMessage(path, notice?.pageNoticeId), url }
}
