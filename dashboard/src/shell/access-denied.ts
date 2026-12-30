import { useRef, useState } from 'react'
import { bootstrapAuthSession, signOutDeniedSession } from '../core/auth'
import { html } from '../lib/html'

/** The account screen and deep links both need a way out of a valid
 * browser login refused by whoami. Keep the requested route on retry. */
export function AccessDenied() {
  const busy = useRef(false)
  const [pending, setPending] = useState(false)
  const [message, setMessage] = useState('')

  async function act(action: 'recheck' | 'logout') {
    if (busy.current) return
    busy.current = true
    setPending(true)
    setMessage('')
    try {
      if (action === 'logout') {
        if (!await signOutDeniedSession()) setMessage('로그아웃을 확인하지 못했습니다. 현재 계정을 다시 확인해 주세요.')
      } else {
        const session = await bootstrapAuthSession()
        if (session.kind === 'access_denied') setMessage('다시 확인했지만 아직 대시보드를 열 수 없습니다.')
      }
    } finally {
      busy.current = false
      setPending(false)
    }
  }

  return html`<section className="ap-gate" data-testid="route-gate-access-denied">
    <div className="ap-card">
      <h1 className="ap-card-title">이 계정으로 대시보드를 열 수 없습니다</h1>
      <p className="ap-muted">작업 공간 읽기 요청이 거부되었습니다. 운영자에게 계정 역할과 권한 묶음에
        상태 읽기 권한이 있는지 확인해 달라고 요청하세요.</p>
      <div className="ap-placeholder-actions">
        <button type="button" className="btn-primary" disabled=${pending}
          onClick=${() => { void act('recheck') }}>권한 다시 확인</button>
        <button type="button" className="btn-ghost" disabled=${pending}
          onClick=${() => { void act('logout') }}>로그아웃</button>
      </div>
      <p role="status" className="ap-muted">${pending ? '확인 중…' : message}</p>
    </div>
  </section>`
}
