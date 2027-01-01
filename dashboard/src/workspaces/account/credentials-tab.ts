/**
 * Account → 로그인과 토큰: every session and token that still stands, by person, for an Admin, with the end of each, and
 * the Slack guests of the Keepers, with the end of those of an Operator Keeper.
 *
 * Service credentials, the guests of the play room and those of a person's Keeper are there to be seen. They are ended
 * where they are made, so the tab says where that is.
 */

import { html } from '../../lib/html'
import { Fragment, type ReactElement, useCallback, useEffect, useState } from 'react'
import { ShortId } from '../../components/common/short-id'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession } from '../../core/auth'
import { useUnnamedReads } from '../../core/followed-reads'
import type { ApiError } from '../../core/transport'
import { resolveCopy } from '../../lib/copy'
import { useLatestRead, useOneWrite } from '../../lib/use-request'
import { ROUTE } from '../../routes/paths'
import { menuPath } from '../../routes/screen-name'
import { revokeSlackGuest } from '../keepers/slack-guests-wire'
import { ConfirmEnd, EndButton, OtherCredentialRow, PatFacts, SessionRow, tellEnd } from './credential-rows'
import {
  endSession,
  listStandingCredentials,
  olderGuestLeft,
  type PersonCredentials,
  type SlackGuestsRow,
  type StandingCredentials,
} from './credentials-wire'
import { formatIdentity, revokePat } from './wire'
import {
  ROLE_WORDS,
  SUBJECT_WORDS,
  endGuestQuestion,
  endPatQuestion,
  endSessionQuestion,
  formatUtcTime,
  standingStatusWords,
  unreadWords,
} from './words'

type End = `session:${string}` | `pat:${string}` | `guest:${string}`

const OLDER_GUEST_LEFT_WORDS =
  '고른 손님 허락은 끝냈지만 같은 Slack 계정의 다른 허락은 끝내지 못했습니다. 목록에 남아 있으면 그것도 끝내세요.'

export function CredentialsTab(): ReactElement {
  const viewer = authSession.value
  const myUserId = viewer.kind === 'signed_in' ? viewer.accountId : null
  // The newest list that could be read, and why the read after it could not be. Null until there is one.
  const [shown, setShown] = useState<StandingCredentials | null>(null)
  const [unread, setUnread] = useState<ApiError | null>(null)
  // What waits for the second click. One at a time, as in Account → 구성원.
  const [asked, setAsked] = useState<End | null>(null)
  const [problem, setProblem] = useState<string | null>(null)
  const { loading, run: read } = useLatestRead()
  const { running, run: write } = useOneWrite<End>()

  const reload = useCallback(() => read(async (signal, wanted) => {
    const res = await listStandingCredentials(signal)
    if (!wanted()) return
    if (res.ok) setShown(res.value)
    setUnread(res.ok ? null : res.error)
  }), [read])

  useEffect(() => { void reload() }, [reload])
  useUnnamedReads(() => { void reload() })

  const ask = (key: End) => setAsked((open) => (open === key ? null : key))

  const end = (what: 'session' | 'pat', id: string, whose: string) => {
    // The row says that its end is out. Nothing is asked while one is.
    if (unread || loading) return
    setAsked(null)
    void write(`${what}:${id}`, async (wanted) => {
      const res = await (what === 'session' ? endSession(id) : revokePat(id))
      if (!wanted()) return
      setProblem(tellEnd(what, id, res, whose))
      await reload()
    })
  }

  const confirmEnd = (key: End, question: string, client: string | null, onConfirm: () => void) => asked === key && unread === null && !loading && html`
    <${ConfirmEnd} question=${question} client=${client} onConfirm=${onConfirm} onCancel=${() => setAsked(null)} />
  `

  const endGuest = (keeper: string, grantId: string) => {
    if (unread || loading) return
    setAsked(null)
    void write(`guest:${grantId}`, async (wanted) => {
      const res = await revokeSlackGuest(keeper, grantId)
      if (!wanted()) return
      const left = !res.ok && olderGuestLeft(res.error)
      const wrong = left ? OLDER_GUEST_LEFT_WORDS : tellEnd('guest', grantId, res, keeper)
      setProblem(wrong)
      await reload()
    })
  }

  const count = shown?.people.reduce((sum, { sessions, pats }) => sum + sessions.length + pats.length, 0)
  const guestCount = shown?.slackGuests.reduce((sum, row) => sum + (row.kind === 'guest' ? 1 : row.guests), 0)

  /** Somebody a row speaks of. Who does not act any more has no identity in the answer, and shows as an id. */
  const named = (userId: string, identities: StandingCredentials['identities']) => {
    const identity = identities.get(userId)
    return html`${identity && `${formatIdentity(identity)} `}<${ShortId} value=${userId} what="구성원 ID" />`
  }

  const slackGuestsRow = (row: SlackGuestsRow, identities: StandingCredentials['identities']) => {
    if (row.kind === 'count') {
      return html`
        <li key=${row.id} className="ap-acct-row" data-guests-of=${row.keeper}>
          <div className="ap-credential">
            <strong>${row.keeper}</strong>
            <div className="ap-muted mono">손님 ${row.guests}명 · 주인: ${named(row.owner, identities)}</div>
          </div>
        </li>
      `
    }
    const status = standingStatusWords(row.status)
    return html`
      <${Fragment} key=${row.id}>
        <li className="ap-acct-row" data-guest-id=${row.grantId}>
          <div className="ap-credential">
            <div className="ap-acct-row-top">
              <strong>${row.keeper}</strong>
              ${status !== null && html`<span className="ap-badge ap-badge--warn">${status}</span>`}
              <${ShortId} value=${row.grantId} what="손님 허락 ID" />
            </div>
            <div className="ap-muted mono">
              허락 ${formatUtcTime(row.letInAtMs)} · 허락한 사람: ${named(row.letInBy, identities)}
            </div>
          </div>
          <${EndButton}
            ending=${running === `guest:${row.grantId}`}
            disabled=${running !== null || unread !== null || loading}
            onEnd=${() => ask(`guest:${row.grantId}`)}
          />
        </li>
        ${confirmEnd(
          `guest:${row.grantId}`,
          endGuestQuestion(row.keeper),
          null,
          () => endGuest(row.keeper, row.grantId),
        )}
      <//>
    `
  }

  const personCard = (
    { userId, identity, role, sessions, pats }: PersonCredentials,
    recordedSinceMs: number | null,
  ) => {
    const who = formatIdentity(identity)
    return html`
      <section key=${userId} className="ap-card" aria-label=${`구성원 ${who}`} data-person-id=${userId}>
        <header>
          <div className="ap-acct-row-top">
            <${ShortId} value=${userId} what="구성원 ID" />
            <span className=${`ap-badge ap-badge--${role === 'admin' ? 'brass' : 'muted'}`} data-role=${role}>
              ${ROLE_WORDS[role]}
            </span>
            ${userId === myUserId && html`<span className="ap-badge ap-badge--ok">내 계정</span>`}
          </div>
          <div className="ap-muted mono">${who}</div>
        </header>
        ${sessions.length > 0 && html`
          <h3 className="ap-credential-kind ap-muted">로그인 (${sessions.length})</h3>
          <ul className="ap-acct-list">
            ${sessions.map((session) => html`
              <${Fragment} key=${session.id}>
                <${SessionRow}
                  session=${session}
                  recordedSinceMs=${recordedSinceMs}
                  ending=${running === `session:${session.id}`}
                  disabled=${running !== null || unread !== null || loading}
                  onEnd=${() => ask(`session:${session.id}`)}
                />
                ${confirmEnd(
                  `session:${session.id}`,
                  endSessionQuestion(who),
                  session.lastUse?.client ?? null,
                  () => end('session', session.id, who),
                )}
              <//>
            `)}
          </ul>
        `}
        ${pats.length > 0 && html`
          <h3 className="ap-credential-kind ap-muted">토큰 (${pats.length})</h3>
          <ul className="ap-acct-list">
            ${pats.map((pat) => html`
              <${Fragment} key=${pat.id}>
                <li className="ap-acct-row" data-pat-id=${pat.id}>
                  <${PatFacts} pat=${pat} recordedSinceMs=${recordedSinceMs} />
                  <${EndButton}
                    ending=${running === `pat:${pat.id}`}
                    disabled=${running !== null || unread !== null || loading}
                    onEnd=${() => ask(`pat:${pat.id}`)}
                  />
                </li>
                ${confirmEnd(
                  `pat:${pat.id}`,
                  endPatQuestion(who, pat.name),
                  pat.lastUse?.client ?? null,
                  () => end('pat', pat.id, pat.name === null ? who : `${who}, ${pat.name}`),
                )}
              <//>
            `)}
          </ul>
        `}
      </section>
    `
  }

  return html`
    <div className="ap-acct-stack" data-testid="account-credentials-tab">
      <section className="ap-card">
        <header className="ap-card-head">
          <div>
            <h2 className="ap-card-title">${count === undefined ? '로그인과 토큰' : `로그인과 토큰 (${count})`}</h2>
            <p className="ap-card-sub">
              관리자 전용 화면입니다. 끝나지 않은 로그인과 토큰을 구성원별로 보여 줍니다. 끝낸 것은 되살릴 수 없습니다.
            </p>
          </div>
          <${RefreshButton} reading=${loading} onRefresh=${() => { setProblem(null); return reload() }} />
        </header>
        ${problem !== null && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${problem}</div>`}
        ${shown === null && unread === null && html`<p className="ap-muted">로그인과 토큰을 불러오는 중…</p>`}
        ${unread !== null && html`
          <div className="ap-inline-alert ap-inline-alert--err" role="alert">
            ${unreadWords('로그인과 토큰', unread, shown !== null)}
          </div>
        `}
      </section>

      ${shown && html`
        ${shown.people.map((person) => personCard(person, shown.recordedSinceMs))}

        <section className="ap-card" data-testid="account-slack-guests">
          <header>
            <h2 className="ap-card-title">Keeper의 Slack 손님 (${guestCount})</h2>
            <p className="ap-card-sub">
              계정 없이 Slack에서 Keeper와 대화할 수 있는 사람입니다. 구성원의 Keeper에 온 손님은 그 Keeper의 주인이 관리합니다.
            </p>
          </header>
          ${shown.slackGuests.length > 0 && html`
            <ul className="ap-acct-list">
              ${shown.slackGuests.map((row) => slackGuestsRow(row, shown.identities))}
            </ul>
          `}
        </section>

        <section className="ap-card" data-testid="account-service-credentials">
          <header>
            <h2 className="ap-card-title">${SUBJECT_WORDS.service_credential} (${shown.services.length})</h2>
            <p className="ap-card-sub">
              서버를 돌리는 컴퓨터에서 서버를 멈춘 뒤, 터미널에서 <code>masc auth service-credential revoke</code>로 끝냅니다.
            </p>
          </header>
          ${shown.services.length > 0 && html`
            <ul className="ap-acct-list">
              ${shown.services.map((service) => html`
                <${OtherCredentialRow}
                  key=${service.id}
                  id=${service.id}
                  holder=${service.serviceId}
                  issuedAtMs=${service.issuedAtMs}
                  expiresAtMs=${null}
                  status=${service.status}
                  lastUse=${service.lastUse}
                  recordedSinceMs=${shown.recordedSinceMs}
                />
              `)}
            </ul>
          `}
        </section>

        <section className="ap-card">
          <header>
            <h2 className="ap-card-title">${SUBJECT_WORDS.player_credential} (${shown.players.length})</h2>
            <p className="ap-card-sub">
              「${resolveCopy(menuPath(ROUTE.lanesAddons))}」 화면의 「같이 하기 초대」에서 취소합니다.
            </p>
          </header>
          ${shown.players.length > 0 && html`
            <ul className="ap-acct-list">
              ${shown.players.map((player) => html`
                <${OtherCredentialRow}
                  key=${player.id}
                  id=${player.id}
                  holder=${player.playerName}
                  issuedAtMs=${player.issuedAtMs}
                  expiresAtMs=${player.expiresAtMs}
                  status=${player.status}
                  lastUse=${player.lastUse}
                  recordedSinceMs=${shown.recordedSinceMs}
                />
              `)}
            </ul>
          `}
        </section>
      `}
    </div>
  `
}
