import { copyToClipboard } from '../../components/common/copyable-code'
import { registerSlackOwner, takeSlackOwnerCode, type SlackLinkCode } from '../account/slack-links-wire'
import { html } from '../../lib/html'
import { type ReactElement, useCallback, useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { followReads } from '../../core/observer-notice'
import type { ApiError } from '../../core/transport'
import { patchbayPath } from '../../routes/paths'
import { pushShellToast } from '../../shell/shell-state'
import {
  listSlackGuests,
  revokeSlackGuest,
  takeSlackGuestCode,
  withdrawSlackInvitation,
  type SlackFormerGuest,
  type SlackInvitation,
  type SlackGuestCode,
  type SlackGuestGrant,
  type SlackGuests,
} from './slack-guests-wire'
import { slackGuestStatus } from './slack-guests-status'
import { SLACK_GUEST_WORDS as words, slackGuestFailureWords, guestChangeFailure, type SlackGuestAct } from './slack-guests-words'

export interface SlackGuestsCardProps {
  readonly keeperName: string
}

type Read =
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly words: string }
  | { readonly kind: 'loaded'; readonly guests: SlackGuests }

type Removal = { readonly kind: 'withdraw' | 'revoke'; readonly id: string }
type Change = Exclude<SlackGuestAct, 'read'>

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

// A list never contains the secret. Only a still-pending reference from the
// issuing response may keep it visible through an unrelated connector notice.
function stillPending(guests: SlackGuests, code: SlackGuestCode | null): boolean {
  const ref = code?.invitation
  return guests.owner.state === 'active' && !!ref && ref.expiresAtMs > Date.now()
    && guests.invitations.some(invitation => invitation.invitationId === ref.invitationId
      && invitation.issuedAtMs === ref.issuedAtMs && invitation.expiresAtMs === ref.expiresAtMs)
}

export function SlackGuestsCard({ keeperName }: SlackGuestsCardProps): ReactElement {
  return html`<${OwnerPanel} key=${JSON.stringify([sessionEpoch.value, keeperName])} keeperName=${keeperName} />`
}

function OwnerPanel({ keeperName }: SlackGuestsCardProps): ReactElement {
  const [read, setRead] = useState<Read>({ kind: 'loading' })
  const [busy, setBusy] = useState<Busy | null>(null)
  const [confirming, setConfirming] = useState<Removal | null>(null)
  const [code, setCode] = useState<SlackGuestCode | null>(null)
  const [ownerCode, setOwnerCode] = useState<SlackLinkCode | null>(null)
  const [banner, setBanner] = useState<{ action: Change; message: string } | null>(null)
  const mountedRef = useRef(true)
  const loadAbortRef = useRef<AbortController | null>(null)
  const write = useRef<'idle' | 'writing' | 'refresh-after-write'>('idle')
  const guests = read.kind === 'loaded' ? read.guests : null

  const reload = useCallback(async (mode: 'replace' | 'refresh' = 'replace') => {
    if (write.current !== 'idle') {
      write.current = 'refresh-after-write'
      return
    }
    loadAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    if (mode === 'replace') {
      setRead({ kind: 'loading' })
      setCode(null)
      setOwnerCode(null)
      setConfirming(null)
    }
    const res = await listSlackGuests(keeperName, ctrl.signal)
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    loadAbortRef.current = null
    if (res.ok) {
      setRead({ kind: 'loaded', guests: res.value })
      if (res.value.owner.state === 'active' || res.value.owner.state === 'another') {
        setOwnerCode(null)
        setBanner(current => current?.action === 'register' || current?.action === 'owner-code' ? null : current)
      }
      setCode(current => stillPending(res.value, current) ? current : null)
      setConfirming(current => {
        if (!current) return null
        const present = current.kind === 'withdraw'
          ? res.value.invitations.some(i => i.invitationId === current.id)
          : [...res.value.grants, ...res.value.formerGuests].some(g => g.grantId === current.id)
        return present ? current : null
      })
    } else if (!isMoot(res.error)) {
      setCode(null)
      setOwnerCode(null)
      setConfirming(null)
      if (res.error.kind === 'forbidden') setBanner(null)
      setRead({ kind: 'failed', words: slackGuestFailureWords('read', res.error) })
    }
  }, [keeperName])

  useEffect(() => {
    mountedRef.current = true
    let queued = false
    const stop = followReads(['gate_connectors', 'patchbay'], () => {
      if (queued) return
      queued = true
      queueMicrotask(() => {
        if (!queued) return
        queued = false
        void reload('refresh')
      })
    })
    void reload()
    return () => {
      stop()
      queued = false
      mountedRef.current = false
      loadAbortRef.current?.abort()
    }
  }, [reload])

  // The server ends the owner code by its own clock. This only hides it.
  useEffect(() => {
    if (!ownerCode) return
    const timer = setTimeout(() => setOwnerCode(null), Math.max(0, ownerCode.expiresAtMs - Date.now()))
    return () => clearTimeout(timer)
  }, [ownerCode])

  // A hidden code still has a pending invitation. Retire both at the first
  // deadline, including all deadlines crossed while this tab was suspended.
  useEffect(() => {
    if (!guests) return
    const next = guests.invitations.reduce((at, item) => Math.min(at, item.expiresAtMs), code?.expiresAtMs ?? Infinity)
    if (!Number.isFinite(next)) return
    const timer = setTimeout(() => {
      const now = Math.max(next, Date.now())
      setCode(current => current && current.expiresAtMs > now ? current : null)
      setConfirming(current => current?.kind === 'withdraw'
        && guests.invitations.some(i => i.invitationId === current.id && i.expiresAtMs <= now) ? null : current)
      setRead(current => {
        if (current.kind !== 'loaded') return current
        const invitations = current.guests.invitations.filter(i => i.expiresAtMs > now)
        return { kind: 'loaded', guests: { ...current.guests, invitations } }
      })
    }, Math.max(0, next - Date.now()))
    return () => clearTimeout(timer)
  }, [code, guests])

  // A notification can precede the HTTP response to our own write. Discard
  // reads begun before it and reconcile once after the write has settled.
  const beginWrite = (operation: Busy) => {
    if (write.current !== 'idle') return false
    write.current = loadAbortRef.current ? 'refresh-after-write' : 'writing'
    loadAbortRef.current?.abort()
    loadAbortRef.current = null
    setBusy(operation)
    setBanner(null)
    return true
  }
  const finishWrite = (after: 'reload' | 'if-changed' | 'stop') => {
    const refresh = write.current === 'refresh-after-write'
    write.current = 'idle'
    setBusy(null)
    if (after === 'reload') void reload()
    else if (refresh && after === 'if-changed') void reload('refresh')
  }

  const mutationFailed = (action: Change, error: ApiError) => {
    if (isMoot(error)) return finishWrite('stop')
    const { message, reload: stale } = guestChangeFailure(action, error)
    if (error.kind === 'unauthorized') {
      finishWrite('stop')
      setCode(null)
      setOwnerCode(null)
      setConfirming(null)
      setRead({ kind: 'failed', words: message })
      return
    }
    setBanner({ action, message })
    finishWrite(stale ? 'reload' : 'if-changed')
  }

  const takeCode = async () => {
    if (!beginWrite({ kind: 'taking-code' })) return
    const startEpoch = currentSessionEpoch()
    setCode(null)
    setConfirming(null)
    const res = await takeSlackGuestCode(keeperName)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (res.ok) {
      setCode(res.value)
      const invitation = res.value.invitation
      setRead(current => {
        if (current.kind !== 'loaded') return current
        const older = current.guests.invitations.filter(i => i.invitationId !== invitation.invitationId)
        return { kind: 'loaded', guests: { ...current.guests, invitations: [invitation, ...older] } }
      })
      finishWrite('if-changed')
    } else mutationFailed('code', res.error)
  }

  const copyCode = async (shown: SlackLinkCode, hide: () => void, text = shown.code, done: string = words.copied) => {
    if (shown.expiresAtMs <= Date.now()) {
      hide()
      return
    }
    const startEpoch = currentSessionEpoch()
    const copied = await copyToClipboard(text)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    pushShellToast(copied ? done : words.copyFailed, copied ? 'success' : 'warning')
  }

  const copyInvitation = (shown: SlackGuestCode) => copyCode(shown, () => setCode(null),
    words.invitationText(keeperName, shown.code, new Date(shown.expiresAtMs).toLocaleString()), words.invitationCopied)

  const oneTimeCode = (
    shown: SlackLinkCode, hide: () => void, label: string, below: unknown, first: unknown = null,
  ) => html`
    <div>${label} <code className="mono">${shown.code}</code></div>
    <div className="ap-acct-actions">
      ${first}
      <button type="button" className="btn-ghost" data-action="copy-code" disabled=${busy !== null}
        onClick=${() => { void copyCode(shown, hide) }}>${words.copy}</button>
      <button type="button" className="btn-ghost" data-action="hide-code" onClick=${hide}>${words.hide}</button>
    </div>
    ${below}
  `

  const owner = guests?.owner
  const grants = guests && 'teamId' in guests.owner ? guests.grants : null

  const register = async () => {
    if (!beginWrite({ kind: 'registering' })) return
    const epoch = currentSessionEpoch()
    const res = await registerSlackOwner(keeperName)
    if (!mountedRef.current || !isEpochCurrent(epoch)) return
    if (res.ok) {
      finishWrite('stop')
      window.location.assign(res.value)
    } else mutationFailed('register', res.error)
  }

  const takeOwnerCode = async () => {
    if (!beginWrite({ kind: 'taking-owner-code' })) return
    const epoch = currentSessionEpoch()
    setOwnerCode(null)
    const res = await takeSlackOwnerCode(keeperName)
    if (!mountedRef.current || !isEpochCurrent(epoch)) return
    if (res.ok) {
      setOwnerCode(res.value)
      finishWrite('if-changed')
    } else mutationFailed('owner-code', res.error)
  }

  const remove = async (target: Removal) => {
    if (!beginWrite(target)) return
    const startEpoch = currentSessionEpoch()
    const withdrawing = target.kind === 'withdraw'
    const res = withdrawing
      ? await withdrawSlackInvitation(keeperName, target.id)
      : await revokeSlackGuest(keeperName, target.id)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setConfirming(null)
    if (res.ok) {
      pushShellToast(withdrawing ? words.withdrawn : words.revoked, 'success')
      finishWrite('reload')
      return
    }
    mutationFailed(target.kind, res.error)
  }

  const removal = ({ kind, id }: Removal, open: string = kind === 'withdraw' ? words.withdraw : words.revoke) => {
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
              ${open}
            </button>
          </div>
        `
  }

  const row = (grant: SlackGuestGrant) => html`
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
        ${removal({ kind: 'revoke', id: grant.grantId })}
      </div>
    </li>
  `

  const formerRow = ({ grantId, teamId, slackUserId }: SlackFormerGuest) => html`
    <li key=${grantId} className="ap-acct-row ap-acct-row--col" data-testid="slack-former-guest">
      <div className="ap-acct-row-split">
        <div className="ap-acct-row-top">
          <span>${words.workspace} <code className="mono">${teamId}</code></span>
          <span>${words.slackUser} <code className="mono">${slackUserId}</code></span>
          <span className="rack-wh-pill" data-tone="warn">${words.formerPill}</span>
        </div>
        ${removal({ kind: 'revoke', id: grantId }, words.formerRemove)}
      </div>
    </li>
  `

  const invitationRow = ({ invitationId, issuedAtMs, expiresAtMs }: SlackInvitation) => html`
    <li key=${invitationId} className="ap-acct-row ap-acct-row--col" data-testid="slack-invitation">
      <div className="ap-acct-row-split">
        <div className="kp-wrap-text">
          ${code?.invitation.invitationId === invitationId && html`<strong>${words.newest}</strong>`}
          ${invitationReference(invitationId)}
          <div>${words.issued} <time dateTime=${new Date(issuedAtMs).toISOString()}>${new Date(issuedAtMs).toLocaleString()}</time></div>
          <div>${words.expires} <time dateTime=${new Date(expiresAtMs).toISOString()}>${new Date(expiresAtMs).toLocaleString()}</time></div>
        </div>
        ${removal({ kind: 'withdraw', id: invitationId })}
      </div>
    </li>
  `

  const status = guests ? slackGuestStatus(guests) : null

  return html`
    <section className="kp-card" data-testid="keeper-slack-guests-card">
      <div className="kp-card-head">
        <h3>${grants ? `${words.title} (${grants.length})` : words.title}</h3>
        <button type="button" className="btn-ghost" data-action="reload" disabled=${busy !== null} onClick=${() => { void reload() }}>
          ${words.reload}
        </button>
      </div>
      <p className="kp-roster-sub kp-wrap-text">${words.lead}</p>
      ${status && html`
        <div className="ap-inline-panel ap-inline-panel--col"
          role="status" data-testid="slack-guest-status" data-tone=${status.tone}>
          <div className="kp-wrap-text"><span className="rack-wh-pill" data-tone=${status.tone}>${words.nowTitle}</span> ${status.now}</div>
          ${status.next !== null && html`
            <div className="kp-wrap-text"><strong>${words.nextTitle}</strong> ${status.next}</div>
          `}
        </div>
      `}

      ${banner !== null && html`
        <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="slack-guest-banner">${banner.message}</div>
      `}

      ${(owner?.state === 'unregistered' || owner?.state === 'suspended' || owner?.state === 'app_changed') && html`
        <div className="ap-inline-panel ap-inline-panel--col">
          <span>${owner.state === 'unregistered'
            ? '처음 등록한 MASC 계정과 Slack 계정이 이 Keeper의 주인으로 고정됩니다.'
            : owner.state === 'app_changed'
              ? '연결한 앱이 바뀌었습니다. 처음 등록한 Slack 계정으로 새 앱에 다시 등록한 뒤 손님을 다시 초대해 주세요.'
              : '주인 연결과 관리 권한을 확인한 뒤 처음 등록한 Slack 계정으로 다시 등록해 주세요.'}</span>
          <span className="kp-wrap-text">${words.ownerCodeLead}</span>
          <div className="ap-acct-actions">
            <button type="button" className="btn-primary" data-action="take-owner-code"
              disabled=${busy !== null} onClick=${() => { void takeOwnerCode() }}>
              ${busy?.kind === 'taking-owner-code' ? words.takingOwnerCode : ownerCode ? words.takeAnotherCode : words.takeOwnerCode}
            </button>
            <button type="button" className="btn-ghost" data-action="register-owner"
              disabled=${busy !== null} onClick=${() => { void register() }}>
              ${busy?.kind === 'registering' ? 'Slack으로 이동 중…' : 'Slack으로 주인 인증'}
            </button>
          </div>
          ${ownerCode && html`
            <div className="kp-wrap-text" data-testid="slack-owner-code">
              ${oneTimeCode(ownerCode, () => setOwnerCode(null), words.ownerCode, html`
                <ol>${words.ownerCodeSteps.map(step => html`<li key=${step}>${step}</li>`)}</ol>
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
      <div className="ap-inline-panel ap-inline-panel--col" data-testid="slack-guest-code-panel">
        <span>주인 <code className="mono">${owner.teamId} / ${owner.slackUserId}</code></span>
        <span className="kp-wrap-text">${words.codeLead}</span>
        <span className="kp-wrap-text">${words.personalRules}</span>
        <div className="ap-acct-actions">
          <a className="btn-ghost btn-sm" href=${`#${patchbayPath()}`} target="_blank" rel="noopener noreferrer">
            ${words.reviewTools}
          </a>
          <button type="button" className="btn-primary" data-action="take-code" disabled=${busy !== null}
            onClick=${() => { void takeCode() }}>
            ${busy?.kind === 'taking-code' ? words.takingCode : code ? words.takeAnotherCode : words.takeCode}
          </button>
        </div>
        ${code && html`
          <div className="kp-wrap-text" data-testid="slack-guest-code">
            ${oneTimeCode(code, () => setCode(null), words.code, html`
              ${invitationReference(code.invitation.invitationId)}
              <p className="kp-roster-sub kp-wrap-text">${words.invitationLead}</p>
              <p className="kp-roster-sub kp-wrap-text">${words.codeUntil(new Date(code.expiresAtMs).toLocaleString())}</p>
              <p className="kp-roster-sub kp-wrap-text">${words.codeWarning}</p>
            `, html`
              <button type="button" className="btn-primary" data-action="copy-invitation" disabled=${busy !== null}
                onClick=${() => { void copyInvitation(code) }}>${words.copyInvitation}</button>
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

      ${read.kind === 'failed' && html`
        <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="slack-guest-read-failed">${read.words}</div>
      `}
      ${read.kind === 'loading' && html`<div className="kp-empty" role="status">${words.loading}</div>`}
      ${grants && (grants.length === 0
        ? html`<p className="kp-empty" data-testid="slack-guest-empty">${words.empty}</p>`
        : html`<ul className="ap-acct-list">${grants.map(row)}</ul>`)}
      ${guests && guests.formerGuests.length > 0 && html`
        <h4>${words.formerGuests} (${guests.formerGuests.length})</h4>
        <p className="kp-roster-sub kp-wrap-text">${words.formerHint}</p>
        <ul className="ap-acct-list">${guests.formerGuests.map(formerRow)}</ul>
      `}
    </section>
  `
}
