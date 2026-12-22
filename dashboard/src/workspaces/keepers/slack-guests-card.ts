/**
 * Keeper Config → Slack 손님 카드: the Slack people and channels the Keeper's owner lets talk to the Keeper with
 * no masc account, a button that makes a one-time guest code to hand to a Slack person, a channel picked by name
 * among those the Keeper's Slack app is in, a form that grants one by ids, and a confirmed revocation per grant. The config tab shows the card
 * only to the person who may change the Keeper (`canAccessKeeperPrivateContent`), the rule the server checks
 * again (`lib/auth/slack_guest_routes.mli`).
 */

import { html } from '../../lib/html'
import { type ReactElement, useCallback, useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { pushShellToast } from '../../shell/shell-state'
import {
  grantSlackGuest,
  listSlackGuests,
  revokeSlackGuest,
  takeSlackGuestCode,
  type SlackGuestCode,
  type SlackGuestGrant,
  type SlackGuests,
  type SlackGuestSubject,
} from './slack-guests-wire'
import { SLACK_GUEST_WORDS as words, slackGuestFailureWords } from './slack-guests-words'

export interface SlackGuestsCardProps {
  readonly keeperName: string
}

type Read =
  /** `previous` is the answer before this read, which still fills the workspace and the picker meanwhile. */
  | { readonly kind: 'loading'; readonly previous: SlackGuests | null }
  | { readonly kind: 'failed'; readonly words: string }
  | { readonly kind: 'loaded'; readonly guests: SlackGuests }

/** At most one change of the card is out at a time. */
type Busy =
  | { readonly kind: 'taking-code' }
  | { readonly kind: 'granting' }
  | { readonly kind: 'revoking'; readonly grantId: string }

/** `teamId: null` stands for the workspace of the Keeper's Slack app until the owner types another. */
type Draft = { readonly kind: SlackGuestSubject['kind']; readonly teamId: string | null; readonly memberId: string }

const EMPTY_DRAFT: Draft = Object.freeze({ kind: 'person', teamId: null, memberId: '' })

/** An answer that a newer read or another session made moot: nothing to tell the person. */
function isMoot(error: ApiError): boolean {
  return error.kind === 'aborted' || error.kind === 'epoch_stale'
}

function subjectOfDraft(draft: Draft, keeperTeamId: string | null): SlackGuestSubject | null {
  const teamId = (draft.teamId ?? keeperTeamId ?? '').trim()
  const memberId = draft.memberId.trim()
  if (teamId === '' || memberId === '') return null
  return draft.kind === 'person'
    ? { kind: 'person', teamId, slackUserId: memberId }
    : { kind: 'channel', teamId, channelId: memberId }
}

function subjectWords(subject: SlackGuestSubject): { readonly kindLabel: string; readonly label: string; readonly id: string } {
  return subject.kind === 'person'
    ? { kindLabel: words.person, label: words.slackUser, id: subject.slackUserId }
    : { kindLabel: words.channel, label: words.channelId, id: subject.channelId }
}

export function SlackGuestsCard({ keeperName }: SlackGuestsCardProps): ReactElement {
  const [read, setRead] = useState<Read>({ kind: 'loading', previous: null })
  const [busy, setBusy] = useState<Busy | null>(null)
  const [draft, setDraft] = useState<Draft>(EMPTY_DRAFT)
  const [confirming, setConfirming] = useState<string | null>(null)
  const [code, setCode] = useState<SlackGuestCode | null>(null)
  const [picked, setPicked] = useState('')
  const [banner, setBanner] = useState<string | null>(null)
  const mountedRef = useRef(true)
  const loadAbortRef = useRef<AbortController | null>(null)

  const reload = useCallback(async () => {
    loadAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setRead((current) => ({
      kind: 'loading',
      previous: current.kind === 'loaded' ? current.guests : current.kind === 'loading' ? current.previous : null,
    }))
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
    setBusy({ kind: 'taking-code' })
    setBanner(null)
    const res = await takeSlackGuestCode(keeperName)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(null)
    if (res.ok) setCode(res.value)
    else if (!isMoot(res.error)) setBanner(slackGuestFailureWords('code', res.error))
  }

  const guests = read.kind === 'loaded' ? read.guests : null
  const grants = guests ? guests.grants : null
  const known = guests ?? (read.kind === 'loading' ? read.previous : null)
  const reach = known ? known.reach : null
  const keeperTeamId = reach?.state === 'reached' ? reach.teamId : null
  const channelNames = new Map(reach?.state === 'reached' ? reach.channels.map((c) => [c.channelId, c.name]) : [])
  /** What a guest is called, null when nobody saw a name. People change theirs in Slack, so the id stays beside it. */
  const nameOf = ({ subject, displayName }: SlackGuestGrant): string | null => {
    if (subject.kind === 'person') return displayName
    const name = subject.teamId === keeperTeamId ? channelNames.get(subject.channelId) : undefined
    return name === undefined ? null : words.channelName(name)
  }
  // A channel already granted in the Keeper's workspace, a held revocation included, is not offered again: the
  // server would answer that it is granted.
  const grantedHere = new Set(
    (known ? known.grants : []).flatMap((g) =>
      g.subject.kind === 'channel' && g.subject.teamId === keeperTeamId ? [g.subject.channelId] : []),
  )
  const pickable = reach?.state === 'reached' ? reach.channels.filter((c) => !grantedHere.has(c.channelId)) : []
  const pickedChannel = pickable.some((c) => c.channelId === picked) ? picked : ''

  /** Grants one guest and says whether it was granted. */
  const grantSubject = async (subject: SlackGuestSubject): Promise<boolean> => {
    const startEpoch = currentSessionEpoch()
    setBusy({ kind: 'granting' })
    setBanner(null)
    const res = await grantSlackGuest(keeperName, subject)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return false
    setBusy(null)
    if (res.ok) {
      pushShellToast(words.granted, 'success')
      void reload()
      return true
    }
    if (!isMoot(res.error)) setBanner(slackGuestFailureWords('grant', res.error))
    return false
  }

  const grant = async () => {
    if (busy !== null) return
    const subject = subjectOfDraft(draft, keeperTeamId)
    if (subject === null) {
      setBanner(draft.kind === 'person' ? words.missingPerson : words.missingChannel)
      return
    }
    if (await grantSubject(subject)) setDraft({ ...EMPTY_DRAFT, kind: draft.kind })
  }

  const grantPicked = async () => {
    if (busy !== null || keeperTeamId === null) return
    if (pickedChannel === '') {
      setBanner(words.missingPick)
      return
    }
    if (await grantSubject({ kind: 'channel', teamId: keeperTeamId, channelId: pickedChannel })) setPicked('')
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
    const { kindLabel, label, id } = subjectWords(grant.subject)
    const name = nameOf(grant)
    const revokingHere = busy?.kind === 'revoking' && busy.grantId === grant.grantId
    return html`
      <li key=${grant.grantId} className="ap-acct-row ap-acct-row--col" data-slack-guest-grant-id=${grant.grantId}>
        <div className="ap-acct-row-split">
          <div className="ap-acct-row-top">
            <span className="rack-wh-pill">${kindLabel}</span>
            ${name !== null && html`<strong data-testid="slack-guest-name">${name}</strong>`}
            <span>${words.workspace} <code className="mono">${grant.subject.teamId}</code></span>
            <span>${label} <code className="mono">${id}</code></span>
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

  const isPerson = draft.kind === 'person'

  const reachPanel = () => {
    if (reach === null) return null
    switch (reach.state) {
      case 'not_reached':
        return html`<p className="kp-roster-sub kp-wrap-text" data-testid="slack-guest-not-reached">${words.notReached}</p>`
      case 'unreadable':
        return html`
          <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="slack-guest-reach-unreadable">
            ${words.reachUnreadable}
          </div>
        `
      case 'reached':
        return html`
          <div className="ap-inline-panel" data-testid="slack-guest-channel-picker">
            <span className="kp-wrap-text">${words.pickLead}</span>
            ${pickable.length === 0
              ? html`<p className="kp-roster-sub kp-wrap-text" data-testid="slack-guest-pick-none">${words.pickNone}</p>`
              : html`
                <form className="kp-field-row" onSubmit=${(event: Event) => { event.preventDefault(); void grantPicked() }}>
                  <select className="kp-input" aria-label=${words.pickChannel} value=${pickedChannel} disabled=${busy !== null}
                    onChange=${(event: { currentTarget: HTMLSelectElement }) => setPicked(event.currentTarget.value)}>
                    <option value="">${words.pickPlaceholder}</option>
                    ${pickable.map((channel) => html`
                      <option key=${channel.channelId} value=${channel.channelId}>${words.channelName(channel.name)}</option>
                    `)}
                  </select>
                  <button type="submit" className="btn-primary" data-action="grant-channel" disabled=${busy !== null}>
                    ${busy?.kind === 'granting' ? words.granting : words.grantChannel}
                  </button>
                </form>
              `}
          </div>
        `
    }
  }

  return html`
    <section className="kp-card" data-testid="keeper-slack-guests-card">
      <div className="kp-card-head">
        <h3>${grants ? `${words.title} (${grants.length})` : words.title}</h3>
        <button type="button" className="btn-ghost" data-action="reload" onClick=${() => { void reload() }}>
          ${words.reload}
        </button>
      </div>
      <p className="kp-roster-sub kp-wrap-text">${words.lead}</p>

      <div className="ap-inline-panel" data-testid="slack-guest-code-panel">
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

      ${reachPanel()}

      <p className="kp-roster-sub kp-wrap-text">${words.formLead}</p>
      <form className="kp-field-row" data-testid="slack-guest-form"
        onSubmit=${(event: Event) => { event.preventDefault(); void grant() }}>
        <select className="kp-input" aria-label=${words.kind} value=${draft.kind} disabled=${busy !== null}
          onChange=${(event: { currentTarget: HTMLSelectElement }) => {
            const kind = event.currentTarget.value === 'channel' ? 'channel' : 'person'
            setDraft({ ...draft, kind })
          }}>
          <option value="person">${words.person}</option>
          <option value="channel">${words.channel}</option>
        </select>
        <input className="kp-input" aria-label=${words.workspace} placeholder=${words.workspacePlaceholder}
          value=${draft.teamId ?? keeperTeamId ?? ''} disabled=${busy !== null}
          onChange=${(event: { currentTarget: HTMLInputElement }) => setDraft({ ...draft, teamId: event.currentTarget.value })} />
        <input className="kp-input" aria-label=${isPerson ? words.slackUser : words.channelId}
          placeholder=${isPerson ? words.slackUserPlaceholder : words.channelPlaceholder}
          value=${draft.memberId} disabled=${busy !== null}
          onChange=${(event: { currentTarget: HTMLInputElement }) => setDraft({ ...draft, memberId: event.currentTarget.value })} />
        <button type="submit" className="btn-primary" data-action="grant" disabled=${busy !== null}>
          ${busy?.kind === 'granting' ? words.granting : words.grant}
        </button>
      </form>
      <p className="kp-roster-sub kp-wrap-text">${isPerson ? words.personHint : words.channelHint}</p>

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
