import { batch } from '@preact/signals-react'
import {
  authSession, bootstrapAuthSession, canAccessMemberWorkspace, currentSessionEpoch,
  isEpochCurrent, selectWorkspace, type WorkspaceTarget,
} from '../core/auth'
import { startObserverStream } from '../core/observer'
import { pushShellToast } from './shell-state'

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
  pushShellToast(`작업 공간 전환 · ${target.label}`, 'info')
  void bootstrapAuthSession().then(session => {
    if (isEpochCurrent(epoch) && canAccessMemberWorkspace(session)) void startObserverStream()
  })
}
