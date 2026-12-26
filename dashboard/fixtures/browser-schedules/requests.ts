import { browserWorker } from '../../src/workspaces/runtime/addon-browser.test-fixture'
import type { BrowserClientRow, LaneAddonsPayload } from '../../src/workspaces/runtime/types'
import { parseGraphqlRequest } from '../../src/test-support/graphql-request'
import { laneAddonsRelayData } from '../../src/test-support/lane-addons-graphql'
import { spaces } from './examples'
import { scheduleLedger } from './schedule-ledger'
import { isRecord } from '../../src/lib/type-guards'

const clients: BrowserClientRow[] = spaces.map(([name], index) => ({
  clientId: 'client-' + index, browser: 'ego_lite', version: 'demo', transport: 'ego_task_space',
  space: { id: index + 1, name }, interactions: [],
}))
const workers = clients.map(client => browserWorker('worker-' + client.clientId))
const observations = workers.map(() => ({ seq: 1, at: Date.now() / 1000 }))

function observe(index: number) {
  const prior = observations[index]
  if (prior) observations[index] = { seq: prior.seq + 1, at: Date.now() / 1000 }
}

export function refreshWorkers() {
  workers.forEach((_, index) => observe(index))
}

export function browserScheduleRack(): LaneAddonsPayload {
  const instances = workers.map((worker, i) => ({ ...worker, observation_seq: observations[i]!.seq }))
  const first = instances[0]!
  return {
    instances, coverage: [],
    rows: instances.map((worker, i) => ({
      id: worker.instance_id + '/' + worker.observation_seq + '/browser',
      lane_id: worker.instance_id + '/browser/connections',
      observed_at: observations[i]!.at, fields: { state: 'serving', clients: [clients[i]] },
    })),
    configuration: {
      directory: 'preview', complete: true, issues: [],
      declarations: [{
        id: 'browser-ego', source_path: 'preview/browser.toml', enabled: true,
        instance_id: first.instance_id, title: first.title, ui_category: 'browser',
        source_revision: 'sample', desired_revision: 'sample',
        application: { kind: 'applied', instance_id: first.instance_id },
      }],
    },
  }
}

const ledger = scheduleLedger()
const missing = () => Response.json({ error: '예시에 없는 요청입니다.' }, { status: 404 })

// Installed only in this file's standalone entry. No pass-through to the network.
export const previewFetch: typeof fetch = async (input, init) => {
  const url = new URL(input instanceof Request ? input.url : String(input), 'https://example.invalid')
  const path = url.pathname
  // The screens send a long query as a POST, so this comes before the method.
  const query = parseGraphqlRequest(input, init)
  if (query !== null) {
    switch (query.op) {
      case 'LaneAddonsRelayQuery': return Response.json(laneAddonsRelayData(browserScheduleRack()))
      case 'ScheduledAutomationPageQuery': return ledger.page(query.vars)
      case 'ScheduledAutomationDetailQuery': return ledger.detail(query.vars)
      default: return missing()
    }
  }
  if (!init?.method || init.method === 'GET') {
    switch (path) {
      case '/api/v1/lane-addons/asks': return Response.json({ asks: [] })
      case '/api/v1/lane-addons/package-catalog': return Response.json({ root: 'preview', entries: [] })
      case '/api/v1/dashboard/browser-lane/clients':
        return Response.json({ ok: true, data: { clients, inventoryComplete: true, inventoryIssues: [] } })
      default: return missing()
    }
  }

  if (init.method !== 'POST' || typeof init.body !== 'string') return missing()
  const args: unknown = JSON.parse(init.body)
  if (!isRecord(args)) return missing()
  switch (path) {
    case '/api/v1/lane-addons/observe': {
      const index = workers.findIndex(worker => worker.instance_id === args.instance_id)
      if (index < 0) return missing()
      observe(index)
      return Response.json({ ok: true })
    }
    case '/api/v1/dashboard/browser-lane/read': {
      const index = clients.findIndex(client => client.clientId === args.clientId)
      const client = clients[index]
      const space = spaces[index]
      if (!client || !space) return missing()
      const tabs = space[1].map((title, i) => ({
        id: i + 1, title, active: i === 0, url: 'https://example.invalid/' + space[0] + '/' + (i + 1),
      }))
      return Response.json({ ok: true, data: { clientId: client.clientId, browserSpace: client.space, tabs } })
    }
    case '/api/v1/tools/masc_schedule_create': return ledger.write('create', args)
    case '/api/v1/tools/masc_schedule_update': return ledger.write('update', args)
    case '/api/v1/tools/masc_schedule_cancel': return ledger.write('cancel', args)
    default: return missing()
  }
}
