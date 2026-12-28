/**
 * What a browser notice of one wait carries, whether the page shows it or the
 * service worker shows it for a push. The address in the data lets a reopened
 * page find all displays, even where the browser cannot coordinate tags.
 *
 * The path is the item's Inbox address. The server's push carries the same
 * address (`inbox_path` in lib/server/server_operator_waiting.ml) as the page's
 * `inboxItemPath`.
 */

import { ROUTE } from '../../routes/paths'

/** The lists whose rows wait for a person, by the dashboard's names. */
const WAIT_SOURCES = ['approvals', 'asks', 'addon_asks', 'gate', 'planning'] as const
export type WaitSource = (typeof WAIT_SOURCES)[number]

/** The dashboard's service worker: the server serves its script at this exact
 *  path (lib/server/server_routes_http_pages.ml), so its scope is the folder. */
export const DASHBOARD_WORKER_SCOPE = '/dashboard/'
export const DASHBOARD_WORKER_URL = `${DASHBOARD_WORKER_SCOPE}sw.js`
/** The icon of a wait's notice, from the page or from a push. */
export const WAIT_NOTICE_ICON = `${DASHBOARD_WORKER_SCOPE}assets/icons/icon-192.png`

const WAIT_TAG_PREFIX = 'masc.wait:'
const WAIT_KIND = 'wait'
const OPEN_WAIT_KIND = 'open-wait'

/** A single occurrence in the tab that issued the notification. */
export interface PageWaitDisplay {
  readonly source: WaitSource
  readonly pageNoticeId: string
}

export interface WaitNoticeData {
  readonly kind: typeof WAIT_KIND
  readonly source: WaitSource
  readonly path: string
  /** Present only on a display issued by a page. A server push has no local row. */
  readonly pageNoticeId?: string
}

/** What the service worker posts to a dashboard window when its notice is clicked. */
export interface OpenWaitMessage {
  readonly kind: typeof OPEN_WAIT_KIND
  readonly path: string
  readonly pageNoticeId?: string
}

export function waitNoticeTag(path: string): string {
  return `${WAIT_TAG_PREFIX}${path}`
}

export function waitNoticeData(source: WaitSource, path: string): WaitNoticeData {
  return { kind: WAIT_KIND, source, path }
}

export function openWaitMessage(path: string, pageNoticeId?: string): OpenWaitMessage {
  const message: OpenWaitMessage = { kind: OPEN_WAIT_KIND, path }
  return pageNoticeId === undefined ? message : { ...message, pageNoticeId }
}

function field(value: unknown, name: string): unknown {
  return typeof value === 'object' && value !== null ? (value as Record<string, unknown>)[name] : undefined
}

export function readWaitSource(value: unknown): WaitSource | null {
  return WAIT_SOURCES.find((source) => source === value) ?? null
}

/** The Inbox route or an item below it: the only places a wait leads to. */
export function readWaitPath(value: unknown): string | null {
  if (typeof value !== 'string') return null
  const rest = value.slice(ROUTE.workInbox.length)
  const inInbox = value.startsWith(ROUTE.workInbox) && (rest === '' || rest.startsWith('/') || rest.startsWith('?'))
  const segments = (value.split('?')[0] ?? '').split('/')
  return inInbox && !segments.some(isDotSegment) ? value : null
}

/** A `.` or `..` segment, written plainly or with `%2e` as the URL Standard
 *  reads it: `/work/inbox/../lanes` names no Inbox item. */
function isDotSegment(segment: string): boolean {
  const plain = segment.toLowerCase().replaceAll('%2e', '.')
  return plain === '.' || plain === '..'
}

function readDisplayId(value: unknown): string | undefined {
  const id = field(value, 'pageNoticeId')
  return typeof id === 'string' && id.length > 0 ? id : undefined
}

/** A notice's data when it is a wait's, else null: other notices keep theirs. */
export function readWaitNoticeData(value: unknown): WaitNoticeData | null {
  if (field(value, 'kind') !== WAIT_KIND) return null
  const source = readWaitSource(field(value, 'source'))
  const path = readWaitPath(field(value, 'path'))
  if (source === null || path === null) return null
  const data = waitNoticeData(source, path)
  const pageNoticeId = readDisplayId(value)
  return pageNoticeId === undefined ? data : { ...data, pageNoticeId }
}

export function readOpenWaitMessage(value: unknown): OpenWaitMessage | null {
  if (field(value, 'kind') !== OPEN_WAIT_KIND) return null
  const path = readWaitPath(field(value, 'path'))
  return path === null ? null : openWaitMessage(path, readDisplayId(value))
}

/** The notices one service worker registration shows, as the browser lists them. */
export interface NoticeList {
  getNotifications(): Promise<readonly { readonly data: unknown; close(): void }[]>
}

/**
 * Closes the notices of the wait at `path`, so the one shown next is new and
 * sounds on every browser: Safari keeps both notices of one tag, and only
 * Chromium reads `renotify`. A list the browser cannot give closes nothing.
 */
export async function closeWaitNotices(
  list: NoticeList,
  path: string,
  mayClose: (data: WaitNoticeData) => boolean = () => true,
): Promise<void> {
  let shown: readonly { readonly data: unknown; close(): void }[]
  try {
    shown = await list.getNotifications()
  } catch {
    return
  }
  for (const notice of shown) {
    const data = readWaitNoticeData(notice.data)
    if (data?.path === path && mayClose(data)) notice.close()
  }
}
