/** Renders the production roster with synthetic data and a controllable group write. */
import { useState } from 'react'
import { createRoot } from 'react-dom/client'
import { authSession } from '../src/core/auth'
import { observedValue } from '../src/core/resource-cache'
import { html } from '../src/lib/html'
import { parseGraphqlRequest } from '../src/test-support/graphql-request'
import { makeSignedInSession } from '../src/test-support/auth-session'
import { isMobileViewport, shellToasts } from '../src/shell/shell-state'
import { KeeperRoster } from '../src/workspaces/keepers/keeper-roster'
import { closedRosterGroups } from '../src/workspaces/keepers/keeper-roster-groups'
import type { KeeperGroupChange } from '../src/workspaces/keepers/keeper-group-moves'
import type { KeeperRosterItem } from '../src/workspaces/keepers/types'
import '../src/styles/tokens.generated.css'
import '../src/styles/base.css'
import '../src/styles/primitives.css'
import '../src/styles/shell.css'
import '../src/styles/user-prefs.css'
import '../src/workspaces/keepers/keepers.css'

const keeper = (name: string, group: string | null, owner: string | null): KeeperRosterItem => ({
  name, ownership: owner === null ? { kind: 'operator' } : { kind: 'person', ownerAccountId: owner }, status: 'running', phase: 'running', health: 'healthy', paused: false, keepalive_running: true,
  activation_mode: 'autonomous', runtime_id: 'main', sandbox_profile: 'microvm', group,
  context_ratio: 0.4, context_tokens: 1, context_max: 2, context_unavailable_reason: null, attention: { state: 'clear' },
  runtime_blocker_summary: null, last_failure: null, directory_issue: null, turns_24h: 3,
  candle_balance_milli: '0', portrait_equipment: null, chat_control_token: null, active_turn: null,
})

authSession.value = makeSignedInSession({ role: 'admin' })
closedRosterGroups.value = []
const groups = new Map<string, string | null>([['ada', 'art'], ['bo', 'art'], ['cy', 'ops'], ['di', null]])
const read = () => [...groups].map(([name, group]) => keeper(name, group, null))
const sent: { name: string; group: string | null }[] = []
const changes: KeeperGroupChange[] = []
const created: string[] = []
let locked = true
let answer!: (ok: boolean) => void
const response = new Promise<boolean>(done => { answer = done })
const fetchAsset = window.fetch.bind(window)
window.fetch = async (input, init) => {
  const call = parseGraphqlRequest(input, init)
  if (!call) return fetchAsset(input, init)
  if (call.op === 'PatchbayRelayCreateKeeperGroupMutation' && init?.method === 'POST') {
    const id = call.vars.id
    if (id !== 'night-shift' || created.length) throw new Error('Unexpected group creation')
    created.push(id)
    return Response.json({ data: { saveKeeperGroup: { __typename: 'SaveKeeperGroupSuccess', group: { id } } } })
  }
  if (call.op !== 'PatchbayRelaySetKeeperGroupMutation' || init?.method !== 'POST') {
    sent.push({ name: 'unexpected ' + call.op, group: null })
    throw new Error('Drop must only request an assignment')
  }
  const { keeperName: name, groupId: group } = call.vars
  if (typeof name !== 'string' || typeof group !== 'string') throw new Error('Expected name and group')
  sent.push({ name, group })
  if (group === 'night-shift') {
    const setKeeperGroup = created.length === 0
      ? { __typename: 'KeeperGroupNotFound', id: group }
      : locked
        ? { __typename: 'KeeperGroupValidationFailure', reason: '이미 잠긴 소속입니다.' }
        : { __typename: 'SetKeeperGroupSuccess', keeperName: name, groupId: group }
    return Response.json({ data: { setKeeperGroup } })
  }
  const setKeeperGroup = await response
    ? { __typename: 'SetKeeperGroupSuccess', keeperName: name, groupId: group }
    : { __typename: 'KeeperGroupNotFound', id: group }
  return Response.json({ data: { setKeeperGroup } })
}
let reads = 0
function Fixture() {
  const [roster, setRoster] = useState(read)
  const [selected, setSelected] = useState('ada')
  return html`<div className="ap-shell" data-mobile=${isMobileViewport.peek()} style=${{ height: '100%', display: 'block' }}>
    <div className="kp-root" data-keeper-pane="list">
      <${KeeperRoster}
        roster=${observedValue(roster, Date.now())}
        turnsObservation=${null}
        selectedKeeper=${selected}
        onSelectKeeper=${setSelected}
        onCreatedKeeper=${() => {}}
        onGroupsChanged=${async (change: KeeperGroupChange) => {
          changes.push(change)
          reads++
          if (change.kind === 'updated') groups.set(change.keeperName, change.groupId)
          setRoster(read())
        }}
      />
    </div>
  </div>`
}
Object.assign(window, { rosterProbe: {
  unlock: () => { locked = false },
  answer, observe: () => ({ sent, reads, changes, created, group: groups.get('ada'), toast: shellToasts.peek().at(-1)?.tone,
    message: shellToasts.peek().at(-1)?.message }),
} })
createRoot(document.getElementById('root')!).render(html`<${Fixture} />`)
