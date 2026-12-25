/**
 * Account → 로그인과 토큰: every session and token that still stands, by person, for an Admin, with the end of each.
 *
 * Service credentials and the guests of the play room are there to be seen. They are ended where they are made, so the
 * tab says where that is.
 */

import { html } from '../../lib/html'
import { type ReactElement, useCallback, useEffect, useState } from 'react'
import { ShortId } from '../../components/common/short-id'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { useUnnamedReads } from '../../core/followed-reads'
import type { ApiError } from '../../core/transport'
import { resolveCopy } from '../../lib/copy'
import type { Result } from '../../lib/result'
import { useLatestRead, useOneWrite } from '../../lib/use-request'
import { ROUTE } from '../../routes/paths'
import { menuPath } from '../../routes/screen-name'
import { EndButton, OtherCredentialRow, PatFacts, SessionRow, tellEnd } from './credential-rows'
import {
  endSession,
  listStandingCredentials,
  type PersonCredentials,
  type StandingCredentials,
} from './credentials-wire'
import { revokePat } from './wire'
import { SUBJECT_WORDS } from './words'

type End = `session:${string}` | `pat:${string}`

export function CredentialsTab(): ReactElement {
  // Null until the first answer.
  const [list, setList] = useState<Result<StandingCredentials, ApiError> | null>(null)
  const [problem, setProblem] = useState<string | null>(null)
  const { loading, run: read } = useLatestRead()
  const { running, run: write } = useOneWrite<End>()

  const reload = useCallback(() => read(async (signal, wanted) => {
    const res = await listStandingCredentials(signal)
    if (wanted()) setList(res)
  }), [read])

  useEffect(() => { void reload() }, [reload])
  useUnnamedReads(() => { void reload() })

  const end = (what: 'session' | 'pat', id: string) => write(`${what}:${id}`, async (wanted) => {
    const res = await (what === 'session' ? endSession(id) : revokePat(id))
    if (!wanted()) return
    const wrong = tellEnd(what, res)
    setProblem(wrong)
    if (wrong === null) await reload()
  })

  const shown = list?.ok ? list.value : null
  const count = shown?.people.reduce((sum, { sessions, pats }) => sum + sessions.length + pats.length, 0)

  const personCard = ({ userId, sessions, pats }: PersonCredentials, recordedSinceMs: number | null) => html`
    <section key=${userId} className="ap-card" aria-label=${`구성원 ${userId}`} data-person-id=${userId}>
      <${ShortId} value=${userId} what="구성원 ID" />
      ${sessions.length > 0 && html`
        <h3 className="ap-credential-kind ap-muted">로그인 (${sessions.length})</h3>
        <ul className="ap-acct-list">
          ${sessions.map((session) => html`
            <${SessionRow}
              key=${session.id}
              session=${session}
              recordedSinceMs=${recordedSinceMs}
              ending=${running === `session:${session.id}`}
              disabled=${running !== null}
              onEnd=${() => { void end('session', session.id) }}
            />
          `)}
        </ul>
      `}
      ${pats.length > 0 && html`
        <h3 className="ap-credential-kind ap-muted">토큰 (${pats.length})</h3>
        <ul className="ap-acct-list">
          ${pats.map((pat) => html`
            <li key=${pat.id} className="ap-acct-row" data-pat-id=${pat.id}>
              <${PatFacts} pat=${pat} recordedSinceMs=${recordedSinceMs} />
              <${EndButton}
                ending=${running === `pat:${pat.id}`}
                disabled=${running !== null}
                onEnd=${() => { void end('pat', pat.id) }}
              />
            </li>
          `)}
        </ul>
      `}
    </section>
  `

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
        ${list === null && html`<p className="ap-muted">로그인과 토큰을 불러오는 중…</p>`}
        ${list !== null && !list.ok && html`
          <div className="ap-inline-alert ap-inline-alert--err" role="alert">
            로그인과 토큰을 읽지 못했습니다: ${list.error.message}
          </div>
        `}
      </section>

      ${shown && html`
        ${shown.people.map((person) => personCard(person, shown.recordedSinceMs))}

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
