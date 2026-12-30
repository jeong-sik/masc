/** What was just saved, and the ways from there: back, and again. They stay in the head of the screen. It says it too when a save takes long. */

import { useEffect, useState, type MouseEvent, type ReactNode } from 'react'
import { html } from '../../lib/html'
import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { isNonEditableKeyCode, isShiftedNonEditableKeyCode, preventRepeatedEnter } from '../../lib/keyboard'
import { hasOpenModalDialog } from '../../lib/list-keyboard-shortcuts'
import { ShellIcon } from '../../shell/icons'
import { dropsSaid } from './context-drop'
import type { ModelSettings } from './model-types'
import { modelsLine, modelsRead } from './models-read'
import { useModels } from './models-view'
import { reasonsOf } from './refusal-reasons'
import { goneSince, isUnheard, type Kept, type Out, type Told, type Way } from './save-line'
import { emptiedWords } from './who-uses-edits'
import { accountName, say, UNHEARD } from './words'

/** How long the line stays. It does for as long as the pointer or the focus is on it. */
const OFFERED_MS = 12_000

/** How long a line is shown, or `null` for one that waits for the person. */
const shownFor = ({ outcome }: Told): number | null => (outcome === null || outcome.kind === 'saved' ? OFFERED_MS : null)

/** What was saved, and what it took: a person who saves with Enter while they write a size has not read that. */
function savedWords({ edit, onto }: Told): string {
  return [edit.says, ...dropsSaid(onto, edit, true), ...emptiedWords(onto, edit)].map((words) => resolveCopy(words)).join(' ')
}

/** What is said of going one way: what it did, that it did not, and what is asked before it writes over somebody else. */
const WAY_WORDS = {
  back: {
    press: { ko: '되돌리기', en: 'Undo' },
    further: { ko: '하나 더 되돌리기', en: 'Undo one more' },
    anyway: { ko: '그래도 되돌리기', en: 'Take it back anyway' },
    goes: { ko: '되돌리는 중입니다.', en: 'Taking it back.' },
    unheard: { ko: '되돌렸는지 아직 모릅니다.', en: 'It is not known yet whether this was taken back.' },
    done: { ko: '되돌렸습니다', en: 'Taken back' },
    asks: { ko: '그 사이에 설정이 바뀌었습니다. 그래도 되돌리시겠습니까?', en: 'The settings changed meanwhile. Take it back anyway?' },
    not: { ko: '되돌리지 못했습니다.', en: 'Could not take it back.' },
    waits: { ko: '설정 파일이 밖에서 바뀌어 아직 되돌리지 않았습니다.', en: 'Not taken back: the settings file was changed outside MASC.' },
    retry: { ko: '다시 되돌리세요.', en: 'Take it back again.' },
  },
  again: {
    press: { ko: '다시 적용', en: 'Redo' },
    further: { ko: '다음 것도 다시 적용', en: 'Redo one more' },
    anyway: { ko: '그래도 다시 적용', en: 'Make it again anyway' },
    goes: { ko: '다시 적용하는 중입니다.', en: 'Making it again.' },
    unheard: { ko: '다시 적용했는지 아직 모릅니다.', en: 'It is not known yet whether this was made again.' },
    done: { ko: '다시 적용했습니다', en: 'Made again' },
    asks: { ko: '그 사이에 설정이 바뀌었습니다. 그래도 다시 적용하시겠습니까?', en: 'The settings changed meanwhile. Make it again anyway?' },
    not: { ko: '다시 적용하지 못했습니다.', en: 'Could not make it again.' },
    waits: { ko: '설정 파일이 밖에서 바뀌어 아직 다시 적용하지 않았습니다.', en: 'Not made again: the settings file was changed outside MASC.' },
    retry: { ko: '한 번 더 누르세요.', en: 'Press it once more.' },
  },
} as const satisfies Record<Way, Record<string, BilingualCopy>>

function sentenceOf(stored: ModelSettings, told: Told): string {
  const { edit: { deed }, way, outcome } = told
  if (way === null || outcome === null) return savedWords(told)
  const words = WAY_WORDS[way]
  switch (outcome.kind) {
    case 'saved':
      return say(`${words.done.ko}: ${deed.ko}`, `${words.done.en}: ${deed.en}`)
    case 'overtaken':
      return resolveCopy(words.asks)
    case 'refused':
      return [resolveCopy(words.not), ...reasonsOf(outcome, stored)].join(' ')
    case 'gone': {
      const account = goneSince(told, stored)
      const { ko, en } = accountName(told.onto, account ?? '')
      return [
        resolveCopy(words.not),
        ...(account === undefined ? [] : [say(`${ko} 계정은 이미 연결이 끊겨 있습니다.`, `The ${en} is already disconnected.`)]),
      ].join(' ')
    }
    case 'failed':
      return typeof stored.changedRevision === 'string'
        ? resolveCopy(words.waits)
        : `${resolveCopy(words.not)} ${outcome.message || resolveCopy(words.retry)}`
  }
}

function lateWords(out: Out): string {
  switch (out.kind) {
    case 'change':
    case 'account':
      return out.isUnheard ? resolveCopy(UNHEARD) : say('저장하는 중입니다.', 'Saving.')
    case 'go': {
      const { goes, unheard } = WAY_WORDS[out.way]
      return out.isUnheard
        ? `${resolveCopy(unheard)} ${say('서버와 다시 이어지거나 [다시 불러오기]를 누르면 확인합니다.', 'It is checked when the server is back, or when you press Reload.')}`
        : resolveCopy(goes)
    }
    case 'read_file':
      return say('바뀐 설정 파일을 읽는 중입니다.', 'Reading the changed settings file.')
  }
}

function ReadAgain() {
  return html`<button type="button" className="btn-ghost btn-sm" onClick=${() => { void modelsRead.refresh('manual') }}>${say('다시 불러오기', 'Reload')}</button>`
}

const KEYS = { back: { shown: 'U', aria: 'u' }, again: { shown: '⇧U', aria: 'Shift+U' } } as const satisfies Record<Way, unknown>

/** `kept` is what it goes that way with, where the line about it does not stand beside the button. `isEnd`: there is nothing left that way. */
function Go({ way, size, kept, isFurther = false, isEnd = false }: {
  readonly way: Way
  readonly size: string
  readonly kept?: Kept
  readonly isFurther?: boolean
  readonly isEnd?: boolean
}) {
  const { canChange } = useModels()
  const mayGo = canChange && !isEnd
  const { ko, en } = WAY_WORDS[way][isFurther ? 'further' : 'press']
  const name = kept && say(`${ko}: ${kept.edit.deed.ko}`, `${en}: ${kept.edit.deed.en}`)
  return html`
    <button
      type="button" className=${`btn-ghost ${size}`} aria-disabled=${!mayGo} aria-keyshortcuts=${KEYS[way].aria} aria-label=${name} title=${name}
      onClick=${() => { if (mayGo) void modelsLine.go(way) }}
    >${say(ko, en)}<kbd className="ap-kbd" aria-hidden="true">${KEYS[way].shown}</kbd></button>
  `
}

/** The yes to the question whether to go that way over what somebody else has changed. */
function GoAnyway({ way }: { readonly way: Way }) {
  const { canChange } = useModels()
  return html`
    <button
      type="button" className="btn-ghost btn-sm" aria-disabled=${!canChange}
      onClick=${({ detail }: MouseEvent) => {
        // The second click of a double one was for the button that stood here before the question.
        if (canChange && detail < 2) void modelsLine.go(way, true)
      }}
    >${resolveCopy(WAY_WORDS[way].anyway)}</button>
  `
}

/**
 * The ways again and back in the head of the screen. Back stands last and stays at its end, so that the other button does
 * not come to lie under a pointer that presses Undo several times.
 */
export function Ways() {
  const { back: [back], again: [again] } = modelsLine.history.value
  return html`
    ${again && html`<${Go} way="again" size="" kept=${again} />`}
    ${(back ?? again) && html`<${Go} way="back" size="" kept=${back} isEnd=${back === undefined} />`}
  `
}

/** The ways from what the line tells. One that goes on with something else is named by that. */
function WaysOn({ told }: { readonly told: Told }) {
  const history = modelsLine.history.value
  const hasGone = told.outcome === null || told.outcome.kind === 'saved'
  const go = (way: Way) => {
    const [kept] = history[way]
    const isEnd = kept === undefined
    if (isEnd && !(hasGone && told.way === way)) return null
    const isOther = !isEnd && kept.id !== told.id
    return html`<${Go} way=${way} size="btn-sm" kept=${isOther ? kept : undefined} isFurther=${isOther && told.way === way} isEnd=${isEnd} />`
  }
  return html`${go('again')}${go('back')}`
}

/** The question has the focus when the button that was pressed for it is gone. The yes is the next stop, and not under the same key. */
function takeFocus(question: HTMLElement | null) {
  if (document.activeElement === document.body) question?.focus({ preventScroll: true })
}

/**
 * A line that closes by itself `ms` after it last said something else, or waits for the person where that is `null`. It
 * is the same line all the way back and again, so a button that is pressed several times keeps the focus.
 */
function Closing({ ms, says, children }: { readonly ms: number | null; readonly says: unknown; readonly children?: ReactNode }) {
  const [isHeld, setIsHeld] = useState(false)
  useEffect(() => {
    if (ms === null || isHeld) return
    const timer = setTimeout(modelsLine.dismissTold, ms)
    return () => clearTimeout(timer)
  }, [ms, says, isHeld])
  return html`
    <div
      className="mdl-undo" data-testid="models-undo"
      onPointerEnter=${() => setIsHeld(true)} onPointerLeave=${() => setIsHeld(false)}
      onFocus=${() => setIsHeld(true)} onBlur=${() => setIsHeld(false)} onKeyDown=${preventRepeatedEnter}
    >
      ${children}
      <button type="button" className="mdl-close" aria-label=${say('닫기', 'Close')} onClick=${modelsLine.dismissTold}>
        <${ShellIcon} name="x" size=${13} />
      </button>
    </div>
  `
}

function Line({ told, out }: { readonly told: Told; readonly out: Out | null }) {
  const { stored } = useModels()
  const { way, outcome, warnings } = told
  const isAsked = out === null && outcome?.kind === 'overtaken'
  return html`
    <${Closing} ms=${out === null ? shownFor(told) : null} says=${told}>
      <div>
        <p ref=${isAsked ? takeFocus : undefined} tabIndex=${isAsked ? -1 : undefined}>${out ? lateWords(out) : sentenceOf(stored, told)}</p>
        ${warnings.length > 0 && html`<p className="mdl-hint">${outcome?.kind === 'saved' ? say('다만:', 'But:') : say('저장했습니다. 다만:', 'Saved, but:')} ${warnings.map((words) => resolveCopy(words)).join(' ')}</p>`}
      </div>
      ${isUnheard(out)
        ? html`<${ReadAgain} />`
        : isAsked && way !== null ? html`<${GoAnyway} way=${way} />` : html`<${WaysOn} told=${told} />`}
    <//>
  `
}

/** By where the key lies: with a Korean keyboard on, it is another letter. */
function wayFor(event: KeyboardEvent): Way | null {
  if (isNonEditableKeyCode(event, 'KeyU')) return 'back'
  return isShiftedNonEditableKeyCode(event, 'KeyU') ? 'again' : null
}

/** Whether a key is for what is open over the screen, as it is for the other keys of the app. */
const isForWhatIsOpen = ({ target }: KeyboardEvent): boolean =>
  hasOpenModalDialog()
  || (target instanceof Element && target.closest('[role="menu"], [role="listbox"], [role="dialog"], dialog[open]') !== null)

/** `hasWays`: the head of the screen keeps the buttons. Without them the keys go with the line, as nothing else says what they would do. */
export function UndoBar({ hasWays = false }: { readonly hasWays?: boolean }) {
  const out = modelsLine.now.value
  const told = modelsLine.told.value
  const already = modelsLine.already.value
  const { canChange } = useModels()
  const hasKeys = canChange && (told !== null || hasWays)
  useEffect(() => {
    if (!hasKeys) return
    const onKeyDown = (event: KeyboardEvent) => {
      const way = wayFor(event)
      if (way === null || event.repeat || isForWhatIsOpen(event) || modelsLine.history.peek()[way].length === 0) return
      event.preventDefault()
      void modelsLine.go(way)
    }
    document.addEventListener('keydown', onKeyDown)
    return () => document.removeEventListener('keydown', onKeyDown)
  }, [hasKeys])
  return html`
    <div role="status">
      ${out !== null && out.kind !== 'go'
        ? html`<div className="mdl-undo mdl-undo--late">${lateWords(out)}${isUnheard(out) && html`<${ReadAgain} />`}</div>`
        : told ? html`<${Line} told=${told} out=${out} />`
        : already && html`<${Closing} ms=${OFFERED_MS} says=${already}><div><p>${already.words.map((words) => resolveCopy(words)).join(' ')}</p></div><//>`}
    </div>
  `
}
