/**
 * Account → Slack: the Slack accounts the signed-in person linked to themselves, a button that starts a link
 * with Sign in with Slack, a button that takes a one-time code for a workspace Sign in with Slack cannot reach
 * (RFC a-keeper-app-links-its-owners-slack-account), and a confirmed unlink per account. Every signed-in person has this tab: the server
 * links a Slack account to whoever's session asks (`lib/auth/slack_link_routes.mli`).
 *
 * The start answers Slack's address and the page leaves for it. The server sends the browser back to this tab
 * after Slack, linked or refused; a refusal shows its reason on the server's page first, with a link back here.
 * An already linked Slack account is one such refusal (409): only that page says so, the JSON routes never do.
 */

import { html } from '../../lib/html'
import { type ReactElement, useCallback, useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { pushShellToast } from '../../shell/shell-state'
import {
  listSlackLinks,
  startSlackLink,
  takeSlackLinkCode,
  unlinkSlackLink,
  type SlackLink,
  type SlackLinkCode,
  type SlackLinks,
} from './slack-links-wire'
import { SLACK_LINK_WORDS as words, slackLinkFailureWords } from './words'

type Read =
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly words: string }
  | { readonly kind: 'loaded'; readonly value: SlackLinks }

/** At most one request of the tab is out at a time. The start's ends when the page is handed Slack's address. */
type Busy =
  | { readonly kind: 'connecting' }
  | { readonly kind: 'taking-code' }
  | { readonly kind: 'unlinking'; readonly linkId: string }

/** An answer that a newer read or another session made moot: nothing to tell the person. */
function isMoot(error: ApiError): boolean {
  return error.kind === 'aborted' || error.kind === 'epoch_stale'
}

/** Leaves the dashboard for Slack. The same tab goes, so the transaction cookie the start set goes with it. */
function leaveFor(url: string): void {
  window.location.assign(url)
}

export function SlackLinksTab(): ReactElement {
  const [read, setRead] = useState<Read>({ kind: 'loading' })
  const [busy, setBusy] = useState<Busy | null>(null)
  const [confirming, setConfirming] = useState<string | null>(null)
  const [banner, setBanner] = useState<string | null>(null)
  const [code, setCode] = useState<SlackLinkCode | null>(null)
  const mountedRef = useRef(true)
  const loadAbortRef = useRef<AbortController | null>(null)

  const reload = useCallback(async () => {
    loadAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setRead({ kind: 'loading' })
    const res = await listSlackLinks(ctrl.signal)
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    if (res.ok) setRead({ kind: 'loaded', value: res.value })
    else if (!isMoot(res.error)) setRead({ kind: 'failed', words: slackLinkFailureWords('read', res.error) })
  }, [])

  // The workspace keys this tab by the session epoch, so a new session mounts a new tab and reads again.
  useEffect(() => {
    mountedRef.current = true
    void reload()
    return () => {
      mountedRef.current = false
      loadAbortRef.current?.abort()
    }
  }, [reload])

  const connect = async () => {
    if (busy !== null) return
    const startEpoch = currentSessionEpoch()
    setBusy({ kind: 'connecting' })
    setBanner(null)
    const res = await startSlackLink()
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(null)
    // The tab is free again once the page has the address: a page that asks before it unloads (unsaved patchbay
    // or music drafts) can keep the person here, and no event says so. A page restored from the back-forward
    // cache comes back free as well.
    if (res.ok) leaveFor(res.value)
    else if (!isMoot(res.error)) setBanner(slackLinkFailureWords('start', res.error))
  }

  const takeCode = async () => {
    if (busy !== null) return
    const startEpoch = currentSessionEpoch()
    setBusy({ kind: 'taking-code' })
    setBanner(null)
    const res = await takeSlackLinkCode()
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(null)
    if (res.ok) setCode(res.value)
    else if (!isMoot(res.error)) setBanner(slackLinkFailureWords('code', res.error))
  }

  const unlink = async (linkId: string) => {
    if (busy !== null) return
    const startEpoch = currentSessionEpoch()
    setBusy({ kind: 'unlinking', linkId })
    setBanner(null)
    const res = await unlinkSlackLink(linkId)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setBusy(null)
    setConfirming(null)
    if (res.ok) {
      pushShellToast(words.unlinked, 'success')
      void reload()
      return
    }
    if (isMoot(res.error)) return
    setBanner(slackLinkFailureWords('unlink', res.error))
    if (res.error.kind === 'not_found') void reload()
  }

  const row = (link: SlackLink) => {
    const unlinkingHere = busy?.kind === 'unlinking' && busy.linkId === link.linkId
    return html`
      <li key=${link.linkId} className="ap-acct-row ap-acct-row--col" data-slack-link-id=${link.linkId}>
        <div className="ap-acct-row-split">
          <div className="ap-acct-row-top">
            <span>${words.workspace} <code className="mono">${link.teamId}</code></span>
            <span>${words.slackUser} <code className="mono">${link.slackUserId}</code></span>
          </div>
          ${confirming !== link.linkId && html`
            <div className="ap-acct-actions">
              <button
                type="button"
                className="btn-ghost"
                data-action="unlink"
                disabled=${busy !== null}
                onClick=${() => setConfirming(link.linkId)}
              >
                ${words.unlink}
              </button>
            </div>
          `}
        </div>
        ${confirming === link.linkId && html`
          <div className="ap-inline-panel ap-inline-panel--err" data-testid="slack-unlink-confirm">
            <span>${words.unlinkWarning}</span>
            <div className="ap-acct-actions">
              <button
                type="button"
                className="btn-primary ap-danger-solid"
                data-action="confirm-unlink"
                disabled=${busy !== null}
                onClick=${() => { void unlink(link.linkId) }}
              >
                ${unlinkingHere ? words.unlinking : words.unlinkConfirm}
              </button>
              <button type="button" className="btn-ghost" disabled=${busy !== null} onClick=${() => setConfirming(null)}>
                ${words.cancel}
              </button>
            </div>
          </div>
        `}
      </li>
    `
  }

  const loaded = read.kind === 'loaded' ? read.value : null

  return html`
    <div className="ap-acct-stack" data-testid="account-slack-tab">
      <section className="ap-card">
        <header className="ap-card-head">
          <div>
            <h2 className="ap-card-title">${loaded ? `${words.title} (${loaded.links.length})` : words.title}</h2>
            <p className="ap-card-sub">${words.lead}</p>
          </div>
          <div className="ap-acct-actions">
            ${loaded?.connect && html`
              <button
                type="button"
                className="btn-primary"
                data-action="connect"
                disabled=${busy !== null}
                onClick=${() => { void connect() }}
              >
                ${busy?.kind === 'connecting' ? words.connecting : words.connect}
              </button>
            `}
            <button type="button" className="btn-ghost" data-action="reload" onClick=${() => { void reload() }}>
              ${words.reload}
            </button>
          </div>
        </header>

        ${banner !== null && html`
          <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="slack-link-banner">${banner}</div>
        `}
        ${read.kind === 'failed' && html`
          <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="slack-link-read-failed">${read.words}</div>
        `}
        ${read.kind === 'loading' && html`<p className="ap-muted" role="status">${words.loading}</p>`}
        ${loaded && !loaded.connect && html`
          <p className="ap-muted" data-testid="slack-link-not-configured">${words.notConfigured}</p>
        `}
        ${loaded && (loaded.links.length === 0
          ? html`<p className="ap-muted" data-testid="slack-link-empty">${words.empty}</p>`
          : html`<ul className="ap-acct-list">${loaded.links.map(row)}</ul>`)}
      </section>

      ${loaded && html`
        <section className="ap-card" data-testid="slack-link-code-card">
          <header className="ap-card-head">
            <div>
              <h2 className="ap-card-title">${words.codeTitle}</h2>
              <p className="ap-card-sub">${words.codeLead}</p>
            </div>
            <div className="ap-acct-actions">
              <button
                type="button"
                className="btn-ghost"
                data-action="take-code"
                disabled=${busy !== null}
                onClick=${() => { void takeCode() }}
              >
                ${busy?.kind === 'taking-code' ? words.takingCode : code ? words.takeAnotherCode : words.takeCode}
              </button>
            </div>
          </header>
          ${code && html`
            <div className="ap-inline-panel" data-testid="slack-link-code">
              <code className="mono">${code.code}</code>
              <p className="ap-muted">${words.codeUntil(new Date(code.expiresAtMs).toLocaleTimeString())}</p>
              <p className="ap-muted">${words.codeWarning}</p>
            </div>
          `}
        </section>
      `}
    </div>
  `
}
