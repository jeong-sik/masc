/** What the Models screen shows once it has the settings, and what it says when a part of them is not to be had. */

import { useState, type ReactNode } from 'react'
import { NAV_TRUNK_COPY, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { Accounts } from './accounts'
import { Blocked } from './blocked'
import { ConnectWindow } from './connect/connect-window'
import { FirstConnect } from './connect/first-connect'
import { openConnect } from './connect/opening'
import { useFocusKept } from './focus-kept'
import { Foot } from './foot'
import { Headline } from './headline'
import { Jobs } from './jobs'
import { everyStep, haltOf } from './model-types'
import { useModels } from './models-view'
import { Orders } from './orders'
import { ReplaceModel } from './replace-model'
import { WayBack } from './undo-bar'
import { say } from './words'

export function Head({ focusKept, children }: { readonly focusKept?: ReturnType<typeof useFocusKept>; readonly children?: ReactNode }) {
  return html`<header className="mdl-head" ...${focusKept}><h1 id="mdl-title">${resolveCopy(NAV_TRUNK_COPY.models)}</h1>${children}</header>`
}

export function Body() {
  const focusKept = useFocusKept()
  // A link of the headline goes once what it asks for is done.
  const headKept = useFocusKept()
  const { stored, mayChange } = useModels()
  const [replaces, setReplaces] = useState(false)
  // Whoever connected the first account may want another, or a look at whether it answers, before the rest takes its place.
  const [first, setFirst] = useState<'begun' | 'closed' | null>(null)
  const hasAccounts = stored.services.some(({ accounts }) => accounts.length > 0)
  const isFirst = !hasAccounts || first === 'begun'
  return html`
    <${Head} focusKept=${headKept}>
      ${(!isFirst || haltOf(stored) !== null) && html`<${Headline} />`}
      ${!isFirst && mayChange && html`
        <div className="mdl-head-acts" onKeyDown=${preventRepeatedEnter}>
          <${WayBack} />
          ${everyStep(stored).length > 0 && html`<button type="button" className="btn-ghost" onClick=${() => setReplaces(true)}>${say('모든 곳에서 모델 바꾸기', 'Replace a model everywhere')}</button>`}
          <button type="button" className="btn-ghost" data-focus-home autoFocus=${first === 'closed'} onClick=${() => openConnect()}>${say('모델 계정 연결', 'Connect a model account')}</button>
        </div>
      `}
    <//>
    <${Blocked} />
    ${!mayChange && html`<p className="mdl-hint">${say('보기만 할 수 있습니다. 바꾸려면 관리자에게 부탁하세요.', 'You can look but not change anything. Ask an administrator to change it.')}</p>`}
    ${isFirst
      ? html`<${FirstConnect} canConnect=${mayChange} onBegin=${() => setFirst('begun')} onClose=${hasAccounts ? () => setFirst('closed') : null} />`
      : html`<div className="mdl-columns" ...${focusKept}><${Orders} /><${Accounts} /><${Jobs} /></div>`}
    ${replaces && html`<${ReplaceModel} onClose=${() => setReplaces(false)} />`}
    <${ConnectWindow} />
    <${Foot} />
  `
}
