/** Small parts the rows of the connect window share. */

import { useEffect, useRef, type KeyboardEvent as ReactKeyboardEvent, type MouseEvent, type ReactNode, type RefObject } from 'react'
import { useCopyFeedback } from '../../../components/common/use-copy-feedback'
import { resolveCopy, type BilingualCopy } from '../../../lib/copy'
import { html } from '../../../lib/html'
import type { ModelSettings } from '../model-types'
import { modelsRead } from '../models-read'
import { useModels } from '../models-view'
import { accountName, say, UNHEARD } from '../words'
import { connectRefusalWords } from './connect-refusals'
import type { Act, Phase, RowOutcome, Undone } from './row-state'
import { OVERTAKEN } from './the-account-shown'

export interface PressProps {
  readonly look?: 'primary' | 'ghost' | 'quiet'
  /** Pressing does nothing while it waits. It stays able to have the focus, which a disabled button would lose. */
  readonly isWaiting?: boolean
  /** Its words while it waits. Both take the same room, so the button keeps its size. */
  readonly waits?: string
  /** What it does is saved, and one thing is saved at a time. */
  readonly saves?: boolean
  readonly isSubmit?: boolean
  readonly takesFocus?: boolean
  /** What it is for, where the words alone do not say of which row. */
  readonly label?: string
  readonly onKeyDown?: (event: ReactKeyboardEvent<HTMLButtonElement>) => void
  readonly onPress?: (event: MouseEvent) => void
  readonly children: ReactNode
}

const LOOKS = { primary: 'btn-primary btn-sm', ghost: 'btn-ghost btn-sm', quiet: 'mdl-quiet' } as const

export function Press({ look = 'ghost', isWaiting = false, waits, saves = false, isSubmit = false, takesFocus = false, label, onKeyDown, onPress, children }: PressProps) {
  const { canChange, isUnheard } = useModels()
  const isOff = isWaiting || (saves && !canChange)
  // While nobody knows whether it is saved, it is not shown as going on.
  const isAtIt = isWaiting && !(saves && isUnheard)
  return html`
    <button
      type=${isSubmit ? 'submit' : 'button'} className=${waits === undefined ? LOOKS[look] : `${LOOKS[look]} mdl-save`} autoFocus=${takesFocus}
      aria-label=${isAtIt ? undefined : label} aria-disabled=${isOff ? 'true' : undefined} onKeyDown=${onKeyDown} onClick=${isOff ? undefined : onPress}
    >${waits === undefined ? children : html`
      <span aria-hidden=${isAtIt}>${children}</span>
      <span aria-hidden=${!isAtIt}>${waits}</span>
    `}</button>
  `
}

const COPIED_MS = 2_000

export function CopyPress({ text, children }: { readonly text: string; readonly children: ReactNode }) {
  const { feedback, copy } = useCopyFeedback({ durationMs: COPIED_MS, recordFailure: true })
  const holder = useRef<HTMLSpanElement>(null)
  return html`
    <span ref=${holder} role="status">
      <${Press} onPress=${() => { void copy('default', text, holder.current ?? undefined) }}>${feedback === null ? children : feedback.ok ? say('복사했습니다', 'Copied') : say('복사하지 못했습니다', 'Not copied')}<//>
    </span>
  `
}

function Command({ command }: { readonly command: string }) {
  return html`<div className="mdl-command"><code>${command}</code><${CopyPress} text=${command}>${say('명령 복사', 'Copy the command')}<//></div>`
}

/** Says how to sign in where MASC cannot open the login itself. */
export function TerminalLogin({ command }: { readonly command: string }) {
  return html`
    <p>${say('MASC 서버가 도는 컴퓨터의 터미널에서 이 명령으로 로그인하세요.', 'On the computer the MASC server runs on, sign in with this command in a terminal.')}</p>
    <${Command} command=${command} />
  `
}

/** Says where that is changed which a program goes by instead of a login. The terminal says it in the same words. */
export function ProgramKey() {
  return html`<p className="mdl-hint">${say(
    '이 계정은 로그인 대신 환경 변수나 키를 씁니다. MASC 서버의 환경 변수나 설정 파일에서 바꾸세요.',
    'This account uses an environment variable or a key instead of a login. Change it in the environment of the MASC server or in its settings file.',
  )}</p>`
}

export function PageLink({ href, children }: { readonly href: string; readonly children: ReactNode }) {
  return html`<a className="mdl-page" href=${href} target="_blank" rel="noopener noreferrer">${children}</a>`
}

/** Whether nobody has the focus, so that it can be given to `element`. A person who went on to something else keeps theirs. */
export function isFocusLost(element: HTMLElement): boolean {
  const at = document.activeElement
  return at === null || at.contains(element)
}

/** Once a part of a row is gone, and the focus with it, the focus goes to the button of the row that `at` finds. */
export function useFocusAfter(isThere: boolean, row: RefObject<HTMLElement | null>, at: string): void {
  const was = useRef(isThere)
  useEffect(() => {
    if (was.current && !isThere && row.current && isFocusLost(row.current)) row.current.querySelector<HTMLElement>(at)?.focus({ preventScroll: true })
    was.current = isThere
  }, [isThere, row, at])
}

/** As a `ref`, brings a part that has just appeared into sight, all of it. */
export const showWhole = (element: HTMLElement | null): void => { element?.scrollIntoView({ block: 'nearest' }) }

const BUSY: Readonly<Record<Exclude<Act, 'sign_in'>, BilingualCopy>> = {
  connect: { ko: '연결하는 중입니다.', en: 'Connecting.' },
  place: { ko: '순서에 넣는 중입니다.', en: 'Putting it into the order.' },
  replace_key: { ko: '키를 교체하는 중입니다.', en: 'Replacing the key.' },
  take_back: { ko: '되돌리는 중입니다.', en: 'Taking it back.' },
}

/** Nobody knows yet whether it is saved. A person who does not want to wait for the server to be back reads again here. */
function Unheard({ alert = false }: { readonly alert?: boolean } = {}) {
  return html`
    <p className="mdl-hint" data-tone="rest" role=${alert ? 'alert' : undefined}>${resolveCopy(UNHEARD)}</p>
    <div className="mdl-form-acts"><${Press} onPress=${() => { void modelsRead.refresh('manual') }}>${say('다시 불러오기', 'Reload')}<//></div>
  `
}

/** What is out for a row, where no button says it. */
export function BusyLine({ phase }: { readonly phase: Phase }) {
  const { isUnheard } = useModels()
  if (phase.kind !== 'busy') return null
  return isUnheard ? html`<${Unheard} />` : html`<p className="mdl-hint">${resolveCopy(BUSY[phase.act])}</p>`
}

const FAILED: Readonly<Record<Act, BilingualCopy>> = {
  connect: { ko: '연결하지 못했습니다.', en: 'Could not connect it.' },
  sign_in: { ko: '로그인하지 못했습니다.', en: 'Could not sign in.' },
  place: { ko: '순서에 넣지 못했습니다.', en: 'Could not put it into an order.' },
  replace_key: { ko: '키를 교체하지 못했습니다.', en: 'Could not replace the key.' },
  take_back: { ko: '되돌리지 못했습니다.', en: 'Could not take it back.' },
}

function reasonsOf(why: Undone, settings: ModelSettings): readonly string[] {
  switch (why.kind) {
    case 'refused':
      return [...new Set(why.refusals.map((refusal) => connectRefusalWords(refusal, settings)))]
    case 'overtaken':
      return [resolveCopy(OVERTAKEN)]
    case 'gone':
      return [why.says ? resolveCopy(why.says) : say('그 사이에 없어졌습니다.', 'It is not there any more.')]
    case 'failed':
      if (typeof settings.changedRevision === 'string') {
        return [say('서버가 지금 설정 파일을 아직 읽지 않았습니다. 먼저 읽으세요.', 'The server has not read the settings file as it is now. Read it in first.')]
      }
      return [why.message === '' ? say('다시 시도하세요.', 'Try again.') : why.message]
  }
}

const UNKNOWN: Readonly<Record<Extract<RowOutcome, { readonly kind: 'unheard' }>['act'], BilingualCopy>> = {
  sign_in: {
    ko: '서버와 연결이 끊겼습니다. 로그인이 됐을 수도 있습니다. 위 목록에 나타나면 그것을 연결하세요.',
    en: 'The connection was cut. The login may have gone through. If it shows up in the list above, connect it there.',
  },
  sign_in_again: {
    ko: '로그인 완료를 확인하지 못해 모델을 호출하지 않았습니다. 먼저 계정 상태를 확인하세요.',
    en: 'Could not confirm sign-in. No model was called. Check the account first.',
  },
  replace_key: {
    ko: '키가 바뀌었는지 확인하지 못했습니다. 키를 다시 넣기 전에 계정 상태를 확인하세요.',
    en: 'Could not confirm whether the key was replaced. Check the account status before pasting the key again.',
  },
  connect: {
    ko: '계정이 연결됐는지 확인하지 못했습니다. 다시 연결하기 전에 계정 목록을 확인하세요.',
    en: 'Could not confirm whether the account was connected. Check the account list before trying again.',
  },
  take_back: {
    ko: '연결이 해제됐는지 확인하지 못했습니다. 다시 시도하기 전에 계정 목록을 확인하세요.',
    en: 'Could not confirm whether the account was disconnected. Check the account list before trying again.',
  },
}

/** Said in a sentence that has to stand for itself. */
export function outcomeWords(outcome: RowOutcome, settings: ModelSettings): string {
  switch (outcome.kind) {
    case 'undone':
      return [resolveCopy(FAILED[outcome.act]), ...reasonsOf(outcome.why, settings)].join(' ')
    case 'unheard':
      return resolveCopy(UNKNOWN[outcome.act])
    case 'key_warning':
      return [
        say('키 설정이 반영됐습니다. 계정은 검사하지 않았습니다.', 'Key configured. The account has not been checked.'),
        outcome.changed && say('현재 설정이 저장한 버전과 일치하는지 확인하지 못했습니다.', 'Could not confirm the saved revision is still current.'),
        outcome.durabilityUnconfirmed && say('디스크 저장 미확인', 'Durability unconfirmed'),
        outcome.lockReleaseUnconfirmed && say('잠금 해제 미확인', 'Lock release unconfirmed'),
      ].filter(Boolean).join(' ')
    case 'perhaps': {
      const { ko, en } = accountName(settings, outcome.account)
      return say(
        `연결하는 동안 서버의 응답을 받지 못했습니다. 그 사이에 ${ko} 계정이 생겼습니다.`,
        `No answer came while it was being connected. The ${en} is new since.`,
      )
    }
    case 'taken_back':
      return [say('연결을 되돌렸습니다.', 'Took the connection back.'), ...outcome.warnings.map((words) => resolveCopy(words))].join(' ')
  }
}

/** What came of the last press, right under what was pressed. There a refusal needs no more than its reasons. */
export function OutcomeLines({ outcome, isWaiting = false }: {
  readonly outcome: RowOutcome | null
  /** What was pressed is out. */
  readonly isWaiting?: boolean
}) {
  const { stored, isUnheard } = useModels()
  if (isWaiting && isUnheard) return html`<div className="mdl-outcome"><${Unheard} alert=${true} /></div>`
  if (outcome === null) return null
  const isBad = outcome.kind === 'undone'
  const lines = isBad && outcome.why.kind === 'refused' ? reasonsOf(outcome.why, stored) : [outcomeWords(outcome, stored)]
  return html`
    <div className="mdl-outcome" role=${outcome.kind === 'taken_back' ? 'status' : 'alert'}>
      ${lines.map((line) => html`<p key=${line} className=${isBad ? 'ap-field-error' : 'mdl-hint'} data-tone=${outcome.kind === 'unheard' ? 'rest' : undefined}>${line}</p>`)}
    </div>
  `
}
