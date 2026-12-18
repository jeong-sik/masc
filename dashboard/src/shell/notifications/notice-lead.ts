/**
 * Which dashboard tab of this browser tells the waits (RFC
 * a-wait-reaches-the-operator-with-the-dashboard-closed, section 3.6). Every
 * tab reads the same lists; if each told what it saw begin, N tabs would
 * sound N times. The tabs of one workspace queue for one Web Lock and the tab
 * holding it tells; when it closes, the next in the queue takes over.
 *
 * A workspace behind a path prefix is another server with waits of its own,
 * so the lock is named by where the workspace's requests go. A browser
 * without Web Locks (an insecure origin) lets every tab tell.
 */

import { activeWorkspaceId, resolveWorkspaceUrl, workspaceTargets } from '../../core/auth'

const LEAD_LOCK_PREFIX = 'masc.wait-notices:'
/** Resolved against the active workspace, this names its server. */
const WORKSPACE_ROOT = '/'

type Lead =
  /** Nothing queues for the lock (no Web Locks, or the lead is not followed). */
  | { readonly kind: 'every_tab' }
  | { readonly kind: 'queued'; readonly lock: string }
  | { readonly kind: 'holding'; readonly lock: string }

let lead: Lead = { kind: 'every_tab' }

function leadLock(): string {
  return LEAD_LOCK_PREFIX + resolveWorkspaceUrl(WORKSPACE_ROOT)
}

function lockManager(): LockManager | null {
  const locks = (globalThis.navigator as { locks?: LockManager | null } | undefined)?.locks
  return locks ?? null
}

/** True in the tab that tells the waits of the workspace it shows now. */
export function leadsWaitNotices(): boolean {
  switch (lead.kind) {
    case 'every_tab':
      return true
    case 'queued':
      return false
    case 'holding':
      return lead.lock === leadLock()
  }
}

/**
 * Queues this tab for the lead of the workspace it shows, and queues again
 * when the workspace changes. Returns the way to let the lead go.
 */
export function leadWaitNotices(): () => void {
  const locks = lockManager()
  if (locks === null) return () => {}
  let letGo: (() => void) | null = null

  const follow = (): void => {
    const lock = leadLock()
    if (lead.kind !== 'every_tab' && lead.lock === lock) return
    letGo?.()
    const queue = new AbortController()
    let release = (): void => {}
    const released = new Promise<void>((resolve) => {
      release = resolve
    })
    lead = { kind: 'queued', lock }
    locks
      .request(lock, { signal: queue.signal }, async () => {
        // Granted as it was let go: the lock is released at once.
        if (lead.kind === 'queued' && lead.lock === lock) lead = { kind: 'holding', lock }
        await released
      })
      // Aborted while queued: this tab moved to another workspace or closed.
      .catch(() => undefined)
    letGo = () => {
      queue.abort()
      release()
    }
  }

  const stopWorkspace = activeWorkspaceId.subscribe(follow)
  const stopTargets = workspaceTargets.subscribe(follow)
  return () => {
    stopWorkspace()
    stopTargets()
    letGo?.()
    letGo = null
    lead = { kind: 'every_tab' }
  }
}
