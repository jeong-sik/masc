/**
 * The workspace materials read, started ahead of the materials panel
 * (`workspace-materials-preload.ts`).
 *
 * The Goals and Tasks tabs select their first entry, and its detail shows the
 * materials panel (`work-materials.ts`). The panel's read needs no entry id,
 * so it starts with the tabs' lists: the Work workspace starts it when it
 * shows either tab, and a navigation to the Goals tab starts it with the
 * Goals reads. The panel joins it in `resourceCache` when it mounts.
 */

import { authSession, canAccessMemberWorkspace, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { observerConnected } from '../../core/observer'

// A stream that connects later would invalidate the read, and the panel would
// read the list again, so the read starts only while the stream is up.
function mayReadEarly(): boolean {
  return observerConnected.peek() && canAccessMemberWorkspace(authSession.peek())
}

export function preloadWorkspaceMaterials(): void {
  if (!mayReadEarly()) return
  const epoch = currentSessionEpoch()
  // The read module and its query document travel with the Goals and Tasks
  // tabs' code. Importing it here would make the Work workspace load them for
  // every tab, so it is loaded on demand. The read stands in for the one the
  // panel starts when it mounts, so it asks the cache the same way. A module
  // that fails to load is not reported here: the Goals and Tasks tab code
  // imports it too, and that code shows the failure when it loads.
  void import('../knowledge/artifact-observations').then(
    (module) => {
      if (isEpochCurrent(epoch) && mayReadEarly()) void module.readPublishedArtifactsList('mount')
    },
    () => {},
  )
}
