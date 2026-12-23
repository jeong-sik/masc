/** Says that the settings have to be read again. */

import { html } from '../../lib/html'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import { modelsRead } from './models-read'
import { useModels } from './models-view'
import { clockWords, say } from './words'

export function Banner({ text, action, onAct }: { readonly text: string; readonly action: string; readonly onAct: () => void }) {
  return html`
    <div className="mdl-note" role="alert">
      <p className="mdl-note-text">${text}</p>
      <div className="mdl-note-acts"><button type="button" className="btn-ghost btn-sm" onClick=${onAct}>${action}</button></div>
    </div>
  `
}

/** The settings are those of the last read that came through, which may have been days ago. */
function Behind() {
  const { now: read } = useModels()
  useNowSecondsTicker()
  const when = clockWords(read, nowSecondsSignal.value)
  return html`<${Banner}
    text=${say(`지금 상태를 읽지 못했습니다. ${when.ko}에 읽은 내용입니다.`, `Could not read what holds now. Last read: ${when.en}.`)}
    action=${say('다시 읽기', 'Read again')} onAct=${() => { void modelsRead.refresh('manual') }}
  />`
}

/** Stands at the top of the screen while there may be newer settings than the ones it shows. */
export function Blocked() {
  return useModels().isBehind && html`<${Behind} />`
}
