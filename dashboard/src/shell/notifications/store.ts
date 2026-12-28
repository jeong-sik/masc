/**
 * In-memory store for shell notifications.
 *
 * Like the shell's incident list, it lives for the page session and is cleared
 * with the shell state: nothing here outlives a reload or crosses a workspace
 * or account change. Rows are de-duplicated by id, capped, and newest first.
 */

import { computed, signal, untracked, type ReadonlySignal } from '@preact/signals-react'
import { currentUiLang, type UiLang } from '../../lib/copy'
import type { ShellNotification, ShellNotificationKind, ShellNotificationSeed } from './model'
import type { WaitSource } from './wait-notice'

export const MAX_SHELL_NOTIFICATIONS = 100

type StoredNotification = ShellNotificationSeed & { readonly read: boolean }
const items = signal<readonly StoredNotification[]>([])

function present(rows: readonly StoredNotification[], lang: UiLang): readonly ShellNotification[] {
  return rows.map(item => ({
    ...item,
    title: typeof item.title === 'string' ? item.title : item.title[lang],
    body: typeof item.body === 'string' ? item.body : item.body[lang],
  }))
}

export const shellNotifications: ReadonlySignal<readonly ShellNotification[]> = computed(
  () => present(items.value, currentUiLang()),
)

export const unreadNotificationCount = computed<number>(
  () => items.value.filter((item) => !item.read).length,
)

type Listed = (kind: ShellNotificationKind) => boolean
let listed: Listed | null = null

/** The mounted panel owns the filter. Opening the overlay alone displays no rows. */
export function observeNotificationPanel(shows: Listed): () => void {
  listed = shows
  return () => {
    if (listed === shows) listed = null
  }
}

/**
 * Adds events that are new to the store and returns exactly those. Re-observing
 * an event (same id) adds nothing.
 */
export function addShellNotifications(seeds: readonly ShellNotificationSeed[]): readonly ShellNotification[] {
  if (seeds.length === 0) return []
  const known = new Set<string>()
  for (const item of items.peek()) known.add(item.id)
  const fresh = new Map<string, StoredNotification>()
  for (const seed of seeds) {
    if (known.has(seed.id) || fresh.has(seed.id)) continue
    fresh.set(seed.id, { ...seed, read: false })
  }
  if (fresh.size === 0) return []
  const merged = [...items.peek(), ...fresh.values()]
  // Event time, not arrival: a late read of an older event lists where it happened.
  merged.sort((a, b) => b.at - a.at || (a.id < b.id ? -1 : 1))
  // An arrival older than the retained page cannot have been seen there.
  items.value = merged.slice(0, MAX_SHELL_NOTIFICATIONS).map(item => {
    if (!fresh.has(item.id) || listed === null || !listed(item.kind)) return item
    const read = { ...item, read: true }
    fresh.set(item.id, read)
    return read
  })
  // Only the panel follows language changes. Deliver once, without making
  // the language a dependency of the effects that watch the Inbox lists.
  return present([...fresh.values()], untracked(currentUiLang))
}

export function markShellNotificationRead(id: string): void {
  const cur = items.peek()
  if (!cur.some((item) => item.id === id && !item.read)) return
  items.value = cur.map((item) => (item.id === id ? { ...item, read: true } : item))
}

/** A shared route identifies the question, not which wait was clicked. */
export function markWaitDisplayRead(path: string, pageNoticeId: string): void {
  const row = items.peek().find(item => item.href === path && item.wait?.pageNoticeId === pageNoticeId)
  if (row !== undefined) markShellNotificationRead(row.id)
}

export function markAllShellNotificationsRead(): void {
  const cur = items.peek()
  if (!cur.some((item) => !item.read)) return
  items.value = cur.map((item) => (item.read ? item : { ...item, read: true }))
}

export function clearWaitNotifications(source: WaitSource): void {
  const current = items.peek()
  if (current.some(item => item.wait?.source === source)) {
    items.value = current.filter(item => item.wait?.source !== source)
  }
}

export function clearShellNotifications(kind?: ShellNotificationKind): void {
  const current = items.peek()
  if (current.length === 0) return
  items.value = kind ? current.filter(item => item.kind !== kind) : []
}
