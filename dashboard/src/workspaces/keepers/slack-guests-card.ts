import { copyToClipboard } from '../../components/common/copyable-code'
import { registerSlackOwner, takeSlackOwnerCode, type SlackLinkCode } from '../account/slack-links-wire'
import { html } from '../../lib/html'
import { type ReactElement, useCallback, useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { pushShellToast } from '../../shell/shell-state'
import {
  listSlackGuests,
  revokeSlackGuest,
  takeSlackGuestCode,
  withdrawSlackInvitation,
  type SlackInvitation,
  type SlackGuestCode,
  type SlackGuestGrant,
  type SlackGuests,
} from './slack-guests-wire'
import { SLACK_GUEST_WORDS as words, slackGuestFailureWords, type SlackGuestAct } from './slack-guests-words'

export interface SlackGuestsCardProps {
  readonly keeperName: string
}

type Read =
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly words: string }
  | { readonly kind: 'loaded'; readonly guests: SlackGuests }

type Removal = { readonly kind: 'withdraw' | 'revoke'; readonly id: string }

/** At most one change of the card is out at a time. */
type Busy =
  | { readonly kind: 'taking-code' }
  | { readonly kind: 'taking-owner-code' }
  | { readonly kind: 'registering' }
  | Removal

/** An answer that a newer read or another session made moot: nothing to tell the person. */
function isMoot(error: ApiError): boolean {
  return error.kind === 'aborted' || error.kind === 'epoch_stale'
}

const invitationReference = (id: string) => html`
  <div className="kp-wrap-text">${words.invitationId} <span className="mono">${id}</span></div>
`

/** Only the issuing response contains the secret. The server controls redemption, so a browser with a skewed clock
 *  hides the code early or late and changes nothing else. */
function useCodeUntilItEnds<Code extends { readonly expiresAtMs: number }>() {
  const [code, setCode] = useState<Code | null>(null)
  useEffect(() => {
    if (!code) return
    const timer = setTimeout(() => setCode(null), Math.max(0, code.expiresAtMs - Date.now()))
    return () => clearTimeout(timer)
  }, [code])
  return [code, setCode] as const
}

export function SlackGuestsCard({ keeperName }: SlackGuestsCardProps): ReactElement {
  return html`<${OwnerPanel} key=${JSON.stringify([sessionEpoch.value, keeperName])} keeperName=${keeperName} />`
}

function OwnerPanel({ keeperName }: SlackGuestsCardProps): ReactElement {
  const [read, setRead] = useState<Read>({ kind: 'loading' })
  const [busy, setBusy] = useState<Busy | null>(null)
  const [confirming, setConfirming] = useState<Removal | null>(null)
  const [code, setCode] = useCodeUntilItEnds<SlackGuestCode>()
  const [ownerCode, setOwnerCode] = useCodeUntilItEnds<SlackLinkCode>()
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
    setOwnerCode(null)
    setConfirming(null)
    const res = await listSlackGuests(keeperName, ctrl.signal)
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    if (res.ok) setRead({ kind: 'loaded', guests: res.value })
    else if (!isMoot(res.error)) setRead({ kind: 'failed', words: slackGuestFailureWords('read', res.error) })
  }, [keeperName, setCode, setOwnerCode])

  useEffect(() => {
    mountedRef.current = true
    void reload()
    return () => {
      mountedRef.current = false
      loadAbortRef.current?.abort()
    }
  }, [reload])

  const mutationFailed = (action: Exclude<SlackGuestAct, 'read'>, error: ApiError) => {
    if (isMoot(error)) return
    const message = slackGuestFailureWords(action, error)
    if (error.kind === 'unauthorized') {
      setCode(null)
      setOwnerCode(null)
      setConfirming(null)
      setRead({ kind: 'failed', words: message })
      return
    }
    setBanner(message)
  }

  const takeCode = async () => {
    if (busy !== null) return
    const startEpoch = currentSessionEpoch()
    setCode(null)
    setConfirming(null)
    setBusy({ kind: 'taking-code' })
    setBanner(null)
    const res = await takeSlackGuestCode(keeperName)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(null)
    if (res.ok) {
      setCode(res.value)
      const invitation = res.value.invitation
      if (invitation) {
        setRead(current => {
          if (current.kind !== 'loaded') return current
          const older = current.guests.invitations.filter(i => i.invitationId !== invitation.invitationId)
          return { kind: 'loaded', guests: { ...current.guests, invitations: [invitation, ...older] } }
        })
      }
    } else {
      mutationFailed('code', res.error)
      if (res.error.kind === 'forbidden'
        || (res.error.kind === 'server' && res.error.code === 'slack_owner_installation_changed')) void reload()
    }
  }

  const copyCode = async (shown: SlackLinkCode, hide: () => void) => {
    if (shown.expiresAtMs <= Date.now()) {
      hide()
      return
    }
    const startEpoch = currentSessionEpoch()
    const copied = await copyToClipboard(shown.code)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    pushShellToast(copied ? words.copied : words.copyFailed, copied ? 'success' : 'warning')
  }

  const oneTimeCode = (shown: SlackLinkCode, hide: () => void, label: string, below: unknown) => html`
    <div>${label} <code className="mono">${shown.code}</code></div>
    <div className="ap-acct-actions">
      <button type="button" className="btn-ghost" data-action="copy-code" disabled=${busy !== null}
        onClick=${() => { void copyCode(shown, hide) }}>${words.copy}</button>
      <button type="button" className="btn-ghost" data-action="hide-code" onClick=${hide}>${words.hide}</button>
    </div>
    ${below}
  `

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
    else mutationFailed('register', res.error)
  }

  const takeOwnerCode = async () => {
    if (busy !== null) return
    const epoch = currentSessionEpoch()
    setOwnerCode(null)
    setBusy({ kind: 'taking-owner-code' })
    setBanner(null)
    const res = await takeSlackOwnerCode(keeperName)
    if (!mountedRef.current || !isEpochCurrent(epoch)) return
    setBusy(null)
    if (res.ok) setOwnerCode(res.value)
    else mutationFailed('owner-code', res.error)
  }

  const remove = async (target: Removal) => {
    if (busy !== null) return
    const startEpoch = currentSessionEpoch()
    setBusy(target)
    setBanner(null)
    const withdrawing = target.kind === 'withdraw'
    const res = withdrawing
      ? await withdrawSlackInvitation(keeperName, target.id)
      : await revokeSlackGuest(keeperName, target.id)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(null)
    setConfirming(null)
    if (res.ok) {
      pushShellToast(withdrawing ? words.withdrawn : words.revoked, 'success')
      void reload()
      return
    }
    mutationFailed(target.kind, res.error)
    if (res.error.kind === 'not_found' || res.error.kind === 'forbidden') void reload()
  }

  const removal = ({ kind, id }: Removal) => {
    const active = confirming?.kind === kind && confirming.id === id
    const changing = busy?.kind === kind && busy.id === id
    const withdrawing = kind === 'withdraw'
    const label = withdrawing ? words.withdrawConfirm : words.revokeConfirm
    const progress = withdrawing ? words.withdrawing : words.revoking
    return active
      ? html`
          <div className="ap-inline-panel ap-inline-panel--err" data-testid=${`slack-guest-${kind}-confirm`}>
            ${withdrawing && invitationReference(id)}
            <span>${withdrawing ? words.withdrawWarning : words.revokeWarning}</span>
            <div className="ap-acct-actions">
              <button type="button" className="btn-primary ap-danger-solid" data-action=${`confirm-${kind}`}
                disabled=${busy !== null} onClick=${() => { void remove({ kind, id }) }}>
                ${changing ? progress : label}
              </button>
              <button type="button" className="btn-ghost" disabled=${busy !== null} onClick=${() => setConfirming(null)}>
                ${words.close}
              </button>
            </div>
          </div>
        `
      : html`
          <div className="ap-acct-actions">
            <button type="button" className="btn-ghost" data-action=${kind} disabled=${busy !== null}
              onClick=${() => setConfirming({ kind, id })}>
              ${withdrawing ? words.withdraw : words.revoke}
            </button>
          </div>
        `
  }

  const row = (grant: SlackGuestGrant) => html`
    <li key=${grant.grantId} className="ap-acct-row ap-acct-row--col" data-slack-guest-grant-id=${grant.grantId}>
      <div className="ap-acct-row-split">
        <div className="ap-acct-row-top">
          <span>${words.workspace} <code className="mono">${grant.teamId}</code></span>
          <span>${words.slackUser} <code className="mono">${grant.slackUserId}</code></span>
          ${grant.revocationPending && html`
            <span className="rack-wh-pill" data-tone="warn" title=${words.pendingHint} data-testid="slack-guest-pending">
              ${words.pending}
            </span>
          `}
        </div>
        ${removal({ kind: 'revoke', id: grant.grantId })}
      </div>
    </li>
  `

  const invitationRow = ({ invitationId, issuedAtMs, expiresAtMs }: SlackInvitation) => html`
    <li key=${invitationId} className="ap-acct-row ap-acct-row--col" data-testid="slack-invitation">
      <div className="ap-acct-row-split">
        <div className="kp-wrap-text">
          ${code?.invitation?.invitationId === invitationId && html`<strong>${words.newest}</strong>`}
          ${invitationReference(invitationId)}
          <div>${words.issued} <time dateTime=${new Date(issuedAtMs).toISOString()}>${new Date(issuedAtMs).toLocaleString()}</time></div>
          <div>${words.expires} <time dateTime=${new Date(expiresAtMs).toISOString()}>${new Date(expiresAtMs).toLocaleString()}</time></div>
        </div>
        ${removal({ kind: 'withdraw', id: invitationId })}
      </div>
    </li>
  `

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
        <p role="status">Slack 앱 연결을 확인할 수 없습니다. 앱을 다시 연결하고 새로 읽기를 눌러 주세요. 기존 초대와 손님은 취소할 수 있습니다.</p>
      `}
      ${owner?.state === 'workspace_changed' && html`
        <p role="status">주인을 등록한 워크스페이스(${owner.teamId})에 설치한 앱을 연결해 주세요. 기존 초대와 손님은 취소할 수 있습니다.</p>
      `}
      ${(owner?.state === 'unregistered' || owner?.state === 'suspended' || owner?.state === 'app_changed') && html`
        <div className="ap-inline-panel">
          <span>${owner.state === 'unregistered'
            ? '이 Keeper의 앱을 설치한 워크스페이스로 로그인하세요. 처음 인증을 마친 관리자의 Slack 계정이 주인으로 고정됩니다.'
            : owner.state === 'app_changed'
              ? '연결한 앱이 바뀌었습니다. 처음 등록한 Slack 계정으로 새 앱을 인증한 뒤 손님을 다시 초대해 주세요.'
              : '연결이 중단되었습니다. 처음 등록한 Slack 계정으로 다시 인증해 주세요.'}</span>
          <span className="kp-wrap-text">${words.ownerCodeLead}</span>
          <div className="ap-acct-actions">
            <button type="button" className="btn-primary" data-action="register-owner"
              disabled=${busy !== null} onClick=${() => { void register() }}>
              ${busy?.kind === 'registering' ? 'Slack으로 이동 중…' : 'Slack으로 주인 인증'}
            </button>
            <button type="button" className="btn-ghost" data-action="take-owner-code"
              disabled=${busy !== null} onClick=${() => { void takeOwnerCode() }}>
              ${busy?.kind === 'taking-owner-code' ? words.takingOwnerCode : words.takeOwnerCode}
            </button>
          </div>
          ${ownerCode && html`
            <div className="kp-wrap-text" data-testid="slack-owner-code">
              ${oneTimeCode(ownerCode, () => setOwnerCode(null), words.ownerCode, html`
                <p className="kp-roster-sub kp-wrap-text">
                  ${words.ownerCodeUntil(new Date(ownerCode.expiresAtMs).toLocaleString())}
                </p>
                <p className="kp-roster-sub kp-wrap-text">${words.ownerCodeWarning}</p>
              `)}
            </div>
          `}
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
          <div className="kp-wrap-text" data-testid="slack-guest-code">
            ${oneTimeCode(code, () => setCode(null), words.code, html`
              ${code.invitation && invitationReference(code.invitation.invitationId)}
              <p className="kp-roster-sub kp-wrap-text">${words.codeUntil(new Date(code.expiresAtMs).toLocaleString())}</p>
              <p className="kp-roster-sub kp-wrap-text">${words.codeWarning}</p>
            `)}
          </div>
        `}
      </div>
      `}
      ${guests && guests.invitations.length > 0 && html`
        <h4>${words.invitations} (${guests.invitations.length})</h4>
        <ul className="ap-acct-list">${guests.invitations.map(invitationRow)}</ul>
        <h4>${owner?.state === 'active' ? words.activeGuests : '기존 손님'}</h4>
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
