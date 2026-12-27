/** What the Models screen shows once it has the settings, and what it says when a part of them is not to be had. */

import { useState, type ReactNode } from 'react'
import { flushSync } from 'react-dom'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { SettingsLink } from '../settings/settings-link'
import { Accounts } from './accounts'
import { Blocked } from './blocked'
import { ConnectWindow, focusHome } from './connect/connect-window'
import { FirstConnection } from './connect/first-connection'
import { openConnect } from './connect/opening'
import { useFocusKept } from './focus-kept'
import { Foot } from './foot'
import { Headline } from './headline'
import { Jobs } from './jobs'
import { everyStep, haltOf } from './model-types'
import { useModels } from './models-view'
import { Orders } from './orders'
import { ReplaceModel } from './replace-model'
import { Found, Seek } from './seek'
import { showEverything } from './sought'
import { Ways } from './undo-bar'
import { say } from './words'

export function Head({ focusKept, children }: { readonly focusKept?: ReturnType<typeof useFocusKept>; readonly children?: ReactNode }) {
  return html`<header className="mdl-head" ...${focusKept}><h1 id="mdl-title">${resolveCopy(NAV_SUBTAB_COPY.models)}</h1>${children}</header>`
}

function goTo(title: string) {
  showEverything()
  const head = document.getElementById(title)
  head?.scrollIntoView({ block: 'start' })
  head?.focus({ preventScroll: true })
}

/** Leads past the orders, which can be many screens long. Where the page is wide the accounts stand beside them, and need no way. */
function Jumps() {
  const { orders, services, jobs, media } = useModels().shown
  if (orders.length === 0) return null
  return html`
    <nav className="mdl-jumps" aria-label=${say('이 화면에서 바로 가기', 'On this page')}>
      ${services.length > 0 && html`<button type="button" className="mdl-link mdl-jump-accounts" onClick=${() => goTo('mdl-accounts-title')}>${say('모델 계정 ↓', 'Accounts ↓')}</button>`}
      ${jobs.length + media.length > 0 && html`<button type="button" className="mdl-link" onClick=${() => goTo('mdl-jobs-title')}>${say('내부 작업 ↓', 'Internal jobs ↓')}</button>`}
    </nav>
  `
}

export function Body({ linkedJob, linkedAccount }: {
  /** The internal job a link on another screen led to. */
  readonly linkedJob?: string | undefined
  /** The shared account one led to. */
  readonly linkedAccount?: string | undefined
}) {
  const focusKept = useFocusKept()
  // A link of the headline goes once what it asks for is done.
  const headKept = useFocusKept()
  const { stored, shown, mayChange } = useModels()
  const [replaces, setReplaces] = useState(false)
  const isWithoutModel = haltOf(stored)?.kind === 'no_model'
  const isEmpty = isWithoutModel && stored.services.length === 0
  /** Whether the page itself has what there is to connect. It does from a page without a model until the person puts it away. */
  const [begins, setBegins] = useState(isWithoutModel)
  const isBeginning = begins && mayChange
  const putAway = () => {
    flushSync(() => setBegins(false))
    focusHome()
  }
  return html`
    <${Head} focusKept=${headKept}>
      <div className="mdl-head-says">
        <${Headline} />
        <div className="mdl-leads">
          ${mayChange && !isEmpty && html`<p className="mdl-hint">${say('바꾼 것은 다음 턴부터 씁니다.', 'A change is used from the next turn.')}</p>`}
          <${Jumps} />
          ${mayChange && html`<${SettingsLink} page="presets" className="mdl-link" nameOnly />`}
        </div>
      </div>
      <div className="mdl-head-acts" onKeyDown=${preventRepeatedEnter}>
        ${shown.orders.length > 0 && html`<${Seek} />`}
        ${mayChange && html`
          <${Ways} />
          ${everyStep(stored).length > 0 && html`<button type="button" className="btn-ghost" onClick=${() => setReplaces(true)}>${say('모든 곳에서 모델 바꾸기', 'Replace a model everywhere')}</button>`}
          ${!isBeginning && html`<button type="button" className="btn-ghost" data-focus-home onClick=${() => openConnect()}>${say('모델 계정 연결', 'Connect a model account')}</button>`}
        `}
      </div>
    <//>
    <${Blocked} />
    ${!mayChange && html`<p className="mdl-hint">${say('보기만 할 수 있습니다. 바꾸려면 관리자에게 부탁하세요.', 'You can look but not change anything. Ask an administrator to change it.')}</p>`}
    <${Found} />
    ${isBeginning && html`<${FirstConnection} onClose=${putAway} />`}
    ${!isEmpty && html`<div className="mdl-columns" ...${focusKept}><${Orders} /><${Accounts} linked=${linkedAccount} /><${Jobs} linked=${linkedJob} /></div>`}
    ${replaces && html`<${ReplaceModel} onClose=${() => setReplaces(false)} />`}
    <${ConnectWindow} />
    <${Foot} />
  `
}
