/** Asks before a login that no account uses is removed, and says how that went. */

import { useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { html } from '../../../lib/html'
import { preventRepeatedEnter } from '../../../lib/keyboard'
import { say } from '../words'
import { Press, showWhole } from './connect-parts'
import type { Found } from './connections-read'
import { removeKeptLogin } from './kept-logins'

type Removal = { readonly kind: 'asks' | 'removing' | 'unheard' } | { readonly kind: 'failed'; readonly message: string }

/** A login that is removed cannot be had back, so it is asked once. */
export function LoginRemoval({ found, id, onRemoved, onLook, onKeep }: {
  readonly found: Found
  readonly id: string
  readonly onRemoved: () => void
  /** What there is to connect may be another list now. */
  readonly onLook: () => void
  readonly onKeep: () => void
}) {
  const [removal, setRemoval] = useState<Removal>({ kind: 'asks' })
  const holder = useRef<HTMLDivElement>(null)
  const mountedRef = useRef(true)
  const removingRef = useRef(false)
  useEffect(() => {
    mountedRef.current = true
    showWhole(holder.current)
    return () => {
      mountedRef.current = false
    }
  }, [])
  const remove = async () => {
    if (removingRef.current) return
    removingRef.current = true
    const startEpoch = currentSessionEpoch()
    setRemoval({ kind: 'removing' })
    let handled = false
    try {
      const answer = await removeKeptLogin(found.service, id)
      handled = true
      if (!isEpochCurrent(startEpoch)) return
      if (!mountedRef.current) {
        if (answer.kind === 'removed' || answer.kind === 'not_there') onLook()
        return
      }
      switch (answer.kind) {
        case 'removed':
        case 'not_there':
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
      removingRef.current = false
      if (!handled && mountedRef.current && isEpochCurrent(startEpoch)) setRemoval({ kind: 'unheard' })
    }
  }
  const removing = removal.kind === 'removing'
  return html`
    <div ref=${holder} className="mdl-ask" role="group" aria-label=${say('로그인 삭제', 'Remove the login')}>
      <p>${say(`이 컴퓨터에 남은 ${found.label} 로그인 폴더를 삭제합니다. 되돌릴 수 없고, 다시 쓰려면 새로 로그인해야 합니다.`, `Removes the ${found.label} login folder left on this computer. This cannot be undone: to use the login again, you sign in anew.`)}</p>
      ${found.service === 'claude-code' && html`<p className="mdl-hint">${say(
        '폴더만 삭제합니다. Claude Code가 키체인에 넣은 토큰은 남습니다.',
        'Only its folder goes. The token Claude Code put into the keychain stays.',
      )}</p>`}
      ${removal.kind === 'failed' && html`<p className="ap-field-error" role="alert">${say('삭제하지 못했습니다.', 'Could not remove it.')} ${removal.message}</p>`}
      ${removal.kind === 'unheard' && html`<p className="mdl-hint" data-tone="rest" role="alert">${say(
        '서버의 응답을 받지 못해 삭제했는지 모릅니다. 한 번 더 누르세요.',
        'No answer came, so it is not known whether it was removed. Press once more.',
      )}</p>`}
      <div className="mdl-form-acts">
        <${Press} isWaiting=${removing} waits=${say('삭제하는 중', 'Removing')} onKeyDown=${preventRepeatedEnter} onPress=${() => { void remove() }}>${say('삭제', 'Remove')}<//>
        <${Press} takesFocus=${true} isWaiting=${removing} onPress=${onKeep}>${say('그대로 두기', 'Keep it')}<//>
      </div>
    </div>
  `
}
