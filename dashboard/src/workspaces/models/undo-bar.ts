/** What was just saved, and the way back. It says it too when a save takes long. */

import { useEffect, useState } from 'react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { ShellIcon } from '../../shell/icons'
import { isOnItsWay } from './entries'
import type { ModelSettings } from './model-types'
import { modelsLine } from './models-read'
import { useModels } from './models-view'
import { refusalWords } from './refusal-words'
import type { Undo } from './undo-line'
import { say } from './words'

/** How long the way back is offered. It stays for as long as the pointer or the focus is on it. */
const OFFERED_MS = 12_000
const DONE_MS = 4_000

/** How long a state is shown, or `null` for one that waits for something. */
function shownFor({ state, warnings }: Undo): number | null {
  switch (state.kind) {
    case 'offered':
      return OFFERED_MS
    case 'done':
      return warnings.length > 0 ? OFFERED_MS : DONE_MS
    case 'sending':
    case 'overtaken':
    case 'held':
    case 'refused':
    case 'failed':
      return null
  }
}

function sentenceOf(settings: ModelSettings, { says, state }: Undo): string {
  switch (state.kind) {
    case 'offered':
      return resolveCopy(says)
    case 'sending':
      return say('되돌리는 중입니다.', 'Taking it back.')
    case 'overtaken':
      return say('그 사이에 다른 곳에서 여기를 바꿨습니다. 그래도 되돌릴까요?', 'Somebody changed this meanwhile. Take it back anyway?')
    case 'held':
      return say('설정 파일이 밖에서 바뀌어 아직 되돌리지 않았습니다.', 'Not taken back yet: the settings file was changed outside MASC.')
    case 'done':
      return say('되돌렸습니다.', 'Taken back.')
    case 'refused':
      return `${say('되돌리지 못했습니다.', 'Could not take it back.')} ${state.refusals.map((refusal) => resolveCopy(refusalWords(refusal, settings))).join(' ')}`
    case 'failed':
      return `${say('되돌리지 못했습니다.', 'Could not take it back.')} ${state.message}`.trim()
  }
}

function Line({ undo }: { readonly undo: Undo }) {
  const { stored } = useModels()
  const [isHeld, setIsHeld] = useState(false)
  useEffect(() => {
    const ms = shownFor(undo)
    if (ms === null || isHeld) return
    const timer = setTimeout(() => modelsLine.dismissUndo(undo.id), ms)
    return () => clearTimeout(timer)
  }, [undo, isHeld])

  const { state, warnings } = undo
  const waitsForFile = state.kind === 'held' && typeof stored.changedRevision === 'string'
  const canTakeBack = undo.changes.length > 0 && state.kind !== 'done' && state.kind !== 'refused' && !waitsForFile
  return html`
    <div
      className="mdl-undo" data-testid="models-undo"
      onPointerEnter=${() => setIsHeld(true)} onPointerLeave=${() => setIsHeld(false)}
      onFocus=${() => setIsHeld(true)} onBlur=${() => setIsHeld(false)}
    >
      <div>
        <p>${sentenceOf(stored, undo)}</p>
        ${warnings.length > 0 && html`<p className="mdl-hint">${state.kind === 'done' ? say('다만:', 'But:') : say('저장했습니다. 다만:', 'Saved, but:')} ${warnings.join(' ')}</p>`}
      </div>
      ${canTakeBack && html`
        <button type="button" className="btn-ghost btn-sm" disabled=${state.kind === 'sending'} onClick=${() => modelsLine.takeBack(undo.id)}>
          ${say('되돌리기', 'Undo')}
        </button>
      `}
      <button type="button" className="mdl-close" aria-label=${say('닫기', 'Close')} onClick=${() => modelsLine.dismissUndo(undo.id)}>
        <${ShellIcon} name="x" size=${13} />
      </button>
    </div>
  `
}

export function UndoBar() {
  const undo = modelsLine.undo.value
  const isSaving = modelsLine.entries.value.some(isOnItsWay)
  return html`
    <div role="status">
      ${isSaving
        ? html`<div className="mdl-undo mdl-undo--late">${say('저장하는 중입니다.', 'Saving.')}</div>`
        : undo && html`<${Line} key=${undo.id} undo=${undo} />`}
    </div>
  `
}
