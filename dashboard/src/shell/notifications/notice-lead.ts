/**
 * Which dashboard tab of this browser tells the waits (RFC
 * a-wait-reaches-the-operator-with-the-dashboard-closed, section 3.6). Every
 * tab reads the same lists; if each told what it saw begin, N tabs would
 * sound N times. The tabs of one workspace queue for one Web Lock and the tab
 * holding it tells; when it closes, the next in the queue takes over.
 *
 * A workspace behind a path prefix is another server with waits of its own,
 * so the lock is named by where the workspace's requests go. A tab whose
 * session reads no waits (signed out, another account signed in elsewhere)
 * lets the lock go. A browser without Web Locks (an insecure origin) lets
 * every tab tell.
 */

import { activeWorkspaceId, authSession, canAccessMemberWorkspace, resolveWorkspaceUrl, workspaceTargets } from '../../core/auth'

const LEAD_LOCK_PREFIX = 'masc.wait-notices:'
/** Resolved against the active workspace, this names its server. */
const WORKSPACE_ROOT = '/'

type Lead =
  /** Nothing queues for the lock: no Web Locks, the lead is not followed, or
   *  the lock could not be asked for. */
  | { readonly kind: 'every_tab' }
  /** This tab reads no waits now. */
  | { readonly kind: 'none' }
  /** `request` tells one queueing apart from the next for the same lock. */
  | { readonly kind: 'queued'; readonly lock: string; readonly request: symbol }
  | { readonly kind: 'holding'; readonly lock: string; readonly request: symbol }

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
    case 'none':
    case 'queued':
      return false
    case 'holding':
      return lead.lock === leadLock()
  }
}

/**
 * Queues this tab for the lead of the workspace it shows while its session
 * reads waits, and queues again when the workspace changes. Returns the way
 * to let the lead go.
 */
export function leadWaitNotices(): () => void {
  const locks = lockManager()
  if (locks === null) return () => {}
  let letGo: (() => void) | null = null

  const follow = (): void => {
    const lock = canAccessMemberWorkspace(authSession.peek()) ? leadLock() : null
    if ((lead.kind === 'queued' || lead.kind === 'holding') && lead.lock === lock) return
    letGo?.()
    letGo = null
    if (lock === null) {
      lead = { kind: 'none' }
      return
    }
    const request = Symbol(lock)
    const queue = new AbortController()
    let release = (): void => {}
    const released = new Promise<void>((resolve) => {
      release = resolve
    })
    lead = { kind: 'queued', lock, request }
    locks
      .request(lock, { signal: queue.signal }, async () => {
        // A grant for a queueing this tab already let go is released at once.
        if (lead.kind === 'queued' && lead.request === request) lead = { kind: 'holding', lock, request }
        await released
      })
      .catch(() => {
        // Aborted: let go above. Refused otherwise: no tab can hold the
        // lock, so this one tells rather than none.
        if (!queue.signal.aborted && lead.kind === 'queued' && lead.request === request) lead = { kind: 'every_tab' }
      })
    letGo = () => {
      queue.abort()
      release()
    }
  }

  const stops = [authSession.subscribe(follow), activeWorkspaceId.subscribe(follow), workspaceTargets.subscribe(follow)]
  return () => {
    for (const stop of stops) stop()
    letGo?.()
    letGo = null
    lead = { kind: 'every_tab' }
  }
}
