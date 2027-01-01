/**
 * Account → 프로필 · 화면: where the person is signed in, and the end of each place.
 *
 * Every signed-in person has this card, a Player too. The browser that draws it is one of the rows, and 로그아웃 on the
 * card above ends that one.
 */

import { html } from '../../lib/html'
import { type ReactElement, useCallback, useEffect, useState } from 'react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { useUnnamedReads } from '../../core/followed-reads'
import type { ApiError } from '../../core/transport'
import { useLatestRead, useOneWrite } from '../../lib/use-request'
import { pushShellToast } from '../../shell/shell-state'
import { SessionRow, tellEnd } from './credential-rows'
import {
  endOtherSessions,
  endSession,
  listSessions,
  sessionsEndedBefore,
  type SessionsList,
} from './credentials-wire'
import { unreadWords } from './words'

type End = 'others' | `session:${string}`

function othersFailedWords(error: ApiError): string {
  const ended = sessionsEndedBefore(error)
  if (ended === null) return '다른 곳의 로그아웃 결과를 확인하지 못했습니다. 최신 로그인 목록을 확인하세요.'
  return ended === 0
    ? `다른 곳에서 로그아웃하지 못했습니다: ${error.message}`
    : `${ended}곳에서 로그아웃한 뒤 멈췄습니다: ${error.message}`
}

export function SessionsPanel(): ReactElement {
  // The newest list that could be read, and why the read after it could not be. Null until there is one.
  const [shown, setShown] = useState<SessionsList | null>(null)
  const [unread, setUnread] = useState<ApiError | null>(null)
  const [confirming, setConfirming] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  const { loading, run: read } = useLatestRead()
  const { running, run: write } = useOneWrite<End>()

  const reload = useCallback(() => read(async (signal, wanted) => {
    const res = await listSessions(signal)
    if (!wanted()) return
    if (res.ok) setShown(res.value)
    setUnread(res.ok ? null : res.error)
  }), [read])

  useEffect(() => { void reload() }, [reload])
  useUnnamedReads(() => { void reload() })

  const end = (id: string) => write(`session:${id}`, async (wanted) => {
    if (unread || loading) return
    setConfirming(false)
    const res = await endSession(id)
    if (!wanted()) return
    setProblem(tellEnd('session', id, res))
    await reload()
  })

  const endOthers = () => write('others', async (wanted) => {
    if (unread || loading) return
    const res = await endOtherSessions()
    if (!wanted()) return
    setConfirming(false)
    setProblem(res.ok ? null : othersFailedWords(res.error))
    if (res.ok) pushShellToast(`다른 ${res.value}곳에서 로그아웃했습니다.`, 'success')
    // A request that failed may have ended some of them.
    await reload()
  })

  const elsewhere = shown?.sessions.some((session) => !session.current) ?? false

  return html`
    <section className="ap-card" data-testid="account-sessions-panel">
      <header className="ap-card-head">
        <h2 className="ap-card-title">${shown ? `로그인한 곳 (${shown.sessions.length})` : '로그인한 곳'}</h2>
        <div className="ap-acct-actions">
          ${elsewhere && html`
            <button
              type="button"
              className="btn-ghost"
              data-action="open-end-others"
              disabled=${running !== null || unread !== null || loading}
              onClick=${() => setConfirming((open) => !open)}
            >
              다른 곳 모두 로그아웃
            </button>
          `}
          <${RefreshButton}
            targetLabel="로그인한 곳"
            reading=${loading}
            onRefresh=${() => { setProblem(null); return reload() }}
          />
        </div>
      </header>

      ${elsewhere && confirming && html`
        <div className="ap-inline-panel ap-inline-panel--err">
          <span role="alert">지금 이 브라우저만 남기고 다른 곳에서 모두 로그아웃합니다. 토큰은 그대로 남습니다.</span>
          <div className="ap-acct-actions">
            <button
              type="button"
              className="btn-primary ap-danger-solid"
              data-action="confirm-end-others"
              disabled=${running !== null || unread !== null || loading}
              onClick=${() => { void endOthers() }}
            >
              ${running === 'others' ? '로그아웃하는 중…' : '다른 곳 모두 로그아웃 확인'}
            </button>
            <button type="button" className="btn-ghost" disabled=${running !== null} onClick=${() => setConfirming(false)}>
              취소
            </button>
          </div>
        </div>
      `}

      ${problem !== null && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${problem}</div>`}
      ${shown === null && unread === null && html`<p className="ap-muted">로그인한 곳을 불러오는 중…</p>`}
      ${unread !== null && html`
        <div className="ap-inline-alert ap-inline-alert--err" role="alert">
          ${unreadWords('로그인한 곳', unread, shown !== null)}
        </div>
      `}
      ${shown && html`
        <ul className="ap-acct-list">
          ${shown.sessions.map((session) => html`
            <${SessionRow}
              key=${session.id}
              session=${session}
              recordedSinceMs=${shown.recordedSinceMs}
              ending=${running === `session:${session.id}`}
              disabled=${running !== null || unread !== null || loading}
              onEnd=${() => { void end(session.id) }}
            />
          `)}
        </ul>
      `}
    </section>
  `
}
