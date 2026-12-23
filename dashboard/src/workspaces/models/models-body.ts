/** What the Models screen shows once it has the settings, and what it says when a part of them is not to be had. */

import { useState, type ReactNode } from 'react'
import { html } from '../../lib/html'
import { settingsSectionPath } from '../../routes/paths'
import { Accounts } from './accounts'
import { Blocked } from './blocked'
import { useFocusKept } from './focus-kept'
import { Foot } from './foot'
import { Headline } from './headline'
import { Jobs } from './jobs'
import { everyStep } from './model-types'
import { useModels } from './models-view'
import { Orders } from './orders'
import { ReplaceModel } from './replace-model'
import { say } from './words'

export function Head({ children }: { readonly children?: ReactNode }) {
  return html`<header className="mdl-head"><h1 id="mdl-title">${say('모델', 'Models')}</h1>${children}</header>`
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

export function Body() {
  const focusKept = useFocusKept()
  const { stored, mayChange, onNavigate } = useModels()
  const [replaces, setReplaces] = useState(false)
  const hasAccounts = stored.services.some(({ accounts }) => accounts.length > 0)
  return html`
    <${Head}>
      ${hasAccounts && html`<${Headline} />`}
      ${hasAccounts && mayChange && html`
        <div className="mdl-head-acts">
          ${everyStep(stored).length > 0 && html`<button type="button" className="btn-ghost" onClick=${() => setReplaces(true)}>${say('모델 바꾸기', 'Replace a model')}</button>`}
          <button type="button" className="btn-ghost" onClick=${() => onNavigate(settingsSectionPath('providers'))}>${say('계정 연결', 'Connect an account')}</button>
        </div>
      `}
    <//>
    <${Blocked} />
    ${!mayChange && html`<p className="mdl-hint">${say('보기만 할 수 있습니다. 바꾸려면 관리자에게 부탁하세요.', 'You can look but not change anything. Ask an administrator to change it.')}</p>`}
    ${hasAccounts
      ? html`<div className="mdl-columns" ...${focusKept}><${Orders} /><${Accounts} /><${Jobs} /></div>`
      : html`<${FirstRun} />`}
    ${replaces && html`<${ReplaceModel} onClose=${() => setReplaces(false)} />`}
    <${Foot} />
  `
}
