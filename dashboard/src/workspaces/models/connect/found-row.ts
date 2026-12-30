/** Something this computer has already: one press connects it. */

import { useRef, useState } from 'react'
import { html } from '../../../lib/html'
import { useModels } from '../models-view'
import { accountName, say } from '../words'
import { OutcomeLines, Press, useFocusAfter } from './connect-parts'
import { planFor, turnWords, type Picked } from './connect-plan'
import { foundRow, serviceRow, type ConnectSession } from './connect-session'
import type { WayIn } from './connect-account'
import type { ConnectableService, Found, FoundWay } from './connections-read'
import { LoginRemoval } from './login-removal'
import { PerhapsMine } from './perhaps-mine'
import { PlanLine } from './plan-line'
import { RowResult } from './row-result'
import { IDLE } from './row-state'

function wayIn(way: FoundWay): WayIn {
  switch (way.kind) {
    case 'own_login':
      return { own_login: true }
    case 'kept_login':
      return { kept_login: way.id }
    case 'variable':
      return { variable: way.name }
    case 'local_server':
      return {}
  }
}

function foundWords({ way, login }: Found): string {
  switch (way.kind) {
    case 'own_login':
      if (way.variable !== null) return say(`로그인 대신 환경 변수를 씁니다: ${way.variable}`, `Uses the environment variable ${way.variable} instead of a login`)
      return login === null ? say('로그인돼 있습니다', 'Signed in') : say(`로그인돼 있습니다: ${login}`, `Signed in as ${login}`)
    case 'kept_login':
      return login === null ? say('전에 로그인해 두었습니다', 'Signed in here before') : say(`전에 로그인해 두었습니다: ${login}`, `Signed in here before as ${login}`)
    case 'variable':
      return say(`환경 변수에 키가 있습니다: ${way.name}`, `Its key is in the environment: ${way.name}`)
    case 'local_server':
      return say('모델 서버가 켜져 있습니다', 'Its model server is running')
  }
}

export function FoundRow({ session, found, service }: {
  readonly session: ConnectSession
  readonly found: Found
  /** The service it belongs to, with its models. `undefined` when the server lists none. */
  readonly service: ConnectableService | undefined
}) {
  const { stored } = useModels()
  const [picked, setPicked] = useState<Picked | null>(null)
  /** `kept` once the person has been asked, and keeps it. */
  const [removal, setRemoval] = useState<'asks' | 'kept' | 'removed' | null>(null)
  const item = useRef<HTMLLIElement>(null)
  const { flow } = session
  const row = foundRow(found)
  const state = flow.rows.value.get(row) ?? IDLE
  useFocusAfter(state.account !== null, item, '.btn-primary')
  useFocusAfter(state.phase.kind === 'busy', item, '.btn-primary')
  if (state.account) {
    return html`<li ref=${item} className="mdl-way" data-row=${row} data-testid="connect-found">
      <${RowResult} flow=${flow} row=${row} state=${state} account=${state.account} label=${found.label} connectable=${service} />
    </li>`
  }
  if (state.outcome?.kind === 'perhaps') {
    return html`<li ref=${item} className="mdl-way" data-row=${row} data-testid="connect-found">
      <div className="mdl-way-line"><span className="mdl-way-name">${found.label}</span></div>
      <${PerhapsMine} flow=${flow} row=${row} outcome=${state.outcome} />
    </li>`
  }
  // One that could not be connected before it was removed stays in the list, to say so.
  if (removal === 'removed') {
    return html`<li ref=${item} className="mdl-way" data-row=${row} data-testid="connect-found">
      <div className="mdl-way-line"><div className="mdl-way-what">
        <span className="mdl-way-name">${found.label}</span>
        <span className="mdl-hint" role="status">${say('이 컴퓨터에 남은 로그인을 삭제했습니다.', 'Removed the login from this computer.')}</span>
      </div></div>
    </li>`
  }
  const placeable = service ?? { service: found.service, suggested: null, offers: [] }
  const plan = planFor(stored, placeable, picked)
  const isWaiting = state.phase.kind !== 'idle'
  const isRemoving = removal === 'asks'
  const says = foundWords(found)
  const shares = found.sameLoginAs.map((name) => accountName(stored, name))
  return html`
    <li ref=${item} className="mdl-way" data-row=${row} data-testid="connect-found">
      <div className="mdl-way-line">
        <div className="mdl-way-what">
          <span className="mdl-way-name">${found.label}</span>
          <span className="mdl-hint">${says}</span>
          ${shares.map((account) => html`<span key=${account.en} className="mdl-hint" data-tone="rest">${say(
            `${account.ko} 계정과 같은 로그인이라 한도를 나눠 씁니다.`,
            `The same login as the ${account.en}, so they share one allowance.`,
          )}</span>`)}
          ${!isRemoving && html`<${PlanLine}
            settings=${stored} placeable=${placeable} plan=${plan} turn=${turnWords(stored, found.service, plan)} picked=${picked} onPick=${setPicked}
          />`}
        </div>
        ${found.way.kind === 'kept_login' && !isRemoving && html`
          <${Press}
            look="quiet" label=${say(`로그인 삭제: ${found.label}, ${says}`, `Remove the login: ${found.label}, ${says}`)}
            takesFocus=${removal === 'kept'} isWaiting=${isWaiting} onPress=${() => setRemoval('asks')}
          >${say('로그인 삭제', 'Remove the login')}<//>
        `}
        <${Press}
          look="primary" label=${say(`연결: ${found.label}, ${says}`, `Connect: ${found.label}, ${says}`)} saves=${true}
          isWaiting=${isWaiting} waits=${say('연결하는 중', 'Connecting')}
          onPress=${() => { void flow.connect(row, { connecting: { service: found.service, with: wayIn(found.way) }, plan, first: placeable.suggested }) }}
        >${say('연결', 'Connect')}<//>
      </div>
      <${OutcomeLines} outcome=${state.outcome} isWaiting=${isWaiting} />
      ${isRemoving && found.way.kind === 'kept_login' && html`
        <${LoginRemoval}
          found=${found} guard=${session.loginRemoval} onRemoved=${() => setRemoval('removed')} onKeep=${() => setRemoval('kept')}
          onLook=${() => { flow.forgetLogin(serviceRow(found)); void session.lookAgain() }}
        />
      `}
    </li>
  `
}
