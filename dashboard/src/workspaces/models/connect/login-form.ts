/** A login that is shown inside its row: the page to open, the code to type there, and a field for what the program is sent. */

import { useEffect, useId, useRef, type KeyboardEvent, type SyntheticEvent } from 'react'
import { html } from '../../../lib/html'
import { isImeComposing } from '../../../lib/keyboard'
import { say } from '../words'
import { CopyPress, isFocusLost, OutcomeLines, PageLink, Press } from './connect-parts'
import { shownOf, takesLine, type LoginView } from './login-view'
import type { RowOutcome } from './row-state'
import type { LoginInput } from './sign-in'

/** Where a person signs in. A program that writes a code, or draws a terminal, does not say that it opened the page. */
function LoginPage({ login }: { readonly login: LoginView }) {
  const { page, code, drawsScreen } = login
  if (page === null) {
    return html`<p>${code !== null ? say('이 코드로 로그인하세요.', 'Sign in with this code.')
      : drawsScreen || shownOf(login) !== '' ? say('아래 안내에 따라 로그인하세요.', 'Sign in as it says below.')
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

interface LineProps {
  readonly login: LoginView
  readonly onSay: (input: LoginInput) => void
}

/** Sends a line to the program. The server does not say whether it waits for one, so the words say when to. */
function LineForm({ login: { drawsScreen, sent }, onSay }: LineProps) {
  const field = useRef<HTMLInputElement>(null)
  /** What of the field was sent. It stays there until it has arrived, so that nobody has to look for it again. */
  const out = useRef('')
  const id = useId()
  const errId = useId()
  useEffect(() => {
    // It can arrive after the press was called a failure. What arrives after a key was sent is that key.
    if (sent.kind === 'delivered' && field.current?.value === out.current) field.current.value = ''
    if (sent.kind === 'delivered' || (sent.kind === 'sending' && sent.what === 'key')) out.current = ''
  }, [sent])
  const send = () => {
    if (sent.kind === 'sending' || sent.kind === 'unconfirmed' || !field.current) return
    const line = field.current.value.trim()
    if (line === '') return field.current.focus()
    out.current = field.current.value
    onSay({ kind: 'text', text: line })
  }
  const hasError = sent.kind === 'not_sent' || sent.kind === 'unconfirmed'
  return html`
    <form className="mdl-key-form" autoComplete="off" onSubmit=${(event: SyntheticEvent) => { event.preventDefault(); send() }}>
      <label className="mdl-hint" htmlFor=${id}>${drawsScreen
        ? say('위에서 물으면 여기에 적으세요.', 'If it asks for something above, write it here.')
        : say('브라우저가 코드를 보여 주면 여기에 붙여 넣으세요.', 'If the browser shows a code, paste it here.')}</label>
      <div className="mdl-key-line">
        <input
          id=${id}
          ref=${field}
          className="ap-input"
          type="text"
          autoComplete="off"
          autoCapitalize="off"
          spellCheck=${false}
          aria-describedby=${hasError ? errId : undefined}
        />
        <${Press} isSubmit=${true} isWaiting=${sent.kind === 'sending' || sent.kind === 'unconfirmed'}>${say('보내기', 'Send')}<//>
      </div>
      ${sent.kind === 'unconfirmed' && html`<p id=${errId} className="ap-field-error" role="alert">${say('입력 접수를 확인하지 못했습니다. 프로그램의 응답을 기다려 주세요.', 'Input unconfirmed. Waiting for the program to respond.')}</p>`}
      ${sent.kind === 'not_sent' && html`<p id=${errId} className="ap-field-error" role="alert">${say('보내지 못했습니다.', 'Could not send it.')} ${sent.why}</p>`}
    </form>
  `
}

const KEYS = { ArrowUp: 'up', ArrowDown: 'down', Enter: 'enter' } as const
type Key = (typeof KEYS)[keyof typeof KEYS]

/** Sends the keys one after the other as they were pressed. A lost one would leave a menu on another line than the person counts on. */
function useKeys({ login: { sent }, onSay }: LineProps): (key: Key) => void {
  const waiting = useRef<Key[]>([])
  useEffect(() => {
    if (sent.kind === 'not_sent' || sent.kind === 'unconfirmed') waiting.current = []
    const next = sent.kind === 'delivered' ? waiting.current.shift() : undefined
    if (next) onSay({ kind: 'key', key: next })
  }, [sent, onSay])
  return (key) => {
    if (sent.kind === 'unconfirmed') return
    if (sent.kind === 'sending') waiting.current.push(key)
    else onSay({ kind: 'key', key })
  }
}

/** The key a press on the keyboard is for the program. A button and a field keep what they need for themselves. */
function keyFor(event: KeyboardEvent): Key | null {
  const { key, target, repeat, altKey, ctrlKey, metaKey, shiftKey } = event
  if (!(key === 'ArrowUp' || key === 'ArrowDown' || key === 'Enter') || altKey || ctrlKey || metaKey || shiftKey || isImeComposing(event)) return null
  const isEmpty = !(target instanceof HTMLInputElement) || target.value === ''
  // Held down since it started the login, Enter would choose the first line of a menu nobody has read.
  const mayEnter = !repeat && !(target instanceof HTMLButtonElement || target instanceof HTMLAnchorElement)
  return isEmpty && (key !== 'Enter' || mayEnter) ? KEYS[key] : null
}

function SentLine({ sent, drawsScreen }: Pick<LoginView, 'sent' | 'drawsScreen'>) {
  if (sent.kind === 'sending') return say('보내는 중입니다.', 'Sending it.')
  // A terminal shows by itself what came of it.
  return sent.kind === 'delivered' && !drawsScreen ? say('보냈습니다.', 'Sent.') : null
}

export function LoginProgress({ login, onSay, onStop }: LineProps & { readonly onStop: () => void }) {
  const { page, code, drawsScreen } = login
  const shown = shownOf(login)
  const hasField = takesLine(login)
  const hasKeys = hasField && drawsScreen
  const press = useKeys({ login, onSay })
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
  const onKeyDown = (event: KeyboardEvent) => {
    const key = keyFor(event)
    if (key === null) return
    event.preventDefault()
    // What a held key adds while one is on its way would go on after it is let go, and move the line an Enter is meant for.
    if (!event.repeat || login.sent.kind !== 'sending') press(key)
  }
  return html`
    <div ref=${holder} className="mdl-login" tabIndex=${-1} onKeyDown=${hasKeys ? onKeyDown : undefined}>
      <div className="mdl-login" role="status">
        <${LoginPage} login=${login} />
        ${code !== null && html`<p className="mdl-code-line">
          ${say('코드', 'Code')} <code className="mdl-code">${code}</code>
          <${CopyPress} text=${code}>${say('코드 복사', 'Copy the code')}<//>
        </p>`}
      </div>
      ${shown !== '' && html`<pre
        ref=${words} className="mdl-shown" data-screen=${drawsScreen ? 'true' : undefined} role="group" tabIndex=${0}
        aria-label=${say('로그인 프로그램이 보여 주는 글', 'What the login program shows')}
      >${shown}</pre>`}
      ${hasKeys && html`<div className="mdl-form-acts mdl-keys" role="group" aria-label=${say('프로그램에서 고르기', 'Choose in the program')}>
        <${Press} onPress=${() => press('up')}>${say('위', 'Up')}<//>
        <${Press} onPress=${() => press('down')}>${say('아래', 'Down')}<//>
        <${Press} onPress=${() => press('enter')}>Enter<//>
      </div>`}
      ${hasField && html`<${LineForm} login=${login} onSay=${onSay} />`}
      <div className="mdl-form-acts">
        <${Press} onPress=${onStop}>${say('그만두기', 'Stop')}<//>
        <span className="mdl-hint" role="status">${hasField && html`<${SentLine} sent=${login.sent} drawsScreen=${drawsScreen} />`}</span>
      </div>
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
  readonly onSay: (input: LoginInput) => void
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
