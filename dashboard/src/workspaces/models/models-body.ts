/** What the Models screen shows once it has the settings, and what it says when a part of them is not to be had. */

import { useState, type ReactNode } from 'react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { settingsSectionPath } from '../../routes/paths'
import { Accounts } from './accounts'
import { Foot } from './foot'
import { Headline } from './headline'
import { Jobs } from './jobs'
import { everyStep } from './model-types'
import { modelsLine, modelsRead } from './models-read'
import { useModels } from './models-view'
import { Orders } from './orders'
import { refusalWords } from './refusal-words'
import { ReplaceModel } from './replace-model'
import { clockWords, say } from './words'

export function Head({ children }: { readonly children?: ReactNode }) {
  return html`<header className="mdl-head"><h1 id="mdl-title">${say('모델', 'Models')}</h1>${children}</header>`
}

export function Banner({ text, action, onAct }: { readonly text: string; readonly action: string; readonly onAct: () => void }) {
  return html`
    <div className="mdl-note" role="alert">
      <p className="mdl-note-text">${text}</p>
      <div className="mdl-note-acts"><button type="button" className="btn-ghost btn-sm" onClick=${onAct}>${action}</button></div>
    </div>
  `
}

/** Somebody changed the settings file by hand. Nothing is saved before it is read in, and it may not be readable. */
function FileChanged() {
  const { stored } = useModels()
  const [trouble, setTrouble] = useState<string | null>(null)
  const readIn = async () => {
    const answer = await modelsLine.readFile()
    setTrouble(answer === null ? null : answer.kind === 'failed' ? answer.message : answer.refusals.map((refusal) => resolveCopy(refusalWords(refusal, stored))).join(' '))
  }
  return html`<${Banner}
    text=${trouble === null
      ? say(
          '설정 파일이 화면 밖에서 바뀌었습니다. 바뀐 내용을 읽은 뒤에 고칠 수 있습니다.',
          'The settings file was changed outside this screen. Read it in before you change anything.',
        )
      : `${say('바뀐 설정 파일을 쓸 수 없습니다. 파일을 고친 뒤 다시 읽으세요.', 'The changed settings file cannot be used. Correct it, then read it again.')} ${trouble}`.trim()}
    action=${say('다시 읽기', 'Read again')} onAct=${() => { void readIn() }}
  />`
}

/** The first thing to do when there is no account: everything else on the screen needs one. */
function FirstRun() {
  const { onNavigate } = useModels()
  return html`
    <div className="mdl-first">
      <h2>${say('아직 연결한 계정이 없습니다', 'No account is connected yet')}</h2>
      <p>${say(
        'Claude Code나 Codex 같은 구독, 또는 API 키를 하나 연결하면 Keeper가 답할 수 있습니다.',
        'Connect a subscription such as Claude Code or Codex, or an API key, and your Keepers can answer.',
      )}</p>
      <button type="button" className="btn-primary" onClick=${() => onNavigate(settingsSectionPath('providers'))}>${say('계정 연결', 'Connect an account')}</button>
    </div>
  `
}

export function Body({ isBehind }: { readonly isBehind: boolean }) {
  const { stored, editable, now, onNavigate } = useModels()
  const [replaces, setReplaces] = useState(false)
  const hasAccounts = stored.services.length > 0
  const isOutside = typeof stored.changedRevision === 'string'
  const readAt = clockWords(now, now)
  return html`
    <${Head}>
      ${hasAccounts && html`<${Headline} />`}
      ${hasAccounts && editable && html`
        <div className="mdl-head-acts">
          ${everyStep(stored).length > 0 && html`<button type="button" className="btn-ghost" onClick=${() => setReplaces(true)}>${say('모델 바꾸기', 'Replace a model')}</button>`}
          <button type="button" className="btn-ghost" onClick=${() => onNavigate(settingsSectionPath('providers'))}>${say('계정 연결', 'Connect an account')}</button>
        </div>
      `}
    <//>
    ${isBehind && html`<${Banner}
      text=${say(`지금 상태를 읽지 못했습니다. ${readAt.ko}에 읽은 내용입니다.`, `Could not read what holds now. This was read at ${readAt.en}.`)}
      action=${say('다시 읽기', 'Read again')} onAct=${() => { void modelsRead.refresh('manual') }}
    />`}
    ${isOutside && html`<${FileChanged} />`}
    ${!editable && !isOutside && html`<p className="mdl-hint">${say('보기만 할 수 있습니다. 바꾸려면 관리자에게 부탁하세요.', 'You can look but not change anything. Ask an administrator to change it.')}</p>`}
    ${hasAccounts
      ? html`<div className="mdl-columns"><${Orders} /><${Accounts} /><${Jobs} /></div>`
      : html`<${FirstRun} />`}
    ${replaces && html`<${ReplaceModel} onClose=${() => setReplaces(false)} />`}
    <${Foot} isReplacing=${replaces} />
  `
}
