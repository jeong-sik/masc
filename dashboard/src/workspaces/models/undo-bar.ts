/** What was just saved, and the way back, which stays in the head of the screen until the next save. It says it too when a save takes long. */

import { useEffect, useState, type MouseEvent, type ReactNode } from 'react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { isNonEditableKeyCode, preventRepeatedEnter } from '../../lib/keyboard'
import { ShellIcon } from '../../shell/icons'
import { dropsSaid } from './context-drop'
import type { ModelSettings } from './model-types'
import { modelsLine, modelsRead } from './models-read'
import { useModels } from './models-view'
import { reasonsOf } from './refusal-reasons'
import { canBeTakenBack, goneSince, isUnheard, type Out, type Undo } from './save-line'
import { emptiedWords } from './who-uses-edits'
import { accountName, say, UNHEARD } from './words'

/** How long the line stays. It does for as long as the pointer or the focus is on it. */
const OFFERED_MS = 12_000
const DONE_MS = 4_000

/** How long a line is shown, or `null` for one that waits for the person. */
function shownFor({ outcome, warnings }: Undo): number | null {
  if (outcome === null) return OFFERED_MS
  return outcome.kind === 'saved' ? (warnings.length > 0 ? OFFERED_MS : DONE_MS) : null
}

/** What was saved, and what it took: a person who saves with Enter while they write a size has not read that. */
function savedWords({ edit, onto }: Undo): string {
  return [edit.says, ...dropsSaid(onto, edit, true), ...emptiedWords(onto, edit)].map((words) => resolveCopy(words)).join(' ')
}

function sentenceOf(stored: ModelSettings, undo: Undo): string {
  const { edit: { deed }, outcome } = undo
  switch (outcome?.kind) {
    case undefined:
      return savedWords(undo)
    case 'saved':
      return say(`되돌렸습니다: ${deed.ko}`, `Taken back: ${deed.en}`)
    case 'overtaken':
      return say('그 사이에 설정이 바뀌었습니다. 그래도 되돌릴까요?', 'The settings changed meanwhile. Take it back anyway?')
    case 'refused':
      return [say('되돌리지 못했습니다.', 'Could not take it back.'), ...reasonsOf(outcome, stored)].join(' ')
    case 'gone': {
      const account = goneSince(undo, stored)
      const { ko, en } = accountName(undo.onto, account ?? '')
      return [
        say('되돌리지 못했습니다.', 'Could not take it back.'),
        ...(account === undefined ? [] : [say(`${ko} 계정은 이미 연결이 끊겨 있습니다.`, `The ${en} is already disconnected.`)]),
      ].join(' ')
    }
    case 'failed':
      return typeof stored.changedRevision === 'string'
        ? say('설정 파일이 밖에서 바뀌어 아직 되돌리지 않았습니다.', 'Not taken back: the settings file was changed outside MASC.')
        : `${say('되돌리지 못했습니다.', 'Could not take it back.')} ${outcome.message || say('다시 되돌리세요.', 'Take it back again.')}`
  }
}

function lateWords(out: Out): string {
  switch (out.kind) {
    case 'change':
    case 'account':
      return out.isUnheard ? resolveCopy(UNHEARD) : say('저장하는 중입니다.', 'Saving.')
    case 'take_back':
      return out.isUnheard
        ? say('되돌렸는지 아직 모릅니다. 서버와 다시 이어지거나 [다시 읽기]를 누르면 확인합니다.', 'It is not known yet whether this was taken back. It is checked when the server is back, or when you press Read again.')
        : say('되돌리는 중입니다.', 'Taking it back.')
    case 'read_file':
      return say('바뀐 설정 파일을 읽는 중입니다.', 'Reading the changed settings file.')
  }
}

function ReadAgain() {
  return html`<button type="button" className="btn-ghost btn-sm" onClick=${() => { void modelsRead.refresh('manual') }}>${say('다시 읽기', 'Read again')}</button>`
}

/** `name` says what it takes back, where the line about it does not stand beside it. */
function TakeBack({ size, name }: { readonly size: string; readonly name?: string }) {
  const { canChange } = useModels()
  return html`
    <button
      type="button" className=${`btn-ghost ${size}`} aria-disabled=${!canChange} aria-keyshortcuts="u" aria-label=${name} title=${name}
      onClick=${() => { if (canChange) void modelsLine.takeBack() }}
    >${say('되돌리기', 'Undo')}<kbd className="ap-kbd" aria-hidden="true">U</kbd></button>
  `
}

/** The yes to the question whether to take it back over what somebody else has changed. */
function TakeBackAnyway() {
  const { canChange } = useModels()
  return html`
    <button
      type="button" className="btn-ghost btn-sm" aria-disabled=${!canChange}
      onClick=${({ detail }: MouseEvent) => {
        // The second click of a double one was for the button that stood here before the question.
        if (canChange && detail < 2) void modelsLine.takeBack(true)
      }}
    >${say('그래도 되돌리기', 'Take it back anyway')}</button>
  `
}

/** The way back in the head of the screen. */
export function WayBack() {
  const undo = modelsLine.undo.value
  if (undo === null || !canBeTakenBack(undo)) return null
  const { ko, en } = undo.edit.deed
  return html`<${TakeBack} size="" name=${say(`되돌리기: ${ko}`, `Undo: ${en}`)} />`
}

/** The question has the focus when the button that was pressed for it is gone. The yes is the next stop, and not under the same key. */
function takeFocus(question: HTMLElement | null) {
  if (document.activeElement === document.body) question?.focus({ preventScroll: true })
}

/** A line that closes by itself after `ms`, or waits for the person where that is `null`. */
function Closing({ ms, children }: { readonly ms: number | null; readonly children?: ReactNode }) {
  const [isHeld, setIsHeld] = useState(false)
  useEffect(() => {
    if (ms === null || isHeld) return
    const timer = setTimeout(modelsLine.dismissUndo, ms)
    return () => clearTimeout(timer)
  }, [ms, isHeld])
  return html`
    <div
      className="mdl-undo" data-testid="models-undo"
      onPointerEnter=${() => setIsHeld(true)} onPointerLeave=${() => setIsHeld(false)}
      onFocus=${() => setIsHeld(true)} onBlur=${() => setIsHeld(false)} onKeyDown=${preventRepeatedEnter}
    >
      ${children}
      <button type="button" className="mdl-close" aria-label=${say('닫기', 'Close')} onClick=${modelsLine.dismissUndo}>
        <${ShellIcon} name="x" size=${13} />
      </button>
    </div>
  `
}

function Line({ undo, out }: { readonly undo: Undo; readonly out: Out | null }) {
  const { stored } = useModels()
  const { outcome, warnings } = undo
  const isAsked = out === null && outcome?.kind === 'overtaken'
  return html`
    <${Closing} ms=${out === null ? shownFor(undo) : null}>
      <div>
        <p ref=${isAsked ? takeFocus : undefined} tabIndex=${isAsked ? -1 : undefined}>${out ? lateWords(out) : sentenceOf(stored, undo)}</p>
        ${warnings.length > 0 && html`<p className="mdl-hint">${outcome?.kind === 'saved' ? say('다만:', 'But:') : say('저장했습니다. 다만:', 'Saved, but:')} ${warnings.map((words) => resolveCopy(words)).join(' ')}</p>`}
      </div>
      ${isUnheard(out)
        ? html`<${ReadAgain} />`
        : isAsked ? html`<${TakeBackAnyway} />` : canBeTakenBack(undo) && html`<${TakeBack} size="btn-sm" />`}
    <//>
  `
}

/** Whether a key is for what is open over the screen, as it is for the other keys of the app. */
const isForWhatIsOpen = ({ target }: KeyboardEvent): boolean =>
  document.querySelector('[role="dialog"][aria-modal="true"]') !== null
  || (target instanceof Element && target.closest('[role="menu"], [role="listbox"], [role="dialog"]') !== null)

/** `hasWayBack`: the head of the screen keeps a button for it. Without one the key goes with the line, as nothing else says what it would take back. */
export function UndoBar({ hasWayBack = false }: { readonly hasWayBack?: boolean }) {
  const out = modelsLine.now.value
  const undo = modelsLine.undo.value
  const already = modelsLine.already.value
  const { canChange } = useModels()
  const hasKey = canChange && undo !== null && canBeTakenBack(undo) && (undo.isShown || hasWayBack)
  useEffect(() => {
    if (!hasKey) return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.repeat || !isNonEditableKeyCode(event, 'KeyU') || isForWhatIsOpen(event)) return
      event.preventDefault()
      void modelsLine.takeBack()
    }
    document.addEventListener('keydown', onKeyDown)
    return () => document.removeEventListener('keydown', onKeyDown)
  }, [hasKey])
  return html`
    <div role="status">
      ${out !== null && out.kind !== 'take_back'
        ? html`<div className="mdl-undo mdl-undo--late">${lateWords(out)}${isUnheard(out) && html`<${ReadAgain} />`}</div>`
        : undo?.isShown ? html`<${Line} key=${undo.id} undo=${undo} out=${out} />`
        : already && html`<${Closing} key=${already.id} ms=${OFFERED_MS}><div><p>${already.words.map((words) => resolveCopy(words)).join(' ')}</p></div><//>`}
    </div>
  `
}
