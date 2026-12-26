/** Accounts that are here already: one signs in again, or gets another key. A new login would only add an account beside it. */

import { resolveCopy } from '../../../lib/copy'
import { html } from '../../../lib/html'
import type { ModelAccount, ModelService, ModelSettings } from '../model-types'
import { useModels } from '../models-view'
import { askedOf } from '../standing-words'
import { accountName, say } from '../words'
import type { ConnectFlow } from './connect-flow'
import { OutcomeLines, Press, ProgramKey, TerminalLogin } from './connect-parts'
import { accountRow, type ConnectSession } from './connect-session'
import type { ConnectableService } from './connections-read'
import { KeyForm } from './key-forms'
import { LoginForm } from './login-form'
import { Misdirected } from './misdirected'
import { RowResult } from './row-result'
import { IDLE } from './row-state'
import type { LoginInput } from './sign-in'
import { wayBackIn } from './way-back-in'

/** Why the account waits for a person. */
export function waitingWords(settings: ModelSettings, kind: ModelService['kind'], { name, standing }: ModelAccount, asked: 'login' | 'key'): string {
  const { ko, en } = accountName(settings, name)
  if (asked === 'login') return say(`${ko} 계정은 로그인이 필요합니다.`, `The ${en} needs you to sign in.`)
  // What a program goes by instead of a login can also be a token, or the switch to a cloud provider.
  return kind === 'CLIENT' && standing?.cause !== 'KEY_MISSING'
    ? say(`${ko} 계정이 거절됐습니다.`, `The ${en} was refused.`)
    : say(`${ko} 계정에는 맞는 키가 없습니다.`, `The ${en} has no key that works.`)
}

/** Lets one account in again, and says whether it answers then. */
export function AccountAgain({ flow, service, account, connectable }: {
  readonly flow: ConnectFlow
  readonly service: ModelService
  readonly account: ModelAccount
  /** Its service as it can be connected. `undefined` for a server of one's own. */
  readonly connectable: ConnectableService | undefined
}) {
  const { stored } = useModels()
  const { name } = account
  const row = accountRow(name)
  const state = flow.rows.value.get(row) ?? IDLE
  const { phase, outcome } = state
  if (state.account) {
    return html`<${RowResult} flow=${flow} row=${row} state=${state} account=${state.account} label=${resolveCopy(accountName(stored, name))} connectable=${connectable} />`
  }
  const back = wayBackIn(service, account)
  switch (back.kind) {
    case 'login':
      return html`<${LoginForm}
        login=${phase.kind === 'signing_in' ? phase.login : null} outcome=${outcome} press=${say('다시 로그인', 'Sign in again')}
        onStart=${() => { void flow.signInAgain(row, name) }} onSay=${(input: LoginInput) => { void flow.say(row, input) }} onStop=${() => flow.stopSignIn(row)}
      />`
    case 'terminal':
      return html`
        <${TerminalLogin} command=${back.command} />
        <div className="mdl-form-acts"><${Press} look="primary" onPress=${() => { void flow.ask(row, name) }}>${say('로그인했습니다', 'I have signed in')}<//></div>
        <${OutcomeLines} outcome=${outcome} />
      `
    case 'key_of_program':
      return html`
        <${ProgramKey} />
        <div className="mdl-form-acts"><${Press} look="primary" onPress=${() => { void flow.ask(row, name) }}>${say('다시 불러 보기', 'Try it again')}<//></div>
        <${OutcomeLines} outcome=${outcome} />
      `
    case 'key':
      return html`<${KeyForm}
        asks=${say(`「${account.label}」 계정의 새 키`, `The new key of “${account.label}”`)} outcome=${outcome} isWaiting=${phase.kind === 'busy'} page=${connectable?.page ?? null}
        press=${say('키 바꾸기', 'Replace the key')} waits=${say('바꾸는 중', 'Replacing')} onKey=${(key: string) => flow.replaceKey(row, name, key)}
      />`
  }
}

/**
 * The accounts of these services that wait for a person, the one the window was opened for, and those that were let in
 * again just now. Nobody can sign in to one whose command finds no program.
 */
export function WaitingAccounts({ session, services, connectable }: {
  readonly session: ConnectSession
  readonly services: readonly ModelService[]
  readonly connectable: ConnectableService | undefined
}) {
  const { stored } = useModels()
  const { flow } = session
  const rows = flow.rows.value
  const isNamed = ({ name }: ModelAccount): boolean => name === session.account
  const misdirected = connectable?.misdirectedAccounts ?? []
  const waiting = services
    .flatMap((service) => service.accounts.flatMap((account) => {
      const asked = askedOf(service.kind, account)
      const row = rows.get(accountRow(account.name))
      const isShown = misdirected.includes(account.name) ? row?.account != null : asked !== null || isNamed(account) || row !== undefined
      return isShown ? [{ service, account, asked }] : []
    }))
    .sort((a, b) => Number(isNamed(b.account)) - Number(isNamed(a.account)))
  if (waiting.length + misdirected.length === 0) return null
  return html`
    ${connectable && html`<${Misdirected} session=${session} service=${connectable} />`}
    ${waiting.length > 0 && html`<ul className="mdl-waiting">${waiting.map(({ service, account, asked }) => html`
      <li key=${account.name}>
        ${!rows.get(accountRow(account.name))?.account && html`<p>${
          asked === null ? resolveCopy(accountName(stored, account.name)) : waitingWords(stored, service.kind, account, asked)
        }</p>`}
        <${AccountAgain} flow=${flow} service=${service} account=${account} connectable=${connectable} />
      </li>
    `)}</ul>`}
    <h4>${say('계정 하나 더 연결', 'Connect another account')}</h4>
  `
}
