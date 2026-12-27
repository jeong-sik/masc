// The Lanes tab itself, with the same roster and permissions fixture as its component test.
import '../src/styles/tokens.generated.css'
import '../src/styles/base.css'
import '../src/styles/primitives.css'
import '../src/styles/shell.css'
import '../src/styles/server-boot.css'
import '../src/styles/charts.css'
import '../src/styles/chat.css'
import '../src/styles/surfaces.css'
import '../src/styles/user-prefs.css'
import { createRoot } from 'react-dom/client'
import { authSession } from '../src/core/auth'
import { html } from '../src/lib/html'
import { initUserPrefs, userPrefs } from '../src/lib/user-prefs'
import { currentRoute, navigate } from '../src/routes/router'
import { installViewportListener, isMobileViewport, viewportWidth, viewportHeight, screenShortSide } from '../src/shell/shell-state'
import { hitlSourceStatus, pendingAsks } from '../src/shell/shell-state'
import { sample } from '../src/flow-views/kit/scenes.test-fixture'
import { makeSignedInSession } from '../src/test-support/auth-session'
import { graphqlOperation } from '../src/test-support/graphql-request'
import {
  isKeepersRosterGqlUrl, isKeepersTurnsGqlUrl, makeKeepersRosterGqlEnvelope, makeKeepersTurnsGqlEnvelope,
} from '../src/test-support/keepers-graphql'
import { loadKeeperRosterSource, readKeeperRosterSources } from '../src/workspaces/keepers/keeper-roster-read'
import { markStreamGap, observerStreamLost } from '../src/core/observer'
import { nowMs1sSignal } from '../src/lib/now-signal'
import { WorkflowsTab } from '../src/workspaces/lanes/workflows-tab'
import { makePatches } from './lanes-patches'

const transfer = new URL(location.href).searchParams.has('transfer') ? makePatches() : null
const full = new URL(location.href).searchParams.has('ambient')
const now = Math.floor(Date.now() / 1000)
const json = (data: unknown) => new Response(JSON.stringify(data), { headers: { 'content-type': 'application/json' } })
const keepers = ['morning-editor', 'valley-editor', 'blue-reader'].map(name => ({
  name, group: transfer && name === 'morning-editor' ? 'press' : null,
  ...(full ? {keepalive_running: true, paused: name === 'blue-reader'} : {}),
}))
let activeKeeper: string | null = 'morning-editor'
let unavailable: string | null = null
let turnRequests = 0
const fetchAsset = window.fetch.bind(window)
window.fetch = async (input, init) => {
  const url = input instanceof Request ? input.url : String(input)
  if (isKeepersRosterGqlUrl(url, init)) return json(makeKeepersRosterGqlEnvelope({ keepers }))
  if (full && isKeepersTurnsGqlUrl(url, init)) {
    turnRequests++
    return json(makeKeepersTurnsGqlEnvelope({
      keepers: keepers.map(({name}) => ({
        keeper_name: name, status: name === unavailable ? 'unavailable' : 'ok',
        active_turn: name === activeKeeper ? { lane:'CHAT_OPERATION', turn_ref:'turn-1', started_at_unix:now - 120 } : null,
      })),
    }))
  }
  if (full && graphqlOperation(input,init) === 'TaskSourcesExecutionQuery') return json({
    data: { tasks: { __typename:'TasksSnapshot', currentTasks:[], backlog: {
      todo:0, claimed:0, inProgress:0, awaitingVerification:0, done:0, cancelled:0,
    } } },
  })
  if (isKeepersTurnsGqlUrl(url, init)) return json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
  if (graphqlOperation(input, init) === 'WorkflowsTabQuery') return json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
  if (new URL(url, location.href).pathname.startsWith('/assets/')) return fetchAsset(input, init)
  return new Response('{}', { status: 503 })
}
const stop = installViewportListener()
const prefs = initUserPrefs()
authSession.value = makeSignedInSession({ role: 'admin' })
if (full) {
  pendingAsks.value = (sample(3,1).asks ?? []).map((q, i) => ({
    askId:q.id, keeper:q.keeper, askedAt:now - (2-i)*90, context:null, prompt:q.text, questionCount:1,
    questions: [{ questionId:'q-'+i, header:'편집부', prompt:q.text, mode:'single', freeTextHint:null,
      choices: (i ? ['왼쪽','오른쪽'] : ['지금 보내기','나중에 보내기']).map((label,index) => ({
        choiceId: String(index), label, description:null,
      })) }],
    revision:'1', returnsTo:'KEEPER', pushedToOperator:null, viewerCanAnswer:true, workspaceId:'default',
  }))
  hitlSourceStatus.value={...hitlSourceStatus.peek(),asks:{kind:'ok'}}
}
function Page() {
  return html`<div className="ap-shell" style=${{height: '100%', display: 'block'}} data-mobile=${isMobileViewport.value}>
    <${WorkflowsTab} route=${currentRoute.value} subroute="workflows" onNavigate=${navigate}
      patchbayTransport=${transfer?.transport} onInspect=${() => {}} />
  </div>`
}
const root = createRoot(document.getElementById('root')!)
root.render(html`<${Page} />`)
let frozen = 0
let prior: unknown = null
Object.assign(window, { tabProbe: {
  interrupt: () => {
    frozen = Math.ceil(Date.now()/1000)*1000
    Date.now = () => frozen
    nowMs1sSignal.value = frozen
    prior = readKeeperRosterSources().turns
    const before = turnRequests
    markStreamGap('observer_disconnected')
    return before
  },
  hasNewTurns: () => {
    const seen = readKeeperRosterSources().turns
    return seen !== prior && seen.kind === 'value' && !seen.stale
  },
  turnsSeen: () => turnRequests,
  interrupted: () => observerStreamLost.peek(),
  moveTime: (seconds: number) => { frozen += seconds*1000; nowMs1sSignal.value = frozen },
  refreshListing: () => loadKeeperRosterSource('listing','manual'),
  refreshTurns: async (active: string | null, missing: string | null) => {
    const before = turnRequests
    activeKeeper = active
    unavailable = missing
    await loadKeeperRosterSource('turns', 'manual')
    return turnRequests - before
  },
  writeAccess: (on: boolean) => {
    authSession.value = makeSignedInSession(on ? { role: 'admin' } : { role: 'admin', contentAccess: 'shared_read_only' })
  },
  chosen: () => userPrefs.peek().lanesLook, writes: transfer?.writes,
  measure: () => ({
    viewport: [viewportWidth.peek(), viewportHeight.peek()], screen: [screen.width, screen.height],
    short: screenShortSide.peek(), mobile: isMobileViewport.peek(),
  }),
} })
window.addEventListener('pagehide', () => { root.unmount(); stop(); prefs() }, { once: true })
