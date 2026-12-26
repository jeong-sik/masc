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
import { RelayEnvironmentProvider } from 'react-relay'
import { authSession } from '../src/core/auth'
import { getRelayEnvironment } from '../src/core/relay-environment'
import { html } from '../src/lib/html'
import { initUserPrefs } from '../src/lib/user-prefs'
import { ROUTE } from '../src/routes/paths'
import { currentRoute, navigate, resetRouterForTests } from '../src/routes/router'
import { installViewportListener, isMobileViewport } from '../src/shell/shell-state'
import { makeSignedInSession } from '../src/test-support/auth-session'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../src/test-support/lane-addons-graphql'
import {
  isKeepersRosterGqlUrl, isKeepersTurnsGqlUrl, makeKeepersRosterGqlEnvelope, makeKeepersTurnsGqlEnvelope,
} from '../src/test-support/keepers-graphql'
import { KeepersWorkspace, preloadKeeperEntityTab } from '../src/workspaces/keepers'
import { RuntimeWorkspace } from '../src/workspaces/runtime'

const addons = new URL(location.href).searchParams.has('addons')

const people = ['ada', 'bo', 'cy', 'di'].map((name, i) => ({
  name, group: i < 2 ? 'art' : 'ops', ownership: { kind: 'operator' },
  status: 'running', phase: 'running', health: 'healthy', runtime_id: 'primary', activation_mode: 'autonomous',
}))
const fetchAsset = window.fetch.bind(window)
window.fetch = async (input, init) => {
  const url = input instanceof Request ? input.url : String(input)
  if (isKeepersRosterGqlUrl(url, init)) return Response.json(makeKeepersRosterGqlEnvelope({ keepers: people }))
  if (isKeepersTurnsGqlUrl(url, init)) return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
  if (isLaneAddonsRelayUrl(url)) return Response.json(laneAddonsRelayData({
    configuration: { directory: '/config', complete: true, issues: [], declarations: ['press', 'atlas'].map(id => ({
      id, source_path: '/config/' + id + '.toml', enabled: false, instance_id: null,
      desired_revision: 'rev', source_revision: 'src', application: { kind: 'inactive' },
    })) }, instances: [], rows: [], coverage: [],
  }, { url, init }))
  if (new URL(url, location.href).pathname === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
  if (new URL(url, location.href).pathname.startsWith('/assets/')) return fetchAsset(input, init)
  return new Response('{}', { status: 503 })
}
const stop = installViewportListener(), prefs = initUserPrefs()
authSession.value = makeSignedInSession({ role: 'admin' })
resetRouterForTests(addons ? ROUTE.lanesAddons : ROUTE.keepers)
const root = createRoot(document.getElementById('root')!)
function View() {
  return html`<${RelayEnvironmentProvider} environment=${getRelayEnvironment()}>
    <div className="ap-shell" data-mobile=${isMobileViewport.value}>
      <${addons ? RuntimeWorkspace : KeepersWorkspace} route=${currentRoute.value} subroute=${addons ? 'addons' : ''} onNavigate=${navigate} onInspect=${() => {}} />
    </div>
  <//>`
}
root.render(html`<${View} />`)
Object.assign(window, { keeperProbe: {
  prepare: async () => {
    for (const tab of ['memory', 'portrait-candle', 'work-sandbox', 'files', 'config', 'prompt']) await preloadKeeperEntityTab(tab)
  },
} })
window.addEventListener('pagehide', () => { root.unmount(); stop(); prefs() }, { once: true })
