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

/** Inline 2-click confirmation before ending another person's session or token. */
export function ConfirmEndPanel({ message, ending, disabled, onConfirm, onCancel }: {
  readonly message: string
  readonly ending: boolean
  readonly disabled: boolean
  readonly onConfirm: () => void
  readonly onCancel: () => void
}): ReactElement {
  return html`
    <div className="ap-inline-panel ap-inline-panel--err" data-confirm-end="true">
      <span>${message}</span>
      <div className="ap-acct-actions">
        <button
          type="button"
          className="btn-primary ap-danger-solid"
          data-action="confirm-end"
          disabled=${disabled}
          onClick=${onConfirm}
        >
          ${ending ? '끝내는 중…' : '끝내기 확인'}
        </button>
        <button
          type="button"
          className="btn-ghost"
          data-action="cancel-end"
          disabled=${disabled}
          onClick=${onCancel}
        >
          취소
        </button>
      </div>
    </div>
  `
}

/** One session. The browser that draws the list has no button: 로그아웃 ends that one. */
export function SessionRow({ session, recordedSinceMs, ending, disabled, onEnd, confirm = null }: {
  readonly session: SessionRecord
  readonly recordedSinceMs: number | null
  readonly ending: boolean
  readonly disabled: boolean
  readonly onEnd: () => void
  readonly confirm?: ReactElement | null
}): ReactElement {
  const status = standingStatusWords(session.status)
  const facts = html`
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
  `
  const action = !session.current && html`<${EndButton} ending=${ending} disabled=${disabled} onEnd=${onEnd} />`
  if (confirm === null) {
    return html`
      <li className="ap-acct-row" data-session-id=${session.id}>
        ${facts}
        ${action}
      </li>
    `
  }
  return html`
    <li className="ap-acct-row ap-acct-row--col" data-session-id=${session.id}>
      <div className="ap-acct-row-split">
        ${facts}
        ${action}
      </div>
      ${confirm}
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
 * Tells what came of the end of one session or token. Answers what went wrong, or null when it is gone and the list is
 * to be read again. One that had ended already is gone as the person asked: that is news, not a failure.
 */
export function tellEnd(
  what: keyof typeof END_WORDS,
  res: Result<null, ApiError>,
  subject?: string,
): string | null {
  const words = END_WORDS[what]
  if (!res.ok && !endedAlready(res.error)) return `${words.failed}: ${res.error.message}`
  const prefix = subject ? `${subject}: ` : ''
  if (res.ok) pushShellToast(`${prefix}${words.done}`, 'success')
  else pushShellToast(`${prefix}${words.already}`, 'info')
  return null
}
