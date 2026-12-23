/** A login that is shown inside its row: the page to open, the code to type there, and a field for what the program asks. */

import { useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { html } from '../../../lib/html'
import { say } from '../words'
import { CopyPress, isFocusLost, OutcomeLines, PageLink, Press } from './connect-parts'
import type { LoginView } from './login-view'
import type { RowOutcome } from './row-state'

export function LoginProgress({ login, onSay, onStop }: {
  readonly login: LoginView
  readonly onSay: (line: string) => void
  readonly onStop: () => void
}) {
  const { page, code, shown, asks, unsent } = login
  // Once it has asked for a line, the field stays: it does so again as soon as it has read one.
  const [hasAsked, setHasAsked] = useState(false)
  if (asks && !hasAsked) setHasAsked(true)
  const holder = useRef<HTMLDivElement>(null)
  const field = useRef<HTMLInputElement>(null)
  // The focus follows the login, first to where it is shown and then to the field, unless the person is elsewhere.
  useEffect(() => {
    if (holder.current && isFocusLost(holder.current)) holder.current.focus({ preventScroll: true })
  }, [])
  useEffect(() => {
    if (hasAsked && holder.current && (isFocusLost(holder.current) || holder.current.contains(document.activeElement))) field.current?.focus({ preventScroll: true })
  }, [hasAsked])
  // It grows as the program goes on.
  useEffect(() => { holder.current?.scrollIntoView({ block: 'nearest' }) }, [page, code, hasAsked])
  return html`
    <div ref=${holder} className="mdl-login" tabIndex=${-1}>
      <div role="status">
        <p>${page === null
          ? say('로그인을 여는 중입니다.', 'Opening the login.')
          : say('브라우저에 로그인 페이지를 열었습니다. 거기서 로그인하세요.', 'The login page is open in the browser. Sign in there.')}</p>
        ${code !== null && html`<p className="mdl-code-line">
          ${say('그 페이지에 넣을 코드', 'The code to type there')} <code className="mdl-code">${code}</code>
          <${CopyPress} text=${code}>${say('코드 복사', 'Copy the code')}<//>
        </p>`}
      </div>
      ${page !== null && html`<p className="mdl-hint">
        ${say('다른 컴퓨터에서 보고 있으면 이 링크로 여세요:', 'On another computer, open it from here:')}${' '}
        <${PageLink} href=${page}>${say('로그인 페이지', 'Login page')}<//>
      </p>`}
      ${shown !== '' && html`<pre className="mdl-shown" role="group" tabIndex=${0} aria-label=${say('로그인 프로그램이 보여 주는 글', 'What the login program shows')}>${shown}</pre>`}
      ${hasAsked && html`
        <form
          className="mdl-key-line" autoComplete="off"
          onSubmit=${(event: SyntheticEvent) => {
            event.preventDefault()
            if (!asks || !field.current) return
            onSay(field.current.value)
            field.current.value = ''
          }}
        >
          <input
            ref=${field} className="ap-input" type="text" autoComplete="off" autoCapitalize="off" spellCheck=${false}
            aria-label=${say('로그인 프로그램에 보낼 글', 'What to send to the login program')}
            placeholder=${say('위에서 물으면 여기에 적으세요', 'If it asks above, write it here')}
          />
          <${Press} isSubmit=${true} isWaiting=${!asks}>${say('보내기', 'Send')}<//>
        </form>
      `}
      ${unsent !== null && html`<p className="ap-field-error" role="alert">${say('보내지 못했습니다.', 'Could not send it.')} ${unsent}</p>`}
      <div className="mdl-form-acts"><${Press} onPress=${onStop}>${say('그만두기', 'Stop')}<//></div>
    </div>
  `
}

/** Starts a login, and shows it while it runs. */
export function LoginForm({ press, connects = false, login, outcome, isWaiting = false, onStart, onAnew = null, onSay, onStop }: {
  readonly press: string
  /** Once it is done it connects an account. Signing in again changes nothing in the settings. */
  readonly connects?: boolean
  /** `null` while none runs. */
  readonly login: LoginView | null
  readonly outcome: RowOutcome | null
  /** The login is over, and the account it is for is being connected. */
  readonly isWaiting?: boolean
  readonly onStart: () => void
  /** Signs in once more where `onStart` goes on from a login that was done. */
  readonly onAnew?: (() => void) | null
  readonly onSay: (line: string) => void
  readonly onStop: () => void
}) {
  const holder = useRef<HTMLDivElement>(null)
  const isRunning = login !== null
  // The button takes the focus when the row unfolds, and has it back once a login is over.
  useEffect(() => {
    if (!isRunning && holder.current && isFocusLost(holder.current)) holder.current.querySelector('button')?.focus()
  }, [isRunning])
  return html`
    <div ref=${holder} className="mdl-login">
      ${login
        ? html`<${LoginProgress} login=${login} onSay=${onSay} onStop=${onStop} />`
        : html`
          <div className="mdl-form-acts">
            <${Press} look="primary" saves=${connects} isWaiting=${isWaiting} waits=${say('연결하는 중', 'Connecting')} onPress=${onStart}>${
              outcome?.kind === 'undone' ? say('다시 시도', 'Try again') : press
            }<//>
            ${onAnew && html`<${Press} saves=${connects} isWaiting=${isWaiting} onPress=${onAnew}>${say('새로 로그인', 'Sign in anew')}<//>`}
          </div>
          <${OutcomeLines} outcome=${outcome} isWaiting=${isWaiting} />
        `}
    </div>
  `
}
