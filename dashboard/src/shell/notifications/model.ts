/**
 * Shell notification model — the event kinds the top bar surfaces.
 *
 * A notification is a *view* over data the dashboard already reads (Board feed,
 * Tasks list, Keeper asks, approvals, schedule projection, the operator's
 * runtime alerts). It stores only what the shell needs to show the event: a
 * stable id for de-duplication, the kind, display text, when it happened and
 * where a click lands. The feeds stay the source of truth; nothing here is
 * written back to them.
 */

import type { BilingualCopy } from '../../lib/copy'
import type { WaitSource } from './wait-notice'

export type ShellNotificationKind = 'board' | 'task' | 'ask' | 'approval' | 'schedule' | 'runtime'

export const SHELL_NOTIFICATION_KINDS: readonly ShellNotificationKind[] = [
  'board', 'task', 'ask', 'approval', 'schedule', 'runtime',
]

export const SHELL_NOTIFICATION_KIND_LABELS: Readonly<Record<ShellNotificationKind, BilingualCopy>> = {
  board: { ko: 'Board', en: 'Board' },
  task: { ko: 'Task', en: 'Tasks' },
  ask: { ko: '질문', en: 'Questions' },
  approval: { ko: '승인', en: 'Approvals' },
  schedule: { ko: '예약', en: 'Schedules' },
  runtime: { ko: '런타임', en: 'Runtime' },
}

/** One event before the store assigns its read state. */
export interface ShellNotificationSeed {
  /** Stable across refreshes; re-observing the same event must not add a row. */
  readonly id: string
  readonly kind: ShellNotificationKind
  /** Keeper and installation questions share one filter but have different readers. */
  readonly waitSource?: WaitSource
  /** Keep the person's words as given. Only the dashboard's own words vary. */
  readonly title: string | BilingualCopy
  readonly body: string | BilingualCopy
  /** Epoch milliseconds. The source's own timestamp when it has one. */
  readonly at: number
  /** In-app path a click opens; null when there is nothing more precise than a list. */
  readonly href: string | null
}

export interface ShellNotification extends ShellNotificationSeed {
  readonly title: string
  readonly body: string
  readonly read: boolean
}

/** Keeps display text on one line and bounded. */
export function clipNotificationText(value: string, max = 140): string {
  const flat = value.replace(/\s+/g, ' ').trim()
  return flat.length > max ? `${flat.slice(0, max - 1)}…` : flat
}

/** `HH:MM` in the viewer's zone; the panel lists one day at most. */
export function formatNotificationClock(epochMs: number): string {
  const d = new Date(epochMs)
  if (!Number.isFinite(d.getTime())) return '--:--'
  const hh = String(d.getHours()).padStart(2, '0')
  const mm = String(d.getMinutes()).padStart(2, '0')
  return `${hh}:${mm}`
}

/** Pill text: the count itself while it still reads as a count. */
export function formatNotificationBadge(unread: number): string {
  return unread > 99 ? '99+' : String(unread)
}
