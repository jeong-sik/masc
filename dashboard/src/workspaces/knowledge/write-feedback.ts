/** Board and Wiki can finish a write after the reader has changed tabs. */
import { effect } from '@preact/signals-react'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import { routeAddress, type ResolvedRoute } from '../../routes/router'
import { dismissShellToast, pushShellToast, shellToasts, type ShellToastTone } from '../../shell/shell-state'

type WriteTarget = Pick<ResolvedRoute, 'path' | 'query'> & { readonly label: string }

export function tellWriteResult(epoch: number, message: string, tone: ShellToastTone, target?: WriteTarget) {
  if (!isEpochCurrent(epoch)) return
  const id = pushShellToast(message, tone, undefined, target && {
    label: target.label,
    // Leave the current draft open. A link reads the target without repeating the write.
    run: () => {
      if (isEpochCurrent(epoch)) window.open(`#${routeAddress(target)}`, '_blank', 'noopener,noreferrer')
    },
  })
  // Focus can keep a toast on screen beyond the session that received it.
  effect(function () {
    const visible = shellToasts.value.some(toast => toast.id === id)
    if (visible && sessionEpoch.value === epoch) return
    this.dispose()
    if (visible) dismissShellToast(id)
  })
}
