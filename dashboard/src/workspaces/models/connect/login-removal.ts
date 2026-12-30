/** Asks before a login that no account uses is removed, and says how that went. */

import { useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { html } from '../../../lib/html'
import { preventRepeatedEnter } from '../../../lib/keyboard'
import { say } from '../words'
import { Press, showWhole } from './connect-parts'
import type { Found } from './connections-read'
import { removeKeptLogin, type LoginRemovalGuard } from './kept-logins'

type Removal = { readonly kind: 'asks' | 'removing' | 'unheard' } | { readonly kind: 'failed'; readonly message: string }

/** A login that is removed cannot be had back, so it is asked once. */
export function LoginRemoval({ found, guard, onRemoved, onLook, onKeep }: {
  readonly found: Found
  readonly guard: LoginRemovalGuard
  readonly onRemoved: () => void
  /** What there is to connect may be another list now. */
  readonly onLook: () => void
  readonly onKeep: () => void
}) {
  const [removal, setRemoval] = useState<Removal>({ kind: 'asks' })
  const holder = useRef<HTMLDivElement>(null)
  const mountedRef = useRef(true)
  useEffect(() => {
    mountedRef.current = true
    showWhole(holder.current)
    return () => {
      mountedRef.current = false
    }
  }, [])
  if (found.way.kind !== 'kept_login' || !found.way.id.trim() || !found.service.trim()) return null
  const { id } = found.way
  const remove = async () => {
    if (removal.kind === 'unheard') return
    const finish = guard.begin(found.service, id)
    if (!finish) return
    const startEpoch = currentSessionEpoch()
    setRemoval({ kind: 'removing' })
    let handled = false
    try {
      const answer = await removeKeptLogin(found.service, id)
      handled = true
      if (!isEpochCurrent(startEpoch)) return
      finish(answer.kind === 'unheard')
      if (!mountedRef.current) {
        if (answer.kind !== 'failed') onLook()
        return
      }
      switch (answer.kind) {
        case 'removed':
          // The row goes with the login. The focus stays with the rows that are left.
          holder.current?.closest<HTMLElement>('.mdl-connect-list')?.focus({ preventScroll: true })
          onRemoved()
          onLook()
          return
        case 'in_use':
          setRemoval({ kind: 'failed', message: answer.message })
          onLook()
          return
        case 'unheard':
          // One that is gone takes its row along.
          setRemoval(answer)
          onLook()
          return
        case 'failed':
          setRemoval(answer)
      }
    } finally {
      if (!handled && isEpochCurrent(startEpoch)) {
        finish(true)
        if (mountedRef.current) setRemoval({ kind: 'unheard' })
        onLook()
      }
    }
  }
  const shared = guard.status(found.service, id)
  const removing = shared === 'removing' || removal.kind === 'removing'
  const unread = shared === 'needs_read' || removal.kind === 'unheard'
  return html`
    <div ref=${holder} className="mdl-ask" role="group" aria-label=${say('로그인 삭제', 'Remove the login')}>
      <p>${say(`이 컴퓨터에 남은 ${found.label} 로그인 폴더를 삭제합니다. 되돌릴 수 없고, 다시 쓰려면 새로 로그인해야 합니다.`, `Removes the ${found.label} login folder left on this computer. This cannot be undone: to use the login again, you sign in anew.`)}</p>
      <p className="mdl-hint">${say(
        '키체인 등 폴더 밖에 있는 인증 정보는 삭제하지 않습니다.',
        'Credentials outside this folder, including keychain entries, are untouched.',
      )}</p>
      ${removal.kind === 'failed' && html`<p className="ap-field-error" role="alert">${say('삭제하지 못했습니다.', 'Could not remove it.')} ${removal.message}</p>`}
      ${unread && html`<p className="mdl-hint" data-tone="rest" role="alert">${say(
        '폴더가 삭제됐는지 확인할 수 없습니다. 목록을 새로 읽어 확인하세요.',
        'Removal is unconfirmed. Check the refreshed list of login folders.',
      )}</p>`}
      <div className="mdl-form-acts">
        ${unread
          ? html`<${Press} onPress=${onLook}>${say('목록 새로고침', 'Refresh list')}<//>`
          : html`<${Press} isWaiting=${removing} waits=${say('삭제하는 중', 'Removing')} onKeyDown=${preventRepeatedEnter} onPress=${() => { void remove() }}>${say('삭제', 'Remove')}<//>`}
        <${Press} takesFocus=${true} isWaiting=${removing} onPress=${onKeep}>${unread ? say('닫기', 'Close') : say('그대로 두기', 'Keep it')}<//>
      </div>
    </div>
  `
}
