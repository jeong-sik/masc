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
import { RefreshButton } from '../../components/primitives/refresh-button'
import { classifyOutboxApiError } from '../../core/mutation-outbox'
import { useLatestRead, useOneWrite } from '../../lib/use-request'
import { useUnnamedReads } from '../../core/followed-reads'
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
import { isMoot } from '../../core/transport'

type Read =
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly words: string }
  | { readonly kind: 'loaded'; readonly value: SlackLinks }

/** At most one request of the tab is out at a time. The start's ends when the page is handed Slack's address. */
type Busy = 'connecting' | 'taking-code' | `unlinking:${string}`

/** Leaves the dashboard for Slack. The same tab goes, so the transaction cookie the start set goes with it. */
function leaveFor(url: string): void {
  window.location.assign(url)
}

export function SlackLinksTab(): ReactElement {
  const [read, setRead] = useState<Read>({ kind: 'loading' })
  const { running: busy, run: write } = useOneWrite<Busy>()
  const { loading, run: readLatest } = useLatestRead()
  const [confirming, setConfirming] = useState<string | null>(null)
  const [banner, setBanner] = useState<string | null>(null)
  const [code, setCode] = useState<SlackLinkCode | null>(null)
  const visit = useRef(0)

  const reload = useCallback(() => readLatest(async (signal, wanted) => {
    setRead(prev => prev.kind === 'loaded' ? prev : { kind: 'loading' })
    const res = await listSlackLinks(signal)
    if (!wanted()) return
    if (res.ok) {
      setRead({ kind: 'loaded', value: res.value })
      setConfirming(id => res.value.links.some(link => link.linkId === id) ? id : null)
    } else if (!isMoot(res.error)) {
      setCode(null)
      setConfirming(null)
      setRead({ kind: 'failed', words: slackLinkFailureWords('read', res.error) })
    }
  }), [readLatest])

  // The workspace keys this tab by the session epoch. A page restored from
  // the back-forward cache is the same component, but a different visit.
  useEffect(() => {
    void reload()
    const hide = () => {
      visit.current++
      setCode(null)
      setConfirming(null)
    }
    window.addEventListener('pagehide', hide)
    return () => window.removeEventListener('pagehide', hide)
  }, [reload])
  useUnnamedReads(() => { void reload() })

  useEffect(() => {
    if (!code) return
    const timer = setTimeout(() => setCode(old => old === code ? null : old), Math.max(0, code.expiresAtMs - Date.now()))
    return () => clearTimeout(timer)
  }, [code])

  const connect = () => write('connecting', async wanted => {
    const started = visit.current
    setBanner(null)
    const res = await startSlackLink()
    if (!wanted() || started !== visit.current) return
    if (res.ok) leaveFor(res.value)
    else if (!isMoot(res.error)) setBanner(slackLinkFailureWords('start', res.error))
  })

  const takeCode = () => write('taking-code', async wanted => {
    const started = visit.current
    setBanner(null)
    // Issuing another code invalidates the previous one, even if we lose
    // the new answer.
    setCode(null)
    const res = await takeSlackLinkCode()
    if (!wanted() || started !== visit.current) return
    if (res.ok) setCode(res.value)
    else if (!isMoot(res.error)) setBanner(slackLinkFailureWords('code', res.error))
  })

  const unlink = (linkId: string) => write(`unlinking:${linkId}`, async wanted => {
    if (loading) return
    setBanner(null)
    const res = await unlinkSlackLink(linkId)
    if (!wanted()) return
    setConfirming(null)
    if (res.ok) {
      pushShellToast(words.unlinked, 'success')
    } else {
      if (isMoot(res.error)) return
      const uncertain = classifyOutboxApiError(res.error) === 'reconciling'
      setBanner(uncertain ? 'Slack 연결 해제 결과를 확인하지 못했습니다. 최신 목록을 확인하세요.' : slackLinkFailureWords('unlink', res.error))
      if (!uncertain && res.error.kind !== 'not_found') return
    }
    await reload()
  })

  const row = (link: SlackLink) => {
    const unlinkingHere = busy === `unlinking:${link.linkId}`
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
                disabled=${busy !== null || loading}
                onClick=${() => setConfirming(link.linkId)}
              >
                ${words.unlink}
              </button>
            </div>
          `}
        </div>
        ${confirming === link.linkId && html`
          <div className="ap-inline-panel ap-inline-panel--err" data-testid="slack-unlink-confirm">
            <span role="alert">${words.unlinkWarning}</span>
            <div className="ap-acct-actions">
              <button
                type="button"
                className="btn-primary ap-danger-solid"
                data-action="confirm-unlink"
                disabled=${busy !== null || loading}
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
                disabled=${busy !== null || loading}
                onClick=${() => { void connect() }}
              >
                ${busy === 'connecting' ? words.connecting : words.connect}
              </button>
            `}
            <${RefreshButton} onRefresh=${reload} />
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
                disabled=${busy !== null || loading}
                onClick=${() => { void takeCode() }}
              >
                ${busy === 'taking-code' ? words.takingCode : code ? words.takeAnotherCode : words.takeCode}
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
