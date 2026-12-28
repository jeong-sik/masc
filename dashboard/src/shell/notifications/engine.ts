/**
 * The notification engine: reads the five feeds and diffs them. The runtime
 * alert list is read only for an Admin session, the one the server serves it
 * to.
 *
 * Loaded on first use rather than with the shell, so the Board, Tasks and
 * schedule decoders it needs stay out of the shell's first-load chunk.
 *
 * Refreshes are re-reads. Observer (SSE) topics only *trigger* a re-read sooner
 * (see `install.ts`); the periodic re-read is what guarantees an event is seen
 * when the stream is quiet or down. One differ keeps the baselines, so the
 * first read after the page opens (or after a session change) only primes them.
 */

import { authSession, canAccessAdmin, canAccessMemberWorkspace, sessionEpoch } from '../../core/auth'
import { documentIsLeaving } from '../../core/document-navigation'
import type { FetchReason } from '../../core/resource-cache'
import { NotificationDiffer, askSeed } from './diff'
import {
  readAskResolution, readBoardFeed, readOpenAsksFeed, readRuntimeAlertsFeed, readSchedulesFeed, readTasksFeed,
} from './feed'
import type { ShellNotificationSeed } from './model'
import { showPushNotification } from './push'
import { addShellNotifications } from './store'

/** Resolutions cost one read each; past this the row says only that the ask left. */
export const MAX_ASK_RESOLUTION_READS_PER_REFRESH = 5

export type NotificationFeedKey = 'board' | 'tasks' | 'asks' | 'schedules' | 'runtime'

const ALL_NOTIFICATION_FEEDS: readonly NotificationFeedKey[] = ['board', 'tasks', 'asks', 'schedules', 'runtime']

interface NotificationRead {
  readonly epoch: number
  readonly feeds: Set<NotificationFeedKey>
  reason: FetchReason
}

const differ = new NotificationDiffer()
let inFlight: NotificationRead | null = null
let queued: NotificationRead | null = null

function enqueue(reason: FetchReason, feeds: Iterable<NotificationFeedKey>): void {
  const epoch = sessionEpoch.peek()
  if (queued?.epoch !== epoch) {
    queued = { epoch, reason, feeds: new Set(feeds) }
    return
  }
  if (queued.reason !== 'manual') queued.reason = reason
  for (const feed of feeds) queued.feeds.add(feed)
}

/** A late answer must not repopulate a queue the shell has released. */
export function releaseNotificationReads(): void {
  queued = null
  inFlight = null
}

export function refreshNotifications(
  reason: FetchReason,
  opts?: { readonly feeds?: readonly NotificationFeedKey[] },
): Promise<void> {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve()
  enqueue(reason, opts?.feeds?.length ? opts.feeds : ALL_NOTIFICATION_FEEDS)
  return readQueuedNotifications()
}

/** Timer expiries and the end of an earlier read can both fall between
 *  beforeunload and pagehide. Keep their union until this page can read. */
export async function readQueuedNotifications(): Promise<void> {
  if (inFlight || !queued || documentIsLeaving()) return
  const next = queued
  queued = null
  const { epoch, reason, feeds: feedSet } = next
  if (epoch !== sessionEpoch.peek() || !canAccessMemberWorkspace(authSession.peek())) return
  inFlight = next
  try {
    const observedAt = Date.now()
    const readsRuntime = feedSet.has('runtime') && canAccessAdmin(authSession.peek())
    const [board, tasks, asks, schedules, runtime] = await Promise.all([
      feedSet.has('board') ? readBoardFeed(reason) : Promise.resolve(null),
      feedSet.has('tasks') ? readTasksFeed(reason) : Promise.resolve(null),
      feedSet.has('asks') ? readOpenAsksFeed(reason) : Promise.resolve(null),
      feedSet.has('schedules') ? readSchedulesFeed(reason) : Promise.resolve(null),
      readsRuntime ? readRuntimeAlertsFeed(reason) : Promise.resolve(null),
    ])
    // The session or workspace changed while reading: the snapshots belong to
    // the previous one and would read as a flood of additions and removals.
    if (inFlight !== next || epoch !== sessionEpoch.peek()) return
    // Resolving an ask is another network read. Leave the baselines alone
    // until the document can finish the whole refresh.
    if (documentIsLeaving()) {
      enqueue('sse', feedSet)
      return
    }
    const seeds: ShellNotificationSeed[] = []
    if (board !== null) seeds.push(...differ.ingestBoard(board.posts, observedAt, board.countsReplies))
    if (tasks !== null) seeds.push(...differ.ingestTasks(tasks, observedAt))
    if (asks !== null) {
      const settled = differ.ingestOpenAsks(asks)
      const read = settled.slice(0, MAX_ASK_RESOLUTION_READS_PER_REFRESH)
      const resolutions = await Promise.all(read.map((row) => readAskResolution(row.keeper, row.askId)))
      if (inFlight !== next || epoch !== sessionEpoch.peek()) return
      read.forEach((row, index) => seeds.push(askSeed(row, resolutions[index] ?? null, observedAt)))
      for (const row of settled.slice(MAX_ASK_RESOLUTION_READS_PER_REFRESH)) {
        seeds.push(askSeed(row, null, observedAt))
      }
    }
    if (schedules !== null) seeds.push(...differ.ingestSchedules(schedules.rows, observedAt, schedules.complete))
    if (runtime !== null) seeds.push(...differ.ingestRuntimeAlerts(runtime, observedAt))
    const fresh = addShellNotifications(seeds)
    // A filtered-out row still needs its browser notification.
    for (const item of fresh) {
      if (!item.read) showPushNotification(item)
    }
  } catch {
    // A read that throws leaves every baseline as it was; the next refresh reads again.
  } finally {
    if (inFlight === next) {
      inFlight = null
      void readQueuedNotifications()
    }
  }
}

/** Forgets every baseline; the next accepted snapshot per feed primes again. */
export function resetNotificationEngine(opts?: { readonly preserveCurrentEpochQueue?: boolean }): void {
  if (!opts?.preserveCurrentEpochQueue || queued?.epoch !== sessionEpoch.peek()) queued = null
  differ.reset()
}
