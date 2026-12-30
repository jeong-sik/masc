/**
 * The login folders no account uses and the window cannot offer: a login that was given up or signed out of, one whose
 * program is gone, or one more of a login that is offered already. They hold a login or what is left of one, so they can
 * be removed here. They are folded away, as most people come to connect an account.
 */

import { useCallback, useEffect, useRef, useState } from 'react'
import { apiReadOnce, type ApiError } from '../../../core/transport'
import { html } from '../../../lib/html'
import type { Result } from '../../../lib/result'
import { isRecord } from '../../../lib/type-guards'
import { useModels } from '../models-view'
import { clockWords, counted, say } from '../words'
import { Press } from './connect-parts'
import { findsFound, serviceRow, type ConnectSession } from './connect-session'
import type { Connections, Found } from './connections-read'
import type { LoginRemovalGuard } from './kept-logins'
import { LoginRemoval } from './login-removal'

interface LeftLogin {
  readonly service: string
  readonly id: string
  /** In Unix seconds. */
  readonly changedAt: number
  /** Who is signed in there, `null` when the folder does not say it. */
  readonly login: string | null
}

/** The server names the folder of the program, and the window its service. */
const SERVICE_OF: Readonly<Record<string, string>> = { codex: 'codex', claude: 'claude-code' }

function readLeft(raw: unknown): LeftLogin {
  if (!isRecord(raw) || !isRecord(raw.account)) throw new Error('Expected a login folder')
  const { client, account_id: id, modified_at: modifiedAt, account } = raw
  const service = typeof client === 'string' ? SERVICE_OF[client] : undefined
  const changedAt = typeof modifiedAt === 'string' ? Date.parse(modifiedAt) / 1000 : Number.NaN
  if (service === undefined || typeof id !== 'string' || !Number.isFinite(changedAt)) throw new Error('Expected the program, the id and the time of a login folder')
  return { service, id, changedAt, login: account.state === 'read' && typeof account.email === 'string' ? account.email : null }
}

function readAll(raw: unknown): readonly LeftLogin[] {
  if (!isRecord(raw) || !Array.isArray(raw.accounts)) throw new Error('Expected the login folders')
  return raw.accounts.map(readLeft)
}

const fetchLeft = (signal: AbortSignal): Promise<Result<readonly LeftLogin[], ApiError>> =>
  apiReadOnce({ method: 'GET', path: '/api/v1/setup/host-accounts/unused', cache: 'no-store' }, { decode: readAll, signal })

const asFound = ({ service, id, login }: LeftLogin, { services }: Connections): Found => ({
  service,
  label: services.find((one) => one.service === service)?.label ?? service,
  way: { kind: 'kept_login', id },
  login,
  sameLoginAs: [],
})

function LeftRow({ left, found, guard, onLook }: { readonly left: LeftLogin; readonly found: Found; readonly guard: LoginRemovalGuard; readonly onLook: () => void }) {
  const { now } = useModels()
  /** `kept` once the person has been asked, and keeps it. */
  const [removal, setRemoval] = useState<'asks' | 'kept' | 'removed' | null>(null)
  if (removal === 'removed') return null
  const when = clockWords(left.changedAt, now)
  const says = left.login === null
    ? say(`로그인한 사람을 알 수 없습니다. 마지막으로 바뀐 때: ${when.ko}`, `It does not say who is signed in. Last changed: ${when.en}`)
    : say(`${left.login} 로그인이 남아 있습니다. 마지막으로 바뀐 때: ${when.ko}`, `The login of ${left.login} is still there. Last changed: ${when.en}`)
  return html`
    <li className="mdl-way" data-testid="connect-left">
      <div className="mdl-way-line">
        <div className="mdl-way-what">
          <span className="mdl-way-name">${found.label}</span>
          <span className="mdl-hint">${says}</span>
        </div>
        ${removal !== 'asks' && html`
          <${Press}
            look="quiet" label=${say(`로그인 삭제: ${found.label}, ${says}`, `Remove the login: ${found.label}, ${says}`)}
            takesFocus=${removal === 'kept'} onPress=${() => setRemoval('asks')}
          >${say('로그인 삭제', 'Remove the login')}<//>
        `}
      </div>
      ${removal === 'asks' && html`<${LoginRemoval}
        found=${found} guard=${guard} onRemoved=${() => setRemoval('removed')} onLook=${onLook} onKeep=${() => setRemoval('kept')}
      />`}
    </li>
  `
}

export function LeftLogins({ session, connections, query }: { readonly session: ConnectSession; readonly connections: Connections; readonly query: string }) {
  const [read, setRead] = useState<Result<readonly LeftLogin[], ApiError> | null>(null)
  const [isOpen, setIsOpen] = useState(false)
  const reading = useRef<AbortController | null>(null)
  const mountedRef = useRef(true)
  const look = useCallback(async () => {
    if (!mountedRef.current) return
    reading.current?.abort()
    const mine = new AbortController()
    reading.current = mine
    const confirmRemoval = session.loginRemoval.confirmAfterRead()
    const answer = await fetchLeft(mine.signal)
    if (mountedRef.current && reading.current === mine) {
      if (answer.ok) confirmRemoval(answer.value)
      setRead(answer)
    }
  }, [session])
  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      reading.current?.abort()
      reading.current = null
    }
  }, [])
  // What is offered above changes with each look, and what is left over with it.
  useEffect(() => { void look() }, [look, connections])
  if (read === null) return null
  if (!read.ok) {
    return html`
      <div className="mdl-note">
        <p className="mdl-note-text" role="alert">${say('남은 로그인 폴더를 읽지 못했습니다.', 'Could not read the login folders that are left.')} ${read.error.message}</p>
        <div className="mdl-note-acts"><${Press} onPress=${() => { void look() }}>${say('다시 불러오기', 'Reload')}<//></div>
      </div>
    `
  }
  const isOffered = ({ service, id }: LeftLogin) => connections.found.some((one) => one.service === service && one.way.kind === 'kept_login' && one.way.id === id)
  const rows = read.value
    .filter((left) => !isOffered(left))
    .map((left) => ({ left, found: asFound(left, connections) }))
    .filter(({ found }) => findsFound(query, found))
  if (rows.length === 0) return null
  return html`
    <section className="mdl-connect-part">
      <button type="button" className="mdl-fold" aria-expanded=${isOpen ? 'true' : 'false'} onClick=${() => setIsOpen(!isOpen)}>
        ${isOpen
          ? say('쓰지 않는 로그인 폴더 접기', 'Hide the login folders nobody uses')
          : say(`쓰지 않는 로그인 폴더 ${rows.length}개 보기`, `Show ${counted(rows.length, 'login folder')} nobody uses`)}
      </button>
      ${isOpen && html`
        <p className="mdl-hint">${say(
          '끝내지 못했거나, 로그아웃했거나, 그 프로그램이 이 컴퓨터에 없거나, 위에 이미 있는 로그인입니다. 여기서는 삭제만 합니다.',
          'A login that was not finished, was signed out of, whose program is not on this computer, or that is there above already. Here they can only be removed.',
        )}</p>
        <ul className="mdl-ways">
          ${rows.map(({ left, found }) => html`<${LeftRow}
            key=${`${left.service}/${left.id}`} left=${left} found=${found} guard=${session.loginRemoval}
            onLook=${() => {
              session.flow.forgetLogin(serviceRow(found))
              void look()
              void session.lookAgain()
            }}
          />`)}
        </ul>
      `}
    </section>
  `
}
