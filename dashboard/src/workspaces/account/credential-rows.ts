/**
 * How a list draws a session, a token or another credential: when it was last used and by which program, how long it
 * lasts, and the button that ends it. Account → 프로필 · 화면, 액세스 토큰 and 로그인과 토큰 share it.
 */

import { html } from '../../lib/html'
import type { ReactElement } from 'react'
import { ShortId } from '../../components/common/short-id'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { pushShellToast } from '../../shell/shell-state'
import './account-ux.css'
import { classifyOutboxApiError } from '../../core/mutation-outbox'
import { endedAlready, type SessionRecord, type StandingStatus } from './credentials-wire'
import type { CredentialUse, PatRecord } from './wire'
import { END_WORDS, formatUtcTime, lastUseWords, patStatusWords, standingStatusWords } from './words'

function lifetimeWords(began: '로그인' | '발급', issuedAtMs: number, expiresAtMs: number | null): string {
  const end = expiresAtMs === null ? '만료 없음' : `만료 ${formatUtcTime(expiresAtMs)}`
  return `${began} ${formatUtcTime(issuedAtMs)} · ${end}`
}

function LastUse({ lastUse, recordedSinceMs }: {
  readonly lastUse: CredentialUse | null
  readonly recordedSinceMs: number | null
}): ReactElement {
  const client = lastUse?.client
  return html`
    <div className="ap-last-use ap-muted mono">
      <span>${lastUseWords(lastUse, recordedSinceMs)}</span>
      ${client && html`<span className="ap-last-use-client" title=${client}>${client}</span>`}
    </div>
  `
}

export function EndButton({ ending, disabled, onEnd }: {
  /** The end of this row is out. */
  readonly ending: boolean
  readonly disabled: boolean
  readonly onEnd: () => void
}): ReactElement {
  return html`
    <button type="button" className="btn-ghost" data-action="end" disabled=${disabled} onClick=${onEnd}>
      ${ending ? '끝내는 중…' : '끝내기'}
    </button>
  `
}

/**
 * The second click before an Admin ends what is somebody's: nothing brings it back. `question` says whose it is and which
 * one, because the row above says only what it is. It stands in the list, under that row.
 */
export function ConfirmEnd({ question, client, onConfirm, onCancel }: {
  readonly question: string
  /** The program that used it last. */
  readonly client: string | null
  readonly onConfirm: () => void
  readonly onCancel: () => void
}): ReactElement {
  return html`
    <li className="ap-inline-panel ap-inline-panel--err" data-testid="confirm-end">
      <div className="ap-credential">
        <span role="alert">${question}</span>
        ${client && html`
          <div className="ap-last-use mono"><span className="ap-last-use-client" title=${client}>${client}</span></div>
        `}
      </div>
      <div className="ap-acct-actions">
        <button type="button" className="btn-primary ap-danger-solid" data-action="confirm-end" onClick=${onConfirm}>
          끝내기 확인
        </button>
        <button type="button" className="btn-ghost" data-action="cancel-end" onClick=${onCancel}>취소</button>
      </div>
    </li>
  `
}

/** One session. The browser that draws the list has no button: 로그아웃 ends that one. */
export function SessionRow({ session, recordedSinceMs, ending, disabled, onEnd }: {
  readonly session: SessionRecord
  readonly recordedSinceMs: number | null
  readonly ending: boolean
  readonly disabled: boolean
  readonly onEnd: () => void
}): ReactElement {
  const status = standingStatusWords(session.status)
  return html`
    <li className="ap-acct-row" data-session-id=${session.id}>
      <div className="ap-credential">
        ${(session.current || status !== null) && html`
          <div className="ap-acct-row-top">
            ${session.current && html`<span className="ap-badge ap-badge--ok">지금 이 브라우저</span>`}
            ${status !== null && html`<span className="ap-badge ap-badge--warn">${status}</span>`}
          </div>
        `}
        <${LastUse} lastUse=${session.lastUse} recordedSinceMs=${recordedSinceMs} />
        <div className="ap-muted mono">${lifetimeWords('로그인', session.issuedAtMs, session.expiresAtMs)}</div>
      </div>
      ${!session.current && html`<${EndButton} ending=${ending} disabled=${disabled} onEnd=${onEnd} />`}
    </li>
  `
}

function patStatusTone(status: PatRecord['status']): 'ok' | 'warn' | 'err' | 'muted' {
  switch (status) {
    case 'open': return 'ok'
    case 'revocation_pending': return 'warn'
    case 'revoked': return 'err'
    case 'expired':
    case 'unknown':
    case 'unrecognised': return 'muted'
  }
}

/** What a row says of a token. The row puts its button beside it. */
export function PatFacts({ pat, recordedSinceMs }: {
  readonly pat: PatRecord
  readonly recordedSinceMs: number | null
}): ReactElement {
  return html`
    <div className="ap-credential">
      ${pat.name === null ? html`<span className="ap-muted">이름 없음</span>` : html`<strong>${pat.name}</strong>`}
      <div className="ap-muted mono">
        effect: ${pat.scope.effects === 'all' ? '전체' : pat.scope.effects.join(', ')}
      </div>
      <${LastUse} lastUse=${pat.lastUse} recordedSinceMs=${recordedSinceMs} />
      <div className="ap-acct-row-top">
        <span className="ap-muted mono">${lifetimeWords('발급', pat.issuedAtMs, pat.expiresAtMs)}</span>
        <span className=${`ap-badge ap-badge--${patStatusTone(pat.status)}`}>${patStatusWords(pat.status)}</span>
        <${ShortId} value=${pat.id} what="토큰 ID" />
      </div>
    </div>
  `
}

/** A credential that this dashboard shows and does not end. */
export function OtherCredentialRow({ id, holder, issuedAtMs, expiresAtMs, status, lastUse, recordedSinceMs }: {
  readonly id: string
  /** The service or the guest that it was made for. */
  readonly holder: string
  readonly issuedAtMs: number
  readonly expiresAtMs: number | null
  readonly status: StandingStatus
  readonly lastUse: CredentialUse | null
  readonly recordedSinceMs: number | null
}): ReactElement {
  const words = standingStatusWords(status)
  return html`
    <li className="ap-acct-row" data-credential-id=${id}>
      <div className="ap-credential">
        <strong>${holder}</strong>
        <${LastUse} lastUse=${lastUse} recordedSinceMs=${recordedSinceMs} />
        <div className="ap-acct-row-top">
          <span className="ap-muted mono">${lifetimeWords('발급', issuedAtMs, expiresAtMs)}</span>
          ${words !== null && html`<span className="ap-badge ap-badge--warn">${words}</span>`}
          <${ShortId} value=${id} what="자격 증명 ID" />
        </div>
      </div>
    </li>
  `
}

/**
 * Only an end confirmed by the route or by a prior record is conclusive.
 * Keep the feedback separate from the fresh list of what still stands.
 */
export function tellEnd(what: keyof typeof END_WORDS, id: string, res: Result<null, ApiError>, whose?: string): string | null {
  const words = END_WORDS[what]
  const named = whose === undefined ? '' : ` (${whose})`
  if (res.ok) pushShellToast(`${words.done}${named}`, 'success')
  else if (what !== 'guest' && endedAlready(res.error, what, id)) pushShellToast(`${words.already}${named}`, 'info')
  else if (res.error.status === 404 || res.error.status === 409 || classifyOutboxApiError(res.error) === 'reconciling') {
    const detail = res.error.kind === 'server' ? ' ' + res.error.message : ''
    return `종료 결과를 확인하지 못했습니다${named}. 최신 목록을 확인하세요.${detail}`
  } else return `${words.failed}${named}: ${res.error.message}`
  return null
}
