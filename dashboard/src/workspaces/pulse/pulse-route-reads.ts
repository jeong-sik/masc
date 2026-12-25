/**
 * The Pulse tab's reads, started by the navigation that opens the tab.
 *
 * The tab starts the same three when it mounts: the Pulse bundle, the Keeper
 * roster that its Quotas line reads through `useRunningTurns`, and the
 * verification loop of the page's time window. Started here they go out with
 * the tab's code, not after it, and the tab's own reads find them: a read that
 * is still out is joined, and a value within its TTL is used again
 * (`resourceCache`). A read that failed or found nothing is sent again when the
 * tab mounts. A change notice that invalidates a topic in between starts that
 * topic's reads again.
 */

import { authSession, canAccessMemberWorkspace } from '../../core/auth'
import { timeWindow } from '../../core/time-window'
import { loadKeeperRoster } from '../keepers/keeper-roster-read'
import { loadPulseBundle } from './pulse-data'
import { refreshTaskLoop } from './pulse-task-loop-reads'

// A preloaded tab can mount before the navigation's import resolves. Its
// effects then own all three reads, even when a fast error or empty answer
// has already left the cache eligible for a retry.
let mountedTabs = 0

export function ownPulseTabReads(): () => void {
  mountedTabs += 1
  return () => { mountedTabs -= 1 }
}

export function preloadPulseTabReads(): void {
  // The session may have lost member access, without a new epoch, while the
  // module was on its way: the tab would then read nothing either.
  if (mountedTabs > 0 || !canAccessMemberWorkspace(authSession.peek())) return
  void loadPulseBundle('route')
  void loadKeeperRoster('route')
  void refreshTaskLoop(timeWindow.peek(), 'route')
}
