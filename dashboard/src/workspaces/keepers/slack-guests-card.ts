import { copyToClipboard } from '../../components/common/copyable-code'
import { registerSlackOwner, takeSlackOwnerCode, type SlackLinkCode } from '../account/slack-links-wire'
import { html } from '../../lib/html'
import { type ReactElement, useCallback, useEffect, useRef, useState } from 'react'
import { authSession, canAccessAdmin, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { followReads } from '../../core/observer-notice'
import type { ApiError } from '../../core/transport'
import { formatDuration } from '../../lib/format-time'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import { approvalRuleLabel } from '../../lib/patchbay-approval-labels'
import { patchbayPath, ROUTE, settingsConnectorsPath } from '../../routes/paths'
import { keeperTabAddress, navigate, type ResolvedRoute } from '../../routes/router'
import { hitlSourceStatus, pendingApprovals, pendingGateApprovals, pushShellToast } from '../../shell/shell-state'
import { chatApprovalsOf } from './keeper-chat-approvals'
import { canAccessKeeperPrivateContent, canAdminOperatorKeeper, isPersonKeeper, keeperOwnershipKey } from './keeper-access'
import type { KeeperOwnership } from './types'
import {
  listSlackGuests,
  readSlackProfiles,
  revokeSlackGuest,
  takeSlackGuestCode,
  withdrawSlackInvitation,
  type SlackFormerGuest,
  type SlackInvitation,
  type SlackGuestCode,
  type SlackGuestGrant,
  type SlackGuestPath,
  type SlackGuests,
  type SlackProfiles,
} from './slack-guests-wire'
import '../../styles/features/account-surface.css'
import '../../styles/features/addon-rack.css'
import './slack-guests-card.css'
import { heldGuestStatus, slackGuestStatus } from './slack-guests-status'
import { SLACK_GUEST_WORDS as words, slackGuestFailureWords, guestChangeFailure, type SlackGuestAct } from './slack-guests-words'
import { isMoot } from '../../core/transport'

export interface SlackGuestsCardProps {
  readonly keeperName: string
  readonly route: ResolvedRoute
  readonly ownership?: KeeperOwnership
  /** The Keeper is known to have no Slack bot, so nobody can be registered yet. */
  readonly noBot?: boolean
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

const invitationReference = (id: string) => html`
  <div className="kp-wrap-text">${words.invitationId} <span className="mono">${id}</span></div>
`

interface SlackAccount {
  /** Null for a member of the channel list, who is named by the user ID alone. */
  readonly teamId: string | null
  readonly slackUserId: string
}

const guestDay = new Intl.DateTimeFormat('ko-KR', { year: '2-digit', month: 'numeric', day: 'numeric' })

/** Every Slack account the owner reads on the card. */
function accountsOf({ owner, grants, formerGuests, guestPath }: SlackGuests): readonly SlackAccount[] {
  if (owner.state !== 'active') return []
  const members = guestPath?.state === 'open' ? guestPath.mentionList?.members ?? [] : []
  return [owner, ...grants, ...formerGuests, ...members.map(slackUserId => ({ teamId: null, slackUserId }))]
}

/**
 * Who Slack says the accounts on the card are. The card shows their IDs until Slack answers. It asks again when the
 * accounts change or the reader reloads, not on each notice. `null` until the first answer, `undefined` when none came.
 */
function useSlackProfiles(keeperName: string, guests: SlackGuests | null): SlackProfiles | null | undefined {
  const [profiles, setProfiles] = useState<SlackProfiles | null | undefined>(null)
  /** Null while the list is read again, which keeps the names. */
  const ids = guests && [...new Set(accountsOf(guests).map(entry => entry.slackUserId))].sort().join(',')
  useEffect(() => {
    if (ids === null) return
    if (ids === '') {
      setProfiles(null)
      return
    }
    const ctrl = new AbortController()
    void readSlackProfiles(keeperName, ctrl.signal).then(res => {
      if (ctrl.signal.aborted) return
      if (res.ok) setProfiles(res.value)
      else if (!isMoot(res.error)) setProfiles(undefined)
    })
    return () => ctrl.abort()
  }, [keeperName, ids])
  // Without the registered app there is nobody to ask, and what an app said before is not its answer.
  return ids === '' ? null : profiles
}

/** Its own component, so that the clock redraws this line and not the card. */
function HeldFor({ since }: { readonly since: number }) {
  useNowSecondsTicker()
  return html`<p className="kp-wrap-text">${words.heldFor(formatDuration(Math.max(0, nowSecondsSignal.value - since)))}</p>`
}

/** The page's own id when there is one: a person's Keeper is addressed by it and by its roster. */
function keeperAddress(keeperName: string, { workspace, entityId, query }: ResolvedRoute, tab: 'chat' | 'memory'): string {
  return keeperTabAddress(workspace === 'keepers' && entityId ? entityId : keeperName, query, tab)
}

/** What a guest's request meets between the Keeper and the answer. */
function GuestChecks({ path }: { readonly path: Extract<SlackGuestPath, { readonly state: 'open' }> }) {
  const { asks, reviewed } = path
  const approval = asks === null
    ? { tone: 'warn', pill: words.asksUnread, hint: words.asksUnreadHint }
    : asks.length === 0
      ? { tone: undefined, pill: words.asksNone, hint: words.asksNoneHint }
      : { tone: undefined, pill: words.asksSome, hint: words.asksSomeHint(asks.map(approvalRuleLabel).join(', ')) }
  const review = reviewed
    ? { tone: 'ok', pill: words.reviewOn, hint: words.reviewOnHint }
    : { tone: undefined, pill: words.reviewOff, hint: words.reviewOffHint }
  return html`
    <section>
      <h4>${words.checks}</h4>
      <dl className="sg-checks">
        ${[{ key: 'asks', name: words.asks, ...approval }, { key: 'review', name: words.review, ...review }].map(check => html`
          <div key=${check.key} data-guest-check=${check.key}>
            <dt>${check.name}</dt>
            <dd><span className="rack-wh-pill" data-tone=${check.tone}>${check.pill}</span></dd>
            <dd className="sg-check-hint kp-wrap-text">${check.hint}</dd>
          </div>
        `)}
      </dl>
    </section>
  `
}

// A list never contains the secret. Only a still-pending reference from the
// issuing response may keep it visible through an unrelated connector notice.
function stillPending(guests: SlackGuests, code: SlackGuestCode | null): boolean {
  const ref = code?.invitation
  return guests.owner.state === 'active' && !!ref && ref.expiresAtMs > Date.now()
    && !!guests.invitations?.some(invitation => invitation.invitationId === ref.invitationId
      && invitation.issuedAtMs === ref.issuedAtMs && invitation.expiresAtMs === ref.expiresAtMs)
}

// Changing tabs can unmount the issuing panel before the server answers.
// The new panel may await completion, never the one-time value.
const issuing = new Map<string, Promise<void>>()
const issueKey = (keeper: string) => JSON.stringify([currentSessionEpoch(), keeper])

export function SlackGuestsCard(props: SlackGuestsCardProps): ReactElement {
  const key = JSON.stringify([sessionEpoch.value, props.keeperName, keeperOwnershipKey(props.ownership)])
  return html`<${OwnerPanel} key=${key} ...${props} />`
}

function OwnerPanel({ keeperName, ownership, noBot = false, route }: SlackGuestsCardProps): ReactElement | null {
  const [read, setRead] = useState<Read>({ kind: 'loading' })
  const [busy, setBusy] = useState<Busy | null>(null)
  const [confirming, setConfirming] = useState<Removal | null>(null)
  const [code, setCode] = useState<SlackGuestCode | null>(null)
  const [ownerCode, setOwnerCode] = useState<SlackLinkCode | null>(null)
  const [banner, setBanner] = useState<{ action: Change; message: string } | null>(null)
  const mountedRef = useRef(true)
  const loadAbortRef = useRef<AbortController | null>(null)
  const visit = useRef(0)
  const write = useRef<'idle' | 'writing' | 'refresh-after-write'>('idle')
  const guests = read.kind === 'loaded' ? read.guests : null
  const profiles = useSlackProfiles(keeperName, guests)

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
    const previous = issuing.get(issueKey(keeperName))
    if (previous) {
      await previous
      if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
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
          ? !!res.value.invitations?.some(i => i.invitationId === current.id)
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
    const hide = () => {
      visit.current++
      setOwnerCode(null)
      setCode(null)
      setConfirming(null)
    }
    window.addEventListener('pagehide', hide)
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
      window.removeEventListener('pagehide', hide)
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
    const pending = guests.invitations ?? []
    const next = pending.reduce((at, item) => Math.min(at, item.expiresAtMs), code?.expiresAtMs ?? Infinity)
    if (!Number.isFinite(next)) return
    const timer = setTimeout(() => {
      const now = Math.max(next, Date.now())
      setCode(current => current && current.expiresAtMs > now ? current : null)
      setConfirming(current => current?.kind === 'withdraw'
        && pending.some(i => i.invitationId === current.id && i.expiresAtMs <= now) ? null : current)
      setRead(current => {
        if (current.kind !== 'loaded' || !current.guests.invitations) return current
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

  // A 200 can contain the roster but no answer about unused invitations.
  // Reissuing after a lost reply would add a second invitation.
  const canIssue = guests?.owner.state === 'active' && guests.invitations !== null
  const takeCode = async () => {
    if (!canIssue || write.current !== 'idle') return
    const key = issueKey(keeperName)
    if (issuing.has(key)) return reload()
    if (!beginWrite({ kind: 'taking-code' })) return
    const startEpoch = currentSessionEpoch()
    setCode(null)
    setConfirming(null)
    const started = visit.current
    const request = takeSlackGuestCode(keeperName)
    const finished = () => { issuing.delete(key) }
    issuing.set(key, request.then(finished, finished))
    const res = await request
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (res.ok) {
      if (started === visit.current) setCode(res.value)
      const invitation = res.value.invitation
      setRead(current => {
        if (current.kind !== 'loaded' || !current.guests.invitations) return current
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
    words.invitationText(shown.appName ?? keeperName, shown.code, new Date(shown.expiresAtMs).toLocaleString()), words.invitationCopied)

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
    const started = visit.current
    const res = await registerSlackOwner(keeperName)
    if (!mountedRef.current || !isEpochCurrent(epoch)) return
    if (res.ok) {
      finishWrite('stop')
      if (started === visit.current) window.location.assign(res.value)
    } else mutationFailed('register', res.error)
  }

  const takeOwnerCode = async () => {
    if (!beginWrite({ kind: 'taking-owner-code' })) return
    const epoch = currentSessionEpoch()
    setOwnerCode(null)
    const started = visit.current
    const res = await takeSlackOwnerCode(keeperName)
    if (!mountedRef.current || !isEpochCurrent(epoch)) return
    if (res.ok) {
      if (started === visit.current) setOwnerCode(res.value)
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
            <span role="alert">${withdrawing ? words.withdrawWarning : words.revokeWarning(isPersonKeeper(ownership))}</span>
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

  const ownerTeam = owner && 'teamId' in owner ? owner.teamId : null
  const ownerId = owner && 'slackUserId' in owner ? owner.slackUserId : null
  /** The names may be from before the account beside this ID became one of another workspace. */
  const profileOf = ({ teamId, slackUserId }: SlackAccount) => {
    const found = profiles?.get(slackUserId)
    return teamId === null || found?.teamId === teamId ? found : undefined
  }
  /** Everything known of an account on one line: what Slack calls it, then its IDs. A workspace is named once. */
  const person = (account: SlackAccount, keptName: string | null = null) => {
    const { teamId, slackUserId } = account
    const profile = profileOf(account)
    const name = profile?.displayName ?? profile?.realName ?? keptName
    const realName = profile?.realName ?? null
    const team = teamId ?? profile?.teamId ?? null
    return html`
      ${name !== null && html`<strong className="kp-wrap-text" data-testid="slack-guest-name"><bdi>${name}</bdi></strong>`}
      ${realName !== null && realName !== name && html`<span className="kp-wrap-text"><bdi>${realName}</bdi></span>`}
      ${profile?.handle != null && html`<span className="kp-wrap-text"><bdi>@${profile.handle}</bdi></span>`}
      ${profile?.bot && html`<span className="rack-wh-pill">${words.bot}</span>`}
      <code className="mono" title=${words.slackUser}>${slackUserId}</code>
      ${team !== null && (team !== ownerTeam || slackUserId === ownerId) && html`
        <code className="mono sg-team" title=${words.workspace}>${team}</code>
      `}
    `
  }
  // A name on record stands in for one Slack did not give, so only a bare ID is worth a word.
  const namesMissing = guests !== null && profiles !== null && accountsOf(guests).some(account =>
    !profileOf(account) && !guests.grants.some(grant => grant.slackUserId === account.slackUserId && grant.displayName !== null))

  const row = (grant: SlackGuestGrant) => html`
    <li key=${grant.grantId} className="sg-person" data-slack-guest-grant-id=${grant.grantId}>
      <div className="sg-who">
        ${person(grant, grant.displayName)}
        <time className="sg-team" dateTime=${new Date(grant.letInAtMs).toISOString()}
          title=${new Date(grant.letInAtMs).toLocaleString()}>${words.letIn(guestDay.format(grant.letInAtMs))}</time>
        ${grant.revocationPending && html`
          <span className="rack-wh-pill" data-tone="warn" title=${words.pendingHint} data-testid="slack-guest-pending">
            ${words.pending}
          </span>
        `}
      </div>
      ${removal({ kind: 'revoke', id: grant.grantId })}
    </li>
  `

  const formerRow = ({ grantId, teamId, slackUserId }: SlackFormerGuest) => html`
    <li key=${grantId} className="sg-person" data-testid="slack-former-guest">
      <div className="sg-who">${person({ teamId, slackUserId })}</div>
      ${removal({ kind: 'revoke', id: grantId }, words.formerRemove)}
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

  // The bot card above says the first step. People left from an earlier bot still show, to be removed.
  if (noBot && (read.kind === 'loading'
    || (guests !== null && guests.owner.state === 'unregistered' && guests.formerGuestCount === 0 && guests.invitations?.length === 0))) return null

  const waiting = chatApprovalsOf(keeperName, pendingApprovals.value, pendingGateApprovals.value)
  const held = guests && heldGuestStatus(guests, waiting.length)
  const heldSince = waiting[0]?.askedAt ?? null
  const status = held ?? (guests && slackGuestStatus(guests))
  const guestPath = guests?.guestPath
  const path = guestPath?.state
  const { approvals, gate } = hitlSourceStatus.value
  const checkingApprovals = status?.tone === 'ok' && path === 'open'
  const approvalsFailed = checkingApprovals && (approvals.kind === 'failed' || gate.kind === 'failed')
  const approvalsUnread = checkingApprovals && (approvals.kind === 'unread' || gate.kind === 'unread')
  const tone = approvalsFailed ? 'warn' : approvalsUnread ? 'neutral' : status?.tone
  const pathShut = path !== undefined && path !== 'open' && path !== 'not_wired'
  const canEditMentions = canAdminOperatorKeeper(ownership, authSession.value)
  const requestPatch = guestPath && 'patchId' in guestPath ? guestPath.patchId
    : canEditMentions ? guests?.editorPatchId : undefined
  const mentions = guestPath?.state === 'open' ? guestPath.mentionList ?? null : null
  const showMentions = guestPath?.state === 'open' && guestPath.patchId !== undefined && canEditMentions
  const patchbayLink = html`
    <a className="btn-ghost btn-sm" href=${`#${patchbayPath(requestPatch)}`} target="_blank" rel="noopener noreferrer">${words.reviewTools}</a>
  `

  return html`
    <section className="kp-card sg-guests" data-testid="keeper-slack-guests-card">
      <div className="kp-card-head">
        <h3>${words.title}</h3>
        <button type="button" className="btn-ghost btn-sm" data-action="reload" disabled=${busy !== null} onClick=${() => { void reload() }}>
          ${words.reload}
        </button>
      </div>
      ${status && html`
        <div className="sg-status" role="status" data-testid="slack-guest-status" data-tone=${tone}>
          <strong className="sg-now kp-wrap-text">${status.now}</strong>
          ${status.next !== null && html`<p className="kp-wrap-text">${status.next}</p>`}
          ${owner?.state === 'another' && html`
            <div>
              <a href=${`#${ROUTE.accountProfile}`} target="_blank" rel="noopener noreferrer">${words.reviewAccount}</a>
            </div>
            ${canEditMentions && html`
              <p className="kp-wrap-text">관리자는 운영 Keeper의 멘션 허용 목록을 설정할 수 있습니다.
                ${requestPatch ? '열리는 패치에서' : 'Patchbay에서'} ${keeperName}의 채널 메시지 케이블을 선택하세요.</p>
              ${patchbayLink}
            `}
          `}
          ${approvalsFailed && html`<p className="kp-wrap-text">${words.approvalsUnavailable}</p>`}
          ${held && heldSince !== null && html`<${HeldFor} since=${heldSince} />`}
          ${held && html`
            <button type="button" className="btn-primary btn-sm" data-action="open-approvals"
              onClick=${() => { navigate(keeperAddress(keeperName, route, 'chat')) }}>
              ${words.openApprovals}
            </button>
          `}
          ${pathShut && patchbayLink}
        </div>
      `}
      ${banner !== null && html`
        <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="slack-guest-banner">${banner.message}</div>
      `}

      ${(owner?.state === 'unregistered' || owner?.state === 'suspended' || owner?.state === 'app_changed') && html`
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
        ${owner.state === 'unregistered' && html`<p className="kp-roster-sub kp-wrap-text">${words.ownerForGood}</p>`}
        ${ownerCode && html`
          <div className="ap-inline-panel ap-inline-panel--col kp-wrap-text" data-testid="slack-owner-code">
            ${oneTimeCode(ownerCode, () => setOwnerCode(null), words.ownerCode, html`
              <ol>${words.ownerCodeSteps.map(step => html`<li key=${step}>${step}</li>`)}</ol>
              <p className="kp-roster-sub kp-wrap-text">
                ${words.ownerCodeUntil(new Date(ownerCode.expiresAtMs).toLocaleString())}
              </p>
              <p className="kp-roster-sub kp-wrap-text">${words.ownerCodeWarning}</p>
            `)}
          </div>
        `}
        <details className="ap-advanced">
          <summary>${words.ownerMore}</summary>
          <p className="kp-roster-sub kp-wrap-text">
            ${words.ownerCodeLead}${' '}<a href=${`#${settingsConnectorsPath({ connector: 'slack' })}`}>${words.ownerSignInSetup}</a>
          </p>
        </details>
      `}

      ${read.kind === 'failed' && html`
        <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="slack-guest-read-failed">${read.words}</div>
      `}
      ${read.kind === 'loading' && html`<div className="kp-empty" role="status">${words.loading}</div>`}

      ${owner && grants && 'teamId' in owner && html`
        <section>
          <h4>${words.owner}</h4>
          <ul className="sg-people">
            <li className="sg-person" data-testid="slack-owner"><div className="sg-who">${person(owner)}</div></li>
          </ul>
        </section>
        <section>
          <h4>${words.guests} ${grants.length}</h4>
          ${grants.length === 0
            ? html`<p className="kp-roster-sub" data-testid="slack-guest-empty">${words.empty}</p>`
            : html`<ul className="sg-people">${grants.map(row)}</ul>`}
        </section>
      `}
      ${(mentions || showMentions) && html`
        <section data-testid="slack-guest-mentions">
          <div className="sg-group-head">
            <h4>${words.mentionList} ${mentions ? mentions.members.length : words.mentionListOff}</h4>
            ${showMentions && patchbayLink}
          </div>
          ${mentions && html`
            <p className="kp-roster-sub kp-wrap-text">
              ${words.mentionListIn(mentions.channels.map(channel => channel.name === null ? channel.id : `#${channel.name}`).join(', '))}
            </p>
            <ul className="sg-people">
              ${mentions.members.map(slackUserId => html`
                <li key=${slackUserId} className="sg-person"><div className="sg-who">${person({ teamId: null, slackUserId })}</div></li>
              `)}
            </ul>
          `}
        </section>
      `}
      ${namesMissing && html`<p className="kp-roster-sub" data-testid="slack-names-unread">${words.namesUnread}</p>`}
      ${guestPath?.state === 'open' && html`<${GuestChecks} path=${guestPath} />`}

      ${owner?.state === 'active' && html`
        <p className="kp-roster-sub kp-wrap-text">${words.sharedMemory}</p>
        <div className="ap-acct-actions">
          ${canAccessKeeperPrivateContent(ownership, authSession.value) && html`
            <a className="btn-ghost btn-sm" href=${'#' + keeperAddress(keeperName, route, 'memory')} target="_blank" rel="noopener noreferrer">
              ${words.reviewMemory}
            </a>
          `}
          <button type="button" className="btn-primary" data-action="take-code" disabled=${!canIssue || busy !== null}
            onClick=${() => { void takeCode() }}>
            ${busy?.kind === 'taking-code' ? words.takingCode : code ? words.takeAnotherCode : words.takeCode}
          </button>
        </div>
        ${code && html`
          <div className="ap-inline-panel ap-inline-panel--col kp-wrap-text" data-testid="slack-guest-code">
            ${oneTimeCode(code, () => setCode(null), words.code, html`
              ${invitationReference(code.invitation.invitationId)}
              <p className="kp-roster-sub kp-wrap-text">${words.codeUntil(new Date(code.expiresAtMs).toLocaleString())}</p>
              <p className="kp-roster-sub kp-wrap-text">${words.codeWarning}</p>
              ${code.appName === null && html`
                <p className="kp-roster-sub kp-wrap-text" data-testid="slack-app-name-unread">${words.invitationAppUnread}</p>
              `}
            `, html`
              <button type="button" className="btn-primary" data-action="copy-invitation" disabled=${busy !== null}
                onClick=${() => { void copyInvitation(code) }}>${words.copyInvitation}</button>
            `)}
          </div>
        `}
      `}

      ${guests && guests.formerGuests.length > 0 && html`
        <h4>${words.formerGuests} (${guests.formerGuests.length})</h4>
        <ul className="sg-people">${guests.formerGuests.map(formerRow)}</ul>
      `}
      ${guests && guests.invitations === null && html`
        <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="slack-invitations-unread">${words.invitationsUnread}</div>
      `}
      ${guests?.invitations && guests.invitations.length > 0 && html`
        <details className="ap-advanced">
          <summary>${words.invitations} (${guests.invitations.length})</summary>
          <ul className="ap-acct-list">${guests.invitations.map(invitationRow)}</ul>
        </details>
      `}
      ${owner?.state === 'active' && html`
        <details className="ap-advanced">
          <summary>${words.guestMore}</summary>
          <p className="kp-roster-sub kp-wrap-text">${words.codeLead}</p>
          <p className="kp-roster-sub kp-wrap-text">${words.invitationLead}</p>
          <p className="kp-roster-sub kp-wrap-text">${words.personalRules}</p>
          ${showMentions && html`<p className="kp-roster-sub kp-wrap-text">${words.mentionListEdit}</p>`}
          <div className="kp-roster-sub kp-wrap-text" data-testid="slack-guest-dashboard">
            손님 코드는 이 Keeper와의 Slack 대화를 엽니다. 대시보드는 별도 MASC 계정으로 로그인합니다.${' '}
            ${canAccessAdmin(authSession.value) ? html`<div className="ap-acct-actions">
              <a className="btn-ghost btn-sm" href=${'#' + ROUTE.accountMembers}
                target="_blank" rel="noopener noreferrer">구성원 권한 확인 (새 탭)</a>
              <a className="btn-ghost btn-sm" href=${'#' + ROUTE.accountInvites}
                target="_blank" rel="noopener noreferrer">대시보드 초대 검토 (새 탭)</a>
            </div>` : '대시보드 접근이 필요하면 관리자에게 계정 초대를 요청하세요.'}
          </div>
          ${!pathShut && !showMentions && patchbayLink}
        </details>
      `}
    </section>
  `
}
