/** What the Models screen shows once it has the settings, and what it says when a part of them is not to be had. */

import type { ReactNode } from 'react'
import { html } from '../../lib/html'
import { settingsSectionPath } from '../../routes/paths'
import { Accounts } from './accounts'
import { Blocked } from './blocked'
import { Headline } from './headline'
import { Jobs } from './jobs'
import { useModels } from './models-view'
import { Orders } from './orders'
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
  const { stored, onNavigate } = useModels()
  const hasAccounts = stored.services.some(({ accounts }) => accounts.length > 0)
  return html`
    <${Head}>
      ${hasAccounts && html`<${Headline} />`}
      ${hasAccounts && html`
        <div className="mdl-head-acts">
          <button type="button" className="btn-ghost" onClick=${() => onNavigate(settingsSectionPath('providers'))}>${say('계정 연결', 'Connect an account')}</button>
        </div>
      `}
    <//>
    <${Blocked} />
    ${hasAccounts
      ? html`<div className="mdl-columns"><${Orders} /><${Accounts} /><${Jobs} /></div>`
      : html`<${FirstRun} />`}
  `
}
