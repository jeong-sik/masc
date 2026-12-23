/** A login that is shown inside its row: the page to open, the code to type there, and a field for what the program is sent. */

import { useEffect, useId, useRef, type SyntheticEvent } from 'react'
import { html } from '../../../lib/html'
import { say } from '../words'
import { CopyPress, isFocusLost, OutcomeLines, PageLink, Press } from './connect-parts'
import { shownOf, takesLine, type LoginView } from './login-view'
import type { RowOutcome } from './row-state'

/** Where a person signs in. A program that writes a code, or draws a terminal, does not say that it opened the page. */
function LoginPage({ page, code, drawsScreen }: Pick<LoginView, 'page' | 'code' | 'drawsScreen'>) {
  if (page === null) {
    return html`<p>${code !== null ? say('이 코드로 로그인하세요.', 'Sign in with this code.')
      : drawsScreen ? say('아래 안내에 따라 로그인하세요.', 'Sign in as it says below.')
      : say('로그인을 여는 중입니다.', 'Opening the login.')}</p>`
  }
  if (code === null && !drawsScreen) {
    return html`
      <p>${say('브라우저에 로그인 페이지를 열었습니다. 거기서 로그인하세요.', 'The login page is open in the browser. Sign in there.')}</p>
      <p className="mdl-hint">
        ${say('다른 컴퓨터에서 보고 있으면 이 링크로 여세요:', 'On another computer, open it from here:')}${' '}
        <${PageLink} href=${page}>${say('로그인 페이지', 'Login page')}<//>
      </p>
    `
  }
  return html`
    <p>${code === null ? say('이 페이지를 열어 로그인하세요.', 'Open this page and sign in.') : say('이 페이지를 열어 코드를 넣으세요.', 'Open this page and type the code.')}</p>
    <div className="mdl-form-acts">
      <a className="btn-primary btn-sm" href=${page} target="_blank" rel="noopener noreferrer">${say('로그인 페이지 열기', 'Open the login page')}</a>
    </div>
  `
}

/** Sends a line to the program. The server does not say whether it waits for one, so the words say when to. */
function LineForm({ login, onSay }: { readonly login: LoginView; readonly onSay: (line: string) => void }) {
  const { drawsScreen, sent } = login
  const field = useRef<HTMLInputElement>(null)
  const id = useId()
  const isSending = sent.kind === 'sending'
  const send = () => {
    if (isSending || !field.current) return
    const line = field.current.value.trim()
    // Enter alone says something to a program in a terminal only.
    if (line === '' && !drawsScreen) return field.current.focus()
    field.current.value = ''
    onSay(line)
  }
  return html`
    <form className="mdl-key-form" autoComplete="off" onSubmit=${(event: SyntheticEvent) => { event.preventDefault(); send() }}>
      <label className="mdl-hint" htmlFor=${id}>${drawsScreen
        ? say('위에서 물으면 여기에 적으세요.', 'If it asks for something above, write it here.')
        : say('브라우저가 코드를 보여 주면 여기에 붙여 넣으세요.', 'If the browser shows a code, paste it here.')}</label>
      <div className="mdl-key-line">
        <input id=${id} ref=${field} className="ap-input" type="text" autoComplete="off" autoCapitalize="off" spellCheck=${false} />
        <${Press} isSubmit=${true} isWaiting=${isSending}>${say('보내기', 'Send')}<//>
        ${drawsScreen && html`<${Press} isWaiting=${isSending} onPress=${() => onSay('')}>${say('Enter 누르기', 'Press Enter')}<//>`}
      </div>
      <div role="status">${sent.kind === 'delivered' && !drawsScreen && html`<p className="mdl-hint">${say('보냈습니다.', 'Sent.')}</p>`}</div>
      ${sent.kind === 'not_sent' && html`<p className="ap-field-error" role="alert">${say('보내지 못했습니다.', 'Could not send it.')} ${sent.why}</p>`}
    </form>
  `
}

export function LoginProgress({ login, onSay, onStop }: {
  readonly login: LoginView
  readonly onSay: (line: string) => void
  readonly onStop: () => void
}) {
  const { page, code, drawsScreen } = login
  const shown = shownOf(login)
  const hasField = takesLine(login)
  const holder = useRef<HTMLDivElement>(null)
  // The focus stays with the login. Most people go on in the browser, so the field does not take it.
  useEffect(() => {
    if (holder.current && isFocusLost(holder.current)) holder.current.focus({ preventScroll: true })
  }, [hasField])
  const words = useRef<HTMLPreElement>(null)
  // The last line is what the program asks or turned down, and a long address above it can push it out of sight.
  useEffect(() => { if (words.current && !drawsScreen) words.current.scrollTop = words.current.scrollHeight }, [shown, drawsScreen])
  // It grows as the program goes on.
  useEffect(() => { holder.current?.scrollIntoView({ block: 'nearest' }) }, [page, code, drawsScreen, hasField])
  return html`
    <div ref=${holder} className="mdl-login" tabIndex=${-1}>
      <div className="mdl-login" role="status">
        <${LoginPage} page=${page} code=${code} drawsScreen=${drawsScreen} />
        ${code !== null && html`<p className="mdl-code-line">
          ${say('코드', 'Code')} <code className="mdl-code">${code}</code>
          <${CopyPress} text=${code}>${say('코드 복사', 'Copy the code')}<//>
        </p>`}
      </div>
      ${shown !== '' && html`<pre
        ref=${words} className="mdl-shown" data-screen=${drawsScreen ? 'true' : undefined} role="group" tabIndex=${0}
        aria-label=${say('로그인 프로그램이 보여 주는 글', 'What the login program shows')}
      >${shown}</pre>`}
      ${hasField && html`<${LineForm} login=${login} onSay=${onSay} />`}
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
