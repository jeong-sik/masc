import { registerSlackOwner } from '../account/slack-links-wire'
import { html } from '../../lib/html'
import { type ReactElement, useCallback, useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { pushShellToast } from '../../shell/shell-state'
import {
  listSlackGuests,
  revokeSlackGuest,
  takeSlackGuestCode,
  type SlackGuestCode,
  type SlackGuestGrant,
  type SlackGuests,
} from './slack-guests-wire'
import { SLACK_GUEST_WORDS as words, slackGuestFailureWords } from './slack-guests-words'

export interface SlackGuestsCardProps {
  readonly keeperName: string
}

type Read =
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly words: string }
  | { readonly kind: 'loaded'; readonly guests: SlackGuests }

/** At most one change of the card is out at a time. */
type Busy =
  | { readonly kind: 'taking-code' }
  | { readonly kind: 'registering' }
  | { readonly kind: 'revoking'; readonly grantId: string }

/** An answer that a newer read or another session made moot: nothing to tell the person. */
function isMoot(error: ApiError): boolean {
  return error.kind === 'aborted' || error.kind === 'epoch_stale'
}

export function SlackGuestsCard({ keeperName }: SlackGuestsCardProps): ReactElement {
  const [read, setRead] = useState<Read>({ kind: 'loading' })
  const [busy, setBusy] = useState<Busy | null>(null)
  const [confirming, setConfirming] = useState<string | null>(null)
  const [code, setCode] = useState<SlackGuestCode | null>(null)
  const [banner, setBanner] = useState<string | null>(null)
  const mountedRef = useRef(true)
  const loadAbortRef = useRef<AbortController | null>(null)

  const reload = useCallback(async () => {
    loadAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setRead({ kind: 'loading' })
    setCode(null)
    setConfirming(null)
    const res = await listSlackGuests(keeperName, ctrl.signal)
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    if (res.ok) setRead({ kind: 'loaded', guests: res.value })
    else if (!isMoot(res.error)) setRead({ kind: 'failed', words: slackGuestFailureWords('read', res.error) })
  }, [keeperName])

  // The config tab keys this card by the Keeper, so another Keeper mounts a new card and reads again.
  useEffect(() => {
    mountedRef.current = true
    void reload()
    return () => {
      mountedRef.current = false
      loadAbortRef.current?.abort()
    }
  }, [reload])

  const takeCode = async () => {
    if (busy !== null) return
    const startEpoch = currentSessionEpoch()
    setCode(null)
    setBusy({ kind: 'taking-code' })
    setBanner(null)
    const res = await takeSlackGuestCode(keeperName)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(null)
    if (res.ok) setCode(res.value)
    else if (!isMoot(res.error)) setBanner(slackGuestFailureWords('code', res.error))
  }

  const guests = read.kind === 'loaded' ? read.guests : null
  const owner = guests?.owner
  const grants = guests && 'teamId' in guests.owner ? guests.grants : null

  const register = async () => {
    if (busy !== null) return
    const epoch = currentSessionEpoch()
    setBusy({ kind: 'registering' })
    setBanner(null)
    const res = await registerSlackOwner(keeperName)
    if (!mountedRef.current || !isEpochCurrent(epoch)) return
    setBusy(null)
    if (res.ok) window.location.assign(res.value)
    else if (!isMoot(res.error)) setBanner(slackGuestFailureWords('register', res.error))
  }

  const revoke = async (grantId: string) => {
    if (busy !== null) return
    const startEpoch = currentSessionEpoch()
    setBusy({ kind: 'revoking', grantId })
    setBanner(null)
    const res = await revokeSlackGuest(keeperName, grantId)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(null)
    setConfirming(null)
    if (res.ok) {
      pushShellToast(words.revoked, 'success')
      void reload()
      return
    }
    if (isMoot(res.error)) return
    setBanner(slackGuestFailureWords('revoke', res.error))
    if (res.error.kind === 'not_found') void reload()
  }

  const row = (grant: SlackGuestGrant) => {
    const revokingHere = busy?.kind === 'revoking' && busy.grantId === grant.grantId
    return html`
      <li key=${grant.grantId} className="ap-acct-row ap-acct-row--col" data-slack-guest-grant-id=${grant.grantId}>
        <div className="ap-acct-row-split">
          <div className="ap-acct-row-top">
            ${grant.displayName !== null && html`<strong className="kp-wrap-text" data-testid="slack-guest-name"><bdi>${grant.displayName}</bdi></strong>`}
            <span>${words.workspace} <code className="mono">${grant.teamId}</code></span>
            <span>${words.slackUser} <code className="mono">${grant.slackUserId}</code></span>
            ${grant.revocationPending && html`
              <span className="rack-wh-pill" data-tone="warn" title=${words.pendingHint} data-testid="slack-guest-pending">
                ${words.pending}
              </span>
            `}
          </div>
          ${confirming !== grant.grantId && html`
            <div className="ap-acct-actions">
              <button type="button" className="btn-ghost" data-action="revoke" disabled=${busy !== null}
                onClick=${() => setConfirming(grant.grantId)}>
                ${words.revoke}
              </button>
            </div>
          `}
        </div>
        ${confirming === grant.grantId && html`
          <div className="ap-inline-panel ap-inline-panel--err" data-testid="slack-guest-revoke-confirm">
            <span>${words.revokeWarning}</span>
            <div className="ap-acct-actions">
              <button type="button" className="btn-primary ap-danger-solid" data-action="confirm-revoke"
                disabled=${busy !== null} onClick=${() => { void revoke(grant.grantId) }}>
                ${revokingHere ? words.revoking : words.revokeConfirm}
              </button>
              <button type="button" className="btn-ghost" disabled=${busy !== null} onClick=${() => setConfirming(null)}>
                ${words.close}
              </button>
            </div>
          </div>
        `}
      </li>
    `
  }

  return html`
    <section className="kp-card" data-testid="keeper-slack-guests-card">
      <div className="kp-card-head">
        <h3>${grants ? `${words.title} (${grants.length})` : words.title}</h3>
        <button type="button" className="btn-ghost" data-action="reload" disabled=${busy !== null} onClick=${() => { void reload() }}>
          ${words.reload}
        </button>
      </div>
      <p className="kp-roster-sub kp-wrap-text">${words.lead}</p>

      ${owner?.state === 'another' && html`<p>이 앱은 이미 다른 관리자가 등록했습니다.</p>`}
      ${owner?.state === 'disconnected' && html`
        <p role="status">Slack 앱 연결을 확인할 수 없습니다. 앱을 다시 연결하고 새로 읽기를 눌러 주세요. 기존 손님의 접근 권한은 취소할 수 있습니다.</p>
      `}
      ${owner?.state === 'workspace_changed' && html`
        <p role="status">주인을 등록한 워크스페이스(${owner.teamId})에 설치한 앱을 연결해 주세요. 기존 손님의 접근 권한은 취소할 수 있습니다.</p>
      `}
      ${(owner?.state === 'unregistered' || owner?.state === 'suspended' || owner?.state === 'app_changed') && html`
        <div className="ap-inline-panel">
          <span>${owner.state === 'unregistered'
            ? '이 Keeper의 앱을 설치한 워크스페이스로 로그인하세요. 처음 인증을 마친 관리자의 Slack 계정이 주인으로 고정됩니다.'
            : owner.state === 'app_changed'
              ? '연결한 앱이 바뀌었습니다. 처음 등록한 Slack 계정으로 새 앱을 인증한 뒤 손님을 다시 초대해 주세요.'
              : '연결이 중단되었습니다. 처음 등록한 Slack 계정으로 다시 인증해 주세요.'}</span>
          <button type="button" className="btn-primary" data-action="register-owner"
            disabled=${busy !== null} onClick=${() => { void register() }}>
            ${busy?.kind === 'registering' ? 'Slack으로 이동 중…' : 'Slack으로 주인 인증'}
          </button>
        </div>
      `}
      ${owner?.state === 'active' && html`
      <div className="ap-inline-panel" data-testid="slack-guest-code-panel">
        <span>주인 <code className="mono">${owner.teamId} / ${owner.slackUserId}</code></span>
        <span className="kp-wrap-text">${words.codeLead}</span>
        <div className="ap-acct-actions">
          <button type="button" className="btn-primary" data-action="take-code" disabled=${busy !== null}
            onClick=${() => { void takeCode() }}>
            ${busy?.kind === 'taking-code' ? words.takingCode : code ? words.takeAnotherCode : words.takeCode}
          </button>
        </div>
        ${code && html`
          <div data-testid="slack-guest-code">
            <code className="mono">${code.code}</code>
            <p className="kp-roster-sub kp-wrap-text">${words.codeUntil(new Date(code.expiresAtMs).toLocaleString())}</p>
            <p className="kp-roster-sub kp-wrap-text">${words.codeWarning}</p>
          </div>
        `}
      </div>

      `}

      ${banner !== null && html`
        <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="slack-guest-banner">${banner}</div>
      `}
      ${read.kind === 'failed' && html`
        <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="slack-guest-read-failed">${read.words}</div>
      `}
      ${read.kind === 'loading' && html`<div className="kp-empty" role="status">${words.loading}</div>`}
      ${grants && (grants.length === 0
        ? html`<p className="kp-empty" data-testid="slack-guest-empty">${words.empty}</p>`
        : html`<ul className="ap-acct-list">${grants.map(row)}</ul>`)}
    </section>
  `
}
