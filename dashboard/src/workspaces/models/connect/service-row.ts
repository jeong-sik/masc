/** A service a person can connect an account of. Pressed, it unfolds to what that takes, and nothing else opens for it. */

import { useEffect, useId, useRef, useState, type KeyboardEvent, type ReactNode } from 'react'
import { resolveCopy } from '../../../lib/copy'
import { html } from '../../../lib/html'
import { isDismissEscape } from '../../../lib/keyboard'
import { ShellIcon } from '../../../shell/icons'
import { serviceNamed } from '../model-types'
import { useModels } from '../models-view'
import { askedOf } from '../standing-words'
import { counted, say } from '../words'
import { BusyLine, OutcomeLines, PageLink, Press, TerminalLogin, useFocusAfter } from './connect-parts'
import { planFor, planWords, turnWords, type Picked } from './connect-plan'
import { OWN_SERVER_ROW, serviceRow, type ConnectSession } from './connect-session'
import type { WayIn } from './connect-account'
import type { ConnectableService, OwnServer } from './connections-read'
import { AddressForm, KeyForm } from './key-forms'
import { LoginForm } from './login-form'
import { LookAgain, Misdirected } from './misdirected'
import { PerhapsMine } from './perhaps-mine'
import { PlanLine } from './plan-line'
import { RowResult } from './row-result'
import { IDLE, ofForm, type RowState } from './row-state'
import type { LoginInput } from './sign-in'
import { AccountAgain, WaitingAccounts, waitingWords } from './waiting-accounts'

function wayWords({ way, installed, takesAnother }: ConnectableService): string {
  if (installed === false) return say('이 컴퓨터에 없습니다', 'Not on this computer')
  if (!takesAnother) return say('이미 연결했습니다', 'Connected already')
  switch (way.kind) {
    case 'login':
      return say('브라우저로 로그인', 'Sign in with the browser')
    case 'terminal':
      return say('터미널에서 로그인', 'Sign in from a terminal')
    case 'key':
      return say('키 붙여 넣기', 'Paste a key')
    case 'open':
      return say('키 없이 연결', 'Takes no key')
  }
}

const accountsWords = (count: number): string | null => (count === 0 ? null : say(`계정 ${count}개`, counted(count, 'account')))

type BodyKind = 'absent' | 'only_one' | 'ways_in' | 'address'

function Fold({ session, row, state, label, side, connectable, body: kind, children }: {
  readonly session: ConnectSession
  readonly row: string
  readonly state: RowState
  readonly label: string
  readonly side: readonly (string | null)[]
  /** `undefined` for a server of one's own. */
  readonly connectable?: ConnectableService
  /** What it unfolds to. */
  readonly body: BodyKind
  readonly children: ReactNode
}) {
  const { stored } = useModels()
  const item = useRef<HTMLLIElement>(null)
  const head = useRef<HTMLButtonElement>(null)
  const body = useRef<HTMLDivElement>(null)
  const bodyId = useId()
  const perhaps = state.outcome?.kind === 'perhaps' ? state.outcome : null
  const isOpen = session.unfolded.value === row && perhaps === null
  const connected = state.account
  // A service is known by its name. Of the servers of one's own, each has the name it was given.
  const resultLabel = connectable ? label : stored.services.flatMap(({ accounts }) => accounts).find(({ name }) => name === connected?.name)?.label ?? label
  // The focus goes to the first thing there is to do in it, and all of it comes into sight.
  useEffect(() => {
    if (!isOpen) return
    body.current?.querySelector<HTMLElement>('input, button, a[href]')?.focus({ preventScroll: true })
    item.current?.scrollIntoView({ block: 'nearest' })
  }, [isOpen, kind])
  useFocusAfter(connected !== null, item, '.mdl-way-head')
  useFocusAfter(state.phase.kind === 'busy', item, '.mdl-way-head')
  useFocusAfter(connectable !== undefined && connectable.misdirectedAccounts.length > 0, item, '.mdl-way-head')
  return html`
    <li ref=${item} className="mdl-way" data-open=${isOpen ? 'true' : undefined} data-row=${row} data-testid="connect-service">
      <button
        ref=${head} type="button" className="mdl-way-head" aria-expanded=${isOpen ? 'true' : 'false'} aria-controls=${isOpen ? bodyId : undefined}
        onClick=${() => session.unfold(isOpen ? null : row)}
      >
        <span className="mdl-way-name">${label}</span>
        <span className="mdl-way-side">${side.filter((part) => part !== null).map((part) => html`<span key=${part}>${part}</span>`)}</span>
        <${ShellIcon} name="chevron" size=${14} />
      </button>
      ${connected && html`<${RowResult} flow=${session.flow} row=${row} state=${state} account=${connected} label=${resultLabel} connectable=${connectable} />`}
      ${perhaps && html`<${PerhapsMine} flow=${session.flow} row=${row} outcome=${perhaps} />`}
      ${!isOpen && connected === null && perhaps === null && html`
        ${state.phase.kind === 'busy' && html`<div role="status"><${BusyLine} phase=${state.phase} /></div>`}
        <${OutcomeLines} outcome=${state.outcome} />
      `}
      ${isOpen && html`
        <div
          id=${bodyId} ref=${body} className="mdl-way-body"
          onKeyDown=${(event: KeyboardEvent) => {
            if (!isDismissEscape(event)) return
            // The window closes by the same key. Here it only folds the row.
            event.preventDefault()
            event.stopPropagation()
            session.unfold(null)
            head.current?.focus()
          }}
        >${children}</div>
      `}
    </li>
  `
}

/** Its program is not on the computer the server runs on. */
function NotHere({ session, service }: { readonly session: ConnectSession; readonly service: ConnectableService }) {
  return html`
    <p>${say(
      `이 컴퓨터에 ${service.label} 프로그램이 없습니다. 설치한 뒤 다시 찾으세요.`,
      `${service.label} is not on this computer. Install it, then look again.`,
    )}</p>
    <div className="mdl-form-acts">
      <${LookAgain} session=${session} look="primary" />
      ${service.page !== null && html`<${PageLink} href=${service.page}>${say('설치 안내', 'How to install it')}<//>`}
    </div>
  `
}

interface ServiceBodyProps {
  readonly session: ConnectSession
  readonly service: ConnectableService
  readonly state: RowState
}

/** It keeps one login. Another one would take its place, so the account that is here signs in again instead. */
function OnlyOne({ session, service }: ServiceBodyProps) {
  const { stored } = useModels()
  const named = serviceNamed(stored, service.service)
  if (service.way.kind === 'open') return html`<p>${say('이 서버는 이미 연결했습니다.', 'This server is connected already.')}</p>`
  const misdirected = html`<${Misdirected} session=${session} service=${service} />`
  const accounts = named?.accounts.filter(({ name }) => !service.misdirectedAccounts.includes(name)) ?? []
  const account = accounts.find(({ name }) => name === session.account) ?? accounts.find((one) => named && askedOf(named.kind, one)) ?? accounts[0]
  if (!named || !account) return misdirected
  const asked = askedOf(named.kind, account)
  return html`
    ${misdirected}
    <p>${asked === null
      ? say('로그인은 하나만 둘 수 있습니다. 바꾸려면 그 계정에서 다시 로그인하세요.', 'It keeps one login. To change it, sign in again to that account.')
      : waitingWords(stored, named.kind, account, asked)}</p>
    <${AccountAgain} flow=${session.flow} service=${named} account=${account} connectable=${service} />
  `
}

function WaysIn({ session, service, state }: ServiceBodyProps) {
  const { stored } = useModels()
  const [picked, setPicked] = useState<Picked | null>(null)
  const { flow } = session
  const row = serviceRow(service)
  const plan = planFor(stored, service, picked)
  const what = { plan, first: service.suggested }
  const isWaiting = state.phase.kind === 'busy'
  const login = state.phase.kind === 'signing_in' ? state.phase.login : null
  const signIn = () => { void flow.signIn(row, service.service, what) }
  const connect = (way: WayIn) => { void flow.connect(row, { ...what, connecting: { service: service.service, with: way } }) }
  const named = serviceNamed(stored, service.service)
  const connecting = say('연결하는 중', 'Connecting')
  const { way } = service
  return html`
    <${WaitingAccounts} session=${session} services=${named ? [named] : []} connectable=${service} />
    ${way.kind === 'key' && html`<${KeyForm}
      asks=${named && named.accounts.length > 0 ? say('더 연결할 계정의 키', 'The key of another account') : undefined} outcome=${state.outcome} isWaiting=${isWaiting} page=${service.page} press=${say('연결', 'Connect')} waits=${connecting} onKey=${(key: string) => connect({ key })}
    />`}
    ${way.kind === 'login' && html`<${LoginForm}
      connects=${true} login=${login} outcome=${state.outcome} isWaiting=${isWaiting}
      press=${state.finishedLogin === null ? say('로그인', 'Sign in') : say('연결', 'Connect')}
      onStart=${signIn} onAnew=${state.finishedLogin === null ? null : () => { flow.forgetLogin(row); signIn() }}
      onSay=${(input: LoginInput) => { void flow.say(row, input) }} onStop=${() => flow.stopSignIn(row)}
    />`}
    ${way.kind === 'terminal' && html`<${TerminalLogin} command=${way.command} />`}
    ${(way.kind === 'terminal' || way.kind === 'open') && html`
      <div className="mdl-form-acts">
        <${Press} look="primary" saves=${true} isWaiting=${isWaiting} waits=${connecting} onPress=${() => connect(way.kind === 'open' ? {} : { own_login: true })}>${
          way.kind === 'open' ? say('연결', 'Connect') : say('로그인했습니다', 'I have signed in')
        }<//>
      </div>
      <${OutcomeLines} outcome=${state.outcome} isWaiting=${isWaiting} />
    `}
    ${login === null && html`<${PlanLine}
      settings=${stored} placeable=${service} plan=${plan} turn=${turnWords(stored, service.service, plan)} picked=${picked} onPick=${setPicked}
    />`}
  `
}

const BODIES = { absent: NotHere, only_one: OnlyOne, ways_in: WaysIn } as const

export function ServiceRow({ session, service }: { readonly session: ConnectSession; readonly service: ConnectableService }) {
  const row = serviceRow(service)
  const state = session.flow.rows.value.get(row) ?? IDLE
  const kind = service.installed === false ? 'absent' : service.takesAnother ? 'ways_in' : 'only_one'
  const Body = BODIES[kind]
  return html`
    <${Fold}
      session=${session} row=${row} state=${state} label=${service.label} connectable=${service} body=${kind}
      side=${[accountsWords(service.connected), wayWords(service)]}
    >
      <${Body} session=${session} service=${service} state=${ofForm(state)} />
    <//>
  `
}

/** Which models it has is known once it is connected. */
const ALONE = { kind: 'left_out' } as const

export function OwnServerRow({ session, server }: { readonly session: ConnectSession; readonly server: OwnServer }) {
  const { stored } = useModels()
  const listed = session.look.value.connections?.services ?? []
  const own = stored.services.filter(({ name }) => !listed.some(({ service }) => service === name))
  const state = session.flow.rows.value.get(OWN_SERVER_ROW) ?? IDLE
  return html`
    <${Fold}
      session=${session} row=${OWN_SERVER_ROW} state=${state} label=${say('내 서버', 'Your own server')} body="address"
      side=${[accountsWords(server.connected), say('주소 적기', 'Write its address')]}
    >
      <${WaitingAccounts} session=${session} services=${own} connectable=${undefined} />
      <${AddressForm}
        outcome=${ofForm(state).outcome} isWaiting=${ofForm(state).phase.kind !== 'idle'}
        onServer=${(address: { readonly address: string; readonly key: string | null }, name: string) => {
          void session.flow.connect(OWN_SERVER_ROW, { connecting: { with: address, label: name }, plan: ALONE, first: null })
        }}
      />
      <p className="mdl-hint">${resolveCopy(planWords(stored, ALONE))}</p>
    <//>
  `
}
