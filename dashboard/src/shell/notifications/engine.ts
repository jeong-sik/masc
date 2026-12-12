/**
 * The notification engine: reads the four feeds and diffs them.
 *
 * Loaded on first use rather than with the shell, so the Board, Tasks and
 * schedule decoders it needs stay out of the shell's first-load chunk.
 *
 * Refreshes are re-reads. Observer (SSE) topics only *trigger* a re-read sooner
 * (see `install.ts`); the periodic re-read is what guarantees an event is seen
 * when the stream is quiet or down. One differ keeps the baselines, so the
 * first read after the page opens (or after a session change) only primes them.
 */

import { authSession, canAccessMemberWorkspace, sessionEpoch } from '../../core/auth'
import type { FetchReason } from '../../core/resource-cache'
import { NotificationDiffer, askSeed } from './diff'
import {
  readAskResolution, readBoardFeed, readOpenAsksFeed, readSchedulesFeed, readTasksFeed,
} from './feed'
import type { ShellNotificationSeed } from './model'
import { showPushNotification } from './push'
import { addShellNotifications } from './store'

/** Resolutions cost one read each; past this the row says only that the ask left. */
export const MAX_ASK_RESOLUTION_READS_PER_REFRESH = 5

const differ = new NotificationDiffer()
let inFlight = false

export async function refreshNotifications(reason: FetchReason): Promise<void> {
  if (inFlight || !canAccessMemberWorkspace(authSession.peek())) return
  inFlight = true
  const epoch = sessionEpoch.peek()
  try {
    const observedAt = Date.now()
    const [board, tasks, asks, schedules] = await Promise.all([
      readBoardFeed(reason),
      readTasksFeed(reason),
      readOpenAsksFeed(reason),
      readSchedulesFeed(reason),
    ])
    // The session or workspace changed while reading: the snapshots belong to
    // the previous one and would read as a flood of additions and removals.
    if (epoch !== sessionEpoch.peek()) return
    const seeds: ShellNotificationSeed[] = []
    if (board !== null) seeds.push(...differ.ingestBoard(board, observedAt))
    if (tasks !== null) seeds.push(...differ.ingestTasks(tasks, observedAt))
    if (asks !== null) {
      const settled = differ.ingestOpenAsks(asks)
      const read = settled.slice(0, MAX_ASK_RESOLUTION_READS_PER_REFRESH)
      const resolutions = await Promise.all(read.map((row) => readAskResolution(row.keeper, row.askId)))
      if (epoch !== sessionEpoch.peek()) return
      read.forEach((row, index) => seeds.push(askSeed(row, resolutions[index] ?? null, observedAt)))
      for (const row of settled.slice(MAX_ASK_RESOLUTION_READS_PER_REFRESH)) {
        seeds.push(askSeed(row, null, observedAt))
      }
    }
    if (schedules !== null) seeds.push(...differ.ingestSchedules(schedules.rows, observedAt, schedules.complete))
    const fresh = addShellNotifications(seeds)
    // A push is for what arrived unseen; an event that landed while the panel
    // was on screen was already seen there.
    for (const item of fresh) {
      if (!item.read) showPushNotification(item)
    }
  } catch {
    // A read that throws leaves every baseline as it was; the next refresh reads again.
  } finally {
    inFlight = false
  }
}

/** Forgets every baseline; the next accepted snapshot per feed primes again. */
export function resetNotificationEngine(): void {
  differ.reset()
}
