/** Everything there is to connect, on one page: what this computer has, then the services by who sends the bill. */

import { useEffect, useRef, useState, type KeyboardEvent, type ReactNode, type RefObject, type SyntheticEvent } from 'react'
import { resolveCopy } from '../../../lib/copy'
import { html } from '../../../lib/html'
import { isUnmodifiedKeyDown, preventRepeatedEnter } from '../../../lib/keyboard'
import { ShellIcon } from '../../../shell/icons'
import { useModels } from '../models-view'
import { keepsOldWays } from '../who-uses-edits'
import { billingWords, say } from '../words'
import { Press } from './connect-parts'
import { planWords } from './connect-plan'
import { connectServer } from './connect-server'
import { findsFound, findsOwnServer, findsService, foundRow, openConnectSession, OWN_SERVER_ROW, serviceRow, type ConnectSession } from './connect-session'
import { fetchConnections, type ConnectableService, type Connections } from './connections-read'
import { FoundRow } from './found-row'
import { LeftLogins } from './left-logins'
import { OwnServerRow, ServiceRow } from './service-row'
import './models-connect.css'

/**
 * One session for as long as the component is there. What still runs then ends with it. `unfolded` is the row it begins
 * with, and `account` the one that is to be let in again there.
 */
export function useConnectSession(unfolded: string | null = null, account: string | null = null): ConnectSession {
  const [session] = useState(() => openConnectSession(connectServer, fetchConnections, unfolded, account))
  useEffect(() => {
    void session.lookAgain()
    return session.close
  }, [session])
  return session
}

type Billing = ConnectableService['billing']

/** The services by who sends the bill, both in the order the server gives them. */
function byBilling(services: readonly ConnectableService[]): readonly (readonly [Billing, readonly ConnectableService[]])[] {
  return [...new Set(services.map(({ billing }) => billing))].map((billing) => [billing, services.filter((service) => service.billing === billing)] as const)
}

/**
 * The first row the search finds, in the order the window has them. What was found and is connected by now is passed over,
 * though it stays in sight.
 */
function firstHit({ found, services, ownServer }: Connections, query: string, isConnected: (row: string) => boolean): string | null {
  const hits = found.filter((one) => findsFound(query, one))
  const free = hits.find((one) => !isConnected(foundRow(one)))
  if (free) return foundRow(free)
  const service = byBilling(services).flatMap(([, group]) => group).find((one) => findsService(query, one))
  if (service) return serviceRow(service)
  // It is offered for a name that nothing goes by.
  return ownServer && (hits.length === 0 || findsOwnServer(query, ownServer)) ? OWN_SERVER_ROW : null
}

function Section({ title, children }: { readonly title: string; readonly children: ReactNode }) {
  return html`<section className="mdl-connect-part"><h3>${title}</h3><ul className="mdl-ways">${children}</ul></section>`
}

function Rows({ session, connections, query }: { readonly session: ConnectSession; readonly connections: Connections; readonly query: string }) {
  const rows = session.flow.rows.value
  const unfolded = session.unfolded.value
  /** A row that is open, or has something going on, stays in sight whatever is searched for. */
  const isBusy = (row: string): boolean => {
    const state = rows.get(row)
    return unfolded === row || (state !== undefined && (state.account !== null || state.phase.kind !== 'idle' || state.outcome?.kind === 'perhaps'))
  }
  const { ownServer } = connections
  const found = connections.found.filter((one) => isBusy(foundRow(one)) || findsFound(query, one))
  const services = connections.services.filter((service) => isBusy(serviceRow(service)) || findsService(query, service))
  const isNothing = found.length + services.length === 0 && !(ownServer && findsOwnServer(query, ownServer))
  const isOwnShown = ownServer !== null && (isNothing || isBusy(OWN_SERVER_ROW) || findsOwnServer(query, ownServer))
  const groups = byBilling(services)
  const own = isOwnShown && html`<${OwnServerRow} key=${OWN_SERVER_ROW} session=${session} server=${ownServer} />`
  return html`
    ${found.length > 0 && html`
      <${Section} title=${say('이 컴퓨터에서 찾았습니다', 'Found on this computer')}>
        ${found.map((one) => html`<${FoundRow}
          key=${foundRow(one)} session=${session} found=${one} service=${connections.services.find(({ service }) => service === one.service)}
        />`)}
      <//>
    `}
    ${isNothing && html`<p className="mdl-hint">${ownServer
      ? say('그 이름의 서비스는 없습니다. OpenAI API처럼 답하는 서버라면 주소로 연결할 수 있습니다.', 'There is no service of that name. A server that answers like the OpenAI API can be connected by its address.')
      : say('그 이름의 서비스는 없습니다.', 'There is no service of that name.')}</p>`}
    ${groups.map(([billing, group]) => html`
      <${Section} key=${billing} title=${resolveCopy(billingWords(billing))}>
        ${group.map((service) => html`<${ServiceRow} key=${serviceRow(service)} session=${session} service=${service} />`)}
        ${billing === 'LOCAL' && own}
      <//>
    `)}
    ${own && !groups.some(([billing]) => billing === 'LOCAL') && html`<${Section} title=${resolveCopy(billingWords('LOCAL'))}>${own}<//>`}
  `
}

export function ConnectPanel({ session, search }: { readonly session: ConnectSession; readonly search: RefObject<HTMLInputElement | null> }) {
  const { stored } = useModels()
  const [query, setQuery] = useState('')
  const list = useRef<HTMLDivElement>(null)
  const { connections, isLooking, trouble } = session.look.value
  /** Goes on to the first row there is: one that was found can be connected at once, and any other unfolds. */
  const goOn = () => {
    const row = connections && firstHit(connections, query.trim(), (one) => session.flow.rows.peek().get(one)?.account != null)
    if (row === null) return
    const item = list.current?.querySelector<HTMLElement>(`[data-row="${CSS.escape(row)}"]`)
    if (item?.dataset.testid === 'connect-found') item.querySelector<HTMLElement>('.btn-primary')?.focus()
    else if (session.unfolded.peek() === row) item?.querySelector<HTMLElement>('.mdl-way-body :is(input, button, a[href])')?.focus()
    else session.unfold(row)
  }
  return html`
    <div className="mdl-connect" onKeyDown=${preventRepeatedEnter}>
      <div className="mdl-search">
        <${ShellIcon} name="search" size=${14} />
        <input
          ref=${search} type="text" autoComplete="off" spellCheck=${false} value=${query}
          aria-label=${say('서비스 찾기', 'Find a service')} placeholder=${say('서비스나 환경 변수 이름', 'Name of a service or a variable')}
          onChange=${(event: SyntheticEvent<HTMLInputElement>) => setQuery(event.currentTarget.value)}
          onKeyDown=${(event: KeyboardEvent) => {
            if (event.key !== 'Enter' || !isUnmodifiedKeyDown(event)) return
            event.preventDefault()
            goOn()
          }}
        />
      </div>
      ${keepsOldWays(stored) && html`<p className="mdl-hint">${resolveCopy(planWords({ kind: 'untouched' }))}</p>`}
      <div ref=${list} className="mdl-connect-list" tabIndex=${-1} aria-busy=${isLooking ? 'true' : undefined}>
        ${trouble !== null && html`
          <div className="mdl-note" role="alert">
            <p className="mdl-note-text">${say('연결할 수 있는 것을 읽지 못했습니다.', 'Could not read what there is to connect.')} ${trouble}</p>
            <div className="mdl-note-acts"><${Press} onPress=${() => { void session.lookAgain() }}>${say('다시 찾기', 'Look again')}<//></div>
          </div>
        `}
        ${connections
          ? html`
            <${Rows} session=${session} connections=${connections} query=${query.trim()} />
            <${LeftLogins} session=${session} connections=${connections} query=${query.trim()} />
          `
          : trouble === null && html`
            <p className="mdl-hint" role="status">${say('이 컴퓨터에 있는 로그인과 키를 찾는 중입니다.', 'Looking for the logins and keys on this computer.')}</p>
            <div className="mdl-ghost" />
          `}
      </div>
    </div>
  `
}
