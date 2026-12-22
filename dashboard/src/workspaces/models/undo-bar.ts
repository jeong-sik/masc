/** The line at the foot of the screen: what was just saved, and the way back. It says it too when a save takes long. */

import { useEffect, useState } from 'react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { ShellIcon } from '../../shell/icons'
import type { UndoState } from './edit-line'
import type { ModelSettings } from './model-types'
import { modelsLine } from './models-read'
import { useModels } from './models-view'
import { refusalWords } from './refusal-words'
import { say } from './words'

/** How long the way back is offered. It stays for as long as the pointer or the focus is on it. */
const OFFERED_MS = 12_000
const DONE_MS = 4_000

/** How long a state is shown, or `null` for one that waits for something. */
function shownFor(state: UndoState): number | null {
  switch (state.kind) {
    case 'offered':
      return OFFERED_MS
    case 'done':
      return DONE_MS
    case 'sending':
    case 'overtaken':
    case 'refused':
    case 'failed':
      return null
  }
}

function sentenceOf(settings: ModelSettings, says: string, state: UndoState): string {
  switch (state.kind) {
    case 'offered':
      return says
    case 'sending':
      return say('되돌리는 중입니다.', 'Taking it back.')
    case 'overtaken':
      return say('그 사이에 다른 곳에서 여기를 바꿨습니다. 그래도 되돌릴까요?', 'Somebody changed this meanwhile. Take it back anyway?')
    case 'done':
      return say('되돌렸습니다.', 'Taken back.')
    case 'refused':
      return `${say('되돌리지 못했습니다.', 'Could not take it back.')} ${state.refusals.map((refusal) => resolveCopy(refusalWords(refusal, settings))).join(' ')}`
    case 'failed':
      return `${say('되돌리지 못했습니다.', 'Could not take it back.')} ${state.message}`.trim()
  }
}

/** States on the screen how much of its foot the line takes, so that an open editor and its buttons stand clear of it. */
function keepClear(line: HTMLElement | null) {
  const foot = line?.parentElement
  const screen = foot?.closest<HTMLElement>('.mdl')
  if (!line || !foot || !screen) return undefined
  const observer = new ResizeObserver(() => {
    screen.style.setProperty('--mdl-foot', `${foot.getBoundingClientRect().bottom - line.getBoundingClientRect().top}px`)
  })
  observer.observe(line)
  return () => {
    observer.disconnect()
    screen.style.removeProperty('--mdl-foot')
  }
}

export function UndoBar() {
  const { stored } = useModels()
  const undo = modelsLine.undo.value
  const isSaving = modelsLine.entries.value.some(({ state }) => state.kind === 'waiting' || state.kind === 'sending')
  const [isHeld, setIsHeld] = useState(false)
  useEffect(() => {
    const ms = undo && shownFor(undo.state)
    if (ms === null || undo === null || isHeld) return
    const timer = setTimeout(() => modelsLine.dismissUndo(undo.id), ms)
    return () => clearTimeout(timer)
  }, [undo, isHeld])

  const canTakeBack = undo !== null && undo.changes.length > 0 && undo.state.kind !== 'done' && undo.state.kind !== 'refused'
  return html`
    <div className="mdl-foot" role="status">
      ${isSaving
        ? html`<div className="mdl-undo mdl-undo--late">${say('저장하는 중입니다.', 'Saving.')}</div>`
        : undo && html`
          <div
            ref=${keepClear} className="mdl-undo" data-testid="models-undo"
            onPointerEnter=${() => setIsHeld(true)} onPointerLeave=${() => setIsHeld(false)}
            onFocus=${() => setIsHeld(true)} onBlur=${() => setIsHeld(false)}
          >
            <div>
              <p>${sentenceOf(stored, resolveCopy(undo.says), undo.state)}</p>
              ${undo.warnings.length > 0 && html`<p className="mdl-hint">${say('저장했습니다. 다만:', 'Saved, but:')} ${undo.warnings.join(' ')}</p>`}
            </div>
            ${canTakeBack && html`
              <button type="button" className="btn-ghost btn-sm" disabled=${undo.state.kind === 'sending'} onClick=${() => modelsLine.takeBack(undo.id)}>
                ${say('되돌리기', 'Undo')}
              </button>
            `}
            <button type="button" className="mdl-close" aria-label=${say('닫기', 'Close')} onClick=${() => modelsLine.dismissUndo(undo.id)}>
              <${ShellIcon} name="x" size=${13} />
            </button>
          </div>
        `}
    </div>
  `
}
