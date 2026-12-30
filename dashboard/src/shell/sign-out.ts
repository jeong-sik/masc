import { computed, signal } from '@preact/signals-react'
import { authSession, isEpochCurrent, recheckAfterLogout, sessionEpoch } from '../core/auth'
import { postLogout } from '../workspaces/account/wire'
import { pushShellToast } from './shell-state'

const pending = signal<number | null>(null)
export const signingOut = computed(() => pending.value === sessionEpoch.value)

/** A profile, menu and saved command can all be open at once. Send
 * once for their session and announce only a confirmed sign-out. */
export async function signOut(epoch: number, onSignedOut?: () => void): Promise<void> {
  if (!isEpochCurrent(epoch) || authSession.peek().kind !== 'signed_in' || pending.peek() === epoch) return
  pending.value = epoch
  try {
    const result = await postLogout()
    if (!isEpochCurrent(epoch)) return
    if (!result.ok && result.error.kind !== 'unauthorized') {
      pushShellToast(`로그아웃 실패: ${result.error.message}`, 'error')
      return
    }
    const checked = await recheckAfterLogout(epoch)
    if (!checked || authSession.peek() !== checked) return
    if (checked.kind !== 'signed_out') {
      if (checked.kind === 'signed_in' || checked.kind === 'unavailable') {
        pushShellToast('로그아웃을 확인하지 못했습니다. 계정 상태를 다시 확인해 주세요.', 'warning')
      }
      return
    }
    pushShellToast('로그아웃되었습니다.', 'info')
    onSignedOut?.()
  } finally {
    if (pending.peek() === epoch) pending.value = null
  }
}
