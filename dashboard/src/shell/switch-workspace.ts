import { batch } from '@preact/signals-react'
import {
  authSession, bootstrapAuthSession, canAccessMemberWorkspace, currentSessionEpoch,
  isEpochCurrent, selectWorkspace, type WorkspaceTarget,
} from '../core/auth'
import { startObserverStream } from '../core/observer'
import { refreshShellNotifications } from './notifications/install'
import { refreshPendingHitl } from './shell-state'

export function startMemberWorkspace(): void {
  const epoch = currentSessionEpoch()
  void startObserverStream()
  void refreshPendingHitl()
  void refreshShellNotifications('mount')
  void import('../workspaces/runtime/addon-address')
    .then(({ readLaneAddons }) => {
      if (isEpochCurrent(epoch) && canAccessMemberWorkspace(authSession.peek())) {
        return readLaneAddons('mount')
      }
      return undefined
    })
    .catch(() => {})
}

/** Both workspace pickers leave the old role and token behind before
 * observers see the new address. A denied workspace can still switch back. */
export function switchWorkspace(target: WorkspaceTarget): void {
  const changed = batch(() => {
    if (!selectWorkspace(target.id)) return false
    authSession.value = { kind: 'probing' }
    return true
  })
  if (!changed) return
  const epoch = currentSessionEpoch()
  void bootstrapAuthSession().then(session => {
    if (isEpochCurrent(epoch) && canAccessMemberWorkspace(session)) startMemberWorkspace()
  })
}
