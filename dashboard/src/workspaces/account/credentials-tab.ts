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
import { authSession } from '../../core/auth'
import { useUnnamedReads } from '../../core/followed-reads'
import { resolveCopy } from '../../lib/copy'
import { useLatestRead, useOneWrite } from '../../lib/use-request'
import { ROUTE } from '../../routes/paths'
import { menuPath } from '../../routes/screen-name'
import { ConfirmEndPanel, EndButton, OtherCredentialRow, PatFacts, SessionRow, tellEnd } from './credential-rows'
import {
  endSession,
  listStandingCredentials,
  type PersonCredentials,
  type SessionRecord,
  type StandingCredentials,
} from './credentials-wire'
import {
  formatIdentity,
  listMembers,
  revokePat,
  type MemberRecord,
  type PatRecord,
} from './wire'
import { formatUtcTime, ROLE_WORDS, SUBJECT_WORDS } from './words'

type End = `session:${string}` | `pat:${string}`

function personIdentityWords(userId: string, member: MemberRecord | undefined): string {
  return member ? `${formatIdentity(member.identity)} (${ROLE_WORDS[member.role]})` : userId
}

function confirmSessionWords(person: string, session: SessionRecord): string {
  const client = session.lastUse?.client?.trim()
  if (client) {
    return `${person}의 「${client}」 로그인을 끝냅니다. 끝낸 로그인은 되살릴 수 없습니다.`
  }
  return `${person}의 프로그램 미확인 로그인을 끝냅니다 (${formatUtcTime(session.issuedAtMs)} 시작). 끝낸 로그인은 되살릴 수 없습니다.`
}

function confirmPatWords(person: string, pat: PatRecord): string {
  if (pat.name !== null) {
    return `${person}의 「${pat.name}」 토큰을 끝냅니다. 끝낸 토큰은 되살릴 수 없습니다.`
  }
  const client = pat.lastUse?.client?.trim()
  if (client) {
    return `${person}의 「${client}」 이름 없는 토큰을 끝냅니다. 끝낸 토큰은 되살릴 수 없습니다.`
  }
  return `${person}의 이름 없는 토큰을 끝냅니다 (${pat.id}). 끝낸 토큰은 되살릴 수 없습니다.`
}

export function CredentialsTab(): ReactElement {
  const session = authSession.value
  const myUserId = session.kind === 'signed_in' ? session.accountId : null
  // Null until the first successful answer.
  const [shown, setShown] = useState<StandingCredentials | null>(null)
  const [membersById, setMembersById] = useState<ReadonlyMap<string, MemberRecord>>(() => new Map())
  const [readError, setReadError] = useState<string | null>(null)
  const [problem, setProblem] = useState<string | null>(null)
  const [confirming, setConfirming] = useState<End | null>(null)
  const { loading, run: read } = useLatestRead()
  const { running, run: write } = useOneWrite<End>()

  const reload = useCallback(() => read(async (signal, wanted) => {
    const [credentialsRes, membersRes] = await Promise.all([
      listStandingCredentials(signal),
      listMembers(undefined, signal),
    ])
    if (!wanted()) return
    if (membersRes.ok) {
      const next = new Map<string, MemberRecord>()
      for (const member of membersRes.value) next.set(member.userId, member)
      setMembersById(next)
    }
    if (credentialsRes.ok) {
      setShown(credentialsRes.value)
      setReadError(null)
    } else {
      setReadError(credentialsRes.error.message)
    }
  }), [read])

  useEffect(() => { void reload() }, [reload])
  useUnnamedReads(() => { void reload() })

  const end = (what: 'session' | 'pat', id: string, subject: string) => write(`${what}:${id}`, async (wanted) => {
    const res = await (what === 'session' ? endSession(id) : revokePat(id))
    if (!wanted()) return
    const wrong = tellEnd(what, res, subject)
    setProblem(wrong)
    if (wrong === null) {
      setConfirming(null)
      await reload()
    }
  })

  const toggleConfirm = (target: End) => {
    setConfirming((prev) => (prev === target ? null : target))
  }

  const count = shown?.people.reduce((sum, { sessions, pats }) => sum + sessions.length + pats.length, 0)

  const personCard = ({ userId, sessions, pats }: PersonCredentials, recordedSinceMs: number | null) => {
    const member = membersById.get(userId)
    const person = personIdentityWords(userId, member)
    const isOther = myUserId === null || userId !== myUserId
    const requestEnd = (what: 'session' | 'pat', id: string) => {
      if (isOther) {
        toggleConfirm(`${what}:${id}`)
      } else {
        setConfirming(null)
        void end(what, id, person)
      }
    }
    return html`
      <section key=${userId} className="ap-card" aria-label=${`구성원 ${person}`} data-person-id=${userId}>
        <div className="ap-acct-row-top">
          <${ShortId} value=${userId} what="구성원 ID" />
          ${member && html`
            <span className=${`ap-badge ap-badge--${member.role === 'admin' ? 'brass' : 'muted'}`} data-role=${member.role}>
              ${ROLE_WORDS[member.role]}
            </span>
          `}
          ${!isOther && html`<span className="ap-badge ap-badge--ok">내 계정</span>`}
        </div>
        ${member && html`<div className="ap-muted mono" data-person-identity=${userId}>${formatIdentity(member.identity)}</div>`}
        ${sessions.length > 0 && html`
          <h3 className="ap-credential-kind ap-muted">로그인 (${sessions.length})</h3>
          <ul className="ap-acct-list">
            ${sessions.map((item) => {
              const target: End = `session:${item.id}`
              const confirm = isOther && confirming === target
                ? html`
                    <${ConfirmEndPanel}
                      message=${confirmSessionWords(person, item)}
                      ending=${running === target}
                      disabled=${running !== null}
                      onConfirm=${() => { void end('session', item.id, person) }}
                      onCancel=${() => setConfirming(null)}
                    />
                  `
                : null
              return html`
                <${SessionRow}
                  key=${item.id}
                  session=${item}
                  recordedSinceMs=${recordedSinceMs}
                  ending=${running === target}
                  disabled=${running !== null}
                  onEnd=${() => requestEnd('session', item.id)}
                  confirm=${confirm}
                />
              `
            })}
          </ul>
        `}
        ${pats.length > 0 && html`
          <h3 className="ap-credential-kind ap-muted">토큰 (${pats.length})</h3>
          <ul className="ap-acct-list">
            ${pats.map((pat) => {
              const target: End = `pat:${pat.id}`
              const confirm = isOther && confirming === target
                ? html`
                    <${ConfirmEndPanel}
                      message=${confirmPatWords(person, pat)}
                      ending=${running === target}
                      disabled=${running !== null}
                      onConfirm=${() => { void end('pat', pat.id, person) }}
                      onCancel=${() => setConfirming(null)}
                    />
                  `
                : null
              const rowContent = html`
                <${PatFacts} pat=${pat} recordedSinceMs=${recordedSinceMs} />
                <${EndButton}
                  ending=${running === target}
                  disabled=${running !== null}
                  onEnd=${() => requestEnd('pat', pat.id)}
                />
              `
              return html`
                <li
                  key=${pat.id}
                  className=${confirm !== null ? 'ap-acct-row ap-acct-row--col' : 'ap-acct-row'}
                  data-pat-id=${pat.id}
                >
                  ${confirm !== null ? html`<div className="ap-acct-row-split">${rowContent}</div>${confirm}` : rowContent}
                </li>
              `
            })}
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
          <${RefreshButton} reading=${loading} onRefresh=${() => { setProblem(null); setReadError(null); return reload() }} />
        </header>
        ${problem !== null && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${problem}</div>`}
        ${shown === null && readError === null && html`<p className="ap-muted">로그인과 토큰을 불러오는 중…</p>`}
        ${readError !== null && html`
          <div className="ap-inline-alert ap-inline-alert--err" role="alert">
            로그인과 토큰을 읽지 못했습니다: ${readError}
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
